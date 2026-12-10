package simplex

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestLinks(t *testing.T) {
	for _, tc := range []struct {
		in     string
		isLink bool
		found  string
	}{
		{"https://smp.local/a#sJz4Uudn-xMOEf0swyaZy?p=5223&c=BfZZJb8b6itx", true, "https://smp.local/a#sJz4Uudn-xMOEf0swyaZy?p=5223&c=BfZZJb8b6itx"},
		{"https://smp4.simplex.im/i#abc", true, "https://smp4.simplex.im/i#abc"},
		{"https://simplex.chat/contact#/?v=2-7&smp=smp%3A%2F%2Fx", true, "https://simplex.chat/contact#/?v=2-7&smp=smp%3A%2F%2Fx"},
		{"simplex:/invitation#/?v=2&smp=x", true, "simplex:/invitation#/?v=2&smp=x"},
		{"Add me: https://smp.example.org/c#xyz.", false, "https://smp.example.org/c#xyz"},
		{"@alice:example.org", false, ""},
		{"+4917012345678", false, ""},
		{"https://example.org/about", false, ""},
	} {
		if got := IsLink(tc.in); got != tc.isLink {
			t.Errorf("IsLink(%q) = %v", tc.in, got)
		}
		if got := FindLink(tc.in); got != tc.found {
			t.Errorf("FindLink(%q) = %q", tc.in, got)
		}
	}
}

func TestProcessArgs(t *testing.T) {
	dir := t.TempDir()
	pc := ProcessConfig{
		Binary:      "simplex-chat",
		Dir:         dir,
		Key:         "k3y",
		DisplayName: "Ada",
		SMPServers:  []string{"smp://a@one", "smp://b@two"},
	}
	args := pc.Args(5225)
	for _, want := range [][]string{
		{"-d", filepath.Join(dir, "simplex")},
		{"-k", "k3y"},
		{"-p", "5225"},
		{"--user-display-name", "Ada"},
		{"--server", "smp://a@one smp://b@two"},
		{"--auto-accept-files", "0"},
	} {
		i := slices.Index(args, want[0])
		if i < 0 || i+1 >= len(args) || args[i+1] != want[1] {
			t.Errorf("args %v lack %v", args, want)
		}
	}
	if slices.Contains(args, "--xftp-server") {
		t.Error("xftp servers set although none configured")
	}

	// Once the database exists the profile is never created again.
	if err := os.WriteFile(filepath.Join(dir, "simplex_chat.db"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if slices.Contains(pc.Args(5225), "--user-display-name") {
		t.Error("display name passed for an existing profile")
	}
}
