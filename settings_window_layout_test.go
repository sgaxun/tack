package main

import (
	"reflect"
	"testing"

	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
	gesturemod "tack/modules/gesture"
)

func TestLayoutPageInteraction(t *testing.T) {
	l := newWindowLayoutSettings(gesture.LayoutConfig{})
	running := ui.NewSignalFunc([]gesturemod.AppInfo{{BundleID: "test.editor", Name: "Editor"}}, deepEqual)
	var saved gesture.LayoutConfig
	var tab int
	tester := ui.NewTester(func() {
		l.view(func() { saved = l.snapshot() }, func() {}, func(string, string) *ui.Bitmap { return nil },
			func(string) *ui.Bitmap { return nil }, running, func() {}, func(i int) { tab = i })
	}, 610, 780)
	defer tester.Close()
	gapRow, ok := tester.Find("分屏留白")
	if !ok {
		t.Fatal("missing spacing switch")
	}
	for _, want := range []int{8, 0} {
		tester.ClickAt(ui.Point{X: 200, Y: gapRow.Center().Y})
		tester.Frame()
		if saved.Gap != want {
			t.Fatalf("spacing switch saved %d, want %d", saved.Gap, want)
		}
	}
	toggle := func(label string) {
		t.Helper()
		r, ok := tester.Find(label)
		if !ok {
			t.Fatalf("missing %s", label)
		}
		tester.ClickAt(ui.Point{X: 200, Y: r.Center().Y})
		tester.Frame()
	}
	for _, label := range []string{"顶部布局栏", "贴边分屏", "程序坞最小化"} {
		toggle(label)
	}
	if !saved.Island || !saved.Edges || !saved.DockMinimize {
		t.Fatalf("layout switches not saved: %+v", saved)
	}
	want := saved
	for _, item := range []struct {
		label string
		field *bool
	}{
		{"程序坞预览", &want.DockPreview},
		{"摇动聚焦", &want.Shake},
		{"调度中心增强", &want.MissionControlPro},
	} {
		for _, enabled := range []bool{true, false} {
			toggle(item.label)
			*item.field = enabled
			if !reflect.DeepEqual(saved, want) {
				t.Fatalf("%s saved %+v, want %+v", item.label, saved, want)
			}
		}
	}
	click := func(label string) {
		t.Helper()
		if err := tester.Click(label); err != nil {
			t.Fatalf("click %s: %v, rendered: %v", label, err, tester.Texts())
		}
		tester.Frame()
	}
	click("添加应用")
	click("添加")
	if len(saved.Excluded) != 1 || saved.Excluded[0].BundleID != "test.editor" {
		t.Fatal("exclusion not saved")
	}
	click("完成")
	click("移除")
	click("键盘 · 长按组合键")
	if len(saved.Excluded) != 0 || tab != 1 {
		t.Fatalf("layout navigation or removal failed: %d %+v", tab, saved)
	}
}

func TestLayoutBridge(t *testing.T) {
	cfg := gesture.DefaultConfig()
	cfg.Layout = gesture.LayoutConfig{Island: true, Edges: true, DockMinimize: true, Gap: 7,
		Excluded: []gesture.ExcludedApp{{BundleID: "test.editor"}}}
	cfg.Excluded = []gesture.ExcludedApp{{BundleID: "test.other"}}
	gesture.NormalizeConfig(&cfg)
	got := (&app{}).toNativeGestureConfig(cfg)
	if !got.LayoutIsland || !got.LayoutEdges || !got.DockMinimize || got.LayoutGap != 8 ||
		!reflect.DeepEqual(got.LayoutExcluded, []string{"test.editor"}) ||
		!reflect.DeepEqual(got.ExcludedBundleIDs, []string{"test.other"}) {
		t.Fatalf("incorrect native layout config: %+v", got)
	}
}

func TestWindowLayoutSettingsSync(t *testing.T) {
	l := newWindowLayoutSettings(gesture.LayoutConfig{})
	if got := l.snapshot(); !reflect.DeepEqual(got, gesture.LayoutConfig{}) {
		t.Fatalf("unexpected defaults: %+v", got)
	}
	app := gesture.ExcludedApp{BundleID: "test.editor", Name: "Editor"}
	cfg := gesture.LayoutConfig{
		Island: true, Edges: true, DockMinimize: true, Gap: 33,
		Shake: true, DockPreview: true, MissionControlPro: true,
		Excluded: []gesture.ExcludedApp{app, {}, app},
	}
	l.load(cfg)
	cfg.Excluded[0].Name = "changed"
	got := l.snapshot()
	if !got.Island || !got.Edges || !got.DockMinimize || got.Gap != 8 ||
		!got.Shake || !got.DockPreview || !got.MissionControlPro ||
		len(got.Excluded) != 1 || got.Excluded[0] != app {
		t.Fatalf("unexpected synced layout: %+v", got)
	}
	got.Excluded[0].Name = "mutated"
	if l.snapshot().Excluded[0] != app {
		t.Fatal("snapshot shares the settings exclusion list")
	}
	l.load(gesture.LayoutConfig{Gap: -1})
	if got := l.snapshot(); !reflect.DeepEqual(got, gesture.LayoutConfig{}) {
		t.Fatalf("old layout survived reload: %+v", got)
	}
}

func TestWindowLayoutSettingsImport(t *testing.T) {
	var fallback config
	fallback.Gesture.Layout = gesture.LayoutConfig{
		Edges: true, Gap: 16, Excluded: []gesture.ExcludedApp{{BundleID: "old.app"}},
	}
	for raw, want := range map[string]gesture.LayoutConfig{
		`{"gesture":{}}`: {},
		`{"gesture":{"layout":{"island":true,"gap":7}}}`: {Island: true, Gap: 8},
	} {
		next, err := importFullConfigJSON([]byte(raw), fallback)
		if err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(next.Gesture.Layout, want) {
			t.Errorf("import %s got %+v, want %+v", raw, next.Gesture.Layout, want)
		}
	}
}
