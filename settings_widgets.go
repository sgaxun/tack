package main

import (
	"fmt"
	"math"
	"reflect"
	"strings"
	"sync/atomic"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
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

func gesturePreviewArea(content func()) {
	// Keep the hint, recording area and optional conflict message together.
	ui.Column().Style(s.Width(s.Fill), s.Grow(1), s.NoShrink(true), s.Gap(6)).Children(content)
}

func gestureRuleEditor(content func()) {
	editor := ui.ScrollView().Style(
		s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0),
	)
	size := editor.Size()
	// Ease the spacing back to normal as the editor grows from 330 to 410 pt.
	space := func() float32 { return min(1, max(0, (size.Get().Height-330)/80)) }
	editor.Children(func() {
		// Scroll views measure content at its natural height. Give the pad
		// the spare space, but let the form scroll once it reaches its minimum.
		ui.Column().Style(
			s.Width(s.Fill), s.MinHeight(func() float32 { return max(0, size.Get().Height) }),
			s.Padding(func() s.Edges { return s.Pad(10+6*space(), 16) }),
			s.Gap(func() float32 { return 6 + 4*space() }),
		).Children(content)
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

func drawPatternAnimated(p *ui.Painter, r ui.Rect, pattern []gesture.Dir, progress float32, alpha float32, trailCol s.Color, strokeW float32) {
	if strokeW < 1.5 {
		strokeW = 1.5
	} else if strokeW > 10 {
		strokeW = 10
	}
	pts := gesture.PatternPolyline(pattern)
	if len(pts) < 2 {
		return
	}
	pad := min(float32(26), max(r.H/6, strokeW*2.2))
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
	p.StrokePath(&basePath, 3.5, s.Palette.Border)
	var ghostStart ui.Path
	ghostStart.Circle(px[0], py[0], 5.5)
	p.StrokePath(&ghostStart, 1.5, s.Palette.BorderStrong)

	if progress <= 0.001 || alpha <= 0.01 || totalLen <= 0 {
		return
	}
	if progress > 1 {
		progress = 1
	}

	activeCol := colorWithAlpha(p, trailCol, alpha)
	var activePath ui.Path
	for i := range pts {
		if i == 0 {
			activePath.MoveTo(px[i], py[i])
		} else {
			activePath.LineTo(px[i], py[i])
		}
	}
	p.StrokePath(activePath.Trim(0, progress), strokeW, activeCol)

	dotR := max(float32(3.5), strokeW*1.15)
	var startDot ui.Path
	startDot.Circle(px[0], py[0], dotR)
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
	halo.Circle(hx, hy, max(float32(8.0), strokeW*2.2))
	p.FillPath(&halo, colorWithAlpha(p, trailCol, alpha*0.28))

	var tip ui.Path
	tip.Circle(hx, hy, dotR)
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

func switcherHotkeyWarning(accel string) string {
	key, cmd, opt, ctrl, shift, ok := gesture.ParseAccelerator(accel)
	if !ok {
		return ""
	}
	switch {
	case cmd && !opt && !ctrl && !shift && key == "tab":
		return "提示：⌘⇥ 在 Tack 运行期间将自动接管 macOS 原生应用切换器；若同时使用其他窗口切换或启动器工具请避免重复占用"
	case cmd && !opt && !ctrl && !shift && key == "space":
		return "注意：⌘Space 通常为 macOS 聚焦搜索或输入法切换快捷键，设置后将被 Tack 全局拦截"
	case ctrl && !cmd && !opt && !shift && key == "space":
		return "注意：⌃Space 通常为 macOS 输入法切换快捷键，设置后将被 Tack 全局拦截"
	case cmd && !opt && !ctrl && !shift && (key == "q" || key == "w" || key == "h" || key == "m" || key == "c" || key == "v" || key == "z"):
		return "注意：该快捷键为常用系统/编辑快捷键，设置后将在全局被 Tack 拦截"
	case ctrl && !cmd && !opt && !shift && (key == "up" || key == "down" || key == "left" || key == "right"):
		return "注意：该快捷键为 macOS 调度中心/桌面切换快捷键，设置后将被 Tack 全局拦截"
	default:
		return ""
	}
}

var (
	setHoldComboPausedHook func(bool)
	holdComboPauseCount    atomic.Int32
)

func acquireHoldComboPause() {
	if holdComboPauseCount.Add(1) == 1 && setHoldComboPausedHook != nil {
		setHoldComboPausedHook(true)
	}
}

func releaseHoldComboPause() {
	for {
		cur := holdComboPauseCount.Load()
		if cur <= 0 {
			return
		}
		if holdComboPauseCount.CompareAndSwap(cur, cur-1) {
			if cur-1 == 0 && setHoldComboPausedHook != nil {
				setHoldComboPausedHook(false)
			}
			return
		}
	}
}

func resetHoldComboPause() {
	holdComboPauseCount.Store(0)
	if setHoldComboPausedHook != nil {
		setHoldComboPausedHook(false)
	}
}

func shortcutRecordingState() *ui.Signal[bool] {
	recording := ui.NewSignal(false)
	ui.Effect(func() {
		if recording.Get() {
			acquireHoldComboPause()
			ui.OnCleanup(releaseHoldComboPause)
		}
	})
	return recording
}

func shortcutRecorderField(accelSig *ui.Signal[string]) ui.Element {
	return shortcutRecorderFieldDisabled(accelSig, nil)
}

func shortcutRecorderFieldDisabled(accelSig *ui.Signal[string], disabledFn func() bool) ui.Element {
	recording := shortcutRecordingState()
	isDisabled := func() bool {
		return disabledFn != nil && disabledFn()
	}
	var field ui.Element
	row := ui.Row().Ref(&field).Focusable().OnFocusLeave(func() { recording.Set(false) }).Style(
		s.Grow(1),
		s.MinWidth(140),
		s.Height(30),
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
	)
	if disabledFn != nil {
		row.Disabled(isDisabled)
	}
	return row.OnClick(func() {
		if isDisabled() {
			return
		}
		recording.Set(true)
		field.Focus()
	}).OnKey(func(ev ui.KeyEvent) bool {
		if isDisabled() {
			return false
		}
		if !recording.Peek() {
			if ev.Key == ui.KeyEnter || ev.Key == ui.KeySpace {
				recording.Set(true)
				return true
			}
			return false
		}
		if ev.Key == ui.KeyTab && ev.Mods&(ui.Super|ui.Ctrl|ui.Alt|ui.Shift) == 0 {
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
			s.FontSize(12.5),
			s.TextColor(s.Palette.Text),
			s.When(func() bool { return recording.Get() }, s.TextColor(s.Palette.Accent)),
			s.When(func() bool { return !recording.Get() && strings.TrimSpace(accelSig.Get()) == "" }, s.TextColor(s.Palette.TextMuted)),
		)

		ui.Show(func() bool { return !isDisabled() && (strings.TrimSpace(accelSig.Get()) != "" || recording.Get()) }, func() {
			ui.Box().Label("清除").Style(
				s.Width(18),
				s.Height(18),
				s.Radius(9),
				s.Align(s.Center),
				s.Justify(s.Center),
				s.Cursor(s.CursorPointer),
				s.Hover(s.Background(s.Palette.SurfaceHover)),
			).OnClick(func() {
				if isDisabled() {
					return
				}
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

func singleKeyName(k ui.Key) string {
	if name := acceleratorKeyName(k); name != "" {
		return name
	}
	return ""
}

func comboKeyName(k ui.Key) string {
	if name := acceleratorKeyName(k); name != "" {
		return name
	}
	switch k {
	case ui.KeyBackspace:
		return "Backspace"
	case ui.KeyDelete:
		return "Delete"
	case ui.KeyEscape:
		return "Escape"
	default:
		return ""
	}
}

func formatComboShortcutFromKeyEvent(ev ui.KeyEvent) (string, bool) {
	key := comboKeyName(ev.Key)
	if key == "" {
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

func comboShortcutRecorderField(accelSig *ui.Signal[string]) ui.Element {
	recording := shortcutRecordingState()
	var field ui.Element
	return ui.Row().Ref(&field).Focusable().OnFocusLeave(func() { recording.Set(false) }).Style(
		s.Width(s.Fill),
		s.Height(30),
		s.Padding(0, 10),
		s.Radius(6),
		s.Align(s.Center),
		s.Justify(s.SpaceBetween),
		s.Gap(6),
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
		if accel, ok := formatComboShortcutFromKeyEvent(ev); ok {
			accelSig.Set(accel)
			recording.Set(false)
			return true
		}
		return true
	}).Children(func() {
		ui.Text(func() string {
			if recording.Get() {
				return "请按下按键或快捷键…"
			}
			cur := strings.TrimSpace(accelSig.Get())
			if cur == "" {
				return "点击录制任意按键或快捷键"
			}
			return gesture.FormatShortcut(cur)
		}).Style(
			s.Width(0),
			s.Grow(1),
			s.FontSize(12.5),
			s.MaxLines(1),
			s.TextColor(s.Palette.Text),
			s.When(func() bool { return recording.Get() }, s.TextColor(s.Palette.Accent)),
			s.When(func() bool { return !recording.Get() && strings.TrimSpace(accelSig.Get()) == "" }, s.TextColor(s.Palette.TextMuted)),
		)

		ui.Show(func() bool { return strings.TrimSpace(accelSig.Get()) != "" || recording.Get() }, func() {
			ui.Box().Style(
				s.Width(18),
				s.Height(18),
				s.Radius(9),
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

func formatSingleKeyDisplay(key string) string {
	switch key {
	case "Space":
		return "Space (空格)"
	case "Return":
		return "Return (回车)"
	case "CapsLock":
		return "Caps Lock"
	default:
		return key
	}
}

func singleKeyRecorderField(keySig *ui.Signal[string], placeholder string) ui.Element {
	recording := shortcutRecordingState()
	var field ui.Element
	return ui.Row().Ref(&field).Focusable().OnFocusLeave(func() { recording.Set(false) }).Style(
		s.Width(s.Fill),
		s.Height(30),
		s.Padding(0, 10),
		s.Radius(6),
		s.Align(s.Center),
		s.Justify(s.SpaceBetween),
		s.Gap(6),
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
		if ev.Key == ui.KeyEscape {
			recording.Set(false)
			return true
		}
		if name := singleKeyName(ev.Key); name != "" {
			keySig.Set(name)
			recording.Set(false)
			return true
		}
		return true
	}).Children(func() {
		ui.Text(func() string {
			if recording.Get() {
				return "请按下按键…"
			}
			cur := strings.TrimSpace(keySig.Get())
			if cur == "" {
				return placeholder
			}
			return formatSingleKeyDisplay(cur)
		}).Style(
			s.Width(0),
			s.Grow(1),
			s.FontSize(12.5),
			s.MaxLines(1),
			s.TextColor(s.Palette.Text),
			s.When(func() bool { return recording.Get() }, s.TextColor(s.Palette.Accent)),
			s.When(func() bool { return !recording.Get() && strings.TrimSpace(keySig.Get()) == "" }, s.TextColor(s.Palette.TextMuted)),
		)

		ui.Show(func() bool { return strings.TrimSpace(keySig.Get()) != "" || recording.Get() }, func() {
			ui.Box().Style(
				s.Width(18),
				s.Height(18),
				s.Radius(9),
				s.Align(s.Center),
				s.Justify(s.Center),
				s.Cursor(s.CursorPointer),
				s.Hover(s.Background(s.Palette.SurfaceHover)),
			).OnClick(func() {
				if recording.Peek() {
					recording.Set(false)
					return
				}
				keySig.Set("")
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
