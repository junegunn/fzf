package fzf

import (
	"testing"

	"github.com/junegunn/fzf/src/util"
)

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
		matcher.Reset(nil, []rune("new"), cancelLast, true, false, revision{minor: 1})
		go matcher.Loop()
		events.Wait(func(events *util.Events) {
			result := (*events)[EvtSearchFin].(MatchResult)
			if result.query != "new" || !result.final() || result.merger.revision.minor != 1 {
				t.Errorf("cancelLast=%t: got an outdated search for %q", cancelLast, result.query)
			}
		})
		matcher.Stop()
	}
}
