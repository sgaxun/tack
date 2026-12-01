package main

import (
	"bytes"
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

func TestTrayIcon(t *testing.T) {
	data := trayPNG
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		t.Fatalf("decode tray icon: %v", err)
	}
	if b := img.Bounds(); b.Dx() != 64 || b.Dy() != 64 {
		t.Errorf("tray icon is %dx%d, want 64x64", b.Dx(), b.Dy())
	}
	ink := 0
	for y := 0; y < 64; y++ {
		for x := 0; x < 64; x++ {
			if _, _, _, a := img.At(x, y).RGBA(); a > 0x8000 {
				ink++
			}
		}
	}
	if ink < 400 {
		t.Errorf("tray icon has %d opaque pixels, want a drawn lock", ink)
	}
}

func TestConfigRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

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

func TestConfigPathUsesApplicationSupport(t *testing.T) {
	t.Setenv("TACK_CONFIG", "")
	home := t.TempDir()
	t.Setenv("HOME", home)
	got := configPath()
	want := filepath.Join(home, "Library", "Application Support", "Tack", "config.json")
	if got != want {
		t.Errorf("configPath() = %q, want %q", got, want)
	}
}
