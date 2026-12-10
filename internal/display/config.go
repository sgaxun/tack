package display

import (
	"math"
	"strings"
)

const (
	BrightnessKeyModeMouse   = "mouse"
	BrightnessKeyModeAll     = "all"
	BrightnessKeyModeBuiltIn = "builtin"
)

// Config configures multi-display management, brightness key routing, and display presets.
type Config struct {
	BrightnessKeyMode         string   `json:"brightnessKeyMode"`
	AutoDisconnectBuiltIn     bool     `json:"autoDisconnectBuiltIn"`
	SyncExternalBrightness    bool     `json:"syncExternalBrightness"`
	KeyboardBacklightShortcut string   `json:"keyboardBacklightShortcut,omitempty"`
	DisabledDisplayUUIDs      []string `json:"disabledDisplayUUIDs,omitempty"`
	Presets                   []Preset `json:"presets,omitempty"`
}

// Preset stores a named multi-display layout and brightness configuration.
type Preset struct {
	ID       string          `json:"id"`
	Name     string          `json:"name"`
	Displays []PresetDisplay `json:"displays"`
}

// PresetDisplay stores the saved state of a single display within a Preset.
type PresetDisplay struct {
	UUID       string  `json:"uuid"`
	Name       string  `json:"name"`
	Enabled    bool    `json:"enabled"`
	IsMain     bool    `json:"isMain"`
	OriginX    int     `json:"originX"`
	OriginY    int     `json:"originY"`
	Width      int     `json:"width"`
	Height     int     `json:"height"`
	RefreshHz  float64 `json:"refreshHz"`
	HiDPI      bool    `json:"hiDPI"`
	Brightness float64 `json:"brightness"`
}

// DefaultConfig returns the default display configuration.
func DefaultConfig() Config {
	return Config{
		BrightnessKeyMode: BrightnessKeyModeMouse,
	}
}

// NormalizeConfig normalizes BrightnessKeyMode, deduplicates DisabledDisplayUUIDs,
// and clamps each PresetDisplay.Brightness to [0, 1].
func NormalizeConfig(cfg Config) Config {
	switch cfg.BrightnessKeyMode {
	case BrightnessKeyModeMouse, BrightnessKeyModeAll, BrightnessKeyModeBuiltIn:
	default:
		cfg.BrightnessKeyMode = BrightnessKeyModeMouse
	}

	if len(cfg.DisabledDisplayUUIDs) > 0 {
		seen := make(map[string]struct{}, len(cfg.DisabledDisplayUUIDs))
		deduped := make([]string, 0, len(cfg.DisabledDisplayUUIDs))
		for _, raw := range cfg.DisabledDisplayUUIDs {
			uuid := strings.TrimSpace(raw)
			if uuid == "" {
				continue
			}
			if _, ok := seen[uuid]; ok {
				continue
			}
			seen[uuid] = struct{}{}
			deduped = append(deduped, uuid)
		}
		if len(deduped) == 0 {
			cfg.DisabledDisplayUUIDs = nil
		} else {
			cfg.DisabledDisplayUUIDs = deduped
		}
	}

	if len(cfg.Presets) > 0 {
		presets := make([]Preset, len(cfg.Presets))
		for i, p := range cfg.Presets {
			if len(p.Displays) > 0 {
				displays := make([]PresetDisplay, len(p.Displays))
				copy(displays, p.Displays)
				for j := range displays {
					displays[j].Brightness = clampUnit(displays[j].Brightness)
				}
				p.Displays = displays
			}
			presets[i] = p
		}
		cfg.Presets = presets
	}

	return cfg
}

func clampUnit(v float64) float64 {
	if math.IsNaN(v) || v < 0 {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}
