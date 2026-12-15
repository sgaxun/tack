package main

import (
	"slices"
	"testing"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/capture"
)

func TestCaptureSettings(t *testing.T) {
	var saves []capture.Config
	var actions []string
	var opened bool
	trusted := ui.NewSignal(false)
	section := ui.NewSignal(0)
	initial := capture.DefaultConfig()
	initial.ShelfMode = "hanging"
	page := newCaptureSettings(initial,
		func(c capture.Config) { saves = append(saves, c) },
		func(id string) { actions = append(actions, id) },
		func() []string { return []string{"Studio Display", "Studio Display"} })
	page.otherShortcuts = []captureShortcut{{"窗口切换", ui.NewSignal("Command+Tab")}}
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Gap(10)).Children(func() {
			page.view(nil, section, trusted, func() { opened = true }, func() { trusted.Set(true) })
		})
	}, 530, 420)
	defer tt.Close()
	click := func(label string) {
		t.Helper()
		if err := tt.Click(label); err != nil {
			t.Fatalf("%s: %v, visible %v", label, err, tt.Texts())
		}
		tt.Frame()
	}
	click("前往开启")
	click("刷新")
	if !opened || !trusted.Peek() || tt.HasText("前往开启") {
		t.Fatal("permission actions failed")
	}
	click("执行开始截图")
	click("执行框选识别二维码")
	click("识别剪贴板图片二维码")
	click("贴图")
	click("执行剪贴板贴图")
	click("执行显示或隐藏全部贴图")
	click("拖放架")
	click("执行显示或隐藏拖放架")
	if !slices.Equal(actions, []string{"capture", "qr", "clipboardQR", "pin", "toggle", "shelf"}) || len(saves) != 0 {
		t.Fatalf("actions %v, saves %v", actions, saves)
	}
	click("迷你")
	if len(saves) != 1 || saves[0].ShelfMode != "mini" {
		t.Fatalf("mode change: %v", saves)
	}
	click("截图")
	click("开始截图快捷键")
	tt.Key(ui.Super, ui.KeyTab)
	tt.Frame()
	if len(saves) != 2 || saves[1].Shortcut != "Super+Tab" || !tt.HasText("窗口切换") {
		t.Fatalf("recording: %v, %v", saves, tt.Texts())
	}
	imported := capture.DefaultConfig()
	imported.ShelfMode = "hanging"
	imported.Shortcut, imported.PinShortcut = "Super+K", "Cmd+K"
	imported.Format, imported.Quality = "jpeg", 78
	imported.ShelfDisplay, imported.Duration = "Offline Monitor", 0
	imported.Scale, imported.Opacity = 225, 61
	page.load(imported)
	tt.Frame()
	tt.Frame()
	if !tt.HasText("剪贴板贴图") || !tt.HasText("JPEG 质量") || len(saves) != 3 || saves[2] != imported {
		t.Fatalf("import: %v, %v", saves, tt.Texts())
	}
	click("开始截图快捷键")
	tt.Key(0, ui.KeyBackspace)
	tt.Frame()
	imported.Shortcut = ""
	if len(saves) != 4 || saves[3] != imported || tt.HasText("重复") {
		t.Fatalf("clear after import: %v", saves)
	}
	click("拖放架")
	click("刷新显示器")
	if !tt.HasText("Offline Monitor") || len(saves) != 4 {
		t.Fatalf("offline display lost: %v", tt.Texts())
	}
	click("贴图")
	tt.Resize(530, 230)
	tt.Frame()
	tt.Scroll(ui.Point{X: 100, Y: 150}, 0, 1000)
	tt.Frame()
	if r, ok := tt.Find("启动时恢复贴图"); !ok || r.Y < 0 || r.Y+r.H > 230 {
		t.Fatalf("last row unreachable: %v", r)
	}
}

func TestCaptureSettingsEdits(t *testing.T) {
	cfg := capture.DefaultConfig()
	page := newCaptureSettings(cfg, func(c capture.Config) { cfg = c }, nil, nil)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() {
			page.view(nil, ui.NewSignal(0), ui.NewSignal(true), nil, nil)
		})
	}, 530, 880)
	defer tt.Close()
	click := func(label string) {
		t.Helper()
		if err := tt.Click(label); err != nil {
			t.Fatal(err)
		}
		tt.Frame()
	}
	click("图片格式")
	click("JPEG")
	click("Increase")
	if cfg.Format != "jpeg" || cfg.Quality != 91 {
		t.Fatalf("JPEG settings: %+v", cfg)
	}
	click("编辑文件名称")
	click("文件名前缀")
	tt.Key(ui.Super, ui.KeyA)
	tt.Type("Shot")
	tt.Frame()
	if cfg.Prefix != "Shot" {
		t.Fatalf("prefix: %q", cfg.Prefix)
	}
	tt.Type("/")
	tt.Frame()
	if cfg.Prefix != "Shot" || !tt.HasText("仍使用上次有效值") {
		t.Fatal("invalid prefix should keep the last valid value")
	}
	if !tt.HasText(cfg.Directory) || !tt.HasText("双击左键") || !tt.HasText("单击右键") || !tt.HasText("双击右键") {
		t.Fatalf("missing save location or mouse action group: %v", tt.Texts())
	}
	click("双击左键")
	click("退出截屏")
	click("单击右键")
	click("钉至桌面")
	click("双击右键")
	click("拷贝并保存")
	click("显示十字线")
	if cfg.DoubleLeftAction != "cancel" || cfg.SingleRightAction != "pin" || cfg.DoubleRightAction != "copySave" || cfg.Crosshair {
		t.Fatalf("mouse action edits: %+v", cfg)
	}
}

func TestCaptureShelfChoices(t *testing.T) {
	cfg := capture.DefaultConfig()
	saves := 0
	page := newCaptureSettings(cfg, func(c capture.Config) { cfg = c; saves++ }, nil, func() []string { return nil })
	section := ui.NewSignal(2)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() {
			page.view(nil, section, ui.NewSignal(true), nil, nil)
		})
	}, 530, 420)
	defer tt.Close()
	var right float32
	for i, label := range []string{"预览", "迷你", "悬挂", "无"} {
		r, ok := tt.Find(label)
		if !ok || r.X < right || r.X+r.W > 530 || r.H < 70 {
			t.Fatalf("shelf tile %s out of order or clipped: %v", label, r)
		}
		right = r.X + r.W
		for range 2 {
			if err := tt.Click(label); err != nil {
				t.Fatal(err)
			}
			tt.Frame()
		}
		if saves != i+1 || cfg.ShelfMode != []string{"preview", "mini", "hanging", "off"}[i] {
			t.Fatalf("selection %s: mode %s, saves %d", label, cfg.ShelfMode, saves)
		}
	}
}
