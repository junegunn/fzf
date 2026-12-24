//go:build !windows

package tui

import (
	"os"
	"strings"
	"testing"
	"time"

	"golang.org/x/term"
)

// Drives queryStartup against a terminal simulated by pipes, with the replies
// already queued so the exchange is deterministic.
func replyingTerminal(t *testing.T, replies string) (*LightRenderer, func() string) {
	t.Helper()
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := inW.WriteString(replies); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); inW.Close(); outR.Close() })

	r := &LightRenderer{ttyin: inR, ttyout: outW, escDelay: defaultEscDelay}
	written := func() string {
		outW.Close()
		var sb strings.Builder
		buf := make([]byte, 4096)
		for {
			n, err := outR.Read(buf)
			sb.Write(buf[:n])
			if err != nil {
				break
			}
		}
		return sb.String()
	}
	return r, written
}

const eraseEcho = "\b \b"

func TestQueryStartup(t *testing.T) {
	t.Setenv("TERM_PROGRAM", "")
	for _, tc := range []struct {
		name     string
		replies  string
		row, col int
		paste    string // "", "true" or "false"
		erase    int    // columns the echo took, and so erasures expected
	}{
		{
			name:    "mode already set",
			replies: "\x1b[5;10R\x1b[?2004;1$y\x1b[5;10R",
			row:     4, col: 9, paste: "true",
		},
		{
			name:    "mode reset",
			replies: "\x1b[5;10R\x1b[?2004;2$y\x1b[5;10R",
			row:     4, col: 9, paste: "false",
		},
		{
			name:    "mode not recognized",
			replies: "\x1b[5;10R\x1b[?2004;0$y\x1b[5;10R",
			row:     4, col: 9,
		},
		{
			// Answers the position queries but ignores DECRQM without printing
			name:    "query ignored",
			replies: "\x1b[5;10R\x1b[5;10R",
			row:     4, col: 9,
		},
		{
			// macOS Terminal.app: ends the sequence at '$' and prints the 'p'
			name:    "query echoed",
			replies: "\x1b[5;10R\x1b[5;11R",
			row:     4, col: 9, erase: 1,
		},
		{
			// A terminal that prints more of what it could not parse
			name:    "longer echo",
			replies: "\x1b[5;10R\x1b[5;13R",
			row:     4, col: 9, erase: 3,
		},
		{
			// The echo wrapped to the next line, where erasing would guess
			name:    "echo wrapped",
			replies: "\x1b[5;80R\x1b[6;1R",
			row:     4, col: 79,
		},
		{
			name:    "no reply at all",
			replies: "",
			row:     -1, col: -1,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r, written := replyingTerminal(t, tc.replies)
			row, col, pasteWasSet := r.queryStartup()

			if row != tc.row || col != tc.col {
				t.Errorf("offset (%d,%d), want (%d,%d)", row, col, tc.row, tc.col)
			}
			paste := ""
			if pasteWasSet != nil {
				paste = "false"
				if *pasteWasSet {
					paste = "true"
				}
			}
			if paste != tc.paste {
				t.Errorf("pasteWasSet %q, want %q", paste, tc.paste)
			}

			out := written()
			if got := strings.Count(out, eraseEcho); got != tc.erase {
				t.Errorf("erased %d columns, want %d (wrote %q)", got, tc.erase, out)
			}
			// The paste mode query has to sit between two position queries
			if want := "\x1b[6n\x1b[?2004$p\x1b[6n"; !strings.Contains(out, want) {
				t.Errorf("queries %q, want %q in order", out, want)
			}
		})
	}
}

func TestQueryStartupTerminalApp(t *testing.T) {
	t.Setenv("TERM_PROGRAM", "Apple_Terminal")
	r, written := replyingTerminal(t, "\x1b[5;10R")
	row, col, pasteWasSet := r.queryStartup()
	if row != 4 || col != 9 || pasteWasSet != nil {
		t.Errorf("got (%d, %d, %v), want (4, 9, nil)", row, col, pasteWasSet)
	}
	out := written()
	if strings.Count(out, "\x1b[6n") != 1 || strings.Contains(out, "\x1b[?2004$p") {
		t.Errorf("expected only a cursor position query: %q", out)
	}
}

// The second-chance read has no time limit, so a key typed long after an
// unfinished sequence must not be dropped with it.
func TestLateKeyAfterUnfinishedSequence(t *testing.T) {
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); inW.Close() })
	inW.WriteString("\x1b[12")
	go func() {
		time.Sleep(2 * defaultEscDelay * time.Millisecond)
		inW.WriteString("x")
		time.Sleep(2 * defaultEscDelay * time.Millisecond)
		inW.WriteString("y") // ends the wait if x was dropped
	}()

	r := &LightRenderer{ttyin: inR, escDelay: defaultEscDelay}
	for range 3 {
		if ev := r.GetChar(false); ev.Type == Rune {
			if ev.Char != 'x' {
				t.Errorf("got %q, want 'x'", ev.Char)
			}
			return
		}
	}
	t.Error("the late key was dropped")
}

// On hangup the render loop may already be restoring the terminal.
func TestGetCharReadError(t *testing.T) {
	r, written := replyingTerminal(t, "")
	r.origState = &term.State{}
	r.ttyin.Close()
	expectEvents(t, r, []Event{{Type: Fatal}})
	if output := written(); output != "" {
		t.Errorf("input reader wrote to the terminal: %q", output)
	}
}

// Deliver the last key before EOF, then report the error when trying to
// finish the escape sequence.
func TestSecondChanceReadError(t *testing.T) {
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close() })
	inW.WriteString("x\x1b[12")
	inW.Close()

	r := &LightRenderer{ttyin: inR, escDelay: defaultEscDelay}
	expectEvents(t, r, []Event{{Type: Rune, Char: 'x'}, {Type: Fatal}})
}

// keepCallingFd calls f.Fd() in a loop, as the render loop does on every
// redraw, until the returned function is called
func keepCallingFd(f *os.File) func() {
	stop := make(chan struct{})
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		for {
			select {
			case <-stop:
				return
			default:
				f.Fd()
			}
		}
	}()
	return func() {
		close(stop)
		<-stopped
	}
}

// A terminal that sends `typed` before the mouse event is parsed, then answers
// a cursor position query with `answers`, sent apart in time. Returns
// everything fzf wrote.
func answeringTerminal(t *testing.T, typed string, answers ...string) (*LightRenderer, func() string) {
	return answeringTerminalWith(t, typed, nil, answers...)
}

// answeringTerminal that calls onQuery when it receives the query, before it
// answers
func answeringTerminalWith(t *testing.T, typed string, onQuery func(*LightRenderer), answers ...string) (*LightRenderer, func() string) {
	t.Helper()
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := inW.WriteString(typed); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); inW.Close() })

	r := &LightRenderer{ttyin: inR, ttyout: outW, escDelay: defaultEscDelay, offsetStale: true,
		maxHeightFunc: func(h int) int { return h }}
	r.mouse.Store(true)
	var sb strings.Builder
	done := make(chan struct{})
	go func() {
		defer close(done)
		buf := make([]byte, 4096)
		for {
			n, err := outR.Read(buf)
			sb.Write(buf[:n])
			if n > 0 && strings.Contains(string(buf[:n]), "\x1b[6n") {
				if onQuery != nil {
					onQuery(r)
				}
				for i, answer := range answers {
					if i > 0 {
						time.Sleep(defaultEscDelay / 2 * time.Millisecond)
					}
					inW.WriteString(answer)
				}
			}
			if err != nil {
				return
			}
		}
	}()

	written := func() string {
		outW.Close()
		<-done
		return sb.String()
	}
	return r, written
}

func expectEvents(t *testing.T, r *LightRenderer, want []Event) {
	t.Helper()
	for i, w := range want {
		ev := r.GetChar(false)
		if ev.Type != w.Type || ev.Char != w.Char {
			t.Fatalf("event %d: got %s %q, want %s %q", i, ev.Type.String(), ev.Char, w.Type.String(), w.Char)
		}
		if w.MouseEvent != nil && ev.MouseEvent.Y != w.MouseEvent.Y {
			t.Fatalf("event %d: got row %d, want %d", i, ev.MouseEvent.Y, w.MouseEvent.Y)
		}
	}
}

// Input that arrives while waiting for the reply is handled after the mouse
// event, in the original order. A modified F3 key is not taken for the reply.
func TestMouseOffsetRequery(t *testing.T) {
	press := "\x1b[<0;3;28M"
	r, written := answeringTerminal(t, press+"a", "b\x1b[1;2Rc\x1b[20;1Rd")
	r.yoffset = 24
	r.flushedY, r.flushedX = 2, 5

	expectEvents(t, r, []Event{
		{Type: Mouse, MouseEvent: &MouseEvent{Y: 27 - (20 - 1 - 2)}},
		{Type: Rune, Char: 'a'},
		{Type: Rune, Char: 'b'},
		{Type: Invalid}, // \e[1;2R, as before
		{Type: Rune, Char: 'c'},
		{Type: Rune, Char: 'd'},
	})
	if r.offsetStale || !r.mouse.Load() {
		t.Errorf("stale=%v mouse=%v", r.offsetStale, r.mouse.Load())
	}

	// No more queries once the offset is up to date
	r.buffer = append(r.buffer, press...)
	expectEvents(t, r, []Event{{Type: Mouse, MouseEvent: &MouseEvent{Y: 10}}})
	output := written()
	if strings.Count(output, "\x1b[6n") != 1 || !strings.Contains(output, "\x1b[G\x1b[6n\x1b[6G") {
		t.Errorf("unexpected output: %q", output)
	}
}

// Without a reply, the mouse event is dropped and mouse input is disabled,
// but the keys typed in the meantime are kept.
func TestMouseOffsetNoReply(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;28Mx")
	expectEvents(t, r, []Event{{Type: Invalid}, {Type: Rune, Char: 'x'}})
	if r.mouse.Load() {
		t.Error("mouse input not disabled")
	}
	if output := written(); !strings.Contains(output, "\x1b[?1000l") {
		t.Errorf("mouse modes not disabled: %q", output)
	}
}

// A reply that puts our area above the screen, as after a shrink before the
// redraw, drops the event but keeps mouse input
func TestMouseOffsetAboveScreen(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;5Mx", "\x1b[5;1R")
	r.flushedY = 15
	expectEvents(t, r, []Event{{Type: Invalid}, {Type: Rune, Char: 'x'}})
	if !r.mouse.Load() || !r.offsetStale {
		t.Errorf("mouse=%v stale=%v", r.mouse.Load(), r.offsetStale)
	}
	if output := written(); strings.Contains(output, "\x1b[?1000l") {
		t.Errorf("mouse modes disabled: %q", output)
	}
}

// No query once the terminal is handed over to another program
func TestMouseOffsetHandedOver(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;28Mx", "\x1b[20;1R")
	r.handedOver = true
	expectEvents(t, r, []Event{{Type: Invalid}, {Type: Rune, Char: 'x'}})
	if output := written(); strings.Contains(output, "\x1b[6n") {
		t.Errorf("unexpected query: %q", output)
	}
}

// SIGCONT after the suspend action has already resumed fzf must not enter the
// alternate screen again
func TestResumeWithoutPause(t *testing.T) {
	r, written := answeringTerminal(t, "")
	r.fullscreen = true
	r.origState = &term.State{}
	r.Pause(true)
	r.Resume(true, true)
	r.Resume(true, true)
	if output := written(); strings.Count(output, "\x1b[?1049h") != 1 {
		t.Errorf("unexpected output: %q", output)
	}
}

// CTRL-Z reaches fzf while a slow --info-command has paused it if the terminal
// had ISIG off when fzf started. The info command resumes fzf first, and the
// reinit must still enter the alternate screen again.
func TestSuspendDuringPause(t *testing.T) {
	r, written := answeringTerminal(t, "")
	r.fullscreen = true
	r.origState = &term.State{}
	r.Pause(false)
	r.Pause(true)
	r.Resume(false, false)
	r.Resume(true, true)
	if output := written(); strings.LastIndex(output, "\x1b[?1049h") < strings.LastIndex(output, "\x1b[?1049l") {
		t.Errorf("not on the alternate screen: %q", output)
	}
}

// The offset is always zero in fullscreen mode
func TestMouseOffsetFullscreen(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;28M")
	r.fullscreen = true
	expectEvents(t, r, []Event{{Type: Mouse, MouseEvent: &MouseEvent{Y: 27}}})
	if output := written(); strings.Contains(output, "\x1b[6n") {
		t.Errorf("unexpected query: %q", output)
	}
}

// The query must end by the deadline when the terminal hangs up, instead of
// reading EOF as input forever
func TestMouseOffsetEOF(t *testing.T) {
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	outR, outW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); outR.Close(); outW.Close() })
	inW.WriteString("\x1b[<0;3;28M")
	go func() {
		buf := make([]byte, 4096)
		for {
			n, err := outR.Read(buf)
			if strings.Contains(string(buf[:n]), "\x1b[6n") || err != nil {
				inW.Close()
				return
			}
		}
	}()

	r := &LightRenderer{ttyin: inR, ttyout: outW, escDelay: defaultEscDelay, offsetStale: true}
	r.mouse.Store(true)
	done := make(chan Event, 1)
	go func() { done <- r.GetChar(false) }()
	select {
	case ev := <-done:
		if ev.Type != Invalid {
			t.Errorf("got %s, want Invalid", ev.Type.String())
		}
	case <-time.After(2 * queryTimeout):
		t.Fatal("query did not end after EOF")
	}
}

// A key sequence cut off right after the reply must not reach the parser
// before the rest of it arrives
func TestMouseOffsetSplitKeyAfterReply(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;28M", "\x1b[20;1R\x1b", "[A")
	r.flushedY = 2
	expectEvents(t, r, []Event{{Type: Mouse, MouseEvent: &MouseEvent{Y: 10}}, {Type: Up}})
	written()
}

// CTRL-SPACE right before the reply is input, not part of the reply
func TestMouseOffsetCtrlSpaceBeforeReply(t *testing.T) {
	r, written := answeringTerminal(t, "\x1b[<0;3;28M", "a\x00\x1b[20;1Rb")
	r.flushedY = 2
	expectEvents(t, r, []Event{
		{Type: Mouse, MouseEvent: &MouseEvent{Y: 10}},
		{Type: Rune, Char: 'a'},
		{Type: CtrlSpace},
		{Type: Rune, Char: 'b'},
	})
	written()
}

// A full redraw marks the offset stale even if the size is unchanged
func TestMouseOffsetStaleOnRefresh(t *testing.T) {
	r, written := answeringTerminal(t, "")
	r.offsetStale = false
	r.Refresh()
	if !r.offsetStale {
		t.Error("offset not marked stale")
	}
	written()
}

// A redraw during the round trip keeps the offset stale, as the content may
// have moved after the terminal answered
func TestMouseOffsetRedrawDuringQuery(t *testing.T) {
	r, written := answeringTerminalWith(t, "\x1b[<0;3;28M", (*LightRenderer).Refresh, "\x1b[20;1R")
	expectEvents(t, r, []Event{{Type: Mouse, MouseEvent: &MouseEvent{Y: 8}}})
	if !r.offsetStale {
		t.Error("offset no longer stale")
	}
	written()
}

// Input after the reply that the read cut off is read before parsing, so that
// a character is not split at the end of a read
func TestMouseOffsetReadAllAfterReply(t *testing.T) {
	reply := "\x1b[20;1R"
	filler := strings.Repeat("a", 1024-len(reply)-1)
	r, written := answeringTerminal(t, "\x1b[<0;3;28M", reply+filler+"é")
	expectEvents(t, r, []Event{{Type: Mouse, MouseEvent: &MouseEvent{Y: 8}}})
	for range filler {
		expectEvents(t, r, []Event{{Type: Rune, Char: 'a'}})
	}
	expectEvents(t, r, []Event{{Type: Rune, Char: 'é'}})
	written()
}

// Another goroutine can put the file in blocking mode at any time by calling
// Fd(), as the render loop does on every redraw. Reading what has arrived
// must not wait for more input then.
func TestMouseOffsetFdFromOtherGoroutine(t *testing.T) {
	r, written := answeringTerminalWith(t, "\x1b[<0;3;28M", func(r *LightRenderer) {
		t.Cleanup(keepCallingFd(r.ttyin))
	}, "\x1b[20;1R")
	done := make(chan Event, 1)
	go func() { done <- r.GetChar(false) }()
	select {
	case ev := <-done:
		if ev.Type != Mouse {
			t.Errorf("got %s, want Mouse", ev.Type.String())
		}
	case <-time.After(2 * queryTimeout):
		t.Fatal("blocked reading after the reply")
	}
	written()
}

// A key must not wait for the next keystroke when another goroutine puts the
// file in blocking mode while the key is read, as the render loop does by
// calling Fd() on every redraw
func TestGetCharFdFromOtherGoroutine(t *testing.T) {
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); inW.Close() })
	out, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	r := &LightRenderer{ttyin: inR, ttyout: out, escDelay: defaultEscDelay}
	t.Cleanup(keepCallingFd(r.ttyin))
	for _, key := range "abcde" {
		inW.WriteString(string(key))
		done := make(chan Event, 1)
		go func() { done <- r.GetChar(false) }()
		select {
		case ev := <-done:
			if ev.Char != key {
				t.Fatalf("got %q, want %q", ev.Char, key)
			}
		case <-time.After(10 * defaultEscDelay * time.Millisecond):
			t.Fatalf("blocked after reading %q", key)
		}
	}
}

// Pausing in the middle of a frame, as a slow --info-command does, sends the
// mode sequences but not the part of the frame queued so far
func TestPauseKeepsQueuedFrame(t *testing.T) {
	inR, inW, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { inR.Close(); inW.Close() })
	out, err := os.CreateTemp(t.TempDir(), "out")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { out.Close() })
	written := func() string {
		data, err := os.ReadFile(out.Name())
		if err != nil {
			t.Fatal(err)
		}
		return string(data)
	}

	r := &LightRenderer{ttyin: inR, ttyout: out, origState: &term.State{}}
	r.mouse.Store(true)
	r.queued.WriteString("frame")
	r.Pause(false)
	if output := written(); strings.Contains(output, "frame") || !strings.Contains(output, "\x1b[?1000l") {
		t.Errorf("after Pause: %q", output)
	}
	r.Resume(false, false)
	if output := written(); !strings.Contains(output, "frame\x1b[?1000h") {
		t.Errorf("after Resume: %q", output)
	}
}
