package fzf

import (
	"slices"
	"sync"
	"sync/atomic"
)

// Chunk is a list of Items whose size has the upper limit of chunkSize
type Chunk struct {
	items   [chunkSize]Item
	count   int
	retired atomic.Bool
}

// ItemBuilder is a closure type that builds Item object from byte array
type ItemBuilder func(*Item, []byte) bool

// ChunkList is a list of Chunks
type ChunkList struct {
	chunkSnapshot
	mutex       sync.Mutex
	trans       ItemBuilder
	cache       *ChunkCache
	tail        int
	headerLines int
}

// NewChunkList returns a new ChunkList
func NewChunkList(cache *ChunkCache, trans ItemBuilder) *ChunkList {
	return &ChunkList{trans: trans, cache: cache}
}

func (c *Chunk) push(trans ItemBuilder, data []byte) bool {
	if trans(&c.items[c.count], data) {
		c.count++
		return true
	}
	return false
}

// IsFull returns true if the Chunk is full
func (c *Chunk) IsFull() bool {
	return c.count == chunkSize
}

func (c *Chunk) lastIndex(minValue int32) int32 {
	if c.count == 0 {
		return minValue
	}
	return c.items[c.count-1].Index() + 1 // Exclusive
}

func (cl *ChunkList) lastChunk() *Chunk {
	return cl.chunks[len(cl.chunks)-1]
}

// A new tail can start in a chunk still being searched.
func (c *Chunk) copyTail(n int) *Chunk {
	tail := &Chunk{count: n}
	for i := range n {
		tail.items[i] = c.items[c.count-n+i].uncachedCopy()
	}
	return tail
}

// GetItems returns the first n items from the given chunks
func GetItems(chunks []*Chunk, n int) []Item {
	return appendItems(make([]Item, 0, n), chunks, n)
}

func appendItems(items []Item, chunks []*Chunk, n int) []Item {
	for _, chunk := range chunks {
		for i := 0; i < chunk.count && len(items) < n; i++ {
			items = append(items, chunk.items[i].uncachedCopy())
		}
		if len(items) >= n {
			break
		}
	}
	return items
}

// CountItems returns the total number of Items
func CountItems(cs []*Chunk) int {
	if len(cs) == 0 {
		return 0
	}
	if len(cs) == 1 {
		return cs[0].count
	}

	// First chunk might not be full due to --tail=N
	return cs[0].count + chunkSize*(len(cs)-2) + cs[len(cs)-1].count
}

// Push adds the item to the list
func (cl *ChunkList) Push(data []byte) bool {
	cl.mutex.Lock()

	if len(cl.chunks) == 0 || cl.lastChunk().IsFull() {
		// --sync, reload-sync and --filter can defer the first snapshot
		// until EOF. Drop whole chunks between snapshots as well.
		if cl.tail > 0 && len(cl.chunks) > 0 && CountItems(cl.chunks)-cl.tail >= cl.chunks[0].count {
			cl.pin(cl.chunks[0].count)
			cl.cache.retire(cl.chunks[0])
			cl.chunks[0] = nil
			cl.chunks = cl.chunks[1:]
		}
		cl.chunks = append(cl.chunks, &Chunk{})
	}

	ret := cl.lastChunk().push(cl.trans, data)
	cl.mutex.Unlock()
	return ret
}

// The reader can be pinning headers or retiring chunks at the same time.
func (cl *ChunkList) resetSearch(headerLines int) {
	cl.mutex.Lock()
	cl.headerLines = headerLines
	cl.cache = NewChunkCache()
	cl.mutex.Unlock()
}

// Clear clears the data
func (cl *ChunkList) Clear() {
	cl.mutex.Lock()
	cl.chunks = nil
	cl.pinned = nil
	cl.mutex.Unlock()
}

// ForEachItem iterates all items and applies fn to each one.
// The done callback runs under the lock to safely update shared state.
func (cl *ChunkList) ForEachItem(fn func(*Item), done func()) {
	cl.withItems(func(items chunkSnapshot) {
		items.forEachItem(fn)
		if done != nil {
			done()
		}
	})
}

// Keep setup and teardown under the same lock as Push.
func (cl *ChunkList) withItems(fn func(chunkSnapshot)) {
	cl.mutex.Lock()
	fn(cl.chunkSnapshot)
	cl.mutex.Unlock()
}

// Snapshot returns immutable snapshot of the ChunkList
func (cl *ChunkList) Snapshot(tail int) ([]*Chunk, int, bool) {
	snapshot, changed := cl.snapshot(tail)
	return snapshot.chunks, CountItems(snapshot.chunks), changed
}

type chunkSnapshot struct {
	chunks []*Chunk
	pinned []Item // Header lines that have scrolled out of --tail
}

func (s chunkSnapshot) forEachItem(fn func(*Item)) {
	for i := range s.pinned {
		fn(&s.pinned[i])
	}
	for _, chunk := range s.chunks {
		for i := 0; i < chunk.count; i++ {
			fn(&chunk.items[i])
		}
	}
}

func (s chunkSnapshot) count() int {
	return len(s.pinned) + CountItems(s.chunks)
}

// Unpinned header rows have already scrolled out of the tail.
func (s *chunkSnapshot) trimHeader(n int) {
	if n < len(s.pinned) {
		s.pinned = slices.Clone(s.pinned[:n])
	}
}

func (s chunkSnapshot) header(n int) []Item {
	header := make([]Item, 0, n)
	header = append(header, s.pinned[:min(n, len(s.pinned))]...)
	return appendItems(header, s.chunks, n)
}

func (s chunkSnapshot) body(n int) []*Chunk {
	body, _ := skipItems(s.chunks, n-len(s.pinned))
	return body
}

// Skip by position, preserving the original indices even when the first
// item isn't index zero. Also report which chunks are no longer in use.
func skipItems(chunks []*Chunk, n int) ([]*Chunk, int) {
	if n <= 0 {
		return chunks, 0
	}
	dropped := 0
	for dropped < len(chunks) && n >= chunks[dropped].count {
		n -= chunks[dropped].count
		dropped++
	}
	if dropped == len(chunks) {
		return nil, dropped
	}
	rest := slices.Clone(chunks[dropped:])
	if n > 0 {
		rest[0] = rest[0].copyTail(rest[0].count - n)
		dropped++
	}
	return rest, dropped
}

// Save just the header lines that would otherwise scroll out of --tail.
func (cl *ChunkList) pin(drop int) {
	if len(cl.pinned) < cl.headerLines {
		cl.pinned = appendItems(cl.pinned, cl.chunks, min(cl.headerLines, len(cl.pinned)+drop))
	}
}

func (cl *ChunkList) snapshot(tail int) (chunkSnapshot, bool) {
	cl.mutex.Lock()

	cl.trimHeader(cl.headerLines)
	changed := false
	if drop := CountItems(cl.chunks) - tail; tail > 0 && drop > 0 {
		changed = true
		cl.pin(drop)
		rest, dropped := skipItems(cl.chunks, drop)
		cl.cache.retire(cl.chunks[:dropped]...)
		cl.chunks = rest
	}

	ret := slices.Clone(cl.chunks)

	// Only a partial last chunk can grow. Keep full chunks shared so the
	// reader can retire the exact pointers used in the matcher's cache.
	if cnt := len(ret); cnt > 0 && !ret[cnt-1].IsFull() {
		last := ret[cnt-1]
		partial := &Chunk{count: last.count}
		copy(partial.items[:], last.items[:last.count])
		ret[cnt-1] = partial
	}

	snapshot := chunkSnapshot{chunks: ret, pinned: cl.pinned}
	cl.mutex.Unlock()
	return snapshot, changed
}
