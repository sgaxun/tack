package gesture

import (
	"fmt"
	"math"
	"strconv"
	"strings"
)

// MouseProfile stores per-device scroll and button mapping settings for a specific physical mouse.
type MouseProfile struct {
	Product        string       `json:"product"`
	VendorID       int          `json:"vendorId,omitempty"`
	ProductID      int          `json:"productId,omitempty"`
	Transport      string       `json:"transport,omitempty"`
	IsLogitech     bool         `json:"isLogitech,omitempty"`
	ReverseScroll  bool         `json:"reverseScroll,omitempty"`
	ScrollSpeed    float64      `json:"scrollSpeed,omitempty"`
	SmoothScroll   bool         `json:"smoothScroll,omitempty"`
	ButtonsEnabled bool         `json:"buttonsEnabled"`
	Buttons        []ButtonRule `json:"buttons,omitempty"`
}

// StandardButtonID maps a macOS CGMouseButton number (>= 2) to a MouseButtonID.
func StandardButtonID(btnNum int) MouseButtonID {
	switch btnNum {
	case 2:
		return ButtonMiddle
	case 3:
		return ButtonBack
	case 4:
		return ButtonForward
	default:
		if btnNum >= 5 {
			return MouseButtonID(fmt.Sprintf("button_%d", btnNum))
		}
		return ""
	}
}

// ParseStandardButtonNumber extracts the macOS CGMouseButton number from a standard MouseButtonID.
func ParseStandardButtonNumber(id MouseButtonID) (int, bool) {
	switch id {
	case ButtonMiddle:
		return 2, true
	case ButtonBack:
		return 3, true
	case ButtonForward:
		return 4, true
	}
	s := string(id)
	if strings.HasPrefix(s, "button_") {
		n, err := strconv.Atoi(strings.TrimPrefix(s, "button_"))
		if err == nil && n >= 5 && n <= 31 {
			return n, true
		}
	}
	return 0, false
}

// LogiCIDButtonID maps a Logitech HID++ 2.0 Control ID (CID) to a MouseButtonID.
func LogiCIDButtonID(cid int) MouseButtonID {
	switch cid {
	case 0x00C4:
		return ButtonLogiModeShift
	case 0x00C3:
		return ButtonLogiGesture
	default:
		if cid > 0 {
			return MouseButtonID(fmt.Sprintf("logi_cid_%04x", cid))
		}
		return ""
	}
}

// ParseLogiCID extracts the Logitech HID++ 2.0 Control ID from a Logitech MouseButtonID.
func ParseLogiCID(id MouseButtonID) (int, bool) {
	switch id {
	case ButtonLogiModeShift:
		return 0x00C4, true
	case ButtonLogiGesture:
		return 0x00C3, true
	}
	s := strings.ToLower(string(id))
	if strings.HasPrefix(s, "logi_cid_") {
		v, err := strconv.ParseInt(strings.TrimPrefix(s, "logi_cid_"), 16, 32)
		if err == nil && v > 0 {
			return int(v), true
		}
	}
	return 0, false
}

// IsLogiButtonID reports whether id represents a Logitech HID++ special button.
func IsLogiButtonID(id MouseButtonID) bool {
	_, ok := ParseLogiCID(id)
	return ok
}

// ButtonDisplayMeta returns a friendly Chinese title and subtitle for a MouseButtonID.
func ButtonDisplayMeta(id MouseButtonID) (title, subtitle string) {
	switch id {
	case ButtonMiddle:
		return "滚轮中键", "标准中键（button 2）"
	case ButtonForward:
		return "前侧键", "标准前侧键（button 4）"
	case ButtonBack:
		return "后侧键", "标准后侧键（button 3）"
	case ButtonLogiModeShift:
		return "模式切换键", "罗技 HID++（0x00C4）"
	case ButtonLogiGesture:
		return "拇指手势键", "罗技 HID++（0x00C3）"
	}
	if n, ok := ParseStandardButtonNumber(id); ok {
		return fmt.Sprintf("扩展按键 %d", n), fmt.Sprintf("标准 HID 按键（button %d）", n)
	}
	if cid, ok := ParseLogiCID(id); ok {
		switch cid {
		case 0x00FD:
			return "DPI 切换键", "罗技 HID++（0x00FD）"
		case 0x00D7:
			return "Easy-Switch 键", "罗技 HID++（0x00D7）"
		default:
			return fmt.Sprintf("罗技扩展键（0x%04X）", cid), fmt.Sprintf("罗技 HID++（0x%04X）", cid)
		}
	}
	return string(id), ""
}

// DefaultStandardButtonRules returns the 3 built-in standard mouse button rules, disabled and unmapped by default.
func DefaultStandardButtonRules() []ButtonRule {
	return []ButtonRule{
		{
			Button:  ButtonMiddle,
			Enabled: false,
			Name:    "滚轮中键",
			Action:  ActionShortcut,
		},
		{
			Button:  ButtonForward,
			Enabled: false,
			Name:    "前侧键",
			Action:  ActionShortcut,
		},
		{
			Button:  ButtonBack,
			Enabled: false,
			Name:    "后侧键",
			Action:  ActionShortcut,
		},
	}
}

// DefaultButtonRuleForID returns a clean disabled ButtonRule for a given MouseButtonID.
func DefaultButtonRuleForID(id MouseButtonID) ButtonRule {
	title, _ := ButtonDisplayMeta(id)
	return ButtonRule{
		Button:  id,
		Enabled: false,
		Name:    title,
		Action:  ActionShortcut,
	}
}

// FindMouseProfile returns the saved MouseProfile matching product (case-insensitive trimmed).
func FindMouseProfile(profiles []MouseProfile, product string) (MouseProfile, bool) {
	want := strings.ToLower(strings.TrimSpace(product))
	if want == "" {
		return MouseProfile{}, false
	}
	for _, p := range profiles {
		if strings.ToLower(strings.TrimSpace(p.Product)) == want {
			return p, true
		}
	}
	return MouseProfile{}, false
}

// ResolveMouseSettings returns the effective scroll and button settings for product,
// falling back to the global Config defaults when no device-specific profile exists.
func ResolveMouseSettings(cfg Config, product string) (reverseScroll bool, scrollSpeed float64, buttonsEnabled bool, buttons []ButtonRule) {
	if p, ok := FindMouseProfile(cfg.MouseProfiles, product); ok {
		speed := normalizeScrollSpeed(p.ScrollSpeed)
		return p.ReverseScroll, speed, p.ButtonsEnabled, p.Buttons
	}
	return cfg.ReverseScroll, normalizeScrollSpeed(cfg.ScrollSpeed), cfg.ButtonsEnabled, cfg.Buttons
}

// ConfigNeedsMouseTap reports whether global mouse settings or any per-device profile
// requires the native CGEventTap to be running.
func ConfigNeedsMouseTap(cfg Config) bool {
	if cfg.ButtonsEnabled || cfg.ReverseScroll || cfg.SmoothScroll || (cfg.ScrollSpeed > 0 && cfg.ScrollSpeed != 1.0) {
		return true
	}
	for _, p := range cfg.MouseProfiles {
		if p.ButtonsEnabled || p.ReverseScroll || p.SmoothScroll || (p.ScrollSpeed > 0 && p.ScrollSpeed != 1.0) {
			return true
		}
	}
	return false
}

// ConfigNeedsLogiInputMonitoring reports whether any connected Logitech mouse has
// button customization enabled with at least one enabled Logitech HID++ button rule.
func ConfigNeedsLogiInputMonitoring(cfg Config, connectedLogiProducts []string) bool {
	for _, prod := range connectedLogiProducts {
		_, _, buttonsEnabled, buttons := ResolveMouseSettings(cfg, prod)
		if !buttonsEnabled {
			continue
		}
		for _, r := range buttons {
			if r.Enabled && IsLogiButtonID(r.Button) {
				return true
			}
		}
	}
	return false
}

// CloneMouseProfiles returns a deep copy of in.
func CloneMouseProfiles(in []MouseProfile) []MouseProfile {
	if len(in) == 0 {
		return nil
	}
	out := make([]MouseProfile, len(in))
	for i, p := range in {
		out[i] = p
		if len(p.Buttons) > 0 {
			out[i].Buttons = append([]ButtonRule(nil), p.Buttons...)
		}
	}
	return out
}

func normalizeScrollSpeed(v float64) float64 {
	if v <= 0 || math.IsNaN(v) || math.IsInf(v, 0) {
		return 1.0
	}
	if v < 0.5 {
		return 0.5
	}
	if v > 4.0 {
		return 4.0
	}
	return v
}

func normalizeMouseProfiles(profiles *[]MouseProfile) {
	if profiles == nil || len(*profiles) == 0 {
		return
	}
	seen := make(map[string]bool, len(*profiles))
	out := make([]MouseProfile, 0, len(*profiles))
	for _, p := range *profiles {
		p.Product = strings.TrimSpace(p.Product)
		if p.Product == "" {
			continue
		}
		key := strings.ToLower(p.Product)
		if seen[key] {
			continue
		}
		seen[key] = true
		p.ScrollSpeed = normalizeScrollSpeed(p.ScrollSpeed)
		if p.VendorID == 0x046D {
			p.IsLogitech = true
		}
		out = append(out, p)
	}
	*profiles = out
}
