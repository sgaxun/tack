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

// HoldComboRule maps holding TriggerKey + tapping ComboKey to an action.
type HoldComboRule struct {
	ID         string `json:"id"`
	Enabled    bool   `json:"enabled"`
	TriggerKey string `json:"triggerKey"` // "Space", "Tab", "CapsLock", "Return", ";", "F", "J", ...
	ComboKey   string `json:"comboKey"`   // "A".."Z", "0".."9", etc.
	ActionType string `json:"actionType"` // "media" | "shortcut" | "system"
	Action     string `json:"action"`     // media ID, shortcut accelerator, or system action ID
	Repeat     bool   `json:"repeat,omitempty"`
}

// ExcludedApp identifies an application where hold-key combo interception is paused.
type ExcludedApp struct {
	BundleID string `json:"bundleId"`
	Name     string `json:"name"`
}

// NamedOption pairs an internal identifier with a display label.
type NamedOption struct {
	ID    string
	Label string
}

// TriggerKeyOptions lists keys supported as hold-key combo modifiers.
var TriggerKeyOptions = []NamedOption{
	{ID: "Space", Label: "Space (空格)"},
	{ID: "Tab", Label: "Tab"},
	{ID: "CapsLock", Label: "Caps Lock"},
	{ID: "Return", Label: "Return (回车)"},
	{ID: ";", Label: "; (分号)"},
	{ID: "F", Label: "F"},
	{ID: "J", Label: "J"},
	{ID: "S", Label: "S"},
	{ID: "D", Label: "D"},
}

// ComboKeyOptions lists keys supported as the secondary key in a hold-key combo.
var ComboKeyOptions = []string{
	"A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
	"N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
	"0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
	"-", "=", "[", "]", ";", "'", ",", ".", "/",
}

// MediaActionOptions lists built-in macOS media control actions.
var MediaActionOptions = []NamedOption{
	{ID: "volume_up", Label: "增大音量"},
	{ID: "volume_down", Label: "降低音量"},
	{ID: "mute", Label: "静音"},
	{ID: "play_pause", Label: "播放 / 暂停"},
	{ID: "next_track", Label: "下一曲"},
	{ID: "prev_track", Label: "上一曲"},
	{ID: "brightness_up", Label: "屏幕亮度增大"},
	{ID: "brightness_down", Label: "屏幕亮度降低"},
	{ID: "illumination_up", Label: "键盘背光增大"},
	{ID: "illumination_down", Label: "键盘背光降低"},
}

// CommonShortcutOptions lists common shortcut actions for hold-key combos.
var CommonShortcutOptions = []NamedOption{
	{ID: "Left", Label: "← 左方向键"},
	{ID: "Down", Label: "↓ 下方向键"},
	{ID: "Up", Label: "↑ 上方向键"},
	{ID: "Right", Label: "→ 右方向键"},
	{ID: "Super+W", Label: "⌘W 关闭标签页"},
	{ID: "Super+C", Label: "⌘C 复制"},
	{ID: "Super+V", Label: "⌘V 粘贴"},
	{ID: "Escape", Label: "Esc"},
	{ID: "Tab", Label: "Tab"},
	{ID: "Return", Label: "Return (回车)"},
}

func optionLabels(opts []NamedOption) []string {
	out := make([]string, len(opts))
	for i, o := range opts {
		out[i] = o.Label
	}
	return out
}

func optionLabel(opts []NamedOption, id string) string {
	for _, o := range opts {
		if o.ID == id {
			return o.Label
		}
	}
	return id
}

func parseOptionLabel(opts []NamedOption, label string) string {
	for _, o := range opts {
		if o.Label == label {
			return o.ID
		}
	}
	return ""
}

// TriggerKeyLabels returns display labels for all supported trigger keys.
func TriggerKeyLabels() []string { return optionLabels(TriggerKeyOptions) }

// TriggerKeyLabel returns the display label for a trigger key ID.
func TriggerKeyLabel(id string) string { return optionLabel(TriggerKeyOptions, id) }

// ParseTriggerKeyLabel resolves a trigger key display label to its ID.
func ParseTriggerKeyLabel(label string) string { return parseOptionLabel(TriggerKeyOptions, label) }

// ComboKeyLabels returns all supported combo key labels.
func ComboKeyLabels() []string {
	out := make([]string, len(ComboKeyOptions))
	copy(out, ComboKeyOptions)
	return out
}

// MediaActionLabels returns display labels for all media actions.
func MediaActionLabels() []string { return optionLabels(MediaActionOptions) }

// MediaActionLabel returns the display label for a media action ID.
func MediaActionLabel(id string) string { return optionLabel(MediaActionOptions, id) }

// ParseMediaActionLabel resolves a media action display label to its ID.
func ParseMediaActionLabel(label string) string { return parseOptionLabel(MediaActionOptions, label) }

// CommonShortcutLabels returns display labels for common shortcut actions.
func CommonShortcutLabels() []string { return optionLabels(CommonShortcutOptions) }

// CommonShortcutLabel returns the display label for a shortcut accelerator.
func CommonShortcutLabel(id string) string { return optionLabel(CommonShortcutOptions, id) }

// ParseCommonShortcutLabel resolves a shortcut display label to its accelerator ID.
func ParseCommonShortcutLabel(label string) string {
	return parseOptionLabel(CommonShortcutOptions, label)
}

// DefaultRepeatForAction reports whether an action should auto-repeat while held.
func DefaultRepeatForAction(actionType, action string) bool {
	switch actionType {
	case "media":
		switch action {
		case "volume_up", "volume_down",
			"brightness_up", "brightness_down",
			"illumination_up", "illumination_down":
			return true
		default:
			return false
		}
	case "shortcut":
		switch action {
		case "Left", "Down", "Up", "Right",
			"Backspace", "Delete", "PageUp", "PageDown":
			return true
		default:
			return false
		}
	default:
		return false
	}
}

// DeviceProfile stores per-keyboard mapping enablement and rules.
type DeviceProfile struct {
	Product   string          `json:"product"`
	VendorID  int             `json:"vendorId,omitempty"`
	ProductID int             `json:"productId,omitempty"`
	Transport string          `json:"transport,omitempty"`
	BuiltIn   bool            `json:"builtIn,omitempty"`
	Enabled   bool            `json:"enabled"`
	Rules     []Rule          `json:"rules,omitempty"`
	Combos    []HoldComboRule `json:"combos,omitempty"`
}

// Config holds the global keymap settings and per-device profiles.
type Config struct {
	Enabled         bool            `json:"enabled"`
	HoldThresholdMs int             `json:"holdThresholdMs,omitempty"`
	ExcludedApps    []ExcludedApp   `json:"excludedApps,omitempty"`
	Devices         []DeviceProfile `json:"devices,omitempty"`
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

// HasEnabledHoldCombo reports whether any enabled keyboard has at least one enabled hold-key combo.
func (c Config) HasEnabledHoldCombo() bool {
	for _, d := range c.Devices {
		if !d.Enabled {
			continue
		}
		for _, cb := range d.Combos {
			if cb.Enabled {
				return true
			}
		}
	}
	return false
}

// DefaultConfig returns the default disabled keymap configuration.
func DefaultConfig() Config {
	return Config{
		Enabled:         false,
		HoldThresholdMs: 200,
	}
}

// NormalizeConfig cleans and deduplicates devices, rules, combos, and exclusions in cfg.
func NormalizeConfig(cfg Config) Config {
	if cfg.HoldThresholdMs == 0 {
		cfg.HoldThresholdMs = 200
	} else if cfg.HoldThresholdMs < 100 {
		cfg.HoldThresholdMs = 100
	} else if cfg.HoldThresholdMs > 500 {
		cfg.HoldThresholdMs = 500
	}

	seenApps := make(map[string]struct{}, len(cfg.ExcludedApps))
	cleanApps := make([]ExcludedApp, 0, len(cfg.ExcludedApps))
	for _, ex := range cfg.ExcludedApps {
		ex.BundleID = strings.TrimSpace(ex.BundleID)
		ex.Name = strings.TrimSpace(ex.Name)
		if ex.BundleID == "" {
			continue
		}
		if _, dup := seenApps[ex.BundleID]; dup {
			continue
		}
		seenApps[ex.BundleID] = struct{}{}
		if ex.Name == "" {
			ex.Name = ex.BundleID
		}
		cleanApps = append(cleanApps, ex)
	}
	cfg.ExcludedApps = cleanApps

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

		cleanCombos := make([]HoldComboRule, 0, len(d.Combos))
		for i, c := range d.Combos {
			c.TriggerKey = strings.TrimSpace(c.TriggerKey)
			c.ComboKey = strings.TrimSpace(c.ComboKey)
			c.ActionType = strings.TrimSpace(c.ActionType)
			c.Action = strings.TrimSpace(c.Action)
			if c.TriggerKey == "" || c.ComboKey == "" || c.Action == "" || strings.EqualFold(c.TriggerKey, c.ComboKey) {
				continue
			}
			if c.ActionType != "media" && c.ActionType != "shortcut" && c.ActionType != "system" {
				c.ActionType = "media"
			}
			if strings.TrimSpace(c.ID) == "" {
				c.ID = fmt.Sprintf("combo-%d", i+1)
			}
			cleanCombos = append(cleanCombos, c)
		}
		d.Combos = cleanCombos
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
