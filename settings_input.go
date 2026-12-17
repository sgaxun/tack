package main

import (
	"fmt"
	"os/exec"
	"slices"
	"strings"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/tis"
	gesturemod "tack/modules/gesture"
)

var (
	inputModes       = []string{tis.ModeOff, tis.ModeLock, tis.ModePerApp}
	inputHUDTriggers = []string{tis.HUDTriggerApp, tis.HUDTriggerAll}
	inputHUDPos      = []string{tis.HUDPosCursor, tis.HUDPosBottom}
)

type inputSettingsActions struct {
	setMode          func(string)
	setFallback      func(string)
	setRemember      func(bool)
	setDefaultSource func(string)
	setRule          func(tis.AppRule)
	removeRule       func(string)
	setHUD           func(tis.HUDConfig)
	previewHUD       func()
	reload           func()
}

type inputSourceOption struct {
	id    string
	label string
}

type inputSettings struct {
	mode          *ui.Signal[string]
	modeIdx       *ui.Signal[int]
	fallback      *ui.Signal[string]
	remember      *ui.Signal[bool]
	rules         *ui.Signal[[]tis.AppRule]
	lockedID      *ui.Signal[string]
	currentID     *ui.Signal[string]
	sources       *ui.Signal[[]tis.Source]
	hudEnabled    *ui.Signal[bool]
	hudTriggerIdx *ui.Signal[int]
	hudPosIdx     *ui.Signal[int]
	pickerOpen    *ui.Signal[bool]

	sourceOpts   *ui.Memo[[]inputSourceOption]
	sourceLabels *ui.Memo[[]string]
	actions      inputSettingsActions
}

func newInputSettings(cfg tis.Config, lockedID, currentID string, sources []tis.Source, actions inputSettingsActions) *inputSettings {
	p := &inputSettings{
		mode:          ui.NewSignal(tis.ModeOff),
		modeIdx:       ui.NewSignal(0),
		fallback:      ui.NewSignal(tis.FallbackDefault),
		remember:      ui.NewSignal(true),
		rules:         ui.NewSignalFunc([]tis.AppRule(nil), deepEqual),
		lockedID:      ui.NewSignal(""),
		currentID:     ui.NewSignal(""),
		sources:       ui.NewSignalFunc([]tis.Source(nil), deepEqual),
		hudEnabled:    ui.NewSignal(false),
		hudTriggerIdx: ui.NewSignal(1),
		hudPosIdx:     ui.NewSignal(0),
		pickerOpen:    ui.NewSignal(false),
		actions:       actions,
	}
	p.sourceOpts = ui.NewMemoFunc(func() []inputSourceOption {
		return buildInputSourceOptions(p.sources.Get())
	}, deepEqual)
	p.sourceLabels = ui.NewMemoFunc(func() []string {
		opts := p.sourceOpts.Get()
		labels := make([]string, len(opts))
		for i, o := range opts {
			labels[i] = o.label
		}
		return labels
	}, slices.Equal[[]string])
	p.sync(cfg, lockedID, currentID, sources)
	return p
}

func (p *inputSettings) sync(cfg tis.Config, lockedID, currentID string, sources []tis.Source) {
	cfg = cfg.Normalize(cfg.Mode == tis.ModeLock)
	p.mode.Set(cfg.Mode)
	if cfg.Mode != tis.ModePerApp {
		p.pickerOpen.Set(false)
	}
	if idx := slices.Index(inputModes, cfg.Mode); idx >= 0 {
		p.modeIdx.Set(idx)
	} else {
		p.modeIdx.Set(0)
	}
	p.fallback.Set(cfg.Fallback)
	p.remember.Set(cfg.RememberEnabled())
	p.rules.Set(slices.Clone(cfg.Rules))
	p.lockedID.Set(lockedID)
	p.currentID.Set(currentID)
	p.sources.Set(slices.Clone(sources))
	p.hudEnabled.Set(cfg.HUD.Enabled)
	if idx := slices.Index(inputHUDTriggers, cfg.HUD.Trigger); idx >= 0 {
		p.hudTriggerIdx.Set(idx)
	} else {
		p.hudTriggerIdx.Set(1)
	}
	if idx := slices.Index(inputHUDPos, cfg.HUD.Position); idx >= 0 {
		p.hudPosIdx.Set(idx)
	} else {
		p.hudPosIdx.Set(0)
	}
}

func (p *inputSettings) persistHUD() {
	if p.actions.setHUD == nil {
		return
	}
	trigger := tis.HUDTriggerAll
	if idx := p.hudTriggerIdx.Peek(); idx >= 0 && idx < len(inputHUDTriggers) {
		trigger = inputHUDTriggers[idx]
	}
	pos := tis.HUDPosCursor
	if idx := p.hudPosIdx.Peek(); idx >= 0 && idx < len(inputHUDPos) {
		pos = inputHUDPos[idx]
	}
	p.actions.setHUD(tis.HUDConfig{
		Enabled:  p.hudEnabled.Peek(),
		Trigger:  trigger,
		Position: pos,
	})
}

func (p *inputSettings) defaultRuleSourceID() string {
	if id := strings.TrimSpace(p.lockedID.Peek()); id != "" {
		return id
	}
	if srcs := p.sources.Peek(); len(srcs) > 0 {
		return srcs[0].ID
	}
	return ""
}

func (p *inputSettings) labelForSource(id string) string {
	for _, o := range p.sourceOpts.Peek() {
		if o.id == id {
			return o.label
		}
	}
	if short := inputShortID(id); short != "" {
		return short
	}
	return "未选择"
}

func (p *inputSettings) idForLabel(label string) string {
	for _, o := range p.sourceOpts.Peek() {
		if o.label == label {
			return o.id
		}
	}
	return ""
}

func buildInputSourceOptions(sources []tis.Source) []inputSourceOption {
	counts := make(map[string]int, len(sources))
	out := make([]inputSourceOption, 0, len(sources))
	for _, src := range sources {
		if strings.TrimSpace(src.ID) == "" {
			continue
		}
		base := inputDisplayName(src.Name, src.ID)
		counts[base]++
		label := base
		if counts[base] > 1 {
			label = fmt.Sprintf("%s (%d)", base, counts[base])
		}
		out = append(out, inputSourceOption{id: src.ID, label: label})
	}
	return out
}

func inputShortID(id string) string {
	id = strings.TrimSpace(id)
	if id == "" {
		return ""
	}
	if i := strings.LastIndexByte(id, '.'); i >= 0 && i+1 < len(id) {
		return id[i+1:]
	}
	return id
}

func inputDisplayName(name, id string) string {
	if trimmed := strings.TrimSpace(name); trimmed != "" {
		return trimmed
	}
	if short := inputShortID(id); short != "" {
		return short
	}
	return "未知"
}

func (p *inputSettings) view(
	runningSig *ui.Signal[[]gesturemod.AppInfo],
	refreshRunning func(),
	getAppIcon func(string) *ui.Bitmap,
	getSymbolBadge func(string, string) *ui.Bitmap,
) {
	settingsScrollPage(func() {
		settingsPageHeader("输入法", "统一管理全局锁定与分应用自动切换", nil)
	}, func() {
		p.modeCard(getSymbolBadge)
		ui.Show(func() bool { return p.mode.Get() == tis.ModePerApp }, func() {
			p.rulesCard(runningSig, refreshRunning, getAppIcon)
		})
		p.hudCard()
	})
}

func (p *inputSettings) modeCard(getSymbolBadge func(string, string) *ui.Bitmap) {
	settingsCardRaw(func() {
		// Row 1: Mode selector
		ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
			ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
				ui.Text("输入法模式").Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
				ui.Text(func() string {
					cur := p.currentID.Get()
					curName := ""
					for _, src := range p.sources.Get() {
						if src.ID == cur && strings.TrimSpace(src.Name) != "" {
							curName = strings.TrimSpace(src.Name)
							break
						}
					}
					if curName == "" {
						curName = inputDisplayName("", cur)
					}
					return "当前系统输入法：" + curName
				}).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.MaxLines(1))
			})
			ui.Segmented(p.modeIdx, "关闭", "全局锁定", "分应用规则").Label("输入法模式").Style(s.NoShrink(true)).OnChange(func() {
				idx := p.modeIdx.Peek()
				if idx < 0 || idx >= len(inputModes) {
					return
				}
				next := inputModes[idx]
				p.mode.Set(next)
				if p.actions.setMode != nil {
					p.actions.setMode(next)
				}
			})
		})

		settingsHairline()

		// Row 2: Locked / default input source header + source pills
		ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
			ui.Text(func() string {
				if p.mode.Get() == tis.ModeLock {
					return "锁定输入法"
				}
				return "默认输入法"
			}).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
			ui.Button("刷新").OnClick(func() {
				if p.actions.reload != nil {
					p.actions.reload()
				}
			})
		})

		ui.Row().Style(
			s.Width(s.Fill),
			s.Wrap(true),
			s.Align(s.Center),
			s.Gap(8),
			s.When(func() bool { return p.mode.Get() == tis.ModeOff }, s.Opacity(settingsDisabledOpacity)),
		).Children(func() {
			ui.Show(func() bool { return p.mode.Get() == tis.ModePerApp }, func() {
				isKeep := func() bool { return p.fallback.Get() == tis.FallbackKeep }
				ui.Row().Style(
					s.Padding(6, 12),
					s.Radius(7),
					s.Background(s.Palette.Background),
					s.BorderWidth(1),
					s.BorderColor(s.Palette.Border),
					s.Align(s.Center),
					s.Gap(5),
					s.Cursor(s.CursorPointer),
					s.Hover(s.Background(s.Palette.SurfaceHover)),
					s.When(isKeep,
						s.Background(settingsAccentTint),
						s.BorderColor(s.Palette.Accent),
					),
				).OnClick(func() {
					p.fallback.Set(tis.FallbackKeep)
					if p.actions.setFallback != nil {
						p.actions.setFallback(tis.FallbackKeep)
					}
				}).Children(func() {
					ui.Show(isKeep, func() {
						ui.Text("✓").Style(s.FontSize(11.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Accent), s.NoShrink(true))
					})
					ui.Text("不切换").Style(
						s.FontSize(12.5),
						s.FontWeight(s.Medium),
						s.MaxLines(1),
						s.When(isKeep,
							s.FontWeight(s.Semibold),
							s.TextColor(s.Palette.Accent),
						),
					)
				})
			})

			ui.For(p.sources, func(src tis.Source) string { return src.ID }, func(src tis.Source) {
				sid := src.ID
				sname := inputDisplayName(src.Name, sid)
				isSelected := func() bool {
					return p.lockedID.Get() == sid && (p.mode.Get() != tis.ModePerApp || p.fallback.Get() != tis.FallbackKeep)
				}
				ui.Row().Style(
					s.Padding(0),
					s.Radius(7),
					s.Background(s.Palette.Background),
					s.BorderWidth(1),
					s.BorderColor(s.Palette.Border),
					s.Align(s.Center),
					s.When(isSelected,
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
						p.lockedID.Set(sid)
						if p.mode.Peek() == tis.ModePerApp {
							p.fallback.Set(tis.FallbackDefault)
						}
						if p.actions.setDefaultSource != nil {
							p.actions.setDefaultSource(sid)
						}
					}).Children(func() {
						ui.Show(isSelected, func() {
							ui.Text("✓").Style(s.FontSize(11.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Accent), s.NoShrink(true))
						})
						ui.Text(sname).Style(
							s.FontSize(12.5),
							s.FontWeight(s.Medium),
							s.MaxLines(1),
							s.When(isSelected,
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
						go openInputSourceSettings(sid)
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

		// Row 3: Remember last input source for unconfigured apps (per-app mode only)
		ui.Show(func() bool { return p.mode.Get() == tis.ModePerApp }, func() {
			settingsHairline()
			settingsRow("记住未配置应用上次使用的输入法", "首次切入使用默认输入法，手动切换后自动记忆", func() {
				ui.Switch(p.remember, "").Label("记住未配置应用上次使用的输入法").OnChange(func() {
					if p.actions.setRemember != nil {
						p.actions.setRemember(p.remember.Peek())
					}
				})
			})
		})
	})
}

func (p *inputSettings) rulesCard(
	runningSig *ui.Signal[[]gesturemod.AppInfo],
	refreshRunning func(),
	getAppIcon func(string) *ui.Bitmap,
) {
	settingsCardRaw(func() {
		ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(10)).Children(func() {
			ui.Text("分应用规则").Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
			addBtn := ui.Button("+ 添加应用").OnClick(func() {
				if refreshRunning != nil {
					refreshRunning()
				}
				p.pickerOpen.Set(!p.pickerOpen.Peek())
			})
			ui.Popover(addBtn, p.pickerOpen, func(panel ui.Element) {
				panel.Style(s.Width(280), s.Padding(12), s.Gap(8), s.Radius(10))
				ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween)).Children(func() {
					ui.Text("选择正在运行的应用").Style(s.FontSize(12.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
					ui.Button("刷新").OnClick(func() {
						if refreshRunning != nil {
							refreshRunning()
						}
					})
				})
				settingsHairline()
				validRunning := func() []gesturemod.AppInfo {
					var list []gesturemod.AppInfo
					seen := make(map[string]bool)
					for _, appInfo := range runningSig.Get() {
						bid := strings.TrimSpace(appInfo.BundleID)
						if bid == "" || seen[bid] {
							continue
						}
						seen[bid] = true
						list = append(list, appInfo)
					}
					return list
				}
				ui.Show(func() bool { return len(validRunning()) == 0 }, func() {
					ui.Text("暂无正在运行的应用").Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.Padding(8, 2))
				})
				ui.Show(func() bool { return len(validRunning()) > 0 }, func() {
					ui.ScrollView().Style(s.Width(s.Fill), s.MaxHeight(220)).Children(func() {
						ui.Column().Style(s.Width(s.Fill), s.Gap(2)).Children(func() {
							ui.For(validRunning, func(appInfo gesturemod.AppInfo) string { return appInfo.BundleID }, func(appInfo gesturemod.AppInfo) {
								bid := strings.TrimSpace(appInfo.BundleID)
								name := inputDisplayName(appInfo.Name, bid)
								hasRule := func() bool {
									return slices.ContainsFunc(p.rules.Get(), func(r tis.AppRule) bool { return r.BundleID == bid })
								}
								ui.Row().Style(
									s.Width(s.Fill),
									s.Align(s.Center),
									s.Gap(8),
									s.Padding(5, 6),
									s.Radius(6),
									s.Cursor(s.CursorPointer),
									s.Hover(s.Background(s.Palette.SurfaceHover)),
									s.When(hasRule, s.Opacity(settingsDisabledOpacity)),
								).OnClick(func() {
									if slices.ContainsFunc(p.rules.Peek(), func(r tis.AppRule) bool { return r.BundleID == bid }) {
										return
									}
									sourceID := p.defaultRuleSourceID()
									if sourceID == "" {
										return
									}
									if p.actions.setRule != nil {
										p.actions.setRule(tis.AppRule{
											BundleID: bid,
											Name:     name,
											SourceID: sourceID,
										})
									}
									p.pickerOpen.Set(false)
								}).Children(func() {
									if getAppIcon != nil {
										if bmp := getAppIcon(bid); bmp != nil {
											ui.Image(bmp).Style(s.Width(18), s.Height(18), s.NoShrink(true), s.Radius(4))
										}
									}
									ui.Text(name).Style(s.Width(0), s.Grow(1), s.FontSize(12.5), s.MaxLines(1), s.TextColor(s.Palette.Text))
									ui.Show(hasRule, func() {
										ui.Text("已添加").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.NoShrink(true))
									})
								})
							})
						})
					})
				})
			})
		})

		settingsHairline()

		ui.Show(func() bool { return len(p.rules.Get()) == 0 }, func() {
			ui.Text("暂无分应用规则，点击右上角「添加应用」新增").Style(
				s.FontSize(12),
				s.TextColor(s.Palette.TextMuted),
				s.Padding(4, 0),
			)
		})

		ui.Show(func() bool { return len(p.rules.Get()) > 0 }, func() {
			ui.Column().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
				ui.For(p.rules, func(r tis.AppRule) string { return r.BundleID }, func(r tis.AppRule) {
					bid := r.BundleID
					appName := inputDisplayName(r.Name, bid)
					sourceID := r.SourceID
					selectedLabel := ui.NewSignal(p.labelForSource(sourceID))
					ui.Effect(func() {
						_ = p.sourceOpts.Get()
						selectedLabel.Set(p.labelForSource(sourceID))
					})

					ui.Show(func() bool {
						rs := p.rules.Get()
						return len(rs) > 0 && rs[0].BundleID != bid
					}, func() {
						settingsHairline()
					})

					ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Gap(10), s.Padding(2, 0)).Children(func() {
						if getAppIcon != nil {
							if bmp := getAppIcon(bid); bmp != nil {
								ui.Image(bmp).Style(s.Width(20), s.Height(20), s.NoShrink(true), s.Radius(4))
							}
						}
						ui.Text(appName).Style(
							s.Width(0),
							s.Grow(1),
							s.FontSize(12.5),
							s.FontWeight(s.Medium),
							s.TextColor(s.Palette.Text),
							s.MaxLines(1),
						)
						ui.Select(selectedLabel, p.sourceLabels).
							Label(appName+" 输入法").
							Style(s.NoShrink(true), s.MinWidth(104), s.MaxWidth(180)).
							OnChange(func() {
								nextID := p.idForLabel(selectedLabel.Peek())
								if nextID == "" || nextID == sourceID {
									return
								}
								if p.actions.setRule != nil {
									p.actions.setRule(tis.AppRule{
										BundleID: bid,
										Name:     appName,
										SourceID: nextID,
									})
								}
							})
						ui.Row().Style(
							s.Padding(4, 7),
							s.Radius(5),
							s.Align(s.Center),
							s.Justify(s.Center),
							s.NoShrink(true),
							s.Cursor(s.CursorPointer),
							s.Hover(s.Background(s.Palette.SurfaceHover)),
						).Label("移除 " + appName + " 规则").OnClick(func() {
							if p.actions.removeRule != nil {
								p.actions.removeRule(bid)
							}
						}).Children(func() {
							ui.Text("×").Style(s.FontSize(14), s.TextColor(s.Palette.TextMuted))
						})
					})
				})
			})
		})

		settingsHairline()
		ui.Text("建议在「系统设置 → 键盘」中关闭「自动切换到文稿的输入法」").Style(
			s.FontSize(11),
			s.TextColor(s.Palette.TextMuted),
		)
	})
}

func (p *inputSettings) hudCard() {
	settingsCardRaw(func() {
		ui.Row().Style(s.Width(s.Fill), s.NoShrink(true), s.Align(s.Center), s.Justify(s.SpaceBetween), s.Gap(12)).Children(func() {
			ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
				ui.Text("切换轻提示（HUD）").Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
				ui.Text("短暂显示当前输入法标签，不抢占焦点").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
			})
			ui.Row().Style(s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(func() {
				ui.Button("预览").OnClick(func() {
					if p.actions.previewHUD != nil {
						p.actions.previewHUD()
					}
				})
				ui.Switch(p.hudEnabled, "").Label("切换轻提示（HUD）").OnChange(p.persistHUD)
			})
		})

		settingsHairline()

		ui.Column().Style(
			s.Width(s.Fill),
			s.Gap(10),
			s.When(func() bool { return !p.hudEnabled.Get() }, s.Opacity(settingsDisabledOpacity)),
		).Children(func() {
			settingsRow("触发时机", "", func() {
				ui.Segmented(p.hudTriggerIdx, "仅切换应用", "每次变化").Label("触发时机").Style(s.NoShrink(true)).OnChange(p.persistHUD)
			})
			settingsRow("显示位置", "", func() {
				ui.Segmented(p.hudPosIdx, "光标旁", "屏幕底部").Label("显示位置").Style(s.NoShrink(true)).OnChange(p.persistHUD)
			})
		})
	})
}

func openInputSourceSettings(sourceID string) {
	appPath := tis.FindSettingsApp(sourceID)
	if appPath != "" {
		_ = exec.Command("open", "-a", appPath).Run()
		return
	}
	_ = exec.Command("open", "x-apple.systempreferences:com.apple.Keyboard-Settings.extension").Run()
}
