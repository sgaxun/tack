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
	if len(devs) != 3 {
		t.Fatalf("got %d devs, want 3: %+v", len(devs), devs)
	}
	// Built-in keyboard should be sorted first
	if devs[0].Product != "Apple Internal Keyboard / Trackpad" || !devs[0].BuiltIn {
		t.Fatalf("expected built-in keyboard first, got %+v", devs[0])
	}
	if devs[1].Product != "HHKB BLE" || devs[1].BuiltIn {
		t.Fatalf("unexpected second dev: %+v", devs[1])
	}
}
