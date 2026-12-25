package tui

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"github.com/junegunn/fzf/src/util"

	"golang.org/x/term"
)

const (
	defaultWidth  = 80
	defaultHeight = 24

	defaultEscDelay = 100
	escPollInterval = 5
	offsetPollTries = 10
	queryTimeout    = 500 * time.Millisecond
	maxInputBuffer  = 1024 * 1024
	escapeLookback  = 256
)

const DefaultTtyDevice string = "/dev/tty"

var offsetRegexp = regexp.MustCompile("\x00?\x1b\\[([0-9]+);([0-9]+)R")
var offsetRegexpBegin = regexp.MustCompile("^\x1b\\[[0-9]+;[0-9]+R")

// Reply to a cursor position query sent with the cursor on the first column.
// A modified F3 key (\e[1;{mod}R) has a modifier of 2 or more in that place.
var firstColumnOffsetRegexp = regexp.MustCompile("\x1b\\[([0-9]+);1R")

// DECRPM reply to the DECRQM query for bracketed paste mode. Ps is 1 or 3 when
// the mode was already set, 2 or 4 when reset, 0 when the terminal does not
// recognize the mode.
var pasteModeRegexp = regexp.MustCompile("\x00?\x1b\\[\\?2004;([0-4])\\$y")
var pasteModeRegexpBegin = regexp.MustCompile("^\x1b\\[\\?2004;[0-4]\\$y")

// A report to ask the terminal for, and the reply to recognize it by.
type termQuery struct {
	seq   string
	reply *regexp.Regexp
}

var offsetQuery = termQuery{"6n", offsetRegexp}
var pasteModeQuery = termQuery{"?2004$p", pasteModeRegexp}

// What we ask the terminal at startup, in the order the queries go out.
// A terminal answers them in that order, so the cursor position query is last
// and also ends the wait: every terminal fzf supports answers it, so once its
// reply arrives, a query still unanswered is one the terminal does not know
// rather than one we stopped waiting for too early.
//
// Terminals that don't support the paste mode query (DECRQM) might leave
// 'p' on the screen. To handle such cases, we query the position before and
// after it, compare them, and clean the artifact if they don't match.
//
// Reference: https://ansicode.eversources.app/en/sequence/decrqm
var startupQueries = []termQuery{offsetQuery, pasteModeQuery, offsetQuery}

func (r *LightRenderer) Bell() {
	r.flushRaw("\a")
}

func (r *LightRenderer) PassThrough(str string) {
	r.queued.WriteString("\x1b7" + str + "\x1b8")
	r.invalidateSGR()
}

func (r *LightRenderer) stderr(str string) {
	r.stderrInternal(str, true, "")
}

const DIM string = "\x1b[2m"
const CR string = DIM + "␍"
const LF string = DIM + "␊"

type getCharResult int

const (
	getCharSuccess getCharResult = iota
	getCharError
	getCharCancelled
)

func (r getCharResult) ok() bool {
	return r == getCharSuccess
}

func (r *LightRenderer) stderrInternal(str string, allowNLCR bool, resetCode string) {
	bytes := []byte(str)
	runes := []rune{}
	for len(bytes) > 0 {
		r, sz := utf8.DecodeRune(bytes)
		nlcr := r == '\n' || r == '\r'
		isC1 := r >= 0x80 && r <= 0x9F
		if (r >= 32 && !isC1) || r == '\x1b' || nlcr {
			if nlcr && !allowNLCR {
				if r == '\r' {
					runes = append(runes, []rune(CR+resetCode)...)
				} else {
					runes = append(runes, []rune(LF+resetCode)...)
				}
			} else if r != utf8.RuneError {
				runes = append(runes, r)
			}
		}
		bytes = bytes[sz:]
	}
	r.queued.WriteString(string(runes))
}

func (r *LightRenderer) csi(code string) string {
	fullcode := "\x1b[" + code
	r.stderr(fullcode)
	return fullcode
}

// setSGR emits the given SGR sequence only when the terminal is not already
// in that state. Sequences built by csiColor start with a reset parameter,
// so each of them fully determines the state on its own. The zero value of
// r.sgr never matches a sequence, so the first update after Init, Resume, or
// invalidateSGR is always emitted.
func (r *LightRenderer) setSGR(code string) {
	if code != r.sgr {
		r.stderr(code)
		r.sgr = code
	}
}

// invalidateSGR marks the terminal SGR state as unknown, e.g. after raw
// output that may have changed it behind the renderer's back.
func (r *LightRenderer) invalidateSGR() {
	r.sgr = ""
}

func (r *LightRenderer) flush() {
	if r.queued.Len() > 0 {
		// Leave the terminal in the default SGR state between frames
		r.setSGR("\x1b[0m")
		// Wrap the frame in synchronized update mode (2026) so that the
		// terminal applies it atomically. Terminals without support ignore
		// the unknown private mode and behave as before.
		raw := "\x1b[?2026h\x1b[?7l\x1b[?25l" + r.queued.String()
		if r.showCursor {
			raw += "\x1b[?25h"
		}
		raw += "\x1b[?7h\x1b[?2026l"
		r.outMutex.Lock()
		fmt.Fprint(r.ttyout, raw)
		r.flushedY, r.flushedX = r.y, r.x
		r.outMutex.Unlock()
		r.queued.Reset()
	}
}

func (r *LightRenderer) flushRaw(sequence string) {
	r.outMutex.Lock()
	fmt.Fprint(r.ttyout, sequence)
	r.outMutex.Unlock()
}

// Light renderer
type LightRenderer struct {
	theme         *ColorTheme
	mouse         atomic.Bool // Cleared by the input loop when a query times out
	forceBlack    bool
	clearOnExit   bool
	prevDownTime  time.Time
	clicks        [][2]int
	ttyin         *os.File
	ttyout        *os.File
	cancel        func()
	buffer        []byte
	origState     *term.State
	width         int
	height        int
	yoffset       int
	xoffset       int
	tabstop       int
	escDelay      int
	fullscreen    bool
	zoomed        bool // Started with --height, now on the alternate screen
	altScreen     bool
	upOneLine     bool
	queued        strings.Builder
	sgr           string
	y             int
	x             int
	maxHeightFunc func(int) int
	showCursor    bool
	mutex         sync.Mutex

	// The input loop writes a cursor position query in between frames. It
	// must know where the last frame left the cursor.
	outMutex           sync.Mutex
	flushedY, flushedX int

	// The screen content, and our area with it, can move on resize or while
	// fzf is stopped. yoffset is then checked again on the next mouse event.
	// Not guarded by mutex, which the Windows input reader holds while it
	// waits for GetChar to make room in the channel.
	offsetMutex sync.Mutex
	offsetSize  TermSize // Terminal size when yoffset was obtained
	offsetStale bool
	offsetGen   int // Incremented whenever the offset is marked stale

	// Held while waiting for the reply, so that the terminal is not handed
	// over to another program before the reply arrives
	queryMutex sync.Mutex
	handedOver bool

	// Whether bracketed paste was already on before we enabled it. Nil when
	// the terminal did not answer the query.
	pasteWasSet *bool

	// Windows only
	ttyinChannel    chan byte
	inHandle        uintptr
	outHandle       uintptr
	origStateInput  uint32
	origStateOutput uint32
}

type LightWindow struct {
	renderer      *LightRenderer
	colored       bool
	windowType    WindowType
	border        BorderStyle
	top           int
	left          int
	width         int
	height        int
	posx          int
	posy          int
	tabstop       int
	fg            Color
	bg            Color
	wrapSign      string
	wrapSignWidth int
}

func NewLightRenderer(ttyDefault string, ttyin *os.File, theme *ColorTheme, forceBlack bool, mouse bool, tabstop int, clearOnExit bool, fullscreen bool, maxHeightFunc func(int) int) (Renderer, error) {
	out, err := openTtyOut(ttyDefault)
	if err != nil {
		out = os.Stderr
	}
	r := LightRenderer{
		theme:         theme,
		forceBlack:    forceBlack,
		clearOnExit:   clearOnExit,
		ttyin:         ttyin,
		ttyout:        out,
		yoffset:       0,
		tabstop:       tabstop,
		fullscreen:    fullscreen,
		upOneLine:     false,
		maxHeightFunc: maxHeightFunc,
		showCursor:    true}
	r.mouse.Store(mouse)
	return &r, nil
}

func repeat(r rune, times int) string {
	if times > 0 {
		return strings.Repeat(string(r), times)
	}
	return ""
}

func atoi(s string, defaultValue int) int {
	value, err := strconv.Atoi(s)
	if err != nil {
		return defaultValue
	}
	return value
}

func (r *LightRenderer) Init() error {
	r.escDelay = atoi(os.Getenv("ESCDELAY"), defaultEscDelay)

	if err := r.initPlatform(); err != nil {
		return err
	}
	r.updateTerminalSize()

	if r.fullscreen {
		r.smcup()
	}

	// Ask everything in one round trip, before the offset is needed.
	y, x, pasteWasSet := r.queryStartup()
	r.pasteWasSet = pasteWasSet

	if r.fullscreen {
		r.csi("H")
	} else {
		r.mouse.Store(r.mouse.Load() && y >= 0)
		// When --no-clear is used for repetitive relaunching, there is a small
		// time frame between fzf processes where the user keystrokes are not
		// captured by either of fzf process which can cause x offset to be
		// increased and we're left with unwanted extra new line.
		if x > 0 && r.clearOnExit {
			r.upOneLine = true
			r.xoffset = x
			r.makeSpace()
		}
		// We assume that --no-clear is used for repetitive relaunching of fzf.
		// So we do not clear the lower bottom of the screen.
		if r.clearOnExit {
			r.csi("J")
		}
		r.reserveHeight()
	}

	r.enableModes()
	r.csi("K")
	if !r.fullscreen && r.mouse.Load() {
		r.yoffset, _ = r.findOffset()
		r.offsetSize = r.rawSize()
	}
	return nil
}

func (r *LightRenderer) Resize(fit func(int) int) {
	// Adaptive height must stay within the original --height limit,
	// including any space needed for the preview.
	limit := r.maxHeightFunc
	r.maxHeightFunc = func(termHeight int) int {
		return fit(limit(termHeight))
	}
}

func (r *LightRenderer) maxHeight(termHeight int) int {
	if r.zoomed {
		return termHeight
	}
	return r.maxHeightFunc(termHeight)
}

// Zoom moves the --height area to the alternate screen, or back. The main
// screen is left untouched, so nothing scrolls.
func (r *LightRenderer) Zoom(zoom bool) {
	if r.fullscreen || r.zoomed == zoom {
		return
	}
	if zoom {
		// The alternate screen saves the cursor at our origin, and restores it
		// when we leave
		r.origin()
		r.smcup()
		r.csi("H")
	} else {
		r.rmcup()
	}
	r.y, r.x = 0, 0
	r.offsetMutex.Lock()
	r.zoomed = zoom
	if !zoom {
		r.invalidateOffset()
	}
	r.offsetMutex.Unlock()
}

func (r *LightRenderer) makeSpace() {
	r.stderr("\n")
	r.csi("G")
}

// Starting at the origin, make room for the entire --height area. Unlike
// cursor-down, line feeds scroll the terminal when we reach the bottom.
func (r *LightRenderer) reserveHeight() {
	if height := r.MaxY(); height > 1 {
		r.stderr(strings.Repeat("\n", height-1))
		r.csi(fmt.Sprintf("%dA", height-1))
	}
	r.csi("G")
	if !r.clearOnExit {
		r.stderr("\x1b7") // DECSC: save the possibly shifted origin
	}
}

func (r *LightRenderer) move(y int, x int) {
	if r.y < y {
		r.csi(fmt.Sprintf("%dB", y-r.y))
	} else if r.y > y {
		r.csi(fmt.Sprintf("%dA", r.y-y))
	}
	if x == 0 {
		r.stderr("\r")
	} else {
		r.csi(fmt.Sprintf("%dG", x+1))
	}
	r.y = y
	r.x = x
}

func (r *LightRenderer) origin() {
	r.move(0, 0)
}

func getEnv(name string, defaultValue int) int {
	env := os.Getenv(name)
	if len(env) == 0 {
		return defaultValue
	}
	return atoi(env, defaultValue)
}

// Bytes of a CSI sequence: parameter and intermediate bytes continue it, a
// final byte ends it. Order is not enforced. Strictness would only make fzf
// give up on a sequence it could have framed.
//
// https://vt100.net/emu/dec_ansi_parser
func csiContinues(b byte) bool { return b >= 0x20 && b <= 0x3f }
func csiFinal(b byte) bool     { return b >= 0x40 && b <= 0x7e }

// csiEnd returns the length of the CSI or SS3 sequence at the start of the
// buffer, 0 if it has no final byte yet, or -1 if it is malformed.
func csiEnd(buffer []byte) int {
	digits := true
	for i := 2; i < len(buffer); i++ {
		b := buffer[i]
		// rxvt ends keys with $ after at least one digit, as in \e[7$ for
		// SHIFT-HOME and \e[23$ for SHIFT-F11. Elsewhere $ is an intermediate byte.
		if csiFinal(b) || b == '$' && digits && i > 2 {
			return i + 1
		}
		if !csiContinues(b) {
			return -1
		}
		digits = digits && b >= '0' && b <= '9'
	}
	return 0
}

// stringEnd returns the length of the string sequence (DCS, OSC or APC) at the
// start of the buffer, or 0 while nothing has ended it. A terminator is
// included, an ESC that introduces another sequence is not.
func stringEnd(buffer []byte) int {
	if len(buffer) < 2 {
		return 0
	}
	// Every one of them ends with ST. BEL ends an OSC as well, because xterm has
	// always allowed it, but stopping at a BEL inside a DCS or APC payload would
	// frame only its first half and leave the rest to be typed into the query.
	bel := buffer[1] == ']'
	for i := 2; i < len(buffer); i++ {
		switch buffer[i] {
		case '\a':
			if bel {
				return i + 1
			}
		case Esc.Byte():
			if i+1 == len(buffer) {
				return 0 // ST may still be arriving
			}
			if buffer[i+1] == '\\' {
				return i + 2
			}
			// Any other ESC ends the string and introduces a sequence of its
			// own, so frame only what precedes it and leave the ESC to be
			// parsed again. Scanning past it would swallow that sequence too.
			return i
		}
	}
	return 0
}

// rxvtKeyEnd reports whether the byte ends a key such as \e[7~ for Home.
// rxvt marks modifiers with the final byte: $ for SHIFT, ^ for CTRL, @ for both.
func rxvtKeyEnd(b byte) bool {
	return b == '~' || b == '$' || b == '^' || b == '@'
}

// csiIntroducer reports whether the byte after ESC starts a sequence that is
// framed by a final byte. The parser routes CSI and SS3 through the same
// parameterized subcases, so both are framed by csiEnd.
func csiIntroducer(b byte) bool {
	return b == '[' || b == 'O'
}

// stringIntroducer reports whether the byte after ESC starts a string sequence.
// Only the three that terminals reply with: OSC for colors, title and clipboard,
// DCS for XTVERSION, DECRQSS and XTGETTCAP, APC for Kitty graphics. Nothing
// sends SOS or PM.
func stringIntroducer(b byte) bool {
	switch b {
	case 'P', ']', '_':
		return true
	}
	return false
}

// stringReply reports whether a framed string sequence starts the way a
// terminal's reply does. Its introducer is also ALT-], ALT-P or ALT-_, and typed
// text after one, ended by CTRL-G or another key, frames like a reply when it
// all arrives in one read.
func stringReply(buffer []byte) bool {
	payload := buffer[2:]
	switch buffer[1] {
	case ']': // Ps ; ...
		i := 0
		for i < len(payload) && payload[i] >= '0' && payload[i] <= '9' {
			i++
		}
		return i > 0 && i < len(payload) && payload[i] == ';'
	case 'P': // >| or !| for the version, [01]$r or [01]+r for settings
		if len(payload) < 2 {
			return false
		}
		if payload[1] == '|' {
			return payload[0] == '>' || payload[0] == '!'
		}
		return len(payload) >= 3 && (payload[0] == '0' || payload[0] == '1') &&
			(payload[1] == '$' || payload[1] == '+') && payload[2] == 'r'
	case '_': // G, then key=value
		return len(payload) >= 3 && payload[0] == 'G' &&
			(payload[1] >= 'a' && payload[1] <= 'z' || payload[1] >= 'A' && payload[1] <= 'Z') &&
			payload[2] == '='
	}
	return false
}

// stillArriving reports whether the CSI or SS3 sequence at the start of the
// buffer may still be completed by more input. It must be the only one in the buffer:
// whatever follows it, another sequence or a byte that ended it, means it is not
// waiting for anything.
func stillArriving(buffer []byte) bool {
	return bytes.IndexByte(buffer[1:], Esc.Byte()) < 0 && incompleteEscape(buffer)
}

// incompleteEscape reports whether the buffer ends in a CSI or SS3 sequence that
// has not been terminated yet. The read loop keeps waiting while it does, so a
// fragment reaches the parser only once that wait has run out. A string sequence
// is never waited for, because its introducer is also ALT-], ALT-P or ALT-_.
func incompleteEscape(buffer []byte) bool {
	// Only the tail can hold a sequence still arriving. This runs once per byte
	// read, so scanning all of a large paste would make the read quadratic.
	tail := buffer
	if len(tail) > escapeLookback {
		tail = tail[len(tail)-escapeLookback:]
	}
	start := bytes.LastIndexByte(tail, Esc.Byte())
	if start < 0 || len(tail)-start < 2 {
		return false
	}
	// SS3 is judged like CSI: declaring it finished after one byte made the
	// parser give up on a split \eO1;5A. A malformed sequence is not waited for,
	// as nothing can complete it.
	return csiIntroducer(tail[start+1]) && csiEnd(tail[start:]) == 0
}

func (r *LightRenderer) getBytes(cancellable bool) ([]byte, getCharResult, error) {
	return r.getBytesInternal(cancellable, r.buffer, false)
}

func (r *LightRenderer) getBytesInternal(cancellable bool, buffer []byte, nonblock bool) ([]byte, getCharResult, error) {
	c, result := r.getch(cancellable, nonblock)
	if result == getCharCancelled {
		return buffer, getCharCancelled, nil
	}
	if !nonblock && !result.ok() {
		return nil, getCharError, errors.New("failed to read " + DefaultTtyDevice)
	}

	retries := 0
	if c == Esc.Int() || nonblock {
		retries = r.escDelay / escPollInterval
	}
	// A non-blocking read that found nothing has no byte to record. Recording
	// one would put a NUL in the middle of a reply still being assembled.
	if result.ok() {
		buffer = append(buffer, byte(c))
	}

	pc := c
	for {
		c, result = r.getch(false, true)
		if !result.ok() {
			if retries > 0 {
				retries--
				time.Sleep(escPollInterval * time.Millisecond)
				continue
			}
			break
		} else if c == Esc.Int() && pc != c {
			retries = r.escDelay / escPollInterval
		} else {
			retries = 0
		}
		buffer = append(buffer, byte(c))
		// Keep waiting while a sequence is still arriving. Dropping the budget
		// after every byte left fzf parsing whatever the read happened to end on.
		// Past the introducer this is not the ESC key, so the wait costs no
		// Escape latency and ESCDELAY=0 must not reduce it to nothing.
		if retries == 0 && incompleteEscape(buffer) {
			retries = max(r.escDelay, defaultEscDelay) / escPollInterval
		}
		pc = c

		if len(buffer) > maxInputBuffer {
			return nil, getCharError, fmt.Errorf("input buffer overflow (%d): %v", len(buffer), buffer)
		}
	}

	return buffer, getCharSuccess, nil
}

func (r *LightRenderer) GetChar(cancellable bool) Event {
	var err error
	var result getCharResult
	if len(r.buffer) == 0 {
		r.buffer, result, err = r.getBytes(cancellable)
		if err != nil {
			return Event{Fatal, 0, nil}
		}
		if result == getCharCancelled {
			return Event{Invalid, 0, nil}
		}
	}
	if len(r.buffer) == 0 {
		return Event{Fatal, 0, nil}
	}

	sz := 1
	defer func() {
		r.buffer = r.buffer[sz:]
	}()

	switch r.buffer[0] {
	case CtrlC.Byte():
		return Event{CtrlC, 0, nil}
	case CtrlG.Byte():
		return Event{CtrlG, 0, nil}
	case CtrlQ.Byte():
		return Event{CtrlQ, 0, nil}
	case 127:
		return Event{Backspace, 0, nil}
	case 8:
		return Event{CtrlBackspace, 0, nil}
	case 0:
		return Event{CtrlSpace, 0, nil}
	case 28:
		return Event{CtrlBackSlash, 0, nil}
	case 29:
		return Event{CtrlRightBracket, 0, nil}
	case 30:
		return Event{CtrlCaret, 0, nil}
	case 31:
		return Event{CtrlSlash, 0, nil}
	case Esc.Byte():
		ev := r.escSequence(&sz)
		// Second chance, but only for an unfinished sequence. Re-reading
		// otherwise blocks until the next keystroke, holding back whatever
		// follows in the buffer.
		if ev.Type == Invalid && stillArriving(r.buffer) {
			waited := len(r.buffer)
			var buffer []byte
			buffer, result, err = r.getBytes(true)
			if err != nil {
				return Event{Fatal, 0, nil}
			}
			r.buffer = buffer
			if result == getCharCancelled {
				return Event{Invalid, 0, nil}
			}

			ev = r.escSequence(&sz)
			// This read has no time limit, so what it returned may be the next
			// keystroke rather than the rest of the sequence. Never drop it.
			if ev.Type == Invalid && sz > waited {
				sz = waited
			}
		}
		return ev
	}

	// CTRL-A ~ CTRL-Z
	if r.buffer[0] <= CtrlZ.Byte() {
		return Event{EventType(r.buffer[0]), 0, nil}
	}
	char, rsz := utf8.DecodeRune(r.buffer)
	if char == utf8.RuneError {
		return Event{Esc, 0, nil}
	}
	sz = rsz
	return Event{Rune, char, nil}
}

func (r *LightRenderer) CancelGetChar() {
	r.mutex.Lock()
	if r.cancel != nil {
		r.cancel()
		r.cancel = nil
	}
	r.mutex.Unlock()
}

func (r *LightRenderer) setCancel(f func()) {
	r.mutex.Lock()
	r.cancel = f
	r.mutex.Unlock()
}

// escSequence parses an escape sequence, then checks a CSI or SS3 result
// against its frame. parseEscSequence can stop after a few bytes, and consuming
// only those would leave the rest to be typed into the query. Complete
// sequences it does not recognize are dropped there, unless they could be an
// ALT key followed by typed text.
func (r *LightRenderer) escSequence(sz *int) Event {
	ev := r.parseEscSequence(sz)
	if len(r.buffer) < 3 || !csiIntroducer(r.buffer[1]) {
		return ev
	}
	// A frame missing its final byte may still be arriving
	end := csiEnd(r.buffer)
	if end <= 0 {
		return ev
	}
	// The parser can also set the size before checking the bytes and then give
	// up, counting typed input past the frame, as in \e[3;1u followed by ~
	if ev.Type == Invalid && *sz > end {
		*sz = end
	}
	// Four bytes or fewer could be ALT-[ or ALT-O and typed text, and rxvt sends
	// keys of that size fzf does not know, such as \e[3^ for CTRL-DELETE
	if end <= 4 {
		return ev
	}
	// A key matched on a prefix, such as Home for \e[70;5u, or a sequence given
	// up on partway
	if end > *sz {
		*sz = end
		return Event{Invalid, 0, nil}
	}
	return ev
}

func (r *LightRenderer) parseEscSequence(sz *int) Event {
	if len(r.buffer) < 2 {
		return Event{Esc, 0, nil}
	}

	loc := offsetRegexpBegin.FindIndex(r.buffer)
	if loc != nil && loc[0] == 0 {
		*sz = loc[1]
		return Event{Invalid, 0, nil}
	}

	loc = pasteModeRegexpBegin.FindIndex(r.buffer)
	if loc != nil && loc[0] == 0 {
		*sz = loc[1]
		return Event{Invalid, 0, nil}
	}

	*sz = 2
	if r.buffer[1] == 8 {
		return Event{CtrlAltBackspace, 0, nil}
	}
	if r.buffer[1] >= 1 && r.buffer[1] <= 'z'-'a'+1 {
		return CtrlAltKey(rune(r.buffer[1] + 'a' - 1))
	}
	alt := false
	if len(r.buffer) > 2 && r.buffer[1] == Esc.Byte() {
		r.buffer = r.buffer[1:]
		alt = true
	}
	switch r.buffer[1] {
	case Esc.Byte():
		return Event{Esc, 0, nil}
	case 127:
		return Event{AltBackspace, 0, nil}
	case '[', 'O':
		if len(r.buffer) < 3 {
			return Event{Invalid, 0, nil}
		}
		*sz = 3
		switch r.buffer[2] {
		case 'D':
			if alt {
				return Event{AltLeft, 0, nil}
			}
			return Event{Left, 0, nil}
		case 'C':
			if alt {
				// Ugh..
				return Event{AltRight, 0, nil}
			}
			return Event{Right, 0, nil}
		case 'B':
			if alt {
				return Event{AltDown, 0, nil}
			}
			return Event{Down, 0, nil}
		case 'A':
			if alt {
				return Event{AltUp, 0, nil}
			}
			return Event{Up, 0, nil}
		case 'Z':
			return Event{ShiftTab, 0, nil}
		case 'H':
			return Event{Home, 0, nil}
		case 'F':
			return Event{End, 0, nil}
		case '<':
			return r.mouseSequence(sz)
		case 'P':
			return Event{F1, 0, nil}
		case 'Q':
			return Event{F2, 0, nil}
		case 'R':
			return Event{F3, 0, nil}
		case 'S':
			return Event{F4, 0, nil}
		case '1', '2', '3', '4', '5', '6', '7', '8':
			if len(r.buffer) < 4 {
				return Event{Invalid, 0, nil}
			}
			// A byte that cannot continue the sequence, such as Enter after
			// ALT-[ and a digit, is a key of its own
			if csiEnd(r.buffer) < 0 {
				break
			}
			*sz = 4
			switch r.buffer[2] {
			case '2':
				if r.buffer[3] == '~' {
					return Event{Insert, 0, nil}
				}
				if len(r.buffer) > 4 && r.buffer[4] == '~' {
					*sz = 5
					switch r.buffer[3] {
					case '0':
						return Event{F9, 0, nil}
					case '1':
						return Event{F10, 0, nil}
					case '3':
						return Event{F11, 0, nil}
					case '4':
						return Event{F12, 0, nil}
					}
				}
				// Bracketed paste mode: \e[200~ ... \e[201~
				if len(r.buffer) > 5 && r.buffer[3] == '0' && (r.buffer[4] == '0' || r.buffer[4] == '1') && r.buffer[5] == '~' {
					*sz = 6
					if r.buffer[4] == '0' {
						return Event{BracketedPasteBegin, 0, nil}
					}
					return Event{BracketedPasteEnd, 0, nil}
				}
				return Event{Invalid, 0, nil} // INS
			case '3':
				if r.buffer[3] == '~' {
					return Event{Delete, 0, nil}
				}
				if len(r.buffer) > 6 && r.buffer[6] == '~' && r.buffer[4] == '1' {
					*sz = 7
					switch r.buffer[5] {
					case '0':
						return Event{AltShiftDelete, 0, nil}
					case '1':
						return Event{AltDelete, 0, nil}
					case '2':
						return Event{AltShiftDelete, 0, nil}
					case '3':
						return Event{CtrlAltDelete, 0, nil}
					case '4':
						return Event{CtrlAltShiftDelete, 0, nil}
					case '5':
						return Event{CtrlAltDelete, 0, nil}
					case '6':
						return Event{CtrlAltShiftDelete, 0, nil}
					}
				}
				if len(r.buffer) > 5 && r.buffer[5] == '~' {
					*sz = 6
					switch r.buffer[4] {
					case '2':
						return Event{ShiftDelete, 0, nil}
					case '3':
						return Event{AltDelete, 0, nil}
					case '4':
						return Event{AltShiftDelete, 0, nil}
					case '5':
						return Event{CtrlDelete, 0, nil}
					case '6':
						return Event{CtrlShiftDelete, 0, nil}
					case '7':
						return Event{CtrlAltDelete, 0, nil}
					case '8':
						return Event{CtrlAltShiftDelete, 0, nil}
					case '9':
						return Event{AltDelete, 0, nil}
					}
				}
				return Event{Invalid, 0, nil}
			case '4':
				if rxvtKeyEnd(r.buffer[3]) {
					return Event{End, 0, nil}
				}
			case '5':
				if r.buffer[3] == '~' {
					return Event{PageUp, 0, nil}
				}
				if len(r.buffer) > 6 && r.buffer[6] == '~' && r.buffer[4] == '1' {
					*sz = 7
					switch r.buffer[5] {
					case '0':
						return Event{AltShiftPageUp, 0, nil}
					case '1':
						return Event{AltPageUp, 0, nil}
					case '2':
						return Event{AltShiftPageUp, 0, nil}
					case '3':
						return Event{CtrlAltPageUp, 0, nil}
					case '4':
						return Event{CtrlAltShiftPageUp, 0, nil}
					case '5':
						return Event{CtrlAltPageUp, 0, nil}
					case '6':
						return Event{CtrlAltShiftPageUp, 0, nil}
					}
				}
				if len(r.buffer) > 5 && r.buffer[5] == '~' {
					*sz = 6
					switch r.buffer[4] {
					case '2':
						return Event{ShiftPageUp, 0, nil}
					case '3':
						return Event{AltPageUp, 0, nil}
					case '4':
						return Event{AltShiftPageUp, 0, nil}
					case '5':
						return Event{CtrlPageUp, 0, nil}
					case '6':
						return Event{CtrlShiftPageUp, 0, nil}
					case '7':
						return Event{CtrlAltPageUp, 0, nil}
					case '8':
						return Event{CtrlAltShiftPageUp, 0, nil}
					case '9':
						return Event{AltPageUp, 0, nil}
					}
				}
				return Event{Invalid, 0, nil}
			case '6':
				if r.buffer[3] == '~' {
					return Event{PageDown, 0, nil}
				}
				if len(r.buffer) > 6 && r.buffer[6] == '~' && r.buffer[4] == '1' {
					*sz = 7
					switch r.buffer[5] {
					case '0':
						return Event{AltShiftPageDown, 0, nil}
					case '1':
						return Event{AltPageDown, 0, nil}
					case '2':
						return Event{AltShiftPageDown, 0, nil}
					case '3':
						return Event{CtrlAltPageDown, 0, nil}
					case '4':
						return Event{CtrlAltShiftPageDown, 0, nil}
					case '5':
						return Event{CtrlAltPageDown, 0, nil}
					case '6':
						return Event{CtrlAltShiftPageDown, 0, nil}
					}
				}
				if len(r.buffer) > 5 && r.buffer[5] == '~' {
					*sz = 6
					switch r.buffer[4] {
					case '2':
						return Event{ShiftPageDown, 0, nil}
					case '3':
						return Event{AltPageDown, 0, nil}
					case '4':
						return Event{AltShiftPageDown, 0, nil}
					case '5':
						return Event{CtrlPageDown, 0, nil}
					case '6':
						return Event{CtrlShiftPageDown, 0, nil}
					case '7':
						return Event{CtrlAltPageDown, 0, nil}
					case '8':
						return Event{CtrlAltShiftPageDown, 0, nil}
					case '9':
						return Event{AltPageDown, 0, nil}
					}
				}
				return Event{Invalid, 0, nil}
			case '7':
				if rxvtKeyEnd(r.buffer[3]) {
					return Event{Home, 0, nil}
				}
			case '8':
				if rxvtKeyEnd(r.buffer[3]) {
					return Event{End, 0, nil}
				}
			case '1':
				switch r.buffer[3] {
				case '~':
					return Event{Home, 0, nil}
				case '1', '2', '3', '4', '5', '7', '8', '9':
					if len(r.buffer) > 4 && r.buffer[4] == '~' {
						*sz = 5
						switch r.buffer[3] {
						case '1':
							return Event{F1, 0, nil}
						case '2':
							return Event{F2, 0, nil}
						case '3':
							return Event{F3, 0, nil}
						case '4':
							return Event{F4, 0, nil}
						case '5':
							return Event{F5, 0, nil}
						case '7':
							return Event{F6, 0, nil}
						case '8':
							return Event{F7, 0, nil}
						case '9':
							return Event{F8, 0, nil}
						}
					}
					return Event{Invalid, 0, nil}
				case ';':
					if len(r.buffer) < 6 {
						return Event{Invalid, 0, nil}
					}
					*sz = 6
					switch r.buffer[4] {
					case '1', '2', '3', '4', '5', '6', '7', '8', '9':
						//                   Kitty      iTerm2     WezTerm
						// ARROW             "\e[1;1D"
						// SHIFT-ARROW       "\e[1;2D"
						// ALT-SHIFT-ARROW   "\e[1;4D"  "\e[1;10D" "\e[1;4D"
						// CTRL-SHIFT-ARROW  "\e[1;6D"             N/A
						// CMD-SHIFT-ARROW   "\e[1;10D" N/A        N/A ("\e[1;2D")
						ctrl := bytes.IndexByte([]byte{'5', '6', '7', '8'}, r.buffer[4]) >= 0
						alt := bytes.IndexByte([]byte{'3', '4', '7', '8'}, r.buffer[4]) >= 0
						shift := bytes.IndexByte([]byte{'2', '4', '6', '8'}, r.buffer[4]) >= 0
						char := r.buffer[5]
						if r.buffer[4] == '9' {
							ctrl = false
							alt = true
							shift = false
							if len(r.buffer) < 6 {
								return Event{Invalid, 0, nil}
							}
							*sz = 6
							char = r.buffer[5]
						} else if r.buffer[4] == '1' && bytes.IndexByte([]byte{'0', '1', '2', '3', '4', '5', '6'}, r.buffer[5]) >= 0 {
							ctrl = bytes.IndexByte([]byte{'3', '4', '5', '6'}, r.buffer[5]) >= 0
							alt = true
							shift = bytes.IndexByte([]byte{'0', '2', '4', '6'}, r.buffer[5]) >= 0
							if len(r.buffer) < 7 {
								return Event{Invalid, 0, nil}
							}
							*sz = 7
							char = r.buffer[6]
						}
						ctrlShift := ctrl && shift
						ctrlAlt := ctrl && alt
						altShift := alt && shift
						ctrlAltShift := ctrl && alt && shift
						switch char {
						case 'A':
							if ctrlAltShift {
								return Event{CtrlAltShiftUp, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltUp, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftUp, 0, nil}
							}
							if altShift {
								return Event{AltShiftUp, 0, nil}
							}
							if ctrl {
								return Event{CtrlUp, 0, nil}
							}
							if alt {
								return Event{AltUp, 0, nil}
							}
							if shift {
								return Event{ShiftUp, 0, nil}
							}
							return Event{Up, 0, nil}
						case 'B':
							if ctrlAltShift {
								return Event{CtrlAltShiftDown, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltDown, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftDown, 0, nil}
							}
							if altShift {
								return Event{AltShiftDown, 0, nil}
							}
							if ctrl {
								return Event{CtrlDown, 0, nil}
							}
							if alt {
								return Event{AltDown, 0, nil}
							}
							if shift {
								return Event{ShiftDown, 0, nil}
							}
							return Event{Down, 0, nil}
						case 'C':
							if ctrlAltShift {
								return Event{CtrlAltShiftRight, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltRight, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftRight, 0, nil}
							}
							if altShift {
								return Event{AltShiftRight, 0, nil}
							}
							if ctrl {
								return Event{CtrlRight, 0, nil}
							}
							if shift {
								return Event{ShiftRight, 0, nil}
							}
							if alt {
								return Event{AltRight, 0, nil}
							}
							return Event{Right, 0, nil}
						case 'D':
							if ctrlAltShift {
								return Event{CtrlAltShiftLeft, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltLeft, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftLeft, 0, nil}
							}
							if altShift {
								return Event{AltShiftLeft, 0, nil}
							}
							if ctrl {
								return Event{CtrlLeft, 0, nil}
							}
							if alt {
								return Event{AltLeft, 0, nil}
							}
							if shift {
								return Event{ShiftLeft, 0, nil}
							}
							return Event{Left, 0, nil}
						case 'H':
							if ctrlAltShift {
								return Event{CtrlAltShiftHome, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltHome, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftHome, 0, nil}
							}
							if altShift {
								return Event{AltShiftHome, 0, nil}
							}
							if ctrl {
								return Event{CtrlHome, 0, nil}
							}
							if alt {
								return Event{AltHome, 0, nil}
							}
							if shift {
								return Event{ShiftHome, 0, nil}
							}
							return Event{Home, 0, nil}
						case 'F':
							if ctrlAltShift {
								return Event{CtrlAltShiftEnd, 0, nil}
							}
							if ctrlAlt {
								return Event{CtrlAltEnd, 0, nil}
							}
							if ctrlShift {
								return Event{CtrlShiftEnd, 0, nil}
							}
							if altShift {
								return Event{AltShiftEnd, 0, nil}
							}
							if ctrl {
								return Event{CtrlEnd, 0, nil}
							}
							if alt {
								return Event{AltEnd, 0, nil}
							}
							if shift {
								return Event{ShiftEnd, 0, nil}
							}
							return Event{End, 0, nil}
						}
					} // r.buffer[4]
				} // r.buffer[3]
			} // r.buffer[2]
		} // r.buffer[2]
	} // r.buffer[1]
	// Nothing matched. A framed sequence is dropped whole: reading its
	// introducer as an ALT-key below would type the rest into the query.
	// Unterminated ones are left alone, as that is how ALT-[, ALT-O, ALT-],
	// ALT-P and ALT-_ arrive.
	if csiIntroducer(r.buffer[1]) {
		// ALT-[ or ALT-O and one or two typed characters can look like a short
		// sequence, so ask for at least two bytes before the final byte
		if end := csiEnd(r.buffer); end > 4 {
			*sz = end
			return Event{Invalid, 0, nil}
		}
	} else if stringIntroducer(r.buffer[1]) {
		if end := stringEnd(r.buffer); end > 0 && stringReply(r.buffer) {
			*sz = end
			return Event{Invalid, 0, nil}
		}
	}

	rest := bytes.NewBuffer(r.buffer[1:])
	c, size, err := rest.ReadRune()
	if err == nil {
		*sz = 1 + size
		return AltKey(c)
	}
	return Event{Invalid, 0, nil}
}

// https://invisible-island.net/xterm/ctlseqs/ctlseqs.html#h2-Mouse-Tracking
func (r *LightRenderer) mouseSequence(sz *int) Event {
	// "\e[<0;0;0M"
	if len(r.buffer) < 9 || !r.mouse.Load() {
		return Event{Invalid, 0, nil}
	}

	// Not past the frame, where M or m can be a key typed later
	frame := csiEnd(r.buffer)
	if frame <= 0 || r.buffer[frame-1] != 'm' && r.buffer[frame-1] != 'M' {
		return Event{Invalid, 0, nil}
	}
	rest := r.buffer[*sz:]
	end := frame - 1 - *sz

	elems := strings.SplitN(string(rest[:end]), ";", 3)
	if len(elems) != 3 {
		return Event{Invalid, 0, nil}
	}

	t := atoi(elems[0], -1)
	x := atoi(elems[1], -1) - 1
	y := atoi(elems[2], -1) - 1
	if t < 0 || x < 0 {
		return Event{Invalid, 0, nil}
	}
	*sz += end + 1
	if !r.checkOffset() {
		return Event{Invalid, 0, nil}
	}
	r.offsetMutex.Lock()
	if !r.zoomed {
		y -= r.yoffset
	}
	r.offsetMutex.Unlock()

	down := rest[end] == 'M'

	scroll := 0
	wheel := t >= 64
	if wheel {
		t -= 64
		// SGR wheel button codes: 64=up, 65=down, 66=left, 67=right
		switch t & 0b11 {
		case 0:
			scroll = 1
		case 1:
			scroll = -1
		}
	}

	// middle := t & 0b1
	left := t&0b11 == 0
	ctrl := t&0b10000 > 0
	alt := t&0b01000 > 0
	shift := t&0b00100 > 0
	drag := t&0b100000 > 0 // 32

	if wheel {
		return Event{Mouse, 0, &MouseEvent{y, x, scroll, false, false, false, ctrl, alt, shift}}
	}

	double := false
	if down && !drag {
		now := time.Now()
		if !left { // Right double click is not allowed
			r.clicks = [][2]int{}
		} else if now.Sub(r.prevDownTime) < doubleClickDuration {
			r.clicks = append(r.clicks, [2]int{x, y})
		} else {
			r.clicks = [][2]int{{x, y}}
		}
		r.prevDownTime = now
	} else {
		n := len(r.clicks)
		if len(r.clicks) > 1 && r.clicks[n-2][0] == r.clicks[n-1][0] && r.clicks[n-2][1] == r.clicks[n-1][1] &&
			time.Since(r.prevDownTime) < doubleClickDuration {
			double = true
			if double {
				r.clicks = [][2]int{}
			}
		}
	}
	return Event{Mouse, 0, &MouseEvent{y, x, 0, left, down, double, ctrl, alt, shift}}
}

func (r *LightRenderer) smcup() {
	// SIGCONT can come after we have already resumed. GNU screen does not
	// restore the main screen on exit if we enter the alternate screen twice.
	if r.altScreen {
		return
	}
	r.flush()
	r.flushRaw("\x1b[?1049h")
	r.altScreen = true
}

func (r *LightRenderer) rmcup() {
	r.flush()
	r.flushRaw("\x1b[?1049l")
	r.altScreen = false
}

// checkOffset asks the terminal for the cursor position again if yoffset may
// be stale. The mouse event waits for the reply, and so does any input that
// arrives in the meantime, so that the input is handled in the original order.
// Returns false when the mouse event should be ignored.
func (r *LightRenderer) checkOffset() bool {
	if r.fullscreen {
		return true
	}
	size := r.rawSize()
	r.offsetMutex.Lock()
	stale := !r.zoomed && (r.offsetStale || size.Lines != r.offsetSize.Lines || size.Columns != r.offsetSize.Columns)
	gen := r.offsetGen
	r.offsetMutex.Unlock()
	if !stale {
		return true
	}

	r.queryMutex.Lock()
	defer r.queryMutex.Unlock()
	if r.handedOver {
		return false
	}
	row, ok := r.queryOffset()
	if !ok {
		// No reply. Disable mouse input instead of using a stale offset.
		r.flushRaw("\x1b[?1000l\x1b[?1002l\x1b[?1006l")
		r.mouse.Store(false)
		return false
	}
	if row < 0 {
		// Our area starts above the screen until the next redraw. Ask again
		// on the next event.
		return false
	}
	r.offsetMutex.Lock()
	r.yoffset = row
	// Still stale if the terminal was resized or redrawn during the round
	// trip, as the content may have moved after the reply
	if after := r.rawSize(); gen == r.offsetGen && after.Lines == size.Lines && after.Columns == size.Columns {
		r.offsetSize = size
		r.offsetStale = false
	}
	r.offsetMutex.Unlock()
	return true
}

// invalidateOffset marks the offset stale. The caller holds offsetMutex.
func (r *LightRenderer) invalidateOffset() {
	r.offsetStale = true
	r.offsetGen++
}

// handOver waits for a pending cursor position report, so that it does not
// reach the program that uses the terminal next
func (r *LightRenderer) handOver(handedOver bool) {
	r.queryMutex.Lock()
	r.handedOver = handedOver
	r.queryMutex.Unlock()
}

func (r *LightRenderer) Pause(clear bool) {
	r.handOver(true)
	// A slow --info-command pauses in the middle of a frame. The part queued
	// so far goes out after Resume.
	frame := r.queued.String()
	r.queued.Reset()
	r.disableModes()
	r.restoreTerminal()
	if clear {
		if r.fullscreen {
			r.rmcup()
		} else {
			if r.zoomed {
				// For a clean alternate screen
				r.rmcup()
			}
			r.smcup()
			r.csi("H")
		}
	}
	// Not left for the next frame, which would disable the modes again
	// after Resume
	r.flush()
	r.queued.WriteString(frame)
}

func (r *LightRenderer) enableModes() {
	if r.mouse.Load() {
		r.csi("?1000h")
		r.csi("?1002h")
		r.csi("?1006h")
	}
	r.csi("?2004h") // Enable bracketed paste mode
}

func (r *LightRenderer) disableMouse() {
	if r.mouse.Load() {
		r.csi("?1000l")
		r.csi("?1002l")
		r.csi("?1006l")
	}
}

func (r *LightRenderer) disableModes() {
	r.disableMouse()
	// Put bracketed paste back the way we found it. A shell that runs fzf from
	// a line editor widget re-enables the mode only when the editor starts, so
	// forcing it off here would leave it off for the rest of the session.
	// Terminals that did not answer the query fall back to disabling, which is
	// what fzf has always done.
	if r.pasteWasSet != nil && *r.pasteWasSet {
		r.csi("?2004h")
	} else {
		r.csi("?2004l")
	}
}

func (r *LightRenderer) Resume(clear bool, sigcont bool) {
	r.setupTerminal()
	// The programs that ran in the meantime may have left the terminal in an
	// arbitrary SGR state
	r.invalidateSGR()
	if clear {
		if r.fullscreen {
			r.smcup()
		} else {
			// Even when zoomed, as the program may have left the alternate
			// screen. This restores the cursor at our origin.
			r.rmcup()
			if r.zoomed {
				r.smcup()
			}
		}
	} else if sigcont && !r.fullscreen {
		// NOTE: SIGCONT (Coming back from CTRL-Z):
		// The shell has likely printed lines while we were stopped, so the
		// offset we obtained at the beginning is no longer correct
		r.offsetMutex.Lock()
		r.invalidateOffset()
		r.offsetMutex.Unlock()
	}
	r.enableModes()
	r.flush()
	// Not before the offset is marked stale and the terminal is set up
	r.handOver(false)
}

func (r *LightRenderer) Clear() {
	if r.fullscreen || r.zoomed {
		r.csi("H")
	}
	r.origin()
	r.csi("J")
	r.flush()
}

func (r *LightRenderer) NeedScrollbarRedraw() bool {
	return false
}

func (r *LightRenderer) ShouldEmitResizeEvent() bool {
	return false
}

func (r *LightRenderer) RefreshWindows(windows []Window) {
	r.flush()
}

func (r *LightRenderer) Refresh() {
	r.updateTerminalSize()
	if !r.fullscreen && !r.zoomed {
		// A narrower terminal can move the preview below the list and
		// increase the adaptive height even if the row count is unchanged.
		r.reserveHeight()
	}
	if !r.fullscreen && r.mouse.Load() {
		// Called on resize, among other full redraws. Resize notifications
		// can be coalesced, so the size may be back to what it was while the
		// screen content has moved.
		r.offsetMutex.Lock()
		r.invalidateOffset()
		r.offsetMutex.Unlock()
	}
}

func (r *LightRenderer) Close() {
	r.handOver(true)
	r.Zoom(false)
	if r.clearOnExit {
		if r.fullscreen {
			r.rmcup()
		} else {
			r.origin()
			// Erase our own area first, then step back onto the line the
			// prompt was on, so nothing on that line is touched
			r.csi("J")
			if r.upOneLine {
				r.csi("A")
				r.csi(fmt.Sprintf("%dG", r.xoffset+1))
			}
		}
	} else if !r.fullscreen {
		r.stderr("\x1b8") // DECRC: restore cursor position
	}
	if !r.showCursor {
		r.csi("?25h")
	}
	r.disableModes()
	r.flush()
	r.restoreTerminal()
	r.closePlatform()
}

func (r *LightRenderer) Top() int {
	r.offsetMutex.Lock()
	defer r.offsetMutex.Unlock()
	if r.zoomed {
		return 0
	}
	return r.yoffset
}

func (r *LightRenderer) MaxX() int {
	return r.width
}

func (r *LightRenderer) MaxY() int {
	if r.height == 0 {
		r.updateTerminalSize()
	}
	return r.height
}

func (r *LightRenderer) NewWindow(top int, left int, width int, height int, windowType WindowType, borderStyle BorderStyle, erase bool) Window {
	width = max(0, width)
	height = max(0, height)
	w := &LightWindow{
		renderer:   r,
		colored:    r.theme.Colored,
		windowType: windowType,
		border:     borderStyle,
		top:        top,
		left:       left,
		width:      width,
		height:     height,
		tabstop:    r.tabstop,
		fg:         colDefault,
		bg:         colDefault}
	switch windowType {
	case WindowBase:
		w.fg = r.theme.Fg.Color
		w.bg = r.theme.Bg.Color
	case WindowList:
		w.fg = r.theme.ListFg.Color
		w.bg = r.theme.ListBg.Color
	case WindowInput:
		w.fg = r.theme.Input.Color
		w.bg = r.theme.InputBg.Color
	case WindowHeader:
		w.fg = r.theme.Header.Color
		w.bg = r.theme.HeaderBg.Color
	case WindowFooter:
		w.fg = r.theme.Footer.Color
		w.bg = r.theme.FooterBg.Color
	case WindowPreview:
		w.fg = r.theme.PreviewFg.Color
		w.bg = r.theme.PreviewBg.Color
	case WindowPreview2:
		w.fg = r.theme.Preview2Fg.Color
		w.bg = r.theme.Preview2Bg.Color
	}
	if erase && !w.bg.IsDefault() && w.border.shape != BorderNone && w.height > 0 {
		// fzf --color bg:blue --border --padding 1,2
		w.Erase()
	}
	w.drawBorder(false)
	return w
}

func (w *LightWindow) DrawBorder() {
	w.drawBorder(false)
}

func (w *LightWindow) DrawHBorder() {
	w.drawBorder(true)
}

// drawHLine fills row `row` with `line` between optional left/right caps.
// A zero rune means "no cap"; caps are placed at the very edges of `w`.
func (w *LightWindow) drawHLine(row int, line, leftCap, rightCap rune, color ColorPair) {
	w.Move(row, 0)
	hw := runeWidth(line)
	width := w.width
	if leftCap != 0 {
		w.CPrint(color, string(leftCap))
		width -= runeWidth(leftCap)
	}
	if rightCap != 0 {
		width -= runeWidth(rightCap)
	}
	if width < 0 {
		width = 0
	}
	inner := width / hw
	rem := width - inner*hw
	w.CPrint(color, repeat(line, inner)+repeat(' ', rem))
	if rightCap != 0 {
		w.CPrint(color, string(rightCap))
	}
}

func (w *LightWindow) DrawHSeparator(row int, windowType WindowType, useBottom bool) {
	if w.height == 0 {
		return
	}
	shape := w.border.shape
	if shape == BorderNone {
		return
	}
	color := BorderColor(windowType)
	line := w.border.top
	if useBottom {
		line = w.border.bottom
	}
	var leftCap, rightCap rune
	if shape.HasLeft() {
		leftCap = w.border.leftMid
	}
	if shape.HasRight() {
		rightCap = w.border.rightMid
	}
	w.drawHLine(row, line, leftCap, rightCap, color)
}

func (w *LightWindow) PaintSectionFrame(topContent, bottomContent int, windowType WindowType, edge SectionEdge) {
	if w.height == 0 || w.border.shape == BorderNone {
		return
	}
	color := BorderColor(windowType)
	shape := w.border.shape
	hasLeft := shape.HasLeft()
	hasRight := shape.HasRight()
	rightW := runeWidth(w.border.right)
	// Content rows: overpaint left/right verticals + their 1-char margin.
	for row := topContent; row <= bottomContent; row++ {
		if hasLeft {
			w.Move(row, 0)
			w.CPrint(color, string(w.border.left)+" ")
		}
		if hasRight {
			w.Move(row, w.width-rightW-1)
			w.CPrint(color, " "+string(w.border.right))
		}
	}
	if edge == SectionEdgeTop && shape.HasTop() {
		var leftCap, rightCap rune
		if hasLeft {
			leftCap = w.border.topLeft
		}
		if hasRight {
			rightCap = w.border.topRight
		}
		w.drawHLine(0, w.border.top, leftCap, rightCap, color)
	}
	if edge == SectionEdgeBottom && shape.HasBottom() {
		var leftCap, rightCap rune
		if hasLeft {
			leftCap = w.border.bottomLeft
		}
		if hasRight {
			rightCap = w.border.bottomRight
		}
		w.drawHLine(w.height-1, w.border.bottom, leftCap, rightCap, color)
	}
}

func (w *LightWindow) drawBorder(onlyHorizontal bool) {
	if w.height == 0 {
		return
	}
	shape := w.border.shape
	if shape == BorderNone {
		return
	}
	color := BorderColor(w.windowType)
	hasLeft := shape.HasLeft()
	hasRight := shape.HasRight()

	if shape.HasTop() {
		var leftCap, rightCap rune
		if hasLeft {
			leftCap = w.border.topLeft
		}
		if hasRight {
			rightCap = w.border.topRight
		}
		w.drawHLine(0, w.border.top, leftCap, rightCap, color)
	}
	if !onlyHorizontal && (hasLeft || hasRight) {
		vw := runeWidth(w.border.left)
		for y := 0; y < w.height; y++ {
			// Corner rows are already painted by drawHLine above / below.
			if (y == 0 && shape.HasTop()) || (y == w.height-1 && shape.HasBottom()) {
				continue
			}
			if hasLeft {
				w.Move(y, 0)
				w.CPrint(color, string(w.border.left)+" ")
			}
			if hasRight {
				w.Move(y, w.width-vw-1)
				w.CPrint(color, " "+string(w.border.right))
			}
		}
	}
	if shape.HasBottom() {
		var leftCap, rightCap rune
		if hasLeft {
			leftCap = w.border.bottomLeft
		}
		if hasRight {
			rightCap = w.border.bottomRight
		}
		w.drawHLine(w.height-1, w.border.bottom, leftCap, rightCap, color)
	}
}

func (w *LightWindow) stderrInternal(str string, allowNLCR bool, resetCode string) {
	w.renderer.stderrInternal(str, allowNLCR, resetCode)
}

func (w *LightWindow) Top() int {
	return w.top
}

func (w *LightWindow) Left() int {
	return w.left
}

func (w *LightWindow) Width() int {
	return w.width
}

func (w *LightWindow) Height() int {
	return w.height
}

func (w *LightWindow) Refresh() {
}

func (w *LightWindow) X() int {
	return w.posx
}

func (w *LightWindow) Y() int {
	return w.posy
}

func (w *LightWindow) EncloseX(x int) bool {
	return x >= w.left && x < (w.left+w.width)
}

func (w *LightWindow) EncloseY(y int) bool {
	return y >= w.top && y < (w.top+w.height)
}

func (w *LightWindow) Enclose(y int, x int) bool {
	return w.EncloseX(x) && w.EncloseY(y)
}

func (w *LightWindow) Move(y int, x int) {
	w.posx = x
	w.posy = y

	w.renderer.move(w.Top()+y, w.Left()+x)
}

func (w *LightWindow) MoveAndClear(y int, x int) {
	w.Move(y, x)
	// We should not delete preview window on the right
	// csi("K")
	w.Print(repeat(' ', w.width-x))
	w.Move(y, x)
}

func attrCodes(attr Attr) []string {
	codes := []string{}
	if (attr & AttrClear) > 0 {
		return codes
	}
	if (attr&Bold) > 0 || (attr&BoldForce) > 0 {
		codes = append(codes, "1")
	}
	if (attr & Dim) > 0 {
		codes = append(codes, "2")
	}
	if (attr & Italic) > 0 {
		codes = append(codes, "3")
	}
	if (attr & Underline) > 0 {
		switch attr.UnderlineStyle() {
		case UlStyleDouble:
			codes = append(codes, "4:2")
		case UlStyleCurly:
			codes = append(codes, "4:3")
		case UlStyleDotted:
			codes = append(codes, "4:4")
		case UlStyleDashed:
			codes = append(codes, "4:5")
		default:
			codes = append(codes, "4")
		}
	}
	if (attr & Blink) > 0 {
		codes = append(codes, "5")
	}
	if (attr & Reverse) > 0 {
		codes = append(codes, "7")
	}
	if (attr & StrikeThrough) > 0 {
		codes = append(codes, "9")
	}
	return codes
}

func colorCodes(fg Color, bg Color) []string {
	codes := []string{}
	appendCode := func(c Color, offset int) {
		if c == colDefault {
			return
		}
		if c.is24() {
			r := (c >> 16) & 0xff
			g := (c >> 8) & 0xff
			b := (c) & 0xff
			codes = append(codes, fmt.Sprintf("%d;2;%d;%d;%d", 38+offset, r, g, b))
		} else if c >= colBlack && c <= colWhite {
			codes = append(codes, fmt.Sprintf("%d", int(c)+30+offset))
		} else if c > colWhite && c < 16 {
			codes = append(codes, fmt.Sprintf("%d", int(c)+90+offset-8))
		} else if c >= 16 && c < 256 {
			codes = append(codes, fmt.Sprintf("%d;5;%d", 38+offset, c))
		}
	}
	appendCode(fg, 0)
	appendCode(bg, 10)
	return codes
}

func ulColorCode(c Color) string {
	if c == colDefault {
		return ""
	}
	if c.is24() {
		r := (c >> 16) & 0xff
		g := (c >> 8) & 0xff
		b := (c) & 0xff
		return fmt.Sprintf("58;2;%d;%d;%d", r, g, b)
	}
	if c >= 0 && c < 256 {
		return fmt.Sprintf("58;5;%d", c)
	}
	return ""
}

// csiColor builds the SGR sequence for the given colors and attributes
// without emitting it. The sequence starts with a reset parameter, so it
// fully determines the SGR state on its own.
func (w *LightWindow) csiColor(fg Color, bg Color, ul Color, attr Attr) (bool, string) {
	codes := append(attrCodes(attr), colorCodes(fg, bg)...)
	if ulCode := ulColorCode(ul); ulCode != "" {
		codes = append(codes, ulCode)
	}
	if len(codes) == 0 {
		return false, "\x1b[0m"
	}
	return true, "\x1b[;" + strings.Join(codes, ";") + "m"
}

func (w *LightWindow) Print(text string) {
	w.cprint2(colDefault, w.bg, AttrRegular, text)
}

func cleanse(str string) string {
	return strings.ReplaceAll(str, "\x1b", "")
}

func (w *LightWindow) CPrint(pair ColorPair, text string) {
	_, code := w.csiColor(pair.Fg(), pair.Bg(), pair.Ul(), pair.Attr())
	w.renderer.setSGR(code)
	w.stderrInternal(cleanse(text), false, code)
}

func (w *LightWindow) cprint2(fg Color, bg Color, attr Attr, text string) {
	_, code := w.csiColor(fg, bg, colDefault, attr)
	w.renderer.setSGR(code)
	w.stderrInternal(cleanse(text), false, code)
}

func (w *LightWindow) fill(str string, resetCode string) FillReturn {
	allLines := strings.Split(str, "\n")
	for i, line := range allLines {
		lines := WrapLine(line, w.posx, w.width, w.tabstop, w.wrapSignWidth)
		for j, wl := range lines {
			if w.posx < w.width {
				w.stderrInternal(wl.Text, false, resetCode)
				w.posx += wl.DisplayWidth
			}

			// Wrap line
			if j < len(lines)-1 || i < len(allLines)-1 {
				if w.posy+1 >= w.height {
					return FillSuspend
				}
				w.MoveAndClear(w.posy, w.posx)
				w.Move(w.posy+1, 0)
				w.renderer.setSGR(resetCode)
				if len(lines) > 1 {
					sign := w.wrapSign
					width := w.wrapSignWidth
					if width > w.width {
						runes, truncatedWidth := util.Truncate(w.wrapSign, w.width)
						sign = string(runes)
						width = truncatedWidth
					}
					w.stderrInternal(DIM+sign, false, resetCode)
					w.renderer.invalidateSGR()
					w.renderer.setSGR(resetCode)
					w.Move(w.posy, width)
				}
			}
		}
	}
	if w.posx >= w.Width() {
		if w.posy+1 >= w.height {
			return FillSuspend
		}
		w.Move(w.posy+1, 0)
		w.renderer.setSGR(resetCode)
		return FillNextLine
	}
	return FillContinue
}

func (w *LightWindow) setBg() string {
	// The plain reset code for the default background is still required to
	// clear the dim attribute after ␍ in the preview window
	// e.g. printf "foo\rbar" | fzf --ansi --preview 'printf "foo\rbar"'
	_, code := w.csiColor(colDefault, w.bg, colDefault, AttrRegular)
	w.renderer.setSGR(code)
	return code
}

func (w *LightWindow) LinkBegin(uri string, params string) {
	w.renderer.queued.WriteString("\x1b]8;" + params + ";" + uri + "\x1b\\")
}

func (w *LightWindow) LinkEnd() {
	w.renderer.queued.WriteString("\x1b]8;;\x1b\\")
}

func (w *LightWindow) Fill(text string) FillReturn {
	w.Move(w.posy, w.posx)
	code := w.setBg()
	return w.fill(text, code)
}

func (w *LightWindow) CFill(fg Color, bg Color, ul Color, attr Attr, text string) FillReturn {
	w.Move(w.posy, w.posx)
	if fg == colDefault {
		fg = w.fg
	}
	if bg == colDefault {
		bg = w.bg
	}
	if hasColors, resetCode := w.csiColor(fg, bg, ul, attr); hasColors {
		w.renderer.setSGR(resetCode)
		return w.fill(text, resetCode)
	}
	return w.fill(text, w.setBg())
}

func (w *LightWindow) FinishFill() {
	if w.posy < w.height {
		w.MoveAndClear(w.posy, w.posx)
	}
	for y := w.posy + 1; y < w.height; y++ {
		w.MoveAndClear(y, 0)
	}
}

func (w *LightWindow) Erase() {
	w.DrawBorder()
	w.Move(0, 0)
	w.FinishFill()
	w.Move(0, 0)
}

func (w *LightWindow) EraseMaybe() bool {
	return false
}

func (w *LightWindow) SetWrapSign(sign string, width int) {
	w.wrapSign = sign
	w.wrapSignWidth = width
}

func (r *LightRenderer) HideCursor() {
	r.showCursor = false
	r.csi("?25l")
}

func (r *LightRenderer) ShowCursor() {
	r.showCursor = true
	r.csi("?25h")
}
