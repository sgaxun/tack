package gesture

import (
	"encoding/json"
	"math"
	"testing"
)

func strokeLine(start Point, dx, dy float64, steps int) []Point {
	pts := make([]Point, 0, steps+1)
	for i := 0; i <= steps; i++ {
		t := float64(i) / float64(steps)
		pts = append(pts, Point{X: start.X + dx*t, Y: start.Y + dy*t})
	}
	return pts
}

func TestRecognizeDefaultPatterns(t *testing.T) {
	tests := []struct {
		name string
		pts  []Point
		want []Dir
	}{
		{
			name: "forward_R",
			pts:  strokeLine(Point{0, 0}, 120, 4, 10),
			want: []Dir{DirR},
		},
		{
			name: "back_L",
			pts:  strokeLine(Point{120, 50}, -120, -3, 10),
			want: []Dir{DirL},
		},
		{
			name: "minimize_DR",
			pts:  strokeLine(Point{10, 10}, 90, 90, 10),
			want: []Dir{DirDR},
		},
		{
			name: "close_sharp_L",
			pts: append(
				strokeLine(Point{0, 0}, 0, 100, 8),
				strokeLine(Point{0, 100}, 100, 0, 8)[1:]...,
			),
			want: []Dir{DirD, DirR},
		},
		{
			name: "close_rounded_L",
			pts: func() []Point {
				pts := strokeLine(Point{0, 0}, 0, 90, 6)
				// Rounded corner with a brief diagonal transition (~20pt)
				pts = append(pts, Point{10, 105}, Point{20, 110})
				pts = append(pts, strokeLine(Point{20, 110}, 90, 0, 6)[1:]...)
				return pts
			}(),
			want: []Dir{DirD, DirR},
		},
		{
			name: "quit_sharp_angle_bracket",
			pts: append(
				strokeLine(Point{100, 0}, -80, 80, 8),
				strokeLine(Point{20, 80}, 80, 80, 8)[1:]...,
			),
			want: []Dir{DirDL, DirDR},
		},
		{
			name: "quit_rounded_angle_bracket",
			pts: func() []Point {
				pts := strokeLine(Point{100, 0}, -75, 75, 6)
				// Rounded apex: brief downward/vertical bend (~18pt)
				pts = append(pts, Point{22, 85}, Point{25, 95})
				pts = append(pts, strokeLine(Point{25, 95}, 75, 75, 6)[1:]...)
				return pts
			}(),
			want: []Dir{DirDL, DirDR},
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got := Recognize(tc.pts)
			if !PatternEqual(got, tc.want) {
				t.Fatalf("Recognize() = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestRecognizeAllEightDirections(t *testing.T) {
	tests := []struct {
		dx, dy float64
		want   Dir
	}{
		{0, -100, DirU},
		{0, 100, DirD},
		{-100, 0, DirL},
		{100, 0, DirR},
		{-80, -80, DirUL},
		{80, -80, DirUR},
		{-80, 80, DirDL},
		{80, 80, DirDR},
	}
	for _, tc := range tests {
		got := Recognize(strokeLine(Point{100, 100}, tc.dx, tc.dy, 8))
		if !PatternEqual(got, []Dir{tc.want}) {
			t.Errorf("(%v,%v) -> %v, want [%v]", tc.dx, tc.dy, got, tc.want)
		}
	}
}

func TestRecognizeJitterImmunity(t *testing.T) {
	// Long rightward stroke with sub-14pt micro-jitter and a short off-axis blip.
	pts := []Point{{0, 0}}
	for x := 5.0; x <= 90.0; x += 5.0 {
		y := 2.0
		if int(x)%10 == 0 {
			y = -2.0
		}
		pts = append(pts, Point{X: x, Y: y})
	}
	// Short 18pt upward-right blip in the middle of the stroke.
	pts = append(pts, Point{X: 100, Y: -16})
	for x := 115.0; x <= 200.0; x += 5.0 {
		y := 2.0
		if int(x)%10 == 0 {
			y = -2.0
		}
		pts = append(pts, Point{X: x, Y: y})
	}
	got := Recognize(pts)
	if !PatternEqual(got, []Dir{DirR}) {
		t.Fatalf("jittery R stroke = %v, want [R]", got)
	}
}

func TestRecognizeRejectsShortAndOverSegmented(t *testing.T) {
	if got := Recognize(nil); got != nil {
		t.Fatalf("nil points = %v, want nil", got)
	}
	if got := Recognize([]Point{{0, 0}}); got != nil {
		t.Fatalf("single point = %v, want nil", got)
	}
	if got := Recognize([]Point{{0, 0}, {5, 5}, {10, 0}}); got != nil {
		t.Fatalf("short stroke = %v, want nil", got)
	}

	// 5 distinct long segments (>4) should be rejected.
	fiveSegs := []Point{
		{0, 0},
		{0, 80},    // D
		{80, 80},   // R
		{80, 0},    // U
		{160, 0},   // R
		{160, 80},  // D
	}
	if got := Recognize(fiveSegs); got != nil {
		t.Fatalf("5-segment stroke = %v, want nil", got)
	}
}

func TestMatchAndFindConflict(t *testing.T) {
	rules := DefaultRules()
	// Disable "back" and add a custom enabled rule with [DirL]
	for i := range rules {
		if rules[i].ID == "back" {
			rules[i].Enabled = false
		}
	}
	rules = append(rules, Rule{
		ID:       "custom-left",
		Name:     "自定义左",
		Enabled:  true,
		Pattern:  []Dir{DirL},
		Action:   ActionCommand,
		Command:  "https://example.com",
	})

	m, ok := Match(rules, []Dir{DirL})
	if !ok || m.ID != "custom-left" {
		t.Fatalf("Match([L]) = (%+v, %v), want custom-left", m, ok)
	}
	if _, ok := Match(rules, []Dir{DirU, DirD}); ok {
		t.Fatal("Match([U,D]) unexpectedly succeeded")
	}
	if _, ok := Match(rules, nil); ok {
		t.Fatal("Match(nil) unexpectedly succeeded")
	}

	// Conflict against "close" ([D, R]) when editing a different rule.
	c, hasConflict := FindConflict(rules, "new-rule", []Dir{DirD, DirR})
	if !hasConflict || c.ID != "close" {
		t.Fatalf("FindConflict([D,R]) = (%+v, %v), want close", c, hasConflict)
	}
	// Editing "close" itself should not report self-conflict.
	if _, hasConflict := FindConflict(rules, "close", []Dir{DirD, DirR}); hasConflict {
		t.Fatal("FindConflict reported self-conflict")
	}
	// Disabled rule "back" is not in conflict; "custom-left" is.
	c, hasConflict = FindConflict(rules, "back", []Dir{DirL})
	if !hasConflict || c.ID != "custom-left" {
		t.Fatalf("FindConflict([L]) = (%+v, %v), want custom-left", c, hasConflict)
	}
}

func TestFormatShortcutAndParseAccelerator(t *testing.T) {
	formatCases := []struct {
		in   string
		want string
	}{
		{"Super+Shift+K", "⌘⇧K"},
		{"Super+]", "⌘]"},
		{"Control+Tab", "⌃⇥"},
		{"Ctrl+Alt+Delete", "⌃⌥⌦"},
		{"Super+Enter", "⌘↩"},
		{"", ""},
	}
	for _, tc := range formatCases {
		if got := FormatShortcut(tc.in); got != tc.want {
			t.Errorf("FormatShortcut(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}

	key, cmd, opt, ctrl, shift, ok := ParseAccelerator("Super+Alt+Shift+k")
	if !ok || key != "K" || !cmd || !opt || ctrl || !shift {
		t.Fatalf("ParseAccelerator got (%q, cmd=%v, opt=%v, ctrl=%v, shift=%v, ok=%v)",
			key, cmd, opt, ctrl, shift, ok)
	}

	for _, bad := range []string{"", "Super", "Super+", "UnknownMod+K"} {
		if _, _, _, _, _, ok := ParseAccelerator(bad); ok {
			t.Errorf("ParseAccelerator(%q) = ok, want false", bad)
		}
	}
}

func TestNormalizeConfig(t *testing.T) {
	// Zero-value config (e.g. upgraded from older config.json) gets full defaults.
	var empty Config
	NormalizeConfig(&empty)
	if empty.Enabled || !empty.ShowTrail || !empty.ShowHUD {
		t.Fatalf("empty NormalizeConfig booleans = %+v", empty)
	}
	if empty.Threshold != 12 || empty.TrailColor != "#38BDF8" || empty.TrailWidth != 3.5 {
		t.Fatalf("empty NormalizeConfig defaults = %+v", empty)
	}
	if len(empty.Rules) != 5 {
		t.Fatalf("empty NormalizeConfig rules len = %d, want 5", len(empty.Rules))
	}

	// Explicit empty rules slice preserves user's disabled/zero booleans and fills zero numeric/color fields.
	custom := Config{
		Enabled:   false,
		ShowTrail: false,
		ShowHUD:   false,
		Rules:     []Rule{},
	}
	NormalizeConfig(&custom)
	if custom.Enabled || custom.ShowTrail || custom.ShowHUD {
		t.Fatalf("custom NormalizeConfig altered booleans: %+v", custom)
	}
	if custom.Threshold != 12 || custom.TrailColor != "#38BDF8" || custom.TrailWidth != 3.5 {
		t.Fatalf("custom NormalizeConfig did not fill zero defaults: %+v", custom)
	}
	if len(custom.Rules) != 0 {
		t.Fatalf("custom NormalizeConfig altered empty Rules: %+v", custom.Rules)
	}

	// Verify JSON roundtrip of Rule with omitempty tags.
	raw, err := json.Marshal(DefaultRules()[0])
	if err != nil {
		t.Fatal(err)
	}
	var decoded Rule
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded.ID != "quit" || !PatternEqual(decoded.Pattern, []Dir{DirDL, DirDR}) {
		t.Fatalf("Rule roundtrip = %+v", decoded)
	}
}

func TestPatternHelpers(t *testing.T) {
	if got := PatternDisplay([]Dir{DirD, DirR}); got != "↓ →" {
		t.Fatalf("PatternDisplay = %q, want %q", got, "↓ →")
	}
	poly := PatternPolyline([]Dir{DirDL, DirDR})
	if len(poly) != 3 {
		t.Fatalf("PatternPolyline len = %d, want 3", len(poly))
	}
	for i, pt := range poly {
		if pt.X < -1e-9 || pt.X > 1+1e-9 || pt.Y < -1e-9 || pt.Y > 1+1e-9 || math.IsNaN(pt.X) || math.IsNaN(pt.Y) {
			t.Fatalf("poly[%d] out of [0,1]: %+v", i, pt)
		}
	}
}

func TestMatchPointsNarrowAngleAndEndpoint(t *testing.T) {
	rules := DefaultRules()

	// Narrow-angle '<': first leg ~165 deg (slightly curved down-left), second leg ~35 deg (down-right).
	narrowAngle := []Point{
		{300, 100},
		{240, 112},
		{180, 128},
		{120, 146},
		{175, 185},
		{240, 232},
	}
	r, pat, ok := MatchPoints(rules, narrowAngle)
	if !ok || r.ID != "quit" || !PatternEqual(pat, []Dir{DirDL, DirDR}) {
		t.Fatalf("narrow-angle '<' MatchPoints = (%+v, %v, %v), want quit [DL DR]", r, pat, ok)
	}

	// Short trailing stroke on 'L' (final point preserved).
	shortTailL := append(
		strokeLine(Point{100, 100}, 0, 120, 10),
		Point{112, 220},
		Point{124, 220},
	)
	r, _, ok = MatchPoints(rules, shortTailL)
	if !ok || r.ID != "close" {
		t.Fatalf("short-tail 'L' MatchPoints = (%+v, %v), want close", r, ok)
	}

	// 'L' (90 deg -> 0 deg) must NOT false-match '<' [DL, DR] when close is disabled.
	onlyQuit := []Rule{rules[0]}
	sharpL := append(
		strokeLine(Point{0, 0}, 0, 100, 6),
		strokeLine(Point{0, 100}, 100, 0, 6)[1:]...,
	)
	if r, _, ok := MatchPoints(onlyQuit, sharpL); ok {
		t.Fatalf("sharp L falsely matched quit: %+v", r)
	}

	// Explicit [L, R] rule takes precedence over fuzzy [DL, DR].
	withExplicit := append(DefaultRules(), Rule{
		ID:       "explicit-lr",
		Name:     "左折右",
		Enabled:  true,
		Pattern:  []Dir{DirL, DirR},
		Action:   ActionShortcut,
		Shortcut: "Super+T",
	})
	shallow := append(
		strokeLine(Point{200, 100}, -120, 22, 8),
		strokeLine(Point{80, 122}, 120, 22, 8)[1:]...,
	)
	r, _, ok = MatchPoints(withExplicit, shallow)
	if !ok || r.ID != "explicit-lr" {
		t.Fatalf("explicit [L R] precedence = (%+v, %v), want explicit-lr", r, ok)
	}
}

func TestSystemActionDefaultsAndMigration(t *testing.T) {
	defs := DefaultRules()
	if defs[0].ID != "quit" || defs[0].Action != ActionSystem || defs[0].SystemAction != SystemQuitApp {
		t.Fatalf("default quit rule = %+v, want ActionSystem/SystemQuitApp", defs[0])
	}
	if got := FormatSystemAction(SystemQuitApp); got != "退出当前应用" {
		t.Fatalf("FormatSystemAction(SystemQuitApp) = %q", got)
	}
	if got := FormatSystemAction(SystemHideApp); got != "隐藏当前应用" {
		t.Fatalf("FormatSystemAction(SystemHideApp) = %q", got)
	}
	opts := SystemActionOptions()
	labels := SystemActionLabels()
	if len(opts) != 39 || len(labels) != len(opts) {
		t.Fatalf("expected 39 system actions, got %d opts / %d labels", len(opts), len(labels))
	}
	for _, id := range []string{"capture_capture", "capture_pin", "capture_toggle", "capture_shelf", "capture_qr", "capture_ocr"} {
		if label := FormatSystemAction(id); label == "" || label == id {
			t.Errorf("missing action label for %s", id)
		}
	}
	if got := FormatSystemAction(SystemScreenClean); got != "屏幕清洁" {
		t.Fatalf("FormatSystemAction(SystemScreenClean) = %q", got)
	}
	if got := FormatSystemAction(SystemLockKeyboard); got != "锁定键盘" {
		t.Fatalf("FormatSystemAction(SystemLockKeyboard) = %q", got)
	}
	if got := FormatSystemAction(SystemWindowSwitcher); got != "窗口切换面板" {
		t.Fatalf("FormatSystemAction(SystemWindowSwitcher) = %q", got)
	}
	if got := FormatSystemAction(SystemSpaceLeft); got != "桌面向左" {
		t.Fatalf("FormatSystemAction(SystemSpaceLeft) = %q", got)
	}
	if got := FormatSystemAction(SystemSpaceRight); got != "桌面向右" {
		t.Fatalf("FormatSystemAction(SystemSpaceRight) = %q", got)
	}
	for i, opt := range opts {
		if FormatSystemAction(opt.ID) != opt.Label || labels[i] != opt.Label {
			t.Fatalf("mismatch at %d: %+v", i, opt)
		}
		if got := ParseSystemActionLabel(opt.Label); got != opt.ID {
			t.Fatalf("ParseSystemActionLabel(%q) = %q, want %q", opt.Label, got, opt.ID)
		}
	}

	// ConfigVersion 0 -> 1 migrates legacy "quit" Super+Q to native quit_app.
	v0 := Config{
		ConfigVersion: 0,
		Rules: []Rule{
			{ID: "quit", Name: "退出", Enabled: true, Pattern: []Dir{DirDL, DirDR}, Action: ActionShortcut, Shortcut: "Super+Q"},
		},
	}
	NormalizeConfig(&v0)
	if v0.ConfigVersion != 3 || v0.Rules[0].Action != ActionSystem || v0.Rules[0].SystemAction != SystemQuitApp || v0.IdleCancelMs != 1000 {
		t.Fatalf("v0 migration failed: %+v", v0)
	}

	// ConfigVersion 1 keeps explicit Super+Q if the user intentionally chose it.
	v1 := Config{
		ConfigVersion: 1,
		Rules: []Rule{
			{ID: "quit", Name: "退出", Enabled: true, Pattern: []Dir{DirDL, DirDR}, Action: ActionShortcut, Shortcut: "Super+Q"},
		},
	}
	NormalizeConfig(&v1)
	if v1.Rules[0].Action != ActionShortcut || v1.Rules[0].Shortcut != "Super+Q" {
		t.Fatalf("v1 explicit shortcut was unexpectedly overwritten: %+v", v1.Rules[0])
	}
	if v1.ConfigVersion != 3 || v1.IdleCancelMs != 1000 {
		t.Fatalf("v1 -> v3 IdleCancelMs migration failed: %+v", v1)
	}
}

func TestPerAppWheelConflictAndImportExport(t *testing.T) {
	rules := append(DefaultRules(),
		Rule{
			ID:          "chrome-right",
			Name:        "下一个标签",
			Enabled:     true,
			Trigger:     TriggerStroke,
			AppBundleID: "com.google.Chrome",
			AppName:     "Google Chrome",
			Pattern:     []Dir{DirR},
			Action:      ActionShortcut,
			Shortcut:    "Control+Tab",
		},
		Rule{
			ID:       "global-wheel-up",
			Name:     "上一标签",
			Enabled:  true,
			Trigger:  TriggerWheelUp,
			Action:   ActionShortcut,
			Shortcut: "Control+Shift+Tab",
		},
		Rule{
			ID:          "finder-wheel-up",
			Name:        "上层文件夹",
			Enabled:     true,
			Trigger:     TriggerWheelUp,
			AppBundleID: "com.apple.finder",
			AppName:     "Finder",
			Action:      ActionShortcut,
			Shortcut:    "Super+Up",
		},
	)

	// Per-app stroke overrides global stroke
	r, _, ok := MatchPointsForApp(rules, strokeLine(Point{0, 0}, 100, 0, 8), "com.google.Chrome")
	if !ok || r.ID != "chrome-right" {
		t.Fatalf("Chrome override failed: %+v, %v", r, ok)
	}
	r, _, ok = MatchPointsForApp(rules, strokeLine(Point{0, 0}, 100, 0, 8), "com.apple.Safari")
	if !ok || r.ID != "forward" {
		t.Fatalf("Global fallback failed: %+v, %v", r, ok)
	}

	// Per-app wheel overrides global wheel
	w, ok := MatchWheelForApp(rules, TriggerWheelUp, "com.apple.finder")
	if !ok || w.ID != "finder-wheel-up" {
		t.Fatalf("Finder wheel override failed: %+v, %v", w, ok)
	}
	w, ok = MatchWheelForApp(rules, TriggerWheelUp, "com.google.Chrome")
	if !ok || w.ID != "global-wheel-up" {
		t.Fatalf("Global wheel fallback failed: %+v, %v", w, ok)
	}

	// Conflict detection is scoped to AppBundleID + TriggerType
	if c, ok := FindRuleConflict(rules, "new-id", "com.apple.Safari", TriggerWheelUp, nil); !ok || c.ID == "" {
		if c2, ok2 := FindRuleConflict(rules, "new-id", "", TriggerWheelUp, nil); !ok2 || c2.ID != "global-wheel-up" {
			t.Fatalf("Expected global wheel conflict, got (%+v, %v)", c2, ok2)
		}
	}
	if c, ok := FindRuleConflict(rules, "new-id", "com.apple.Safari", TriggerWheelUp, nil); ok {
		t.Fatalf("Unexpected conflict in Safari scope: %+v", c)
	}

	// Export / Import round-trip
	cfg := DefaultConfig()
	cfg.Rules = rules
	cfg.IdleCancelMs = 1500
	raw, err := ExportConfigJSON(cfg)
	if err != nil {
		t.Fatalf("ExportConfigJSON: %v", err)
	}
	imported, err := ImportConfigJSON(raw)
	if err != nil {
		t.Fatalf("ImportConfigJSON: %v", err)
	}
	if imported.IdleCancelMs != 1500 || len(imported.Rules) != len(rules) {
		t.Fatalf("ImportConfigJSON mismatch: %+v", imported)
	}
}

func TestMouseButtonsAndV2ToV3Migration(t *testing.T) {
	defs := DefaultButtonRules()
	if len(defs) != 4 {
		t.Fatalf("DefaultButtonRules len = %d, want 4", len(defs))
	}
	for _, id := range []MouseButtonID{ButtonMiddle, ButtonForward, ButtonBack, ButtonLogiModeShift} {
		r, ok := FindButtonRule(defs, id)
		if !ok || r.Enabled || r.Action != ActionShortcut || r.Shortcut != "" || r.SystemAction != "" || r.Command != "" {
			t.Fatalf("%s = (%+v, %v), want disabled empty shortcut rule", id, r, ok)
		}
	}
	if _, ok := FindButtonRule(defs, MouseButtonID("nonexistent")); ok {
		t.Fatal("FindButtonRule unexpectedly matched nonexistent button")
	}

	// Bare function keys F1-F12
	for _, fk := range []string{"F1", "F8", "F12", "f8"} {
		k, cmd, opt, ctrl, shift, ok := ParseAccelerator(fk)
		if !ok || cmd || opt || ctrl || shift {
			t.Fatalf("ParseAccelerator(%q) = (%q, %v,%v,%v,%v, ok=%v)", fk, k, cmd, opt, ctrl, shift, ok)
		}
		if got := FormatShortcut(fk); got != k {
			t.Fatalf("FormatShortcut(%q) = %q, want %q", fk, got, k)
		}
	}
	if got := FormatShortcut("F8"); got != "F8" {
		t.Fatalf("FormatShortcut(\"F8\") = %q, want \"F8\"", got)
	}

	// ConfigVersion 2 -> 3 migration populates Buttons (disabled by default) when empty
	v2 := Config{
		ConfigVersion: 2,
		Enabled:       true,
		IdleCancelMs:  1000,
		Rules:         DefaultRules(),
	}
	NormalizeConfig(&v2)
	if v2.ConfigVersion != 3 || v2.ButtonsEnabled || len(v2.Buttons) != 4 {
		t.Fatalf("v2 -> v3 migration failed: %+v", v2)
	}

	// Existing v3 config with disabled ButtonsEnabled and custom buttons is preserved
	v3 := Config{
		ConfigVersion:  3,
		Enabled:        true,
		IdleCancelMs:   1000,
		Rules:          DefaultRules(),
		ButtonsEnabled: false,
		Buttons: []ButtonRule{
			{Button: ButtonMiddle, Enabled: false, Name: "滚轮中键", Action: ActionShortcut, Shortcut: "F9"},
		},
	}
	NormalizeConfig(&v3)
	if v3.ButtonsEnabled || len(v3.Buttons) != 1 || v3.Buttons[0].Shortcut != "F9" {
		t.Fatalf("v3 custom buttons unexpectedly altered: %+v", v3)
	}
}

func TestMatchPointsSingleLegAngularFallback(t *testing.T) {
	// Only cardinal [DirR] enabled (no [DirDR] rule).
	onlyRight := []Rule{
		{
			ID:       "forward",
			Name:     "前进",
			Enabled:  true,
			Pattern:  []Dir{DirR},
			Action:   ActionShortcut,
			Shortcut: "Super+]",
		},
	}

	// Slightly skewed rightward stroke (~26 deg, quantized as DR) should fall back to [DirR].
	skewedRight := strokeLine(Point{0, 0}, 100, 49, 8)
	if r, pat, ok := MatchPoints(onlyRight, skewedRight); !ok || r.ID != "forward" || !PatternEqual(pat, []Dir{DirR}) {
		t.Fatalf("skewedRight MatchPoints = (%+v, %v, %v), want forward [R]", r, pat, ok)
	}

	// Deliberate 45-deg diagonal stroke must NOT falsely match [DirR].
	diag45 := strokeLine(Point{0, 0}, 100, 100, 8)
	if r, _, ok := MatchPoints(onlyRight, diag45); ok {
		t.Fatalf("diag45 falsely matched [R]: %+v", r)
	}

	// When an explicit [DirDR] rule exists, it takes precedence over [DirR] fallback.
	withDiag := append(onlyRight, Rule{
		ID:           "minimize",
		Name:         "最小化",
		Enabled:      true,
		Pattern:      []Dir{DirDR},
		Action:       ActionSystem,
		SystemAction: SystemMinimizeWindow,
	})
	if r, pat, ok := MatchPoints(withDiag, skewedRight); !ok || r.ID != "minimize" || !PatternEqual(pat, []Dir{DirDR}) {
		t.Fatalf("withDiag skewedRight MatchPoints = (%+v, %v, %v), want minimize [DR]", r, pat, ok)
	}
}

func BenchmarkMatchPoints(b *testing.B) {
	rules := DefaultRules()
	pts := append(
		strokeLine(Point{0, 0}, 0, 120, 24),
		strokeLine(Point{0, 120}, 120, 0, 24)[1:]...,
	)
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, _, ok := MatchPoints(rules, pts); !ok {
			b.Fatal("expected MatchPoints to match")
		}
	}
}
