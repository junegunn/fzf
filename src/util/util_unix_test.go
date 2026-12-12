//go:build !windows

package util

import (
	"os/exec"
	"testing"
)

func TestNushellQuoteEntry(t *testing.T) {
	x := NewExecutor("/usr/bin/nu -c")
	for _, test := range []struct{ entry, want string }{
		{`x'; touch pwn; 'y`, `"x'; touch pwn; 'y"`},
		{`x"; touch pwn; "y`, `"x\"; touch pwn; \"y"`},
		{`a\`, `"a\\"`},
		{`\n $env.HOME (ls)`, `"\\n $env.HOME (ls)"`},
	} {
		if got := x.QuoteEntry(test.entry); got != test.want {
			t.Errorf("QuoteEntry(%q) = %q; want %q", test.entry, got, test.want)
		}
	}

	nu, err := exec.LookPath("nu")
	if err != nil {
		t.Skip("nu not found")
	}
	x = NewExecutor(nu + " -c")
	for _, entry := range []string{
		`x'; print pwn; 'y`, `x"; print pwn; "y`, `a\`, `\n`, `\"`, `''`,
		`$env.HOME`, `$(pwd)`, `(ls)`, `{x}`, "a\nb\tc\rd\x1be", "한글 🌑",
	} {
		out, err := x.ExecCommand("print -n "+x.QuoteEntry(entry), false).Output()
		if err != nil || string(out) != entry {
			t.Errorf("entry %q: got %q, err %v", entry, out, err)
		}
	}
}
