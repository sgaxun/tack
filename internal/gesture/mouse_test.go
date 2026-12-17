package gesture

import (
	"reflect"
	"testing"
)

func TestStandardButtonIDRoundTrip(t *testing.T) {
	cases := []struct {
		num int
		id  MouseButtonID
	}{
		{2, ButtonMiddle},
		{3, ButtonBack},
		{4, ButtonForward},
		{5, MouseButtonID("button_5")},
		{8, MouseButtonID("button_8")},
	}
	for _, tc := range cases {
		if got := StandardButtonID(tc.num); got != tc.id {
			t.Fatalf("StandardButtonID(%d) = %q, want %q", tc.num, got, tc.id)
		}
		gotNum, ok := ParseStandardButtonNumber(tc.id)
		if !ok || gotNum != tc.num {
			t.Fatalf("ParseStandardButtonNumber(%q) = (%d, %v), want (%d, true)", tc.id, gotNum, ok, tc.num)
		}
	}
	if _, ok := ParseStandardButtonNumber(ButtonLogiModeShift); ok {
		t.Fatalf("ParseStandardButtonNumber(ButtonLogiModeShift) should be false")
	}
}

func TestLogiCIDRoundTrip(t *testing.T) {
	cases := []struct {
		cid int
		id  MouseButtonID
	}{
		{0x00C4, ButtonLogiModeShift},
		{0x00C3, ButtonLogiGesture},
		{0x00FD, MouseButtonID("logi_cid_00fd")},
		{0x0123, MouseButtonID("logi_cid_0123")},
	}
	for _, tc := range cases {
		if got := LogiCIDButtonID(tc.cid); got != tc.id {
			t.Fatalf("LogiCIDButtonID(0x%04X) = %q, want %q", tc.cid, got, tc.id)
		}
		gotCID, ok := ParseLogiCID(tc.id)
		if !ok || gotCID != tc.cid {
			t.Fatalf("ParseLogiCID(%q) = (0x%04X, %v), want (0x%04X, true)", tc.id, gotCID, ok, tc.cid)
		}
		if !IsLogiButtonID(tc.id) {
			t.Fatalf("IsLogiButtonID(%q) = false, want true", tc.id)
		}
	}
	if IsLogiButtonID(ButtonMiddle) {
		t.Fatalf("IsLogiButtonID(ButtonMiddle) should be false")
	}
}

func TestResolveMouseSettingsPerDevice(t *testing.T) {
	cfg := DefaultConfig()
	cfg.ReverseScroll = false
	cfg.ScrollSpeed = 1.0
	cfg.MouseProfiles = []MouseProfile{
		{
			Product:        "MX Master 3S",
			IsLogitech:     true,
			ReverseScroll:  true,
			ScrollSpeed:    2.0,
			ButtonsEnabled: true,
			Buttons: []ButtonRule{
				{Button: ButtonLogiGesture, Enabled: true, Name: "拇指手势键", Action: ActionSystem, SystemAction: SystemMissionControl},
			},
		},
		{
			Product:        "Razer Viper V3",
			ReverseScroll:  false,
			ScrollSpeed:    1.5,
			ButtonsEnabled: true,
			Buttons: []ButtonRule{
				{Button: MouseButtonID("button_5"), Enabled: true, Name: "扩展按键 5", Action: ActionShortcut, Shortcut: "F10"},
			},
		},
	}

	// Logitech profile
	rev, sp, en, btns := ResolveMouseSettings(cfg, "mx master 3s")
	if !rev || sp != 2.0 || !en || len(btns) != 1 || btns[0].Button != ButtonLogiGesture {
		t.Fatalf("unexpected MX Master 3S settings: rev=%v sp=%v en=%v btns=%+v", rev, sp, en, btns)
	}

	// Non-Logitech profile
	rev, sp, en, btns = ResolveMouseSettings(cfg, "Razer Viper V3")
	if rev || sp != 1.5 || !en || len(btns) != 1 || btns[0].Button != "button_5" {
		t.Fatalf("unexpected Razer Viper V3 settings: rev=%v sp=%v en=%v btns=%+v", rev, sp, en, btns)
	}

	// Unconfigured device falls back to global defaults
	rev, sp, en, btns = ResolveMouseSettings(cfg, "Generic USB Mouse")
	if rev != cfg.ReverseScroll || sp != 1.0 || en != cfg.ButtonsEnabled || !reflect.DeepEqual(btns, cfg.Buttons) {
		t.Fatalf("unexpected fallback settings: rev=%v sp=%v en=%v btns=%+v", rev, sp, en, btns)
	}
}

func TestNormalizeConfigMouseProfiles(t *testing.T) {
	cfg := DefaultConfig()
	cfg.MouseProfiles = []MouseProfile{
		{Product: "  ", ScrollSpeed: 1.0},
		{Product: "MX Master 3S", VendorID: 0x046D, ScrollSpeed: 9.0},
		{Product: "mx master 3s", ScrollSpeed: 0.5}, // duplicate
		{Product: "Keychron M3", ScrollSpeed: 0.1},
	}
	NormalizeConfig(&cfg)
	if cfg.ConfigVersion != 3 {
		t.Fatalf("ConfigVersion = %d, want 3", cfg.ConfigVersion)
	}
	if len(cfg.MouseProfiles) != 2 {
		t.Fatalf("len(MouseProfiles) = %d, want 2: %+v", len(cfg.MouseProfiles), cfg.MouseProfiles)
	}
	if !cfg.MouseProfiles[0].IsLogitech || cfg.MouseProfiles[0].ScrollSpeed != 4.0 {
		t.Fatalf("unexpected first profile: %+v", cfg.MouseProfiles[0])
	}
	if cfg.MouseProfiles[1].IsLogitech || cfg.MouseProfiles[1].ScrollSpeed != 0.5 {
		t.Fatalf("unexpected second profile: %+v", cfg.MouseProfiles[1])
	}
}

func TestConfigNeedsMouseTapAndInputMonitoring(t *testing.T) {
	cfg := DefaultConfig()
	cfg.ButtonsEnabled = false
	cfg.ReverseScroll = false
	cfg.SmoothScroll = false
	cfg.ScrollSpeed = 1.0
	if ConfigNeedsMouseTap(cfg) {
		t.Fatalf("expected ConfigNeedsMouseTap = false when all disabled")
	}

	cfg.SmoothScroll = true
	if !ConfigNeedsMouseTap(cfg) {
		t.Fatalf("expected ConfigNeedsMouseTap = true when global SmoothScroll is enabled")
	}
	cfg.SmoothScroll = false

	cfg.MouseProfiles = []MouseProfile{
		{Product: "Razer Viper", SmoothScroll: true, ScrollSpeed: 1.0, ButtonsEnabled: false},
	}
	if !ConfigNeedsMouseTap(cfg) {
		t.Fatalf("expected ConfigNeedsMouseTap = true when a MouseProfile enables SmoothScroll")
	}

	cfg.MouseProfiles = []MouseProfile{
		{Product: "Razer Viper", ReverseScroll: true, ScrollSpeed: 1.0, ButtonsEnabled: false},
	}
	if !ConfigNeedsMouseTap(cfg) {
		t.Fatalf("expected ConfigNeedsMouseTap = true when a MouseProfile enables ReverseScroll")
	}

	// Non-Logitech mouse connected: should not need Input Monitoring even if global default has Logi button
	if ConfigNeedsLogiInputMonitoring(cfg, nil) {
		t.Fatalf("expected ConfigNeedsLogiInputMonitoring = false when no Logitech mouse connected")
	}

	// Logitech mouse connected with custom profile having no enabled Logi buttons
	cfg.MouseProfiles = append(cfg.MouseProfiles, MouseProfile{
		Product:        "MX Anywhere 3S",
		IsLogitech:     true,
		ButtonsEnabled: true,
		Buttons:        DefaultStandardButtonRules(),
	})
	if ConfigNeedsLogiInputMonitoring(cfg, []string{"MX Anywhere 3S"}) {
		t.Fatalf("expected ConfigNeedsLogiInputMonitoring = false when Logitech profile has no enabled Logi buttons")
	}

	// Enable Logi Gesture button on MX Master 3S
	cfg.MouseProfiles = append(cfg.MouseProfiles, MouseProfile{
		Product:        "MX Master 3S",
		IsLogitech:     true,
		ButtonsEnabled: true,
		Buttons: []ButtonRule{
			{Button: ButtonLogiGesture, Enabled: true},
		},
	})
	if !ConfigNeedsLogiInputMonitoring(cfg, []string{"MX Anywhere 3S", "MX Master 3S"}) {
		t.Fatalf("expected ConfigNeedsLogiInputMonitoring = true when MX Master 3S enables LogiGesture")
	}
}
