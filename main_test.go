package main

import (
	"bytes"
	"image/png"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"tack/internal/gesture"
	gesturemod "tack/modules/gesture"
)

func TestMonitorConfigRoundTrip(t *testing.T) {
	old, err := importFullConfigJSON([]byte(`{"gesture":{}}`), config{})
	if err != nil || old.SystemMonitorDisabled {
		t.Fatalf("legacy settings should enable monitoring: %v", err)
	}
	for _, disabled := range []bool{false, true} {
		data, err := exportFullConfigJSON(config{SystemMonitorDisabled: disabled})
		if err != nil {
			t.Fatal(err)
		}
		got, err := importFullConfigJSON(data, config{SystemMonitorDisabled: !disabled})
		if err != nil || got.SystemMonitorDisabled != disabled {
			t.Fatalf("monitor disabled=%v: import failed: %v", disabled, err)
		}
	}
}

func TestGestureSwitchIndependentFromOtherListeners(t *testing.T) {
	a := &app{}
	for _, enabled := range []bool{false, true} {
		cfg := a.toNativeGestureConfig(gesture.Config{Enabled: enabled, ButtonsEnabled: true})
		if cfg.GesturesEnabled != enabled || !cfg.ButtonsEnabled {
			t.Fatalf("gestures=%v buttons=%v", cfg.GesturesEnabled, cfg.ButtonsEnabled)
		}
	}
}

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

func TestLoadNormalizesGestureConfigAndPreservesLegacyFields(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

	// Missing file (first run) still normalizes gesture defaults.
	first := &app{}
	first.load()
	if !first.firstRun {
		t.Fatal("expected firstRun = true")
	}
	if len(first.cfg.Gesture.Rules) != 5 {
		t.Errorf("first-run gesture rules = %d, want 5", len(first.cfg.Gesture.Rules))
	}
	if first.cfg.Gesture.Enabled {
		t.Error("expected first-run gesture enabled = false")
	}

	// Legacy config without "gesture" key preserves locked/lockedID and populates defaults.
	if err := os.WriteFile(path, []byte(`{"locked":true,"lockedID":"com.apple.keylayout.ABC"}`), 0o644); err != nil {
		t.Fatal(err)
	}
	legacy := &app{}
	legacy.load()
	if !legacy.cfg.Locked || legacy.cfg.LockedID != "com.apple.keylayout.ABC" {
		t.Errorf("legacy fields lost: %+v", legacy.cfg)
	}
	if len(legacy.cfg.Gesture.Rules) != 5 || legacy.cfg.Gesture.Threshold != 12 {
		t.Errorf("gesture defaults not normalized: %+v", legacy.cfg.Gesture)
	}
}

func TestToggleExcludeFrontAppAndNativeConfig(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

	a := &app{}
	a.load()
	a.lastFrontApp = gesturemod.AppInfo{BundleID: "com.apple.Safari", Name: "Safari"}

	a.toggleExcludeFrontApp(true)
	if !isBundleExcluded(a.cfg.Gesture.Excluded, "com.apple.Safari") {
		t.Fatal("expected com.apple.Safari to be excluded")
	}
	native := a.toNativeGestureConfig(a.cfg.Gesture)
	if len(native.ExcludedBundleIDs) != 1 || native.ExcludedBundleIDs[0] != "com.apple.Safari" {
		t.Errorf("ExcludedBundleIDs = %v, want [com.apple.Safari]", native.ExcludedBundleIDs)
	}

	a.toggleExcludeFrontApp(false)
	if isBundleExcluded(a.cfg.Gesture.Excluded, "com.apple.Safari") {
		t.Fatal("expected com.apple.Safari to be removed from exclusions")
	}

	// Verify custom rule round-trips through save/load.
	a.cfg.Gesture.Rules = append(a.cfg.Gesture.Rules, gesture.Rule{
		ID:      "custom-1",
		Name:    "Open URL",
		Enabled: true,
		Pattern: []gesture.Dir{gesture.DirU, gesture.DirR},
		Action:  gesture.ActionCommand,
		Command: "https://example.com",
	})
	a.save()

	b := &app{}
	b.load()
	if len(b.cfg.Gesture.Rules) != 6 {
		t.Errorf("reloaded rules = %d, want 6", len(b.cfg.Gesture.Rules))
	}
}

func TestNativeButtonConfigAndSummary(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

	a := &app{}
	a.load()

	native := a.toNativeGestureConfig(a.cfg.Gesture)
	if native.ButtonsEnabled || native.InterceptMiddle || native.InterceptBack || native.InterceptForward || native.DivertLogiModeShift {
		t.Fatalf("expected all button intercepts disabled by default, got %+v", native)
	}

	// Enable buttons and verify native config reflects them.
	a.cfg.Gesture.ButtonsEnabled = true
	for i := range a.cfg.Gesture.Buttons {
		if a.cfg.Gesture.Buttons[i].Button != gesture.ButtonBack {
			a.cfg.Gesture.Buttons[i].Enabled = true
		}
	}
	native = a.toNativeGestureConfig(a.cfg.Gesture)
	if !native.ButtonsEnabled || !native.InterceptMiddle || native.InterceptBack || !native.InterceptForward || !native.DivertLogiModeShift {
		t.Errorf("expected enabled buttons except back in native config, got %+v", native)
	}

	if got := buttonActionSummary(gesture.ButtonRule{Action: gesture.ActionSystem, SystemAction: gesture.SystemSpaceLeft}); got != "桌面向左" {
		t.Errorf("buttonActionSummary(space_left) = %q, want 桌面向左", got)
	}
	if got := buttonActionSummary(gesture.ButtonRule{Action: gesture.ActionShortcut, Shortcut: "F8"}); got != "F8" {
		t.Errorf("buttonActionSummary(F8) = %q, want F8", got)
	}

	// Per-device mouse profiles bridge accurately to NativeConfig.
	a.cfg.Gesture.MouseProfiles = []gesture.MouseProfile{
		{
			Product:        "MX Master 3S",
			IsLogitech:     true,
			ReverseScroll:  true,
			ScrollSpeed:    2.0,
			ButtonsEnabled: true,
			Buttons: []gesture.ButtonRule{
				{Button: gesture.ButtonMiddle, Enabled: true},
				{Button: gesture.ButtonLogiModeShift, Enabled: true},
				{Button: gesture.ButtonLogiGesture, Enabled: true},
			},
		},
		{
			Product:        "Keychron M3",
			ReverseScroll:  false,
			ScrollSpeed:    1.5,
			ButtonsEnabled: true,
			Buttons: []gesture.ButtonRule{
				{Button: gesture.MouseButtonID("button_5"), Enabled: true},
			},
		},
	}
	native = a.toNativeGestureConfig(a.cfg.Gesture)
	if len(native.MouseProfiles) != 2 {
		t.Fatalf("len(native.MouseProfiles) = %d, want 2", len(native.MouseProfiles))
	}
	if native.MouseProfiles[0].Product != "MX Master 3S" || len(native.MouseProfiles[0].DivertLogiCIDs) != 2 {
		t.Fatalf("unexpected Logitech native profile: %+v", native.MouseProfiles[0])
	}
	if native.MouseProfiles[1].Product != "Keychron M3" || len(native.MouseProfiles[1].InterceptButtons) != 1 || native.MouseProfiles[1].InterceptButtons[0] != 5 {
		t.Fatalf("unexpected non-Logitech native profile: %+v", native.MouseProfiles[1])
	}
}

func TestAppVersionParsing(t *testing.T) {
	if want := parseAppVersion(mygoManifest); appVersion == "" || appVersion != want {
		t.Errorf("appVersion = %q, want %q", appVersion, want)
	}
	cases := []struct {
		name string
		raw  string
		want string
	}{
		{"semver", `{"version":"1.2.3"}`, "1.2.3"},
		{"leading_v", `{"version":"v1.2.3"}`, "1.2.3"},
		{"whitespace", `{"version":"  V0.4.1  "}`, "0.4.1"},
		{"empty_version", `{"version":""}`, "0.2.0"},
		{"missing_version", `{"name":"Tack"}`, "0.2.0"},
		{"invalid_json", `{not json`, "0.2.0"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := parseAppVersion([]byte(tc.raw)); got != tc.want {
				t.Errorf("parseAppVersion(%s) = %q, want %q", tc.raw, got, tc.want)
			}
		})
	}
}

func TestAutoCheckUpdateDefaultAndRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

	a := &app{}
	a.load()
	if !a.state().cfg.autoCheckUpdateEnabled() {
		t.Fatal("expected AutoCheckUpdate to default to true")
	}

	a.setAutoCheckUpdate(false)
	b := &app{}
	b.load()
	if b.state().cfg.AutoCheckUpdate == nil || b.state().cfg.autoCheckUpdateEnabled() {
		t.Fatalf("expected AutoCheckUpdate = false after round-trip, got %+v", b.state().cfg.AutoCheckUpdate)
	}

	b.setAutoCheckUpdate(true)
	c := &app{}
	c.load()
	if c.state().cfg.AutoCheckUpdate == nil || !c.state().cfg.autoCheckUpdateEnabled() {
		t.Fatalf("expected AutoCheckUpdate = true after round-trip, got %+v", c.state().cfg.AutoCheckUpdate)
	}
}

func TestCleanLockShortcutsRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.json")
	t.Setenv("TACK_CONFIG", path)

	a := &app{}
	a.load()
	a.setCleanLockShortcuts("Ctrl+Opt+Shift+Cmd+T", "Ctrl+Opt+L")

	raw, err := exportFullConfigJSON(a.state().cfg)
	if err != nil {
		t.Fatalf("exportFullConfigJSON: %v", err)
	}

	imported, err := importFullConfigJSON(raw, config{})
	if err != nil {
		t.Fatalf("importFullConfigJSON: %v", err)
	}
	if imported.ScreenCleanShortcut != "Ctrl+Opt+Shift+Cmd+T" {
		t.Errorf("ScreenCleanShortcut = %q, want Ctrl+Opt+Shift+Cmd+T", imported.ScreenCleanShortcut)
	}
	if imported.KeyboardLockShortcut != "Ctrl+Opt+L" {
		t.Errorf("KeyboardLockShortcut = %q, want Ctrl+Opt+L", imported.KeyboardLockShortcut)
	}

	native := a.toNativeGestureConfig(a.cfg.Gesture)
	if native.ScreenCleanHotkeyKey != "T" || !native.ScreenCleanHotkeyCmd || !native.ScreenCleanHotkeyOpt || !native.ScreenCleanHotkeyCtrl || !native.ScreenCleanHotkeyShift {
		t.Errorf("unexpected native screen clean hotkey: %+v", native)
	}
	if native.KeyboardLockHotkeyKey != "L" || native.KeyboardLockHotkeyCmd || !native.KeyboardLockHotkeyOpt || !native.KeyboardLockHotkeyCtrl || native.KeyboardLockHotkeyShift {
		t.Errorf("unexpected native keyboard lock hotkey: %+v", native)
	}
}

func TestParseConflictingMouseApps(t *testing.T) {
	ps := strings.Join([]string{
		"/Applications/Tack.app/Contents/MacOS/Tack",
		"/usr/libexec/cosmos",
		"/Library/Application Support/Logitech.localized/LogiOptionsPlus/logioptionsplus_agent.app/Contents/MacOS/logioptionsplus_agent",
		"/Applications/logioptionsplus.app/Contents/MacOS/logioptionsplus",
		"/Applications/BetterMouse.app/Contents/MacOS/BetterMouse",
		"/Applications/Mos.app/Contents/MacOS/Mos",
	}, "\n")

	got := parseConflictingMouseApps(ps)
	want := []string{"Logi Options+", "BetterMouse", "Mos"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("parseConflictingMouseApps() = %v, want %v", got, want)
	}
}
