package main

import (
	"bytes"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestTrayIcon(t *testing.T) {
	data := trayIcon()
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode tray icon: %v", err)
	}
	if b := img.Bounds(); b.Dx() != 32 || b.Dy() != 32 {
		t.Errorf("tray icon is %dx%d, want 32x32", b.Dx(), b.Dy())
	}
	ink := 0
	for y := 0; y < 32; y++ {
		for x := 0; x < 32; x++ {
			if _, _, _, a := img.At(x, y).RGBA(); a > 0x8000 {
				ink++
			}
		}
	}
	if ink < 150 {
		t.Errorf("tray icon has %d opaque pixels, want a drawn lock", ink)
	}
}

func TestConfigRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("IMLOCK_CONFIG", path)

	a := &app{}
	a.load()
	if !a.firstRun {
		t.Error("a missing file is the first run")
	}
	a.mu.Lock()
	a.cfg = config{Locked: true, LockedID: "com.apple.keylayout.ABC"}
	a.mu.Unlock()
	a.save()

	b := &app{}
	b.load()
	if b.firstRun {
		t.Error("a saved file is not the first run")
	}
	if got := b.state(); got.cfg.LockedID != "com.apple.keylayout.ABC" || !got.cfg.Locked {
		t.Errorf("loaded %+v", got.cfg)
	}
	if _, err := os.Stat(path); err != nil {
		t.Errorf("config not written: %v", err)
	}
}

func TestShortName(t *testing.T) {
	for name, want := range map[string]string{
		"微信输入法": "微信",
		"豆包输入法": "豆包",
		"ABC":   "ABC",
		"":      "?",
	} {
		if got := shortName(name); got != want {
			t.Errorf("shortName(%q) = %q, want %q", name, got, want)
		}
	}
}
