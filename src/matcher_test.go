package fzf

import (
	"testing"
	"time"

	"github.com/junegunn/fzf/src/util"
)

func TestMatcherProgressDoesNotBlock(t *testing.T) {
	matcher := Matcher{eventBox: util.NewEventBox()}
	startedAt := time.Now().Add(-2 * progressMinDuration)
	matcher.reportProgress(startedAt, 1, 4)
	if !matcher.eventBox.Peek(EvtSearchProgress) {
		t.Fatal("missing progress update")
	}
	matcher.eventBox.Wait(func(events *util.Events) {
		// The coordinator holds the event lock while canceling a scan.
		done := make(chan struct{})
		go func() {
			matcher.reportProgress(startedAt, 2, 4)
			close(done)
		}()
		select {
		case <-done:
			if got := (*events)[EvtSearchProgress]; got != float32(0.25) {
				t.Errorf("unexpected progress update: %v", got)
			}
		case <-time.After(time.Second):
			t.Error("progress update blocked on the coordinator")
		}
	})
}

func TestMatcherKeepsLatestRequest(t *testing.T) {
	for _, cancelLast := range []bool{false, true} {
		cache := NewChunkCache()
		events := util.NewEventBox()
		matcher := NewMatcher(cache, func(query []rune) *Pattern {
			return buildPatternWith(cache, query)
		}, false, false, events, revision{}, 1)

		// Simulate a reader update and a user search arriving in either
		// order while the matcher is busy with a previous scan.
		matcher.Reset(nil, []rune("old"), !cancelLast, false, false, revision{})
		matcher.reset(MatchRequest{final: true, headerLines: 1, revision: revision{minor: 1}}, []rune("new"), cancelLast)
		go matcher.Loop()
		events.Wait(func(events *util.Events) {
			result := (*events)[EvtSearchFin].(MatchResult)
			if result.query != "new" || result.headerLines != 1 || !result.final() || result.merger.revision.minor != 1 {
				t.Errorf("cancelLast=%t: got an outdated search for %q", cancelLast, result.query)
			}
		})
		matcher.Stop()
	}
}
