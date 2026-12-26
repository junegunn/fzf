// Package fzf implements fzf, a command-line fuzzy finder.
package fzf

import (
	"fmt"
	"math"
	"os"
	"sync"
	"time"

	"github.com/junegunn/fzf/src/tui"
	"github.com/junegunn/fzf/src/util"
)

/*
Reader   -> EvtReadFin
Reader   -> EvtReadNew        -> Matcher  (restart)
Terminal -> EvtSearchNew      -> Matcher  (restart)
Matcher  -> EvtSearchProgress -> Terminal (update info)
Matcher  -> EvtSearchFin      -> Terminal (update list)
*/

type revision struct {
	major int
	minor int
}

func (r *revision) bumpMajor() {
	r.major++
	r.minor = 0
}

func (r *revision) bumpMinor() {
	r.minor++
}

func (r revision) compatible(other revision) bool {
	return r.major == other.major
}

func (r revision) after(other revision) bool {
	return r.major > other.major || r.major == other.major && r.minor > other.minor
}

func buildItemTransformer(opts *Options) func(*Item) string {
	if opts.AcceptNth != nil {
		fn := opts.AcceptNth(opts.Delimiter)
		return func(item *Item) string {
			return item.acceptNth(opts.Ansi, opts.Delimiter, fn)
		}
	}
	return func(item *Item) string {
		return item.AsString(opts.Ansi)
	}
}

// Run starts fzf
func Run(opts *Options) (int, error) {
	if opts.Filter == nil {
		if opts.useTmux() {
			return runTmux(os.Args, opts)
		}
		if opts.useZellij() {
			return runZellij(os.Args, opts)
		}

		if needWinpty(opts) {
			return runWinpty(os.Args, opts)
		}
	}

	if err := postProcessOptions(opts); err != nil {
		return ExitError, err
	}

	defer util.RunAtExitFuncs()

	// Output channel given
	if opts.Output != nil {
		opts.Printer = func(str string) {
			opts.Output <- str
		}
	}

	sort := opts.Sort > 0
	sortCriteria = opts.Criteria
	if opts.HeaderLines > math.MaxInt32 {
		opts.HeaderLines = math.MaxInt32
	}

	// Event channel
	eventBox := util.NewEventBox()

	// ANSI code processor
	ansiProcessor := func(data []byte) (util.Chars, *[]ansiOffset) {
		return util.ToChars(data), nil
	}

	var lineAnsiState, prevLineAnsiState *ansiState
	if opts.Ansi {
		ansiProcessor = func(data []byte) (util.Chars, *[]ansiOffset) {
			prevLineAnsiState = lineAnsiState
			trimmed, offsets, newState := extractColor(byteString(data), lineAnsiState, nil)
			lineAnsiState = newState

			// Full line background is found. Add a special marker.
			if offsets != nil && newState != nil && len(*offsets) > 0 && newState.lbg >= 0 {
				marker := (*offsets)[len(*offsets)-1]
				marker.offset[0] = marker.offset[1]
				marker.color.bg = newState.lbg
				marker.color.attr = marker.color.attr | tui.FullBg
				newOffsets := append(*offsets, marker)
				offsets = &newOffsets

				// Reset the full-line background color
				lineAnsiState.lbg = -1
			}
			return util.ToChars(stringBytes(trimmed)), offsets
		}
	}

	// Chunk list
	cache := NewChunkCache()
	var chunkList *ChunkList
	var itemIndex int32
	// transformItem applies with-nth transformation to an item's raw data.
	// It handles ANSI token propagation using prevLineAnsiState for cross-line continuity.
	transformItem := func(data []byte, transformer func([]Token, int32) string, index int32) (util.Chars, *[]ansiOffset) {
		if transformer == nil {
			return ansiProcessor(data)
		}
		tokens := Tokenize(byteString(data), opts.Delimiter)
		if opts.Ansi && len(tokens) > 1 {
			var ansiState *ansiState
			if prevLineAnsiState != nil {
				ansiStateDup := *prevLineAnsiState
				ansiState = &ansiStateDup
			}
			for _, token := range tokens {
				prevAnsiState := ansiState
				_, _, ansiState = extractColor(token.text.ToString(), ansiState, nil)
				if prevAnsiState != nil {
					token.text.Prepend("\x1b[m" + prevAnsiState.ToString())
				} else {
					token.text.Prepend("\x1b[m")
				}
			}
		}
		transformed := transformer(tokens, index)
		text, colors := ansiProcessor(stringBytes(transformed))

		// We should not trim trailing whitespaces with background colors
		var maxColorOffset int32
		if colors != nil {
			for _, ansi := range *colors {
				if ansi.color.bg >= 0 {
					maxColorOffset = max(maxColorOffset, ansi.offset[1])
				}
			}
		}
		text.TrimTrailingWhitespaces(int(maxColorOffset))
		return text, colors
	}

	var nthTransformer func([]Token, int32) string
	if opts.WithNth == nil {
		chunkList = NewChunkList(cache, func(item *Item, data []byte) bool {
			item.text, item.colors = ansiProcessor(data)
			item.text.Index = itemIndex
			itemIndex++
			return true
		})
	} else {
		nthTransformer = opts.WithNth(opts.Delimiter)
		chunkList = NewChunkList(cache, func(item *Item, data []byte) bool {
			item.text, item.colors = transformItem(data, nthTransformer, itemIndex)
			item.text.Index = itemIndex
			item.origText = &data
			itemIndex++
			return true
		})
	}

	// Process executor
	executor := util.NewExecutor(opts.WithShell)

	// Terminal I/O
	var terminal *Terminal
	var err error
	currentCommand := &reloadCommand{command: opts.extractReloadOnStart()}
	if opts.Filter == nil {
		terminal, err = NewTerminal(opts, eventBox, executor)
		if err != nil {
			return ExitError, err
		}
		if currentCommand.command != "" {
			currentCommand.command, currentCommand.tempFiles = terminal.replacePlaceholderInInitialCommand(currentCommand.command)
			currentCommand.environ = terminal.environ()
		}
	}

	// Reader
	streamingFilter := opts.Filter != nil && !sort && !opts.Tac && !opts.Sync && opts.Tail == 0 && opts.Bench == 0
	var reader *Reader
	var ingestionStart time.Time
	if !streamingFilter {
		chunkList.tail, chunkList.headerLines = opts.Tail, opts.HeaderLines
		reader = NewReader(chunkList.Push, eventBox, executor, opts.ReadZero, opts.Filter == nil)

		ingestionStart = time.Now()
		readyChan := make(chan bool)
		go reader.ReadSource(opts.Input, opts.WalkerRoot, opts.WalkerOpts, opts.WalkerSkip, currentCommand.command, currentCommand.environ, readyChan)
		<-readyChan
	}

	// Matcher
	forward := true
	withPos := false
	for idx := len(opts.Criteria) - 1; idx > 0; idx-- {
		switch opts.Criteria[idx] {
		case byChunk:
			withPos = true
		case byEnd:
			forward = false
		case byBegin:
			forward = true
		case byPathname:
			withPos = true
			forward = false
		}
	}

	nth := opts.Nth
	var appliedWithNth *withNthSpec
	inputRevision := revision{}
	snapshotRevision := revision{}
	patternCache := make(map[string]*Pattern)
	var excluded exclusions
	clearExclusions := func() {
		if len(excluded.indices) > 0 {
			patternCache = make(map[string]*Pattern)
		}
		excluded = exclusions{}
	}
	headerLines := int32(opts.HeaderLines)
	headerUpdated := false
	searchChunks := func(snapshot chunkSnapshot) []*Chunk {
		if opts.Tail > 0 {
			return snapshot.body(int(headerLines))
		}
		return snapshot.chunks
	}
	patternBuilder := func(runes []rune) *Pattern {
		startIndex := headerLines
		if opts.Tail > 0 {
			startIndex = 0 // searchChunks already removed the header
		}
		return BuildPattern(chunkList.cache, patternCache,
			opts.Fuzzy, opts.FuzzyAlgo, opts.Extended, opts.Case, opts.Normalize, forward, withPos,
			opts.Filter == nil, nth, opts.Delimiter, inputRevision, runes, excluded.indices, startIndex)
	}
	matcher := NewMatcher(cache, patternBuilder, sort, opts.Tac, eventBox, inputRevision, opts.Threads)

	// Filtering mode
	if opts.Filter != nil {
		if opts.PrintQuery {
			opts.Printer(*opts.Filter)
		}

		pattern := patternBuilder([]rune(*opts.Filter))

		transformer := buildItemTransformer(opts)

		found := false
		if streamingFilter {
			slab := util.MakeSlab(slab16Size, slab32Size)
			mutex := sync.Mutex{}
			reader := NewReader(
				func(runes []byte) bool {
					item := Item{}
					if chunkList.trans(&item, runes) {
						if item.Index() < headerLines {
							return false
						}
						mutex.Lock()
						if result, _, _ := pattern.MatchItem(&item, false, slab); result.item != nil {
							opts.Printer(transformer(&item))
							found = true
						}
						mutex.Unlock()
					}
					return false
				}, eventBox, executor, opts.ReadZero, false)
			reader.ReadSource(opts.Input, opts.WalkerRoot, opts.WalkerOpts, opts.WalkerSkip, currentCommand.command, currentCommand.environ, nil)
		} else {
			eventBox.Unwatch(EvtReadNew)
			eventBox.WaitFor(EvtReadFin)
			ingestionTime := time.Since(ingestionStart)

			list, _ := chunkList.snapshot(opts.Tail)
			snapshot := searchChunks(list)

			if opts.Bench > 0 {
				// Benchmark mode: repeat scan for the given duration
				totalItems := CountItems(snapshot)
				var matchCount int
				var times []time.Duration
				deadline := time.Now().Add(opts.Bench)
				for time.Now().Before(deadline) {
					cache.Clear()
					start := time.Now()
					result := matcher.scan(MatchRequest{
						chunks:  snapshot,
						pattern: pattern})
					times = append(times, time.Since(start))
					matchCount = result.merger.Length()
				}
				// Print stats
				var total time.Duration
				minD, maxD := times[0], times[0]
				for _, d := range times {
					total += d
					if d < minD {
						minD = d
					}
					if d > maxD {
						maxD = d
					}
				}
				avg := total / time.Duration(len(times))
				selectivity := float64(matchCount) / float64(totalItems) * 100
				fmt.Printf("  %d iterations  avg: %.2fms  min: %.2fms  max: %.2fms  total: %.2fs  items: %d  matches: %d (%.2f%%)  ingestion: %.2fms\n",
					len(times),
					float64(avg.Microseconds())/1000,
					float64(minD.Microseconds())/1000,
					float64(maxD.Microseconds())/1000,
					total.Seconds(),
					totalItems, matchCount, selectivity,
					float64(ingestionTime.Microseconds())/1000)
				return ExitOk, nil
			}

			result := matcher.scan(MatchRequest{
				chunks:  snapshot,
				pattern: pattern})
			for i := 0; i < result.merger.Length(); i++ {
				opts.Printer(transformer(result.merger.Get(i).item))
				found = true
			}
		}
		if found {
			return ExitOk, nil
		}
		return ExitNoMatch, nil
	}

	// Synchronous search
	if opts.Sync {
		eventBox.Unwatch(EvtReadNew)
		eventBox.WaitFor(EvtReadFin)
	}

	// Go interactive
	go matcher.Loop()
	defer matcher.Stop()

	// Handling adaptive height
	maxFit := 0 // Maximum number of items that can fit on screen
	heightUnknown := opts.Height.auto
	if heightUnknown {
		maxFit, _ = terminal.MaxFitAndPad()
	}
	deferred := opts.Select1 || opts.Exit0 || opts.Sync
	go terminal.Loop()
	if !deferred && !heightUnknown {
		// Start right away
		terminal.startChan <- -1
	}

	// Event coordination
	reading := true
	ticks := 0
	startTick := 0
	var nextCommand *reloadCommand
	eventBox.Watch(EvtReadNew)
	var snapshot chunkSnapshot
	query := []rune{}
	determine := func(final bool) {
		if heightUnknown {
			items := max(0, snapshot.count()-int(headerLines))
			if items >= maxFit || final {
				deferred = false
				heightUnknown = false
				terminal.startChan <- items
			}
		} else if deferred {
			deferred = false
			terminal.startChan <- -1
		}
	}

	useSnapshot := false
	restart := func(command *reloadCommand) {
		if !useSnapshot {
			clearExclusions()
		}
		reading = true
		headerUpdated = false
		startTick = ticks
		chunkList.Clear()
		lineAnsiState, prevLineAnsiState = nil, nil
		itemIndex = 0
		inputRevision.bumpMajor()
		readyChan := make(chan bool)
		currentCommand = command
		go reader.restart(command, readyChan)
		<-readyChan
	}

	resetMatcher := func(cancel bool) {
		paused, input := terminal.Input()
		if !paused {
			query = input
		}
		matcher.reset(MatchRequest{
			chunks: searchChunks(snapshot), headerLines: headerLines,
			final: !reading, sort: sort, revision: snapshotRevision,
		}, query, cancel)
	}

	exitCode := ExitOk
	stop := false
	for {
		delay := true
		ticks++
		eventBox.Wait(func(events *util.Events) {
			if value, quit := (*events)[EvtQuit]; quit {
				signal := value.(quitSignal)
				if reading {
					// Stop child processes, but don't let an outstanding read
					// close fd 0 after become has replaced it with the tty.
					reader.terminate(signal.code != ExitBecome)
				}
				// The reader may not get another turn before fzf exits.
				currentCommand.cleanup()
				nextCommand.cleanup()
				if pending, ok := (*events)[EvtSearchNew].(searchRequest); ok {
					pending.command.cleanup()
				}
				exitCode, err = signal.code, signal.err
				stop = true
				return
			}
			if _, fin := (*events)[EvtReadFin]; fin {
				delete(*events, EvtReadNew)
				currentCommand.cleanup()
				currentCommand = nil
			}
			for evt, value := range *events {
				switch evt {
				case EvtReadNew, EvtReadFin:
					if evt == EvtReadFin && nextCommand != nil {
						restart(nextCommand)
						nextCommand = nil
						break
					} else {
						reading = reading && evt == EvtReadNew
					}
					if useSnapshot && evt == EvtReadFin { // reload-sync
						clearExclusions()
						useSnapshot = false
					}
					if !useSnapshot {
						if !snapshotRevision.compatible(inputRevision) {
							query = []rune{}
						}
						var changed bool
						snapshot, changed = chunkList.snapshot(opts.Tail)
						if changed {
							inputRevision.bumpMinor()
						}
						snapshotRevision = inputRevision
					}
					total := snapshot.count()
					terminal.UpdateCount(max(0, total-int(headerLines)), !reading, value.(*string))
					if !useSnapshot && headerLines > 0 && !headerUpdated {
						terminal.UpdateHeader(snapshot.header(int(headerLines)))
						headerUpdated = total >= int(headerLines)
					}
					if heightUnknown && !deferred {
						determine(!reading)
					}
					if !useSnapshot || evt == EvtReadFin {
						resetMatcher(false)
					}

				case EvtSearchNew:
					var command *reloadCommand
					var changed bool
					headerLinesChanged := false
					withNthChanged := false
					switch val := value.(type) {
					case searchRequest:
						sort = val.sort
						command = val.command
						changed = val.changed
						bump := false
						// Exclusions belong to the list the user is searching.
						listRevision := inputRevision
						if useSnapshot {
							listRevision = snapshotRevision
						}
						if val.excluded.version != excluded.version && val.revision.compatible(listRevision) {
							excluded = val.excluded
							bump = true
						}
						if !compareRanges(val.nth, nth) {
							// Change nth and clear caches
							nth = val.nth
							bump = true
						}
						if val.headerLines != headerLines {
							headerLines = val.headerLines
							headerUpdated = false
							headerLinesChanged = true
							// A coalesced reload can skip the search below, and
							// with zero header lines EOF won't update the header.
							if headerLines == 0 {
								terminal.UpdateHeader(nil)
							}
							bump = true
						}
						// Each change creates a new immutable spec, so ordinary
						// searches can reuse it without transforming the list again.
						withNthChanged = val.withNth != nil && val.withNth != appliedWithNth
						previous := snapshotRevision
						if bump || withNthChanged {
							patternCache = make(map[string]*Pattern)
							// An old scan can still finish a chunk. Give new patterns
							// their own cache so late writes cannot hide matches.
							chunkList.resetSearch(int(headerLines))
							inputRevision.bumpMinor()
							// A search can still use the old input during reload-sync.
							snapshotRevision.bumpMinor()
							changed = true
						}
						if withNthChanged {
							appliedWithNth = val.withNth
							newTransformer := val.withNth.fn
							// Cancel any in-flight scan and block the terminal from reading
							// items before mutating them in-place. Snapshot shares middle
							// chunk pointers, so the matcher and terminal can race with us.
							matcher.CancelScan()
							terminal.PauseRendering()
							transform := func(items chunkSnapshot) {
								lineAnsiState, prevLineAnsiState = nil, nil
								items.forEachItem(func(item *Item) {
									text, colors := transformItem(*item.origText, newTransformer, item.Index())
									item.text.SetText(text)
									item.colors = colors
									item.transformed = nil
								})
							}
							keepSnapshot := useSnapshot || command != nil
							sameInput := snapshotRevision.compatible(inputRevision)
							chunkList.withItems(func(input chunkSnapshot) {
								// During reload-sync the old list is still searchable.
								// Transform the reader's input last so ANSI can continue.
								if keepSnapshot && !sameInput {
									transform(snapshot)
								}
								transform(input)
								nthTransformer = newTransformer
							})
							if keepSnapshot && sameInput {
								// Refresh any partial last chunk copied by the
								// snapshot before a reload clears the reader.
								snapshot, _ = chunkList.snapshot(opts.Tail)
							}
							// Results from the previous search can still be in flight.
							terminal.beforeWithNth = &previous
							terminal.ResumeRendering()
							matcher.ResumeScan()
						}
						if command != nil {
							useSnapshot = command.sync
						}
					}
					if command != nil {
						if reading {
							reader.terminate(true)
							nextCommand.cleanup()
							nextCommand = command
						} else {
							restart(command)
						}
					}
					if !changed {
						break
					}
					if !useSnapshot {
						newSnapshot, changed := chunkList.snapshot(opts.Tail)
						if changed {
							inputRevision.bumpMinor()
						}
						// We want to avoid showing empty list when reload is triggered
						// and the query string is changed at the same time i.e. command != nil && changed
						if command == nil || newSnapshot.count() > 0 {
							// Keep the paused query across minor changes such as exclusions.
							// Only a reload replaces the input.
							if !snapshotRevision.compatible(inputRevision) {
								query = []rune{}
							}
							snapshot = newSnapshot
							snapshotRevision = inputRevision
						}
					}
					if headerLinesChanged {
						// During reload-sync we're still showing the previous input.
						snapshot.trimHeader(int(headerLines))
						terminal.UpdateCount(max(0, snapshot.count()-int(headerLines)), !reading, nil)
					}
					if (headerLinesChanged || withNthChanged) && headerLines > 0 {
						terminal.UpdateHeader(snapshot.header(int(headerLines)))
					}
					resetMatcher(true)
					delay = false

				case EvtSearchProgress:
					switch val := value.(type) {
					case float32:
						terminal.UpdateProgress(val)
					}

				case EvtSearchFin:
					switch val := value.(type) {
					case MatchResult:
						merger := val.merger
						if deferred {
							count := merger.Length()
							if opts.Select1 && count > 1 || opts.Exit0 && !opts.Select1 && count > 0 {
								determine(merger.final)
							} else if merger.final {
								if opts.Exit0 && count == 0 || opts.Select1 && count == 1 {
									if opts.PrintQuery {
										opts.Printer(opts.Query)
									}
									if len(opts.Expect) > 0 {
										opts.Printer("")
									}
									transformer := buildItemTransformer(opts)
									for i := range count {
										opts.Printer(transformer(merger.Get(i).item))
									}
									if count == 0 {
										exitCode = ExitNoMatch
									}
									stop = true
									return
								}
								determine(merger.final)
							}
						}
						terminal.UpdateList(val)
					}
				}
			}
			events.Clear()
		})
		if stop {
			break
		}
		if delay && reading {
			dur := util.Constrain(
				time.Duration(ticks-startTick)*coordinatorDelayStep,
				0, coordinatorDelayMax)
			time.Sleep(dur)
		}
	}
	if exitCode == ExitBecome && terminal.become != nil {
		// Reap killed children before exec. On macOS, a SIGCHLD during
		// exec can terminate the replacement shell before it starts.
		if !util.IsWindows() {
			reader.cmdWait.Wait()
			terminal.cmdWait.Wait()
		}
		terminal.become()
	}
	return exitCode, err
}
