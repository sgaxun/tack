// Package keymap provides per-device native macOS HID keyboard remapping
// using IOHIDUserDevice / hidutil UserKeyMapping without requiring
// Accessibility or Input Monitoring permissions.
package keymap

import (
	"encoding/json"
	"fmt"
	"strings"
)

const (
	// HIDUsageBase is the standard macOS HID Keyboard/Keypad usage page prefix (0x700000000).
	HIDUsageBase uint64 = 0x700000000

	KeyBackslash     uint64 = 0x700000031
	KeyDelete        uint64 = 0x70000002A
	KeyCapsLock      uint64 = 0x700000039
	KeyEscape        uint64 = 0x700000029
	KeyGrave         uint64 = 0x700000035
	KeyTab           uint64 = 0x70000002B
	KeyReturn        uint64 = 0x700000028
	KeyForwardDelete uint64 = 0x70000004C
	KeyLeftControl   uint64 = 0x7000000E0
	KeyLeftShift     uint64 = 0x7000000E1
	KeyLeftOption    uint64 = 0x7000000E2
	KeyLeftCommand   uint64 = 0x7000000E3
	KeyRightControl  uint64 = 0x7000000E4
	KeyRightShift    uint64 = 0x7000000E5
	KeyRightOption   uint64 = 0x7000000E6
	KeyRightCommand  uint64 = 0x7000000E7
	KeyFnGlobe       uint64 = 0xFF00000003
)

// KeyOption pairs a human-readable key label with its macOS HID usage code.
type KeyOption struct {
	Code  uint64
	Label string
}

// CommonKeys lists commonly remapped keyboard keys.
var CommonKeys = []KeyOption{
	{Code: KeyBackslash, Label: `\ (反斜杠)`},
	{Code: KeyDelete, Label: `Delete (退格)`},
	{Code: KeyCapsLock, Label: `Caps Lock`},
	{Code: KeyEscape, Label: `Escape (Esc)`},
	{Code: KeyGrave, Label: `~ / ` + "`"},
	{Code: KeyLeftControl, Label: `左 Control`},
	{Code: KeyLeftOption, Label: `左 Option`},
	{Code: KeyLeftCommand, Label: `左 Command`},
	{Code: KeyLeftShift, Label: `左 Shift`},
	{Code: KeyRightControl, Label: `右 Control`},
	{Code: KeyRightOption, Label: `右 Option`},
	{Code: KeyRightCommand, Label: `右 Command`},
	{Code: KeyRightShift, Label: `右 Shift`},
	{Code: KeyTab, Label: `Tab`},
	{Code: KeyReturn, Label: `Return (回车)`},
	{Code: KeyForwardDelete, Label: `Forward Delete (⌦)`},
	{Code: KeyFnGlobe, Label: `Fn / 地球键`},
}

// KeyLabel returns the display label for a HID usage code.
func KeyLabel(code uint64) string {
	for _, k := range CommonKeys {
		if k.Code == code {
			return k.Label
		}
	}
	return fmt.Sprintf("0x%X", code)
}

// ParseKeyLabel resolves a display label back to its HID usage code.
func ParseKeyLabel(label string) uint64 {
	for _, k := range CommonKeys {
		if k.Label == label {
			return k.Code
		}
	}
	return 0
}

// KeyLabels returns all common key labels in display order.
func KeyLabels() []string {
	out := make([]string, len(CommonKeys))
	for i, k := range CommonKeys {
		out[i] = k.Label
	}
	return out
}

// Rule maps a source HID key usage to a destination HID key usage.
// When Swap is true, both Src->Dst and Dst->Src are emitted.
type Rule struct {
	ID      string `json:"id"`
	Enabled bool   `json:"enabled"`
	Src     uint64 `json:"src"`
	Dst     uint64 `json:"dst"`
	Swap    bool   `json:"swap,omitempty"`
}

// DeviceProfile stores per-keyboard mapping enablement and rules.
type DeviceProfile struct {
	Product   string `json:"product"`
	VendorID  int    `json:"vendorId,omitempty"`
	ProductID int    `json:"productId,omitempty"`
	Transport string `json:"transport,omitempty"`
	BuiltIn   bool   `json:"builtIn,omitempty"`
	Enabled   bool   `json:"enabled"`
	Rules     []Rule `json:"rules,omitempty"`
}

// Config holds the global keymap toggle and per-device profiles.
type Config struct {
	Enabled bool            `json:"enabled"`
	Devices []DeviceProfile `json:"devices,omitempty"`
}

// HasEnabledDevice reports whether any configured keyboard has remapping enabled.
func (c Config) HasEnabledDevice() bool {
	for _, d := range c.Devices {
		if d.Enabled {
			return true
		}
	}
	return false
}

// DefaultConfig returns the default disabled keymap configuration.
func DefaultConfig() Config {
	return Config{Enabled: false}
}

// NormalizeConfig cleans and deduplicates devices and rules in cfg.
func NormalizeConfig(cfg Config) Config {
	seen := make(map[string]struct{}, len(cfg.Devices))
	cleanDevs := make([]DeviceProfile, 0, len(cfg.Devices))
	for _, d := range cfg.Devices {
		d.Product = strings.TrimSpace(d.Product)
		if d.Product == "" {
			continue
		}
		if _, dup := seen[d.Product]; dup {
			continue
		}
		seen[d.Product] = struct{}{}

		cleanRules := make([]Rule, 0, len(d.Rules))
		for i, r := range d.Rules {
			if r.Src == 0 || r.Dst == 0 || r.Src == r.Dst {
				continue
			}
			if strings.TrimSpace(r.ID) == "" {
				r.ID = fmt.Sprintf("rule-%d", i+1)
			}
			cleanRules = append(cleanRules, r)
		}
		d.Rules = cleanRules
		cleanDevs = append(cleanDevs, d)
	}
	cfg.Devices = cleanDevs
	return cfg
}

type hidMappingEntry struct {
	Src uint64 `json:"HIDKeyboardModifierMappingSrc"`
	Dst uint64 `json:"HIDKeyboardModifierMappingDst"`
}

type hidMappingPayload struct {
	UserKeyMapping []hidMappingEntry `json:"UserKeyMapping"`
}

// BuildHIDMappingJSON encodes enabled rules into hidutil's UserKeyMapping JSON.
func BuildHIDMappingJSON(rules []Rule) ([]byte, error) {
	entries := make([]hidMappingEntry, 0, len(rules)*2)
	for _, r := range rules {
		if !r.Enabled || r.Src == 0 || r.Dst == 0 || r.Src == r.Dst {
			continue
		}
		entries = append(entries, hidMappingEntry{Src: r.Src, Dst: r.Dst})
		if r.Swap {
			entries = append(entries, hidMappingEntry{Src: r.Dst, Dst: r.Src})
		}
	}
	return json.Marshal(hidMappingPayload{UserKeyMapping: entries})
}

// PresetHHKBBackspace returns the HHKB-style Backslash <-> Delete swap rule.
func PresetHHKBBackspace() []Rule {
	return []Rule{{
		ID:      "hhkb-backspace",
		Enabled: true,
		Src:     KeyBackslash,
		Dst:     KeyDelete,
		Swap:    true,
	}}
}

// PresetCapsToCtrl returns a CapsLock -> Left Control rule.
func PresetCapsToCtrl() []Rule {
	return []Rule{{
		ID:      "caps-to-ctrl",
		Enabled: true,
		Src:     KeyCapsLock,
		Dst:     KeyLeftControl,
	}}
}

// PresetCapsToEsc returns a CapsLock -> Escape rule.
func PresetCapsToEsc() []Rule {
	return []Rule{{
		ID:      "caps-to-esc",
		Enabled: true,
		Src:     KeyCapsLock,
		Dst:     KeyEscape,
	}}
}

// PresetWinToMac returns Left Option <-> Left Command swap rules.
func PresetWinToMac() []Rule {
	return []Rule{{
		ID:      "win-to-mac",
		Enabled: true,
		Src:     KeyLeftOption,
		Dst:     KeyLeftCommand,
		Swap:    true,
	}}
}
