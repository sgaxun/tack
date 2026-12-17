package main

import "testing"

func TestCollectAndDetectShortcutConflicts(t *testing.T) {
	var cfg config
	cfg.MenuBar.Shortcut = "Super+Shift+M"
	cfg.Capture.Shortcut = "Super+Shift+A"
	cfg.Capture.OCRShortcut = "cmd+shift+a"
	cfg.Gesture.Layout.Shortcuts = map[string]string{
		"layout_left": "Control+Option+Left",
	}

	entries := collectAllShortcuts(cfg)
	if len(entries) != 4 {
		t.Fatalf("expected 4 shortcut entries, got %d", len(entries))
	}
	conflicts := detectShortcutConflicts(entries)
	if len(conflicts) != 1 {
		t.Fatalf("expected 1 conflict group, got %d: %+v", len(conflicts), conflicts)
	}
	key := normalizeShortcutKey("Super+Shift+A")
	if len(conflicts[key]) != 2 {
		t.Fatalf("expected 2 entries in conflict group %q, got %d", key, len(conflicts[key]))
	}
}
