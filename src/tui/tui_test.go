package tui

import "testing"

func TestPreview2Scrollbar(t *testing.T) {
	for _, tc := range []struct {
		border, scrollbar, want ColorAttr
	}{
		{NewColorAttr(), NewColorAttr(), ColorAttr{colRed, Dim}},
		{ColorAttr{colUndefined, Underline}, NewColorAttr(), ColorAttr{colGreen, Underline}},
		{ColorAttr{colBlue, AttrUndefined}, NewColorAttr(), ColorAttr{colBlue, Dim}},
		{ColorAttr{colBlue, Dim}, ColorAttr{colRed, Underline}, ColorAttr{colRed, Underline}},
	} {
		theme := *EmptyTheme
		theme.PreviewBorder = ColorAttr{colGreen, Dim}
		theme.PreviewScrollbar = ColorAttr{colRed, Dim}
		theme.Preview2Border, theme.Preview2Scrollbar = tc.border, tc.scrollbar
		InitTheme(&theme, Dark256, false, false, false, false, false, false)
		if got := theme.Preview2Scrollbar; got != tc.want {
			t.Errorf("border %v, scrollbar %v: got %v, want %v", tc.border, tc.scrollbar, got, tc.want)
		}
	}
}

func TestHighlightBgUndefinedInBaseThemes(t *testing.T) {
	// The zero value is black, which would paint every match.
	for name, theme := range map[string]*ColorTheme{
		"NoColorTheme": NoColorTheme, "EmptyTheme": EmptyTheme,
		"Default16": Default16, "Dark256": Dark256, "Light256": Light256,
	} {
		for field, attr := range map[string]ColorAttr{
			"MatchBg": theme.MatchBg, "CurrentMatchBg": theme.CurrentMatchBg, "SelectedMatchBg": theme.SelectedMatchBg,
		} {
			if attr.IsColorDefined() {
				t.Errorf("%s.%s should be undefined: %v", name, field, attr)
			}
		}
	}
}

func TestHighlightBgInheritance(t *testing.T) {
	undefined := NewColorAttr()
	yellow := ColorAttr{colYellow, AttrUndefined}
	blue := ColorAttr{colBlue, AttrUndefined}
	disabled := ColorAttr{colDefault, AttrUndefined}
	for _, tc := range []struct {
		match, current, selected  ColorAttr
		wantCurrent, wantSelected Color
	}{
		{undefined, undefined, undefined, colUndefined, colUndefined},
		// current-hl-bg does not inherit hl-bg, just as hl+ does not inherit hl
		{yellow, undefined, undefined, colUndefined, colYellow},
		{yellow, blue, blue, colBlue, colBlue},
		// An explicit -1 disables the inherited highlight background
		{yellow, undefined, disabled, colUndefined, colDefault},
	} {
		theme := *EmptyTheme
		theme.MatchBg, theme.CurrentMatchBg, theme.SelectedMatchBg = tc.match, tc.current, tc.selected
		InitTheme(&theme, Dark256, false, false, false, false, false, false)
		if theme.CurrentMatchBg.Color != tc.wantCurrent || theme.SelectedMatchBg.Color != tc.wantSelected {
			t.Errorf("%v/%v/%v: got current %v, selected %v", tc.match, tc.current, tc.selected,
				theme.CurrentMatchBg.Color, theme.SelectedMatchBg.Color)
		}
	}
}

func TestWrapLine(t *testing.T) {
	// Basic wrapping
	lines := WrapLine("hello world", 0, 7, 8, 2)
	if len(lines) != 2 || lines[0].Text != "hello w" || lines[1].Text != "orld" {
		t.Errorf("Basic wrap: %v", lines)
	}

	// Exact fit - no wrapping needed
	lines = WrapLine("hello", 0, 5, 8, 2)
	if len(lines) != 1 || lines[0].Text != "hello" || lines[0].DisplayWidth != 5 {
		t.Errorf("Exact fit: %v", lines)
	}

	// With prefix length
	lines = WrapLine("hello", 3, 5, 8, 2)
	if len(lines) != 2 || lines[0].Text != "he" || lines[1].Text != "llo" {
		t.Errorf("Prefix length: %v", lines)
	}

	// Empty string
	lines = WrapLine("", 0, 10, 8, 2)
	if len(lines) != 1 || lines[0].Text != "" || lines[0].DisplayWidth != 0 {
		t.Errorf("Empty string: %v", lines)
	}

	// Continuation lines account for wrapSignWidth
	lines = WrapLine("abcdefghij", 0, 5, 8, 2)
	// First line: "abcde" (5 chars fit in width 5)
	// Continuation max: 5-2=3, so "fgh" then "ij"
	if len(lines) != 3 || lines[0].Text != "abcde" || lines[1].Text != "fgh" || lines[2].Text != "ij" {
		t.Errorf("Continuation: %v", lines)
	}

	// Tab expansion
	lines = WrapLine("\there", 0, 10, 4, 2)
	if len(lines) != 1 || lines[0].DisplayWidth != 8 {
		t.Errorf("Tab: %v", lines)
	}

	// A double-width character cannot use the last column on either row.
	lines = WrapLine("漢漢漢漢", 0, 5, 8, 2)
	if len(lines) != 3 || lines[0].Text != "漢漢" || lines[1].Text != "漢" || lines[2].Text != "漢" {
		t.Errorf("Wide characters: %v", lines)
	}
	if got := WrappedLineCount("漢漢漢漢", 0, 5, 8, 2); got != len(lines) {
		t.Errorf("Counted %d rows, rendered %d", got, len(lines))
	}
}

func TestHexToColor(t *testing.T) {
	assert := func(expr string, r, g, b int) {
		color := HexToColor(expr)
		if !color.is24() ||
			int((color>>16)&0xff) != r ||
			int((color>>8)&0xff) != g ||
			int((color)&0xff) != b {
			t.Fail()
		}
	}

	assert("#ff0000", 255, 0, 0)
	assert("#010203", 1, 2, 3)
	assert("#102030", 16, 32, 48)
	assert("#ffffff", 255, 255, 255)
}
