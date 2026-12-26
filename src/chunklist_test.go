package fzf

import (
	"fmt"
	"testing"

	"github.com/junegunn/fzf/src/util"
)

func TestChunkList(t *testing.T) {
	// FIXME global
	sortCriteria = []criterion{byScore, byLength}

	cl := NewChunkList(NewChunkCache(), func(item *Item, s []byte) bool {
		item.text = util.ToChars(s)
		return true
	})

	// Snapshot
	snapshot, count, _ := cl.Snapshot(0)
	if len(snapshot) > 0 || count > 0 {
		t.Error("Snapshot should be empty now")
	}

	// Add some data
	cl.Push([]byte("hello"))
	cl.Push([]byte("world"))

	// Previously created snapshot should remain the same
	if len(snapshot) > 0 {
		t.Error("Snapshot should not have changed")
	}

	// But the new snapshot should contain the added items
	snapshot, count, _ = cl.Snapshot(0)
	if len(snapshot) != 1 && count != 2 {
		t.Error("Snapshot should not be empty now")
	}

	// Check the content of the ChunkList
	chunk1 := snapshot[0]
	if chunk1.count != 2 {
		t.Error("Snapshot should contain only two items")
	}
	if chunk1.items[0].text.ToString() != "hello" ||
		chunk1.items[1].text.ToString() != "world" {
		t.Error("Invalid data")
	}
	if chunk1.IsFull() {
		t.Error("Chunk should not have been marked full yet")
	}

	// Add more data
	for i := range chunkSize * 2 {
		cl.Push(fmt.Appendf(nil, "item %d", i))
	}

	// Previous snapshot should remain the same
	if len(snapshot) != 1 {
		t.Error("Snapshot should stay the same")
	}

	// New snapshot
	snapshot, count, _ = cl.Snapshot(0)
	if len(snapshot) != 3 || !snapshot[0].IsFull() ||
		!snapshot[1].IsFull() || snapshot[2].IsFull() || count != chunkSize*2+2 {
		t.Error("Expected two full chunks and one more chunk")
	}
	if snapshot[2].count != 2 {
		t.Error("Unexpected number of items")
	}

	cl.Push([]byte("hello"))
	cl.Push([]byte("world"))

	lastChunkCount := snapshot[len(snapshot)-1].count
	if lastChunkCount != 2 {
		t.Error("Unexpected number of items:", lastChunkCount)
	}
}

func TestChunkListTail(t *testing.T) {
	cl := NewChunkList(NewChunkCache(), func(item *Item, s []byte) bool {
		item.text = util.ToChars(s)
		return true
	})
	total := chunkSize*2 + chunkSize/2
	for i := range total {
		cl.Push(fmt.Appendf(nil, "item %d", i))
	}

	snapshot, count, changed := cl.Snapshot(0)
	assertCount := func(expected int, shouldChange bool) {
		if count != expected || CountItems(snapshot) != expected {
			t.Errorf("Unexpected count: %d (expected: %d)", count, expected)
		}
		if changed != shouldChange {
			t.Error("Unexpected change status")
		}
	}
	assertCount(total, false)

	tail := chunkSize + chunkSize/2
	snapshot, count, changed = cl.Snapshot(tail)
	assertCount(tail, true)

	snapshot, count, changed = cl.Snapshot(tail)
	assertCount(tail, false)

	snapshot, count, changed = cl.Snapshot(0)
	assertCount(tail, false)

	tail = chunkSize / 2
	snapshot, count, changed = cl.Snapshot(tail)
	assertCount(tail, true)
}

func TestChunkListTailHeader(t *testing.T) {
	const header, tail = chunkSize + 1, chunkSize - 1
	for _, bounded := range []bool{false, true} {
		var index int32
		cl := NewChunkList(NewChunkCache(), func(item *Item, _ []byte) bool {
			item.text.Index = index
			index++
			return true
		})
		cl.headerLines = header
		if bounded {
			cl.tail = tail
		}
		for _, total := range []int{tail, tail + 1, header + tail, 7*chunkSize + 3} {
			for int(index) < total {
				cl.Push(nil)
			}
			if bounded && CountItems(cl.chunks) > tail+2*chunkSize {
				t.Fatal("unbounded input between snapshots")
			}
			s, _ := cl.snapshot(tail)
			items := s.header(header)
			if len(items) != min(total, header) {
				t.Fatal("missing header lines")
			}
			for i := range items {
				if int(items[i].Index()) != i {
					t.Fatalf("header %d changed at %d items", i, total)
				}
			}
			body := s.body(header)
			start := max(header, total-tail)
			if CountItems(body) != max(0, total-start) || len(body) > 0 && int(body[0].items[0].Index()) != start {
				t.Fatalf("incorrect tail at %d items", total)
			}
		}
	}
}

func TestChunkListTailBeforeSnapshot(t *testing.T) {
	var index int32
	cl := NewChunkList(NewChunkCache(), func(item *Item, _ []byte) bool {
		item.text.Index = index
		index++
		return true
	})
	cl.tail, cl.headerLines = 2*chunkSize, 1
	for range cl.tail {
		cl.Push(nil)
	}
	first, _, _ := cl.Snapshot(cl.tail)
	for _, c := range first {
		cl.cache.Add(c, "q", ChunkBitmap{}, 0)
	}
	for range 10*chunkSize + 1 {
		cl.Push(nil)
	}
	if CountItems(cl.chunks) > cl.tail+2*chunkSize {
		t.Fatal("reader retained old chunks")
	}
	for i, c := range first {
		if cl.cache.Lookup(c, "q") != nil {
			t.Errorf("chunk %d stayed in the cache after scrolling out", i)
		}
		// An earlier scan may finish after the reader retired the chunk.
		cl.cache.Add(c, "late", ChunkBitmap{}, 0)
		if cl.cache.Lookup(c, "late") != nil {
			t.Errorf("chunk %d re-entered the cache", i)
		}
	}
	if first[0].items[0].Index() != 0 || CountItems(first) != cl.tail {
		t.Fatal("reader changed an active snapshot")
	}
	last, changed := cl.snapshot(cl.tail)
	if !changed || last.header(1)[0].Index() != 0 || last.chunks[0].items[0].Index() != index-int32(cl.tail) {
		t.Fatal("unexpected header or tail after deferring the snapshot")
	}
}

func TestCopyItemsDuringSearch(t *testing.T) {
	// A full middle chunk is shared with the matcher. It can become the
	// first chunk of a new snapshot while the previous search is running.
	cl := NewChunkList(NewChunkCache(), nil)
	cl.chunks = buildChunks(3)
	chunks, _, _ := cl.Snapshot(3 * chunkSize)
	item := &chunks[1].items[chunkSize-1]
	pattern := buildPatternWith(cl.cache, []rune("src"))
	pattern.nth = []Range{{1, 1}}
	done := make(chan struct{})
	go func() {
		item.TrimLength()
		pattern.transformInput(item)
		close(done)
	}()
	header := GetItems(chunks, 2*chunkSize)
	whole, _, _ := cl.Snapshot(2 * chunkSize)
	partial, _, _ := cl.Snapshot(chunkSize + 1)
	<-done
	for _, got := range []*Item{&header[len(header)-1], &whole[0].items[chunkSize-1], &partial[0].items[0]} {
		if got.Index() != item.Index() || got.AsString(false) != item.AsString(false) {
			t.Fatal("lost item identity when copying a shared chunk")
		}
	}
}
