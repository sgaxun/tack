package main

import (
	"context"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/battery"
	"tack/internal/ble"
	"tack/internal/display"
	"tack/internal/gesture"
	"tack/internal/keymap"
	"tack/internal/tis"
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

// openSettings opens (or focuses) the Tack gesture settings window on the main thread.
func (a *app) openSettings() {
	a.openSettingsTab(0, false)
}

func (a *app) openSettingsForUpdate() {
	a.openSettingsTab(8, true)
}

func (a *app) openSettingsTab(initialTab int, triggerUpdateCheck bool) {
	go a.pollGestureState()
	a.mu.Lock()
	existingWin := a.settingsWin
	existingTabSig := a.settingsTabSig
	a.mu.Unlock()
	if existingWin != nil {
		if triggerUpdateCheck || initialTab == 11 {
			existingWin.Update(func() {
				if existingTabSig != nil {
					existingTabSig.Set(initialTab)
				}
			})
		}
		if triggerUpdateCheck {
			a.startUpdateCheck()
		}
		mygo.App.SetActivationPolicy(mygo.ActivationPolicyRegular)
		existingWin.Show()
		existingWin.Focus()
		return
	}

	st := a.state()
	cfg := st.cfg.Gesture
	gesture.NormalizeConfig(&cfg)

	setHoldComboPausedHook = func(p bool) {
		if a.gestureSvc != nil {
			a.gestureSvc.SetHoldComboPaused(p)
		}
	}
	resetHoldComboPause()

	trustedInitial := false
	inputTrustedInitial := false
	screenRecInitial := false
	logiStatusInitial := "未检测到罗技 HID++ 鼠标"
	var runningInitial []gesturemod.AppInfo
	var initialLiveMice []gesturemod.MouseDeviceInfo
	if a.gestureSvc != nil {
		trustedInitial = a.gestureSvc.IsTrusted()
		inputTrustedInitial = a.gestureSvc.IsInputMonitoringTrusted()
		screenRecInitial = a.gestureSvc.IsScreenRecordingTrusted()
		if st := a.gestureSvc.LogiDeviceStatus(); st != "" {
			logiStatusInitial = st
		}
		runningInitial = a.gestureSvc.RunningApps()
		initialLiveMice = a.gestureSvc.ConnectedMice()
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

	badgeCache := make(map[string]*ui.Bitmap)
	getSymbolBadge := func(symbol, bgHex string) *ui.Bitmap {
		key := symbol + "|" + bgHex
		if bmp, ok := badgeCache[key]; ok {
			return bmp
		}
		if a.gestureSvc == nil {
			return nil
		}
		raw := a.gestureSvc.SFSymbolBadgePNG(symbol, bgHex)
		if len(raw) == 0 {
			badgeCache[key] = nil
			return nil
		}
		bmp, err := ui.DecodeBitmap(raw)
		if err != nil {
			badgeCache[key] = nil
			return nil
		}
		badgeCache[key] = bmp
		return bmp
	}

	hairline := func() {
		ui.Box().Style(s.Width(s.Fill), s.Height(1), s.NoShrink(true), s.Background(s.Palette.Border))
	}

	trustedSig := ui.NewSignal(trustedInitial)
	a.settingsTrusted = trustedSig
	inputTrustedSig := ui.NewSignal(inputTrustedInitial)
	a.settingsInputTrusted = inputTrustedSig
	logiStatusSig := ui.NewSignal(logiStatusInitial)
	a.settingsLogiStatus = logiStatusSig
	mouseLiveDevsSig := ui.NewSignalFunc(initialLiveMice, deepEqual)
	a.settingsMouseDevices = mouseLiveDevsSig
	mouseConflictAppsSig := ui.NewSignalFunc([]string(nil), deepEqual)
	go func() {
		conflicts := detectConflictingMouseApps()
		if w := a.settingsWin; w != nil {
			w.Update(func() {
				mouseConflictAppsSig.Set(conflicts)
			})
		}
	}()

	tabSig := ui.NewSignal(initialTab)
	a.settingsTabSig = tabSig
	gestureSubTabSig := ui.NewSignal(0)

	inputLockedSig := ui.NewSignal(st.cfg.Locked)
	inputLockedIDSig := ui.NewSignal(st.cfg.LockedID)
	inputCurrentSig := ui.NewSignal(st.current)
	inputSourcesSig := ui.NewSignalFunc(append([]tis.Source(nil), st.sources...), deepEqual)
	loginEnabledSig := ui.NewSignal(a.loginNow())
	menuPage := newMenuBarSettings(st.cfg.MenuBar, a.setMenuBar)
	menuPage.batteryPresent.Set(st.batteryInfo.Present)
	refreshMenuPreview := func() {
		if tabSig.Peek() == 11 {
			menuPage.updatePreview(a.menuBarFrame, a.tray != nil && a.tray.Dark())
		}
	}
	refreshMenuPreview()
	monitorEnabledSig := ui.NewSignal(!st.cfg.SystemMonitorDisabled)

	// Tab 5: Display Management signals & helpers
	var initialDisplays []gesturemod.DisplayInfo
	var initialVisual gesturemod.SystemVisualState
	if a.gestureSvc != nil {
		initialDisplays, _ = a.gestureSvc.GetDisplays()
		initialVisual, _ = a.gestureSvc.GetSystemVisualState()
	}
	var initialDispID uint32
	for _, d := range initialDisplays {
		if d.IsMain {
			initialDispID = d.DisplayID
			break
		}
	}
	if initialDispID == 0 && len(initialDisplays) > 0 {
		initialDispID = initialDisplays[0].DisplayID
	}
	dispCfg := display.NormalizeConfig(st.cfg.Display)
	displaysSig := ui.NewSignalFunc(initialDisplays, deepEqual)
	selectedDispIDSig := ui.NewSignal(initialDispID)
	dispAutoBrightnessSig := ui.NewSignal(initialVisual.AutoBrightness)
	dispSyncExternalSig := ui.NewSignal(dispCfg.SyncExternalBrightness)
	dispKbBacklightOffSig := ui.NewSignal(initialVisual.KeyboardBacklightOff)
	dispKbShortcutSig := ui.NewSignal(dispCfg.KeyboardBacklightShortcut)
	dispAutoDisconnectSig := ui.NewSignal(dispCfg.AutoDisconnectBuiltIn)
	dispPresetsSig := ui.NewSignalFunc(append([]display.Preset(nil), dispCfg.Presets...), deepEqual)
	dispPresetNameSig := ui.NewSignal("")
	dispResLabelSig := ui.NewSignal("")
	dispHzLabelSig := ui.NewSignal("")
	dispBrightnessSig := ui.NewSignal(0.0)
	dispVolumeSig := ui.NewSignal(0.0)
	syncingDisplay := false

	findSelectedDisplay := func(list []gesturemod.DisplayInfo, id uint32) (gesturemod.DisplayInfo, bool) {
		for _, d := range list {
			if d.DisplayID == id {
				return d, true
			}
		}
		if len(list) > 0 {
			return list[0], true
		}
		return gesturemod.DisplayInfo{}, false
	}

	syncSelectedDisplaySignals := func() {
		d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
		if !ok {
			return
		}
		if d.DisplayID != selectedDispIDSig.Peek() {
			selectedDispIDSig.Set(d.DisplayID)
		}
		syncingDisplay = true
		dispResLabelSig.Set(formatDisplayResLabel(d.Width, d.Height, d.HiDPI))
		dispHzLabelSig.Set(formatDisplayHzLabel(d.RefreshHz))
		dispBrightnessSig.Set(d.Brightness * 100)
		dispVolumeSig.Set(d.Volume * 100)
		syncingDisplay = false
	}
	syncSelectedDisplaySignals()

	refreshDisplays := func() {
		if a.gestureSvc == nil {
			return
		}
		if list, err := a.gestureSvc.GetDisplays(); err == nil {
			displaysSig.Set(list)
			syncSelectedDisplaySignals()
		}
		if vs, err := a.gestureSvc.GetSystemVisualState(); err == nil {
			dispAutoBrightnessSig.Set(vs.AutoBrightness)
			dispKbBacklightOffSig.Set(vs.KeyboardBacklightOff)
		}
		dispSyncExternalSig.Set(a.state().cfg.Display.SyncExternalBrightness)
	}

	persistDisplayConfig := func() {
		next := display.NormalizeConfig(display.Config{
			BrightnessKeyMode:         display.BrightnessKeyModeBuiltIn,
			AutoDisconnectBuiltIn:     dispAutoDisconnectSig.Peek(),
			SyncExternalBrightness:    dispSyncExternalSig.Peek(),
			KeyboardBacklightShortcut: dispKbShortcutSig.Peek(),
			DisabledDisplayUUIDs:      a.state().cfg.Display.DisabledDisplayUUIDs,
			Presets:                   append([]display.Preset(nil), dispPresetsSig.Peek()...),
		})
		a.setDisplayConfig(next)
	}

	dispResOptionsMemo := ui.NewMemoFunc(func() []string {
		d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
		if !ok || !d.Enabled {
			return nil
		}
		seen := make(map[string]struct{})
		var opts []string
		for _, m := range d.Modes {
			lbl := formatDisplayResLabel(m.Width, m.Height, m.HiDPI)
			if _, exists := seen[lbl]; !exists {
				seen[lbl] = struct{}{}
				opts = append(opts, lbl)
			}
		}
		return opts
	}, deepEqual)

	dispHzOptionsMemo := ui.NewMemoFunc(func() []string {
		d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
		if !ok || !d.Enabled {
			return nil
		}
		curRes := dispResLabelSig.Get()
		seen := make(map[string]struct{})
		var opts []string
		for _, m := range d.Modes {
			if formatDisplayResLabel(m.Width, m.Height, m.HiDPI) != curRes {
				continue
			}
			lbl := formatDisplayHzLabel(m.RefreshHz)
			if _, exists := seen[lbl]; !exists {
				seen[lbl] = struct{}{}
				opts = append(opts, lbl)
			}
		}
		return opts
	}, deepEqual)

	openingDisplaySettingsSig := ui.NewSignal(false)
	var dispCanvasEl ui.Element

	wallpaperCache := make(map[uint32]*ui.Bitmap)
	getWallpaper := func(displayID uint32) *ui.Bitmap {
		if displayID == 0 || a.gestureSvc == nil {
			return nil
		}
		if bmp, ok := wallpaperCache[displayID]; ok {
			return bmp
		}
		raw := a.gestureSvc.DisplayWallpaperPNG(displayID)
		if len(raw) == 0 {
			wallpaperCache[displayID] = nil
			return nil
		}
		bmp, err := ui.DecodeBitmap(raw)
		if err != nil {
			wallpaperCache[displayID] = nil
			return nil
		}
		wallpaperCache[displayID] = bmp
		return bmp
	}

	// Tab 4: BLE Unlock signals
	bleCfg := ble.NormalizeConfig(st.cfg.BLE)
	var initialBLEStatus gesturemod.BLEStatus
	if a.gestureSvc != nil {
		initialBLEStatus, _ = a.gestureSvc.GetBLEStatus()
	}
	bleEnabledSig := ui.NewSignal(bleCfg.Enabled)
	bleDeviceIDSig := ui.NewSignal(bleCfg.DeviceID)
	bleDeviceNameSig := ui.NewSignal(bleCfg.DeviceName)
	bleLockRSSISig := ui.NewSignal(float64(bleCfg.LockRSSI))
	bleUnlockRSSISig := ui.NewSignal(float64(bleCfg.UnlockRSSI))
	bleMinRSSISig := ui.NewSignal(float64(bleCfg.MinRSSI))
	bleLockDelaySig := ui.NewSignal(float64(bleCfg.LockDelaySeconds))
	bleNoSignalSig := ui.NewSignal(float64(bleCfg.NoSignalTimeoutSeconds))
	bleWakeOnProxSig := ui.NewSignal(bleCfg.WakeOnProximity)
	bleWakeNoUnlockSig := ui.NewSignal(bleCfg.WakeWithoutUnlock)
	blePauseMediaSig := ui.NewSignal(bleCfg.PauseMediaOnLock)
	bleScreensaverSig := ui.NewSignal(bleCfg.UseScreensaverToLock)
	bleTurnOffDisplaySig := ui.NewSignal(bleCfg.TurnOffDisplayOnLock)
	blePassiveModeSig := ui.NewSignal(bleCfg.PassiveMode)
	bleStatusSig := ui.NewSignalFunc(initialBLEStatus, deepEqual)
	bleDevicesSig := ui.NewSignalFunc([]gesturemod.BLEDeviceInfo(nil), deepEqual)
	bleScanningSig := ui.NewSignal(initialBLEStatus.Scanning)
	bleHasPwdSig := ui.NewSignal(initialBLEStatus.HasPassword)
	blePwdInputSig := ui.NewSignal("")
	blePwdMsgSig := ui.NewSignal("")

	var initialBTDevices []gesturemod.BluetoothDeviceBattery
	if a.gestureSvc != nil {
		initialBTDevices, _ = a.gestureSvc.GetBluetoothDevices()
	}
	btShowConnectHUDSig := ui.NewSignal(bleCfg.ShowConnectHUD)
	btShowInCCSig := ui.NewSignal(bleCfg.ShowDevicesInControlCenter)
	btLowBattAlertSig := ui.NewSignal(bleCfg.LowBatteryAlertEnabled)
	btLowBattThresholdSig := ui.NewSignal(bleCfg.LowBatteryThreshold)
	initialLowBattIdx := 1
	switch bleCfg.LowBatteryThreshold {
	case 10:
		initialLowBattIdx = 0
	case 20:
		initialLowBattIdx = 2
	}
	btLowBattIdxSig := ui.NewSignal(initialLowBattIdx)
	btHiddenIDsSig := ui.NewSignalFunc(append([]string(nil), bleCfg.HiddenDeviceIDs...), deepEqual)
	btDevicesSig := ui.NewSignalFunc(initialBTDevices, deepEqual)
	btShowDisconnectedInSettingsSig := ui.NewSignal(false)

	persistBLE := func() {
		next := ble.NormalizeConfig(ble.Config{
			Enabled:                    bleEnabledSig.Peek(),
			DeviceID:                   bleDeviceIDSig.Peek(),
			DeviceName:                 bleDeviceNameSig.Peek(),
			LockRSSI:                   int(math.Round(bleLockRSSISig.Peek())),
			UnlockRSSI:                 int(math.Round(bleUnlockRSSISig.Peek())),
			MinRSSI:                    int(math.Round(bleMinRSSISig.Peek())),
			LockDelaySeconds:           int(math.Round(bleLockDelaySig.Peek())),
			NoSignalTimeoutSeconds:     int(math.Round(bleNoSignalSig.Peek())),
			WakeOnProximity:            bleWakeOnProxSig.Peek(),
			WakeWithoutUnlock:          bleWakeNoUnlockSig.Peek(),
			PauseMediaOnLock:           blePauseMediaSig.Peek(),
			UseScreensaverToLock:       bleScreensaverSig.Peek(),
			TurnOffDisplayOnLock:       bleTurnOffDisplaySig.Peek(),
			PassiveMode:                blePassiveModeSig.Peek(),
			DeviceSettingsInitialized:  true,
			ShowConnectHUD:             btShowConnectHUDSig.Peek(),
			ShowDevicesInControlCenter: btShowInCCSig.Peek(),
			LowBatteryAlertEnabled:     btLowBattAlertSig.Peek(),
			LowBatteryThreshold:        btLowBattThresholdSig.Peek(),
			HiddenDeviceIDs:            btHiddenIDsSig.Peek(),
		})
		a.setBLEConfig(next)
	}
	refreshBTDevices := func() {
		if a.gestureSvc == nil {
			return
		}
		if devs, err := a.gestureSvc.GetBluetoothDevices(); err == nil {
			btDevicesSig.Set(devs)
		}
	}
	refreshBLE := func() {
		if a.gestureSvc == nil {
			return
		}
		st, err := a.gestureSvc.GetBLEStatus()
		if err == nil {
			bleStatusSig.Set(st)
			bleScanningSig.Set(st.Scanning)
			bleHasPwdSig.Set(st.HasPassword)
			bleEnabledSig.Set(st.Enabled)
		}
		devs, err := a.gestureSvc.GetBLEScannedDevices()
		if err == nil {
			bleDevicesSig.Set(devs)
		}
	}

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
	switcherShortcutSig := ui.NewSignal(cfg.SwitcherShortcut)
	initialSwitcherMode := cfg.SwitcherShortcutMode
	if initialSwitcherMode != "compact" {
		initialSwitcherMode = "grid"
	}
	switcherModeSig := ui.NewSignal(initialSwitcherMode)
	initialSwitcherModeIdx := 0
	if initialSwitcherMode == "compact" {
		initialSwitcherModeIdx = 1
	}
	switcherModeIdxSig := ui.NewSignal(initialSwitcherModeIdx)
	screenRecTrustedSig := ui.NewSignal(screenRecInitial)
	capturePage := newCaptureSettings(st.cfg.Capture, a.setCaptureConfig, a.runCapture, a.captureDisplays)
	captureSection := ui.NewSignal(0)
	clonePinned := func(in []gesture.PinnedApp) []gesture.PinnedApp {
		return append([]gesture.PinnedApp(nil), in...)
	}
	pinnedAppsSig := ui.NewSignalFunc(clonePinned(cfg.PinnedApps), deepEqual)
	buttonsSig := ui.NewSignalFunc(cloneButtonRules(cfg.Buttons), deepEqual)
	mouseProfilesSig := ui.NewSignalFunc(gesture.CloneMouseProfiles(cfg.MouseProfiles), deepEqual)
	initialSelectedMouse := ""
	if len(initialLiveMice) > 0 {
		initialSelectedMouse = initialLiveMice[0].Product
	} else if len(cfg.MouseProfiles) > 0 {
		initialSelectedMouse = cfg.MouseProfiles[0].Product
	}
	mouseSelectedKeySig := ui.NewSignal(initialSelectedMouse)
	mouseDeleteConfirmOpenSig := ui.NewSignal(false)
	mouseDeleteTargetSig := ui.NewSignal("")

	type mouseListItem struct {
		Product         string
		VendorID        int
		ProductID       int
		Transport       string
		Online          bool
		IsLogitech      bool
		LogiHIDPPReady  bool
		LogiPermDenied  bool
		LogiSpecialCIDs []int
		HasProfile      bool
	}
	mouseMergedDevsMemo := ui.NewMemoFunc(func() []mouseListItem {
		live := mouseLiveDevsSig.Get()
		saved := mouseProfilesSig.Get()
		savedSet := make(map[string]gesture.MouseProfile, len(saved))
		for _, p := range saved {
			savedSet[strings.ToLower(strings.TrimSpace(p.Product))] = p
		}
		seen := make(map[string]bool, len(live)+len(saved))
		out := make([]mouseListItem, 0, len(live)+len(saved))
		for _, m := range live {
			key := strings.ToLower(strings.TrimSpace(m.Product))
			if key == "" || seen[key] {
				continue
			}
			seen[key] = true
			_, hasProf := savedSet[key]
			out = append(out, mouseListItem{
				Product:         m.Product,
				VendorID:        m.VendorID,
				ProductID:       m.ProductID,
				Transport:       m.Transport,
				Online:          true,
				IsLogitech:      m.IsLogitech,
				LogiHIDPPReady:  m.LogiHIDPPReady,
				LogiPermDenied:  m.LogiPermDenied,
				LogiSpecialCIDs: append([]int(nil), m.LogiSpecialCIDs...),
				HasProfile:      hasProf,
			})
		}
		for _, p := range saved {
			key := strings.ToLower(strings.TrimSpace(p.Product))
			if key == "" || seen[key] {
				continue
			}
			seen[key] = true
			out = append(out, mouseListItem{
				Product:    p.Product,
				VendorID:   p.VendorID,
				ProductID:  p.ProductID,
				Transport:  p.Transport,
				Online:     false,
				IsLogitech: p.IsLogitech || p.VendorID == 0x046D,
				HasProfile: true,
			})
		}
		return out
	}, deepEqual)

	// Tab 2 state: general, import/export, exclusions, software update
	enabledSig := ui.NewSignal(cfg.Enabled)
	showTrailSig := ui.NewSignal(cfg.ShowTrail)
	showHUDSig := ui.NewSignal(cfg.ShowHUD)
	thresholdSig := ui.NewSignal(cfg.Threshold)
	idleCancelMsSig := ui.NewSignal(float64(cfg.IdleCancelMs))
	trailWidthSig := ui.NewSignal(cfg.TrailWidth)
	trailColorSig := ui.NewSignal(cfg.TrailColor)
	excludedSig := ui.NewSignalFunc(cloneExcluded(cfg.Excluded), deepEqual)
	layout := newWindowLayoutSettings(cfg.Layout)
	runningSig := ui.NewSignalFunc(runningInitial, deepEqual)
	ioStatusSig := ui.NewSignal("")

	a.updateMu.Lock()
	initialUpdate := a.updateState
	a.updateMu.Unlock()
	autoCheckUpdateSig := ui.NewSignal(st.cfg.autoCheckUpdateEnabled())
	batCfg := battery.NormalizeConfig(st.cfg.Battery)
	sailingDeltaToIdx := func(d int) int {
		switch {
		case d <= 3:
			return 0
		case d >= 10:
			return 2
		default:
			return 1
		}
	}
	idxToSailingDelta := func(i int) int {
		switch i {
		case 0:
			return 3
		case 2:
			return 10
		default:
			return 5
		}
	}
	calMinToIdx := func(m int) int {
		switch {
		case m <= 10:
			return 0
		case m >= 20:
			return 2
		default:
			return 1
		}
	}
	idxToCalMin := func(i int) int {
		switch i {
		case 0:
			return 10
		case 2:
			return 20
		default:
			return 15
		}
	}

	batLimitSteps := []int{80, 85, 90, 95, 100}
	limitToIdx := func(lim int) int {
		best := 0
		bestDiff := 999
		for i, v := range batLimitSteps {
			d := lim - v
			if d < 0 {
				d = -d
			}
			if d < bestDiff {
				bestDiff = d
				best = i
			}
		}
		return best
	}
	idxToLimit := func(i int) int {
		if i < 0 || i >= len(batLimitSteps) {
			return 80
		}
		return batLimitSteps[i]
	}

	batInfoSig := ui.NewSignal(st.batteryInfo)
	batHelperOKSig := ui.NewSignal(st.batteryHelperOK)
	batHelperOutdatedSig := ui.NewSignal(st.batteryHelperOutdated)
	batSailingOKSig := ui.NewSignal(st.batterySailingOK)
	batMagSafeOKSig := ui.NewSignal(st.batteryMagSafeOK)
	batDaemonStatusSig := ui.NewSignal(st.batteryDaemonStatus)
	batBackendSig := ui.NewSignal(st.batteryBackend)
	batApplyErrSig := ui.NewSignal(st.batteryApplyErr)
	batTopUpSig := ui.NewSignal(st.batteryTopUp)
	batCalPhaseSig := ui.NewSignal(st.batteryCal.Phase)
	batEnabledSig := ui.NewSignal(batCfg.Enabled)
	batLimitIdxSig := ui.NewSignal(limitToIdx(batCfg.ChargeLimit))
	batSailingEnabledSig := ui.NewSignal(batCfg.SailingEnabled)
	batSailingIdxSig := ui.NewSignal(sailingDeltaToIdx(batCfg.SailingDelta))
	batAutoDischargeSig := ui.NewSignal(batCfg.AutoDischarge)
	batMagSafeLEDIdxSig := ui.NewSignal(magSafeLEDToIdx(batCfg.MagSafeLED))
	batCalMinIdxSig := ui.NewSignal(calMinToIdx(batCfg.CalibrationMin))
	batLastCalAtSig := ui.NewSignal(batCfg.LastCalibratedAt)
	batHelperBusySig := ui.NewSignal(false)
	batHelperErrSig := ui.NewSignal("")

	refreshBatteryUI := func() {
		cur := a.state()
		batInfoSig.Set(cur.batteryInfo)
		menuPage.batteryPresent.Set(cur.batteryInfo.Present)
		batHelperOKSig.Set(cur.batteryHelperOK)
		batHelperOutdatedSig.Set(cur.batteryHelperOutdated)
		batSailingOKSig.Set(cur.batterySailingOK)
		batMagSafeOKSig.Set(cur.batteryMagSafeOK)
		batDaemonStatusSig.Set(cur.batteryDaemonStatus)
		batBackendSig.Set(cur.batteryBackend)
		batApplyErrSig.Set(cur.batteryApplyErr)
		batTopUpSig.Set(cur.batteryTopUp)
		batCalPhaseSig.Set(cur.batteryCal.Phase)
		batLastCalAtSig.Set(cur.cfg.Battery.LastCalibratedAt)
	}

	persistBatteryConfig := func() {
		next := battery.NormalizeConfig(battery.Config{
			Enabled:          batEnabledSig.Peek(),
			ChargeLimit:      idxToLimit(batLimitIdxSig.Peek()),
			SailingEnabled:   batSailingEnabledSig.Peek(),
			SailingDelta:     idxToSailingDelta(batSailingIdxSig.Peek()),
			AutoDischarge:    batAutoDischargeSig.Peek(),
			MagSafeLED:       idxToMagSafeLED(batMagSafeLEDIdxSig.Peek()),
			CalibrationMin:   idxToCalMin(batCalMinIdxSig.Peek()),
			LastCalibratedAt: a.state().cfg.Battery.LastCalibratedAt,
			MenuBarStyle:     a.state().cfg.Battery.MenuBarStyle,
		})
		a.setBatteryConfig(next)
	}

	kmCfg := keymap.NormalizeConfig(st.cfg.Keymap)
	kmDevicesSig := ui.NewSignalFunc(append([]keymap.DeviceProfile(nil), kmCfg.Devices...), deepEqual)
	initialLiveKBs, _ := keymap.ListKeyboards()
	kmLiveDevsSig := ui.NewSignalFunc(initialLiveKBs, deepEqual)

	mergeKeymapDevices := func(live []keymap.KeyboardDevice, saved []keymap.DeviceProfile) []keymap.DeviceProfile {
		byName := make(map[string]keymap.DeviceProfile, len(saved))
		for _, d := range saved {
			byName[d.Product] = d
		}
		seen := make(map[string]struct{}, len(live)+len(saved))
		out := make([]keymap.DeviceProfile, 0, len(live)+len(saved))
		for _, ld := range live {
			seen[ld.Product] = struct{}{}
			if sd, ok := byName[ld.Product]; ok {
				sd.VendorID = ld.VendorID
				sd.ProductID = ld.ProductID
				sd.Transport = ld.Transport
				sd.BuiltIn = ld.BuiltIn
				out = append(out, sd)
			} else {
				out = append(out, keymap.DeviceProfile{
					Product:   ld.Product,
					VendorID:  ld.VendorID,
					ProductID: ld.ProductID,
					Transport: ld.Transport,
					BuiltIn:   ld.BuiltIn,
				})
			}
		}
		for _, sd := range saved {
			if _, ok := seen[sd.Product]; !ok {
				out = append(out, sd)
			}
		}
		return out
	}

	initialSelectedKB := ""
	if merged := mergeKeymapDevices(initialLiveKBs, kmCfg.Devices); len(merged) > 0 {
		initialSelectedKB = merged[0].Product
	}
	kmSelectedDevSig := ui.NewSignal(initialSelectedKB)
	kmThresholdSig := ui.NewSignal(kmCfg.HoldThresholdMs)
	kmThresholdIdxSig := ui.NewSignal(func() int {
		switch kmCfg.HoldThresholdMs {
		case 150:
			return 0
		case 250:
			return 2
		default:
			return 1
		}
	}())
	kmExcludedSig := ui.NewSignalFunc(append([]keymap.ExcludedApp(nil), kmCfg.ExcludedApps...), deepEqual)
	kmShowPrefsSig := ui.NewSignal(false)
	kmShowExcludePickerSig := ui.NewSignal(false)
	kmShowComposerSig := ui.NewSignal(false)
	kmComposerKindSig := ui.NewSignal(0) // 0: 单键映射, 1: 长按组合键

	const kmSrcPlaceholder = "选择原按键"
	const kmDstPlaceholder = "选择目标按键"
	kmNewSrcSig := ui.NewSignal(kmSrcPlaceholder)
	kmNewDstSig := ui.NewSignal(kmDstPlaceholder)
	kmNewSwapSig := ui.NewSignal(true)
	kmNewSwapIdxSig := ui.NewSignal(0)

	const kmComboActionPlaceholder = "选择执行动作"
	kmComboTriggerSig := ui.NewSignal("")
	kmComboKeySig := ui.NewSignal("")
	kmComboActionTypeSig := ui.NewSignal(0) // 0: 媒体控制, 1: 快捷键, 2: 系统动作
	kmComboActionLabelSig := ui.NewSignal(kmComboActionPlaceholder)
	kmComboShortcutSig := ui.NewSignal("")

	kmMergedDevsMemo := ui.NewMemoFunc(func() []keymap.DeviceProfile {
		return mergeKeymapDevices(kmLiveDevsSig.Get(), kmDevicesSig.Get())
	}, deepEqual)

	persistKeymap := func(devs []keymap.DeviceProfile) {
		norm := keymap.NormalizeConfig(keymap.Config{
			HoldThresholdMs: kmThresholdSig.Peek(),
			ExcludedApps:    kmExcludedSig.Peek(),
			Devices:         devs,
		})
		norm.Enabled = norm.HasEnabledDevice()
		kmDevicesSig.Set(append([]keymap.DeviceProfile(nil), norm.Devices...))
		a.setKeymapConfig(norm)
	}

	mutateDeviceProfile := func(product string, fn func(*keymap.DeviceProfile)) {
		merged := mergeKeymapDevices(kmLiveDevsSig.Peek(), kmDevicesSig.Peek())
		next := make([]keymap.DeviceProfile, 0, len(merged))
		found := false
		for _, d := range merged {
			if d.Product == product {
				fn(&d)
				found = true
			}
			if d.Enabled || len(d.Rules) > 0 || len(d.Combos) > 0 {
				next = append(next, d)
			}
		}
		if !found && product != "" {
			dp := keymap.DeviceProfile{Product: product}
			fn(&dp)
			if dp.Enabled || len(dp.Rules) > 0 || len(dp.Combos) > 0 {
				next = append(next, dp)
			}
		}
		persistKeymap(next)
	}

	screenCleanShortcutSig := ui.NewSignal(st.cfg.ScreenCleanShortcut)
	keyboardLockShortcutSig := ui.NewSignal(st.cfg.KeyboardLockShortcut)
	capturePage.otherShortcuts = []captureShortcut{
		{"菜单栏面板", menuPage.shortcut},
		{"窗口切换", switcherShortcutSig},
		{"键盘背光", dispKbShortcutSig},
		{"屏幕清洁", screenCleanShortcutSig},
		{"键盘锁定", keyboardLockShortcutSig},
	}
	syncingCleanLock := false
	updateCheckingSig := ui.NewSignal(initialUpdate.checking)
	updateInstallingSig := ui.NewSignal(initialUpdate.installing)
	updateStatusSig := ui.NewSignal(initialUpdate.status)
	updateReleaseSig := ui.NewSignal(initialUpdate.release)

	syncingEditor := false
	syncingGeneral := false

	persistConfig := func() {
		next := gesture.Config{
			ConfigVersion:        cfg.ConfigVersion,
			Enabled:              enabledSig.Peek(),
			Threshold:            thresholdSig.Peek(),
			IdleCancelMs:         int(math.Round(idleCancelMsSig.Peek())),
			ShowTrail:            showTrailSig.Peek(),
			ShowHUD:              showHUDSig.Peek(),
			TrailColor:           trailColorSig.Peek(),
			TrailWidth:           trailWidthSig.Peek(),
			Rules:                cloneRules(rulesSig.Peek()),
			Excluded:             cloneExcluded(excludedSig.Peek()),
			Layout:               layout.snapshot(),
			ButtonsEnabled:       buttonsEnabledSig.Peek(),
			Buttons:              cloneButtonRules(buttonsSig.Peek()),
			ReverseScroll:        reverseScrollSig.Peek(),
			ScrollSpeed:          scrollSpeedOptions[scrollSpeedIdxSig.Peek()],
			MouseProfiles:        gesture.CloneMouseProfiles(mouseProfilesSig.Peek()),
			SwitcherShortcut:     switcherShortcutSig.Peek(),
			SwitcherShortcutMode: switcherModeSig.Peek(),
			PinnedApps:           clonePinned(pinnedAppsSig.Peek()),
			RunningAppOrder:      append([]string(nil), a.state().cfg.Gesture.RunningAppOrder...),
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
		layout.load(next.Layout)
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
		switcherShortcutSig.Set(next.SwitcherShortcut)
		mode := next.SwitcherShortcutMode
		if mode != "compact" {
			mode = "grid"
		}
		switcherModeSig.Set(mode)
		if mode == "compact" {
			switcherModeIdxSig.Set(1)
		} else {
			switcherModeIdxSig.Set(0)
		}
		pinnedAppsSig.Set(clonePinned(next.PinnedApps))
		syncingGeneral = false

		buttonsSig.Set(cloneButtonRules(next.Buttons))
		mouseProfilesSig.Set(gesture.CloneMouseProfiles(next.MouseProfiles))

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
		layout.load(next.Layout)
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
		switcherShortcutSig.Set(next.SwitcherShortcut)
		mode := next.SwitcherShortcutMode
		if mode != "compact" {
			mode = "grid"
		}
		switcherModeSig.Set(mode)
		if mode == "compact" {
			switcherModeIdxSig.Set(1)
		} else {
			switcherModeIdxSig.Set(0)
		}
		pinnedAppsSig.Set(clonePinned(next.PinnedApps))
		syncingGeneral = false

		buttonsSig.Set(cloneButtonRules(next.Buttons))
		mouseProfilesSig.Set(gesture.CloneMouseProfiles(next.MouseProfiles))
	}

	a.settingsUpdateSync = func(ust updateState) {
		updateCheckingSig.Set(ust.checking)
		updateInstallingSig.Set(ust.installing)
		updateStatusSig.Set(ust.status)
		updateReleaseSig.Set(ust.release)
	}

	a.settingsInputSync = func(locked bool, lockedID, current string, sources []tis.Source) {
		inputLockedSig.Set(locked)
		inputLockedIDSig.Set(lockedID)
		inputCurrentSig.Set(current)
		inputSourcesSig.Set(append([]tis.Source(nil), sources...))
	}
	findLiveMouse := func(product string) (mouseListItem, bool) {
		want := strings.ToLower(strings.TrimSpace(product))
		if want == "" {
			return mouseListItem{}, false
		}
		for _, m := range mouseMergedDevsMemo.Get() {
			if strings.ToLower(strings.TrimSpace(m.Product)) == want {
				return m, true
			}
		}
		return mouseListItem{}, false
	}

	resolveMouseUI := func(product string) (rev bool, speed float64, btnsEn bool, btns []gesture.ButtonRule, isCustom bool) {
		if strings.TrimSpace(product) != "" {
			if prof, ok := gesture.FindMouseProfile(mouseProfilesSig.Get(), product); ok {
				sp := prof.ScrollSpeed
				if sp <= 0 {
					sp = 1.0
				}
				return prof.ReverseScroll, sp, prof.ButtonsEnabled, cloneButtonRules(prof.Buttons), true
			}
		}
		return reverseScrollSig.Get(), scrollSpeedOptions[scrollSpeedIdxSig.Get()], buttonsEnabledSig.Get(), cloneButtonRules(buttonsSig.Get()), false
	}

	mutateSelectedMouse := func(product string, fn func(rev *bool, speed *float64, btnsEn *bool, btns *[]gesture.ButtonRule)) {
		trimmed := strings.TrimSpace(product)
		if trimmed == "" {
			rev := reverseScrollSig.Peek()
			sp := scrollSpeedOptions[scrollSpeedIdxSig.Peek()]
			btnsEn := buttonsEnabledSig.Peek()
			btns := cloneButtonRules(buttonsSig.Peek())
			fn(&rev, &sp, &btnsEn, &btns)
			syncingGeneral = true
			reverseScrollSig.Set(rev)
			scrollSpeedIdxSig.Set(scrollSpeedToIdx(sp))
			buttonsEnabledSig.Set(btnsEn)
			buttonsSig.Set(btns)
			syncingGeneral = false
			persistConfig()
			return
		}
		list := gesture.CloneMouseProfiles(mouseProfilesSig.Peek())
		idx := -1
		for i := range list {
			if strings.EqualFold(strings.TrimSpace(list[i].Product), trimmed) {
				idx = i
				break
			}
		}
		if idx < 0 {
			// Initialize new per-device profile from global defaults + device metadata
			var liveInfo mouseListItem
			for _, m := range mouseMergedDevsMemo.Peek() {
				if strings.EqualFold(strings.TrimSpace(m.Product), trimmed) {
					liveInfo = m
					break
				}
			}
			initBtns := gesture.DefaultStandardButtonRules()
			if liveInfo.IsLogitech {
				cids := liveInfo.LogiSpecialCIDs
				if len(cids) == 0 {
					cids = []int{0x00C4}
				}
				for _, cid := range cids {
					initBtns = append(initBtns, gesture.DefaultButtonRuleForID(gesture.LogiCIDButtonID(cid)))
				}
			}
			list = append(list, gesture.MouseProfile{
				Product:        trimmed,
				VendorID:       liveInfo.VendorID,
				ProductID:      liveInfo.ProductID,
				Transport:      liveInfo.Transport,
				IsLogitech:     liveInfo.IsLogitech,
				ReverseScroll:  reverseScrollSig.Peek(),
				ScrollSpeed:    scrollSpeedOptions[scrollSpeedIdxSig.Peek()],
				ButtonsEnabled: buttonsEnabledSig.Peek(),
				Buttons:        initBtns,
			})
			idx = len(list) - 1
		}
		p := &list[idx]
		if p.ScrollSpeed <= 0 {
			p.ScrollSpeed = 1.0
		}
		btns := cloneButtonRules(p.Buttons)
		fn(&p.ReverseScroll, &p.ScrollSpeed, &p.ButtonsEnabled, &btns)
		p.Buttons = btns
		mouseProfilesSig.Set(list)
		persistConfig()
	}

	buildDisplayButtonsForMouse := func(sel string) []gesture.ButtonRule {
		_, _, _, savedBtns, _ := resolveMouseUI(sel)
		live, hasLive := findLiveMouse(sel)

		byID := make(map[gesture.MouseButtonID]gesture.ButtonRule, len(savedBtns))
		for _, r := range savedBtns {
			byID[r.Button] = r
		}
		var out []gesture.ButtonRule
		added := make(map[gesture.MouseButtonID]bool)
		addID := func(id gesture.MouseButtonID) {
			if id == "" || added[id] {
				return
			}
			added[id] = true
			if r, ok := byID[id]; ok {
				out = append(out, r)
			} else {
				out = append(out, gesture.DefaultButtonRuleForID(id))
			}
		}

		// 1. Always show standard 3 buttons
		addID(gesture.ButtonMiddle)
		addID(gesture.ButtonForward)
		addID(gesture.ButtonBack)

		// 2. Extra standard buttons recorded by the user (button_5 .. button_31)
		for _, r := range savedBtns {
			if n, ok := gesture.ParseStandardButtonNumber(r.Button); ok && n >= 5 {
				addID(r.Button)
			}
		}

		// 3. Logitech HID++ special buttons
		if strings.TrimSpace(sel) == "" {
			// Global default profile
			addID(gesture.ButtonLogiModeShift)
			for _, r := range savedBtns {
				if gesture.IsLogiButtonID(r.Button) {
					addID(r.Button)
				}
			}
		} else if hasLive && live.IsLogitech {
			if len(live.LogiSpecialCIDs) > 0 {
				for _, cid := range live.LogiSpecialCIDs {
					addID(gesture.LogiCIDButtonID(cid))
				}
			} else {
				// HID++ enumeration pending or Input Monitoring not yet granted
				addID(gesture.ButtonLogiModeShift)
				for _, r := range savedBtns {
					if gesture.IsLogiButtonID(r.Button) {
						addID(r.Button)
					}
				}
			}
		} else if !hasLive {
			// Offline saved profile: show any Logitech buttons already saved in it
			for _, r := range savedBtns {
				if gesture.IsLogiButtonID(r.Button) {
					addID(r.Button)
				}
			}
		}
		return out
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
		Width:     860,
		Height:    580,
		MinWidth:  760,
		MinHeight: 520,
		StateKey:  "settings-v3",
		Content: ui.View(func() {
			ui.Watch(tabSig.Get, func(_, _ int) { refreshMenuPreview() })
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
				padEl.Repaint()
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

			initCleanLockEffect := true
			ui.Effect(func() {
				sc := screenCleanShortcutSig.Get()
				kl := keyboardLockShortcutSig.Get()
				if initCleanLockEffect {
					initCleanLockEffect = false
					return
				}
				if syncingCleanLock {
					return
				}
				a.setCleanLockShortcuts(sc, kl)
			})

			// Root sidebar + content layout
			ui.Row().Style(
				s.Width(s.Fill),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Background(s.Palette.Background),
			).Children(func() {
				// Left Sidebar
				type sidebarNavItem struct {
					Index  int
					Label  string
					Symbol string
					Color  string
				}
				sidebarGroups := []struct {
					Title string
					Items []sidebarNavItem
				}{
					{
						Title: "功能",
						Items: []sidebarNavItem{
							{Index: 0, Label: "输入法", Symbol: "character.bubble.fill", Color: "#5856D6"},
							{Index: 1, Label: "键盘", Symbol: "keyboard.fill", Color: "#0284C7"},
							{Index: 2, Label: "右键手势", Symbol: "hand.draw.fill", Color: "#0EA5E9"},
							{Index: 3, Label: "鼠标与滚轮", Symbol: "computermouse.fill", Color: "#F97316"},
							{Index: 4, Label: "窗口切换", Symbol: "macwindow.on.rectangle", Color: "#14B8A6"},
							{Index: 9, Label: "窗口布局", Symbol: "rectangle.split.2x2.fill", Color: "#6366F1"},
							{Index: 10, Label: "截图与贴图", Symbol: "camera.viewfinder", Color: "#DB2777"},
							{Index: 5, Label: "蓝牙", Symbol: "dot.radiowaves.left.and.right", Color: "#3B82F6"},
							{Index: 6, Label: "显示器", Symbol: "display", Color: "#06B6D4"},
							{Index: 7, Label: "电池", Symbol: "battery.75percent", Color: "#22C55E"},
						},
					},
					{
						Title: "系统",
						Items: []sidebarNavItem{
							{Index: 11, Label: "菜单栏", Symbol: "menubar.rectangle", Color: "#0891B2"},
							{Index: 8, Label: "通用", Symbol: "gearshape.fill", Color: "#6B7280"},
						},
					},
				}
				ui.Column().Style(
					s.Width(184),
					s.NoShrink(true),
					s.Height(s.Fill),
					s.Background(s.Palette.Surface),
					s.Padding(10, 10),
					s.Gap(2),
				).Children(func() {
					ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Padding(2, 8, 12, 8)).Children(func() {
						ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
							if tackBmp := getAppIcon("dev.sgaxun.tack"); tackBmp != nil {
								ui.Image(tackBmp).Style(s.Width(22), s.Height(22), s.NoShrink(true))
							}
							ui.Text("Tack").Style(s.FontSize(15), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
						})
						ui.Box().Style(
							s.Padding(2, 7),
							s.Radius(99),
							s.Background(s.Palette.Surface),
							s.BorderWidth(1),
							s.BorderColor(s.Palette.Border),
						).Children(func() {
							ui.Text("v"+appVersion).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted))
						})
					})
					for _, grp := range sidebarGroups {
						ui.Text(grp.Title).Style(
							s.FontSize(10.5),
							s.FontWeight(s.Semibold),
							s.TextColor(s.Palette.TextMuted),
							s.Padding(8, 10, 2, 10),
						)
						for _, nav := range grp.Items {
							item := nav
							ui.Row().Style(
								s.Width(s.Fill),
								s.Padding(5, 10),
								s.Radius(8),
								s.Align(s.Center),
								s.Gap(8),
								s.Cursor(s.CursorPointer),
								s.Hover(s.Background(s.Palette.SurfaceHover)),
								s.When(func() bool { return tabSig.Get() == item.Index },
									s.Background(settingsAccentTint),
								),
							).OnClick(func() {
								tabSig.Set(item.Index)
							}).Children(func() {
								if bmp := getSymbolBadge(item.Symbol, item.Color); bmp != nil {
									ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true))
								}
								ui.Text(item.Label).Style(
									s.FontSize(13),
									s.TextColor(s.Palette.TextMuted),
									s.When(func() bool { return tabSig.Get() == item.Index },
										s.FontWeight(s.Semibold),
										s.TextColor(s.Palette.Text),
									),
								)
							})
						}
					}
				})

				ui.Box().Style(s.Width(1), s.Height(s.Fill), s.Background(s.Palette.Border), s.NoShrink(true))
				// Right Content Area
				ui.Column().Style(
					s.Width(0),
					s.Grow(1),
					s.Height(s.Fill),
					s.MinHeight(0),
					s.Padding(18, 22),
					s.Gap(12),
				).Children(func() {
					// Global permission banners (only shown when needed)
					ui.Show(func() bool { return !trustedSig.Get() }, func() {
						ui.Row().Style(
							s.Width(s.Fill),
							s.NoShrink(true),
							s.Align(s.Center),
							s.Gap(12),
							s.Padding(8, 12),
							s.Radius(8),
							s.Background(settingsWarningTint),
							s.BorderWidth(1),
							s.BorderColor(s.Palette.Warning),
						).Children(func() {
							ui.Text("需要「辅助功能」权限才能识别手势、鼠标按键、发送快捷键和管理窗口").Style(
								s.Grow(1),
								s.FontSize(12),
								s.FontWeight(s.Semibold),
								s.TextColor(s.Palette.Text),
							)
							ui.PrimaryButton("打开系统设置").OnClick(func() {
								if a.gestureSvc != nil {
									a.gestureSvc.PromptTrust()
									_ = a.gestureSvc.OpenAccessibilitySettings()
								}
							})
						})
					})

					ui.Show(func() bool {
						if inputTrustedSig.Get() {
							return false
						}
						var logiProducts []string
						for _, m := range mouseLiveDevsSig.Get() {
							if m.IsLogitech && m.Product != "" {
								logiProducts = append(logiProducts, m.Product)
							}
						}
						if len(logiProducts) == 0 {
							return false
						}
						tmpCfg := gesture.Config{
							ButtonsEnabled: buttonsEnabledSig.Get(),
							Buttons:        buttonsSig.Get(),
							MouseProfiles:  mouseProfilesSig.Get(),
						}
						return gesture.ConfigNeedsLogiInputMonitoring(tmpCfg, logiProducts)
					}, func() {
						ui.Row().Style(
							s.Width(s.Fill),
							s.NoShrink(true),
							s.Align(s.Center),
							s.Gap(12),
							s.Padding(8, 12),
							s.Radius(8),
							s.Background(settingsWarningTint),
							s.BorderWidth(1),
							s.BorderColor(s.Palette.Warning),
						).Children(func() {
							ui.Text("罗技模式切换键需要「输入监控」权限").Style(
								s.Grow(1),
								s.FontSize(12),
								s.FontWeight(s.Semibold),
								s.TextColor(s.Palette.Text),
							)
							ui.PrimaryButton("打开输入监控设置").OnClick(func() {
								if a.gestureSvc != nil {
									a.gestureSvc.RequestInputMonitoring()
									_ = a.gestureSvc.OpenInputMonitoringSettings()
								}
							})
						})
					})

					// Tab panels
					ui.TabPanels(tabSig,
						// Tab 0: Input Method (standalone)
						func() {
							ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(10)).Children(func() {
								settingsPageHeader("输入法", "零侵入锁定首选输入法，切换应用时自动恢复", nil)

								settingsCardRaw(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("锁定输入法").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text(func() string {
												cur := inputCurrentSig.Get()
												curName := cur
												for _, src := range inputSourcesSig.Get() {
													if src.ID == cur && src.Name != "" {
														curName = src.Name
														break
													}
												}
												if curName == "" {
													curName = "未知"
												}
												return "当前系统输入法：" + curName
											}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											ui.Button("刷新").OnClick(func() {
												mygo.RunOnMain(a.reload)
											})
											ui.Switch(inputLockedSig, "").Label("锁定输入法").OnChange(func() {
												a.setLocked(inputLockedSig.Peek())
											})
										})
									})

									settingsHairline()

									ui.Row().Style(
										s.Width(s.Fill),
										s.Wrap(true),
										s.Align(s.Center),
										s.Gap(8),
										s.When(func() bool { return !inputLockedSig.Get() }, s.Opacity(settingsDisabledOpacity)),
									).Children(func() {
										ui.For(inputSourcesSig, func(src tis.Source) string { return src.ID }, func(src tis.Source) {
											sid := src.ID
											sname := src.Name
											if sname == "" {
												sname = sid
											}
											ui.Row().Style(
												s.Padding(0),
												s.Radius(7),
												s.Background(s.Palette.Background),
												s.BorderWidth(1),
												s.BorderColor(s.Palette.Border),
												s.Align(s.Center),
												s.When(func() bool { return inputLockedIDSig.Get() == sid },
													s.Background(settingsAccentTint),
													s.BorderColor(s.Palette.Accent),
												),
											).Children(func() {
												ui.Row().Style(
													s.Padding(6, 10, 6, 12),
													s.Align(s.Center),
													s.Gap(5),
													s.Cursor(s.CursorPointer),
													s.Hover(s.Background(s.Palette.SurfaceHover)),
												).OnClick(func() {
													a.setSource(sid)
												}).Children(func() {
													ui.Show(func() bool { return inputLockedIDSig.Get() == sid }, func() {
														ui.Text("✓").Style(s.FontSize(11.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Accent), s.NoShrink(true))
													})
													ui.Text(sname).Style(
														s.FontSize(12.5),
														s.FontWeight(s.Medium),
														s.MaxLines(1),
														s.When(func() bool { return inputLockedIDSig.Get() == sid },
															s.FontWeight(s.Semibold),
															s.TextColor(s.Palette.Accent),
														),
													)
												})
												ui.Box().Style(s.Width(1), s.Height(14), s.Background(s.Palette.Border), s.NoShrink(true))
												ui.Row().Style(
													s.Padding(6, 8),
													s.Align(s.Center),
													s.Justify(s.Center),
													s.Cursor(s.CursorPointer),
													s.Hover(s.Background(s.Palette.SurfaceHover)),
												).OnClick(func() {
													go func() {
														appPath := tis.FindSettingsApp(sid)
														if appPath != "" {
															_ = exec.Command("open", "-a", appPath).Run()
														} else {
															_ = exec.Command("open", "x-apple.systempreferences:com.apple.Keyboard-Settings.extension").Run()
														}
													}()
												}).Children(func() {
													if gearBmp := getSymbolBadge("gearshape.fill", "#6B7280"); gearBmp != nil {
														ui.Image(gearBmp).Style(s.Width(16), s.Height(16), s.NoShrink(true))
													} else {
														ui.Text("设置").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
													}
												})
											})
										})
									})
								})
							})
						},

						// Tab 1: Keyboard (Per-device single-key remapping + hold-key combos)
						func() {
							kmClearConfirmOpenSig := ui.NewSignal(false)
							ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(10)).Children(func() {
								settingsPageHeader("键盘", "按物理键盘独立配置单键映射与长按组合快捷键", func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										prefsBtn := ui.Button("长按偏好").OnClick(func() {
											kmShowPrefsSig.Set(!kmShowPrefsSig.Peek())
											if !kmShowPrefsSig.Peek() {
												kmShowExcludePickerSig.Set(false)
											}
										})
										ui.Popover(prefsBtn, kmShowPrefsSig, func(panel ui.Element) {
											panel.Style(s.Width(320), s.Padding(14, 16), s.Gap(12), s.Radius(10))
											ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
												ui.Text("防误触延迟阈值").Style(s.FontSize(12), s.FontWeight(s.Semibold))
												ui.Row().Style(s.Align(s.Center)).Children(func() {
													ui.Segmented(kmThresholdIdxSig, "150ms", "200ms", "250ms").Label("防误触阈值").OnChange(func() {
														ms := 200
														switch kmThresholdIdxSig.Peek() {
														case 0:
															ms = 150
														case 2:
															ms = 250
														}
														kmThresholdSig.Set(ms)
														persistKeymap(kmDevicesSig.Peek())
													})
												})
												ui.Text("快速打字重叠在该时间内时自动放行原按键").Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted))
											})

											settingsHairline()

											ui.Column().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
													ui.Text("长按排除应用").Style(s.FontSize(12), s.FontWeight(s.Semibold))
													ui.Button("+ 添加").OnClick(func() {
														if a.gestureSvc != nil {
															runningSig.Set(a.gestureSvc.RunningApps())
														}
														kmShowExcludePickerSig.Update(func(v bool) bool { return !v })
													})
												})

												ui.Show(func() bool { return len(kmExcludedSig.Get()) == 0 }, func() {
													ui.Text("暂无排除应用").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
												})

												ui.Show(func() bool { return len(kmExcludedSig.Get()) > 0 }, func() {
													ui.Row().Style(s.Width(s.Fill), s.Wrap(true), s.Align(s.Center), s.Gap(6)).Children(func() {
														ui.For(kmExcludedSig, func(ex keymap.ExcludedApp) string { return ex.BundleID }, func(ex keymap.ExcludedApp) {
															bid := ex.BundleID
															name := ex.Name
															if name == "" {
																name = bid
															}
															ui.Row().Style(
																s.Padding(3, 8),
																s.Radius(6),
																s.Background(s.Palette.Background),
																s.BorderWidth(1),
																s.BorderColor(s.Palette.Border),
																s.Align(s.Center),
																s.Gap(5),
															).Children(func() {
																ui.Text(name).Style(s.FontSize(11.5), s.MaxLines(1))
																ui.Text("×").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.Cursor(s.CursorPointer)).OnClick(func() {
																	cur := kmExcludedSig.Peek()
																	next := make([]keymap.ExcludedApp, 0, len(cur))
																	for _, item := range cur {
																		if item.BundleID != bid {
																			next = append(next, item)
																		}
																	}
																	kmExcludedSig.Set(next)
																	persistKeymap(kmDevicesSig.Peek())
																})
															})
														})
													})
												})

												ui.Show(func() bool { return kmShowExcludePickerSig.Get() }, func() {
													ui.ScrollView().Style(
														s.Width(s.Fill),
														s.MaxHeight(120),
														s.Background(s.Palette.Background),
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
																	cur := append([]keymap.ExcludedApp(nil), kmExcludedSig.Peek()...)
																	cur = append(cur, keymap.ExcludedApp{BundleID: bid, Name: name})
																	kmExcludedSig.Set(cur)
																	kmShowExcludePickerSig.Set(false)
																	persistKeymap(kmDevicesSig.Peek())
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
											})
										})
										ui.Button("扫描键盘").OnClick(func() {
											go func() {
												devs, _ := keymap.ListKeyboards()
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														kmLiveDevsSig.Set(devs)
														if kmSelectedDevSig.Peek() == "" && len(devs) > 0 {
															kmSelectedDevSig.Set(devs[0].Product)
														}
													})
												}
											}()
										})
									})
								})

								ui.AlertDialog(
									kmClearConfirmOpenSig,
									func() string { return "清空「" + kmSelectedDevSig.Get() + "」的全部规则？" },
									"将移除该键盘的所有单键映射与长按组合键规则，此操作无法撤销。",
									ui.AlertButton{Label: "取消"},
									ui.AlertButton{
										Label:       "清空",
										Destructive: true,
										OnClick: func() {
											if sel := kmSelectedDevSig.Peek(); sel != "" {
												mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
													dp.Rules = nil
													dp.Combos = nil
												})
											}
										},
									},
								)

								// Master-Detail Surface (Full Height)
								ui.Column().Style(
									s.Width(s.Fill),
									s.Height(0),
									s.Grow(1),
									s.MinHeight(0),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
								).Children(func() {
									settingsMasterDetail(settingsMasterWidth, func() {
										// Left Pane: Physical Keyboards
										ui.Column().Style(
											s.Width(s.Fill),
											s.Height(s.Fill),
											s.MinHeight(0),
											s.Padding(10, 8),
										).Children(func() {
											ui.ScrollView().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0)).Children(func() {
												ui.Column().Style(s.Width(s.Fill), s.Gap(3)).Children(func() {
													ui.For(kmMergedDevsMemo, func(d keymap.DeviceProfile) string { return d.Product }, func(d keymap.DeviceProfile) {
														prod := d.Product
														devEnabledSig := ui.NewSignal(d.Enabled)
														ui.Effect(func() {
															for _, cur := range kmMergedDevsMemo.Get() {
																if cur.Product == prod {
																	devEnabledSig.Set(cur.Enabled)
																	break
																}
															}
														})
														badgeText := "外接"
														if d.BuiltIn {
															badgeText = "内建"
														} else if strings.Contains(strings.ToLower(d.Transport), "bluetooth") {
															badgeText = "蓝牙"
														} else if strings.Contains(strings.ToLower(d.Transport), "usb") {
															badgeText = "USB"
														} else if d.Transport == "" {
															badgeText = "离线"
														}

														ui.Row().Style(
															s.Width(s.Fill),
															s.Padding(8, 10),
															s.Radius(8),
															s.Align(s.Center),
															s.Justify(s.SpaceBetween),
															s.Gap(8),
															s.Hover(s.Background(s.Palette.SurfaceHover)),
															s.When(func() bool { return kmSelectedDevSig.Get() == prod },
																s.Background(settingsAccentTint),
															),
														).Children(func() {
															ui.Column().Style(
																s.Width(0),
																s.Grow(1),
																s.Gap(2),
																s.Cursor(s.CursorPointer),
															).OnClick(func() {
																kmSelectedDevSig.Set(prod)
															}).Children(func() {
																ui.Text(prod).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
																ui.Text(func() string {
																	cnt := 0
																	for _, cur := range kmMergedDevsMemo.Get() {
																		if cur.Product == prod {
																			cnt = len(cur.Rules) + len(cur.Combos)
																			break
																		}
																	}
																	if cnt == 0 {
																		return badgeText + " · 无规则"
																	}
																	return fmt.Sprintf("%s · %d 条规则", badgeText, cnt)
																}).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
															})
															ui.Switch(devEnabledSig, "").Label(prod).OnChange(func() {
																want := devEnabledSig.Peek()
																kmSelectedDevSig.Set(prod)
																mutateDeviceProfile(prod, func(dp *keymap.DeviceProfile) {
																	dp.Enabled = want
																})
															})
														})
													})
												})
											})
										})

										// Right Pane: Selected Keyboard Rules & Hold-Key Combos
									}, func() {
										ui.Column().Style(
											s.Width(s.Fill),
											s.Height(s.Fill),
											s.MinHeight(0),
										).Children(func() {
											ui.Show(func() bool { return kmSelectedDevSig.Get() == "" }, func() {
												ui.Text("请在左侧选择一块物理键盘").Style(
													s.FontSize(12),
													s.TextColor(s.Palette.TextMuted),
													s.Padding(20, 16),
												)
											})

											ui.Show(func() bool { return kmSelectedDevSig.Get() != "" }, func() {
												selectedRulesMemo := ui.NewMemoFunc(func() []keymap.Rule {
													sel := kmSelectedDevSig.Get()
													for _, d := range kmMergedDevsMemo.Get() {
														if d.Product == sel {
															return append([]keymap.Rule(nil), d.Rules...)
														}
													}
													return nil
												}, deepEqual)

												selectedCombosMemo := ui.NewMemoFunc(func() []keymap.HoldComboRule {
													sel := kmSelectedDevSig.Get()
													for _, d := range kmMergedDevsMemo.Get() {
														if d.Product == sel {
															return append([]keymap.HoldComboRule(nil), d.Combos...)
														}
													}
													return nil
												}, deepEqual)

												// Header Row
												ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Padding(12, 16), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
													ui.Text(func() string {
														return kmSelectedDevSig.Get()
													}).Style(s.FontSize(13), s.FontWeight(s.Semibold), s.MaxLines(1), s.Width(0), s.Grow(1))
													ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
														ui.Show(func() bool { return len(selectedRulesMemo.Get())+len(selectedCombosMemo.Get()) > 0 }, func() {
															ui.Button("清空").OnClick(func() {
																kmClearConfirmOpenSig.Set(true)
															})
														})
														ui.PrimaryButton("+ 新建规则").OnClick(func() {
															kmShowComposerSig.Update(func(v bool) bool {
																next := !v
																if next {
																	kmComboShortcutSig.Set("")
																}
																return next
															})
														})
													})
												})

												hairline()

												// Centered Modal Composer ("+ 新建规则")
												ui.Dialog(kmShowComposerSig, func(panel ui.Element) {
													panel.Style(s.Width(440), s.Padding(18, 20), s.Gap(14), s.Radius(12))

													// Dialog Header
													ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
														ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
															ui.Text("新建规则").Style(s.FontSize(15), s.FontWeight(s.Semibold))
															ui.Text(func() string {
																return kmSelectedDevSig.Get()
															}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
														})
														ui.Text("×").Style(
															s.FontSize(15),
															s.TextColor(s.Palette.TextMuted),
															s.Padding(2, 6),
															s.Radius(5),
															s.Cursor(s.CursorPointer),
															s.Hover(s.Background(s.Palette.SurfaceHover), s.TextColor(s.Palette.Text)),
														).OnClick(func() {
															kmShowComposerSig.Set(false)
														})
													})

													ui.Row().Style(s.Align(s.Center)).Children(func() {
														ui.Segmented(kmComposerKindSig, "单键映射", "长按组合键").Label("规则类型")
													})

													// Fixed-height form body so switching modes never jumps the dialog height
													ui.Column().Style(s.Width(s.Fill), s.Height(196), s.Gap(12)).Children(func() {
														// Mode 0: Single-key Remap
														ui.Show(func() bool { return kmComposerKindSig.Get() == 0 }, func() {
															ui.Column().Style(s.Width(s.Fill), s.Gap(12)).Children(func() {
																ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
																	ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(5)).Children(func() {
																		ui.Text("原按键").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																		ui.Select(kmNewSrcSig, keymap.KeyLabels()).Label("原按键").Style(s.Width(s.Fill))
																	})
																	ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(5)).Children(func() {
																		ui.Text("目标按键").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																		ui.Select(kmNewDstSig, keymap.KeyLabels()).Label("目标按键").Style(s.Width(s.Fill))
																	})
																})

																ui.Column().Style(s.Width(s.Fill), s.Gap(5)).Children(func() {
																	ui.Text("映射方式").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																	ui.Row().Style(s.Align(s.Center)).Children(func() {
																		ui.Segmented(kmNewSwapIdxSig, "↔ 双向互换", "→ 单向映射").Label("映射方式").OnChange(func() {
																			kmNewSwapSig.Set(kmNewSwapIdxSig.Peek() == 0)
																		})
																	})
																})
															})
														})

														// Mode 1: Hold-Key Combo
														ui.Show(func() bool { return kmComposerKindSig.Get() == 1 }, func() {
															comboActionOptsMemo := ui.NewMemoFunc(func() []string {
																switch kmComboActionTypeSig.Get() {
																case 1:
																	return nil
																case 2:
																	playPauseLbl := gesture.FormatSystemAction(gesture.SystemMediaPlayPause)
																	muteLbl := gesture.FormatSystemAction(gesture.SystemMediaMute)
																	all := gesture.SystemActionLabels()
																	filtered := make([]string, 0, len(all))
																	for _, lbl := range all {
																		if lbl == playPauseLbl || lbl == muteLbl {
																			continue
																		}
																		filtered = append(filtered, lbl)
																	}
																	return filtered
																default:
																	return keymap.MediaActionLabels()
																}
															}, deepEqual)

															ui.Column().Style(s.Width(s.Fill), s.Gap(12)).Children(func() {
																ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
																	ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(5)).Children(func() {
																		ui.Text("长按触发键").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																		singleKeyRecorderField(kmComboTriggerSig, "点击录制触发键")
																	})
																	ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(5)).Children(func() {
																		ui.Text("组合按键").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																		singleKeyRecorderField(kmComboKeySig, "点击录制组合键")
																	})
																})

																ui.Column().Style(s.Width(s.Fill), s.Gap(5)).Children(func() {
																	ui.Text("动作类型").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																	ui.Row().Style(s.Align(s.Center)).Children(func() {
																		ui.Segmented(kmComboActionTypeSig, "媒体控制", "快捷键", "系统动作").Label("动作类型").OnChange(func() {
																			kmComboActionLabelSig.Set(kmComboActionPlaceholder)
																			kmComboShortcutSig.Set("")
																		})
																	})
																})

																ui.Column().Style(s.Width(s.Fill), s.Gap(5)).Children(func() {
																	ui.Text("执行动作").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																	ui.Show(func() bool { return kmComboActionTypeSig.Get() == 1 }, func() {
																		comboShortcutRecorderField(kmComboShortcutSig)
																	})
																	ui.Show(func() bool { return kmComboActionTypeSig.Get() != 1 }, func() {
																		ui.Select(kmComboActionLabelSig, comboActionOptsMemo).Label("执行动作").Style(s.Width(s.Fill))
																	})
																})
															})
														})
													})

													hairline()

													// Shared Dialog Footer
													ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
														ui.Text(func() string {
															if kmComposerKindSig.Get() == 0 {
																src := kmNewSrcSig.Get()
																dst := kmNewDstSig.Get()
																sc := keymap.ParseKeyLabel(src)
																dc := keymap.ParseKeyLabel(dst)
																if sc != 0 && dc != 0 {
																	if sc == dc {
																		return "两个按键不能相同"
																	}
																	if kmNewSwapSig.Get() {
																		return fmt.Sprintf("%s ↔ %s", src, dst)
																	}
																	return fmt.Sprintf("%s → %s", src, dst)
																}
																return ""
															}
															tID := strings.TrimSpace(kmComboTriggerSig.Get())
															k := strings.TrimSpace(kmComboKeySig.Get())
															if tID != "" && k != "" && strings.EqualFold(tID, k) {
																return "触发键与组合键不能相同"
															}
															if kmComboActionTypeSig.Get() == 1 {
																sc := strings.TrimSpace(kmComboShortcutSig.Get())
																if tID != "" && k != "" && sc != "" {
																	return fmt.Sprintf("长按 %s + %s → %s", formatSingleKeyDisplay(tID), formatSingleKeyDisplay(k), gesture.FormatShortcut(sc))
																}
																return ""
															}
															aLbl := kmComboActionLabelSig.Get()
															if tID != "" && k != "" && aLbl != kmComboActionPlaceholder {
																return fmt.Sprintf("长按 %s + %s → %s", formatSingleKeyDisplay(tID), formatSingleKeyDisplay(k), aLbl)
															}
															return ""
														}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1), s.Width(0), s.Grow(1))

														ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
															ui.Button("取消").OnClick(func() {
																kmShowComposerSig.Set(false)
															})
															ui.PrimaryButton("添加规则").Disabled(func() bool {
																if kmComposerKindSig.Get() == 0 {
																	sc := keymap.ParseKeyLabel(kmNewSrcSig.Get())
																	dc := keymap.ParseKeyLabel(kmNewDstSig.Get())
																	return sc == 0 || dc == 0 || sc == dc
																}
																tID := strings.TrimSpace(kmComboTriggerSig.Get())
																k := strings.TrimSpace(kmComboKeySig.Get())
																if tID == "" || k == "" || strings.EqualFold(tID, k) {
																	return true
																}
																if kmComboActionTypeSig.Get() == 1 {
																	return strings.TrimSpace(kmComboShortcutSig.Get()) == ""
																}
																aLbl := kmComboActionLabelSig.Get()
																return aLbl == kmComboActionPlaceholder
															}).OnClick(func() {
																sel := kmSelectedDevSig.Peek()
																if sel == "" {
																	return
																}
																if kmComposerKindSig.Peek() == 0 {
																	srcCode := keymap.ParseKeyLabel(kmNewSrcSig.Peek())
																	dstCode := keymap.ParseKeyLabel(kmNewDstSig.Peek())
																	if srcCode == 0 || dstCode == 0 || srcCode == dstCode {
																		return
																	}
																	swap := kmNewSwapSig.Peek()
																	mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																		dp.Enabled = true
																		dp.Rules = append(dp.Rules, keymap.Rule{
																			ID:      fmt.Sprintf("rule-%d-%x-%x", time.Now().UnixNano(), srcCode&0xff, dstCode&0xff),
																			Enabled: true,
																			Src:     srcCode,
																			Dst:     dstCode,
																			Swap:    swap,
																		})
																	})
																	kmNewSrcSig.Set(kmSrcPlaceholder)
																	kmNewDstSig.Set(kmDstPlaceholder)
																	kmShowComposerSig.Set(false)
																	return
																}
																tID := strings.TrimSpace(kmComboTriggerSig.Peek())
																k := strings.TrimSpace(kmComboKeySig.Peek())
																if tID == "" || k == "" || strings.EqualFold(tID, k) {
																	return
																}
																actType := "media"
																actID := ""
																switch kmComboActionTypeSig.Peek() {
																case 1:
																	actType = "shortcut"
																	actID = strings.TrimSpace(kmComboShortcutSig.Peek())
																case 2:
																	aLbl := kmComboActionLabelSig.Peek()
																	if aLbl == kmComboActionPlaceholder {
																		return
																	}
																	actType = "system"
																	actID = gesture.ParseSystemActionLabel(aLbl)
																default:
																	aLbl := kmComboActionLabelSig.Peek()
																	if aLbl == kmComboActionPlaceholder {
																		return
																	}
																	actType = "media"
																	actID = keymap.ParseMediaActionLabel(aLbl)
																}
																if actID == "" {
																	return
																}
																rep := keymap.DefaultRepeatForAction(actType, actID)
																mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																	dp.Enabled = true
																	out := make([]keymap.HoldComboRule, 0, len(dp.Combos)+1)
																	for _, existing := range dp.Combos {
																		if !(existing.TriggerKey == tID && existing.ComboKey == k) {
																			out = append(out, existing)
																		}
																	}
																	out = append(out, keymap.HoldComboRule{
																		ID:         fmt.Sprintf("combo-%d-%s-%s", time.Now().UnixNano(), tID, k),
																		Enabled:    true,
																		TriggerKey: tID,
																		ComboKey:   k,
																		ActionType: actType,
																		Action:     actID,
																		Repeat:     rep,
																	})
																	dp.Combos = out
																})
																kmComboTriggerSig.Set("")
																kmComboKeySig.Set("")
																kmComboActionLabelSig.Set(kmComboActionPlaceholder)
																kmComboShortcutSig.Set("")
																kmShowComposerSig.Set(false)
															})
														})
													})
												})

												// Unified Rule List (Single-Key Remaps + Hold-Key Combos)
												selectedDevEnabled := func() bool {
													sel := kmSelectedDevSig.Get()
													for _, d := range kmMergedDevsMemo.Get() {
														if d.Product == sel {
															return d.Enabled
														}
													}
													return true
												}
												ui.ScrollView().Style(
													s.Width(s.Fill),
													s.Height(0),
													s.Grow(1),
													s.MinHeight(0),
													s.Padding(12, 16),
													s.When(func() bool { return !selectedDevEnabled() }, s.Opacity(settingsDisabledOpacity)),
												).Children(func() {
													ui.Column().Style(s.Width(s.Fill), s.Gap(12)).Children(func() {
														ui.Show(func() bool { return len(selectedRulesMemo.Get()) == 0 && len(selectedCombosMemo.Get()) == 0 }, func() {
															ui.Text("该键盘暂无改键或组合快捷键规则，点击右上角「+ 新建规则」添加。").Style(
																s.FontSize(12),
																s.TextColor(s.Palette.TextMuted),
																s.Padding(20, 4),
															)
														})

														// Section A: Single-key remapping
														ui.Show(func() bool { return len(selectedRulesMemo.Get()) > 0 }, func() {
															ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
																ui.Text(func() string {
																	return fmt.Sprintf("单键映射 (%d)", len(selectedRulesMemo.Get()))
																}).Style(s.FontSize(11), s.FontWeight(s.Semibold), s.TextColor(s.Palette.TextMuted))

																ui.For(selectedRulesMemo, func(r keymap.Rule) string { return r.ID }, func(r keymap.Rule) {
																	rid := r.ID
																	isSwap := r.Swap
																	srcLabel := keymap.KeyLabel(r.Src)
																	dstLabel := keymap.KeyLabel(r.Dst)
																	ruleEnSig := ui.NewSignal(r.Enabled)
																	ui.Row().Style(
																		s.Width(s.Fill),
																		s.Padding(8, 11),
																		s.Radius(8),
																		s.Background(settingsFlatRowBg),
																		s.Align(s.Center),
																		s.Justify(s.SpaceBetween),
																		s.Gap(8),
																	).Children(func() {
																		ui.Row().Style(s.Align(s.Center), s.Gap(7), s.Width(0), s.Grow(1)).Children(func() {
																			ui.Text(srcLabel).Style(
																				s.FontSize(12),
																				s.FontWeight(s.Medium),
																				s.Padding(3, 8),
																				s.Radius(6),
																				s.Background(s.Palette.Background),
																				s.BorderWidth(1),
																				s.BorderColor(s.Palette.Border),
																				s.MaxLines(1),
																			)
																			if isSwap {
																				ui.Text("↔ 互换").Style(
																					s.FontSize(10.5),
																					s.FontWeight(s.Semibold),
																					s.Padding(2, 7),
																					s.Radius(5),
																					s.Background(settingsAccentTint),
																					s.TextColor(s.Palette.Accent),
																					s.NoShrink(true),
																				)
																			} else {
																				ui.Text("→ 映射").Style(
																					s.FontSize(10.5),
																					s.FontWeight(s.Medium),
																					s.Padding(2, 7),
																					s.Radius(5),
																					s.Background(settingsChipBg),
																					s.TextColor(s.Palette.TextMuted),
																					s.NoShrink(true),
																				)
																			}
																			ui.Text(dstLabel).Style(
																				s.FontSize(12),
																				s.FontWeight(s.Medium),
																				s.Padding(3, 8),
																				s.Radius(6),
																				s.Background(s.Palette.Background),
																				s.BorderWidth(1),
																				s.BorderColor(s.Palette.Border),
																				s.MaxLines(1),
																			)
																		})
																		ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
																			ui.Switch(ruleEnSig, "").Label("启用规则").OnChange(func() {
																				if sel := kmSelectedDevSig.Peek(); sel != "" {
																					en := ruleEnSig.Peek()
																					mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																						for i := range dp.Rules {
																							if dp.Rules[i].ID == rid {
																								dp.Rules[i].Enabled = en
																							}
																						}
																					})
																				}
																			})
																			ui.Text("×").Style(
																				s.FontSize(14),
																				s.TextColor(s.Palette.TextMuted),
																				s.Padding(2, 5),
																				s.Radius(5),
																				s.Cursor(s.CursorPointer),
																				s.Hover(s.Background(s.Palette.SurfaceHover), s.TextColor(s.Palette.Text)),
																			).OnClick(func() {
																				if sel := kmSelectedDevSig.Peek(); sel != "" {
																					mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																						out := make([]keymap.Rule, 0, len(dp.Rules))
																						for _, er := range dp.Rules {
																							if er.ID != rid {
																								out = append(out, er)
																							}
																						}
																						dp.Rules = out
																					})
																				}
																			})
																		})
																	})
																})
															})
														})

														// Section B: Hold-Key Combos
														ui.Show(func() bool { return len(selectedCombosMemo.Get()) > 0 }, func() {
															ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
																ui.Text(func() string {
																	return fmt.Sprintf("长按组合键 (%d)", len(selectedCombosMemo.Get()))
																}).Style(s.FontSize(11), s.FontWeight(s.Semibold), s.TextColor(s.Palette.TextMuted))

																ui.For(selectedCombosMemo, func(c keymap.HoldComboRule) string { return c.ID }, func(c keymap.HoldComboRule) {
																	cid := c.ID
																	comboEnSig := ui.NewSignal(c.Enabled)
																	typeBadge := "→ 媒体"
																	actDisplay := keymap.MediaActionLabel(c.Action)
																	if c.ActionType == "shortcut" {
																		typeBadge = "→ 快捷键"
																		actDisplay = gesture.FormatShortcut(c.Action)
																	} else if c.ActionType == "system" {
																		typeBadge = "→ 系统"
																		actDisplay = gesture.FormatSystemAction(c.Action)
																	}

																	ui.Row().Style(
																		s.Width(s.Fill),
																		s.Padding(8, 11),
																		s.Radius(8),
																		s.Background(settingsFlatRowBg),
																		s.Align(s.Center),
																		s.Justify(s.SpaceBetween),
																		s.Gap(8),
																	).Children(func() {
																		ui.Row().Style(s.Align(s.Center), s.Gap(6), s.Width(0), s.Grow(1)).Children(func() {
																			ui.Text("长按 " + c.TriggerKey).Style(
																				s.FontSize(12),
																				s.FontWeight(s.Medium),
																				s.Padding(3, 8),
																				s.Radius(6),
																				s.Background(s.Palette.Background),
																				s.BorderWidth(1),
																				s.BorderColor(settingsAccentBorder),
																				s.NoShrink(true),
																			)
																			ui.Text("+").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
																			ui.Text(c.ComboKey).Style(
																				s.FontSize(12),
																				s.FontWeight(s.Medium),
																				s.Padding(3, 8),
																				s.Radius(6),
																				s.Background(s.Palette.Background),
																				s.BorderWidth(1),
																				s.BorderColor(s.Palette.Border),
																				s.NoShrink(true),
																			)
																			ui.Text(typeBadge).Style(
																				s.FontSize(10.5),
																				s.FontWeight(s.Semibold),
																				s.Padding(2, 7),
																				s.Radius(5),
																				s.Background(settingsAccentTint),
																				s.TextColor(s.Palette.Accent),
																				s.When(func() bool { return c.ActionType != "media" },
																					s.Background(settingsChipBg),
																					s.TextColor(s.Palette.TextMuted),
																				),
																				s.NoShrink(true),
																			)
																			ui.Text(actDisplay).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
																			if c.Repeat {
																				ui.Text("连发").Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
																			}
																		})
																		ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
																			ui.Switch(comboEnSig, "").Label("启用组合键").OnChange(func() {
																				if sel := kmSelectedDevSig.Peek(); sel != "" {
																					en := comboEnSig.Peek()
																					mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																						for i := range dp.Combos {
																							if dp.Combos[i].ID == cid {
																								dp.Combos[i].Enabled = en
																							}
																						}
																					})
																				}
																			})
																			ui.Text("×").Style(
																				s.FontSize(14),
																				s.TextColor(s.Palette.TextMuted),
																				s.Padding(2, 5),
																				s.Radius(5),
																				s.Cursor(s.CursorPointer),
																				s.Hover(s.Background(s.Palette.SurfaceHover), s.TextColor(s.Palette.Text)),
																			).OnClick(func() {
																				if sel := kmSelectedDevSig.Peek(); sel != "" {
																					mutateDeviceProfile(sel, func(dp *keymap.DeviceProfile) {
																						out := make([]keymap.HoldComboRule, 0, len(dp.Combos))
																						for _, ec := range dp.Combos {
																							if ec.ID != cid {
																								out = append(out, ec)
																							}
																						}
																						dp.Combos = out
																					})
																				}
																			})
																		})
																	})
																})
															})
														})
													})
												})
											})
										})
									})
								})
							})
						},

						// Tab 2: Right-Click Gestures (Rules | Appearance & Trigger | Exclusions)
						func() {
							ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(10)).Children(func() {
								settingsPageHeader("右键手势", "按住鼠标右键绘制轨迹或配合滚轮触发快捷键与系统动作", nil)
								ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
									ui.Segmented(gestureSubTabSig, "手势规则", "应用排除").Label("手势子标签页")
									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										ui.Text("启用右键手势").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Switch(enabledSig, "").Label("启用右键手势")
									})
								})

								ui.TabPanels(gestureSubTabSig,
									// Sub-tab 0: Rules & Editor + Appearance & Trigger
									func() {
										ui.Column().Style(
											s.Width(s.Fill),
											s.Height(s.Fill),
											s.Grow(1),
											s.MinHeight(0),
											s.Gap(10),
											s.When(func() bool { return !enabledSig.Get() }, s.Opacity(settingsDisabledOpacity)),
										).Children(func() {
											ui.Column().Style(
												s.Width(s.Fill),
												s.Height(0),
												s.Grow(1),
												s.MinHeight(0),
												s.Background(s.Palette.Surface),
												s.BorderWidth(1),
												s.BorderColor(s.Palette.Border),
												s.Radius(10),
											).Children(func() {
												settingsMasterDetail(settingsMasterWidth, func() {
													// Left column: scope selector + rule list + add/delete
													ui.Column().Style(
														s.Width(s.Fill),
														s.Height(s.Fill),
														s.MinHeight(0),
														s.Padding(10, 8),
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
												s.Hover(s.Background(s.Palette.SurfaceHover)),
												s.When(func() bool { return selectedID.Get() == ruleID },
													s.Background(settingsAccentTint),
												),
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
													s.Hover(s.Background(s.Palette.SurfaceHover)),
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
							}, func() {
								gestureRuleEditor(func() {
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
										gesturePreviewArea(func() {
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
													setPadHovered := func(hovered bool) {
														if a.gestureSvc != nil {
															a.gestureSvc.SetGesturePadHovered(hovered)
														}
													}
													ui.OnCleanup(func() { setPadHovered(false) })

													ui.Box().Ref(&padEl).OnHover(setPadHovered).Style(
														s.Width(s.Fill),
														s.Grow(1),
														s.MinHeight(80),
														s.Radius(8),
														s.Background(settingsFlatRowBg),
														s.BorderColor(s.Palette.BorderStrong),
														s.Cursor(s.CursorCrosshair),
													).Draw(func(p *ui.Painter, r ui.Rect) {
														cx := r.X + r.W/2
														cy := r.Y + r.H/2
														guideCol := s.Palette.Border
														var guide ui.Path
														guide.MoveTo(r.X+16, cy).LineTo(r.X+r.W-16, cy)
														guide.MoveTo(cx, r.Y+16).LineTo(cx, r.Y+r.H-16)
														p.StrokePath(&guide, 1, guideCol)

														showTrail := showTrailSig.Peek()
														trailCol := s.Hex(trailColorSig.Peek())
														if !showTrail {
															trailCol = s.Palette.TextMuted
														}
														strokeW := float32(trailWidthSig.Peek())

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
															p.StrokePath(&path, strokeW, trailCol)
															var dot ui.Path
															dot.Circle(r.X+float32(stroke[0].X), r.Y+float32(stroke[0].Y), max(float32(3.5), strokeW*1.15))
															p.FillPath(&dot, trailCol)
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
															drawPatternAnimated(p, r, pat, progress, alpha, trailCol, strokeW)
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
														s.MinHeight(80),
														s.Radius(8),
														s.Background(settingsFlatRowBg),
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
						})

						// Compact Appearance & Trigger card synced with live canvas above
						ui.Column().Style(
							s.Width(s.Fill),
							s.NoShrink(true),
							s.Background(s.Palette.Surface),
							s.BorderWidth(1),
							s.BorderColor(s.Palette.Border),
							s.Radius(10),
							s.Padding(10, 14),
							s.Gap(8),
						).Children(func() {
							ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
								ui.Row().Style(s.Align(s.Center), s.Gap(18)).Children(func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(7)).Children(func() {
										ui.Text("显示轨迹线").Style(s.FontSize(12.5))
										ui.Switch(showTrailSig, "").Label("显示轨迹线")
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(7)).Children(func() {
										ui.Text("屏幕底部提示").Style(s.FontSize(12.5))
										ui.Switch(showHUDSig, "").Label("屏幕底部提示")
									})
								})
								ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
									ui.Text("轨迹颜色").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
									for _, hex := range presetTrailColors {
										cHex := hex
										ui.Box().Style(
											s.Width(18),
											s.Height(18),
											s.Radius(9),
											s.Background(s.Hex(cHex)),
											s.BorderWidth(1.5),
											s.BorderColor(s.Palette.BorderStrong),
											s.Cursor(s.CursorPointer),
											s.When(func() bool { return strings.EqualFold(trailColorSig.Get(), cHex) },
												s.BorderWidth(2),
												s.BorderColor(s.Palette.Text),
											),
										).OnClick(func() {
											trailColorSig.Set(cHex)
											padEl.Repaint()
										})
									}
								})
							})

							ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(14)).Children(func() {
								ui.Row().Style(s.Width(0), s.Grow(1), s.Align(s.Center), s.Gap(6)).Children(func() {
									ui.Text("粗细").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
									ui.Slider(trailWidthSig, 2, 8).Label("轨迹线粗细").Style(s.Grow(1))
									ui.Textf("%.1f pt", trailWidthSig).Style(s.Width(42), s.NoShrink(true), s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
								})
								ui.Row().Style(s.Width(0), s.Grow(1), s.Align(s.Center), s.Gap(6)).Children(func() {
									ui.Text("阈值").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
									ui.Slider(thresholdSig, 6, 36).Label("触发距离阈值").Style(s.Grow(1))
									ui.Textf("%.0f pt", thresholdSig).Style(s.Width(38), s.NoShrink(true), s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
								})
								ui.Row().Style(s.Width(0), s.Grow(1), s.Align(s.Center), s.Gap(6)).Children(func() {
									ui.Text("静止取消").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
									ui.Slider(idleCancelMsSig, 0, 2500).Label("静止自动取消").Style(s.Grow(1))
									ui.Text(func() string {
										ms := int(math.Round(idleCancelMsSig.Get()))
										if ms < 300 {
											return "关闭"
										}
										return fmt.Sprintf("%.1f s", float64(ms)/1000.0)
									}).Style(s.Width(38), s.NoShrink(true), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
								})
							})
						})
						})
									},
									// Sub-tab 1: App Exclusions
									func() {
										ui.Row().Style(
											s.Width(s.Fill),
											s.Height(s.Fill),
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
																parts := strings.Split(bid, ".")
																label = parts[len(parts)-1]
															}
															bmp := getAppIcon(bid)
															ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8), s.Padding(4, 0)).Children(func() {
																if bmp != nil {
																	ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true), s.Radius(4))
																}
																ui.Column().Style(s.Width(0), s.Grow(1)).Children(func() {
																	ui.Text(label).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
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
																parts := strings.Split(bid, ".")
																name = parts[len(parts)-1]
															}
															bmp := getAppIcon(bid)
															ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8), s.Padding(4, 0)).Children(func() {
																if bmp != nil {
																	ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true), s.Radius(4))
																}
																ui.Column().Style(s.Width(0), s.Grow(1)).Children(func() {
																	ui.Text(name).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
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
									},
								).Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0))
							})
						},

					// Tab 1: Mouse & Scroll Wheel (Per-Device Master-Detail)
					func() {
						mouseDisplayButtonsMemo := ui.NewMemoFunc(func() []gesture.ButtonRule {
							return buildDisplayButtonsForMouse(mouseSelectedKeySig.Get())
						}, deepEqual)

						ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(10)).Children(func() {
							// Top header row with refresh button
							settingsPageHeader("鼠标与滚轮", "为不同鼠标独立配置滚轮方向、速度倍率与按键映射（支持罗技 HID++ 动态识别）", func() {
								ui.Button("刷新设备").OnClick(func() {
									if a.gestureSvc == nil {
										return
									}
									go func() {
										a.gestureSvc.RefreshMice()
										time.Sleep(300 * time.Millisecond)
										mice := a.gestureSvc.ConnectedMice()
										status := a.gestureSvc.LogiDeviceStatus()
										trusted := a.gestureSvc.IsInputMonitoringTrusted()
										conflicts := detectConflictingMouseApps()
										if w := a.settingsWin; w != nil {
											w.Update(func() {
												mouseLiveDevsSig.Set(mice)
												logiStatusSig.Set(status)
												inputTrustedSig.Set(trusted)
												mouseConflictAppsSig.Set(conflicts)
												if mouseSelectedKeySig.Peek() == "" && len(mice) > 0 {
													mouseSelectedKeySig.Set(mice[0].Product)
												}
											})
										}
									}()
								})
							})

							// Third-party mouse utility conflict warning banner
							ui.Show(func() bool { return len(mouseConflictAppsSig.Get()) > 0 }, func() {
								settingsWarningBanner(func() string {
									apps := mouseConflictAppsSig.Get()
									return fmt.Sprintf("检测到 %s 正在运行：与 Tack 同时开启鼠标按键自定义或滚轮反转可能导致按键冲突、双重触发或滚轮方向抵消，建议二选一。", strings.Join(apps, "、"))
								}, nil)
							})

							ui.AlertDialog(
								mouseDeleteConfirmOpenSig,
								func() string { return "删除「" + mouseDeleteTargetSig.Get() + "」的独立配置？" },
								"将清除该鼠标的滚轮方向、速度倍率与按键映射，此操作无法撤销。",
								ui.AlertButton{Label: "取消"},
								ui.AlertButton{
									Label:       "删除",
									Destructive: true,
									OnClick: func() {
										target := mouseDeleteTargetSig.Peek()
										if target == "" {
											return
										}
										list := gesture.CloneMouseProfiles(mouseProfilesSig.Peek())
										next := make([]gesture.MouseProfile, 0, len(list))
										for _, p := range list {
											if !strings.EqualFold(p.Product, target) {
												next = append(next, p)
											}
										}
										mouseProfilesSig.Set(next)
										if strings.EqualFold(mouseSelectedKeySig.Peek(), target) {
											mouseSelectedKeySig.Set("")
										}
										mouseDeleteTargetSig.Set("")
										persistConfig()
									},
								},
							)

							// Master-Detail Surface
							ui.Column().Style(
								s.Width(s.Fill),
								s.Height(0),
								s.Grow(1),
								s.MinHeight(0),
								s.Background(s.Palette.Surface),
								s.BorderWidth(1),
								s.BorderColor(s.Palette.Border),
								s.Radius(10),
							).Children(func() {
								settingsMasterDetail(settingsMasterWidth, func() {
									// Left Pane: Connected & Saved Mice + Global Default
									ui.Column().Style(
										s.Width(s.Fill),
										s.Height(s.Fill),
										s.MinHeight(0),
										s.Padding(10, 8),
										s.Gap(6),
									).Children(func() {
										ui.ScrollView().Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0)).Children(func() {
											ui.Column().Style(s.Width(s.Fill), s.Gap(3)).Children(func() {
												ui.Show(func() bool { return len(mouseMergedDevsMemo.Get()) == 0 }, func() {
													ui.Text("未检测到外接鼠标").Style(
														s.FontSize(11.5),
														s.TextColor(s.Palette.TextMuted),
														s.Padding(8, 10),
													)
												})
												ui.For(mouseMergedDevsMemo, func(m mouseListItem) string { return m.Product }, func(m mouseListItem) {
													prod := m.Product
													statusSub := func() string {
														var cur mouseListItem
														found := false
														for _, item := range mouseMergedDevsMemo.Get() {
															if strings.EqualFold(item.Product, prod) {
																cur = item
																found = true
																break
															}
														}
														if !found || !cur.Online {
															return "离线 · 独立配置"
														}
														tr := "外接"
														tl := strings.ToLower(cur.Transport)
														if strings.Contains(tl, "bluetooth") {
															tr = "蓝牙"
														} else if strings.Contains(tl, "usb") {
															tr = "USB"
														}
														if cur.IsLogitech {
															if cur.LogiHIDPPReady {
																return tr + " · 罗技 HID++"
															}
															return tr + " · 罗技"
														}
														return tr + " · 已连接"
													}
													ui.Row().Style(
														s.Width(s.Fill),
														s.Padding(8, 10),
														s.Radius(8),
														s.Align(s.Center),
														s.Justify(s.SpaceBetween),
														s.Gap(6),
														s.Cursor(s.CursorPointer),
														s.Hover(s.Background(s.Palette.SurfaceHover)),
														s.When(func() bool { return strings.EqualFold(mouseSelectedKeySig.Get(), prod) },
															s.Background(settingsAccentTint),
														),
													).OnClick(func() {
														mouseSelectedKeySig.Set(prod)
													}).ContextMenu(func(menu *ui.Menu) {
														for _, item := range mouseMergedDevsMemo.Peek() {
															if strings.EqualFold(item.Product, prod) && !item.Online && item.HasProfile {
																menu.Item("删除独立配置…").Danger().OnClick(func() {
																	mouseDeleteTargetSig.Set(prod)
																	mouseDeleteConfirmOpenSig.Set(true)
																})
																break
															}
														}
													}).Children(func() {
														ui.Column().Style(
															s.Width(0),
															s.Grow(1),
															s.Gap(2),
														).Children(func() {
															ui.Text(prod).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
															ui.Text(statusSub).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
														})
													})
												})
											})
										})

										hairline()

										// Pinned Global Default item
										ui.Row().Style(
											s.Width(s.Fill),
											s.Padding(8, 10),
											s.Radius(8),
											s.Align(s.Center),
											s.Cursor(s.CursorPointer),
											s.Hover(s.Background(s.Palette.SurfaceHover)),
											s.When(func() bool { return mouseSelectedKeySig.Get() == "" },
												s.Background(settingsAccentTint),
											),
										).OnClick(func() {
											mouseSelectedKeySig.Set("")
										}).Children(func() {
											ui.Column().Style(s.Width(s.Fill), s.Gap(2)).Children(func() {
												ui.Text("通用默认").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
												ui.Text("未单独配置的鼠标").Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
											})
										})
									})

									// Right Pane: Selected Mouse Settings
								}, func() {
									ui.ScrollView().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0)).Children(func() {
										ui.Column().Style(s.Width(s.Fill), s.Padding(12, 14), s.Gap(10)).Children(func() {
											// Selected Device Header
											ui.Dynamic(func() {
												sel := mouseSelectedKeySig.Get()
												live, hasLive := findLiveMouse(sel)
												_, _, _, _, isCustom := resolveMouseUI(sel)
												title := sel
												subtitle := ""
												if sel == "" {
													title = "通用默认"
													subtitle = "当外接鼠标没有独立配置时使用此设置"
												} else if hasLive && live.Online {
													if live.IsLogitech {
														if live.LogiHIDPPReady {
															subtitle = fmt.Sprintf("罗技 HID++ 2.0 已就绪（检测到 %d 个可扩展键）", len(live.LogiSpecialCIDs))
														} else if live.LogiPermDenied || !inputTrustedSig.Get() {
															subtitle = "罗技鼠标（如需映射模式切换键/拇指键，请开启输入监控权限）"
														} else {
															subtitle = "罗技鼠标"
														}
													} else {
														subtitle = "标准 HID 鼠标 · 独立配置"
													}
												} else {
													subtitle = "已保存的离线配置"
												}
												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
													ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
														ui.Text(title).Style(s.FontSize(13), s.FontWeight(s.Semibold), s.MaxLines(1))
														ui.Text(subtitle).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
													})
													if sel != "" && isCustom {
														ui.Text("独立配置").Style(
															s.FontSize(10.5),
															s.TextColor(s.Palette.Accent),
															s.Padding(3, 8),
															s.Radius(6),
															s.Background(settingsAccentTint),
														)
													} else if sel != "" {
														ui.Text("继承通用默认").Style(
															s.FontSize(10.5),
															s.TextColor(s.Palette.TextMuted),
															s.Padding(3, 8),
															s.Radius(6),
															s.Background(s.Palette.SurfaceHover),
														)
													}
												})
											})

											// Scroll wheel card
											revSig := ui.NewSignal(false)
											speedIdxSig := ui.NewSignal(1)
											btnsEnSig := ui.NewSignal(true)
											syncingRightPane := false

											ui.Effect(func() {
												sel := mouseSelectedKeySig.Get()
												rev, sp, btnsEn, _, _ := resolveMouseUI(sel)
												syncingRightPane = true
												revSig.Set(rev)
												speedIdxSig.Set(scrollSpeedToIdx(sp))
												btnsEnSig.Set(btnsEn)
												syncingRightPane = false
											})

											ui.Column().Style(
												s.Width(s.Fill),
												s.Background(settingsFlatRowBg),
												s.Radius(10),
												s.Padding(10, 14),
												s.Gap(10),
											).Children(func() {
												settingsRow("反转鼠标滚轮方向", "仅外接鼠标，不影响触控板", func() {
													ui.Switch(revSig, "").Label("反转鼠标滚轮方向").OnChange(func() {
														if syncingRightPane {
															return
														}
														want := revSig.Peek()
														mutateSelectedMouse(mouseSelectedKeySig.Peek(), func(rev *bool, _ *float64, _ *bool, _ *[]gesture.ButtonRule) {
															*rev = want
														})
													})
												})

												ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
													ui.Text("滚轮速度").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
													ui.Segmented(speedIdxSig, "0.5×", "1.0×", "1.5×", "2.0×", "3.0×").Label("滚轮速度").OnChange(func() {
														if syncingRightPane {
															return
														}
														idx := speedIdxSig.Peek()
														if idx < 0 || idx >= len(scrollSpeedOptions) {
															idx = 1
														}
														want := scrollSpeedOptions[idx]
														mutateSelectedMouse(mouseSelectedKeySig.Peek(), func(_ *bool, sp *float64, _ *bool, _ *[]gesture.ButtonRule) {
															*sp = want
														})
													})
												})
											})

											// Mouse buttons master row (flat)
											settingsFlatRow(func() {
												settingsRow("启用鼠标按键自定义", "", func() {
													ui.Switch(btnsEnSig, "").Label("启用鼠标按键自定义").OnChange(func() {
														if syncingRightPane {
															return
														}
														want := btnsEnSig.Peek()
														mutateSelectedMouse(mouseSelectedKeySig.Peek(), func(_ *bool, _ *float64, btnsEn *bool, _ *[]gesture.ButtonRule) {
															*btnsEn = want
														})
													})
												})
											})

											// Dynamic Button Cards
											ui.Column().Style(
												s.Width(s.Fill),
												s.Gap(8),
												s.When(func() bool { return !btnsEnSig.Get() }, s.Opacity(0.45)),
											).Children(func() {
												ui.For(mouseDisplayButtonsMemo, func(r gesture.ButtonRule) string {
													return mouseSelectedKeySig.Get() + "|" + string(r.Button)
												}, func(r gesture.ButtonRule) {
													btnID := r.Button
													title, subtitle := gesture.ButtonDisplayMeta(btnID)
													_, isExtraStd := gesture.ParseStandardButtonNumber(btnID)
													isDeletable := isExtraStd && btnID != gesture.ButtonMiddle && btnID != gesture.ButtonForward && btnID != gesture.ButtonBack

													initActIdx := 0
													switch r.Action {
													case gesture.ActionSystem:
														initActIdx = 1
													case gesture.ActionCommand:
														initActIdx = 2
													}
													initSys := r.SystemAction
													if initSys == "" {
														initSys = gesture.SystemQuitApp
													}
													edEn := ui.NewSignal(r.Enabled)
													edActIdx := ui.NewSignal(initActIdx)
													edShortcut := ui.NewSignal(r.Shortcut)
													edSysLabel := ui.NewSignal(gesture.FormatSystemAction(initSys))
													edCommand := ui.NewSignal(r.Command)
													syncingCard := false

													ui.Effect(func() {
														for _, cur := range mouseDisplayButtonsMemo.Get() {
															if cur.Button == btnID {
																syncingCard = true
																edEn.Set(cur.Enabled)
																actIdx := 0
																switch cur.Action {
																case gesture.ActionSystem:
																	actIdx = 1
																case gesture.ActionCommand:
																	actIdx = 2
																}
																edActIdx.Set(actIdx)
																sysAct := cur.SystemAction
																if sysAct == "" {
																	sysAct = gesture.SystemQuitApp
																}
																edSysLabel.Set(gesture.FormatSystemAction(sysAct))
																edShortcut.Set(cur.Shortcut)
																edCommand.Set(cur.Command)
																syncingCard = false
																break
															}
														}
													})

													initCardEffect := true
													ui.Effect(func() {
														en := edEn.Get()
														actIdx := edActIdx.Get()
														sc := edShortcut.Get()
														sysLbl := edSysLabel.Get()
														cmd := edCommand.Get()
														if initCardEffect {
															initCardEffect = false
															return
														}
														if syncingCard {
															return
														}
														mutateSelectedMouse(mouseSelectedKeySig.Peek(), func(_ *bool, _ *float64, _ *bool, btns *[]gesture.ButtonRule) {
															act := gesture.ActionShortcut
															switch actIdx {
															case 1:
																act = gesture.ActionSystem
															case 2:
																act = gesture.ActionCommand
															}
															sysAct := gesture.ParseSystemActionLabel(sysLbl)
															for i := range *btns {
																if (*btns)[i].Button == btnID {
																	(*btns)[i].Enabled = en
																	(*btns)[i].Action = act
																	(*btns)[i].Shortcut = sc
																	(*btns)[i].SystemAction = sysAct
																	(*btns)[i].Command = cmd
																	return
																}
															}
															*btns = append(*btns, gesture.ButtonRule{
																Button:       btnID,
																Name:         title,
																Enabled:      en,
																Action:       act,
																Shortcut:     sc,
																SystemAction: sysAct,
																Command:      cmd,
															})
														})
													})

													ui.Column().Style(
														s.Width(s.Fill),
														s.Background(settingsFlatRowBg),
														s.Radius(10),
														s.Padding(10, 12),
														s.Gap(8),
													).Children(func() {
														ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
															ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
																ui.Text(title).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
																if subtitle != "" {
																	ui.Text(subtitle).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
																}
															})
															ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
																if isDeletable {
																	ui.Button("删除").OnClick(func() {
																		mutateSelectedMouse(mouseSelectedKeySig.Peek(), func(_ *bool, _ *float64, _ *bool, btns *[]gesture.ButtonRule) {
																			next := make([]gesture.ButtonRule, 0, len(*btns))
																			for _, item := range *btns {
																				if item.Button != btnID {
																					next = append(next, item)
																				}
																			}
																			*btns = next
																		})
																	})
																}
																ui.Switch(edEn, "").Label(title).Disabled(func() bool { return !btnsEnSig.Get() })
															})
														})

														ui.Row().Style(s.Width(s.Fill), s.Align(s.Center)).Children(func() {
															ui.Segmented(edActIdx, "快捷键", "系统动作", "命令").Label(title + "动作类型").Disabled(func() bool { return !btnsEnSig.Get() })
														})

														ui.Dynamic(func() {
															switch edActIdx.Get() {
															case 0:
																shortcutRecorderFieldDisabled(edShortcut, func() bool { return !btnsEnSig.Get() })
															case 1:
																ui.Select(edSysLabel, gesture.SystemActionLabels()).Label(title + "系统动作").Style(s.Width(s.Fill)).Disabled(func() bool { return !btnsEnSig.Get() })
															default:
																ui.TextInput(edCommand).Placeholder("例如：https://... 或 /Applications/Safari.app 或 shell 命令").Style(s.Width(s.Fill)).Disabled(func() bool { return !btnsEnSig.Get() })
															}
														})
													})
												})
											})

											// Bottom reset button (outside disabled container)
											ui.Row().Style(s.Width(s.Fill), s.Justify(s.End)).Children(func() {
												ui.Button(func() string {
													if mouseSelectedKeySig.Get() == "" {
														return "恢复默认按键"
													}
													return "移除独立配置（恢复通用默认）"
												}).OnClick(func() {
													sel := mouseSelectedKeySig.Peek()
													if sel == "" {
														defs := gesture.DefaultButtonRules()
														buttonsSig.Set(defs)
														persistConfig()
														return
													}
													mouseDeleteTargetSig.Set(sel)
													mouseDeleteConfirmOpenSig.Set(true)
												})
											})
										})
									})
								})
							})
						})
					},

					// Tab 2: Window Switcher
					func() {
						initSwitcherEffect := true
						ui.Effect(func() {
							switcherShortcutSig.Get()
							idx := switcherModeIdxSig.Get()
							if idx == 1 {
								switcherModeSig.Set("compact")
							} else {
								switcherModeSig.Set("grid")
							}
							if initSwitcherEffect {
								initSwitcherEffect = false
								return
							}
							if syncingGeneral {
								return
							}
							persistConfig()
						})

						type pinnedCardItem struct {
							Index int
							App   gesture.PinnedApp
						}
						type pinnedCardRow struct {
							Key   string
							Items []pinnedCardItem
						}
						type runningCardRow struct {
							Key   string
							Items []gesturemod.AppInfo
						}

						const gridCols = 4
						pinnedRowsMemo := ui.NewMemoFunc(func() []pinnedCardRow {
							list := pinnedAppsSig.Get()
							var rows []pinnedCardRow
							for i := 0; i < len(list); i += gridCols {
								end := i + gridCols
								if end > len(list) {
									end = len(list)
								}
								items := make([]pinnedCardItem, 0, end-i)
								keys := make([]string, 0, end-i)
								for j := i; j < end; j++ {
									items = append(items, pinnedCardItem{Index: j, App: list[j]})
									keys = append(keys, list[j].BundleID)
								}
								rows = append(rows, pinnedCardRow{
									Key:   strings.Join(keys, "|"),
									Items: items,
								})
							}
							return rows
						}, deepEqual)

						unpinnedRunningRowsMemo := ui.NewMemoFunc(func() []runningCardRow {
							pinnedSet := make(map[string]bool)
							for _, p := range pinnedAppsSig.Get() {
								if p.BundleID != "" {
									pinnedSet[p.BundleID] = true
								}
							}
							var unpinned []gesturemod.AppInfo
							for _, appInfo := range runningSig.Get() {
								if appInfo.BundleID != "" && !pinnedSet[appInfo.BundleID] {
									unpinned = append(unpinned, appInfo)
								}
							}
							var rows []runningCardRow
							for i := 0; i < len(unpinned); i += gridCols {
								end := i + gridCols
								if end > len(unpinned) {
									end = len(unpinned)
								}
								keys := make([]string, 0, end-i)
								for j := i; j < end; j++ {
									keys = append(keys, unpinned[j].BundleID)
								}
								rows = append(rows, runningCardRow{
									Key:   strings.Join(keys, "|"),
									Items: unpinned[i:end],
								})
							}
							return rows
						}, deepEqual)

						ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0), s.Gap(10)).Children(func() {
							settingsPageHeader("窗口切换", "固定常用应用顺序、悬停查看多窗口缩略图与未读消息角标", nil)
							// Hotkey bar with quick presets and system-shortcut conflict notice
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
								ui.Row().Style(
									s.Width(s.Fill),
									s.Align(s.Center),
									s.Gap(10),
								).Children(func() {
									ui.Text("呼出快捷键").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.NoShrink(true))
									shortcutRecorderField(switcherShortcutSig)
									ui.Button("设为 ⌘⇥").OnClick(func() {
										switcherShortcutSig.Set("Super+Tab")
									})
									ui.Button("设为 ⌥⇥").OnClick(func() {
										switcherShortcutSig.Set("Alt+Tab")
									})
									ui.Button("测试呼出").OnClick(func() {
										if a.gestureSvc == nil {
											return
										}
										action := gesture.SystemWindowSwitcher
										if switcherModeSig.Peek() == "compact" {
											action = "window_switcher_compact"
										}
										go func() {
											_ = a.gestureSvc.PerformSystemAction(action)
										}()
									})
								})
								ui.Row().Style(
									s.Width(s.Fill),
									s.Align(s.Center),
									s.Gap(10),
								).Children(func() {
									ui.Text("快捷键样式").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.NoShrink(true))
									ui.Segmented(switcherModeIdxSig, "固定网格面板", "紧凑横向切换条").Label("快捷键样式")
								})
								ui.Text(func() string {
									if switcherModeSig.Get() == "compact" {
										return "轻点快捷键秒切上一个应用；按住连按 Tab 横向切换，松开即切（鼠标侧键/手势仍呼出固定网格）"
									}
									return "按快捷键呼出完整固定网格面板，支持悬停多窗口缩略图与拖动排序"
								}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
								ui.Show(func() bool {
									return switcherHotkeyWarning(switcherShortcutSig.Get()) != ""
								}, func() {
									ui.Text(func() string {
										return switcherHotkeyWarning(switcherShortcutSig.Get())
									}).Style(s.FontSize(11), s.TextColor(s.Palette.Warning))
								})
							})

							// Live preview card for Compact Horizontal MRU Strip mode
							ui.Show(func() bool { return switcherModeSig.Get() == "compact" }, func() {
								ui.ScrollView().Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0)).Children(func() {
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
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("紧凑横向切换条预览").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text("按最近使用顺序横向排列 · 悬停多窗口可预览单个窗口").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})
									ui.Dynamic(func() {
										type previewItem struct {
											BundleID string
											Name     string
										}
										var items []previewItem
										for _, app := range runningSig.Get() {
											if app.BundleID == "" {
												continue
											}
											items = append(items, previewItem{BundleID: app.BundleID, Name: app.Name})
											if len(items) >= 6 {
												break
											}
										}
										if len(items) == 0 {
											for _, p := range pinnedAppsSig.Get() {
												if p.BundleID == "" {
													continue
												}
												items = append(items, previewItem{BundleID: p.BundleID, Name: p.Name})
												if len(items) >= 6 {
													break
												}
											}
										}
										highlightIdx := 1
										if len(items) <= 1 {
											highlightIdx = 0
										}
										ui.Column().Style(
											s.Width(s.Fill),
											s.Align(s.Center),
											s.Padding(12, 14),
											s.Radius(12),
											s.Background(settingsFlatRowBg),
											s.Gap(8),
										).Children(func() {
											if len(items) == 0 {
												ui.Text("暂无运行中的应用").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
											} else {
												ui.Row().Style(s.Align(s.Center), s.Justify(s.Center), s.Gap(8)).Children(func() {
													for idx, it := range items {
														isSel := idx == highlightIdx
														bg := s.Palette.Surface
														borderCol := s.Palette.Border
														borderW := 0.0
														if isSel {
															bg = settingsAccentTint
															borderCol = s.Palette.Accent
															borderW = 1.5
														}
														ui.Column().Style(
															s.Width(78),
															s.Height(80),
															s.Align(s.Center),
															s.Justify(s.Center),
															s.Padding(8, 6),
															s.Radius(10),
															s.Background(bg),
															s.BorderWidth(borderW),
															s.BorderColor(borderCol),
															s.Gap(6),
														).Children(func() {
															if bmp := getAppIcon(it.BundleID); bmp != nil {
																ui.Image(bmp).Style(s.Width(34), s.Height(34), s.NoShrink(true))
															}
															ui.Text(it.Name).Style(s.FontSize(11), s.FontWeight(s.Medium), s.MaxLines(1))
														})
													}
												})
											}
											ui.Text("Tab / ⇧Tab 切换 · 悬停多窗口 · 松开即切 · Esc 取消").Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted))
										})
									})
								})
								})
							})

							// Conditional Screen Recording banner (0px when granted)
							ui.Show(func() bool { return !screenRecTrustedSig.Get() }, func() {
								settingsWarningBanner("未开启「屏幕录制」权限，悬停多窗口卡片将仅显示标题列表", func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
										ui.Button("前往开启").OnClick(func() {
											if a.gestureSvc != nil {
												_ = a.gestureSvc.OpenScreenRecordingSettings()
											}
										})
										ui.Button("刷新").OnClick(func() {
											if a.gestureSvc != nil {
												screenRecTrustedSig.Set(a.gestureSvc.IsScreenRecordingTrusted())
											}
										})
									})
								})
							})

							// WYSIWYG Switcher Grid
							ui.Show(func() bool { return switcherModeSig.Get() != "compact" }, func() {
							ui.ScrollView().Style(s.Width(s.Fill), s.Height(s.Fill), s.Grow(1), s.MinHeight(0)).Children(func() {
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(10),
								).Children(func() {
									// Pinned section header
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
										ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
											ui.Text("固定应用").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("拖动卡片调整顺序 · 前 9 个支持 1–9 直达").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
											ui.Button("刷新应用").OnClick(func() {
												if a.gestureSvc == nil {
													return
												}
												runningSig.Set(a.gestureSvc.RunningApps())
												screenRecTrustedSig.Set(a.gestureSvc.IsScreenRecordingTrusted())
											})
											ui.Show(func() bool { return len(pinnedAppsSig.Get()) > 0 }, func() {
												ui.Button("清空").OnClick(func() {
													pinnedAppsSig.Set(nil)
													persistConfig()
												})
											})
										})
									})

									ui.Show(func() bool { return len(pinnedAppsSig.Get()) == 0 }, func() {
										ui.Text("暂无固定应用，点击下方运行中的应用卡片即可固定到顶部").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
									})

									var pinnedGridEl ui.Element
									draggingBundleSig := ui.NewSignal("")
									dragBundleID := ""
									var dragStartX, dragStartY float32
									dragActive := false
									const pinnedCardH = 52
									const pinnedRowGap = 8

									pinnedSlotAt := func(x, y float32, count int, clamp bool) (int, float32, float32, float32) {
										w := pinnedGridEl.Bounds().W
										if w <= 0 || count == 0 {
											return -1, 0, 0, 0
										}
										cellW := w / float32(gridCols)
										col := int(x / cellW)
										if col < 0 {
											col = 0
										}
										if col >= gridCols {
											col = gridCols - 1
										}
										row := int(y / float32(pinnedCardH+pinnedRowGap))
										if row < 0 {
											row = 0
										}
										idx := row*gridCols + col
										if clamp {
											if idx >= count {
												idx = count - 1
											}
										} else if idx < 0 || idx >= count {
											return -1, 0, 0, 0
										}
										localX := x - float32(col)*cellW
										localY := y - float32(row)*float32(pinnedCardH+pinnedRowGap)
										return idx, cellW, localX, localY
									}

									ui.Column().Ref(&pinnedGridEl).Style(s.Width(s.Fill), s.Gap(pinnedRowGap)).OnPointer(func(ev ui.PointerEvent) {
										switch ev.Kind {
										case ui.PointerPress:
											if ev.Button != 0 {
												return
											}
											list := pinnedAppsSig.Peek()
											idx, cellW, localX, localY := pinnedSlotAt(ev.X, ev.Y, len(list), false)
											if idx >= 0 && idx < len(list) {
												// Keep top-right × remove button clickable without starting drag.
												if localX > cellW-28 && localY < 28 {
													return
												}
												dragBundleID = list[idx].BundleID
												dragStartX = ev.X
												dragStartY = ev.Y
												dragActive = false
											}
										case ui.PointerMove:
											if dragBundleID == "" {
												return
											}
											if !dragActive {
												if math.Hypot(float64(ev.X-dragStartX), float64(ev.Y-dragStartY)) < 6 {
													return
												}
												dragActive = true
												draggingBundleSig.Set(dragBundleID)
											}
											list := clonePinned(pinnedAppsSig.Peek())
											target, _, _, _ := pinnedSlotAt(ev.X, ev.Y, len(list), true)
											if target < 0 {
												return
											}
											curIdx := -1
											for i, p := range list {
												if p.BundleID == dragBundleID {
													curIdx = i
													break
												}
											}
											if curIdx >= 0 && target != curIdx {
												item := list[curIdx]
												list = append(list[:curIdx], list[curIdx+1:]...)
												list = append(list[:target], append([]gesture.PinnedApp{item}, list[target:]...)...)
												pinnedAppsSig.Set(list)
											}
										case ui.PointerRelease, ui.PointerCancel:
											if dragActive {
												persistConfig()
											}
											dragBundleID = ""
											dragActive = false
											draggingBundleSig.Set("")
										}
									}).Children(func() {
										ui.For(pinnedRowsMemo, func(row pinnedCardRow) string { return row.Key }, func(row pinnedCardRow) {
											ui.Row().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
												for _, item := range row.Items {
													bid := item.App.BundleID
													displayName := item.App.Name
													if displayName == "" {
														displayName = bid
													}
													ui.Row().Style(
														s.Width(0),
														s.Grow(1),
														s.Height(pinnedCardH),
														s.Padding(8, 10),
														s.Radius(8),
														s.Background(settingsFlatRowBg),
														s.Align(s.Center),
														s.Gap(8),
														s.Cursor(s.CursorPointer),
														s.Hover(s.Background(s.Palette.SurfaceHover)),
														s.When(func() bool { return draggingBundleSig.Get() == bid },
															s.Background(settingsAccentTint),
														),
													).Children(func() {
														if bmp := getAppIcon(bid); bmp != nil {
															ui.Image(bmp).Style(s.Width(28), s.Height(28), s.NoShrink(true))
														}
														ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
															ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(4)).Children(func() {
																ui.Text(displayName).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1), s.Width(0), s.Grow(1))
																ui.Box().Style(
																	s.Width(18),
																	s.Height(18),
																	s.Radius(4),
																	s.Align(s.Center),
																	s.Justify(s.Center),
																	s.Cursor(s.CursorPointer),
																	s.Hover(s.Background(settingsDangerHoverBg)),
																	s.NoShrink(true),
																).OnClick(func() {
																	list := clonePinned(pinnedAppsSig.Peek())
																	out := make([]gesture.PinnedApp, 0, len(list))
																	for _, p := range list {
																		if p.BundleID != bid {
																			out = append(out, p)
																		}
																	}
																	pinnedAppsSig.Set(out)
																	persistConfig()
																}).Children(func() {
																	ui.Text("×").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
																})
															})

															ui.Text(func() string {
																for i, p := range pinnedAppsSig.Get() {
																	if p.BundleID == bid {
																		if i < 9 {
																			return fmt.Sprintf("快捷键 %d · 拖动排序", i+1)
																		}
																		break
																	}
																}
																return "拖动排序"
															}).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
														})
													})
												}
												for pad := len(row.Items); pad < gridCols; pad++ {
													ui.Box().Style(s.Width(0), s.Grow(1), s.Padding(8, 10))
												}
											})
										})
									})

									settingsHairline()

									// Running apps section
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.Text("运行中的应用").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text("点击卡片即可固定到顶部").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})

									ui.For(unpinnedRunningRowsMemo, func(row runningCardRow) string { return row.Key }, func(row runningCardRow) {
										ui.Row().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
											for _, appInfo := range row.Items {
												bid := appInfo.BundleID
												appName := appInfo.Name
												if appName == "" {
													appName = bid
												}
												ui.Row().Style(
													s.Width(0),
													s.Grow(1),
													s.Height(48),
													s.Padding(7, 9),
													s.Radius(8),
													s.Background(settingsFlatRowBg),
													s.Align(s.Center),
													s.Gap(8),
													s.Cursor(s.CursorPointer),
													s.Hover(s.Background(s.Palette.SurfaceHover)),
												).OnClick(func() {
													list := clonePinned(pinnedAppsSig.Peek())
													for _, p := range list {
														if p.BundleID == bid {
															return
														}
													}
													list = append(list, gesture.PinnedApp{BundleID: bid, Name: appName})
													pinnedAppsSig.Set(list)
													persistConfig()
												}).Children(func() {
													if bmp := getAppIcon(bid); bmp != nil {
														ui.Image(bmp).Style(s.Width(24), s.Height(24), s.NoShrink(true))
													}
													ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
														ui.Text(appName).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
														ui.Text("+ 固定").Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted))
													})
												})
											}
											for pad := len(row.Items); pad < gridCols; pad++ {
												ui.Box().Style(s.Width(0), s.Grow(1), s.Padding(7, 9))
											}
										})
									})
								})
							})
							})
						})
					},

					// Tab 5: Bluetooth Devices & Auto-Unlock
					func() {
						bleDisabled := func() bool { return !bleEnabledSig.Get() }
						settingsScrollPage(func() {
							settingsPageHeader("蓝牙", "管理蓝牙设备电量显示、连接提示与靠近自动解锁", nil)
						}, func() {

								// Device Card 1: Connection HUD & Battery Alerts
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(10),
								).Children(func() {
									ui.Text("连接提示与电量提醒").Style(s.FontSize(13), s.FontWeight(s.Semibold))

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("设备连接 / 断开时居中弹窗提示").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("蓝牙设备连接或断开时在屏幕居中展示设备图标与状态提示卡片").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											ui.Button("预览弹窗").OnClick(func() {
												if a.gestureSvc != nil {
													_ = a.gestureSvc.PreviewBluetoothHUD()
												}
											})
											ui.Switch(btShowConnectHUDSig, "").Label("设备连接 / 断开时居中弹窗提示").OnChange(func() {
												persistBLE()
											})
										})
									})

									settingsHairline()

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("低电量提醒").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("已连接设备电量低于阈值时弹出一次提醒").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											initLowBattEffect := true
											ui.Effect(func() {
												idx := btLowBattIdxSig.Get()
												thresholds := []int{10, 15, 20}
												if idx >= 0 && idx < len(thresholds) {
													btLowBattThresholdSig.Set(thresholds[idx])
												}
												if initLowBattEffect {
													initLowBattEffect = false
													return
												}
												persistBLE()
											})
											ui.Segmented(btLowBattIdxSig, "10%", "15%", "20%").Label("低电量阈值")
											ui.Switch(btLowBattAlertSig, "").Label("低电量提醒").OnChange(func() {
												persistBLE()
											})
										})
									})

									settingsHairline()

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("控制中心显示设备电量").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("在菜单栏控制中心展示本机与已配对蓝牙设备电量，支持点击直连").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(btShowInCCSig, "").Label("控制中心显示设备电量").OnChange(func() {
											persistBLE()
										})
									})
								})

								// Device Card 2: Visible Devices in Control Center
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("控制中心显示设备").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("勾选需要在控制中心显示的设备，可隐藏不常用的已配对设备").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Button("刷新").Style(s.NoShrink(true)).OnClick(func() {
											refreshBTDevices()
										})
									})

									ui.Dynamic(func() {
										devs := btDevicesSig.Get()
										hiddenList := btHiddenIDsSig.Get()
										showDisconnected := btShowDisconnectedInSettingsSig.Get()
										hiddenSet := make(map[string]bool, len(hiddenList))
										for _, id := range hiddenList {
											hiddenSet[id] = true
										}
										if len(devs) == 0 {
											ui.Text("暂未检测到设备，点击右上角「刷新」").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.Padding(6, 0))
											return
										}

										var connected, disconnected []gesturemod.BluetoothDeviceBattery
										for _, d := range devs {
											if d.Connected {
												connected = append(connected, d)
											} else {
												disconnected = append(disconnected, d)
											}
										}

										renderDeviceRow := func(dev gesturemod.BluetoothDeviceBattery) {
											visibleSig := ui.NewSignal(!hiddenSet[dev.ID])
											statusStr := "未连接"
											statusColor := s.Palette.TextMuted
											if dev.Connected {
												if dev.BatteryPercent >= 0 {
													if dev.IsCharging {
														statusStr = fmt.Sprintf("%d%% · 充电中", dev.BatteryPercent)
														statusColor = s.Palette.Success
													} else if dev.OnACPower {
														statusStr = fmt.Sprintf("%d%% · 已接电源", dev.BatteryPercent)
														statusColor = s.Palette.Success
													} else if dev.BatteryPercent <= btLowBattThresholdSig.Peek() {
														statusStr = fmt.Sprintf("%d%% · 低电量", dev.BatteryPercent)
														statusColor = s.Palette.Danger
													} else {
														statusStr = fmt.Sprintf("%d%% · 已连接", dev.BatteryPercent)
														statusColor = s.Palette.Success
													}
												} else {
													statusStr = "已连接"
													statusColor = s.Palette.TextMuted
												}
											}
											ui.Row().Style(
												s.Width(s.Fill),
												s.Align(s.Center),
												s.Justify(s.SpaceBetween),
												s.Gap(8),
												s.Padding(5, 10),
												s.Radius(8),
												s.Background(settingsFlatRowBg),
											).Children(func() {
												ui.Row().Style(s.Align(s.Center), s.Gap(8), s.Width(0), s.Grow(1)).Children(func() {
													ui.Text(dev.Name).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
													ui.Text(statusStr).Style(s.FontSize(11), settingsMonoFont(), s.TextColor(statusColor), s.NoShrink(true))
												})
												ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
													if !dev.Connected && dev.ID != "__mac_local__" {
														ui.Button("连接").OnClick(func() {
															if a.gestureSvc != nil {
																go func(id string) {
																	_ = a.gestureSvc.ConnectBluetoothDevice(id)
																	win.Update(func() { refreshBTDevices() })
																}(dev.ID)
															}
														})
													}
													ui.Switch(visibleSig, "").Label("显示在控制中心").OnChange(func() {
														cur := btHiddenIDsSig.Peek()
														var next []string
														if visibleSig.Peek() {
															for _, id := range cur {
																if id != dev.ID {
																	next = append(next, id)
																}
															}
														} else {
															next = append(append([]string(nil), cur...), dev.ID)
														}
														btHiddenIDsSig.Set(next)
														persistBLE()
													})
												})
											})
										}

										ui.Column().Style(s.Width(s.Fill), s.Gap(5)).Children(func() {
											for _, dev := range connected {
												renderDeviceRow(dev)
											}
											if len(disconnected) > 0 {
												label := fmt.Sprintf("展开未连接设备（%d）", len(disconnected))
												if showDisconnected {
													label = fmt.Sprintf("收起未连接设备（%d）", len(disconnected))
												}
												ui.Row().Style(s.Width(s.Fill), s.Justify(s.Start), s.Padding(2, 0)).Children(func() {
													ui.Button(label).OnClick(func() {
														btShowDisconnectedInSettingsSig.Set(!showDisconnected)
													})
												})
												if showDisconnected {
													for _, dev := range disconnected {
														renderDeviceRow(dev)
													}
												}
											}
										})
									})
								})

								// Card 3: Proximity Auto-Lock & Unlock
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("靠近自动解锁").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("根据绑定蓝牙设备的信号强度（RSSI）判断距离，离开自动锁屏、靠近自动唤醒解锁").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											ui.Button("立即锁屏").OnClick(func() {
												if a.gestureSvc != nil {
													_ = a.gestureSvc.LockScreenNow()
												}
											})
											ui.Switch(bleEnabledSig, "").Label("启用蓝牙自动锁屏与解锁").OnChange(func() {
												persistBLE()
												refreshBLE()
											})
										})
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Padding(6, 10), s.Radius(8), s.Background(settingsFlatRowBg)).Children(func() {
										ui.Text(func() string {
											st := bleStatusSig.Get()
											bt := "未知"
											switch st.BluetoothState {
											case "poweredOn":
												bt = "蓝牙已开启"
											case "poweredOff":
												bt = "蓝牙已关闭"
											case "unauthorized":
												bt = "未授权蓝牙权限"
											case "unsupported":
												bt = "不支持蓝牙"
											}
											dev := bleDeviceNameSig.Get()
											if dev == "" {
												dev = "未绑定设备"
											}
											prox := "待机"
											switch st.ProximityState {
											case "near":
												prox = "在附近"
											case "far":
												prox = "距离较远"
											case "away":
												prox = "信号丢失"
											}
											return fmt.Sprintf("%s  ·  设备：%s  ·  状态：%s (%s)", bt, dev, prox, st.SignalMode)
										}).Style(s.Width(0), s.Grow(1), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))

										ui.Text(func() string {
											st := bleStatusSig.Get()
											if st.RSSI == 0 {
												return "-- dBm"
											}
											return fmt.Sprintf("%d dBm", st.RSSI)
										}).Style(s.FontSize(12), s.FontWeight(s.Semibold), settingsMonoFont(), s.TextColor(s.Palette.Accent), s.NoShrink(true))
									})
								})

								// Card 2: Device Scanner & Binding
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("绑定蓝牙设备").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("扫描附近的手机、手表等 BLE 设备并绑定（如 iPhone、Apple Watch）").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Gap(6), s.NoShrink(true)).Children(func() {
											ui.Button(func() string {
												if bleScanningSig.Get() {
													return "停止扫描"
												}
												return "开始扫描"
											}).OnClick(func() {
												if a.gestureSvc == nil {
													return
												}
												if bleScanningSig.Peek() {
													_ = a.gestureSvc.StopBLEScan()
												} else {
													_ = a.gestureSvc.StartBLEScan()
												}
												refreshBLE()
											})
											ui.Button("刷新").OnClick(func() {
												refreshBLE()
											})
										})
									})

									ui.Dynamic(func() {
										devs := bleDevicesSig.Get()
										if len(devs) == 0 {
											ui.Text("点击「开始扫描」搜索附近蓝牙设备").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.Padding(6, 0))
											return
										}
										maxItems := len(devs)
										if maxItems > 8 {
											maxItems = 8
										}
										ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
											for idx := 0; idx < maxItems; idx++ {
												d := devs[idx]
												selected := d.ID == bleDeviceIDSig.Get()
												meta := d.ID
												if d.Manufacturer != "" || d.Model != "" {
													meta = strings.TrimSpace(d.Manufacturer + " " + d.Model)
												}
												ui.Row().Style(
													s.Width(s.Fill),
													s.Align(s.Center),
													s.Justify(s.SpaceBetween),
													s.Padding(6, 10),
													s.Radius(8),
													s.Background(settingsFlatRowBg),
												).Children(func() {
													ui.Column().Style(s.Gap(1), s.Width(0), s.Grow(1)).Children(func() {
														ui.Text(d.Name).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
														ui.Text(meta).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
													})
													ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
														ui.Text(fmt.Sprintf("%d dBm", d.RSSI)).Style(s.FontSize(11), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
														btnLabel := "选择"
														if selected {
															btnLabel = "已选择"
														}
														ui.Button(btnLabel).OnClick(func() {
															bleDeviceIDSig.Set(d.ID)
															bleDeviceNameSig.Set(d.Name)
															persistBLE()
															if a.gestureSvc != nil && bleScanningSig.Peek() {
																_ = a.gestureSvc.StopBLEScan()
															}
															refreshBLE()
														})
													})
												})
											}
										})
									})
								})

								// Card 3: Keychain login password
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("macOS 登录密码（系统钥匙串）").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("靠近自动解锁时由辅助功能模拟输入密码；密码仅保存在本地 macOS 钥匙串").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Text(func() string {
											if bleHasPwdSig.Get() {
												return "已保存"
											}
											return "未设置"
										}).Style(
											s.FontSize(11.5),
											s.FontWeight(s.Semibold),
											s.TextColor(s.Palette.TextMuted),
											s.When(func() bool { return bleHasPwdSig.Get() }, s.TextColor(s.Palette.Success)),
										)
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.TextInput(blePwdInputSig).Password(true).Placeholder("输入 macOS 登录密码（仅存入钥匙串）").Style(s.Width(0), s.Grow(1))
										ui.Button("保存密码").OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											pwd := blePwdInputSig.Peek()
											if pwd == "" {
												blePwdMsgSig.Set("请先输入密码")
												return
											}
											if err := a.gestureSvc.SetBLEPassword(pwd); err != nil {
												blePwdMsgSig.Set("保存失败：" + err.Error())
												return
											}
											blePwdInputSig.Set("")
											blePwdMsgSig.Set("已保存到系统钥匙串")
											refreshBLE()
										})
										ui.Button("清除").Disabled(func() bool { return !bleHasPwdSig.Get() }).OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											_ = a.gestureSvc.ClearBLEPassword()
											blePwdInputSig.Set("")
											blePwdMsgSig.Set("已清除钥匙串密码")
											refreshBLE()
										})
									})

									ui.Show(func() bool { return blePwdMsgSig.Get() != "" }, func() {
										ui.Text(func() string { return blePwdMsgSig.Get() }).Style(s.FontSize(11), s.TextColor(s.Palette.Accent))
									})
								})

								// Card 4: Thresholds & behavior
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
									s.When(bleDisabled, s.Opacity(settingsDisabledOpacity)),
								).Children(func() {
									ui.Text("距离阈值与锁屏行为").Style(s.FontSize(13), s.FontWeight(s.Semibold))

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("锁定阈值 RSSI").Style(s.Width(110), s.NoShrink(true), s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Slider(bleLockRSSISig, -100, -40).Label("锁定阈值 RSSI").Disabled(bleDisabled).Style(s.Grow(1)).OnChange(func() { persistBLE() })
										ui.Textf("%.0f dBm", bleLockRSSISig).Style(s.Width(64), s.NoShrink(true), s.FontSize(12), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("解锁阈值 RSSI").Style(s.Width(110), s.NoShrink(true), s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Slider(bleUnlockRSSISig, -90, -20).Label("解锁阈值 RSSI").Disabled(bleDisabled).Style(s.Grow(1)).OnChange(func() { persistBLE() })
										ui.Textf("%.0f dBm", bleUnlockRSSISig).Style(s.Width(64), s.NoShrink(true), s.FontSize(12), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("最小有效 RSSI").Style(s.Width(110), s.NoShrink(true), s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Slider(bleMinRSSISig, -110, -50).Label("最小有效 RSSI").Disabled(bleDisabled).Style(s.Grow(1)).OnChange(func() { persistBLE() })
										ui.Textf("%.0f dBm", bleMinRSSISig).Style(s.Width(64), s.NoShrink(true), s.FontSize(12), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("延迟锁定").Style(s.Width(110), s.NoShrink(true), s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Slider(bleLockDelaySig, 1, 30).Label("延迟锁定").Disabled(bleDisabled).Style(s.Grow(1)).OnChange(func() { persistBLE() })
										ui.Textf("%.0f s", bleLockDelaySig).Style(s.Width(64), s.NoShrink(true), s.FontSize(12), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12)).Children(func() {
										ui.Text("无信号超时").Style(s.Width(110), s.NoShrink(true), s.FontSize(12.5), s.FontWeight(s.Medium))
										ui.Slider(bleNoSignalSig, 3, 60).Label("无信号超时").Disabled(bleDisabled).Style(s.Grow(1)).OnChange(func() { persistBLE() })
										ui.Textf("%.0f s", bleNoSignalSig).Style(s.Width(64), s.NoShrink(true), s.FontSize(12), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
									})

									bleToggleRow := func(label string, sig *ui.Signal[bool]) {
										settingsHairline()
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Padding(4, 0)).Children(func() {
											ui.Text(label).Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Switch(sig, "").Label(label).Disabled(bleDisabled).OnChange(func() { persistBLE() })
										})
									}
									bleToggleRow("靠近时唤醒屏幕", bleWakeOnProxSig)
									bleToggleRow("仅唤醒屏幕（不自动输入密码解锁）", bleWakeNoUnlockSig)
									bleToggleRow("锁定时暂停正在播放的媒体", blePauseMediaSig)
									bleToggleRow("使用屏幕保护程序锁定", bleScreensaverSig)
									bleToggleRow("锁定时关闭显示器", bleTurnOffDisplaySig)
									bleToggleRow("被动扫描模式（省电，无需建立连接）", blePassiveModeSig)
								})
						})
					},

					// Tab 5: Display Management
					func() {
						initKbShortcutEffect := true
						ui.Effect(func() {
							dispKbShortcutSig.Get()
							if initKbShortcutEffect {
								initKbShortcutEffect = false
								return
							}
							if syncingDisplay {
								return
							}
							persistDisplayConfig()
						})

						dispDisabled := func() bool {
							d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
							return !ok || !d.Enabled
						}

						settingsScrollPage(func() {
							settingsPageHeader("显示器", "管理多屏排列、主显示器、断开连接、分辨率、刷新率与场景预设", nil)
						}, func() {

								// Card 1: 显示器排列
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
										ui.Text("显示器排列").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text("点击选择显示器").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})

									ui.Box().Ref(&dispCanvasEl).Style(
										s.Width(s.Fill),
										s.Height(210),
										s.Radius(8),
										s.Background(s.Palette.Background),
										s.BorderWidth(1),
										s.BorderColor(s.Palette.Border),
									).Draw(func(p *ui.Painter, r ui.Rect) {
										list := displaysSig.Get()
										selID := selectedDispIDSig.Get()
										rects, _ := computeDisplayCanvasRects(list, nil, r)

										for _, d := range list {
											dr, ok := rects[d.DisplayID]
											if !ok {
												continue
											}
											isSelected := d.DisplayID == selID
											hasWallpaper := d.Enabled && getWallpaper(d.DisplayID) != nil
											borderCol := s.LightDark(s.RGBA(0, 0, 0, 0.18), s.RGBA(120, 128, 140, 0.55))
											fillCol := s.LightDark(s.RGBA(0, 0, 0, 0.06), s.RGBA(255, 255, 255, 0.08))
											textCol := s.Palette.Text
											subTextCol := s.Palette.TextMuted
											menuBarCol := s.LightDark(s.RGBA(0, 0, 0, 0.20), s.RGBA(255, 255, 255, 0.80))
											if !d.Enabled {
												borderCol = s.LightDark(s.RGBA(0, 0, 0, 0.10), s.RGBA(120, 128, 140, 0.30))
												fillCol = s.LightDark(s.RGBA(0, 0, 0, 0.03), s.RGBA(255, 255, 255, 0.03))
												textCol = s.Palette.TextMuted
											} else if isSelected {
												borderCol = s.Palette.Accent
												if !hasWallpaper {
													fillCol = settingsAccentTint
												}
											}
											inner := ui.Rect{X: dr.X + 2, Y: dr.Y + 2, W: dr.W - 4, H: dr.H - 4}
											if inner.W > 2 && inner.H > 2 {
												if hasWallpaper {
													bmp := getWallpaper(d.DisplayID)
													p.Clip(inner, 5, func() {
														p.Image(bmp, inner, ui.Cover)
														p.Fill(inner, s.RGBA(0, 0, 0, 0.42), 0)
													})
													textCol = s.RGB(255, 255, 255)
													subTextCol = s.RGBA(255, 255, 255, 0.78)
													menuBarCol = s.RGBA(255, 255, 255, 0.80)
												} else {
													p.Fill(inner, fillCol, 5)
												}
												if d.Enabled && d.IsMain {
													menuBar := ui.Rect{X: inner.X, Y: inner.Y, W: inner.W, H: 6}
													p.Clip(inner, 5, func() {
														p.Fill(menuBar, menuBarCol, 0)
													})
												}
											}
											p.Border(dr, borderCol, 2, 7)
											name := d.Name
											if name == "" {
												name = fmt.Sprintf("显示器 %d", d.DisplayID)
											}
											resText := fmt.Sprintf("%d×%d", d.Width, d.Height)
											if !d.Enabled {
												resText = "已断开"
											}
											nameLayout := p.ShapeText(name, s.FontSize(11), dr.W-12)
											resLayout := p.ShapeText(resText, s.FontSize(10), dr.W-12)
											cy := dr.Y + dr.H/2
											if d.IsMain {
												badgeLayout := p.ShapeText("★ 主显示器", s.FontSize(9.5), dr.W-12)
												p.Text(nameLayout, dr.X+8, cy-16, textCol)
												p.Text(resLayout, dr.X+8, cy-2, subTextCol)
												p.Text(badgeLayout, dr.X+8, cy+12, s.Palette.Accent)
											} else {
												p.Text(nameLayout, dr.X+8, cy-10, textCol)
												p.Text(resLayout, dr.X+8, cy+4, subTextCol)
											}
										}
									}).OnPointer(func(ev ui.PointerEvent) {
										if ev.Kind != ui.PointerPress || ev.Button != 0 {
											return
										}
										bounds := dispCanvasEl.Bounds()
										localBounds := ui.Rect{X: 0, Y: 0, W: bounds.W, H: bounds.H}
										list := displaysSig.Peek()
										rects, _ := computeDisplayCanvasRects(list, nil, localBounds)
										for i := len(list) - 1; i >= 0; i-- {
											d := list[i]
											dr, ok := rects[d.DisplayID]
											if ok && ev.X >= dr.X && ev.X <= dr.X+dr.W && ev.Y >= dr.Y && ev.Y <= dr.Y+dr.H {
												selectedDispIDSig.Set(d.DisplayID)
												syncSelectedDisplaySignals()
												dispCanvasEl.Repaint()
												break
											}
										}
									})

									ui.Row().Style(s.Width(s.Fill), s.Gap(8), s.Align(s.Center)).Children(func() {
										ui.Button("设为主显示器").Disabled(func() bool {
											d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
											return !ok || !d.Enabled || d.IsMain
										}).OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
											if ok && d.Enabled && !d.IsMain {
												svc := a.gestureSvc
												id := d.DisplayID
												curWin := win
												go func() {
													_ = svc.SetMainDisplay(id)
													if curWin != nil {
														curWin.Update(refreshDisplays)
													}
													a.syncControlCenter()
												}()
											}
										})

										ui.Button(func() string {
											d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
											if ok && !d.Enabled {
												return "重新连接"
											}
											return "断开显示器"
										}).Disabled(func() bool {
											list := displaysSig.Get()
											d, ok := findSelectedDisplay(list, selectedDispIDSig.Get())
											if !ok {
												return true
											}
											if !d.Enabled {
												return false
											}
											enabledCount := 0
											for _, item := range list {
												if item.Enabled {
													enabledCount++
												}
											}
											return enabledCount <= 1
										}).OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
											if ok {
												svc := a.gestureSvc
												id := d.DisplayID
												enable := !d.Enabled
												curWin := win
												go func() {
													_ = svc.SetDisplayEnabled(id, enable)
													if curWin != nil {
														curWin.Update(refreshDisplays)
													}
													a.syncControlCenter()
												}()
											}
										})

										ui.Button(func() string {
											if openingDisplaySettingsSig.Get() {
												return "正在打开…"
											}
											return "系统排列设置…"
										}).Disabled(func() bool {
											return openingDisplaySettingsSig.Get()
										}).OnClick(func() {
											openingDisplaySettingsSig.Set(true)
											if a.gestureSvc != nil {
												go func() {
													_ = a.gestureSvc.OpenDisplaySettings()
												}()
											} else {
												go func() {
													_ = exec.Command("open", "x-apple.systempreferences:com.apple.Displays-Settings.extension").Run()
												}()
											}
											curWin := win
											time.AfterFunc(1200*time.Millisecond, func() {
												a.mu.Lock()
												stillOpen := a.settingsWin == curWin && curWin != nil
												a.mu.Unlock()
												if stillOpen {
													curWin.Update(func() {
														openingDisplaySettingsSig.Set(false)
													})
												}
											})
										})
										ui.Box().Style(s.Grow(1))
										ui.Button("刷新显示器").OnClick(func() {
											clear(wallpaperCache)
											refreshDisplays()
											go a.syncControlCenter()
										})
									})
								})

								// Card 2: 选中显示器参数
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
										ui.Text(func() string {
											d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
											if !ok {
												return "选中显示器参数"
											}
											name := d.Name
											if name == "" {
												name = fmt.Sprintf("显示器 %d", d.DisplayID)
											}
											return "参数设置 · " + name
										}).Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text(func() string {
											d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
											if !ok || !d.Enabled {
												return "未启用"
											}
											return fmt.Sprintf("%d×%d · %.0fHz", d.Width, d.Height, d.RefreshHz)
										}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
										ui.Text("分辨率").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.Width(64), s.NoShrink(true))
										ui.Select(dispResLabelSig, dispResOptionsMemo).Label("分辨率").Disabled(dispDisabled).Style(s.Grow(1)).OnChange(func() {
											if syncingDisplay || a.gestureSvc == nil {
												return
											}
											d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
											if !ok || !d.Enabled {
												return
											}
											targetRes := dispResLabelSig.Peek()
											bestIdx := -1
											bestDiff := 1e9
											for _, m := range d.Modes {
												if formatDisplayResLabel(m.Width, m.Height, m.HiDPI) == targetRes {
													diff := math.Abs(m.RefreshHz - d.RefreshHz)
													if diff < bestDiff {
														bestDiff = diff
														bestIdx = m.ModeIndex
													}
												}
											}
											if bestIdx >= 0 {
												svc := a.gestureSvc
												id := d.DisplayID
												modeIdx := bestIdx
												curWin := win
												go func() {
													_ = svc.SetDisplayMode(id, modeIdx)
													if curWin != nil {
														curWin.Update(refreshDisplays)
													}
													a.syncControlCenter()
												}()
											}
										})
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
										ui.Text("刷新率").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.Width(64), s.NoShrink(true))
										ui.Select(dispHzLabelSig, dispHzOptionsMemo).Label("刷新率").Disabled(dispDisabled).Style(s.Grow(1)).OnChange(func() {
											if syncingDisplay || a.gestureSvc == nil {
												return
											}
											d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
											if !ok || !d.Enabled {
												return
											}
											curRes := dispResLabelSig.Peek()
											targetHz := dispHzLabelSig.Peek()
											for _, m := range d.Modes {
												if formatDisplayResLabel(m.Width, m.Height, m.HiDPI) == curRes && formatDisplayHzLabel(m.RefreshHz) == targetHz {
													svc := a.gestureSvc
													id := d.DisplayID
													modeIdx := m.ModeIndex
													curWin := win
													go func() {
														_ = svc.SetDisplayMode(id, modeIdx)
														if curWin != nil {
															curWin.Update(refreshDisplays)
														}
														a.syncControlCenter()
													}()
													break
												}
											}
										})
									})

									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
										ui.Text("屏幕亮度").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.Width(64), s.NoShrink(true))
										ui.Slider(dispBrightnessSig, 0, 100).Label("屏幕亮度").Disabled(dispDisabled).Style(s.Grow(1)).OnChange(func() {
											if syncingDisplay || a.gestureSvc == nil {
												return
											}
											d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
											if ok && d.Enabled {
												a.setDisplayBrightnessAsync(d.DisplayID, dispBrightnessSig.Peek()/100.0)
											}
										})
										ui.Text(func() string {
											return fmt.Sprintf("%.0f%%", dispBrightnessSig.Get())
										}).Style(s.FontSize(11), settingsMonoFont(), s.TextColor(s.Palette.TextMuted), s.Width(38), s.NoShrink(true))
										ui.Box().Style(
											s.Padding(2, 6),
											s.Radius(4),
											s.Background(settingsAccentTint),
										).Children(func() {
											ui.Text(func() string {
												d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
												if !ok {
													return "原生"
												}
												switch d.BrightnessMode {
												case "ddc":
													return "DDC"
												case "software":
													return "软件调光"
												default:
													return "原生"
												}
											}).Style(s.FontSize(10.5), s.TextColor(s.Palette.Accent))
										})
									})

									ui.Show(func() bool {
										d, ok := findSelectedDisplay(displaysSig.Get(), selectedDispIDSig.Get())
										return ok && d.Enabled && d.SupportsVolume
									}, func() {
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
											ui.Text("显示器音量").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.Width(64), s.NoShrink(true))
											ui.Slider(dispVolumeSig, 0, 100).Label("显示器音量").Disabled(dispDisabled).Style(s.Grow(1)).OnChange(func() {
												if syncingDisplay || a.gestureSvc == nil {
													return
												}
												d, ok := findSelectedDisplay(displaysSig.Peek(), selectedDispIDSig.Peek())
												if ok && d.Enabled && d.SupportsVolume {
													a.setDisplayVolumeAsync(d.DisplayID, dispVolumeSig.Peek()/100.0)
												}
											})
											ui.Text(func() string {
												return fmt.Sprintf("%.0f%%", dispVolumeSig.Get())
											}).Style(s.FontSize(11), settingsMonoFont(), s.TextColor(s.Palette.TextMuted), s.Width(38), s.NoShrink(true))
										})
									})
								})

								// Card 3: 快捷键与自动化
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(10),
								).Children(func() {
									ui.Text("快捷键与自动化").Style(s.FontSize(13), s.FontWeight(s.Semibold))
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("自动调节亮度").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("根据环境光自动调整 Mac 内建屏幕亮度").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(dispAutoBrightnessSig, "").Label("自动调节亮度").OnChange(func() {
											if a.gestureSvc == nil {
												return
											}
											on := dispAutoBrightnessSig.Peek()
											svc := a.gestureSvc
											go func() {
												_ = svc.SetAutoBrightness(on)
												a.syncControlCenter()
											}()
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("外接屏亮度跟随内建屏").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("内建屏亮度变化时，自动同步调整外接显示器亮度（需保持内建屏开启）").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(dispSyncExternalSig, "").Label("外接屏亮度跟随内建屏").OnChange(func() {
											persistDisplayConfig()
										})
									})
									settingsHairline()
									ui.Column().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
											ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
												ui.Text("关闭键盘背光").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
												ui.Text("关闭 Mac 键盘背光灯，并支持自定义快捷键一键切换").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
											})
											ui.Switch(dispKbBacklightOffSig, "").Label("关闭键盘背光").OnChange(func() {
												if a.gestureSvc == nil {
													return
												}
												off := dispKbBacklightOffSig.Peek()
												svc := a.gestureSvc
												go func() {
													_ = svc.SetKeyboardBacklightOff(off)
													a.syncControlCenter()
												}()
											})
										})
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(10)).Children(func() {
											ui.Text("切换快捷键").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
											shortcutRecorderField(dispKbShortcutSig)
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("外接屏幕时自动断开内建屏").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("检测到外接显示器启用时自动关闭 Mac 内建屏幕").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(dispAutoDisconnectSig, "").Label("外接屏幕时自动断开内建屏").OnChange(func() {
											persistDisplayConfig()
										})
									})
								})

								// Card 4: 场景预设
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(10),
								).Children(func() {
									ui.Text("场景预设").Style(s.FontSize(13), s.FontWeight(s.Semibold))
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8)).Children(func() {
										ui.TextInput(dispPresetNameSig).Placeholder("输入预设名称，例如：双屏办公").Style(s.Grow(1))
										ui.PrimaryButton("保存当前配置为预设").OnClick(func() {
											name := strings.TrimSpace(dispPresetNameSig.Peek())
											if name == "" {
												name = fmt.Sprintf("预设 %d", len(dispPresetsSig.Peek())+1)
											}
											list := displaysSig.Peek()
											pDisplays := make([]display.PresetDisplay, 0, len(list))
											for _, d := range list {
												pDisplays = append(pDisplays, display.PresetDisplay{
													UUID:       d.UUID,
													Name:       d.Name,
													Enabled:    d.Enabled,
													IsMain:     d.IsMain,
													OriginX:    d.OriginX,
													OriginY:    d.OriginY,
													Width:      d.Width,
													Height:     d.Height,
													RefreshHz:  d.RefreshHz,
													HiDPI:      d.HiDPI,
													Brightness: d.Brightness,
												})
											}
											presets := append([]display.Preset(nil), dispPresetsSig.Peek()...)
											presets = append(presets, display.Preset{
												ID:       fmt.Sprintf("preset-%d", time.Now().UnixNano()),
												Name:     name,
												Displays: pDisplays,
											})
											dispPresetsSig.Set(presets)
											dispPresetNameSig.Set("")
											persistDisplayConfig()
										})
									})

									ui.Show(func() bool { return len(dispPresetsSig.Get()) == 0 }, func() {
										ui.Text("暂无已保存的场景预设").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
									})

									ui.Dynamic(func() {
										for _, preset := range dispPresetsSig.Get() {
											pItem := preset
											settingsFlatRow(func() {
												ui.Column().Style(s.Gap(1), s.Width(0), s.Grow(1)).Children(func() {
													ui.Text(pItem.Name).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.MaxLines(1))
													ui.Text(fmt.Sprintf("%d 个显示器配置", len(pItem.Displays))).Style(s.FontSize(10.5), s.TextColor(s.Palette.TextMuted))
												})
												ui.Row().Style(s.Gap(6), s.NoShrink(true)).Children(func() {
													ui.Button("应用").OnClick(func() {
														go a.applyDisplayPreset(pItem)
													})
													ui.Button("删除").OnClick(func() {
														cur := dispPresetsSig.Peek()
														next := make([]display.Preset, 0, len(cur))
														for _, x := range cur {
															if x.ID != pItem.ID {
																next = append(next, x)
															}
														}
														dispPresetsSig.Set(next)
														persistDisplayConfig()
													})
												})
											})
										}
									})
								})
						})
					},

					// Tab 7: Battery Control & Calibration
					func() {
						noBattery := func() bool { return !batInfoSig.Get().Present }
						batLimitDisabled := func() bool { return noBattery() || !batEnabledSig.Get() }
						batSailingSwitchDisabled := func() bool { return noBattery() || !batSailingOKSig.Get() }
						batSailingDisabled := func() bool { return batSailingSwitchDisabled() || !batSailingEnabledSig.Get() }
						batAutoDischargeDisabled := func() bool { return noBattery() || !batHelperOKSig.Get() }
						batMagSafeDisabled := func() bool { return noBattery() || !batHelperOKSig.Get() || !batMagSafeOKSig.Get() }

						settingsScrollPage(func() {
							settingsPageHeader("电池", "80% 充电上限、航行模式、自动放电、电池校准与菜单栏显示", nil)
						}, func() {

								// Card 1: 电池状态
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
											ui.Text(func() string {
												info := batInfoSig.Get()
												if !info.Present {
													return "未检测到电池"
												}
												return fmt.Sprintf("当前电量 %d%%", info.Percent)
											}).Style(s.FontSize(14), s.FontWeight(s.Semibold))
											ui.Text(func() string {
												info := batInfoSig.Get()
												if !info.Present {
													return "当前设备无内置电池，以下设置已禁用"
												}
												if phase := batCalPhaseSig.Get(); phase != "" && phase != battery.CalIdle {
													return battery.CalibrationPhaseLabel(phase)
												}
												if batTopUpSig.Get() {
													return "临时充满至 100%"
												}
												if !info.ExternalConnected {
													return "使用电池供电"
												}
												if info.IsCharging {
													return "正在充电"
												}
												if batEnabledSig.Get() && info.Percent >= idxToLimit(batLimitIdxSig.Get()) {
													return "已达上限 · 电源直供"
												}
												return "已连接电源（未充电）"
											}).Style(s.FontSize(11.5), s.TextColor(s.Palette.Accent))
										})
										ui.Button("刷新").OnClick(func() {
											a.refreshBatteryNow()
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
										ui.Column().Style(s.Gap(3), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text(func() string {
												info := batInfoSig.Get()
												return fmt.Sprintf("健康度：%d%%（%d / %d mAh）", info.HealthPercent, info.MaxCapacity, info.DesignCapacity)
											}).Style(s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
											ui.Text(func() string {
												info := batInfoSig.Get()
												return fmt.Sprintf("循环次数：%d 次 · 电池温度：%.1f°C", info.CycleCount, info.TemperatureC)
											}).Style(s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
										})
										ui.Column().Style(s.Gap(3), s.Align(s.End), s.NoShrink(true)).Children(func() {
											ui.Text(func() string {
												info := batInfoSig.Get()
												return fmt.Sprintf("系统负载：%.1f W · 电池功率：%.1f W", info.SystemWatts, info.BatteryWatts)
											}).Style(s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
											ui.Text(func() string {
												info := batInfoSig.Get()
												if info.AdapterWatts > 0 {
													return fmt.Sprintf("适配器：%d W (%s)", info.AdapterWatts, info.AdapterName)
												}
												return "适配器：未连接"
											}).Style(s.FontSize(11.5), settingsMonoFont(), s.TextColor(s.Palette.TextMuted))
										})
									})
								})

								// Card 2: 充电控制
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
									s.When(noBattery, s.Opacity(settingsDisabledOpacity)),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("特权控制助手（SMC）").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text(func() string {
												if errMsg := batHelperErrSig.Get(); errMsg != "" {
													return errMsg
												}
												if applyErr := batApplyErrSig.Get(); applyErr != "" {
													return "控制写入失败：" + applyErr
												}
												if batHelperOKSig.Get() {
													b := batBackendSig.Get()
													if b == "" {
														b = "已连接"
													}
													return "已启用并运行（" + b + "），请勿与其他充电限制软件同时开启"
												}
												if batDaemonStatusSig.Get() == "requires_approval" {
													return "请在「系统设置 → 通用 → 登录项与扩展」中批准 Tack（支持触控 ID 指纹）"
												}
												if batHelperOutdatedSig.Get() {
													return "检测到 Tack 已更新，已自动卸载旧版助手，请点击「重新安装助手」以启用最新功能"
												}
												return "限充与充满已通过系统 PowerUI 就绪；启用助手可解锁自动放电与电池校准"
											}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											installHelper := func() {
												batHelperBusySig.Set(true)
												batHelperErrSig.Set("")
												go func() {
													_, err := a.installBatteryDaemon()
													if w := a.settingsWin; w != nil {
														w.Update(func() {
															batHelperBusySig.Set(false)
															if err != nil {
																batHelperErrSig.Set("启用失败：" + err.Error())
															}
															refreshBatteryUI()
														})
													}
												}()
											}
											ui.Show(func() bool {
												return !batHelperOKSig.Get() && batDaemonStatusSig.Get() != "requires_approval" && !batHelperOutdatedSig.Get()
											}, func() {
												ui.PrimaryButton("启用助手").Disabled(func() bool { return noBattery() || batHelperBusySig.Get() }).OnClick(installHelper)
											})
											ui.Show(func() bool {
												return !batHelperOKSig.Get() && batDaemonStatusSig.Get() != "requires_approval" && batHelperOutdatedSig.Get()
											}, func() {
												ui.PrimaryButton("重新安装助手").Disabled(func() bool { return noBattery() || batHelperBusySig.Get() }).OnClick(installHelper)
											})
											ui.Show(func() bool {
												return !batHelperOKSig.Get() && batDaemonStatusSig.Get() == "requires_approval"
											}, func() {
												ui.PrimaryButton("打开登录项设置").Disabled(noBattery).OnClick(func() {
													a.openLoginItemsSettings()
												})
												ui.Button("刷新状态").Disabled(noBattery).OnClick(func() {
													a.refreshBatteryNow()
												})
											})
											ui.Show(func() bool { return batHelperOKSig.Get() }, func() {
												ui.Button("卸载助手").Disabled(func() bool { return noBattery() || batHelperBusySig.Get() }).OnClick(func() {
													batHelperBusySig.Set(true)
													batHelperErrSig.Set("")
													go func() {
														err := a.uninstallBatteryDaemon()
														if w := a.settingsWin; w != nil {
															w.Update(func() {
																batHelperBusySig.Set(false)
																if err != nil {
																	batHelperErrSig.Set("卸载失败：" + err.Error())
																}
																refreshBatteryUI()
															})
														}
													}()
												})
											})
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("启用充电上限").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("达到设定电量后暂停充电，改由外接电源直接供电").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(batEnabledSig, "").Label("启用充电上限").Disabled(noBattery).OnChange(func() {
											persistBatteryConfig()
										})
									})
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Text("充电上限").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
										ui.Segmented(batLimitIdxSig, "80%", "85%", "90%", "95%", "100%").Label("充电上限").Disabled(batLimitDisabled).OnChange(func() {
											persistBatteryConfig()
										})
										ui.Button(func() string {
											if batTopUpSig.Get() {
												return "恢复限充"
											}
											return "临时充满"
										}).Disabled(batLimitDisabled).OnClick(func() {
											go a.toggleBatteryTopUp()
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("航行模式（Sailing）").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text(func() string {
												if !batSailingOKSig.Get() {
													if strings.Contains(batBackendSig.Get(), "PowerUI") {
														return "当前设备由系统 PowerUI 原生管理限充防抖，不支持手动设置航行模式"
													}
													if batHelperOKSig.Get() {
														return "当前设备限充接口不支持手动设置航行模式"
													}
													if batHelperOutdatedSig.Get() {
														return "旧版助手已自动卸载，请在上方点击「重新安装助手」后可用"
													}
													return "需先启用上方特权控制助手（SMC）后可用"
												}
												lim := idxToLimit(batLimitIdxSig.Get())
												delta := idxToSailingDelta(batSailingIdxSig.Get())
												return fmt.Sprintf("到达 %d%% 后暂停，电量降至 %d%% 以下再恢复充电", lim, max(10, lim-delta))
											}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(batSailingEnabledSig, "").Label("航行模式").Disabled(batSailingSwitchDisabled).OnChange(func() {
											persistBatteryConfig()
										})
									})
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("航行差异值").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
										ui.Segmented(batSailingIdxSig, "3%", "5%", "10%").Label("航行差异值").Disabled(batSailingDisabled).OnChange(func() {
											persistBatteryConfig()
										})
									})
									settingsHairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("自动放电").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text("插电且当前电量高于上限时，自动切换电池供电放回上限").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(batAutoDischargeSig, "").Label("自动放电").Disabled(batAutoDischargeDisabled).OnChange(func() {
											persistBatteryConfig()
										})
									})
									settingsHairline()
									ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
										ui.Column().Style(s.Gap(2)).Children(func() {
											ui.Text("MagSafe 充电指示灯").Style(s.FontSize(12.5), s.FontWeight(s.Medium))
											ui.Text(func() string {
												if !batHelperOKSig.Get() {
													if batHelperOutdatedSig.Get() {
														return "旧版助手已自动卸载，请在上方点击「重新安装助手」后可用"
													}
													return "需先启用上方特权控制助手（SMC）后可用"
												}
												if !batMagSafeOKSig.Get() {
													return "当前设备不支持 MagSafe 指示灯控制（未检测到可写的 ACLC 键）"
												}
												switch idxToMagSafeLED(batMagSafeLEDIdxSig.Get()) {
												case battery.MagSafeLEDAuto:
													return "充电亮橙、达上限亮绿、放电慢闪橙；需 MagSafe 充电线与特权助手"
												case battery.MagSafeLEDGreen:
													return "插电时常亮绿灯"
												case battery.MagSafeLEDAmber:
													return "插电时常亮橙灯"
												case battery.MagSafeLEDOff:
													return "插电时熄灭 MagSafe 指示灯"
												default:
													return "由 macOS 系统自动控制 MagSafe 指示灯"
												}
											}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center)).Children(func() {
											ui.Segmented(batMagSafeLEDIdxSig, "系统默认", "自动联动", "绿灯", "橙灯", "熄灭").Label("MagSafe 充电指示灯").Disabled(batMagSafeDisabled).OnChange(func() {
												persistBatteryConfig()
											})
										})
									})
								})

								// Card 3: 电池校准
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
									s.When(noBattery, s.Opacity(settingsDisabledOpacity)),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("电池校准（4 步自动循环）").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text(func() string {
												minPct := idxToCalMin(batCalMinIdxSig.Get())
												lim := idxToLimit(batLimitIdxSig.Get())
												return fmt.Sprintf("流程：充至 100%% → 放至 %d%% → 充至 100%% 静置 30 分钟 → 放回 %d%%", minPct, lim)
											}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
											ui.Show(func() bool {
												p := batCalPhaseSig.Get()
												return p == "" || p == battery.CalIdle
											}, func() {
												ui.PrimaryButton("开始校准").Disabled(func() bool { return noBattery() || !batHelperOKSig.Get() }).OnClick(func() {
													go a.startBatteryCalibration()
												})
											})
											ui.Show(func() bool {
												p := batCalPhaseSig.Get()
												return p != "" && p != battery.CalIdle
											}, func() {
												ui.Button("停止校准").Disabled(noBattery).OnClick(func() {
													go a.stopBatteryCalibration()
												})
											})
										})
									})
									hairline()
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("校准最低放电电量").Style(s.FontSize(12), s.TextColor(s.Palette.TextMuted))
										ui.Segmented(batCalMinIdxSig, "10%", "15%", "20%").Label("校准最低放电电量").Disabled(noBattery).OnChange(func() {
											persistBatteryConfig()
										})
									})
									ui.Text(func() string {
										ts := batLastCalAtSig.Get()
										status := battery.CalibrationPhaseLabel(batCalPhaseSig.Get())
										if ts <= 0 {
											return fmt.Sprintf("当前状态：%s · 上次校准：暂无记录", status)
										}
										return fmt.Sprintf("当前状态：%s · 上次校准：%s", status, time.Unix(ts, 0).Format("2006/01/02"))
									}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									ui.Show(func() bool {
										p := batCalPhaseSig.Get()
										return !batHelperOKSig.Get() && (p == "" || p == battery.CalIdle)
									}, func() {
										ui.Text("需先在上方安装特权控制助手（SMC）后可用").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})
								})

								ui.Show(func() bool { return batInfoSig.Get().Present }, func() {
									settingsCardRaw(func() {
										settingsRow("电池图标与数字电量", "", func() {
											ui.Button("前往菜单栏设置").OnClick(func() { tabSig.Set(11) })
										})
									})
								})
						})
					},

					// Tab 8: General (Startup, Permissions & Updates)
					func() {
						settingsScrollPage(func() {
							settingsPageHeader("通用", "开机启动、系统权限状态、配置备份与软件更新", nil)
						}, func() {
							// Startup & System Monitor card
							settingsCardRaw(func() {
								settingsRow("开机自动启动", "登录 macOS 后自动在菜单栏运行 Tack", func() {
									ui.Switch(loginEnabledSig, "").Label("开机自动启动").OnChange(func() {
										a.setLogin(loginEnabledSig.Peek())
										loginEnabledSig.Set(a.loginNow())
									})
								})
								settingsHairline()
								settingsRow("系统监控", "在浮窗顶部显示监控页，关闭后停止监控采样并清空缓存", func() {
									ui.Switch(monitorEnabledSig, "").Label("系统监控").OnChange(func() {
										a.setSystemMonitorEnabled(monitorEnabledSig.Peek())
									})
								})
							})

							// Screen clean & keyboard lock card
							settingsCardRaw(func() {
								ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
									ui.Text("屏幕清洁与锁定键盘").Style(s.FontSize(13), s.FontWeight(s.Semibold))
									ui.Text("长按 Esc 1.5 秒或 Control+Option+Esc 退出").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
								})
								settingsRow("屏幕清洁", "全屏黑幕并屏蔽键鼠", func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										shortcutRecorderField(screenCleanShortcutSig).Style(s.Width(180))
										ui.Button("开启").OnClick(func() {
											go a.toggleScreenClean()
										})
									})
								})
								settingsHairline()
								settingsRow("锁定键盘", "仅屏蔽键盘，鼠标可解锁", func() {
									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										shortcutRecorderField(keyboardLockShortcutSig).Style(s.Width(180))
										ui.Button("锁定").OnClick(func() {
											go a.toggleKeyboardLock()
										})
									})
								})
							})

								// System permissions card
								ui.Column().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Gap(8),
								).Children(func() {
									ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
										ui.Text("系统权限状态").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Button("刷新状态").OnClick(func() {
											if a.gestureSvc == nil {
												return
											}
											trustedSig.Set(a.gestureSvc.IsTrusted())
											inputTrustedSig.Set(a.gestureSvc.IsInputMonitoringTrusted())
											screenRecTrustedSig.Set(a.gestureSvc.IsScreenRecordingTrusted())
											logiStatusSig.Set(a.gestureSvc.LogiDeviceStatus())
										})
									})

									permRow := func(title, desc string, okFn func() bool, openFn func()) {
										settingsHairline()
										ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10), s.Padding(6, 0)).Children(func() {
											ui.Column().Style(s.Gap(1), s.Width(0), s.Grow(1)).Children(func() {
												ui.Text(title).Style(s.FontSize(12.5), s.FontWeight(s.Medium))
												ui.Text(desc).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
											})
											ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
												ui.Text(func() string {
													if okFn() {
														return "已授权"
													}
													return "未授权"
												}).Style(
													s.FontSize(11.5),
													s.FontWeight(s.Semibold),
													s.TextColor(s.Palette.TextMuted),
													s.When(okFn, s.TextColor(s.Palette.Success)),
												)
												ui.Show(func() bool { return !okFn() }, func() {
													ui.Button("前往开启").OnClick(openFn)
												})
											})
										})
									}

									permRow("辅助功能", "全局识别鼠标手势、鼠标按键、快捷键与窗口操作", func() bool { return trustedSig.Get() }, func() {
										if a.gestureSvc != nil {
											a.gestureSvc.PromptTrust()
											_ = a.gestureSvc.OpenAccessibilitySettings()
										}
									})
									permRow("输入监控", "接管罗技鼠标模式切换键（HID++ 2.0）", func() bool { return inputTrustedSig.Get() }, func() {
										if a.gestureSvc != nil {
											a.gestureSvc.RequestInputMonitoring()
											_ = a.gestureSvc.OpenInputMonitoringSettings()
										}
									})
									permRow("屏幕录制", "截图、屏幕二维码识别和实时窗口缩略图预览", func() bool { return screenRecTrustedSig.Get() }, func() {
										if a.gestureSvc != nil {
											_ = a.gestureSvc.OpenScreenRecordingSettings()
										}
									})
								})

								// Config backup & restore card
								ui.Row().Style(
									s.Width(s.Fill),
									s.Background(s.Palette.Surface),
									s.BorderWidth(1),
									s.BorderColor(s.Palette.Border),
									s.Radius(10),
									s.Padding(12, 14),
									s.Align(s.Center),
									s.Justify(s.SpaceBetween),
									s.Gap(12),
								).Children(func() {
									ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
										ui.Text("配置备份与恢复").Style(s.FontSize(13), s.FontWeight(s.Semibold))
										ui.Text("导出或导入 Tack 全部配置，包含截图与贴图设置，不含图片文件").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
										ui.Show(func() bool { return ioStatusSig.Get() != "" }, func() {
											ui.Text(ioStatusSig).Style(s.FontSize(11), s.TextColor(s.Palette.Accent))
										})
										ui.Button("导出全部配置…").OnClick(func() {
											curCfg := a.state().cfg
											data, err := exportFullConfigJSON(curCfg)
											if err != nil {
												ioStatusSig.Set("导出失败")
												return
											}
											go func() {
												path, err := mygo.Dialog.Save(mygo.SaveDialogOptions{
													Parent:      win,
													Title:       "导出 Tack 全部配置",
													DefaultPath: "tack-config.json",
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
													Title:   "导入 Tack 配置",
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
												imported, ierr := importFullConfigJSON(raw, a.state().cfg)
												if w := a.settingsWin; w != nil {
													w.Update(func() {
														if ierr != nil {
															ioStatusSig.Set("格式无效")
															return
														}
														a.setLocked(imported.Locked)
														if imported.LockedID != "" {
															a.setSource(imported.LockedID)
														}
														a.setAutoCheckUpdate(imported.autoCheckUpdateEnabled())
														autoCheckUpdateSig.Set(imported.autoCheckUpdateEnabled())
														a.setSystemMonitorEnabled(!imported.SystemMonitorDisabled)
														monitorEnabledSig.Set(!imported.SystemMonitorDisabled)
														syncingCleanLock = true
														screenCleanShortcutSig.Set(imported.ScreenCleanShortcut)
														keyboardLockShortcutSig.Set(imported.KeyboardLockShortcut)
														syncingCleanLock = false
														a.setCleanLockShortcuts(imported.ScreenCleanShortcut, imported.KeyboardLockShortcut)
														ib := battery.NormalizeConfig(imported.Battery)
														batEnabledSig.Set(ib.Enabled)
														batLimitIdxSig.Set(limitToIdx(ib.ChargeLimit))
														batSailingEnabledSig.Set(ib.SailingEnabled)
														batSailingIdxSig.Set(sailingDeltaToIdx(ib.SailingDelta))
														batAutoDischargeSig.Set(ib.AutoDischarge)
														batMagSafeLEDIdxSig.Set(magSafeLEDToIdx(ib.MagSafeLED))
														batCalMinIdxSig.Set(calMinToIdx(ib.CalibrationMin))
														batLastCalAtSig.Set(ib.LastCalibratedAt)
														a.setBatteryConfig(ib)
														ikm := keymap.NormalizeConfig(imported.Keymap)
														kmThresholdSig.Set(ikm.HoldThresholdMs)
														kmExcludedSig.Set(append([]keymap.ExcludedApp(nil), ikm.ExcludedApps...))
														kmDevicesSig.Set(append([]keymap.DeviceProfile(nil), ikm.Devices...))
														a.setKeymapConfig(ikm)
														applyLoadedConfig(imported.Gesture)
														a.applyGestureConfigWithSource(imported.Gesture, true)
														capturePage.load(imported.Capture)
														menuPage.load(imported.MenuBar)
														a.setMenuBar(imported.MenuBar)
														ioStatusSig.Set("已导入")
													})
												}
											}()
										})
									})
								})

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
										ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
											ui.Text("软件更新").Style(s.FontSize(13), s.FontWeight(s.Semibold))
											ui.Text("启动时及后台定期自动检查新版本（当前版本：v"+appVersion+"）").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Switch(autoCheckUpdateSig, "").Label("启动时自动检查更新")
									})

									settingsHairline()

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
											s.Background(settingsFlatRowBg),
											s.Radius(8),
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
						})
					},
					// Keep existing tab indices stable for menu and update shortcuts.
					func() {
						ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(10)).Children(func() {
							settingsPageHeader("窗口布局", "拖动窗口选择布局，或通过系统动作分屏、居中、恢复和跨屏移动", nil)
							layout.view(persistConfig, hairline, getSymbolBadge, getAppIcon, runningSig, func() {
								if a.gestureSvc != nil {
									runningSig.Set(a.gestureSvc.RunningApps())
								}
							}, func(index int) {
								switch index {
								case 1:
									kmComposerKindSig.Set(1)
								case 2:
									gestureSubTabSig.Set(0)
								}
								tabSig.Set(index)
							})
						})
					},
					func() {
						ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(10)).Children(func() {
							settingsPageHeader("截图与贴图", "设置截图快捷键、贴图外观和拖放架的显示方式", nil)
							capturePage.view(win, captureSection, screenRecTrustedSig, func() {
								if a.gestureSvc != nil {
									_ = a.gestureSvc.OpenScreenRecordingSettings()
								}
							}, func() {
								if a.gestureSvc != nil {
									screenRecTrustedSig.Set(a.gestureSvc.IsScreenRecordingTrusted())
								}
							})
						})
					},
					func() {
						ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(10)).Children(func() {
							settingsPageHeader("菜单栏", "选择常驻指标、排列方式和浮窗操作", nil)
							menuPage.view(monitorEnabledSig)
						})
					},
				).Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0))
				})
			})
		}),
	}
	win = mygo.NewWindow(opts)
	a.settingsMenuBarSync = func() {
		if tabSig.Peek() == 11 {
			win.Update(refreshMenuPreview)
		}
	}
	a.settingsDisplaySync = func() {
		if win != nil {
			win.Update(func() {
				refreshDisplays()
			})
		}
	}
	a.settingsBluetoothSync = func() {
		if win != nil {
			win.Update(func() {
				refreshBTDevices()
			})
		}
	}
	a.settingsBatterySync = func() {
		if win != nil {
			win.Update(func() {
				refreshBatteryUI()
			})
		}
	}

	win.OnClose(func(*mygo.CloseEvent) {
		stopAnimOnce.Do(func() { close(stopAnim) })
		resetHoldComboPause()
		setHoldComboPausedHook = nil
		if a.gestureSvc != nil {
			a.gestureSvc.SetGesturePadHovered(false)
		}
		if bleScanningSig.Peek() && a.gestureSvc != nil {
			_ = a.gestureSvc.StopBLEScan()
		}
		a.mu.Lock()
		a.settingsWin = nil
		a.settingsMenuBarSync = nil
		a.settingsTrusted = nil
		a.settingsInputTrusted = nil
		a.settingsLogiStatus = nil
		a.settingsMouseDevices = nil
		a.settingsTabSig = nil
		a.settingsSync = nil
		a.settingsUpdateSync = nil
		a.settingsInputSync = nil
		a.settingsDisplaySync = nil
		a.settingsBluetoothSync = nil
		a.settingsBatterySync = nil
		a.mu.Unlock()
		mygo.App.SetActivationPolicy(mygo.ActivationPolicyAccessory)
	})

	go func() {
		for {
			animating := false
			win.Update(func() {
				if tabSig.Peek() == 2 && gestureSubTabSig.Peek() == 0 && !padDrawing && ruleTriggerIdxSig.Peek() == 0 && len(rulePatternSig.Peek()) > 0 {
					padEl.Repaint()
					animating = true
				}
			})
			delay := 120 * time.Millisecond
			if animating {
				delay = 16 * time.Millisecond
			}
			select {
			case <-stopAnim:
				return
			case <-time.After(delay):
			}
		}
	}()

	go func() {
		ticker := time.NewTicker(1 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-stopAnim:
				return
			case <-ticker.C:
				if tabSig.Peek() == 5 {
					win.Update(func() {
						refreshBLE()
						refreshBTDevices()
					})
				}
			}
		}
	}()

	a.mu.Lock()
	a.settingsWin = win
	a.mu.Unlock()
	mygo.App.SetActivationPolicy(mygo.ActivationPolicyRegular)
	win.Show()
	win.Focus()
	if triggerUpdateCheck {
		a.startUpdateCheck()
	}
}

func formatDisplayResLabel(w, h int, hiDPI bool) string {
	if w <= 0 || h <= 0 {
		return "未知"
	}
	if hiDPI {
		return fmt.Sprintf("%d×%d (HiDPI)", w, h)
	}
	return fmt.Sprintf("%d×%d", w, h)
}

func formatDisplayHzLabel(hz float64) string {
	if hz <= 0 {
		return "默认"
	}
	return fmt.Sprintf("%.0f Hz", math.Round(hz))
}

func computeDisplayCanvasRects(list []gesturemod.DisplayInfo, dragOrigins map[uint32][2]int, bounds ui.Rect) (map[uint32]ui.Rect, float32) {
	out := make(map[uint32]ui.Rect, len(list))
	if len(list) == 0 || bounds.W <= 32 || bounds.H <= 32 {
		return out, 1
	}
	type vRect struct {
		id         uint32
		x, y, w, h float64
	}
	var vRects []vRect
	maxEnabledRight := 0.0
	hasEnabled := false
	for _, d := range list {
		if d.Enabled && d.Width > 0 && d.Height > 0 {
			hasEnabled = true
			ox := d.OriginX
			if pos, ok := dragOrigins[d.DisplayID]; ok {
				ox = pos[0]
			}
			r := float64(ox + d.Width)
			if r > maxEnabledRight {
				maxEnabledRight = r
			}
		}
	}
	disabledOffsetX := 0.0
	if hasEnabled {
		disabledOffsetX = maxEnabledRight + 160
	}
	for _, d := range list {
		if d.Enabled && d.Width > 0 && d.Height > 0 {
			ox, oy := d.OriginX, d.OriginY
			if pos, ok := dragOrigins[d.DisplayID]; ok {
				ox, oy = pos[0], pos[1]
			}
			vRects = append(vRects, vRect{id: d.DisplayID, x: float64(ox), y: float64(oy), w: float64(d.Width), h: float64(d.Height)})
		} else {
			w, h := 1280.0, 800.0
			vRects = append(vRects, vRect{id: d.DisplayID, x: disabledOffsetX, y: 0, w: w, h: h})
			disabledOffsetX += w + 120
		}
	}

	minX, minY := vRects[0].x, vRects[0].y
	maxX, maxY := vRects[0].x+vRects[0].w, vRects[0].y+vRects[0].h
	for _, vr := range vRects[1:] {
		if vr.x < minX {
			minX = vr.x
		}
		if vr.y < minY {
			minY = vr.y
		}
		if vr.x+vr.w > maxX {
			maxX = vr.x + vr.w
		}
		if vr.y+vr.h > maxY {
			maxY = vr.y + vr.h
		}
	}

	totalW := maxX - minX
	totalH := maxY - minY
	if totalW <= 0 {
		totalW = 1
	}
	if totalH <= 0 {
		totalH = 1
	}
	pad := 18.0
	scaleX := (float64(bounds.W) - 2*pad) / totalW
	scaleY := (float64(bounds.H) - 2*pad) / totalH
	scale := scaleX
	if scaleY < scale {
		scale = scaleY
	}
	if scale <= 0 {
		scale = 0.05
	}
	offsetX := float64(bounds.X) + (float64(bounds.W)-totalW*scale)/2 - minX*scale
	offsetY := float64(bounds.Y) + (float64(bounds.H)-totalH*scale)/2 - minY*scale

	for _, vr := range vRects {
		out[vr.id] = ui.Rect{
			X: float32(offsetX + vr.x*scale),
			Y: float32(offsetY + vr.y*scale),
			W: float32(math.Max(28, vr.w*scale)),
			H: float32(math.Max(20, vr.h*scale)),
		}
	}
	return out, float32(scale)
}

func snapDisplayOrigin(dragID uint32, ox, oy int, list []gesturemod.DisplayInfo) (int, int) {
	var dragW, dragH int
	for _, d := range list {
		if d.DisplayID == dragID {
			dragW, dragH = d.Width, d.Height
			break
		}
	}
	if dragW <= 0 || dragH <= 0 {
		return ox, oy
	}
	const snapThresh = 60
	bestX, bestY := ox, oy
	bestDX, bestDY := snapThresh+1, snapThresh+1

	for _, other := range list {
		if !other.Enabled || other.DisplayID == dragID || other.Width <= 0 || other.Height <= 0 {
			continue
		}
		xCandidates := []int{
			other.OriginX,
			other.OriginX + other.Width,
			other.OriginX - dragW,
			other.OriginX + other.Width - dragW,
		}
		for _, cx := range xCandidates {
			if diff := absInt(ox - cx); diff < bestDX {
				bestDX = diff
				bestX = cx
			}
		}
		yCandidates := []int{
			other.OriginY,
			other.OriginY + other.Height,
			other.OriginY - dragH,
			other.OriginY + other.Height - dragH,
		}
		for _, cy := range yCandidates {
			if diff := absInt(oy - cy); diff < bestDY {
				bestDY = diff
				bestY = cy
			}
		}
	}
	return bestX, bestY
}

func absInt(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

var conflictingMouseProcessMap = map[string]string{
	"logioptionsplus_agent": "Logi Options+",
	"logioptionsplus":       "Logi Options+",
	"logimgrdaemon":         "Logitech Options",
	"logi options":          "Logitech Options",
	"logitech options":      "Logitech Options",
	"lghub_agent":           "Logitech G HUB",
	"lghub":                 "Logitech G HUB",
	"mac mouse fix helper":  "Mac Mouse Fix",
	"mac mouse fix":         "Mac Mouse Fix",
	"bettermouse":           "BetterMouse",
	"linearmouse":           "LinearMouse",
	"mos":                   "Mos",
	"steermouse":            "SteerMouse",
	"steermousemanager":     "SteerMouse",
	"bettertouchtool":       "BetterTouchTool",
	"karabiner_grabber":     "Karabiner-Elements",
	"karabiner-elements":    "Karabiner-Elements",
}

func parseConflictingMouseApps(psOutput string) []string {
	seen := make(map[string]bool)
	var out []string
	for _, rawLine := range strings.Split(psOutput, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		base := strings.ToLower(filepath.Base(line))
		if name, ok := conflictingMouseProcessMap[base]; ok && !seen[name] {
			seen[name] = true
			out = append(out, name)
		}
	}
	return out
}

func detectConflictingMouseApps() []string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "ps", "-Axo", "comm=").Output()
	if err != nil {
		return nil
	}
	return parseConflictingMouseApps(string(out))
}

func magSafeLEDToIdx(mode string) int {
	switch mode {
	case battery.MagSafeLEDAuto:
		return 1
	case battery.MagSafeLEDGreen:
		return 2
	case battery.MagSafeLEDAmber:
		return 3
	case battery.MagSafeLEDOff:
		return 4
	default:
		return 0
	}
}

func idxToMagSafeLED(idx int) string {
	switch idx {
	case 1:
		return battery.MagSafeLEDAuto
	case 2:
		return battery.MagSafeLEDGreen
	case 3:
		return battery.MagSafeLEDAmber
	case 4:
		return battery.MagSafeLEDOff
	default:
		return battery.MagSafeLEDSystem
	}
}
