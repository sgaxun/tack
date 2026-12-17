package main

import (
	"fmt"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
)

func shortcutsOverviewCard(a *app, tabSig *ui.Signal[int]) {
	refreshSig := ui.NewSignal(0)
	ui.Watch(tabSig.Get, func(tab, _ int) {
		if tab == 8 {
			refreshSig.Set(refreshSig.Peek() + 1)
		}
	})

	settingsCardRaw(func() {
		ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(8)).Children(func() {
			ui.Column().Style(s.Gap(2), s.Width(0), s.Grow(1)).Children(func() {
				ui.Text("全局快捷键总览").Style(s.FontSize(13), s.FontWeight(s.Semibold))
				ui.Text("汇总已启用的跨模块全局快捷键并自动检测冲突").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
			})
			ui.Button("刷新").OnClick(func() {
				refreshSig.Set(refreshSig.Peek() + 1)
			})
		})

		ui.Dynamic(func() {
			_ = refreshSig.Get()
			entries := collectAllShortcuts(a.state().cfg)
			conflicts := detectShortcutConflicts(entries)

			if len(conflicts) > 0 {
				settingsWarningBanner(fmt.Sprintf("检测到 %d 组全局快捷键冲突，建议前往对应页面修改以避免抢占", len(conflicts)), nil)
			}

			if len(entries) == 0 {
				ui.Text("暂未设置任何全局快捷键").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.Padding(4, 0))
				return
			}

			ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
				for _, entry := range entries {
					e := entry
					k := normalizeShortcutKey(e.Accelerator)
					isConflict := len(conflicts[k]) > 1
					ui.Row().Style(
						s.Width(s.Fill),
						s.Align(s.Center),
						s.Justify(s.SpaceBetween),
						s.Padding(6, 10),
						s.Radius(8),
						s.Background(settingsFlatRowBg),
						s.Gap(8),
					).Children(func() {
						ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(1)).Children(func() {
							ui.Text(e.Module+" · "+e.Label).Style(s.FontSize(12), s.FontWeight(s.Medium), s.MaxLines(1))
							if isConflict {
								ui.Text("与其它全局快捷键冲突").Style(s.FontSize(10.5), s.TextColor(s.Palette.Warning))
							}
						})
						ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
							keyColor := s.Palette.Accent
							if isConflict {
								keyColor = s.Palette.Warning
							}
							ui.Text(gesture.FormatShortcut(e.Accelerator)).Style(s.FontSize(12), s.FontWeight(s.Semibold), settingsMonoFont(), s.TextColor(keyColor))
							if e.TabIndex != 8 {
								ui.Button("前往").OnClick(func() {
									tabSig.Set(e.TabIndex)
								})
							}
						})
					})
				}
			})
		})
	})
}
