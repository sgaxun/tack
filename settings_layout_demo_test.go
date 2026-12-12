package main

import (
	"bytes"
	"image"
	"testing"
	"time"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
	gesturemod "tack/modules/gesture"
)

func renderLayoutDemo(scene layoutDemo, phase float32) *image.RGBA {
	tester := ui.NewTester(func() {
		ui.Box().Style(s.Width(320), s.Height(184)).Draw(func(p *ui.Painter, r ui.Rect) {
			scene.draw(p, r, phase)
		})
	}, 320, 184)
	defer tester.Close()
	return tester.Image()
}

func TestMissionDemoCloseButton(t *testing.T) {
	redPixels := func(phase float32) int {
		img := renderLayoutDemo(demoMission, phase)
		count := 0
		// Top left of the right-hand Mission Control window.
		for y := 51; y < 73; y++ {
			for x := 161; x < 183; x++ {
				r, g, b, _ := img.At(x, y).RGBA()
				if r > 48000 && g < 25000 && b < 29000 {
					count++
				}
			}
		}
		return count
	}
	hover, click, closed := redPixels(0.4), redPixels(0.62), redPixels(0.82)
	if hover < 100 || click >= hover || click < 30 || closed != 0 {
		t.Fatalf("close button red pixels on hover, press and removal: %d %d %d", hover, click, closed)
	}
}

func TestLayoutDemoHover(t *testing.T) {
	l := newWindowLayoutSettings(gesture.LayoutConfig{})
	running := ui.NewSignalFunc([]gesturemod.AppInfo(nil), deepEqual)
	tab := ui.NewSignal(0)
	badge := ui.NewBitmap(image.NewRGBA(image.Rect(0, 0, 23, 23)))
	tester := ui.NewTester(func() {
		ui.TabPanels(tab, func() {
			l.view(func() { t.Error("hover saved settings") }, func() {}, func(string, string) *ui.Bitmap { return badge }, func(string) *ui.Bitmap { return nil }, running, func() {}, func(int) {})
		}, func() { ui.Text("Other") })
	}, 480, 360)
	defer tester.Close()
	check := func(kind layoutDemo) {
		t.Helper()
		caption := demoCaptions[kind]
		if r, ok := tester.Find(caption); !ok || r.X < 227 || r.X+r.W > 480 || r.Y+r.H > 360 {
			t.Fatalf("missing %s: %v", caption, tester.Texts())
		}
	}
	check(demoIdle)
	for i, label := range []string{"顶部布局栏", "贴边分屏", "分屏留白", "程序坞最小化",
		"程序坞预览", "摇动聚焦", "调度中心增强"} {
		r, ok := tester.Find(label)
		if !ok || r.H > 24 || r.Y+r.H > 360 {
			t.Fatalf("%s bounds: %+v", label, r)
		}
		tester.MoveTo(r.Center())
		tester.Frame()
		kind := layoutDemo(i + 1)
		check(kind)
		tester.MoveTo(ui.Point{X: 200, Y: r.Center().Y})
		tester.Frame()
		first := tester.Image()
		tester.Advance(2050 * time.Millisecond)
		check(kind)
		if bytes.Equal(first.Pix, tester.Image().Pix) {
			t.Errorf("%s preview did not animate", label)
		}
	}
	tester.MoveTo(ui.Point{X: 355, Y: 80})
	tester.Frame()
	check(demoIdle)
	tester.Advance(3 * time.Second)
	tester.Frame()
	if tester.Timers() > 0 {
		t.Errorf("idle timers: %d", tester.Timers())
	}
	if err := tester.Hover("顶部布局栏"); err != nil {
		t.Fatal(err)
	}
	tester.Frame()
	tab.Set(1)
	tester.Advance(100 * time.Millisecond)
	tester.Frame()
	if tester.Timers() > 0 {
		t.Errorf("hidden timers: %d", tester.Timers())
	}
	tester.SetReduceMotion(true)
	tab.Set(0)
	tester.Frame()
	tester.Advance(200 * time.Millisecond)
	if tester.Timers() > 0 {
		t.Errorf("reduced motion timers: %d", tester.Timers())
	}
}
