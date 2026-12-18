package gesture

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os/exec"
	"strings"
)

// Dir represents one of the 8 quantized gesture directions (screen coordinates:
// X right, Y down).
type Dir string

const (
	DirU  Dir = "U"
	DirD  Dir = "D"
	DirL  Dir = "L"
	DirR  Dir = "R"
	DirUL Dir = "UL"
	DirUR Dir = "UR"
	DirDL Dir = "DL"
	DirDR Dir = "DR"
)

// ActionType identifies what a matched gesture rule executes.
type ActionType string

const (
	ActionShortcut ActionType = "shortcut"
	ActionSystem   ActionType = "system"
	ActionCommand  ActionType = "command"
)

const (
	SystemQuitApp          = "quit_app"
	SystemHideApp          = "hide_app"
	SystemHideOthers       = "hide_others"
	SystemMinimizeWindow   = "minimize_window"
	SystemMaximizeWindow   = "maximize_window"
	SystemToggleFullscreen = "toggle_fullscreen"
	SystemSwitchPrevApp    = "switch_prev_app"
	SystemMissionControl   = "mission_control"
	SystemLockScreen       = "lock_screen"
	SystemMediaPlayPause   = "media_play_pause"
	SystemMediaMute        = "media_mute"
	SystemSpaceLeft        = "space_left"
	SystemSpaceRight       = "space_right"
	SystemWindowSwitcher   = "window_switcher"
	SystemScreenClean      = "screen_clean"
	SystemLockKeyboard     = "lock_keyboard"
)

// SystemActionOption pairs a stable system action ID with its display label.
type SystemActionOption struct {
	ID    string
	Label string
}

var systemActionOptions = []SystemActionOption{
	{ID: SystemQuitApp, Label: "退出当前应用"},
	{ID: SystemHideApp, Label: "隐藏当前应用"},
	{ID: SystemHideOthers, Label: "隐藏其他应用"},
	{ID: SystemMinimizeWindow, Label: "最小化当前窗口"},
	{ID: SystemMaximizeWindow, Label: "最大化（铺满屏幕）"},
	{ID: SystemToggleFullscreen, Label: "切换全屏"},
	{ID: SystemSwitchPrevApp, Label: "切回上一个应用"},
	{ID: SystemMissionControl, Label: "调度中心（Mission Control）"},
	{ID: SystemLockScreen, Label: "锁定屏幕"},
	{ID: SystemMediaPlayPause, Label: "媒体：播放 / 暂停"},
	{ID: SystemMediaMute, Label: "媒体：静音切换"},
	{ID: SystemSpaceLeft, Label: "桌面向左"},
	{ID: SystemSpaceRight, Label: "桌面向右"},
	{ID: SystemWindowSwitcher, Label: "窗口切换面板"},
	{ID: SystemScreenClean, Label: "屏幕清洁"},
	{ID: "capture_capture", Label: "开始截图"},
	{ID: "capture_pin", Label: "剪贴板贴图"},
	{ID: "capture_toggle", Label: "显示或隐藏全部贴图"},
	{ID: "capture_shelf", Label: "显示或隐藏拖放架"},
	{ID: "capture_qr", Label: "框选识别二维码"},
	{ID: "capture_ocr", Label: "框选识别文字 (OCR)"},
	{ID: SystemLockKeyboard, Label: "锁定键盘"},
	{ID: "layout_left", Label: "窗口布局 · 左半屏"},
	{ID: "layout_right", Label: "窗口布局 · 右半屏"},
	{ID: "layout_top", Label: "窗口布局 · 上半屏"},
	{ID: "layout_bottom", Label: "窗口布局 · 下半屏"},
	{ID: "layout_third_left", Label: "窗口布局 · 左三分之一"},
	{ID: "layout_third_center", Label: "窗口布局 · 中三分之一"},
	{ID: "layout_third_right", Label: "窗口布局 · 右三分之一"},
	{ID: "layout_two_left", Label: "窗口布局 · 左三分之二"},
	{ID: "layout_two_right", Label: "窗口布局 · 右三分之二"},
	{ID: "layout_top_left", Label: "窗口布局 · 左上四分之一"},
	{ID: "layout_top_right", Label: "窗口布局 · 右上四分之一"},
	{ID: "layout_bottom_left", Label: "窗口布局 · 左下四分之一"},
	{ID: "layout_bottom_right", Label: "窗口布局 · 右下四分之一"},
	{ID: "layout_center", Label: "窗口居中"},
	{ID: "layout_restore", Label: "恢复布局前的位置和大小"},
	{ID: "layout_previous", Label: "窗口移到上一个显示器"},
	{ID: "layout_next", Label: "窗口移到下一个显示器"},
}

// MouseButtonID identifies a customizable mouse button trigger.
type MouseButtonID string

const (
	ButtonMiddle        MouseButtonID = "middle"
	ButtonForward       MouseButtonID = "forward"
	ButtonBack          MouseButtonID = "back"
	ButtonLogiModeShift MouseButtonID = "logi_mode_shift"
	ButtonLogiGesture   MouseButtonID = "logi_gesture"
)

// ButtonRule maps a mouse button trigger to a shortcut, system action, or command.
type ButtonRule struct {
	Button       MouseButtonID `json:"button"`
	Enabled      bool          `json:"enabled"`
	Name         string        `json:"name"`
	Action       ActionType    `json:"action"`
	Shortcut     string        `json:"shortcut,omitempty"`
	SystemAction string        `json:"systemAction,omitempty"`
	Command      string        `json:"command,omitempty"`
}

// TriggerType identifies how a gesture rule is triggered.
type TriggerType string

const (
	TriggerStroke    TriggerType = "stroke"
	TriggerWheelUp   TriggerType = "wheel_up"
	TriggerWheelDown TriggerType = "wheel_down"
)

const currentConfigVersion = 3

// Rule maps a direction sequence or wheel trigger to an action.
type Rule struct {
	ID           string      `json:"id"`
	Name         string      `json:"name"`
	Enabled      bool        `json:"enabled"`
	Trigger      TriggerType `json:"trigger,omitempty"`
	AppBundleID  string      `json:"appBundleId,omitempty"`
	AppName      string      `json:"appName,omitempty"`
	Pattern      []Dir       `json:"pattern"`
	Action       ActionType  `json:"action"`
	Shortcut     string      `json:"shortcut,omitempty"`
	SystemAction string      `json:"systemAction,omitempty"`
	Command      string      `json:"command,omitempty"`
}

// ExcludedApp identifies an application where mouse gestures are bypassed.
type ExcludedApp struct {
	BundleID string `json:"bundleId"`
	Name     string `json:"name"`
}

// PinnedApp identifies an application pinned in the Window Switcher grid.
type PinnedApp struct {
	BundleID string `json:"bundleId"`
	Name     string `json:"name"`
}

const LayoutGap = 8

// LayoutConfig is independent of right-button gestures and their exclusions.
type LayoutConfig struct {
	Island            bool              `json:"island"`
	Edges             bool              `json:"edges"`
	DockMinimize      bool              `json:"dockMinimize"`
	Shake             bool              `json:"shake"`
	DockPreview       bool              `json:"dockPreview"`
	MissionControlPro bool              `json:"missionControlPro"`
	Gap               int               `json:"gap"`
	Excluded          []ExcludedApp     `json:"excluded,omitempty"`
	Shortcuts         map[string]string `json:"shortcuts,omitempty"`
}

var layoutShortcutActions = []SystemActionOption{
	{ID: "layout_left", Label: "左半屏"},
	{ID: "layout_right", Label: "右半屏"},
	{ID: "layout_top", Label: "上半屏"},
	{ID: "layout_bottom", Label: "下半屏"},
	{ID: SystemMaximizeWindow, Label: "最大化（铺满屏幕）"},
	{ID: "layout_center", Label: "窗口居中"},
	{ID: "layout_restore", Label: "恢复布局前尺寸"},
	{ID: "layout_previous", Label: "移到上一个显示器"},
	{ID: "layout_next", Label: "移到下一个显示器"},
	{ID: "layout_third_left", Label: "左三分之一"},
	{ID: "layout_third_center", Label: "中三分之一"},
	{ID: "layout_third_right", Label: "右三分之一"},
	{ID: "layout_two_left", Label: "左三分之二"},
	{ID: "layout_two_right", Label: "右三分之二"},
	{ID: "layout_top_left", Label: "左上四分之一"},
	{ID: "layout_top_right", Label: "右上四分之一"},
	{ID: "layout_bottom_left", Label: "左下四分之一"},
	{ID: "layout_bottom_right", Label: "右下四分之一"},
}

// LayoutShortcutActions returns all window layout actions that support standalone global shortcuts.
func LayoutShortcutActions() []SystemActionOption {
	out := make([]SystemActionOption, len(layoutShortcutActions))
	copy(out, layoutShortcutActions)
	return out
}

func isValidLayoutShortcutAction(id string) bool {
	for _, opt := range layoutShortcutActions {
		if opt.ID == id {
			return true
		}
	}
	return false
}

// NeedsEventTap covers the features driven by the shared mouse and keyboard tap.
func (cfg LayoutConfig) NeedsEventTap() bool {
	return cfg.Island || cfg.Edges || cfg.Shake || cfg.MissionControlPro
}

func (cfg LayoutConfig) Normalized() LayoutConfig {
	// Older settings stored a slider value. Preserve only the on/off choice.
	if cfg.Gap > 0 {
		cfg.Gap = LayoutGap
	} else {
		cfg.Gap = 0
	}
	cfg.Excluded = UniqueLayoutApps(cfg.Excluded)
	if len(cfg.Shortcuts) > 0 {
		clean := make(map[string]string, len(cfg.Shortcuts))
		for id, acc := range cfg.Shortcuts {
			acc = strings.TrimSpace(acc)
			if acc != "" && isValidLayoutShortcutAction(id) {
				clean[id] = acc
			}
		}
		if len(clean) == 0 {
			cfg.Shortcuts = nil
		} else {
			cfg.Shortcuts = clean
		}
	}
	return cfg
}

// UniqueLayoutApps keeps list keys unique even for hand-edited imports.
func UniqueLayoutApps(apps []ExcludedApp) []ExcludedApp {
	var result []ExcludedApp
	seen := make(map[string]bool, len(apps))
	for _, app := range apps {
		app.BundleID = strings.TrimSpace(app.BundleID)
		if app.BundleID == "" || seen[app.BundleID] {
			continue
		}
		seen[app.BundleID] = true
		result = append(result, app)
	}
	return result
}

// Config holds all user-configurable gesture settings and rules.
type Config struct {
	Layout LayoutConfig `json:"layout"`
	ConfigVersion  int           `json:"configVersion,omitempty"`
	Enabled        bool          `json:"enabled"`
	Threshold      float64       `json:"threshold"`
	IdleCancelMs   int           `json:"idleCancelMs,omitempty"`
	ShowTrail      bool          `json:"showTrail"`
	ShowHUD        bool          `json:"showHUD"`
	TrailColor     string        `json:"trailColor"`
	TrailWidth     float64       `json:"trailWidth"`
	Rules          []Rule        `json:"rules"`
	ButtonsEnabled       bool           `json:"buttonsEnabled"`
	Buttons              []ButtonRule   `json:"buttons,omitempty"`
	ReverseScroll        bool           `json:"reverseScroll,omitempty"`
	ScrollSpeed          float64        `json:"scrollSpeed,omitempty"`
	SmoothScroll         bool           `json:"smoothScroll,omitempty"`
	MouseProfiles        []MouseProfile `json:"mouseProfiles,omitempty"`
	SwitcherShortcut     string        `json:"switcherShortcut,omitempty"`
	SwitcherShortcutMode string        `json:"switcherShortcutMode,omitempty"`
	SwitcherFilterCurrentScreen bool   `json:"switcherFilterCurrentScreen,omitempty"`
	Excluded             []ExcludedApp `json:"excluded"`
	PinnedApps      []PinnedApp   `json:"pinnedApps,omitempty"`
	RunningAppOrder []string      `json:"runningAppOrder,omitempty"`
}

// DefaultConfig returns the default gesture configuration.
func DefaultConfig() Config {
	return Config{
		ConfigVersion:  currentConfigVersion,
		Enabled:        false,
		Threshold:      12,
		IdleCancelMs:   1000,
		ShowTrail:      true,
		ShowHUD:        true,
		TrailColor:     "#38BDF8",
		TrailWidth:     3.5,
		Rules:          DefaultRules(),
		ButtonsEnabled: false,
		Buttons:        DefaultButtonRules(),
		ReverseScroll:  false,
		ScrollSpeed:    1.0,
	}
}

// DefaultButtonRules returns the 4 built-in mouse button rules, all disabled and unmapped by default.
func DefaultButtonRules() []ButtonRule {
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
		{
			Button:  ButtonLogiModeShift,
			Enabled: false,
			Name:    "模式切换键（罗技）",
			Action:  ActionShortcut,
		},
	}
}

// FindButtonRule returns the first rule matching id in buttons.
func FindButtonRule(buttons []ButtonRule, id MouseButtonID) (ButtonRule, bool) {
	for _, b := range buttons {
		if b.Button == id {
			return b, true
		}
	}
	return ButtonRule{}, false
}

// DefaultRules returns the 5 built-in macOS gesture rules.
func DefaultRules() []Rule {
	return []Rule{
		{
			ID:           "quit",
			Name:         "退出",
			Enabled:      true,
			Pattern:      []Dir{DirDL, DirDR},
			Action:       ActionSystem,
			SystemAction: SystemQuitApp,
		},
		{
			ID:       "forward",
			Name:     "前进",
			Enabled:  true,
			Pattern:  []Dir{DirR},
			Action:   ActionShortcut,
			Shortcut: "Super+]",
		},
		{
			ID:       "back",
			Name:     "后退",
			Enabled:  true,
			Pattern:  []Dir{DirL},
			Action:   ActionShortcut,
			Shortcut: "Super+[",
		},
		{
			ID:       "close",
			Name:     "关闭",
			Enabled:  true,
			Pattern:  []Dir{DirD, DirR},
			Action:   ActionShortcut,
			Shortcut: "Super+W",
		},
		{
			ID:       "minimize",
			Name:     "最小化",
			Enabled:  true,
			Pattern:  []Dir{DirDR},
			Action:   ActionShortcut,
			Shortcut: "Super+H",
		},
	}
}

// NormalizeConfig fills missing defaults in c while preserving existing fields.
func NormalizeConfig(c *Config) {
	if c == nil {
		return
	}
	def := DefaultConfig()
	c.Layout = c.Layout.Normalized()
	if c.Rules == nil {
		def.Layout = c.Layout
		excluded := c.Excluded
		*c = def
		if excluded != nil {
			c.Excluded = excluded
		}
		return
	}
	if c.Threshold <= 0 {
		c.Threshold = def.Threshold
	}
	if c.TrailColor == "" {
		c.TrailColor = def.TrailColor
	}
	if c.TrailWidth <= 0 {
		c.TrailWidth = def.TrailWidth
	}
	if c.SwitcherShortcutMode != "compact" {
		c.SwitcherShortcutMode = "grid"
	}
	if c.ScrollSpeed <= 0 || math.IsNaN(c.ScrollSpeed) || math.IsInf(c.ScrollSpeed, 0) {
		c.ScrollSpeed = 1.0
	} else if c.ScrollSpeed < 0.5 {
		c.ScrollSpeed = 0.5
	} else if c.ScrollSpeed > 4.0 {
		c.ScrollSpeed = 4.0
	}
	if c.ConfigVersion < 1 {
		for i := range c.Rules {
			r := &c.Rules[i]
			if r.ID == "quit" && r.Action == ActionShortcut && strings.EqualFold(strings.TrimSpace(r.Shortcut), "Super+Q") {
				r.Action = ActionSystem
				r.SystemAction = SystemQuitApp
				r.Shortcut = ""
			}
		}
	}
	if c.ConfigVersion < 2 {
		if c.IdleCancelMs == 0 {
			c.IdleCancelMs = def.IdleCancelMs
		}
	}
	if c.ConfigVersion < 3 && len(c.Buttons) == 0 {
		c.Buttons = DefaultButtonRules()
	}
	if c.IdleCancelMs < 0 {
		c.IdleCancelMs = 0
	}
	normalizeMouseProfiles(&c.MouseProfiles)
	c.ConfigVersion = currentConfigVersion
}

// RuleTrigger returns the effective trigger type for r (defaults to TriggerStroke).
func RuleTrigger(r Rule) TriggerType {
	switch r.Trigger {
	case TriggerWheelUp, TriggerWheelDown:
		return r.Trigger
	default:
		return TriggerStroke
	}
}

// TriggerDisplay returns a human-readable summary of how r is triggered.
func TriggerDisplay(r Rule) string {
	switch RuleTrigger(r) {
	case TriggerWheelUp:
		return "右键 + 滚轮上"
	case TriggerWheelDown:
		return "右键 + 滚轮下"
	default:
		return PatternDisplay(r.Pattern)
	}
}

// ExportConfigJSON serializes cfg as pretty-printed JSON.
func ExportConfigJSON(cfg Config) ([]byte, error) {
	NormalizeConfig(&cfg)
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return nil, err
	}
	return append(data, '\n'), nil
}

// ImportConfigJSON parses and validates exported gesture configuration JSON.
func ImportConfigJSON(data []byte) (Config, error) {
	var cfg Config
	if err := json.Unmarshal(data, &cfg); err != nil {
		return Config{}, fmt.Errorf("解析配置文件失败：%w", err)
	}
	if cfg.Rules == nil {
		return Config{}, errors.New("配置文件缺少 rules 字段")
	}
	NormalizeConfig(&cfg)
	return cfg, nil
}

// SystemActionOptions returns all supported native macOS system actions.
func SystemActionOptions() []SystemActionOption {
	out := make([]SystemActionOption, len(systemActionOptions))
	copy(out, systemActionOptions)
	return out
}

// SystemActionLabels returns the display labels for all supported system actions.
func SystemActionLabels() []string {
	out := make([]string, len(systemActionOptions))
	for i, opt := range systemActionOptions {
		out[i] = opt.Label
	}
	return out
}

// FormatSystemAction returns a human-readable label for a system action ID.
func FormatSystemAction(act string) string {
	for _, opt := range systemActionOptions {
		if opt.ID == act {
			return opt.Label
		}
	}
	return "未选择系统动作"
}

// ParseSystemActionLabel maps a display label back to its system action ID.
func ParseSystemActionLabel(label string) string {
	for _, opt := range systemActionOptions {
		if opt.Label == label {
			return opt.ID
		}
	}
	return SystemQuitApp
}

// DirArrow returns the Unicode arrow symbol for d.
func DirArrow(d Dir) string {
	switch d {
	case DirU:
		return "↑"
	case DirD:
		return "↓"
	case DirL:
		return "←"
	case DirR:
		return "→"
	case DirUL:
		return "↖"
	case DirUR:
		return "↗"
	case DirDL:
		return "↙"
	case DirDR:
		return "↘"
	default:
		return string(d)
	}
}

// PatternDisplay formats a direction sequence as space-separated arrows (e.g. "↓ →").
func PatternDisplay(p []Dir) string {
	if len(p) == 0 {
		return ""
	}
	parts := make([]string, len(p))
	for i, d := range p {
		parts[i] = DirArrow(d)
	}
	return strings.Join(parts, " ")
}

// PatternEqual reports whether two direction sequences are identical.
func PatternEqual(a, b []Dir) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// PatternPolyline returns normalized [0,1]x[0,1] polyline vertices for drawing
// gesture thumbnails.
func PatternPolyline(p []Dir) []Point {
	if len(p) == 0 {
		return nil
	}
	const diag = math.Sqrt2 / 2.0
	pts := make([]Point, 0, len(p)+1)
	cur := Point{X: 0, Y: 0}
	pts = append(pts, cur)

	for _, d := range p {
		var dx, dy float64
		switch d {
		case DirU:
			dy = -1
		case DirD:
			dy = 1
		case DirL:
			dx = -1
		case DirR:
			dx = 1
		case DirUL:
			dx, dy = -diag, -diag
		case DirUR:
			dx, dy = diag, -diag
		case DirDL:
			dx, dy = -diag, diag
		case DirDR:
			dx, dy = diag, diag
		}
		cur = Point{X: cur.X + dx, Y: cur.Y + dy}
		pts = append(pts, cur)
	}

	minX, maxX := pts[0].X, pts[0].X
	minY, maxY := pts[0].Y, pts[0].Y
	for _, pt := range pts[1:] {
		if pt.X < minX {
			minX = pt.X
		}
		if pt.X > maxX {
			maxX = pt.X
		}
		if pt.Y < minY {
			minY = pt.Y
		}
		if pt.Y > maxY {
			maxY = pt.Y
		}
	}

	w := maxX - minX
	h := maxY - minY
	span := math.Max(w, h)
	if span == 0 {
		for i := range pts {
			pts[i] = Point{X: 0.5, Y: 0.5}
		}
		return pts
	}

	offsetX := (1.0 - w/span) / 2.0
	offsetY := (1.0 - h/span) / 2.0
	for i, pt := range pts {
		pts[i] = Point{
			X: (pt.X-minX)/span + offsetX,
			Y: (pt.Y-minY)/span + offsetY,
		}
	}
	return pts
}

var macKeyDisplay = map[string]string{
	"enter":     "↩",
	"return":    "↩",
	"escape":    "⎋",
	"esc":       "⎋",
	"backspace": "⌫",
	"delete":    "⌦",
	"tab":       "⇥",
	"space":     "␣",
	"up":        "↑",
	"down":      "↓",
	"left":      "←",
	"right":     "→",
	"home":      "↖",
	"end":       "↘",
	"pageup":    "⇞",
	"pagedown":  "⇟",
}

// FormatShortcut formats an accelerator string (e.g. "Super+Shift+K") using
// macOS modifier and key symbols (e.g. "⌘⇧K").
func FormatShortcut(accel string) string {
	key, cmd, opt, ctrl, shift, ok := ParseAccelerator(accel)
	if !ok {
		return strings.TrimSpace(accel)
	}
	var b strings.Builder
	if ctrl {
		b.WriteString("⌃")
	}
	if opt {
		b.WriteString("⌥")
	}
	if cmd {
		b.WriteString("⌘")
	}
	if shift {
		b.WriteString("⇧")
	}
	if sym, found := macKeyDisplay[strings.ToLower(key)]; found {
		b.WriteString(sym)
	} else if len(key) == 1 {
		b.WriteString(strings.ToUpper(key))
	} else {
		b.WriteString(key)
	}
	return b.String()
}

// ParseAccelerator parses an accelerator string such as "Super+Shift+K" or
// "Control+Tab" into its key name and macOS modifier flags.
func ParseAccelerator(accel string) (key string, cmd, opt, ctrl, shift bool, ok bool) {
	s := strings.TrimSpace(accel)
	if s == "" {
		return "", false, false, false, false, false
	}
	parts := strings.Split(s, "+")
	if len(parts) == 0 {
		return "", false, false, false, false, false
	}
	for _, raw := range parts[:len(parts)-1] {
		mod := strings.ToLower(strings.TrimSpace(raw))
		switch mod {
		case "super", "cmd", "command", "meta", "cmdorctrl":
			cmd = true
		case "opt", "option", "alt":
			opt = true
		case "ctrl", "control":
			ctrl = true
		case "shift":
			shift = true
		default:
			return "", false, false, false, false, false
		}
	}
	k := strings.TrimSpace(parts[len(parts)-1])
	if k == "" {
		return "", false, false, false, false, false
	}
	switch strings.ToLower(k) {
	case "super", "cmd", "command", "meta", "cmdorctrl",
		"opt", "option", "alt", "ctrl", "control", "shift":
		return "", false, false, false, false, false
	}
	if len(k) == 1 && k[0] >= 'a' && k[0] <= 'z' {
		k = strings.ToUpper(k)
	} else if len(k) >= 2 && len(k) <= 3 && (k[0] == 'f' || k[0] == 'F') {
		switch strings.ToUpper(k) {
		case "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12":
			k = strings.ToUpper(k)
		}
	}
	return k, cmd, opt, ctrl, shift, true
}

// RunCommand executes a URL/app via `open` or runs a shell command via `/bin/sh -c`.
func RunCommand(cmdStr string) error {
	s := strings.TrimSpace(cmdStr)
	if s == "" {
		return errors.New("gesture: empty command")
	}
	lower := strings.ToLower(s)
	if strings.HasPrefix(lower, "http://") ||
		strings.HasPrefix(lower, "https://") ||
		strings.HasSuffix(lower, ".app") {
		return exec.Command("open", s).Start()
	}
	return exec.Command("/bin/sh", "-c", s).Start()
}
