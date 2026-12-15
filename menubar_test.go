package main

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"os"
	"slices"
	"testing"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
	gesturemod "tack/modules/gesture"
)

func TestMenuBarLivePreview(t *testing.T) {
	var saved menuBarConfig
	page := newMenuBarSettings(menuBarConfig{Items: []string{"cpu", "memory"}}, func(m menuBarConfig) { saved = m })
	makeFrame := func(width int, alpha uint8) *menuBarFrame {
		img := image.NewRGBA(image.Rect(0, 0, width*2, 36))
		for i := 0; i < width*2; i++ {
			img.SetRGBA(i, 10, color.RGBA{A: alpha})
		}
		var buf bytes.Buffer
		if err := png.Encode(&buf, img); err != nil {
			t.Fatal(err)
		}
		return &menuBarFrame{png: buf.Bytes(), items: []string{"cpu", "memory"}, columns: []gesturemod.MenuBarColumn{{Width: 31}, {Width: 31}}}
	}
	frame := makeFrame(62, 255)
	if path := os.Getenv("TACK_TRAY_INPUT"); path != "" {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		frame.png = data
	}
	page.updatePreview(frame, true)
	enabled := ui.NewSignal(true)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { page.view(enabled) })
	}, 530, 690)
	defer tt.Close()
	find := func(name string) ui.Rect {
		t.Helper()
		r, ok := tt.Find("预览" + name)
		if !ok {
			t.Fatalf("missing %s: %v", name, tt.Texts())
		}
		return r
	}
	cpu, mem := find("CPU 占用"), find("内存占用")
	if cpu.W != 31 || cpu.H != 18 || cpu.X+cpu.W != mem.X {
		t.Fatal(cpu, mem)
	}
	if err := tt.Click("切换预览大小"); err != nil {
		t.Fatal(err)
	}
	tt.Frame()
	cpu, mem = find("CPU 占用"), find("内存占用")
	if cpu.W != 62 || cpu.H != 36 || cpu.X+cpu.W != mem.X {
		t.Fatal(cpu, mem)
	}
	if path := os.Getenv("TACK_LIVE_OUTPUT"); path != "" {
		file, err := os.Create(path)
		if err != nil {
			t.Fatal(err)
		}
		defer file.Close()
		if err := png.Encode(file, tt.Image()); err != nil {
			t.Fatal(err)
		}
	}
	tt.Press(cpu.Center(), 0)
	tt.MoveTo(ui.Point{X: cpu.Center().X + 9, Y: cpu.Center().Y})
	page.updatePreview(makeFrame(62, 128), true)
	tt.Frame()
	tt.MoveTo(mem.Center())
	tt.Release(mem.Center())
	tt.Frame()
	if !slices.Equal(saved.Items, []string{"memory", "cpu"}) {
		t.Fatalf("refresh interrupted drag: %v", saved)
	}
	stacked := makeFrame(48, 255)
	stacked.columns = []gesturemod.MenuBarColumn{{Width: 48, Stacked: true}}
	stacked.items = saved.Items
	page.updatePreview(stacked, false)
	tt.Frame()
	cpu, mem = find("CPU 占用"), find("内存占用")
	if mem.H != 18 || mem.Y+mem.H != cpu.Y || mem.X != cpu.X {
		t.Fatal(cpu, mem)
	}
	tt.Press(mem.Center(), 0)
	tt.MoveTo(ui.Point{X: mem.Center().X + 9, Y: mem.Center().Y})
	tt.MoveTo(cpu.Center())
	tt.Release(cpu.Center())
	tt.Frame()
	if !slices.Equal(saved.Items, []string{"cpu", "memory"}) {
		t.Fatalf("stacked drag: %v", saved)
	}
	page.updatePreview(nil, false)
	tt.Frame()
	if tt.HasText("实时预览") {
		t.Fatal("stale preview")
	}
}

func TestMenuBarActionsAndSampling(t *testing.T) {
	m := menuBarConfig{}.normalized()
	if !slices.Equal(m.Items, []string{"icon"}) || m.Clicks != "split" {
		t.Fatal("initial icon and split actions")
	}
	m.Clicks = "default"
	if m.clickAction(false, false, false) != "" || m.clickAction(true, false, false) != "menu" {
		t.Fatal("classic actions")
	}
	m.Items, m.Clicks = []string{"cpu", "battery", "memory", "network", "icon", "gpu", "fan"}, "split"
	if m.clickAction(false, false, false) != "control" || m.clickAction(true, false, false) != "monitor" || m.clickAction(true, false, true) != "menu" || m.clickAction(false, true, false) != "menu" {
		t.Fatal("split actions")
	}
	if !slices.Equal(m.visibleItems(false, true), m.Items) || !slices.Equal(m.visibleItems(true, true), []string{"battery", "icon"}) || m.Seconds != 2 {
		t.Fatal("data options")
	}
	m.Clicks = "swap"
	if m.clickAction(false, false, false) != "menu" || m.clickAction(true, false, false) != "" {
		t.Fatal("swap")
	}
	m.Hidden = true
	if len(m.visibleItems(false, false)) != 0 {
		t.Fatal("hidden should stop")
	}
	data, err := exportFullConfigJSON(config{MenuBar: m})
	if err != nil {
		t.Fatal(err)
	}
	got, err := importFullConfigJSON(data, config{})
	if err != nil || !deepEqual(got.MenuBar, m) {
		t.Fatal("menu bar import", err)
	}
}

func TestMenuBarSettings(t *testing.T) {
	var saved menuBarConfig
	page := newMenuBarSettings(menuBarConfig{}, func(m menuBarConfig) { saved = m })
	enabled := ui.NewSignal(true)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { page.view(enabled) })
	}, 530, 690)
	defer tt.Close()
	click := func(name string) {
		t.Helper()
		if err := tt.Click(name); err != nil {
			t.Fatalf("%s: %v %v", name, err, tt.Texts())
		}
		tt.Frame()
	}
	click("添加电池图标")
	click("移除应用图标")
	click("添加CPU 占用")
	click("添加内存占用")
	click("添加网速")
	click("左移网速")
	click("右移电池图标")
	if path := os.Getenv("TACK_MENU_SETTINGS_PREVIEW"); path != "" {
		file, err := os.Create(path)
		if err != nil {
			t.Fatal(err)
		}
		defer file.Close()
		if err := png.Encode(file, tt.Image()); err != nil {
			t.Fatal(err)
		}
	}
	drag := func(a, b string) {
		src, ok := tt.Find(a)
		if !ok {
			t.Fatal(a)
		}
		dst, ok := tt.Find(b)
		if !ok {
			t.Fatal(b)
		}
		tt.Press(src.Center(), 0)
		tt.MoveTo(ui.Point{X: src.Center().X + 10, Y: src.Center().Y})
		tt.MoveTo(dst.Center())
		tt.Release(dst.Center())
		tt.Frame()
	}
	drag("已选CPU 占用", "已选内存占用")
	if !slices.Equal(saved.Items, []string{"battery", "network", "memory", "cpu"}) {
		t.Fatal(saved)
	}
	drag("已选CPU 占用", "已选电池图标")
	click("紧凑堆叠")
	click("5 秒")
	click("交换左右键")
	click("双面板")
	if !slices.Equal(saved.Items, []string{"cpu", "battery", "network", "memory"}) || !saved.Compact || saved.Seconds != 5 || saved.Clicks != "split" {
		t.Fatalf("%+v", saved)
	}
	click("菜单栏面板快捷键")
	tt.Key(ui.Super|ui.Alt, ui.KeyM)
	tt.Frame()
	if saved.Shortcut == "" {
		t.Fatal("shortcut not captured")
	}
	click("清除")
	click("在菜单栏显示 Tack")
	if !saved.Hidden || saved.Shortcut != "" {
		t.Fatal(saved)
	}
	click("在菜单栏显示 Tack")
	enabled.Set(false)
	tt.Frame()
	if tt.HasText("刷新间隔") {
		t.Fatal("monitor disabled")
	}
	click("恢复仅应用图标")
	if !slices.Equal(saved.Items, []string{"icon"}) {
		t.Fatal(saved)
	}
}

func TestMenuPickerKeepsPositions(t *testing.T) {
	page := newMenuBarSettings(menuBarConfig{Items: []string{"battery"}}, func(menuBarConfig) {})
	enabled := ui.NewSignal(true)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { page.view(enabled) })
	}, 530, 940)
	defer tt.Close()
	positions := func() []ui.Rect {
		var rects []ui.Rect
		for _, item := range menuItems {
			rect, ok := tt.Find("添加" + item.label)
			if !ok {
				t.Fatal("missing", item.label)
			}
			rects = append(rects, rect)
		}
		return rects
	}
	initial := positions()
	if selected, ok := tt.Find("已选电池图标"); !ok || selected.Y >= initial[0].Y {
		t.Fatal("selection should be above the picker")
	}
	tt.ClickAt(initial[1].Center())
	tt.Frame()
	if !slices.Equal(page.items.Peek(), []string{"battery"}) {
		t.Fatal("removed last item")
	}
	for _, item := range menuItems {
		if item.key == "battery" {
			continue
		}
		if err := tt.Click("添加" + item.label); err != nil {
			t.Fatal(err)
		}
		tt.Frame()
		if !slices.Equal(initial, positions()) {
			t.Fatal("picker moved after adding", item.key)
		}
	}
	if len(page.items.Peek()) != len(menuItems) || !tt.HasText("✓ 已添加") {
		t.Fatal(tt.Texts())
	}
	if err := tt.Click("添加电池图标"); err != nil {
		t.Fatal(err)
	}
	tt.Frame()
	if slices.Contains(page.items.Peek(), "battery") {
		t.Fatal("second click failed to remove battery")
	}
	if !slices.Equal(initial, positions()) {
		t.Fatal("picker moved on removal")
	}
	if err := tt.Click("添加电池图标"); err != nil {
		t.Fatal(err)
	}
	tt.Frame()
	if len(page.items.Peek()) != len(menuItems) {
		t.Fatal("could not re-add battery")
	}
}

func TestMenuBarMigration(t *testing.T) {
	for raw, want := range map[string][]string{
		`{"gesture":{},"menuBar":{"mode":"icon","slots":["cpu","memory"],"clicks":"swap"},"battery":{"menuBarStyle":"battery_percent"}}`: {"battery"},
		`{"gesture":{},"battery":{"menuBarStyle":"icon_percent"}}`:                                                                       {"icon", "percent"},
		`{"gesture":{},"menuBar":{"mode":"both","slots":["cpu","","gpu"],"network":true}}`:                                               {"icon", "cpu", "gpu", "network"},
		`{"gesture":{},"menuBar":{"mode":"network"}}`:                                                                                    {"network"},
		`{"gesture":{},"menuBar":{"items":["cpu","invalid","battery","cpu","percent"]}}`:                                                 {"cpu", "battery", "percent"},
	} {
		got, err := importFullConfigJSON([]byte(raw), config{MenuBar: menuBarConfig{Items: []string{"fan"}}})
		if err != nil || !slices.Equal(got.MenuBar.Items, want) {
			t.Errorf("%s: %+v %v", raw, got.MenuBar, err)
		}
		if slices.Equal(want, []string{"battery"}) && got.MenuBar.Clicks != "swap" {
			t.Fatal("legacy click binding was lost")
		}
	}
}

func TestMenuBarSettingsHidesBatteryItemsWithoutBattery(t *testing.T) {
	page := newMenuBarSettings(menuBarConfig{Items: []string{"battery"}}, func(menuBarConfig) {})
	page.batteryPresent.Set(false)
	enabled := ui.NewSignal(true)
	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { page.view(enabled) })
	}, 900, 720)
	defer tt.Close()
	tt.Frame()

	if _, ok := tt.Find("添加电池图标"); ok {
		t.Fatal("battery item should be hidden when no battery is present")
	}
	if _, ok := tt.Find("添加数字电量"); ok {
		t.Fatal("percent item should be hidden when no battery is present")
	}
	if _, ok := tt.Find("已选应用图标"); !ok {
		t.Fatal("expected icon fallback pill when only battery was selected without battery")
	}
}
