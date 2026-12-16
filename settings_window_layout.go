package main

import (
	"fmt"
	"slices"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
	gesturemod "tack/modules/gesture"
)

type windowLayoutSettings struct {
	island, edges, dock, gap              *ui.Signal[bool]
	shake, dockPreview, missionControlPro *ui.Signal[bool]
	excluded                              *ui.Signal[[]gesture.ExcludedApp]
}

func newWindowLayoutSettings(cfg gesture.LayoutConfig) *windowLayoutSettings {
	l := &windowLayoutSettings{
		island:            ui.NewSignal(false),
		edges:             ui.NewSignal(false),
		dock:              ui.NewSignal(false),
		gap:               ui.NewSignal(false),
		shake:             ui.NewSignal(false),
		dockPreview:       ui.NewSignal(false),
		missionControlPro: ui.NewSignal(false),
		excluded:          ui.NewSignalFunc([]gesture.ExcludedApp(nil), deepEqual),
	}
	l.load(cfg)
	return l
}

func (l *windowLayoutSettings) load(cfg gesture.LayoutConfig) {
	cfg = cfg.Normalized()
	l.island.Set(cfg.Island)
	l.edges.Set(cfg.Edges)
	l.dock.Set(cfg.DockMinimize)
	l.gap.Set(cfg.Gap > 0)
	l.shake.Set(cfg.Shake)
	l.dockPreview.Set(cfg.DockPreview)
	l.missionControlPro.Set(cfg.MissionControlPro)
	l.excluded.Set(cfg.Excluded)
}

func (l *windowLayoutSettings) snapshot() gesture.LayoutConfig {
	gap := 0
	if l.gap.Peek() {
		gap = gesture.LayoutGap
	}
	return gesture.LayoutConfig{
		Island:            l.island.Peek(),
		Edges:             l.edges.Peek(),
		DockMinimize:      l.dock.Peek(),
		Gap:               gap,
		Shake:             l.shake.Peek(),
		DockPreview:       l.dockPreview.Peek(),
		MissionControlPro: l.missionControlPro.Peek(),
		Excluded:          slices.Clone(l.excluded.Peek()),
	}
}

func (l *windowLayoutSettings) view(save, divider func(), badge func(string, string) *ui.Bitmap,
	icon func(string) *ui.Bitmap, running *ui.Signal[[]gesturemod.AppInfo], refresh func(), navigate func(int)) {
	title := func(text string) {
		ui.Text(text).Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
	}
	hint := func(text string) {
		ui.Text(text).Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
	}
	hovered := ui.NewSignal(demoIdle)
	hover := func(kind layoutDemo) func(bool) {
		return func(inside bool) {
			if inside {
				hovered.Set(kind)
			} else if hovered.Peek() == kind {
				hovered.Set(demoIdle)
			}
		}
	}
	toggle := func(kind layoutDemo, value *ui.Signal[bool], symbol, color, label string) {
		ui.Row().Style(s.Width(s.Fill), s.Height(32), s.Padding(0, 6), s.Radius(8),
			s.Align(s.Center), s.Gap(6), s.When(func() bool { return hovered.Get() == kind },
				s.Background(s.Palette.SurfaceHover))).OnHover(hover(kind)).Children(func() {
			if bmp := badge(symbol, color); bmp != nil {
				ui.Image(bmp).Style(s.Width(23), s.Height(23), s.NoShrink(true))
			}
			ui.Text(label).Style(s.Grow(1), s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text), s.MaxLines(1))
			ui.Switch(value, "").Label(label).OnChange(save)
		})
	}

	ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0)).Children(func() {
		ui.Column().Style(s.Width(s.Fill), s.Gap(10), s.Padding(0, 0, 12, 0)).Children(func() {
			settingsCardRaw(func() {
				ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(14)).Children(func() {
					ui.Column().Style(s.Width(222), s.NoShrink(true)).Children(func() {
						toggle(demoIsland, l.island, "rectangle.split.3x1.fill", "#6366F1", "顶部布局栏")
						divider()
						toggle(demoEdges, l.edges, "rectangle.split.2x2.fill", "#0EA5E9", "贴边分屏")
						divider()
						toggle(demoGap, l.gap, "rectangle.split.2x1.fill", "#0EA5E9", "分屏留白")
						divider()
						toggle(demoDock, l.dock, "dock.rectangle", "#14B8A6", "程序坞最小化")
						divider()
						toggle(demoDockPreview, l.dockPreview, "macwindow.on.rectangle", "#0D9488", "程序坞预览")
						divider()
						toggle(demoShake, l.shake, "arrow.left.and.right", "#F59E0B", "摇动聚焦")
						divider()
						toggle(demoMission, l.missionControlPro, "rectangle.3.group.fill", "#8B5CF6", "调度中心增强")
					})
					ui.Box().Style(s.Width(1), s.Height(266), s.Background(s.Palette.Border))
					layoutDemoView(hovered)
				})
			})
			settingsCard("绑定窗口动作", func() {
				hint("在以下页面选择「系统动作」，即可绑定布局、恢复或移到上一个 / 下一个显示器。")
				ui.Row().Style(s.Width(s.Fill), s.Wrap(true), s.Align(s.Center), s.Gap(8)).Children(func() {
					ui.Button("右键手势").OnClick(func() { navigate(2) })
					ui.Button("鼠标与滚轮").OnClick(func() { navigate(3) })
					ui.Button("键盘 · 长按组合键").OnClick(func() { navigate(1) })
				})
			})
			settingsCardRaw(func() {
				showApps := ui.NewSignal(false)
				ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8)).Children(func() {
					ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(3)).Children(func() {
						title("排除应用")
						hint("仅用于窗口布局，与右键手势和键盘的排除列表相互独立。")
					})
					ui.Show(func() bool { return !showApps.Get() }, func() {
						ui.Button("添加应用").OnClick(func() {
							refresh()
							showApps.Set(true)
						})
					})
					ui.Show(showApps, func() {
						ui.Button("刷新").OnClick(refresh)
						ui.Button("完成").OnClick(func() { showApps.Set(false) })
					})
				})
				l.appList(showApps, running, icon, save)
			})
		})
	})
}

func (l *windowLayoutSettings) appList(showApps *ui.Signal[bool], running *ui.Signal[[]gesturemod.AppInfo],
	icon func(string) *ui.Bitmap, save func()) {
	// Put excluded apps first, including those that are no longer running.
	rows := func() []gesture.ExcludedApp {
		apps := slices.Clone(l.excluded.Get())
		if showApps.Get() {
			for _, app := range running.Get() {
				apps = append(apps, gesture.ExcludedApp{BundleID: app.BundleID, Name: app.Name})
			}
			apps = gesture.UniqueLayoutApps(apps)
		}
		return apps
	}
	ui.Text(func() string {
		count := len(l.excluded.Get())
		if showApps.Get() {
			return fmt.Sprintf("已排除 %d 个应用 · 从正在运行的应用中添加", count)
		}
		if count == 0 {
			return "暂未排除任何应用"
		}
		return fmt.Sprintf("已排除 %d 个应用", count)
	}).Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
	ui.For(rows, func(app gesture.ExcludedApp) string { return app.BundleID }, func(app gesture.ExcludedApp) {
		match := func(item gesture.ExcludedApp) bool { return item.BundleID == app.BundleID }
		ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8)).Children(func() {
			if bmp := icon(app.BundleID); bmp != nil {
				ui.Image(bmp).Style(s.Width(22), s.Height(22), s.NoShrink(true))
			}
			ui.Column().Style(s.Width(0), s.Grow(1)).Children(func() {
				ui.Text(layoutAppDisplayName(app)).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text), s.MaxLines(1))
			})
			ui.Dynamic(func() {
				if slices.ContainsFunc(l.excluded.Get(), match) {
					ui.Button("移除").OnClick(func() {
						l.excluded.Set(slices.DeleteFunc(slices.Clone(l.excluded.Peek()), match))
						save()
					})
				} else {
					ui.Button("添加").OnClick(func() {
						l.excluded.Set(append(slices.Clone(l.excluded.Peek()), app))
						save()
					})
				}
			})
		})
	})
}

func layoutAppDisplayName(app gesture.ExcludedApp) string {
	if name := strings.TrimSpace(app.Name); name != "" {
		return name
	}
	id := strings.TrimSpace(app.BundleID)
	if i := strings.LastIndexByte(id, '.'); i >= 0 && i+1 < len(id) {
		return id[i+1:]
	}
	if id != "" {
		return id
	}
	return "未知应用"
}
