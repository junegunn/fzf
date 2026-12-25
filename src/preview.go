package fzf

import (
	"bufio"
	"strings"
	"sync"
	"time"

	"github.com/junegunn/fzf/src/tui"
	"github.com/junegunn/fzf/src/util"
)

// Coalesce default refreshes until the end of a binding, but start
// the preview before a synchronous command that may depend on it.
type previewRefresh int

const (
	noRefresh previewRefresh = iota
	refreshPending
	refreshStarted
)

// Each pane owns its command, output, scroll position and drawing state.
// Only the render loop writes to the terminal.
type previewPane struct {
	// The render loop coalesces updates by event type. Give each pane
	// distinct keys so a fast preview cannot overwrite the other's output.
	displayEvent, delayedEvent util.EventType
	generation                 uint64 // Invalidates late output when a preview is discarded.
	index                      int32
	listVersion                int64
	query, resultQuery         string
	merger                     *Merger
	refresh                    previewRefresh
	refreshOnWait              bool
	oneOff                     *action // Queued until adjacent preview actions have opened their windows.

	term           *Terminal
	active         bool // Runs a command, including at size zero, in the current layout.
	windowType     tui.WindowType
	color          *tui.ColorPair
	labelColor     *tui.ColorPair
	scrollbar      string
	scrollbarColor *tui.ColorPair
	spinnerColor   *tui.ColorPair

	initialOpts   previewOpts
	opts          previewOpts
	activeOpts    *previewOpts
	forced        bool // A one-off preview can open a pane without a default command.
	wrapSign      string
	wrapSignWidth int
	label         labelPrinter
	labelLen      int
	labelOpts     labelOpts
	output        previewer
	rendered      previewed
	window        tui.Window
	border        tui.Window
	requests      *util.EventBox
	cancel        chan struct{}

	cmdMutex sync.Mutex
	running  runningCmd
}

// The accepted preview output and the user's scroll position.
type previewer struct {
	previewResult
	offset        int  // Requested line, before clamping to the visible body
	offsetPending bool // Waiting for a window, the header, or the requested line
	following     resumableState
	contentEnd    int // One past the last non-blank line in the measured output
	scrollKey     previewScrollKey
	scroll        previewScroll
}

// State of the last draw. Scroll actions can run before the next draw.
type previewed struct {
	version    int64
	numLines   int
	offset     int // First visible body line
	filled     bool
	image      bool
	wipe       bool
	wireframe  bool
	scrollable bool
	bar        []bool
}

type eachLine struct {
	line string
	err  error
}

type previewRequest struct {
	canceled   <-chan struct{}
	generation uint64
	template   string
	list       [3][]*Item // current, select, and all matched items
	env        []string
	query      string
	lastAction action
	prompt     string
}

type previewEvent struct {
	pane       *previewPane
	generation uint64
	result     previewResult
}

type previewResult struct {
	version int64
	lines   []string
	item    *Item
	cleared bool
	spinner string
}

func (pane *previewPane) init(t *Terminal, opts previewOpts, label labelOpts, box *util.EventBox) {
	pane.term = t
	pane.index, pane.listVersion = minItem.Index(), -1
	if pane == &t.primary {
		pane.windowType = tui.WindowPreview
		pane.color, pane.labelColor = &tui.ColPreview, &tui.ColPreviewLabel
		pane.scrollbarColor, pane.spinnerColor = &tui.ColPreviewScrollbar, &tui.ColPreviewSpinner
		pane.displayEvent, pane.delayedEvent = reqPreviewDisplay, reqPreviewDelayed
	} else {
		pane.windowType = tui.WindowPreview2
		pane.color, pane.labelColor = &tui.ColPreview2, &tui.ColPreview2Label
		pane.scrollbarColor, pane.spinnerColor = &tui.ColPreview2Scrollbar, &tui.ColPreview2Spinner
		pane.displayEvent, pane.delayedEvent = reqPreview2Display, reqPreview2Delayed
	}
	pane.opts = opts.clone()
	pane.initialOpts = pane.opts
	pane.activeOpts = &pane.opts
	pane.labelOpts = label
	pane.requests = box
}

// Run one command at a time, coalescing requests while the previous
// process is being cancelled.
func (pane *previewPane) run() {
	t := pane.term
	var version int64
	for {
		var request previewRequest
		var stop bool
		pane.requests.Wait(func(events *util.Events) {
			_, stop = (*events)[reqQuit]
			if !stop {
				request = (*events)[reqPreviewEnqueue].(previewRequest)
			}
			events.Clear()
		})
		if stop {
			return
		}
		// A request can be canceled while queued behind another command
		// or before the interface is activated.
		select {
		case <-request.canceled:
			continue
		default:
		}
		send := func(event util.EventType, result previewResult) {
			t.reqBox.Set(event, previewEvent{pane, request.generation, result})
		}
		version++
		// Clear the output if there is no match.
		if request.list[0] != nil {
			// Serialize file creation and process startup with shutdown. A
			// request can already have left the queue when fzf quits.
			pane.cmdMutex.Lock()
			if pane.requests.Peek(reqQuit) {
				pane.cmdMutex.Unlock()
				return
			}
			// Not t.replacePlaceholder, which reads fields the main loop writes
			command, tempFiles := replacePlaceholder(replacePlaceholderParams{
				template:   request.template,
				stripAnsi:  t.ansi,
				delimiter:  t.delimiter,
				printsep:   t.printsep,
				query:      request.query,
				allItems:   request.list,
				lastAction: request.lastAction,
				prompt:     request.prompt,
				executor:   t.executor,
			})
			cmd := t.executor.ExecCommand(command, true)
			cmd.Env = request.env

			out, err := cmd.StdoutPipe()
			if err == nil {
				cmd.Stderr = cmd.Stdout
				err = cmd.Start()
			}
			if err != nil {
				removeFiles(tempFiles)
			} else {
				pane.running = runningCmd{cmd, tempFiles}
			}
			pane.cmdMutex.Unlock()
			if err == nil {
				reader := bufio.NewReader(out)
				eofChan := make(chan bool)
				finishChan := make(chan bool, 1)
				reapChan := make(chan bool)
				lineChan := make(chan eachLine)
				// Goroutine 1 reads process output
				go func() {
					for {
						line, err := reader.ReadString('\n')
						lineChan <- eachLine{line, err}
						if err != nil {
							break
						}
					}
					eofChan <- true
				}()

				// Goroutine 2 periodically requests rendering
				rendered := util.NewAtomicBool(false)
				commandVersion := version
				go func() {
					lines := []string{}
					spinner := makeSpinner(t.unicode)
					spinnerIndex := -1 // Delay initial rendering by an extra tick
					ticker := time.NewTicker(previewChunkDelay)
					display := func(spin string) {
						send(pane.displayEvent, previewResult{
							version: version, lines: lines, item: request.list[0][0],
							cleared: version != commandVersion, spinner: spin,
						})
						rendered.Set(true)
					}
				Loop:
					for {
						select {
						case <-ticker.C:
							if len(lines) > 0 {
								if spinnerIndex >= 0 {
									display(spinner[spinnerIndex%len(spinner)])
								}
								spinnerIndex++
							}
						case eachLine := <-lineChan:
							line := eachLine.line
							err := eachLine.err
							if len(line) > 0 {
								clearIndex := strings.Index(line, clearCode)
								if clearIndex >= 0 {
									lines = []string{}
									line = line[clearIndex+len(clearCode):]
									// A clear starts a fresh frame at the top.
									version++
								}
								if split := t.splitOnIND(line); split != nil {
									lines = append(lines, split...)
								} else {
									lines = append(lines, line)
								}
							}
							if err != nil {
								display("")
								break Loop
							}
						}
					}
					ticker.Stop()
					reapChan <- true
				}()

				// Goroutine 3 is responsible for cancelling running preview command
				go func(version int64) {
					timer := time.NewTimer(previewDelayed)
					canceled := request.canceled
					var grace <-chan time.Time
				Loop:
					for {
						select {
						case <-timer.C:
							send(pane.delayedEvent, previewResult{version: version})
						case <-canceled:
							// Give a command without visible output a chance
							// to finish, but remain interruptible on exit.
							if rendered.Get() {
								pane.killCommand()
								break Loop
							}
							timer.Stop()
							canceled = nil
							grace = time.After(previewCancelWait)
						case <-grace:
							pane.killCommand()
							break Loop
						case <-finishChan:
							break Loop
						}
					}
					timer.Stop()
					reapChan <- true
				}(commandVersion)

				<-eofChan  // Goroutine 1 finished
				cmd.Wait() // NOTE: We should not call Wait before EOF
				pane.finishCommand()
				finishChan <- true // Tell Goroutine 3 to stop
				<-reapChan         // Goroutine 2 and 3 finished
				<-reapChan
			} else {
				// Failed to start the command. Report the error immediately.
				send(pane.displayEvent, previewResult{version: version, lines: []string{err.Error()}})
			}
		} else {
			send(pane.displayEvent, previewResult{version: version})
		}
	}
}

// Cancellation can be asynchronous. Keep the files until cmd.Wait returns.
func (pane *previewPane) killCommand() {
	pane.cmdMutex.Lock()
	defer pane.cmdMutex.Unlock()
	if pane.running.cmd != nil {
		util.KillCommand(pane.running.cmd)
		pane.running.cmd = nil
	}
}

func (pane *previewPane) finishCommand() {
	pane.cmdMutex.Lock()
	defer pane.cmdMutex.Unlock()
	removeFiles(pane.running.tempFiles)
	pane.running = runningCmd{}
}

func (pane *previewPane) stop() {
	if pane.hasPreviewer() {
		// A child may keep the output pipe open. Clean up synchronously
		// on exit without waiting for the reader to reach EOF.
		pane.requests.Set(reqQuit, nil)
		pane.killCommand()
		pane.finishCommand()
	}
}

func (pane *previewPane) cancelPreview() {
	if pane.cancel != nil {
		close(pane.cancel)
		pane.cancel = nil
	}
}

// Cancellation allows a running command to finish. Even if the pane has
// already reopened, that command's output belongs to the old window.
func (pane *previewPane) discard() {
	pane.generation++
	pane.cancelPreview()
	pane.output = previewer{}
	pane.merger = nil
}

func (t *Terminal) secondaryPreview() *previewPane {
	if len(t.previews) < 2 {
		return nil
	}
	return t.previews[1]
}

func (t *Terminal) printPreviews() {
	for _, pane := range t.previews {
		pane.printPreview()
	}
}

func (t *Terminal) printPreviewLabels(redraw bool) {
	for _, pane := range t.previews {
		t.printLabel(pane.border, pane.label, pane.labelOpts, pane.labelLen, pane.borderShape(), redraw)
	}
}

func (pane *previewPane) hasPreviewer() bool {
	return pane.requests != nil
}

// A default or one-off preview can run at size zero without a window.
func (pane *previewPane) shouldRun() bool {
	if !pane.hasPreviewer() || len(pane.opts.command) == 0 && !pane.forced {
		return false
	}
	opts := pane.activeOpts
	return pane.hasPreviewWindow() || opts.size.size == 0 && !opts.hidden
}

func (pane *previewPane) hasPreviewWindow() bool {
	return pane.window != nil
}

// An explicit preview can satisfy the next automatic refresh for the same
// item, list and query. Both loops access this state under the terminal lock.
func (pane *previewPane) enqueue(command string, oneOff bool) {
	t := pane.term
	pane.refreshOnWait = false
	pane.merger = nil
	if command == "" || !pane.active {
		return
	}
	pane.index = t.currentIndex()
	pane.listVersion = t.version
	pane.query, pane.resultQuery = string(t.input), t.resultQuery
	_, list := t.buildPlusList(command, false)
	if !oneOff {
		pane.forced = false
		if list[2] != nil {
			pane.merger = t.merger
		}
	}
	pane.cancelPreview()
	pane.cancel = make(chan struct{})
	pane.requests.Set(reqPreviewEnqueue, previewRequest{
		canceled: pane.cancel, generation: pane.generation,
		template: command, list: list, env: t.environImpl(pane),
		query: pane.query, lastAction: t.lastAction, prompt: t.promptString,
	})
}

func (t *Terminal) previewResultsReady() bool {
	paused, query := t.searchInput()
	return paused || string(query) == t.resultQuery
}

func (pane *previewPane) refreshPreview() bool {
	// A change binding or layout redraw can run before the search catches up.
	if pane.active && !pane.term.previewResultsReady() {
		pane.listVersion = -1
		return false
	}
	pane.enqueue(pane.opts.command, false)
	return true
}

func (pane *previewPane) display(result previewResult) {
	if pane.output.version != result.version {
		// The layout may have changed while the command was running.
		// A clear starts at the top, even without a window.
		offset, pending := 0, false
		if result.item != nil && !result.cleared && !pane.activeOpts.follow {
			offset, pending = pane.evaluateScrollOffset(result)
			// Show a provisional position while the header fills.
			if pending && pane.hasPreviewWindow() && len(result.lines) <= offset {
				return
			}
		}
		pane.output.offsetPending = pending
		pane.output.following.Force(pane.activeOpts.follow)
		pane.output.offset = offset
	} else if pane.output.offsetPending && pane.hasPreviewWindow() {
		// Keep displaying new lines at the current position until
		// the requested line is available.
		if offset, pending := pane.evaluateScrollOffset(result); !pending {
			pane.output.offset = offset
			pane.output.offsetPending = false
		}
	}
	pane.output.previewResult = result
	if pane.hasPreviewWindow() && pane.output.following.Enabled() {
		offset := pane.previewScroll().bottom
		if !pane.activeOpts.wrap {
			// Appending output should not scroll the preview backwards.
			offset = max(pane.output.offset, offset)
		}
		pane.output.offset = offset
	} else {
		pane.output.offset = util.Constrain(pane.output.offset, 0, len(result.lines)-1)
	}
	pane.printPreview()
}

// Split only the rectangle already allocated to the preview. Neither the
// list nor the primary layout threshold depends on the secondary pane.
func (t *Terminal) createPreviewWindows(y, x, width, height int) {
	first := &t.primary
	second := t.secondaryPreview()
	if second != nil {
		opts := second.activeOpts
		position := posDown
		if first.activeOpts.aboveOrBelow() {
			position = posRight
		}
		if opts.position != position {
			opts.position = position
			opts.dragSize = 0
		}
		if !opts.hidden && opts.size.size > 0 && (opts.command != "" || second.forced) {
			w1, h1 := first.minimumSize()
			w2, h2 := second.minimumSize()
			size := opts.size
			if opts.dragSize > 0 {
				size = sizeSpec{float64(opts.dragSize), false}
			}
			// Suppress the second pane if either would have no content cells.
			if position == posRight && width >= w1+w2 && height >= max(h1, h2) {
				n := calculateSize(width, size, w1, w2)
				width -= n
				second.createWindow(y, x+width, n, height)
			} else if position == posDown && height >= h1+h2 && width >= max(w1, w2) {
				n := calculateSize(height, size, h1, h2)
				height -= n
				second.createWindow(y+height, x, width, n)
			}
		}
	}
	first.createWindow(y, x, width, height)
}

func (pane *previewPane) borderShape() tui.BorderShape {
	t := pane.term
	// With two line borders, continue the list separator across the second
	// pane and join its divider to the separator.
	if pane != &t.primary && pane.activeOpts.border == tui.BorderLine && t.primary.activeOpts.border == tui.BorderLine {
		switch t.primary.activeOpts.Border(t.layout) {
		case tui.BorderLeft:
			return tui.BorderJoinLeft
		case tui.BorderRight:
			return tui.BorderJoinRight
		case tui.BorderTop:
			return tui.BorderJoinTop
		case tui.BorderBottom:
			return tui.BorderJoinBottom
		}
	}
	return pane.activeOpts.Border(t.layout)
}

func (pane *previewPane) minimumSize() (int, int) {
	t := pane.term
	shape := pane.borderShape()
	w := 1 + borderColumns(shape, t.borderWidth)
	if len(t.scrollbar) > 0 && !shape.HasRight() {
		w++
	}
	return w, 1 + borderLines(shape)
}

func (pane *previewPane) createWindow(y, x, width, height int) {
	t := pane.term
	shape := pane.borderShape()
	// Even at the same position, another window may have occupied the
	// scrollbar column while this pane was hidden.
	pane.rendered.bar = nil
	pane.border = t.tui.NewWindow(y, x, width, height, pane.windowType, tui.MakeBorderStyle(shape, t.unicode), false)
	if shape.HasLeft() {
		x += 1 + t.borderWidth
	}
	if shape.HasTop() {
		y++
	}
	minWidth, minHeight := pane.minimumSize()
	pane.window = t.tui.NewWindow(y, x, width-minWidth+1, height-minHeight+1, pane.windowType, tui.MakeBorderStyle(tui.BorderNone, t.unicode), true)
	pane.window.SetWrapSign(pane.wrapSign, pane.wrapSignWidth)
	if !pane.active || pane.output.version == 0 {
		pane.window.Erase()
	}
}

// Capture a drag at mouse-down. Moving over the other pane must not
// change the target or turn a scrollbar drag into a resize.
type previewDrag struct {
	pane     *previewPane
	kind     previewDragKind
	y, size  int
	position windowPosition
	area     [2]int
}

type previewDragKind int

const (
	dragText previewDragKind = iota
	dragScrollbar
	dragBorder
)

func (pane *previewPane) dragPosition() windowPosition {
	pos := pane.activeOpts.position
	if pos == posNext {
		if pane.term.layout == layoutReverse {
			return posUp
		}
		return posDown
	}
	return pos
}

func (pane *previewPane) dragSize() int {
	if pane.activeOpts.aboveOrBelow() {
		return pane.window.Height()
	}
	return pane.window.Width()
}

func (t *Terminal) beginPreviewDrag(y, x int) previewDrag {
	if !t.primary.hasPreviewWindow() {
		return previewDrag{}
	}
	for _, pane := range t.previews {
		w := pane.window
		if w == nil {
			continue
		}
		if w.Enclose(y, x) {
			return previewDrag{pane: pane, kind: dragText, y: y}
		}
		if len(t.scrollbar) > 0 && x == w.Left()+w.Width() && w.EncloseY(y) && y-w.Top() >= pane.previewScroll().headerRows {
			return previewDrag{pane: pane, kind: dragScrollbar}
		}
	}
	border := func(pane *previewPane) previewDrag {
		return previewDrag{pane: pane, kind: dragBorder, position: t.primary.dragPosition(), area: [2]int{t.areaColumns, t.areaLines}, size: pane.dragSize()}
	}
	// Either edge of the internal divider resizes the secondary preview.
	inX, inY := t.primary.border.EncloseX(x), t.primary.border.EncloseY(y)
	if second := t.secondaryPreview(); second != nil && second.hasPreviewWindow() {
		b := second.border
		if second.dragPosition() == posDown {
			if inX && (y == b.Top() || y == b.Top()-1) {
				return border(second)
			}
		} else if inY && (x == b.Left() || x == b.Left()-1) {
			return border(second)
		}
		inX, inY = inX || b.EncloseX(x), inY || b.EncloseY(y)
	}
	// The facing list border may be separated from the preview by
	// the input, header or footer. Both resize the whole preview area.
	var hit bool
	switch t.primary.dragPosition() {
	case posUp:
		hit = inX && (y == t.primary.border.Top()+t.primary.border.Height()-1 || t.listBorderShape.HasTop() && y == t.wborder.Top())
	case posDown:
		hit = inX && (y == t.primary.border.Top() || t.listBorderShape.HasBottom() && y == t.wborder.Top()+t.wborder.Height()-1)
	case posLeft:
		hit = inY && (x == t.primary.border.Left()+t.primary.border.Width()-1 || t.listBorderShape.HasLeft() && x == t.wborder.Left())
	case posRight:
		hit = inY && (x == t.primary.border.Left() || t.listBorderShape.HasRight() && x == t.wborder.Left()+t.wborder.Width()-1)
	}
	if hit {
		return border(&t.primary)
	}
	return previewDrag{}
}
