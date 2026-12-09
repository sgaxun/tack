package main

import (
	"fmt"
	"math"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
	gesturemod "tack/modules/gesture"
)

func deepEqual[T any](a, b T) bool {
	return reflect.DeepEqual(a, b)
}

var presetTrailColors = []string{
	"#38BDF8",
	"#34D399",
	"#FBBF24",
	"#F87171",
	"#A78BFA",
	"#F8FAFC",
}

type scopeOption struct {
	BundleID string
	Name     string
	Label    string
}

func cloneRules(in []gesture.Rule) []gesture.Rule {
	out := make([]gesture.Rule, len(in))
	for i, r := range in {
		cp := r
		if r.Pattern != nil {
			cp.Pattern = append([]gesture.Dir(nil), r.Pattern...)
		}
		out[i] = cp
	}
	return out
}

func cloneExcluded(in []gesture.ExcludedApp) []gesture.ExcludedApp {
	out := make([]gesture.ExcludedApp, len(in))
	copy(out, in)
	return out
}

func cloneButtonRules(in []gesture.ButtonRule) []gesture.ButtonRule {
	out := make([]gesture.ButtonRule, len(in))
	copy(out, in)
	return out
}

func buttonActionSummary(r gesture.ButtonRule) string {
	return ruleActionSummary(gesture.Rule{
		Action:       r.Action,
		Shortcut:     r.Shortcut,
		SystemAction: r.SystemAction,
		Command:      r.Command,
	})
}

func ruleActionSummary(r gesture.Rule) string {
	switch r.Action {
	case gesture.ActionSystem:
		return gesture.FormatSystemAction(r.SystemAction)
	case gesture.ActionCommand:
		cmd := strings.TrimSpace(r.Command)
		if cmd == "" {
			return "未设置命令"
		}
		return cmd
	default:
		if strings.TrimSpace(r.Shortcut) == "" {
			return "未设置快捷键"
		}
		return gesture.FormatShortcut(r.Shortcut)
	}
}

// drawPattern draws a normalized pattern polyline inside a centered 1:1 square
// within r so horizontal, vertical, and diagonal strokes keep their aspect ratio.
func drawPattern(p *ui.Painter, r ui.Rect, pattern []gesture.Dir, col s.Color, strokeWidth float32, pad float32) {
	pts := gesture.PatternPolyline(pattern)
	if len(pts) < 2 {
		return
	}
	w := r.W - 2*pad
	h := r.H - 2*pad
	if w <= 2 || h <= 2 {
		return
	}
	side := min(w, h)
	ox := r.X + (r.W-side)/2
	oy := r.Y + (r.H-side)/2

	var path ui.Path
	for i, pt := range pts {
		x := ox + float32(pt.X)*side
		y := oy + float32(pt.Y)*side
		if i == 0 {
			path.MoveTo(x, y)
		} else {
			path.LineTo(x, y)
		}
	}
	p.StrokePath(&path, strokeWidth, col)

	sx := ox + float32(pts[0].X)*side
	sy := oy + float32(pts[0].Y)*side
	var dot ui.Path
	dot.Circle(sx, sy, strokeWidth*1.4)
	p.FillPath(&dot, col)
}

func colorWithAlpha(p *ui.Painter, c s.Color, alpha float32) s.Color {
	if alpha < 0 {
		alpha = 0
	} else if alpha > 1 {
		alpha = 1
	}
	res := p.Theme().Resolve(c)
	return s.RGBA(res.R, res.G, res.B, (float32(res.A)/255.0)*alpha)
}

func drawPatternAnimated(p *ui.Painter, r ui.Rect, pattern []gesture.Dir, progress float32, alpha float32) {
	pts := gesture.PatternPolyline(pattern)
	if len(pts) < 2 {
		return
	}
	const pad float32 = 26
	w := r.W - 2*pad
	h := r.H - 2*pad
	if w <= 2 || h <= 2 {
		return
	}
	side := min(w, h)
	ox := r.X + (r.W-side)/2
	oy := r.Y + (r.H-side)/2

	px := make([]float32, len(pts))
	py := make([]float32, len(pts))
	cumLen := make([]float32, len(pts))
	var totalLen float32
	for i, pt := range pts {
		px[i] = ox + float32(pt.X)*side
		py[i] = oy + float32(pt.Y)*side
		if i > 0 {
			seg := float32(math.Hypot(float64(px[i]-px[i-1]), float64(py[i]-py[i-1])))
			totalLen += seg
			cumLen[i] = totalLen
		}
	}

	var basePath ui.Path
	for i := range pts {
		if i == 0 {
			basePath.MoveTo(px[i], py[i])
		} else {
			basePath.LineTo(px[i], py[i])
		}
	}
	p.StrokePath(&basePath, 3.5, s.RGBA(255, 255, 255, 0.14))
	var ghostStart ui.Path
	ghostStart.Circle(px[0], py[0], 5.5)
	p.StrokePath(&ghostStart, 1.5, s.RGBA(255, 255, 255, 0.22))

	if progress <= 0.001 || alpha <= 0.01 || totalLen <= 0 {
		return
	}
	if progress > 1 {
		progress = 1
	}

	activeCol := colorWithAlpha(p, s.Palette.Accent, alpha)
	var activePath ui.Path
	for i := range pts {
		if i == 0 {
			activePath.MoveTo(px[i], py[i])
		} else {
			activePath.LineTo(px[i], py[i])
		}
	}
	p.StrokePath(activePath.Trim(0, progress), 3.5, activeCol)

	var startDot ui.Path
	startDot.Circle(px[0], py[0], 4.5)
	p.FillPath(&startDot, activeCol)

	targetDist := progress * totalLen
	hx, hy := px[len(px)-1], py[len(py)-1]
	for i := 1; i < len(pts); i++ {
		if targetDist <= cumLen[i] {
			segLen := cumLen[i] - cumLen[i-1]
			if segLen > 0 {
				t := (targetDist - cumLen[i-1]) / segLen
				hx = px[i-1] + (px[i]-px[i-1])*t
				hy = py[i-1] + (py[i]-py[i-1])*t
			} else {
				hx, hy = px[i], py[i]
			}
			break
		}
	}
	var halo ui.Path
	halo.Circle(hx, hy, 9.0)
	p.FillPath(&halo, colorWithAlpha(p, s.Palette.Accent, alpha*0.28))

	var tip ui.Path
	tip.Circle(hx, hy, 4.5)
	p.FillPath(&tip, activeCol)
}

func acceleratorKeyName(k ui.Key) string {
	switch {
	case k >= ui.KeyA && k <= ui.KeyZ:
		return string(rune('A' + k - ui.KeyA))
	case k >= ui.Key0 && k <= ui.Key9:
		return string(rune('0' + k - ui.Key0))
	case k >= ui.KeyF1 && k <= ui.KeyF12:
		return fmt.Sprintf("F%d", int(k-ui.KeyF1)+1)
	}
	switch k {
	case ui.KeyBracketLeft:
		return "["
	case ui.KeyBracketRight:
		return "]"
	case ui.KeyMinus:
		return "-"
	case ui.KeyEqual:
		return "="
	case ui.KeySemicolon:
		return ";"
	case ui.KeyQuote:
		return "'"
	case ui.KeyComma:
		return ","
	case ui.KeyPeriod:
		return "."
	case ui.KeySlash:
		return "/"
	case ui.KeyBackslash:
		return `\`
	case ui.KeyBackquote:
		return "`"
	case ui.KeySpace:
		return "Space"
	case ui.KeyEnter:
		return "Enter"
	case ui.KeyTab:
		return "Tab"
	case ui.KeyUp:
		return "Up"
	case ui.KeyDown:
		return "Down"
	case ui.KeyLeft:
		return "Left"
	case ui.KeyRight:
		return "Right"
	case ui.KeyHome:
		return "Home"
	case ui.KeyEnd:
		return "End"
	case ui.KeyPageUp:
		return "PageUp"
	case ui.KeyPageDown:
		return "PageDown"
	default:
		return ""
	}
}

func formatAcceleratorFromKeyEvent(ev ui.KeyEvent) (string, bool) {
	key := acceleratorKeyName(ev.Key)
	if key == "" {
		return "", false
	}
	isFn := ev.Key >= ui.KeyF1 && ev.Key <= ui.KeyF12
	if !isFn && ev.Mods&(ui.Super|ui.Ctrl|ui.Alt) == 0 {
		return "", false
	}
	var parts []string
	if ev.Mods&ui.Super != 0 {
		parts = append(parts, "Super")
	}
	if ev.Mods&ui.Ctrl != 0 {
		parts = append(parts, "Control")
	}
	if ev.Mods&ui.Alt != 0 {
		parts = append(parts, "Alt")
	}
	if ev.Mods&ui.Shift != 0 {
		parts = append(parts, "Shift")
	}
	parts = append(parts, key)
	return strings.Join(parts, "+"), true
}

func shortcutRecorderField(accelSig *ui.Signal[string]) ui.Element {
	recording := ui.NewSignal(false)
	var field ui.Element

	ui.Effect(func() {
		if !field.Focused() && recording.Peek() {
			recording.Set(false)
		}
	})

	return ui.Row().Ref(&field).Focusable().Style(
		s.Grow(1),
		s.Height(32),
		s.Padding(0, 10),
		s.Radius(6),
		s.Align(s.Center),
		s.Justify(s.SpaceBetween),
		s.Background(s.Palette.Background),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.BorderStrong),
		s.Cursor(s.CursorPointer),
		s.When(func() bool { return recording.Get() },
			s.BorderColor(s.Palette.Accent),
		),
	).OnClick(func() {
		recording.Set(true)
		field.Focus()
	}).OnKey(func(ev ui.KeyEvent) bool {
		if !recording.Peek() {
			if ev.Key == ui.KeyEnter || ev.Key == ui.KeySpace {
				recording.Set(true)
				return true
			}
			return false
		}
		if ev.Key == ui.KeyTab {
			recording.Set(false)
			return false
		}
		if ev.Key == ui.KeyEscape {
			recording.Set(false)
			return true
		}
		if (ev.Key == ui.KeyBackspace || ev.Key == ui.KeyDelete) && ev.Mods&(ui.Super|ui.Ctrl|ui.Alt) == 0 {
			accelSig.Set("")
			recording.Set(false)
			return true
		}
		if accel, ok := formatAcceleratorFromKeyEvent(ev); ok {
			accelSig.Set(accel)
			recording.Set(false)
			return true
		}
		return true
	}).Children(func() {
		ui.Text(func() string {
			if recording.Get() {
				return "请按下快捷键…"
			}
			cur := strings.TrimSpace(accelSig.Get())
			if cur == "" {
				return "点击录制快捷键"
			}
			return gesture.FormatShortcut(cur)
		}).Style(
			s.FontSize(13),
			s.TextColor(s.Palette.Text),
			s.When(func() bool { return recording.Get() }, s.TextColor(s.Palette.Accent)),
			s.When(func() bool { return !recording.Get() && strings.TrimSpace(accelSig.Get()) == "" }, s.TextColor(s.Palette.TextMuted)),
		)

		ui.Show(func() bool { return strings.TrimSpace(accelSig.Get()) != "" || recording.Get() }, func() {
			ui.Box().Style(
				s.Width(20),
				s.Height(20),
				s.Radius(10),
				s.Align(s.Center),
				s.Justify(s.Center),
				s.Cursor(s.CursorPointer),
				s.Hover(s.Background(s.Palette.SurfaceHover)),
			).OnClick(func() {
				if recording.Peek() {
					recording.Set(false)
					return
				}
				accelSig.Set("")
			}).Children(func() {
				ui.Text("×").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
			})
		})
	})
}

func buildScopeOptions(rules []gesture.Rule, extraApps []scopeOption) []scopeOption {
	opts := []scopeOption{{BundleID: "", Name: "全局手势", Label: "全局手势"}}
	seen := map[string]bool{"": true}
	for _, r := range rules {
		if r.AppBundleID == "" || seen[r.AppBundleID] {
			continue
		}
		seen[r.AppBundleID] = true
		name := r.AppName
		if name == "" {
			name = r.AppBundleID
		}
		opts = append(opts, scopeOption{BundleID: r.AppBundleID, Name: name, Label: name})
	}
	for _, ex := range extraApps {
		if ex.BundleID == "" || seen[ex.BundleID] {
			continue
		}
		seen[ex.BundleID] = true
		name := ex.Name
		if name == "" {
			name = ex.BundleID
		}
		opts = append(opts, scopeOption{BundleID: ex.BundleID, Name: name, Label: name})
	}
	return opts
}

func filterRulesByScope(rules []gesture.Rule, scopeBundleID string) []gesture.Rule {
	out := make([]gesture.Rule, 0, len(rules))
	for _, r := range rules {
		if r.AppBundleID == scopeBundleID {
			out = append(out, r)
		}
	}
	return out
}

// openSettings opens (or focuses) the Tack gesture settings window on the main thread.
func (a *app) openSettings() {
	a.openSettingsTab(0, false)
}

func (a *app) openSettingsForUpdate() {
	a.openSettingsTab(2, true)
}

func (a *app) openSettingsTab(initialTab int, triggerUpdateCheck bool) {
	a.mu.Lock()
	existingWin := a.settingsWin
	existingTabSig := a.settingsTabSig
	a.mu.Unlock()
	if existingWin != nil {
		if triggerUpdateCheck {
			existingWin.Update(func() {
				if existingTabSig != nil {
					existingTabSig.Set(initialTab)
				}
			})
			a.startUpdateCheck()
		}
		existingWin.Show()
		existingWin.Focus()
		return
	}

	st := a.state()
	cfg := st.cfg.Gesture
	gesture.NormalizeConfig(&cfg)

	trustedInitial := false
	inputTrustedInitial := false
	logiStatusInitial := "未检测到罗技 HID++ 鼠标"
	var runningInitial []gesturemod.AppInfo
	if a.gestureSvc != nil {
		trustedInitial = a.gestureSvc.IsTrusted()
		inputTrustedInitial = a.gestureSvc.IsInputMonitoringTrusted()
		if st := a.gestureSvc.LogiDeviceStatus(); st != "" {
			logiStatusInitial = st
		}
		runningInitial = a.gestureSvc.RunningApps()
	}

	iconCache := make(map[string]*ui.Bitmap)
	getAppIcon := func(bundleID string) *ui.Bitmap {
		if bundleID == "" || a.gestureSvc == nil {
			return nil
		}
		if bmp, ok := iconCache[bundleID]; ok {
			return bmp
		}
		raw := a.gestureSvc.AppIconPNG(bundleID)
		if len(raw) == 0 {
			iconCache[bundleID] = nil
			return nil
		}
		bmp, err := ui.DecodeBitmap(raw)
		if err != nil {
			iconCache[bundleID] = nil
			return nil
		}
		iconCache[bundleID] = bmp
		return bmp
	}

	trustedSig := ui.NewSignal(trustedInitial)
	a.settingsTrusted = trustedSig
	inputTrustedSig := ui.NewSignal(inputTrustedInitial)
	a.settingsInputTrusted = inputTrustedSig
	logiStatusSig := ui.NewSignal(logiStatusInitial)
	a.settingsLogiStatus = logiStatusSig

	tabSig := ui.NewSignal(initialTab)
	a.settingsTabSig = tabSig

	// Tab 0 state: scope + rules + editor
	rulesSig := ui.NewSignalFunc(cloneRules(cfg.Rules), deepEqual)
	extraScopesSig := ui.NewSignalFunc([]scopeOption(nil), deepEqual)
	scopeBundleSig := ui.NewSignal("")
	scopeLabelSig := ui.NewSignal("全局手势")
	showAppPickerSig := ui.NewSignal(false)

	initialScopeRules := filterRulesByScope(cfg.Rules, "")
	firstID := ""
	var firstRule gesture.Rule
	if len(initialScopeRules) > 0 {
		firstID = initialScopeRules[0].ID
		firstRule = initialScopeRules[0]
	}
	selectedID := ui.NewSignal(firstID)

	ruleEnabledSig := ui.NewSignal(firstRule.Enabled)
	ruleNameSig := ui.NewSignal(firstRule.Name)
	initialTriggerIdx := 0
	switch gesture.RuleTrigger(firstRule) {
	case gesture.TriggerWheelUp:
		initialTriggerIdx = 1
	case gesture.TriggerWheelDown:
		initialTriggerIdx = 2
	}
	ruleTriggerIdxSig := ui.NewSignal(initialTriggerIdx)
	initialActionIdx := 0
	switch firstRule.Action {
	case gesture.ActionSystem:
		initialActionIdx = 1
	case gesture.ActionCommand:
		initialActionIdx = 2
	}
	ruleActionIdxSig := ui.NewSignal(initialActionIdx)
	initialSysAction := firstRule.SystemAction
	if initialSysAction == "" {
		initialSysAction = gesture.SystemQuitApp
	}
	ruleSystemActionLabelSig := ui.NewSignal(gesture.FormatSystemAction(initialSysAction))
	ruleShortcutSig := ui.NewSignal(firstRule.Shortcut)
	ruleCommandSig := ui.NewSignal(firstRule.Command)
	rulePatternSig := ui.NewSignalFunc(append([]gesture.Dir(nil), firstRule.Pattern...), gesture.PatternEqual)
	conflictSig := ui.NewSignal("")

	// Tab 1 state: mouse buttons
	buttonsEnabledSig := ui.NewSignal(cfg.ButtonsEnabled)
	reverseScrollSig := ui.NewSignal(cfg.ReverseScroll)
	scrollSpeedOptions := []float64{0.5, 1.0, 1.5, 2.0, 3.0}
	scrollSpeedToIdx := func(v float64) int {
		best := 1
		bestDiff := math.Abs(v - scrollSpeedOptions[1])
		for i, opt := range scrollSpeedOptions {
			if d := math.Abs(v - opt); d < bestDiff {
				best = i
				bestDiff = d
			}
		}
		return best
	}
	scrollSpeedIdxSig := ui.NewSignal(scrollSpeedToIdx(cfg.ScrollSpeed))
	buttonsSig := ui.NewSignalFunc(cloneButtonRules(cfg.Buttons), deepEqual)
	type buttonEditSignals struct {
		id        gesture.MouseButtonID
		title     string
		subtitle  string
		enabled   *ui.Signal[bool]
		actionIdx *ui.Signal[int]
		shortcut  *ui.Signal[string]
		sysLabel  *ui.Signal[string]
		command   *ui.Signal[string]
	}
	buttonSpecs := []struct {
		id       gesture.MouseButtonID
		title    string
		subtitle string
	}{
		{gesture.ButtonMiddle, "滚轮中键", "标准中键（button 2）"},
		{gesture.ButtonForward, "前侧键", "标准前侧键（button 4）"},
		{gesture.ButtonBack, "后侧键", "标准后侧键（button 3）"},
		{gesture.ButtonLogiModeShift, "模式切换键（罗技）", "罗技 HID++ 2.0（需退出 Logi Options+）"},
	}
	buttonEditors := make([]buttonEditSignals, len(buttonSpecs))
	for i, sp := range buttonSpecs {
		r, _ := gesture.FindButtonRule(cfg.Buttons, sp.id)
		actIdx := 0
		switch r.Action {
		case gesture.ActionSystem:
			actIdx = 1
		case gesture.ActionCommand:
			actIdx = 2
		}
		sysAct := r.SystemAction
		if sysAct == "" {
			sysAct = gesture.SystemQuitApp
		}
		buttonEditors[i] = buttonEditSignals{
			id:        sp.id,
			title:     sp.title,
			subtitle:  sp.subtitle,
			enabled:   ui.NewSignal(r.Enabled),
			actionIdx: ui.NewSignal(actIdx),
			shortcut:  ui.NewSignal(r.Shortcut),
			sysLabel:  ui.NewSignal(gesture.FormatSystemAction(sysAct)),
			command:   ui.NewSignal(r.Command),
		}
	}

	// Tab 2 state: general, import/export, exclusions, software update
	enabledSig := ui.NewSignal(cfg.Enabled)
	showTrailSig := ui.NewSignal(cfg.ShowTrail)
	showHUDSig := ui.NewSignal(cfg.ShowHUD)
	thresholdSig := ui.NewSignal(cfg.Threshold)
	idleCancelMsSig := ui.NewSignal(float64(cfg.IdleCancelMs))
	trailWidthSig := ui.NewSignal(cfg.TrailWidth)
	trailColorSig := ui.NewSignal(cfg.TrailColor)
	excludedSig := ui.NewSignalFunc(cloneExcluded(cfg.Excluded), deepEqual)
	runningSig := ui.NewSignalFunc(runningInitial, deepEqual)
	ioStatusSig := ui.NewSignal("")

	a.updateMu.Lock()
	initialUpdate := a.updateState
	a.updateMu.Unlock()
	autoCheckUpdateSig := ui.NewSignal(st.cfg.autoCheckUpdateEnabled())
	updateCheckingSig := ui.NewSignal(initialUpdate.checking)
	updateInstallingSig := ui.NewSignal(initialUpdate.installing)
	updateStatusSig := ui.NewSignal(initialUpdate.status)
	updateReleaseSig := ui.NewSignal(initialUpdate.release)

	syncingEditor := false
	syncingGeneral := false
	syncingButtons := false

	loadButtonsToSignals := func(buttons []gesture.ButtonRule) {
		syncingButtons = true
		defer func() { syncingButtons = false }()
		for _, ed := range buttonEditors {
			r, _ := gesture.FindButtonRule(buttons, ed.id)
			ed.enabled.Set(r.Enabled)
			switch r.Action {
			case gesture.ActionSystem:
				ed.actionIdx.Set(1)
			case gesture.ActionCommand:
				ed.actionIdx.Set(2)
			default:
				ed.actionIdx.Set(0)
			}
			sysAct := r.SystemAction
			if sysAct == "" {
				sysAct = gesture.SystemQuitApp
			}
			ed.sysLabel.Set(gesture.FormatSystemAction(sysAct))
			ed.shortcut.Set(r.Shortcut)
			ed.command.Set(r.Command)
		}
	}

	persistConfig := func() {
		next := gesture.Config{
			ConfigVersion:  cfg.ConfigVersion,
			Enabled:        enabledSig.Peek(),
			Threshold:      thresholdSig.Peek(),
			IdleCancelMs:   int(math.Round(idleCancelMsSig.Peek())),
			ShowTrail:      showTrailSig.Peek(),
			ShowHUD:        showHUDSig.Peek(),
			TrailColor:     trailColorSig.Peek(),
			TrailWidth:     trailWidthSig.Peek(),
			Rules:          cloneRules(rulesSig.Peek()),
			Excluded:       cloneExcluded(excludedSig.Peek()),
			ButtonsEnabled: buttonsEnabledSig.Peek(),
			Buttons:        cloneButtonRules(buttonsSig.Peek()),
			ReverseScroll:  reverseScrollSig.Peek(),
			ScrollSpeed:    scrollSpeedOptions[scrollSpeedIdxSig.Peek()],
			PinnedApps:     append([]gesture.PinnedApp(nil), a.state().cfg.Gesture.PinnedApps...),
		}
		gesture.NormalizeConfig(&next)
		a.applyGestureConfigWithSource(next, true)
	}

	confirmReset := ui.NewSignal(false)
	var resetTimerGen int
	stopAnim := make(chan struct{})
	var stopAnimOnce sync.Once
	animStart := time.Now()
	var padEl ui.Element
	padDrawing := false

	loadRuleToEditor := func(id string) {
		syncingEditor = true
		defer func() { syncingEditor = false }()
		conflictSig.Set("")
		for _, r := range rulesSig.Peek() {
			if r.ID == id {
				ruleEnabledSig.Set(r.Enabled)
				ruleNameSig.Set(r.Name)
				switch gesture.RuleTrigger(r) {
				case gesture.TriggerWheelUp:
					ruleTriggerIdxSig.Set(1)
				case gesture.TriggerWheelDown:
					ruleTriggerIdxSig.Set(2)
				default:
					ruleTriggerIdxSig.Set(0)
				}
				switch r.Action {
				case gesture.ActionSystem:
					ruleActionIdxSig.Set(1)
				case gesture.ActionCommand:
					ruleActionIdxSig.Set(2)
				default:
					ruleActionIdxSig.Set(0)
				}
				sysAct := r.SystemAction
				if sysAct == "" {
					sysAct = gesture.SystemQuitApp
				}
				ruleSystemActionLabelSig.Set(gesture.FormatSystemAction(sysAct))
				ruleShortcutSig.Set(r.Shortcut)
				ruleCommandSig.Set(r.Command)
				rulePatternSig.Set(append([]gesture.Dir(nil), r.Pattern...))
				if trig := gesture.RuleTrigger(r); trig != gesture.TriggerStroke {
					if conflict, ok := gesture.FindRuleConflict(rulesSig.Peek(), r.ID, r.AppBundleID, trig, nil); ok {
						conflictSig.Set("注意：与「" + conflict.Name + "」的滚轮手势重复")
					}
				}
				return
			}
		}
		ruleEnabledSig.Set(false)
		ruleNameSig.Set("")
		ruleTriggerIdxSig.Set(0)
		ruleActionIdxSig.Set(0)
		ruleSystemActionLabelSig.Set(gesture.FormatSystemAction(gesture.SystemQuitApp))
		ruleShortcutSig.Set("")
		ruleCommandSig.Set("")
		rulePatternSig.Set(nil)
	}

	applyLoadedConfig := func(next gesture.Config) {
		syncingGeneral = true
		enabledSig.Set(next.Enabled)
		showTrailSig.Set(next.ShowTrail)
		showHUDSig.Set(next.ShowHUD)
		thresholdSig.Set(next.Threshold)
		idleCancelMsSig.Set(float64(next.IdleCancelMs))
		trailWidthSig.Set(next.TrailWidth)
		trailColorSig.Set(next.TrailColor)
		excludedSig.Set(cloneExcluded(next.Excluded))
		buttonsEnabledSig.Set(next.ButtonsEnabled)
		reverseScrollSig.Set(next.ReverseScroll)
		scrollSpeedIdxSig.Set(scrollSpeedToIdx(next.ScrollSpeed))
		syncingGeneral = false

		buttonsSig.Set(cloneButtonRules(next.Buttons))
		loadButtonsToSignals(next.Buttons)

		rulesSig.Set(cloneRules(next.Rules))
		scopeBundleSig.Set("")
		scopeLabelSig.Set("全局手势")
		scoped := filterRulesByScope(next.Rules, "")
		nextID := ""
		if len(scoped) > 0 {
			nextID = scoped[0].ID
		}
		selectedID.Set(nextID)
		loadRuleToEditor(nextID)
	}

	a.settingsSync = func(next gesture.Config) {
		syncingGeneral = true
		enabledSig.Set(next.Enabled)
		showTrailSig.Set(next.ShowTrail)
		showHUDSig.Set(next.ShowHUD)
		thresholdSig.Set(next.Threshold)
		idleCancelMsSig.Set(float64(next.IdleCancelMs))
		trailWidthSig.Set(next.TrailWidth)
		trailColorSig.Set(next.TrailColor)
		excludedSig.Set(cloneExcluded(next.Excluded))
		buttonsEnabledSig.Set(next.ButtonsEnabled)
		reverseScrollSig.Set(next.ReverseScroll)
		scrollSpeedIdxSig.Set(scrollSpeedToIdx(next.ScrollSpeed))
		syncingGeneral = false

		buttonsSig.Set(cloneButtonRules(next.Buttons))
		loadButtonsToSignals(next.Buttons)
	}

	a.settingsUpdateSync = func(ust updateState) {
		updateCheckingSig.Set(ust.checking)
		updateInstallingSig.Set(ust.installing)
		updateStatusSig.Set(ust.status)
		updateReleaseSig.Set(ust.release)
	}

	scopeLabelsMemo := ui.NewMemoFunc(func() []string {
		opts := buildScopeOptions(rulesSig.Get(), extraScopesSig.Get())
		labels := make([]string, len(opts))
		for i, o := range opts {
			labels[i] = o.Label
		}
		return labels
	}, deepEqual)

	scopedRulesMemo := ui.NewMemoFunc(func() []gesture.Rule {
		return filterRulesByScope(rulesSig.Get(), scopeBundleSig.Get())
	}, deepEqual)

	currentScopeName := func(bundleID string) string {
		for _, o := range buildScopeOptions(rulesSig.Peek(), extraScopesSig.Peek()) {
			if o.BundleID == bundleID {
				return o.Name
			}
		}
		return bundleID
	}

	var win *mygo.Window

	opts := mygo.WindowOptions{
		Title:     "Tack 设置",
		Width:     780,
		Height:    560,
		MinWidth:  700,
		MinHeight: 500,
		StateKey:  "settings-v2",
		Content: ui.View(func() {
			// Sync scope label selection -> scopeBundleSig
			initScopeEffect := true
			ui.Effect(func() {
				label := scopeLabelSig.Get()
				if initScopeEffect {
					initScopeEffect = false
					return
				}
				for _, o := range buildScopeOptions(rulesSig.Peek(), extraScopesSig.Peek()) {
					if o.Label == label {
						if o.BundleID != scopeBundleSig.Peek() {
							scopeBundleSig.Set(o.BundleID)
							scoped := filterRulesByScope(rulesSig.Peek(), o.BundleID)
							nextID := ""
							if len(scoped) > 0 {
								nextID = scoped[0].ID
							}
							selectedID.Set(nextID)
							loadRuleToEditor(nextID)
						}
						return
					}
				}
			})

			// Sync editor changes back into rulesSig and persist.
			initEditorEffect := true
			ui.Effect(func() {
				en := ruleEnabledSig.Get()
				name := ruleNameSig.Get()
				trigIdx := ruleTriggerIdxSig.Get()
				actIdx := ruleActionIdxSig.Get()
				sysLabel := ruleSystemActionLabelSig.Get()
				accel := ruleShortcutSig.Get()
				cmd := ruleCommandSig.Get()
				pat := rulePatternSig.Get()
				if initEditorEffect {
					initEditorEffect = false
					return
				}
				if syncingEditor {
					return
				}
				id := selectedID.Peek()
				if id == "" {
					return
				}
				trig := gesture.TriggerStroke
				switch trigIdx {
				case 1:
					trig = gesture.TriggerWheelUp
				case 2:
					trig = gesture.TriggerWheelDown
				}
				rules := cloneRules(rulesSig.Peek())
				changed := false
				for i := range rules {
					if rules[i].ID == id {
						rules[i].Enabled = en
						rules[i].Name = name
						rules[i].Trigger = trig
						switch actIdx {
						case 1:
							rules[i].Action = gesture.ActionSystem
						case 2:
							rules[i].Action = gesture.ActionCommand
						default:
							rules[i].Action = gesture.ActionShortcut
						}
						rules[i].SystemAction = gesture.ParseSystemActionLabel(sysLabel)
						rules[i].Shortcut = accel
						rules[i].Command = cmd
						rules[i].Pattern = append([]gesture.Dir(nil), pat...)
						if trig != gesture.TriggerStroke {
							if conflict, ok := gesture.FindRuleConflict(rules, id, rules[i].AppBundleID, trig, nil); ok {
								conflictSig.Set("注意：与「" + conflict.Name + "」的滚轮手势重复")
							} else {
								conflictSig.Set("")
							}
						}
						changed = true
						break
					}
				}
				if changed {
					rulesSig.Set(rules)
					persistConfig()
				}
			})

			// Sync general & exclusion changes and persist.
			initGeneralEffect := true
			ui.Effect(func() {
				enabledSig.Get()
				showTrailSig.Get()
				showHUDSig.Get()
				thresholdSig.Get()
				idleCancelMsSig.Get()
				trailWidthSig.Get()
				trailColorSig.Get()
				excludedSig.Get()
				if initGeneralEffect {
					initGeneralEffect = false
					return
				}
				if syncingGeneral {
					return
				}
				persistConfig()
			})

			initAutoUpdateEffect := true
			ui.Effect(func() {
				enabled := autoCheckUpdateSig.Get()
				if initAutoUpdateEffect {
					initAutoUpdateEffect = false
					return
				}
				a.setAutoCheckUpdate(enabled)
			})

			ui.Column().Style(
				s.Width(s.Fill),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Background(s.Palette.Background),
				s.Padding(16),
				s.Gap(12),
			).Children(func() {
				// Top accessibility permission banner
				ui.Show(func() bool { return !trustedSig.Get() }, func() {
					ui.Row().Style(
						s.Width(s.Fill),
						s.NoShrink(true),
						s.Align(s.Center),
						s.Gap(12),
						s.Padding(10, 14),
						s.Radius(8),
						s.Background(s.RGBA(245, 158, 11, 0.14)),
						s.BorderWidth(1),
						s.BorderColor(s.Palette.Warning),
					).Children(func() {
						ui.Column().Style(s.Grow(1), s.Gap(2)).Children(func() {
							ui.Text("需要「辅助功能」权限才能全局识别鼠标右键手势与发送快捷键").Style(
								s.FontSize(13),
								s.FontWeight(s.Semibold),
								s.TextColor(s.Palette.Text),
							)
							ui.Text("授权后 Tack 将自动启用手势，无需重启应用。").Style(
								s.FontSize(11),
								s.TextColor(s.Palette.TextMuted),
							)
						})
						ui.PrimaryButton("打开系统设置").OnClick(func() {
							if a.gestureSvc != nil {
								a.gestureSvc.PromptTrust()
								_ = a.gestureSvc.OpenAccessibilitySettings()
							}
						})
					})
				})

				// Top input monitoring permission banner (for Logitech HID++)
				ui.Show(func() bool {
					if !buttonsEnabledSig.Get() {
						return false
					}
					r, ok := gesture.FindButtonRule(buttonsSig.Get(), gesture.ButtonLogiModeShift)
					if !ok || !r.Enabled {
						return false
					}
					return !inputTrustedSig.Get() || strings.Contains(logiStatusSig.Get(), "需输入监控权限")
				}, func() {
					ui.Row().Style(
						s.Width(s.Fill),
						s.NoShrink(true),
						s.Align(s.Center),
						s.Gap(12),
						s.Padding(10, 14),
						s.Radius(8),
						s.Background(s.RGBA(245, 158, 11, 0.14)),
						s.BorderWidth(1),
						s.BorderColor(s.Palette.Warning),
					).Children(func() {
						ui.Column().Style(s.Grow(1), s.Gap(2)).Children(func() {
							ui.Text("罗技模式切换键需要「输入监控」权限").Style(
								s.FontSize(13),
								s.FontWeight(s.Semibold),
								s.TextColor(s.Palette.Text),
							)
							ui.Text("开启后 Tack 会自动接管罗技 HID++ 按键，无需重启应用。").Style(
								s.FontSize(11),
								s.TextColor(s.Palette.TextMuted),
							)
						})
						ui.PrimaryButton("打开输入监控设置").OnClick(func() {
							if a.gestureSvc != nil {
								a.gestureSvc.RequestInputMonitoring()
								_ = a.gestureSvc.OpenInputMonitoringSettings()
							}
						})
					})
				})

				// Header & Tab selector
				ui.Row().Style(
					s.Width(s.Fill),
					s.NoShrink(true),
					s.Align(s.Center),
					s.Justify(s.SpaceBetween),
				).Children(func() {
					ui.Text("Tack 设置").Style(
						s.FontSize(16),
						s.FontWeight(s.Semibold),
						s.TextColor(s.Palette.Text),
					)
					ui.Segmented(tabSig, "手势", "鼠标与滚轮", "常规与排除").Label("设置标签页")
				})

				// Tab panels
				ui.TabPanels(tabSig,
					// Tab 0: Gestures
					func() {
						ui.Row().Style(
							s.Width(s.Fill),
							s.Height(s.Fill),
							s.Grow(1),
							s.MinHeight(0),
							s.Align(s.Stretch),
							s.Gap(14),
						).Children(func() {
							// Left column: scope selector + rule list + add/delete
							ui.Column().Style(
								s.Width(254),
								s.Height(s.Fill),
								s.MinHeight(0),
								s.NoShrink(true),
								s.Gap(8),
							).Children(func() {
								// Per-app scope selector
								ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Gap(6)).Children(func() {
									ui.Select(scopeLabelSig, scopeLabelsMemo).Label("作用域").Style(s.Grow(1))
									ui.Button("+ 应用").OnClick(func() {
										if a.gestureSvc != nil {
											runningSig.Set(a.gestureSvc.RunningApps())
										}
										showAppPickerSig.Update(func(v bool) bool { return !v })
									})
								})

								ui.Show(func() bool { return showAppPickerSig.Get() }, func() {
									ui.ScrollView().Style(
										s.Width(s.Fill),
										s.MaxHeight(130),
										s.NoShrink(true),
										s.Background(s.Palette.Surface),
										s.BorderWidth(1),
										s.BorderColor(s.Palette.BorderStrong),
										s.Radius(8),
										s.Padding(6),
									).Children(func() {
										ui.Column().Style(s.Width(s.Fill), s.Gap(2)).Children(func() {
											ui.For(runningSig, func(appInfo gesturemod.AppInfo) string { return appInfo.BundleID }, func(appInfo gesturemod.AppInfo) {
												bid := appInfo.BundleID
												name := appInfo.Name
												if name == "" {
													name = bid
												}
												bmp := getAppIcon(bid)
												ui.Row().Style(
													s.Width(s.Fill),
													s.Align(s.Center),
													s.Gap(8),
													s.Padding(4, 6),
													s.Radius(5),
													s.Cursor(s.CursorPointer),
													s.Hover(s.Background(s.Palette.SurfaceHover)),
												).OnClick(func() {
													extra := append([]scopeOption(nil), extraScopesSig.Peek()...)
													extra = append(extra, scopeOption{BundleID: bid, Name: name, Label: name})
													extraScopesSig.Set(extra)
													scopeBundleSig.Set(bid)
													scopeLabelSig.Set(name)
													showAppPickerSig.Set(false)
													scoped := filterRulesByScope(rulesSig.Peek(), bid)
													nextID := ""
													if len(scoped) > 0 {
														nextID = scoped[0].ID
													}
													selectedID.Set(nextID)
													loadRuleToEditor(nextID)
												}).Children(func() {
													if bmp != nil {
														ui.Image(bmp).Style(s.Width(16), s.Height(16), s.NoShrink(true), s.Radius(3))
													}
													ui.Text(name).Style(s.FontSize(12), s.MaxLines(1))
												})
											})
										})
									})
								})

								ui.ScrollView().Style(
									s.Width(s.Fill),
									s.Grow(1),
									s.MinHeight(0),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(6),
								).Children(func() {
									ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
										ui.Show(func() bool { return len(scopedRulesMemo.Get()) == 0 }, func() {
											ui.Text("该应用暂无专属手势\n点击下方「+ 新增手势」添加").Style(
												s.FontSize(12),
												s.TextColor(s.Palette.TextMuted),
												s.Padding(12, 8),
											)
										})
										ui.For(scopedRulesMemo, func(r gesture.Rule) string { return r.ID }, func(r gesture.Rule) {
											ruleID := r.ID
											rulePat := append([]gesture.Dir(nil), r.Pattern...)
											ruleTrig := gesture.RuleTrigger(r)
											ruleEnabled := r.Enabled
											ui.Row().Style(
												s.Width(s.Fill),
												s.Align(s.Center),
												s.Gap(8),
												s.Padding(7, 8),
												s.Radius(7),
												s.Cursor(s.CursorPointer),
												s.When(func() bool { return selectedID.Get() == ruleID },
													s.Background(s.Palette.Selection),
												),
												s.Hover(s.Background(s.Palette.SurfaceHover)),
											).OnClick(func() {
												selectedID.Set(ruleID)
												loadRuleToEditor(ruleID)
											}).Children(func() {
												if ruleTrig == gesture.TriggerStroke {
													ui.Box().Style(
														s.Width(44),
														s.Height(32),
														s.NoShrink(true),
														s.Radius(5),
														s.Background(s.Palette.Background),
														s.BorderWidth(1),
														s.BorderColor(s.Palette.Border),
													).Draw(func(p *ui.Painter, rect ui.Rect) {
														col := s.Palette.Accent
														if !ruleEnabled {
															col = s.Palette.TextMuted
														}
														drawPattern(p, rect, rulePat, col, 2, 5)
													})
												} else {
													badge := "⇅↑"
													if ruleTrig == gesture.TriggerWheelDown {
														badge = "⇅↓"
													}
													ui.Box().Style(
														s.Width(44),
														s.Height(32),
														s.NoShrink(true),
														s.Radius(5),
														s.Align(s.Center),
														s.Justify(s.Center),
														s.Background(s.Palette.Background),
														s.BorderWidth(1),
														s.BorderColor(s.Palette.Border),
													).Children(func() {
														col := s.Palette.Accent
														if !ruleEnabled {
															col = s.Palette.TextMuted
														}
														ui.Text(badge).Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(col))
													})
												}

												ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
													name := strings.TrimSpace(r.Name)
													if name == "" {
														name = "未命名手势"
													}
													ui.Text(name).Style(
														s.FontSize(13),
														s.FontWeight(s.Medium),
														s.MaxLines(1),
														s.TextColor(s.Palette.Text),
													)
													ui.Text(ruleActionSummary(r)).Style(
														s.FontSize(11),
														s.MaxLines(1),
														s.TextColor(s.Palette.TextMuted),
													)
												})

												// Quick enable/disable toggle dot
												ui.Box().Style(
													s.Width(22),
													s.Height(22),
													s.NoShrink(true),
													s.Radius(11),
													s.Align(s.Center),
													s.Justify(s.Center),
													s.Cursor(s.CursorPointer),
													s.Hover(s.Background(s.RGBA(255, 255, 255, 0.08))),
												).OnClick(func() {
													rules := cloneRules(rulesSig.Peek())
													var toggled bool
													for i := range rules {
														if rules[i].ID == ruleID {
															rules[i].Enabled = !rules[i].Enabled
															toggled = rules[i].Enabled
															break
														}
													}
													rulesSig.Set(rules)
													if selectedID.Peek() == ruleID {
														syncingEditor = true
														ruleEnabledSig.Set(toggled)
														syncingEditor = false
													}
													persistConfig()
												}).Children(func() {
													ui.Box().Style(
														s.Width(8),
														s.Height(8),
														s.Radius(4),
														s.Background(s.Palette.Success),
														s.When(!ruleEnabled, s.Background(s.Palette.BorderStrong)),
													)
												})
											})
										})
									})
								})

								ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(8)).Children(func() {
									ui.Button("+ 新增手势").Style(s.Grow(1)).OnClick(func() {
										scopeID := scopeBundleSig.Peek()
										scopeName := ""
										if scopeID != "" {
											scopeName = currentScopeName(scopeID)
										}
										newID := fmt.Sprintf("custom-%d", time.Now().UnixNano())
										newRule := gesture.Rule{
											ID:          newID,
											Name:        "新手势",
											Enabled:     true,
											Trigger:     gesture.TriggerStroke,
											AppBundleID: scopeID,
											AppName:     scopeName,
											Action:      gesture.ActionShortcut,
										}
										next := append(cloneRules(rulesSig.Peek()), newRule)
										rulesSig.Set(next)
										selectedID.Set(newID)
										loadRuleToEditor(newID)
										persistConfig()
									})
									ui.Button("删除").Disabled(func() bool {
										return selectedID.Get() == ""
									}).OnClick(func() {
										curID := selectedID.Peek()
										if curID == "" {
											return
										}
										scopeID := scopeBundleSig.Peek()
										old := rulesSig.Peek()
										next := make([]gesture.Rule, 0, len(old))
										for _, r := range old {
											if r.ID == curID {
												continue
											}
											next = append(next, r)
										}
										rulesSig.Set(next)
										scoped := filterRulesByScope(next, scopeID)
										nextID := ""
										if len(scoped) > 0 {
											nextID = scoped[0].ID
										}
										selectedID.Set(nextID)
										loadRuleToEditor(nextID)
										persistConfig()
									})
								})
							})

							// Right column: rule editor
							ui.Column().Style(
								s.Width(0),
								s.Grow(1),
								s.Height(s.Fill),
								s.MinHeight(0),
								s.Background(s.Palette.Surface),
								s.BorderWidth(1),
								s.BorderColor(s.Palette.Border),
								s.Radius(10),
								s.Padding(16),
								s.Gap(10),
							).Children(func() {
								ui.Show(func() bool { return selectedID.Get() != "" },
									func() {
										ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
											ui.Text("启用此手势").Style(s.FontSize(13), s.FontWeight(s.Medium))
											ui.Switch(ruleEnabledSig, "").Label("启用此手势")
										})

										ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Gap(10)).Children(func() {
											ui.Text("名称").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
											ui.TextInput(ruleNameSig).Placeholder("例如：关闭标签页").Style(s.Grow(1))
										})

										ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Gap(10)).Children(func() {
											ui.Text("触发方式").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
											ui.Segmented(ruleTriggerIdxSig, "右键划动", "右键 + 滚轮上", "右键 + 滚轮下").Label("触发方式")
										})

										// Animated gesture recording pad or wheel info card
										ui.Column().Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(6)).Children(func() {
											ui.Show(func() bool { return ruleTriggerIdxSig.Get() == 0 },
												func() {
													ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
														ui.Text("手势轨迹（在下方画板按住鼠标左键或右键拖拽录制）").Style(
															s.FontSize(12),
															s.TextColor(s.Palette.TextMuted),
														)
														ui.Text(func() string {
															pat := rulePatternSig.Get()
															if len(pat) == 0 {
																return "未录制"
															}
															return gesture.PatternDisplay(pat)
														}).Style(s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Accent))
													})

													var stroke []gesture.Point

													ui.Box().Ref(&padEl).Style(
														s.Width(s.Fill),
														s.Grow(1),
														s.MinHeight(120),
														s.Radius(8),
														s.Background(s.Palette.Background),
														s.BorderWidth(1),
														s.BorderColor(s.Palette.BorderStrong),
														s.Cursor(s.CursorCrosshair),
													).Draw(func(p *ui.Painter, r ui.Rect) {
														cx := r.X + r.W/2
														cy := r.Y + r.H/2
														guideCol := s.RGBA(255, 255, 255, 0.06)
														var guide ui.Path
														guide.MoveTo(r.X+16, cy).LineTo(r.X+r.W-16, cy)
														guide.MoveTo(cx, r.Y+16).LineTo(cx, r.Y+r.H-16)
														p.StrokePath(&guide, 1, guideCol)

														if padDrawing && len(stroke) >= 2 {
															var path ui.Path
															for i, pt := range stroke {
																x := r.X + float32(pt.X)
																y := r.Y + float32(pt.Y)
																if i == 0 {
																	path.MoveTo(x, y)
																} else {
																	path.LineTo(x, y)
																}
															}
															p.StrokePath(&path, 3, s.Palette.Accent)
															var dot ui.Path
															dot.Circle(r.X+float32(stroke[0].X), r.Y+float32(stroke[0].Y), 4.5)
															p.FillPath(&dot, s.Palette.Accent)
															return
														}
														if pat := rulePatternSig.Peek(); len(pat) > 0 {
															const cycle = 1.80
															const drawDur = 1.05
															const holdEnd = 1.55
															elapsed := time.Since(animStart).Seconds()
															phase := float32(math.Mod(elapsed, cycle))
															var progress, alpha float32
															switch {
															case phase < drawDur:
																t := phase / drawDur
																progress = t * t * (3 - 2*t)
																alpha = 1.0
															case phase < holdEnd:
																progress = 1.0
																alpha = 1.0
															default:
																progress = 1.0
																alpha = 1.0 - (phase-holdEnd)/(cycle-holdEnd)
															}
															drawPatternAnimated(p, r, pat, progress, alpha)
														}
													}).OnPointer(func(ev ui.PointerEvent) {
														switch ev.Kind {
														case ui.PointerPress:
															if ev.Button == 0 || ev.Button == 1 {
																padDrawing = true
																stroke = []gesture.Point{{X: float64(ev.X), Y: float64(ev.Y)}}
																padEl.Repaint()
															}
														case ui.PointerMove:
															if padDrawing {
																stroke = append(stroke, gesture.Point{X: float64(ev.X), Y: float64(ev.Y)})
																padEl.Repaint()
															}
														case ui.PointerRelease:
															if padDrawing {
																padDrawing = false
																stroke = append(stroke, gesture.Point{X: float64(ev.X), Y: float64(ev.Y)})
																pat := gesture.Recognize(stroke)
																stroke = nil
																if len(pat) > 0 {
																	if conflict, ok := gesture.FindRuleConflict(rulesSig.Peek(), selectedID.Peek(), scopeBundleSig.Peek(), gesture.TriggerStroke, pat); ok {
																		conflictSig.Set("注意：与「" + conflict.Name + "」的手势重复")
																	} else {
																		conflictSig.Set("")
																	}
																	animStart = time.Now()
																	rulePatternSig.Set(pat)
																}
																padEl.Repaint()
															}
														case ui.PointerCancel:
															padDrawing = false
															stroke = nil
															padEl.Repaint()
														}
													})

													ui.Effect(func() {
														rulePatternSig.Get()
														animStart = time.Now()
														padEl.Repaint()
													})
												},
												func() {
													ui.Column().Style(
														s.Width(s.Fill),
														s.Grow(1),
														s.MinHeight(120),
														s.Radius(8),
														s.Background(s.Palette.Background),
														s.BorderWidth(1),
														s.BorderColor(s.Palette.BorderStrong),
														s.Align(s.Center),
														s.Justify(s.Center),
														s.Gap(6),
													).Children(func() {
														ui.Text(func() string {
															if ruleTriggerIdxSig.Get() == 1 {
																return "⇅↑  按住右键 + 向上滚动滚轮"
															}
															return "⇅↓  按住右键 + 向下滚动滚轮"
														}).Style(s.FontSize(14), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Accent))
														ui.Text("无需移动鼠标，适合单手快速切换标签页或调节音量").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
													})
												},
											)

											ui.Show(func() bool { return conflictSig.Get() != "" }, func() {
												ui.Text(conflictSig).Style(s.FontSize(12), s.TextColor(s.Palette.Warning))
											})
										})

										// Action type segmented + target editor
										ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(8)).Children(func() {
											ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
												ui.Text("触发动作").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
												ui.Segmented(ruleActionIdxSig, "键盘快捷键", "系统动作", "打开应用 / 网址 / 命令").Label("动作类型")
											})

											ui.Dynamic(func() {
												switch ruleActionIdxSig.Get() {
												case 0:
													ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
														ui.Text("快捷键").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
														shortcutRecorderField(ruleShortcutSig)
													})
												case 1:
													ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
														ui.Text("系统动作").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
														ui.Select(ruleSystemActionLabelSig, gesture.SystemActionLabels()).Label("系统动作").Style(s.Grow(1))
													})
												default:
													ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
														ui.Text("目标").Style(s.Width(64), s.NoShrink(true), s.FontSize(13), s.TextColor(s.Palette.TextMuted))
														ui.TextInput(ruleCommandSig).Placeholder("例如：https://... 或 /Applications/Safari.app 或 shell 命令").Style(s.Grow(1))
													})
												}
											})
										})
									},
									func() {
										ui.Column().Style(s.Width(s.Fill), s.Grow(1), s.Align(s.Center), s.Justify(s.Center)).Children(func() {
											ui.Text("请在左侧选择一个手势，或点击「+ 新增手势」").Style(s.TextColor(s.Palette.TextMuted))
										})
									},
								)

								ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Justify(s.End)).Children(func() {
									ui.Button(func() string {
										if confirmReset.Get() {
											return "再次点击确认恢复"
										}
										return "恢复默认手势"
									}).OnClick(func() {
										if !confirmReset.Peek() {
											confirmReset.Set(true)
											resetTimerGen++
											gen := resetTimerGen
											time.AfterFunc(3*time.Second, func() {
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														if resetTimerGen == gen {
															confirmReset.Set(false)
														}
													})
												}
											})
											return
										}
										resetTimerGen++
										confirmReset.Set(false)
										defs := gesture.DefaultRules()
										rulesSig.Set(defs)
										scopeBundleSig.Set("")
										scopeLabelSig.Set("全局手势")
										nextID := ""
										if len(defs) > 0 {
											nextID = defs[0].ID
										}
										selectedID.Set(nextID)
										loadRuleToEditor(nextID)
										persistConfig()
									})
								})
							})
						})
					},

					// Tab 1: Mouse & Scroll Wheel
					func() {
						initBtnMasterEffect := true
						ui.Effect(func() {
							buttonsEnabledSig.Get()
							reverseScrollSig.Get()
							scrollSpeedIdxSig.Get()
							if initBtnMasterEffect {
								initBtnMasterEffect = false
								return
							}
							if syncingGeneral {
								return
							}
							persistConfig()
						})

						ui.ScrollView().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0)).Children(func() {
							ui.Column().Style(s.Width(s.Fill), s.Gap(12)).Children(func() {
								// Scroll wheel settings card
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(14),
									s.Gap(10),
								).Children(func() {
									ui.Text("鼠标滚轮").Style(s.FontSize(13), s.FontWeight(s.Semibold))

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Column().Style(s.Gap(2)).Children(func() {
											ui.Text("反转鼠标滚轮方向").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("仅对外接鼠标滚轮生效，不影响触控板自然滚动").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(reverseScrollSig, "").Label("反转鼠标滚轮方向")
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("滚轮速度").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Segmented(scrollSpeedIdxSig, "0.5×", "1.0×", "1.5×", "2.0×", "3.0×").Label("滚轮速度")
									})
								})

								// Top status & permission card
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(14),
									s.Gap(10),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("启用鼠标按键自定义").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Switch(buttonsEnabledSig, "").Label("启用鼠标按键自定义")
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
										ui.Text(func() string {
											return "罗技 HID++ 状态：" + logiStatusSig.Get()
										}).Style(s.Grow(1), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
										ui.Button("刷新").OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											go func() {
												a.gestureSvc.ReconnectLogiDevices()
												time.Sleep(250 * time.Millisecond)
												status := a.gestureSvc.LogiDeviceStatus()
												trusted := a.gestureSvc.IsInputMonitoringTrusted()
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														logiStatusSig.Set(status)
														inputTrustedSig.Set(trusted)
													})
												}
											}()
										})
									})

									ui.Show(func() bool {
										if inputTrustedSig.Get() && !strings.Contains(logiStatusSig.Get(), "需输入监控权限") {
											return false
										}
										r, ok := gesture.FindButtonRule(buttonsSig.Get(), gesture.ButtonLogiModeShift)
										return ok && r.Enabled
									}, func() {
										ui.Row().Style(
											s.Width(s.Fill),
											s.Align(s.Center),
											s.Gap(12),
											s.Padding(10, 12),
											s.Radius(8),
											s.Background(s.RGBA(245, 158, 11, 0.14)),
											s.BorderWidth(1),
											s.BorderColor(s.Palette.Warning),
										).Children(func() {
											ui.Column().Style(s.Grow(1), s.Gap(2)).Children(func() {
												ui.Text("罗技模式切换键需要「输入监控」权限").Style(
													s.FontSize(12),
													s.FontWeight(s.Semibold),
													s.TextColor(s.Palette.Text),
												)
												ui.Text("授权后无需重启；若同时运行了 Logi Options+，请先退出以免冲突。").Style(
													s.FontSize(11),
													s.TextColor(s.Palette.TextMuted),
												)
											})
											ui.PrimaryButton("开启输入监控权限").OnClick(func() {
												if a.gestureSvc != nil {
													a.gestureSvc.RequestInputMonitoring()
													_ = a.gestureSvc.OpenInputMonitoringSettings()
												}
											})
										})
									})
								})

								// 4 customizable button cards
								for _, ed := range buttonEditors {
									ed := ed
									initEdEffect := true
									ui.Effect(func() {
										en := ed.enabled.Get()
										actIdx := ed.actionIdx.Get()
										sc := ed.shortcut.Get()
										sysLabel := ed.sysLabel.Get()
										cmd := ed.command.Get()
										if initEdEffect {
											initEdEffect = false
											return
										}
										if syncingButtons {
											return
										}
										list := cloneButtonRules(buttonsSig.Peek())
										updated := false
										for i := range list {
											if list[i].Button == ed.id {
												list[i].Enabled = en
												switch actIdx {
												case 1:
													list[i].Action = gesture.ActionSystem
												case 2:
													list[i].Action = gesture.ActionCommand
												default:
													list[i].Action = gesture.ActionShortcut
												}
												list[i].Shortcut = sc
												list[i].SystemAction = gesture.ParseSystemActionLabel(sysLabel)
												list[i].Command = cmd
												updated = true
												break
											}
										}
										if !updated {
											act := gesture.ActionShortcut
											switch actIdx {
											case 1:
												act = gesture.ActionSystem
											case 2:
												act = gesture.ActionCommand
											}
											list = append(list, gesture.ButtonRule{
												Button:       ed.id,
												Name:         ed.title,
												Enabled:      en,
												Action:       act,
												Shortcut:     sc,
												SystemAction: gesture.ParseSystemActionLabel(sysLabel),
												Command:      cmd,
											})
										}
										buttonsSig.Set(list)
										persistConfig()
									})

									ui.Column().Style(
										s.Width(s.Fill),
										s.Background(s.Palette.Surface),
										s.BorderWidth(1),
										s.BorderColor(s.Palette.Border),
										s.Radius(10),
										s.Padding(12, 14),
										s.Gap(10),
									).Children(func() {
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
											ui.Column().Style(s.Grow(1), s.Gap(2)).Children(func() {
												ui.Text(ed.title).Style(s.FontSize(13), s.FontWeight(s.Semibold))
												ui.Text(ed.subtitle).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
											})
											ui.Switch(ed.enabled, "").Label(ed.title)
										})

										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
											ui.Text("触发动作").Style(s.Width(64), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
											ui.Segmented(ed.actionIdx, "键盘快捷键", "系统动作", "打开应用 / 网址 / 命令").Label(ed.title + "动作类型")
										})

										ui.Dynamic(func() {
											switch ed.actionIdx.Get() {
											case 0:
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
													ui.Text("快捷键").Style(s.Width(64), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
													shortcutRecorderField(ed.shortcut)
												})
											case 1:
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
													ui.Text("系统动作").Style(s.Width(64), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
													ui.Select(ed.sysLabel, gesture.SystemActionLabels()).Label(ed.title + "系统动作").Style(s.Grow(1))
												})
											default:
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
													ui.Text("目标").Style(s.Width(64), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
													ui.TextInput(ed.command).Placeholder("例如：https://... 或 /Applications/Safari.app 或 shell 命令").Style(s.Grow(1))
												})
											}
										})
									})
								}

								// Bottom reset button
								ui.Row().Style(s.Width(s.Fill), s.Justify(s.End)).Children(func() {
									ui.Button("恢复默认按键").OnClick(func() {
										defs := gesture.DefaultButtonRules()
										buttonsSig.Set(defs)
										loadButtonsToSignals(defs)
										persistConfig()
									})
								})
							})
						})
					},

					// Tab 2: General & Exclusions
					func() {
						ui.Column().Style(
							s.Width(s.Fill),
							s.Height(s.Fill),
							s.Grow(1),
							s.MinHeight(0),
							s.Gap(10),
						).Children(func() {
							// Software update card
							ui.Column().Style(
								s.Width(s.Fill),
								s.NoShrink(true),
								s.Background(s.Palette.Surface),
								s.BorderWidth(1),
								s.BorderColor(s.Palette.Border),
								s.Radius(10),
								s.Padding(12, 14),
								s.Gap(8),
							).Children(func() {
								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(10)).Children(func() {
										ui.Text("软件更新").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text("当前版本：v"+appVersion).Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Switch(autoCheckUpdateSig, "").Label("启动时自动检查更新")
										ui.Text("启动时自动检查更新").Style(s.FontSize(13))
									})
								})

								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
									ui.Text(func() string {
										if st := updateStatusSig.Get(); st != "" {
											return st
										}
										return "点击「检查更新」获取最新版本"
									}).Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.Width(0), s.Grow(1), s.MaxLines(2))

									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										ui.Button("检查更新").Disabled(func() bool {
											return updateCheckingSig.Get() || updateInstallingSig.Get()
										}).OnClick(func() {
											a.startUpdateCheck()
										})
										ui.Show(func() bool {
											rel := updateReleaseSig.Get()
											return rel != nil && rel.HTMLURL != ""
										}, func() {
											ui.Button("查看发布页").OnClick(func() {
												if rel := updateReleaseSig.Peek(); rel != nil && rel.HTMLURL != "" {
													_ = exec.Command("open", rel.HTMLURL).Start()
												}
											})
										})
										ui.Show(func() bool {
											return updateReleaseSig.Get() != nil
										}, func() {
											ui.PrimaryButton("立即更新并重启").Disabled(func() bool {
												return updateInstallingSig.Get() || updateCheckingSig.Get()
											}).OnClick(func() {
												a.startUpdateInstall()
											})
										})
									})
								})

								ui.Show(func() bool {
									rel := updateReleaseSig.Get()
									return rel != nil && strings.TrimSpace(rel.Body) != ""
								}, func() {
									ui.ScrollView().Style(
										s.Width(s.Fill),
										s.MaxHeight(68),
										s.Background(s.Palette.Background),
										s.BorderWidth(1),
										s.BorderColor(s.Palette.Border),
										s.Radius(6),
										s.Padding(8, 10),
									).Children(func() {
										ui.Text(func() string {
											if rel := updateReleaseSig.Get(); rel != nil {
												return strings.TrimSpace(rel.Body)
											}
											return ""
										}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})
								})
							})

							// Compact general settings card
							ui.Column().Style(
								s.Width(s.Fill),
								s.NoShrink(true),
								s.Background(s.Palette.Surface),
								s.BorderWidth(1),
								s.BorderColor(s.Palette.Border),
								s.Radius(10),
								s.Padding(12, 14),
								s.Gap(8),
							).Children(func() {
								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Switch(enabledSig, "").Label("启用右键手势")
										ui.Text("启用右键手势").Style(s.FontSize(13))
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Switch(showTrailSig, "").Label("显示轨迹线")
										ui.Text("显示轨迹线").Style(s.FontSize(13))
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Switch(showHUDSig, "").Label("屏幕中央提示")
										ui.Text("屏幕中央提示").Style(s.FontSize(13))
									})
								})

								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
									ui.Text("触发距离阈值").Style(s.Width(100), s.NoShrink(true), s.FontSize(13))
									ui.Slider(thresholdSig, 6, 36).Label("触发距离阈值").Style(s.Grow(1))
									ui.Textf("%.0f pt", thresholdSig).Style(s.Width(54), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
								})

								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
									ui.Text("静止自动取消").Style(s.Width(100), s.NoShrink(true), s.FontSize(13))
									ui.Slider(idleCancelMsSig, 0, 2500).Label("静止自动取消").Style(s.Grow(1))
									ui.Text(func() string {
										ms := int(math.Round(idleCancelMsSig.Get()))
										if ms < 300 {
											return "关闭"
										}
										return fmt.Sprintf("%.1f s", float64(ms)/1000.0)
									}).Style(s.Width(54), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
								})

								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
									ui.Text("轨迹线粗细").Style(s.Width(100), s.NoShrink(true), s.FontSize(13))
									ui.Slider(trailWidthSig, 2, 8).Label("轨迹线粗细").Style(s.Grow(1))
									ui.Textf("%.1f pt", trailWidthSig).Style(s.Width(54), s.NoShrink(true), s.FontSize(12), s.TextColor(s.Palette.TextMuted))
								})

								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("轨迹颜色").Style(s.Width(100), s.NoShrink(true), s.FontSize(13))
										ui.Row().Style(s.Gap(8)).Children(func() {
											for _, hex := range presetTrailColors {
												cHex := hex
												ui.Box().Style(
													s.Width(20),
													s.Height(20),
													s.Radius(10),
													s.Background(s.Hex(cHex)),
													s.BorderWidth(2),
													s.BorderColor(s.Palette.Border),
													s.Cursor(s.CursorPointer),
													s.When(func() bool { return strings.EqualFold(trailColorSig.Get(), cHex) },
														s.BorderColor(s.Palette.Text),
													),
												).OnClick(func() {
													trailColorSig.Set(cHex)
												})
											}
										})
									})

									ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Show(func() bool { return ioStatusSig.Get() != "" }, func() {
											ui.Text(ioStatusSig).Style(s.FontSize(11), s.TextColor(s.Palette.Accent))
										})
										ui.Button("导出配置…").OnClick(func() {
											cur := gesture.Config{
												ConfigVersion: cfg.ConfigVersion,
												Enabled:       enabledSig.Peek(),
												Threshold:     thresholdSig.Peek(),
												IdleCancelMs:  int(math.Round(idleCancelMsSig.Peek())),
												ShowTrail:     showTrailSig.Peek(),
												ShowHUD:       showHUDSig.Peek(),
												TrailColor:    trailColorSig.Peek(),
												TrailWidth:    trailWidthSig.Peek(),
												Rules:         cloneRules(rulesSig.Peek()),
												Excluded:      cloneExcluded(excludedSig.Peek()),
											}
											data, err := gesture.ExportConfigJSON(cur)
											if err != nil {
												ioStatusSig.Set("导出失败")
												return
											}
											go func() {
												path, err := mygo.Dialog.Save(mygo.SaveDialogOptions{
													Parent:      win,
													Title:       "导出手势配置",
													DefaultPath: "tack-gestures.json",
													Filters:     []mygo.FileFilter{{Name: "JSON", Extensions: []string{"json"}}},
												})
												if err != nil || path == "" {
													return
												}
												werr := os.WriteFile(path, data, 0o644)
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														if werr != nil {
															ioStatusSig.Set("导出失败")
														} else {
															ioStatusSig.Set("已导出")
														}
													})
												}
											}()
										})
										ui.Button("导入配置…").OnClick(func() {
											go func() {
												paths, err := mygo.Dialog.Open(mygo.OpenDialogOptions{
													Parent:  win,
													Title:   "导入手势配置",
													Filters: []mygo.FileFilter{{Name: "JSON", Extensions: []string{"json"}}},
												})
												if err != nil || len(paths) == 0 {
													return
												}
												raw, rerr := os.ReadFile(paths[0])
												if rerr != nil {
													if w := a.settingsWin; w != nil {
														w.Update(func() { ioStatusSig.Set("读取失败") })
													}
													return
												}
												imported, ierr := gesture.ImportConfigJSON(raw)
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														if ierr != nil {
															ioStatusSig.Set("格式无效")
															return
														}
														applyLoadedConfig(imported)
														a.applyGestureConfigWithSource(imported, true)
														ioStatusSig.Set("已导入")
													})
												}
											}()
										})
									})
								})
							})

							// Bottom equal-height scrollable split: Excluded apps & Running apps
							ui.Row().Style(
								s.Width(s.Fill),
								s.Grow(1),
								s.MinHeight(0),
								s.Align(s.Stretch),
								s.Gap(12),
							).Children(func() {
								// Excluded apps
								ui.Column().Style(
									s.Width(0),
									s.Grow(1),
									s.Height(s.Fill),
									s.MinHeight(0),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Height(28), s.NoShrink(true), s.Align(s.Center)).Children(func() {
										ui.Text("已排除的应用").Style(s.FontSize(13), s.FontWeight(s.Semibold))
									})
									ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0)).Children(func() {
										ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
											ui.Show(func() bool { return len(excludedSig.Get()) == 0 }, func() {
												ui.Text("暂无排除的应用（也可在菜单栏一键禁用当前应用）").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
											})
											ui.For(excludedSig, func(e gesture.ExcludedApp) string { return e.BundleID }, func(e gesture.ExcludedApp) {
												bid := e.BundleID
												label := e.Name
												if label == "" {
													label = bid
												}
												bmp := getAppIcon(bid)
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8), s.Padding(4, 0)).Children(func() {
													if bmp != nil {
														ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true), s.Radius(4))
													}
													ui.Column().Style(s.Width(0), s.Grow(1)).Children(func() {
														ui.Text(label).Style(s.FontSize(13), s.MaxLines(1))
														ui.Text(bid).Style(s.FontSize(11), s.MaxLines(1), s.TextColor(s.Palette.TextMuted))
													})
													ui.Button("移除").Style(s.NoShrink(true)).OnClick(func() {
														cur := excludedSig.Peek()
														next := make([]gesture.ExcludedApp, 0, len(cur))
														for _, item := range cur {
															if item.BundleID != bid {
																next = append(next, item)
															}
														}
														excludedSig.Set(next)
													})
												})
											})
										})
									})
								})

								// Running apps
								ui.Column().Style(
									s.Width(0),
									s.Grow(1),
									s.Height(s.Fill),
									s.MinHeight(0),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Height(28), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("正在运行的应用").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Button("刷新").OnClick(func() {
											if a.gestureSvc != nil {
												runningSig.Set(a.gestureSvc.RunningApps())
											}
										})
									})
									ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0)).Children(func() {
										ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
											ui.For(runningSig, func(appInfo gesturemod.AppInfo) string { return appInfo.BundleID }, func(appInfo gesturemod.AppInfo) {
												bid := appInfo.BundleID
												name := appInfo.Name
												if name == "" {
													name = bid
												}
												bmp := getAppIcon(bid)
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8), s.Padding(4, 0)).Children(func() {
													if bmp != nil {
														ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true), s.Radius(4))
													}
													ui.Column().Style(s.Width(0), s.Grow(1)).Children(func() {
														ui.Text(name).Style(s.FontSize(13), s.MaxLines(1))
														ui.Text(bid).Style(s.FontSize(11), s.MaxLines(1), s.TextColor(s.Palette.TextMuted))
													})
													ui.Button("添加").Style(s.NoShrink(true)).Disabled(func() bool {
														for _, ex := range excludedSig.Get() {
															if ex.BundleID == bid {
																return true
															}
														}
														return false
													}).OnClick(func() {
														cur := excludedSig.Peek()
														for _, ex := range cur {
															if ex.BundleID == bid {
																return
															}
														}
														next := append(cloneExcluded(cur), gesture.ExcludedApp{
															BundleID: bid,
															Name:     name,
														})
														excludedSig.Set(next)
													})
												})
											})
										})
									})
								})
							})
						})
					},
				).Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0))
			})
		}),
	}
	win = mygo.NewWindow(opts)

	win.OnClose(func(*mygo.CloseEvent) {
		stopAnimOnce.Do(func() { close(stopAnim) })
		a.mu.Lock()
		a.settingsWin = nil
		a.settingsTrusted = nil
		a.settingsInputTrusted = nil
		a.settingsLogiStatus = nil
		a.settingsTabSig = nil
		a.settingsSync = nil
		a.settingsUpdateSync = nil
		a.mu.Unlock()
	})

	go func() {
		ticker := time.NewTicker(16 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-stopAnim:
				return
			case <-ticker.C:
				win.Update(func() {
					if tabSig.Peek() == 0 && !padDrawing && ruleTriggerIdxSig.Peek() == 0 && len(rulePatternSig.Peek()) > 0 {
						padEl.Repaint()
					}
				})
			}
		}
	}()

	a.mu.Lock()
	a.settingsWin = win
	a.mu.Unlock()
	win.Show()
	win.Focus()
	if triggerUpdateCheck {
		a.startUpdateCheck()
	}
}
