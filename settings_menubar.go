package main

import (
	"slices"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

var clickModes = []string{"default", "swap", "split"}
var menuIntervals = []int{1, 2, 5}

type menuBarSettings struct {
	show                     *ui.Signal[bool]
	batteryPresent           *ui.Signal[bool]
	layout, interval, clicks *ui.Signal[int]
	shortcut                 *ui.Signal[string]
	items                    *ui.Signal[[]string]
	preview                  *ui.Signal[*menuPreview]
	zoom                     *ui.Signal[bool]
	save                     func(menuBarConfig)
}

func newMenuBarSettings(m menuBarConfig, save func(menuBarConfig)) *menuBarSettings {
	p := &menuBarSettings{show: ui.NewSignal(true), batteryPresent: ui.NewSignal(true), layout: ui.NewSignal(0), interval: ui.NewSignal(1), clicks: ui.NewSignal(0),
		preview: ui.NewSignal[*menuPreview](nil), zoom: ui.NewSignal(false),
		shortcut: ui.NewSignal(""), items: ui.NewSignalFunc([]string(nil), slices.Equal[[]string]), save: save}
	p.load(m)
	return p
}

func (p *menuBarSettings) load(m menuBarConfig) {
	m = m.normalized()
	p.show.Set(!m.Hidden)
	p.items.Set(m.Items)
	p.layout.Set(0)
	if m.Compact {
		p.layout.Set(1)
	}
	p.interval.Set(slices.Index(menuIntervals, m.Seconds))
	p.clicks.Set(slices.Index(clickModes, m.Clicks))
	p.shortcut.Set(m.Shortcut)
}

func (p *menuBarSettings) persist() {
	p.save(menuBarConfig{Hidden: !p.show.Peek(), Items: p.items.Peek(), Compact: p.layout.Peek() == 1,
		Seconds: menuIntervals[p.interval.Peek()], Clicks: clickModes[p.clicks.Peek()], Shortcut: p.shortcut.Peek()})
}

func (p *menuBarSettings) edit(key string, delta int) {
	items := slices.Clone(p.items.Peek())
	i := slices.Index(items, key)
	switch {
	case i < 0:
		items = append(items, key)
	case delta == 0:
		if len(items) == 1 {
			return
		}
		items = slices.Delete(items, i, i+1)
	case i+delta >= 0 && i+delta < len(items):
		items = slices.Insert(slices.Delete(items, i, i+1), i+delta, key)
	default:
		return
	}
	p.items.Set(items)
	p.persist()
}

func (p *menuBarSettings) move(source, target string) {
	items := p.items.Peek()
	from, to := slices.Index(items, source), slices.Index(items, target)
	if from >= 0 && to >= 0 && from != to {
		p.edit(source, to-from)
	}
}

func isBatteryMenuItem(key string) bool {
	return key == "battery" || key == "percent"
}

func (p *menuBarSettings) visibleSelectedItems() []string {
	items := p.items.Get()
	if p.batteryPresent.Get() {
		return items
	}
	var filtered []string
	for _, key := range items {
		if !isBatteryMenuItem(key) {
			filtered = append(filtered, key)
		}
	}
	if len(filtered) == 0 {
		return []string{"icon"}
	}
	return filtered
}

func (p *menuBarSettings) picker() {
	settingsRow("添加内容", "再次点击已添加项即可移除，至少保留一项", nil)
	ui.Row().Style(s.Width(s.Fill), s.Wrap(true), s.Gap(7), s.Align(s.Center)).Children(func() {
		for _, item := range menuItems {
			renderBtn := func() {
				added := func() bool { return slices.Contains(p.items.Get(), item.key) }
				ui.ButtonBase().Label("添加"+item.label).Checked(added).
					Disabled(func() bool { return added() && len(p.visibleSelectedItems()) == 1 }).
					Style(s.Width(116), s.Height(32), s.NoShrink(true), s.Radius(7), s.BorderWidth(1),
						s.Cursor(s.CursorPointer),
						s.BorderColor(s.Palette.BorderStrong), s.Align(s.Center), s.Justify(s.Center), s.Gap(4),
						s.Hover(s.Background(s.Palette.SurfaceHover)),
						s.When(added, s.Background(settingsAccentTint), s.BorderColor(settingsAccentBorder))).
					OnClick(func() { p.edit(item.key, 0) }).Children(func() {
					ui.Show(func() bool { return !added() }, func() {
						ui.Text("＋").Style(s.FontSize(13))
					})
					ui.Text(item.label).Style(s.FontSize(12), s.FontWeight(s.Medium))
					ui.Show(added, func() {
						ui.Text("✓ 已添加").Style(s.FontSize(10.5), s.TextColor(s.Palette.Accent))
					})
				})
			}
			if isBatteryMenuItem(item.key) {
				ui.Show(p.batteryPresent.Get, renderBtn)
			} else {
				renderBtn()
			}
		}
	})
}

func (p *menuBarSettings) editor(monitor *ui.Signal[bool]) {
	p.previewView()
	settingsHairline()
	settingsRow("已选内容", "", func() {
		ui.Button("恢复默认").Label("恢复仅应用图标").OnClick(func() {
			p.items.Set([]string{"icon"})
			p.persist()
		})
	})
	// Keep the picker stationary even when the selected items overflow.
	ui.Row().Style(s.Width(s.Fill), s.Height(38), s.Overflow(s.ScrollX), s.Gap(7), s.Align(s.Center), s.NoShrink(true)).Children(func() {
		ui.DynamicOn(func() string { return strings.Join(p.visibleSelectedItems(), ",") }, func(_ string) {
			items := p.visibleSelectedItems()
			for i, key := range items {
				name := menuTitle(key)
				ui.Row().Label("已选"+name).Drag(key).OnDrop(func(source string, _ ui.Point) {
					p.move(source, key)
				}).Style(s.NoShrink(true), s.Align(s.Center), s.Gap(1), s.Radius(8), s.Background(settingsAccentTint), s.Padding(4, 3)).Children(func() {
					action := func(text, title string, delta int, disabled bool) {
						ui.ButtonBase().Label(title+name).Tooltip(title+name).Disabled(func() bool { return disabled }).
							Style(s.Width(19), s.Height(22), s.Radius(4), s.Align(s.Center), s.Justify(s.Center), s.Hover(s.Background(s.Palette.SurfaceHover)), s.Cursor(s.CursorPointer)).
							OnClick(func() { p.edit(key, delta) }).Children(func() {
							ui.Text(text).Style(s.FontSize(15), s.TextColor(s.Palette.TextMuted))
						})
					}
					if len(items) > 1 {
						action("‹", "左移", -1, i == 0)
					}
					ui.Text(name).Style(s.FontSize(12), s.FontWeight(s.Medium), s.Padding(2, 4))
					if len(items) > 1 {
						action("›", "右移", 1, i == len(items)-1)
						action("×", "移除", 0, false)
					}
				})
			}
		})
	})
	p.picker()
	ui.DynamicOn(func() string { return strings.Join(p.items.Get(), ",") }, func(_ string) {
		items := p.items.Peek()
		if slices.ContainsFunc(items, liveItem) {
			ui.Show(func() bool { return !monitor.Get() }, func() {
				captureNote(func() string {
					return "系统监控已关闭，实时指标暂不显示。可在「通用」中开启。"
				}, s.Palette.TextMuted)
			})
			ui.Show(monitor.Get, func() {
				if slices.ContainsFunc(items, func(key string) bool { return liveItem(key) && key != "network" }) {
					settingsHairline()
					settingsRow("指标排列", "", func() {
						ui.Segmented(p.layout, "分栏", "紧凑堆叠").Label("数据排列方式").OnChange(p.persist)
					})
				}
				settingsHairline()
				settingsRow("刷新间隔", "温度和风扇至少间隔 3 秒，磁盘至少间隔 30 秒。", func() {
					ui.Segmented(p.interval, "1 秒", "2 秒", "5 秒").Label("菜单栏刷新间隔").OnChange(p.persist)
				})
			})
		}
	})
}

func (p *menuBarSettings) view(monitor *ui.Signal[bool]) {
	settingsScrollPage(nil, func() {
		settingsCard("显示", func() {
			ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
				settingsRow("在菜单栏显示 Tack", "", func() {
					ui.Switch(p.show, "").Label("在菜单栏显示 Tack").OnChange(p.persist)
				})
				ui.Show(func() bool { return !p.show.Get() }, func() {
					captureNote(func() string { return "重新打开 Tack 可进入设置，也可以使用下方的面板快捷键。" }, s.Palette.TextMuted)
				})
			})
			ui.Show(p.show.Get, func() {
				settingsHairline()
				p.editor(monitor)
			})
		})
		settingsCard("交互", func() {
			ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
				settingsRow("左右键操作", "", func() {
					ui.Segmented(p.clicks, "经典", "交换左右键", "双面板").Label("左右键操作").OnChange(p.persist)
				})
				captureNote(func() string {
					switch p.clicks.Get() {
					case 1:
						return "左键打开快捷菜单，右键打开浮窗。"
					case 2:
						if !monitor.Get() {
							return "左键打开控制中心。系统监控已关闭，右键打开快捷菜单。"
						}
						return "左键打开控制中心，右键打开系统监控。按住 ⌥ 点击打开快捷菜单。"
					}
					return "左键打开浮窗，右键打开快捷菜单。"
				}, s.Palette.TextMuted)
			})
			settingsHairline()
			ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(12), s.NoShrink(true)).Children(func() {
				ui.Text("面板快捷键").Style(s.Width(142), s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
				shortcutRecorderField(p.shortcut).Label("菜单栏面板快捷键")
			})
			ui.Watch(p.shortcut.Get, func(_, _ string) { p.persist() })
		})
	})
}

func controlCenterSectionsEditor(cfg controlCenterConfig, save func(controlCenterConfig)) {
	stateSig := ui.NewSignalFunc(cfg.normalized(), deepEqual)
	sectionTitle := func(key string) string {
		for _, sec := range controlCenterSections {
			if sec.key == key {
				return sec.label
			}
		}
		return key
	}
	settingsScrollPage(nil, func() {
		settingsCard("控制中心模块编排", func() {
			ui.Text("开关要显示的模块，或使用上下箭头调整浮窗中的排列顺序。").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
			ui.Dynamic(func() {
				cur := stateSig.Get()
				hiddenSet := map[string]bool{}
				for _, h := range cur.Hidden {
					hiddenSet[h] = true
				}
				ui.Column().Style(s.Width(s.Fill), s.Gap(6)).Children(func() {
					for i, key := range cur.Order {
						idx := i
						k := key
						visSig := ui.NewSignal(!hiddenSet[k])
						ui.Row().Style(
							s.Width(s.Fill),
							s.Align(s.Center),
							s.Justify(s.SpaceBetween),
							s.Padding(6, 10),
							s.Radius(8),
							s.Background(settingsFlatRowBg),
							s.Gap(8),
						).Children(func() {
							ui.Text(sectionTitle(k)).Style(s.Width(0), s.Grow(1), s.FontSize(12.5), s.FontWeight(s.Medium))
							ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
								ui.Button("↑").Disabled(func() bool { return idx == 0 }).OnClick(func() {
									next := stateSig.Peek()
									order := append([]string(nil), next.Order...)
									order[idx-1], order[idx] = order[idx], order[idx-1]
									next.Order = order
									next = next.normalized()
									stateSig.Set(next)
									save(next)
								})
								ui.Button("↓").Disabled(func() bool { return idx == len(cur.Order)-1 }).OnClick(func() {
									next := stateSig.Peek()
									order := append([]string(nil), next.Order...)
									order[idx+1], order[idx] = order[idx], order[idx+1]
									next.Order = order
									next = next.normalized()
									stateSig.Set(next)
									save(next)
								})
								ui.Switch(visSig, "").Label(sectionTitle(k)).OnChange(func() {
									wantShow := visSig.Peek()
									next := stateSig.Peek()
									var newHidden []string
									for _, h := range next.Hidden {
										if h != k {
											newHidden = append(newHidden, h)
										}
									}
									if !wantShow {
										newHidden = append(newHidden, k)
									}
									next.Hidden = newHidden
									next = next.normalized()
									stateSig.Set(next)
									save(next)
								})
							})
						})
					}
				})
			})
		})
	})
}
