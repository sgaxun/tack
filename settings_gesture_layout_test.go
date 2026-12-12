package main

import (
	"testing"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

func TestShortcutCaptureReleasesOnCancelBlurAndRemoval(t *testing.T) {
	f := ui.NewSignal("")
	visible := ui.NewSignal(true)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill)).Children(func() {
			ui.Show(visible.Get, func() {
				ui.Row().Style(s.Width(s.Fill)).Children(func() { shortcutRecorderField(f) })
			})
			ui.TextInput(ui.NewSignal("")).Style(s.Width(s.Fill))
		})
	}, 320, 120)
	defer tt.Close()
	for _, stop := range []string{"escape", "blur", "save", "remove"} {
		tt.ClickAt(ui.Point{X: 30, Y: 16})
		tt.Frame()
		if holdComboPauseCount.Load() != 1 {
			t.Fatalf("%s: recorder did not suspend shortcuts", stop)
		}
		switch stop {
		case "escape":
			tt.Key(0, ui.KeyEscape)
		case "blur":
			tt.ClickAt(ui.Point{X: 30, Y: 46})
		case "save":
			tt.Key(ui.Super, ui.KeyTab)
			if f.Peek() != "Super+Tab" {
				t.Fatalf("shortcut not recorded: %q", f.Peek())
			}
		case "remove":
			visible.Set(false)
		}
		tt.Frame()
		if holdComboPauseCount.Load() != 0 {
			t.Fatalf("%s: shortcuts still suspended", stop)
		}
	}
}

func TestGestureEditorResizing(t *testing.T) {
	tt := ui.NewTester(func() {
		ui.Row().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() {
			gestureRuleEditor(func() {
				row := func(label string, h float32) {
					ui.Box().Label(label).Style(s.Width(s.Fill), s.Height(h), s.NoShrink(true))
				}
				row("启用", 20)
				row("名称", 28)
				row("触发方式", 28)
				gesturePreviewArea(func() {
					row("轨迹", 14)
					ui.Box().Label("画板").Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(80))
					row("手势重复", 14)
				})
				row("触发动作", 64)
				row("恢复默认手势", 28)
			})
		})
	}, 430, 540)
	defer tt.Close()
	find := func(label string) ui.Rect {
		r, ok := tt.Find(label)
		if !ok {
			t.Fatalf("missing %s", label)
		}
		return r
	}
	for _, h := range []float32{540, 360, 270, 540} {
		tt.Resize(430, h)
		tt.Frame()
		tt.Frame()
		pad, warning, action := find("画板"), find("手势重复"), find("触发动作")
		if pad.H < 80 || pad.Y+pad.H >= warning.Y || warning.Y+warning.H >= action.Y {
			t.Fatalf("height %v: pad %v, warning %v, action %v", h, pad, warning, action)
		}
		if h == 540 && (pad.H < 200 || pad.Y < 0) {
			t.Fatalf("pad did not expand after resize: %v", pad)
		}
		if h == 270 {
			tt.Scroll(ui.Point{X: 100, Y: 100}, 0, 180)
			tt.Frame()
			if reset := find("恢复默认手势"); reset.Y+reset.H > h {
				t.Fatalf("reset button unreachable: %v", reset)
			}
		}
	}
}
