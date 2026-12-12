package keymap

import (
	"testing"
)

func TestBuildHIDMappingJSON(t *testing.T) {
	b, err := BuildHIDMappingJSON(PresetHHKBBackspace())
	if err != nil {
		t.Fatalf("BuildHIDMappingJSON: %v", err)
	}
	want := `{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":30064771121,"HIDKeyboardModifierMappingDst":30064771114},{"HIDKeyboardModifierMappingSrc":30064771114,"HIDKeyboardModifierMappingDst":30064771121}]}`
	if string(b) != want {
		t.Fatalf("got %s, want %s", string(b), want)
	}

	empty, err := BuildHIDMappingJSON(nil)
	if err != nil {
		t.Fatalf("BuildHIDMappingJSON(nil): %v", err)
	}
	if string(empty) != `{"UserKeyMapping":[]}` {
		t.Fatalf("got %s, want {\"UserKeyMapping\":[]}", string(empty))
	}
}

func TestNormalizeConfigAndLabels(t *testing.T) {
	cfg := NormalizeConfig(Config{
		Enabled: true,
		Devices: []DeviceProfile{
			{
				Product: "  Apple Internal Keyboard / Trackpad  ",
				BuiltIn: true,
				Enabled: true,
				Rules: []Rule{
					{Src: KeyBackslash, Dst: KeyDelete, Swap: true, Enabled: true},
					{Src: KeyCapsLock, Dst: KeyCapsLock, Enabled: true}, // invalid same key
				},
			},
			{
				Product: "Apple Internal Keyboard / Trackpad", // duplicate
			},
			{
				Product: "   ", // empty
			},
		},
	})
	if len(cfg.Devices) != 1 || len(cfg.Devices[0].Rules) != 1 {
		t.Fatalf("unexpected normalized config: %+v", cfg)
	}
	if cfg.Devices[0].Rules[0].ID == "" {
		t.Fatal("expected generated rule ID")
	}
	if ParseKeyLabel(KeyLabel(KeyBackslash)) != KeyBackslash {
		t.Fatal("KeyLabel/ParseKeyLabel round-trip failed")
	}
}

func TestParseHidutilServices(t *testing.T) {
	sample := `Services:
VendorID ProductID LocationID         UsagePage Usage RegistryID  Transport            Class                         Product                            UserClass               Built-In 
0x2717   0x32b8    0x706ee58a         1         6     0x100001092 Bluetooth Low Energy AppleUserHIDEventService      小米蓝牙语音遥控器        AppleUserHIDEventDriver 0        
0x0      0x0       0xffffffff93cecc3e 1         6     0x10003ea63 Bluetooth Low Energy AppleUserHIDEventService      HHKB BLE                           AppleUserHIDEventDriver 0        
0x5ac    0x342     0x33               1         6     0x100000adc SPI                  AppleHIDKeyboardEventDriverV2 Apple Internal Keyboard / Trackpad (null)                  1        

Devices:
VendorID ProductID LocationID UsagePage Usage RegistryID  Transport            Class                      Product                            UserClass Built-In 
0x5ac    0x342     0x33       1         6     0x100000ad2 SPI                  AppleHIDTransportHIDDevice Apple Internal Keyboard / Trackpad (null)    1        
`
	devs := parseHidutilServices(sample)
	if len(devs) != 2 {
		t.Fatalf("got %d devs, want 2 (remote filtered out): %+v", len(devs), devs)
	}
	// Built-in keyboard should be sorted first
	if devs[0].Product != "Apple Internal Keyboard / Trackpad" || !devs[0].BuiltIn {
		t.Fatalf("expected built-in keyboard first, got %+v", devs[0])
	}
	if devs[1].Product != "HHKB BLE" || devs[1].BuiltIn {
		t.Fatalf("unexpected second dev: %+v", devs[1])
	}
}

func TestNormalizeHoldCombosAndOptions(t *testing.T) {
	cfg := NormalizeConfig(Config{
		HoldThresholdMs: 50, // clamped to 100
		ExcludedApps: []ExcludedApp{
			{BundleID: "com.figma.Desktop", Name: "Figma"},
			{BundleID: "com.figma.Desktop", Name: "Figma Dup"},
			{BundleID: "   ", Name: "Empty"},
		},
		Devices: []DeviceProfile{
			{
				Product: "Apple Internal Keyboard / Trackpad",
				Enabled: true,
				Combos: []HoldComboRule{
					{TriggerKey: "Space", ComboKey: "S", ActionType: "media", Action: "volume_up", Enabled: true, Repeat: true},
					{TriggerKey: "Space", ComboKey: "Space", ActionType: "media", Action: "mute", Enabled: true}, // invalid same key
				},
			},
		},
	})
	if cfg.HoldThresholdMs != 100 {
		t.Fatalf("HoldThresholdMs = %d, want 100", cfg.HoldThresholdMs)
	}
	if len(cfg.ExcludedApps) != 1 || cfg.ExcludedApps[0].BundleID != "com.figma.Desktop" {
		t.Fatalf("unexpected ExcludedApps: %+v", cfg.ExcludedApps)
	}
	if len(cfg.Devices) != 1 || len(cfg.Devices[0].Combos) != 1 || cfg.Devices[0].Combos[0].ID == "" {
		t.Fatalf("unexpected normalized combos: %+v", cfg.Devices)
	}
	if ParseTriggerKeyLabel(TriggerKeyLabel("Space")) != "Space" {
		t.Fatal("TriggerKeyLabel round-trip failed")
	}
	if ParseMediaActionLabel(MediaActionLabel("volume_up")) != "volume_up" {
		t.Fatal("MediaActionLabel round-trip failed")
	}
	mediaCases := []struct {
		id    string
		label string
	}{
		{"brightness_up", "屏幕亮度增大"},
		{"brightness_down", "屏幕亮度降低"},
		{"illumination_up", "键盘背光增大"},
		{"illumination_down", "键盘背光降低"},
	}
	for _, tc := range mediaCases {
		if got := MediaActionLabel(tc.id); got != tc.label {
			t.Fatalf("MediaActionLabel(%q) = %q, want %q", tc.id, got, tc.label)
		}
		if got := ParseMediaActionLabel(tc.label); got != tc.id {
			t.Fatalf("ParseMediaActionLabel(%q) = %q, want %q", tc.label, got, tc.id)
		}
	}
	for _, action := range []string{
		"volume_up", "volume_down",
		"brightness_up", "brightness_down",
		"illumination_up", "illumination_down",
	} {
		if !DefaultRepeatForAction("media", action) {
			t.Fatalf("DefaultRepeatForAction(media, %q) = false, want true", action)
		}
	}
	for _, action := range []string{"mute", "play_pause", "next_track", "prev_track"} {
		if DefaultRepeatForAction("media", action) {
			t.Fatalf("DefaultRepeatForAction(media, %q) = true, want false", action)
		}
	}
	for _, action := range []string{
		"Left", "Down", "Up", "Right",
		"Backspace", "Delete", "PageUp", "PageDown",
	} {
		if !DefaultRepeatForAction("shortcut", action) {
			t.Fatalf("DefaultRepeatForAction(shortcut, %q) = false, want true", action)
		}
	}
	for _, action := range []string{"Super+W", "Escape", "Return"} {
		if DefaultRepeatForAction("shortcut", action) {
			t.Fatalf("DefaultRepeatForAction(shortcut, %q) = true, want false", action)
		}
	}
	if DefaultRepeatForAction("system", "lock_screen") {
		t.Fatal("DefaultRepeatForAction(system, lock_screen) = true, want false")
	}
}
