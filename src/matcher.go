package fzf

import (
	"runtime"
	"sync"
	"sync/atomic"
	"time"

	"github.com/junegunn/fzf/src/util"
)

// MatchRequest represents a search request
type MatchRequest struct {
	chunks      []*Chunk
	pattern     *Pattern
	query       string
	headerLines int32
	final       bool
	sort        bool
	revision    revision
	generation  uint64
}

type MatchResult struct {
	merger      *Merger
	passMerger  *Merger
	cancelled   bool
	query       string
	headerLines int32
}

func (mr MatchResult) cacheable() bool {
	return mr.merger != nil && mr.merger.cacheable()
}

func (mr MatchResult) final() bool {
	return mr.merger != nil && mr.merger.final
}

// Matcher is responsible for performing search
type Matcher struct {
	cache          *ChunkCache
	patternBuilder func([]rune) *Pattern
	sort           bool
	tac            bool
	eventBox       *util.EventBox
	reqBox         *util.EventBox
	partitions     int
	slab           []*util.Slab
	sortBuf        [][]Result
	mergerCache    map[string]MatchResult
	revision       revision
	scanMutex      sync.Mutex
	generation     atomic.Uint64
}

const reqMatch util.EventType = 0

// NewMatcher returns a new Matcher
func NewMatcher(cache *ChunkCache, patternBuilder func([]rune) *Pattern,
	sort bool, tac bool, eventBox *util.EventBox, revision revision, threads int) *Matcher {
	partitions := runtime.NumCPU()
	if threads > 0 {
		partitions = threads
	}
	return &Matcher{
		cache:          cache,
		patternBuilder: patternBuilder,
		sort:           sort,
		tac:            tac,
		eventBox:       eventBox,
		reqBox:         util.NewEventBox(),
		partitions:     partitions,
		slab:           make([]*util.Slab, partitions),
		sortBuf:        make([][]Result, partitions),
		mergerCache:    make(map[string]MatchResult),
		revision:       revision}
}

// Loop puts Matcher in action
func (m *Matcher) Loop() {
	prevCount := 0

	for {
		var request MatchRequest

		stop := false
		m.reqBox.Wait(func(events *util.Events) {
			_, stop = (*events)[reqQuit]
			if !stop {
				request = (*events)[reqMatch].(MatchRequest)
			}
			events.Clear()
		})
		if stop {
			break
		}

		patternString := request.pattern.AsString()
		var result MatchResult
		count := CountItems(request.chunks)

		// During reload-sync the same snapshot can be searched with new fields.
		if count != prevCount || request.sort != m.sort || request.revision != m.revision || request.pattern.cache != m.cache {
			prevCount = count
			m.sort = request.sort
			m.mergerCache = make(map[string]MatchResult)
			m.cache = request.pattern.cache
			if !request.revision.compatible(m.revision) {
				m.cache.Clear()
			}
			m.revision = request.revision
		} else if cached, found := m.mergerCache[patternString]; found && cached.final() == request.final {
			result = cached
		}

		if result.merger == nil {
			m.scanMutex.Lock()
			result = m.scan(request)
			m.scanMutex.Unlock()
			// Not on a cached merger, which the terminal may be reading. It
			// already has the same value.
			if result.merger != nil {
				result.merger.final = request.final
			}
		}

		if !result.cancelled && request.generation == m.generation.Load() {
			if result.cacheable() {
				m.mergerCache[patternString] = result
			}
			// Different inputs can share a normalized pattern and cached result.
			result.query = request.query
			result.headerLines = request.headerLines
			m.eventBox.Set(EvtSearchFin, result)
		}
	}
}

type partialResult struct {
	index   int
	matches []Result
}

func (m *Matcher) scan(request MatchRequest) MatchResult {
	if request.generation != m.generation.Load() {
		return MatchResult{cancelled: true}
	}
	startedAt := time.Now()

	numChunks := len(request.chunks)
	if numChunks == 0 {
		m := EmptyMerger(request.revision)
		return MatchResult{merger: m, passMerger: m}
	}
	pattern := request.pattern
	passMerger := PassMerger(&request.chunks, m.tac, request.revision, pattern.startIndex)
	if pattern.IsEmpty() {
		return MatchResult{merger: passMerger, passMerger: passMerger}
	}

	minIndex := request.chunks[0].items[0].Index()
	maxIndex := request.chunks[numChunks-1].lastIndex(minIndex)
	cancelled := util.NewAtomicBool(false)

	numWorkers := min(m.partitions, numChunks)
	var nextChunk atomic.Int32
	resultChan := make(chan partialResult, numWorkers)
	countChan := make(chan int, numChunks)
	waitGroup := sync.WaitGroup{}

	for idx := range numWorkers {
		waitGroup.Add(1)
		if m.slab[idx] == nil {
			m.slab[idx] = util.MakeSlab(slab16Size, slab32Size)
		}
		go func(idx int, slab *util.Slab) {
			defer waitGroup.Done()
			var matches []Result
			for {
				ci := int(nextChunk.Add(1)) - 1
				if ci >= numChunks {
					break
				}
				chunkMatches := request.pattern.Match(request.chunks[ci], slab)
				matches = append(matches, chunkMatches...)
				if cancelled.Get() {
					return
				}
				countChan <- len(chunkMatches)
			}
			if m.sort && request.pattern.sortable {
				m.sortBuf[idx] = radixSortResults(matches, m.tac, m.sortBuf[idx])
			}
			resultChan <- partialResult{idx, matches}
		}(idx, m.slab[idx])
	}

	wait := func() bool {
		cancelled.Set(true)
		waitGroup.Wait()
		return true
	}

	count := 0
	matchCount := 0
	for matchesInChunk := range countChan {
		count++
		matchCount += matchesInChunk

		if count == numChunks {
			break
		}

		if request.generation != m.generation.Load() {
			return MatchResult{cancelled: wait()}
		}

		m.reportProgress(startedAt, count, numChunks)
	}

	partialResults := make([][]Result, numWorkers)
	for range numWorkers {
		partialResult := <-resultChan
		partialResults[partialResult.index] = partialResult.matches
	}
	merger := NewMerger(pattern, partialResults, m.sort && request.pattern.sortable, m.tac, request.revision, minIndex, maxIndex)
	return MatchResult{merger: merger, passMerger: passMerger}
}

func (m *Matcher) reportProgress(startedAt time.Time, count, total int) {
	if time.Since(startedAt) > progressMinDuration {
		// The coordinator can hold the event box while waiting for
		// CancelScan. Never wait for it while holding scanMutex.
		m.eventBox.TrySet(EvtSearchProgress, float32(count)/float32(total))
	}
}

// Reset is called to interrupt/signal the ongoing search
func (m *Matcher) Reset(chunks []*Chunk, patternRunes []rune, cancel bool, final bool, sort bool, revision revision) {
	m.reset(MatchRequest{chunks: chunks, final: final, sort: sort, revision: revision}, patternRunes, cancel)
}

func (m *Matcher) reset(request MatchRequest, patternRunes []rune, cancel bool) {
	request.pattern = m.patternBuilder(patternRunes)
	request.query = string(patternRunes)

	// Reader updates and user searches replace each other in arrival order.
	// A reader update must preserve any pending cancellation without itself
	// interrupting a scan every time more input arrives.
	if cancel {
		m.generation.Add(1)
	}
	request.generation = m.generation.Load()
	m.reqBox.Set(reqMatch, request)
}

// CancelScan cancels any in-flight scan, waits for it to finish,
// and prevents new scans from starting until ResumeScan is called.
// This is used to safely mutate shared items (e.g., during with-nth changes).
func (m *Matcher) CancelScan() {
	m.generation.Add(1)
	m.scanMutex.Lock()
}

// ResumeScan allows scans to proceed again after CancelScan.
func (m *Matcher) ResumeScan() {
	m.scanMutex.Unlock()
}

func (m *Matcher) Stop() {
	m.reqBox.Set(reqQuit, nil)
}
