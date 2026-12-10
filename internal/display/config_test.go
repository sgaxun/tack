package display

import (
	"encoding/json"
	"math"
	"reflect"
	"testing"
)

func TestDefaultConfig(t *testing.T) {
	cfg := DefaultConfig()
	if cfg.BrightnessKeyMode != BrightnessKeyModeMouse {
		t.Fatalf("expected default BrightnessKeyMode %q, got %q", BrightnessKeyModeMouse, cfg.BrightnessKeyMode)
	}
	if cfg.AutoDisconnectBuiltIn {
		t.Fatal("expected AutoDisconnectBuiltIn to default to false")
	}
	if len(cfg.DisabledDisplayUUIDs) != 0 {
		t.Fatalf("expected empty DisabledDisplayUUIDs, got %v", cfg.DisabledDisplayUUIDs)
	}
	if len(cfg.Presets) != 0 {
		t.Fatalf("expected empty Presets, got %v", cfg.Presets)
	}
}

func TestNormalizeConfigBrightnessKeyMode(t *testing.T) {
	validModes := []string{
		BrightnessKeyModeMouse,
		BrightnessKeyModeAll,
		BrightnessKeyModeBuiltIn,
	}
	for _, mode := range validModes {
		got := NormalizeConfig(Config{BrightnessKeyMode: mode})
		if got.BrightnessKeyMode != mode {
			t.Fatalf("expected valid mode %q to be preserved, got %q", mode, got.BrightnessKeyMode)
		}
	}

	invalidModes := []string{"", "unknown", "external", "MOUSE"}
	for _, mode := range invalidModes {
		got := NormalizeConfig(Config{BrightnessKeyMode: mode})
		if got.BrightnessKeyMode != BrightnessKeyModeMouse {
			t.Fatalf("expected invalid mode %q to normalize to %q, got %q", mode, BrightnessKeyModeMouse, got.BrightnessKeyMode)
		}
	}
}

func TestNormalizeConfigDeduplicatesDisabledDisplayUUIDs(t *testing.T) {
	cfg := Config{
		DisabledDisplayUUIDs: []string{
			"UUID-1",
			"UUID-2",
			"UUID-1",
			"  ",
			"UUID-3",
			" UUID-2 ",
		},
	}

	got := NormalizeConfig(cfg)
	want := []string{"UUID-1", "UUID-2", "UUID-3"}
	if !reflect.DeepEqual(got.DisabledDisplayUUIDs, want) {
		t.Fatalf("expected deduplicated UUIDs %v, got %v", want, got.DisabledDisplayUUIDs)
	}

	emptyOnly := NormalizeConfig(Config{DisabledDisplayUUIDs: []string{"", "   "}})
	if len(emptyOnly.DisabledDisplayUUIDs) != 0 {
		t.Fatalf("expected empty DisabledDisplayUUIDs when only whitespace given, got %v", emptyOnly.DisabledDisplayUUIDs)
	}
}

func TestNormalizeConfigClampsPresetDisplayBrightness(t *testing.T) {
	cfg := Config{
		BrightnessKeyMode: BrightnessKeyModeAll,
		Presets: []Preset{
			{
				ID:   "desk",
				Name: "Desk",
				Displays: []PresetDisplay{
					{UUID: "d1", Brightness: -0.25},
					{UUID: "d2", Brightness: 0.65},
					{UUID: "d3", Brightness: 1.8},
					{UUID: "d4", Brightness: math.NaN()},
				},
			},
		},
	}

	got := NormalizeConfig(cfg)
	displays := got.Presets[0].Displays
	if displays[0].Brightness != 0 {
		t.Fatalf("expected negative brightness clamped to 0, got %v", displays[0].Brightness)
	}
	if displays[1].Brightness != 0.65 {
		t.Fatalf("expected in-range brightness 0.65 preserved, got %v", displays[1].Brightness)
	}
	if displays[2].Brightness != 1 {
		t.Fatalf("expected brightness > 1 clamped to 1, got %v", displays[2].Brightness)
	}
	if displays[3].Brightness != 0 {
		t.Fatalf("expected NaN brightness clamped to 0, got %v", displays[3].Brightness)
	}
}

func TestConfigJSONRoundTrip(t *testing.T) {
	in := Config{
		BrightnessKeyMode:     BrightnessKeyModeBuiltIn,
		AutoDisconnectBuiltIn: true,
		DisabledDisplayUUIDs:  []string{"uuid-a", "uuid-b"},
		Presets: []Preset{
			{
				ID:   "work",
				Name: "Work",
				Displays: []PresetDisplay{
					{
						UUID:       "uuid-a",
						Name:       "Studio Display",
						Enabled:    true,
						IsMain:     true,
						OriginX:    0,
						OriginY:    0,
						Width:      2560,
						Height:     1440,
						RefreshHz:  60,
						HiDPI:      true,
						Brightness: 0.8,
					},
				},
			},
		},
	}

	data, err := json.Marshal(in)
	if err != nil {
		t.Fatalf("marshal failed: %v", err)
	}
	var out Config
	if err := json.Unmarshal(data, &out); err != nil {
		t.Fatalf("unmarshal failed: %v", err)
	}
	if !reflect.DeepEqual(out, in) {
		t.Fatalf("round-trip mismatch:\ngot:  %+v\nwant: %+v", out, in)
	}
}
