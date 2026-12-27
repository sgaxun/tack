package main

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/texthistory"
	"tack/internal/translate"
)

func textHistoryPath() string {
	return filepath.Join(filepath.Dir(configPath()), "text_history.json")
}

func formatTextHistoryTime(ts int64, layout string) string {
	if ts <= 0 {
		return ""
	}
	// Support both Unix seconds and Unix milliseconds.
	if ts > 1_000_000_000_000 {
		return time.UnixMilli(ts).Format(layout)
	}
	return time.Unix(ts, 0).Format(layout)
}

func textHistoryKindLabel(kind string) string {
	switch kind {
	case "translate":
		return "翻译"
	case "ocr_translate":
		return "识别+翻译"
	default:
		return "OCR"
	}
}

func (a *app) renderTextHistoryTab() func() {
	a.mu.Lock()
	initialSubTab := a.pendingTextHistorySubTab
	a.mu.Unlock()
	subTabSig := ui.NewSignal(initialSubTab) // 0: 识别与快捷键, 1: 翻译服务, 2: 历史记录
	a.mu.Lock()
	a.settingsTextHistorySubTab = subTabSig
	a.mu.Unlock()
	historyFilterSig := ui.NewSignal(0) // 0: 全部, 1: 已收藏
	initialEntries, _ := texthistory.Load(textHistoryPath())
	if initialEntries == nil {
		initialEntries = []texthistory.Entry{}
	}
	entriesSig := ui.NewSignalFunc(initialEntries, deepEqual)
	querySig := ui.NewSignal("")
	selectedIDSig := ui.NewSignal("")
	showRawSig := ui.NewSignal(false)
	copiedKeySig := ui.NewSignal("")
	var copySeq atomic.Uint64

	initCfg := a.state().cfg
	initCfg.normalizeTranslate()
	ocrShortcutSig := ui.NewSignal(initCfg.Capture.OCRShortcut)
	selTranslateShortcutSig := ui.NewSignal(initCfg.TranslateSelectionShortcut)
	shotTranslateShortcutSig := ui.NewSignal(initCfg.TranslateScreenshotShortcut)
	inputTranslateShortcutSig := ui.NewSignal(initCfg.TranslateInputShortcut)
	defaultTargetSig := ui.NewSignal(initCfg.TranslateDefaultTarget)
	secondaryTargetSig := ui.NewSignal(initCfg.TranslateSecondaryTarget)

	initServices := make([]translate.ServiceConfig, len(initCfg.TranslateServices))
	copy(initServices, initCfg.TranslateServices)
	servicesSig := ui.NewSignalFunc(initServices, deepEqual)
	selectedServiceIDSig := ui.NewSignal("")
	if len(initServices) > 0 {
		selectedServiceIDSig.Set(initServices[0].ID)
	}
	var customSeq atomic.Int64

	updateWin := func(fn func()) {
		a.mu.Lock()
		w := a.settingsWin
		a.mu.Unlock()
		if w != nil {
			w.Update(fn)
		}
	}

	reloadEntries := func() {
		path := textHistoryPath()
		go func() {
			entries, err := texthistory.Load(path)
			if err != nil {
				return
			}
			updateWin(func() {
				entriesSig.Set(entries)
			})
		}()
	}

	a.mu.Lock()
	a.settingsTextHistorySync = func() {
		reloadEntries()
	}
	a.mu.Unlock()

	copyWithFeedback := func(key, text string) {
		mygo.Clipboard.WriteText(text)
		seq := copySeq.Add(1)
		copiedKeySig.Set(key)
		time.AfterFunc(1500*time.Millisecond, func() {
			if copySeq.Load() == seq {
				updateWin(func() {
					if copySeq.Load() == seq {
						copiedKeySig.Set("")
					}
				})
			}
		})
	}

	renderHistory := func() {
		filteredMemo := ui.NewMemoFunc(func() []texthistory.Entry {
			return texthistory.Filter(entriesSig.Get(), querySig.Get(), historyFilterSig.Get() == 1)
		}, deepEqual)

		ui.Row().Style(
			s.Width(s.Fill),
			s.Height(0),
			s.Grow(1),
			s.MinHeight(0),
			s.Gap(0),
		).Children(func() {
			// Left master list pane (244px fixed + 1px vertical hairline)
			ui.Column().Style(
				s.Width(244),
				s.NoShrink(true),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Padding(0, 10, 0, 0),
				s.Gap(8),
			).Children(func() {
				ui.Row().Style(
					s.Width(s.Fill),
					s.NoShrink(true),
					s.Align(s.Center),
					s.Justify(s.SpaceBetween),
				).Children(func() {
					ui.Text(func() string {
						return fmt.Sprintf("%d 项", len(filteredMemo.Get()))
					}).Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))

					ui.Show(func() bool {
						return historyFilterSig.Get() == 0 && len(filteredMemo.Get()) > 0
					}, func() {
						ui.Button("清空").Label("清空非收藏历史").OnClick(func() {
							path := textHistoryPath()
							go func() {
								next, err := texthistory.Clear(path, true)
								if err != nil {
									return
								}
								updateWin(func() {
									entriesSig.Set(next)
								})
							}()
						})
					})
				})

				ui.Segmented(historyFilterSig, "全部", "已收藏").
					FillEqually().
					Label("历史记录筛选").
					Style(s.Width(s.Fill), s.NoShrink(true))

				ui.TextInput(querySig).
					Placeholder("搜索识别文本或译文…").
					Label("搜索历史记录").
					Style(s.Width(s.Fill), s.NoShrink(true))

				ui.ScrollView().Style(
					s.Width(s.Fill),
					s.Height(0),
					s.Grow(1),
					s.MinHeight(0),
				).Children(func() {
					ui.DynamicOn(func() string {
						items := filteredMemo.Get()
						var b strings.Builder
						for _, it := range items {
							b.WriteString(it.ID)
							if it.Starred {
								b.WriteByte('*')
							}
							b.WriteByte('|')
						}
						return b.String()
					}, func(_ string) {
						items := filteredMemo.Peek()
						if len(items) == 0 {
							return
						}
						// Ensure a valid selection when list changes.
						curID := selectedIDSig.Peek()
						found := false
						for _, it := range items {
							if it.ID == curID {
								found = true
								break
							}
						}
						if !found {
							selectedIDSig.Set(items[0].ID)
							showRawSig.Set(false)
						}

						ui.Column().Style(s.Width(s.Fill), s.Gap(3)).Children(func() {
							for _, item := range items {
								entry := item
								preview := strings.TrimSpace(entry.SourceText)
								if preview == "" {
									preview = strings.TrimSpace(entry.RawText)
								}
								if preview == "" {
									preview = "（空文本）"
								}
								preview = strings.ReplaceAll(preview, "\n", " ")

								ui.Column().Style(
									s.Width(s.Fill),
									s.NoShrink(true),
									s.Padding(8, 10),
									s.Radius(8),
									s.Gap(5),
									s.Cursor(s.CursorPointer),
									s.Hover(s.Background(s.Palette.SurfaceHover)),
									s.When(func() bool { return selectedIDSig.Get() == entry.ID },
										s.Background(settingsAccentTint),
									),
								).OnClick(func() {
									if selectedIDSig.Peek() != entry.ID {
										selectedIDSig.Set(entry.ID)
										showRawSig.Set(false)
									}
								}).Children(func() {
									ui.Text(preview).Style(
										s.Width(s.Fill),
										s.FontSize(12.5),
										s.FontWeight(s.Medium),
										s.MaxLines(2),
										s.TextColor(s.Palette.Text),
									)
									ui.Row().Style(
										s.Width(s.Fill),
										s.Align(s.Center),
										s.Justify(s.SpaceBetween),
										s.Gap(6),
									).Children(func() {
										ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
											ui.Text(formatTextHistoryTime(entry.CreatedAt, "01-02 15:04")).Style(
												s.FontSize(10.5),
												s.TextColor(s.Palette.TextMuted),
												settingsMonoFont(),
											)
											ui.Box().Style(
												s.Padding(1, 5),
												s.Radius(4),
												s.Background(settingsChipBg),
											).Children(func() {
												ui.Text(textHistoryKindLabel(entry.Kind)).Style(
													s.FontSize(10),
													s.TextColor(s.Palette.TextMuted),
												)
											})
										})
										if entry.Starred {
											ui.Text("★").Style(
												s.FontSize(11),
												s.TextColor(s.Palette.Warning),
											)
										}
									})
								})
							}
						})
					})
				})
			})

			settingsVerticalHairline()

			// Right detail pane
			ui.Column().Style(
				s.Width(0),
				s.Grow(1),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Padding(0, 0, 0, 14),
				s.Gap(10),
			).Children(func() {
				type textHistorySelection struct {
					Entry texthistory.Entry
					OK    bool
				}
				selectedMemo := ui.NewMemoFunc(func() textHistorySelection {
					items := filteredMemo.Get()
					if len(items) == 0 {
						return textHistorySelection{}
					}
					id := selectedIDSig.Get()
					for _, it := range items {
						if it.ID == id {
							return textHistorySelection{Entry: it, OK: true}
						}
					}
					return textHistorySelection{Entry: items[0], OK: true}
				}, deepEqual)

				ui.DynamicOn(func() string {
					sel := selectedMemo.Get()
					if !sel.OK {
						return fmt.Sprintf("empty:%v:%s", historyFilterSig.Get() == 1, querySig.Get())
					}
					return fmt.Sprintf("%s:%v:%d:%s", sel.Entry.ID, sel.Entry.Starred, len(sel.Entry.Results), sel.Entry.SourceText)
				}, func(_ string) {
					sel := selectedMemo.Peek()
					if !sel.OK {
						ui.Column().Style(
							s.Width(s.Fill),
							s.Height(s.Fill),
							s.Align(s.Center),
							s.Justify(s.Center),
							s.Gap(6),
						).Children(func() {
							emptyTitle := "暂无识别记录"
							emptyHint := "使用框选识别文字快捷键后，结果会自动保存在这里"
							if historyFilterSig.Peek() == 1 {
								emptyTitle = "暂无收藏记录"
								emptyHint = "在历史记录中点击「收藏」，即可将常用结果保留在此处"
							} else if strings.TrimSpace(querySig.Peek()) != "" {
								emptyTitle = "没有匹配的记录"
								emptyHint = "尝试更换搜索关键词"
							}
							ui.Text(emptyTitle).Style(s.FontSize(13.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
							ui.Text(emptyHint).Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
						})
						return
					}

					entry := sel.Entry
					hasRawVariant := entry.RawText != "" && entry.RawText != entry.SourceText

					// Detail header
					ui.Row().Style(
						s.Width(s.Fill),
						s.NoShrink(true),
						s.Align(s.Center),
						s.Justify(s.SpaceBetween),
						s.Gap(8),
					).Children(func() {
						ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
							ui.Text(formatTextHistoryTime(entry.CreatedAt, "2006年01月02日 15:04:05")).Style(
								s.FontSize(12),
								s.TextColor(s.Palette.TextMuted),
								settingsMonoFont(),
							)
							if entry.SourceLang != "" || entry.TargetLang != "" {
								langText := strings.TrimSpace(entry.SourceLang + " → " + entry.TargetLang)
								ui.Box().Style(
									s.Padding(2, 8),
									s.Radius(6),
									s.Background(settingsAccentTint),
								).Children(func() {
									ui.Text(langText).Style(s.FontSize(11), s.TextColor(s.Palette.Accent))
								})
							}
						})

						ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
							starLabel := "收藏"
							if entry.Starred {
								starLabel = "已收藏"
							}
							ui.Button(starLabel).OnClick(func() {
								path := textHistoryPath()
								id := entry.ID
								go func() {
									next, err := texthistory.ToggleStar(path, id)
									if err != nil {
										return
									}
									updateWin(func() {
										entriesSig.Set(next)
									})
								}()
							})
							ui.Button("删除").OnClick(func() {
								path := textHistoryPath()
								id := entry.ID
								go func() {
									next, err := texthistory.Delete(path, id)
									if err != nil {
										return
									}
									updateWin(func() {
										entriesSig.Set(next)
									})
								}()
							})
						})
					})

					// Scrollable detail content
					ui.ScrollView().Style(
						s.Width(s.Fill),
						s.Height(0),
						s.Grow(1),
						s.MinHeight(0),
					).Children(func() {
						ui.Column().Style(s.Width(s.Fill), s.Gap(10)).Children(func() {
							// Source text card
							settingsCardRaw(func() {
								ui.Row().Style(
									s.Width(s.Fill),
									s.Align(s.Center),
									s.Justify(s.SpaceBetween),
									s.Gap(8),
								).Children(func() {
									title := "识别文本"
									if entry.Kind == "translate" {
										title = "原文"
									}
									ui.Text(title).Style(s.FontSize(12.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))

									ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
										if hasRawVariant {
											ui.Button(func() string {
												if showRawSig.Get() {
													return "查看整理文本"
												}
												return "查看原始换行"
											}).OnClick(func() {
												showRawSig.Set(!showRawSig.Peek())
											})
										}
										ui.Button(func() string {
											if copiedKeySig.Get() == "source:"+entry.ID {
												return "已拷贝"
											}
											return "拷贝"
										}).OnClick(func() {
											txt := entry.SourceText
											if hasRawVariant && showRawSig.Peek() {
												txt = entry.RawText
											}
											copyWithFeedback("source:"+entry.ID, txt)
										})
									})
								})

								settingsHairline()

								ui.Text(func() string {
									if hasRawVariant && showRawSig.Get() {
										return entry.RawText
									}
									if entry.SourceText != "" {
										return entry.SourceText
									}
									return entry.RawText
								}).Style(
									s.Width(s.Fill),
									s.FontSize(13),
									s.TextColor(s.Palette.Text),
								)
							})

							// Translation results (hidden completely when pure OCR)
							for i, res := range entry.Results {
								item := res
								copyKey := fmt.Sprintf("res:%s:%d", entry.ID, i)
								settingsCardRaw(func() {
									ui.Row().Style(
										s.Width(s.Fill),
										s.Align(s.Center),
										s.Justify(s.SpaceBetween),
										s.Gap(8),
									).Children(func() {
										ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
											name := item.ServiceName
											if name == "" {
												name = item.ServiceID
											}
											ui.Text(name).Style(s.FontSize(12.5), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
											if item.IsError {
												ui.Box().Style(
													s.Padding(1, 6),
													s.Radius(4),
													s.Background(settingsWarningTint),
												).Children(func() {
													ui.Text("失败").Style(s.FontSize(10), s.TextColor(s.Palette.Warning))
												})
											}
										})

										ui.Button(func() string {
											if copiedKeySig.Get() == copyKey {
												return "已拷贝"
											}
											return "拷贝"
										}).OnClick(func() {
											copyWithFeedback(copyKey, item.Text)
										})
									})

									settingsHairline()

									textColor := s.Palette.Text
									if item.IsError {
										textColor = s.Palette.Warning
									}
									ui.Text(item.Text).Style(
										s.Width(s.Fill),
										s.FontSize(13),
										s.TextColor(textColor),
									)
								})
							}
						})
					})
				})
			})
		})
	}

	renderSettings := func() {
		var targetLabels []string
		var targetCodes []string
		for _, l := range translate.SupportedLanguages {
			if l.Code == "auto" {
				continue
			}
			targetLabels = append(targetLabels, l.Label)
			targetCodes = append(targetCodes, l.Code)
		}
		codeToLabel := func(code string) string {
			for i, c := range targetCodes {
				if c == code {
					return targetLabels[i]
				}
			}
			if len(targetLabels) > 0 {
				return targetLabels[0]
			}
			return code
		}
		labelToCode := func(label string) string {
			for i, l := range targetLabels {
				if l == label {
					return targetCodes[i]
				}
			}
			return "zh-Hans"
		}

		defaultTargetLabelSig := ui.NewSignal(codeToLabel(defaultTargetSig.Peek()))
		secondaryTargetLabelSig := ui.NewSignal(codeToLabel(secondaryTargetSig.Peek()))

		settingsScrollPage(nil, func() {
			settingsCard("识别与翻译快捷键", func() {
				ui.Watch(ocrShortcutSig.Get, func(v, _ string) {
					cfg := a.state().cfg.Capture
					if v != cfg.OCRShortcut {
						cfg.OCRShortcut = v
						a.setCaptureConfig(cfg)
					}
				})
				syncTranslateShortcuts := func() {
					a.setTranslateShortcuts(
						selTranslateShortcutSig.Peek(),
						shotTranslateShortcutSig.Peek(),
						inputTranslateShortcutSig.Peek(),
					)
				}
				ui.Watch(selTranslateShortcutSig.Get, func(_, _ string) { syncTranslateShortcuts() })
				ui.Watch(shotTranslateShortcutSig.Get, func(_, _ string) { syncTranslateShortcuts() })
				ui.Watch(inputTranslateShortcutSig.Get, func(_, _ string) { syncTranslateShortcuts() })

				settingsRow("框选识别文字 (OCR)", "框选屏幕区域并识别文字，结果自动写入历史记录", func() {
					ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
						ui.Row().Style(s.Width(170)).Children(func() {
							shortcutRecorderField(ocrShortcutSig).Label("框选识别文字快捷键")
						})
						ui.Button("执行").Label("执行框选识别文字").OnClick(func() {
							a.runCapture("ocr")
						})
					})
				})
				settingsHairline()
				settingsRow("剪贴板识别", "直接识别剪贴板中的图片文字", func() {
					ui.Button("识别剪贴板图片文字 (OCR)").OnClick(func() {
						a.runCapture("clipboardOCR")
					})
				})
				settingsHairline()
				settingsRow("划词翻译", "抓取当前选中文本并弹出翻译浮窗", func() {
					ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
						ui.Row().Style(s.Width(170)).Children(func() {
							shortcutRecorderField(selTranslateShortcutSig).Label("划词翻译快捷键")
						})
						ui.Button("执行").Label("执行划词翻译").OnClick(func() {
							a.runSelectionTranslate()
						})
					})
				})
				settingsHairline()
				settingsRow("截图翻译", "框选屏幕区域识别文字并直接翻译", func() {
					ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
						ui.Row().Style(s.Width(170)).Children(func() {
							shortcutRecorderField(shotTranslateShortcutSig).Label("截图翻译快捷键")
						})
						ui.Button("执行").Label("执行截图翻译").OnClick(func() {
							a.runScreenshotTranslate()
						})
					})
				})
				settingsHairline()
				settingsRow("输入翻译", "打开翻译输入框，支持 Cmd+Enter 快速翻译", func() {
					ui.Row().Style(s.Align(s.Center), s.Gap(8)).Children(func() {
						ui.Row().Style(s.Width(170)).Children(func() {
							shortcutRecorderField(inputTranslateShortcutSig).Label("输入翻译快捷键")
						})
						ui.Button("执行").Label("执行输入翻译").OnClick(func() {
							a.runInputTranslate()
						})
					})
				})
			})

			settingsCard("语言偏好", func() {
				settingsRow("默认目标语言", "源语言与默认目标不同时自动翻译为该语言", func() {
					ui.Select(defaultTargetLabelSig, targetLabels).Label("默认目标语言").OnChange(func() {
						code := labelToCode(defaultTargetLabelSig.Peek())
						defaultTargetSig.Set(code)
						a.setTranslateLanguages(code, secondaryTargetSig.Peek())
					})
				})
				settingsHairline()
				settingsRow("第二目标语言", "当源语言与默认目标相同时自动切换为该语言", func() {
					ui.Select(secondaryTargetLabelSig, targetLabels).Label("第二目标语言").OnChange(func() {
						code := labelToCode(secondaryTargetLabelSig.Peek())
						secondaryTargetSig.Set(code)
						a.setTranslateLanguages(defaultTargetSig.Peek(), code)
					})
				})
			})

			prefsInit := a.getTranslatePrefs()
			prefsSig := ui.NewSignalFunc(prefsInit, deepEqual)
			updatePrefs := func(mut func(*translate.TranslatePrefs)) {
				cur := prefsSig.Peek()
				mut(&cur)
				cur = translate.NormalizeTranslatePrefs(cur)
				prefsSig.Set(cur)
				a.setTranslatePrefs(cur)
			}
			locOptions := []string{"鼠标位置", "记住上次位置", "屏幕中央"}
			locToLabel := func(v string) string {
				switch v {
				case "last":
					return "记住上次位置"
				case "center":
					return "屏幕中央"
				default:
					return "鼠标位置"
				}
			}
			labelToLoc := func(l string) string {
				switch l {
				case "记住上次位置":
					return "last"
				case "屏幕中央":
					return "center"
				default:
					return "cursor"
				}
			}
			selLocSig := ui.NewSignal(locToLabel(prefsInit.SelectionWindowLocation))
			inputLocSig := ui.NewSignal(locToLabel(prefsInit.InputWindowLocation))
			keepViewSig := ui.NewSignal(prefsInit.KeepViewState)
			pinSpaceSig := ui.NewSignal(prefsInit.PinStaysInSpace)
			autoCopyResSig := ui.NewSignal(prefsInit.AutoCopyResult)
			autoCopyOCRSig := ui.NewSignal(prefsInit.AutoCopyOCR)
			replaceNewlinesSig := ui.NewSignal(prefsInit.ReplaceNewlines)
			removeHyphenSig := ui.NewSignal(prefsInit.RemoveHyphenSpace)
			autoSpeakSig := ui.NewSignal(prefsInit.AutoSpeakSource)

			settingsCard("翻译偏好与自动化", func() {
				settingsRow("划词/截图窗口位置", "划词翻译或截图翻译弹出浮窗的位置", func() {
					ui.Select(selLocSig, locOptions).Label("划词/截图窗口位置").Style(s.Width(170)).OnChange(func() {
						v := labelToLoc(selLocSig.Peek())
						updatePrefs(func(p *translate.TranslatePrefs) { p.SelectionWindowLocation = v })
					})
				})
				settingsHairline()
				settingsRow("输入翻译窗口位置", "使用输入翻译快捷键弹出浮窗的位置", func() {
					ui.Select(inputLocSig, []string{"屏幕中央", "鼠标位置", "记住上次位置"}).Label("输入翻译窗口位置").Style(s.Width(170)).OnChange(func() {
						v := labelToLoc(inputLocSig.Peek())
						updatePrefs(func(p *translate.TranslatePrefs) { p.InputWindowLocation = v })
					})
				})
				settingsHairline()
				settingsRow("记住翻译视图状态", "重开输入翻译时保留上次内容", func() {
					ui.Switch(keepViewSig, "").Label("记住翻译视图状态").OnChange(func() {
						v := keepViewSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.KeepViewState = v })
					})
				})
				settingsHairline()
				settingsRow("钉住后固定在当前桌面", "关闭时钉住窗口会跟随切换桌面", func() {
					ui.Switch(pinSpaceSig, "").Label("钉住后固定在当前桌面").OnChange(func() {
						v := pinSpaceSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.PinStaysInSpace = v })
					})
				})
				settingsHairline()
				settingsRow("自动复制首个翻译结果", "翻译完成后自动将首个成功译文写入剪贴板", func() {
					ui.Switch(autoCopyResSig, "").Label("自动复制首个翻译结果").OnChange(func() {
						v := autoCopyResSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.AutoCopyResult = v })
					})
				})
				settingsHairline()
				settingsRow("自动复制截图 OCR 结果", "截图翻译识别出文字后自动复制原文", func() {
					ui.Switch(autoCopyOCRSig, "").Label("自动复制截图 OCR 结果").OnChange(func() {
						v := autoCopyOCRSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.AutoCopyOCR = v })
					})
				})
				settingsHairline()
				settingsRow("划词换行转空格", "适合 PDF 与网页段落划词", func() {
					ui.Switch(replaceNewlinesSig, "").Label("划词换行转空格").OnChange(func() {
						v := replaceNewlinesSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.ReplaceNewlines = v })
					})
				})
				settingsHairline()
				settingsRow("去除 PDF 断词连字符", "自动合并行尾 \"- \" 断词", func() {
					ui.Switch(removeHyphenSig, "").Label("去除 PDF 断词连字符").OnChange(func() {
						v := removeHyphenSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.RemoveHyphenSpace = v })
					})
				})
				settingsHairline()
				settingsRow("翻译后自动朗读原文", "开始翻译时自动使用当前语音引擎朗读原文", func() {
					ui.Switch(autoSpeakSig, "").Label("翻译后自动朗读原文").OnChange(func() {
						v := autoSpeakSig.Peek()
						updatePrefs(func(p *translate.TranslatePrefs) { p.AutoSpeakSource = v })
					})
				})
			})

			settingsCard("历史记录与存储", func() {
				settingsRow("本地存储上限", "最多保留 1,000 条本地记录，已收藏的记录不会被自动清理", func() {
					ui.Box().Style(
						s.Padding(3, 8),
						s.Radius(6),
						s.Background(settingsChipBg),
					).Children(func() {
						ui.Text("1,000 条").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted), settingsMonoFont())
					})
				})
				settingsHairline()
				settingsRow("数据文件", textHistoryPath(), nil)
			})
		})
	}

	isBuiltinPreset := func(id string) bool {
		switch id {
		case "apple", "chatgpt", "deepseek", "deepl":
			return true
		}
		return false
	}

	renderTranslateServices := func() {
		serviceCatSig := ui.NewSignal(0) // 0: 文本翻译, 1: 语音合成
		ttsCfgSig := ui.NewSignalFunc(initCfg.TranslateTTS, deepEqual)
		selectedTTSProviderSig := ui.NewSignal(initCfg.TranslateTTS.Provider)

		updateServiceField := func(id string, mut func(*translate.ServiceConfig)) {
			cur := servicesSig.Peek()
			next := make([]translate.ServiceConfig, len(cur))
			copy(next, cur)
			for i := range next {
				if next[i].ID == id {
					mut(&next[i])
					break
				}
			}
			servicesSig.Set(next)
			a.setTranslateServices(next)
		}

		renderTextTranslateServices := func() {
			ui.Row().Style(
				s.Width(s.Fill),
				s.Height(0),
				s.Grow(1),
				s.MinHeight(0),
				s.Gap(0),
			).Children(func() {
			// Left column: bordered card with service list + add/remove controls
			ui.Column().Style(
				s.Width(252),
				s.NoShrink(true),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Padding(10),
				s.Radius(10),
				s.Background(s.Palette.Surface),
				s.BorderWidth(1),
				s.BorderColor(s.Palette.Border),
				s.Gap(8),
			).Children(func() {
				ui.Row().Style(
					s.Width(s.Fill),
					s.NoShrink(true),
					s.Align(s.Center),
					s.Justify(s.SpaceBetween),
					s.Padding(0, 2),
				).Children(func() {
					ui.Text(func() string {
						return fmt.Sprintf("服务列表 (%d)", len(servicesSig.Get()))
					}).Style(s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(s.Palette.TextMuted))

					ui.Row().Style(s.Align(s.Center), s.Gap(4)).Children(func() {
						ui.Button("+").Label("添加自定义 OpenAI 服务").OnClick(func() {
							id := fmt.Sprintf("custom-%d-%d", time.Now().Unix(), customSeq.Add(1))
							svc := translate.ServiceConfig{
								ID:      id,
								Name:    "自定义 OpenAI",
								Kind:    translate.KindOpenAI,
								Preset:  "custom",
								Enabled: true,
								Mode:    translate.ModeTranslate,
								BaseURL: "https://api.openai.com",
								APIPath: "/v1/chat/completions",
								Model:   "gpt-6-luna",
							}
							cur := servicesSig.Peek()
							next := make([]translate.ServiceConfig, 0, len(cur)+1)
							next = append(next, cur...)
							next = append(next, svc)
							servicesSig.Set(next)
							a.setTranslateServices(next)
							selectedServiceIDSig.Set(id)
						})
						ui.Button("-").Label("删除选中的自定义服务").Disabled(func() bool {
							id := selectedServiceIDSig.Get()
							return id == "" || isBuiltinPreset(id)
						}).OnClick(func() {
							id := selectedServiceIDSig.Peek()
							if id == "" || isBuiltinPreset(id) {
								return
							}
							cur := servicesSig.Peek()
							next := make([]translate.ServiceConfig, 0, len(cur))
							for _, item := range cur {
								if item.ID != id {
									next = append(next, item)
								}
							}
							servicesSig.Set(next)
							a.setTranslateServices(next)
							if len(next) > 0 {
								selectedServiceIDSig.Set(next[0].ID)
							} else {
								selectedServiceIDSig.Set("")
							}
							go func() {
								a.mu.Lock()
								svc := a.captureSvc
								a.mu.Unlock()
								if svc != nil {
									_ = svc.KeychainDelete(translate.KeychainAccount(id))
								}
							}()
						})
					})
				})

				settingsHairline()

				ui.List(servicesSig, func(svc translate.ServiceConfig) string { return svc.ID }, func(svc translate.ServiceConfig, r ui.ListRow) {
					badgeText := "密钥"
					badgeBg := s.LightDark(s.RGBA(59, 130, 246, 0.14), s.RGBA(96, 165, 250, 0.18))
					badgeFg := s.LightDark(s.RGBA(37, 99, 235, 1), s.RGBA(147, 197, 253, 1))
					if svc.Kind == translate.KindApple {
						badgeText = "内置"
						badgeBg = s.LightDark(s.RGBA(16, 185, 129, 0.14), s.RGBA(52, 211, 153, 0.18))
						badgeFg = s.LightDark(s.RGBA(5, 150, 105, 1), s.RGBA(110, 231, 183, 1))
					}
					enabledSig := ui.NewSignal(svc.EffectiveStrategy() != translate.StrategyDisabled)
					ui.Row().Style(
						s.Width(s.Fill),
						s.Height(40),
						s.Align(s.Center),
						s.Padding(0, 8),
						s.Radius(8),
						s.Gap(6),
						s.BorderWidth(1),
						s.BorderColor(s.Transparent),
						s.When(r.Selected,
							s.Background(settingsAccentTint),
							s.BorderColor(settingsAccentBorder),
						),
					).Children(func() {
						ui.Text("⋮⋮").Style(
							s.FontSize(11),
							s.TextColor(s.Palette.TextMuted),
							s.NoShrink(true),
						)
						ui.Text(func() string {
							if strings.TrimSpace(svc.Name) != "" {
								return svc.Name
							}
							return svc.ID
						}).Style(
							s.FontSize(12.5),
							s.FontWeight(s.Medium),
							s.MaxLines(1),
							s.TextColor(s.Palette.Text),
						)
						ui.Box().Style(
							s.NoShrink(true),
							s.Padding(2, 6),
							s.Radius(4),
							s.Background(badgeBg),
						).Children(func() {
							ui.Text(badgeText).Style(
								s.FontSize(10),
								s.FontWeight(s.Medium),
								s.TextColor(badgeFg),
							)
						})
						ui.Box().Style(s.Width(0), s.Grow(1))
						ui.Switch(enabledSig, "").Label("启用 " + svc.Name).OnChange(func() {
							val := enabledSig.Peek()
							updateServiceField(svc.ID, func(target *translate.ServiceConfig) {
								target.Enabled = val
								if val {
									if target.Strategy == "" || target.Strategy == translate.StrategyDisabled {
										target.Strategy = translate.StrategyNormal
									}
								} else {
									target.Strategy = translate.StrategyDisabled
								}
							})
						})
					})
				}).
					Select(selectedServiceIDSig).
					Reorder(func(rows []int, to int) {
						next := ui.MoveItems(servicesSig.Peek(), rows, to)
						servicesSig.Set(next)
						a.setTranslateServices(next)
					}).
					RowHeight(40).
					RowLabel(func(svc translate.ServiceConfig) string { return svc.Name }).
					Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0))
			})

			// Right column: config form for selected service
			ui.Column().Style(
				s.Width(0),
				s.Grow(1),
				s.Height(s.Fill),
				s.MinHeight(0),
				s.Padding(0, 0, 0, 12),
			).Children(func() {
				ui.DynamicOn(func() string {
					return selectedServiceIDSig.Get()
				}, func(_ string) {
					id := selectedServiceIDSig.Peek()
					var selected *translate.ServiceConfig
					for _, item := range servicesSig.Peek() {
						if item.ID == id {
							cp := item
							selected = &cp
							break
						}
					}
					if selected == nil {
						ui.Column().Style(
							s.Width(s.Fill),
							s.Height(s.Fill),
							s.Align(s.Center),
							s.Justify(s.Center),
						).Children(func() {
							ui.Text("请选择或添加一个翻译服务").Style(s.FontSize(12.5), s.TextColor(s.Palette.TextMuted))
						})
						return
					}

					svc := *selected
					testStatusSig := ui.NewSignal("")
					testBusySig := ui.NewSignal(false)

					runTestConn := func(apiKeyOverride string) {
						if testBusySig.Peek() {
							return
						}
						testBusySig.Set(true)
						testStatusSig.Set("正在测试连接…")
						latest := svc
						for _, item := range servicesSig.Peek() {
							if item.ID == svc.ID {
								latest = item
								break
							}
						}
						go func() {
							a.mu.Lock()
							mgr := a.translateMgr
							a.mu.Unlock()
							if mgr == nil {
								updateWin(func() {
									testBusySig.Set(false)
									testStatusSig.Set("翻译服务尚未初始化")
								})
								return
							}
							ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
							defer cancel()
							out, err := mgr.TestService(ctx, latest, apiKeyOverride)
							updateWin(func() {
								testBusySig.Set(false)
								if err != nil {
									testStatusSig.Set("失败：" + err.Error())
									return
								}
								testStatusSig.Set("成功：" + strings.TrimSpace(out))
							})
						}()
					}

					ui.ScrollView().Style(
						s.Width(s.Fill),
						s.Height(0),
						s.Grow(1),
						s.MinHeight(0),
					).Children(func() {
						ui.Column().Style(s.Width(s.Fill), s.Gap(10), s.Padding(0, 4, 12, 0)).Children(func() {
							if svc.Kind == translate.KindApple {
								avail := false
								a.mu.Lock()
								capSvc := a.captureSvc
								a.mu.Unlock()
								if capSvc != nil {
									avail = capSvc.AppleTranslateAvailable()
								}
								settingsCard("系统翻译 (Apple Translation)", func() {
									settingsRow("服务状态", "调用 macOS 原生系统翻译框架，无需 API Key", func() {
										statusLabel := "需要 macOS 15+"
										bg := settingsWarningTint
										fg := s.Palette.Warning
										if avail {
											statusLabel = "可用"
											bg = settingsAccentTint
											fg = s.Palette.Accent
										}
										ui.Box().Style(s.Padding(3, 8), s.Radius(6), s.Background(bg)).Children(func() {
											ui.Text(statusLabel).Style(s.FontSize(11), s.TextColor(fg))
										})
									})
									settingsHairline()
									ui.Text("提示：系统翻译需要 macOS 15 (Sequoia) 或更高版本，并在「系统设置 → 通用 → 语言与地区 → 翻译语言」中下载对应离线语言包。").Style(
										s.Width(s.Fill),
										s.FontSize(11.5),
										s.TextColor(s.Palette.TextMuted),
									)
								})
								return
							}

							nameSig := ui.NewSignal(svc.Name)
							apiKeySig := ui.NewSignal("")
							keyStatusSig := ui.NewSignal("检查中…")
							baseURLSig := ui.NewSignal(svc.BaseURL)

							go func() {
								a.mu.Lock()
								capSvc := a.captureSvc
								a.mu.Unlock()
								if capSvc == nil {
									updateWin(func() { keyStatusSig.Set("不可用") })
									return
								}
								k, err := capSvc.KeychainGet(translate.KeychainAccount(svc.ID))
								updateWin(func() {
									if err == nil && strings.TrimSpace(k) != "" {
										apiKeySig.Set(k)
										keyStatusSig.Set("已保存")
									} else {
										keyStatusSig.Set("未设置")
									}
								})
							}()

							saveKeyToKeychain := func() {
								val := strings.TrimSpace(apiKeySig.Peek())
								go func() {
									a.mu.Lock()
									capSvc := a.captureSvc
									a.mu.Unlock()
									if capSvc == nil {
										return
									}
									if val == "" {
										_ = capSvc.KeychainDelete(translate.KeychainAccount(svc.ID))
										updateWin(func() { keyStatusSig.Set("未设置") })
										return
									}
									if err := capSvc.KeychainSet(translate.KeychainAccount(svc.ID), val); err != nil {
										updateWin(func() { keyStatusSig.Set("保存失败") })
										return
									}
									updateWin(func() { keyStatusSig.Set("已保存") })
								}()
							}

							renderAPIKeyRow := func(placeholder string) {
								ui.Row().Style(
									s.Width(s.Fill),
									s.Align(s.Center),
									s.Justify(s.SpaceBetween),
									s.Gap(12),
								).Children(func() {
									ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
										ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
											ui.Text("API Key").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
											ui.Box().Style(
												s.NoShrink(true),
												s.Padding(1, 6),
												s.Radius(4),
												s.Background(settingsChipBg),
												s.When(func() bool { return keyStatusSig.Get() == "已保存" },
													s.Background(s.LightDark(s.RGBA(16, 185, 129, 0.14), s.RGBA(52, 211, 153, 0.18))),
												),
											).Children(func() {
												ui.Text(keyStatusSig.Get).Style(
													s.FontSize(10),
													s.FontWeight(s.Medium),
													s.TextColor(s.Palette.TextMuted),
													s.When(func() bool { return keyStatusSig.Get() == "已保存" },
														s.TextColor(s.LightDark(s.RGBA(5, 150, 105, 1), s.RGBA(110, 231, 183, 1))),
													),
												)
											})
										})
										ui.Text("仅保存在 macOS 钥匙串中，不会写入配置文件").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
									})
									ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
										ui.TextInput(apiKeySig).Password(true).Placeholder(placeholder).Style(s.Width(164))
										ui.Button("保存").OnClick(saveKeyToKeychain)
									})
								})
							}

							if svc.Kind == translate.KindDeepL {
								settingsCard("DeepL 翻译配置", func() {
									settingsRow("服务名称", "", func() {
										ui.TextInput(nameSig).Style(s.Width(220)).OnChange(func() {
											v := nameSig.Peek()
											updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Name = v })
										})
									})
									settingsHairline()
									renderAPIKeyRow("输入 DeepL Auth Key")
									settingsHairline()
									settingsRow("自定义 Base URL", "留空自动按密钥后缀区分 Free (:fx) 与 Pro", func() {
										ui.TextInput(baseURLSig).Placeholder("https://api-free.deepl.com").Style(s.Width(220)).OnChange(func() {
											v := strings.TrimSpace(baseURLSig.Peek())
											updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.BaseURL = v })
										})
									})
									settingsHairline()
									settingsRow("连接测试", "发送示例文本测试当前配置与密钥是否可用", func() {
										ui.Button(func() string {
											if testBusySig.Get() {
												return "测试中…"
											}
											return "测试连接"
										}).Disabled(testBusySig.Get).OnClick(func() {
											runTestConn(strings.TrimSpace(apiKeySig.Peek()))
										})
									})
									ui.Show(func() bool { return testStatusSig.Get() != "" }, func() {
										ui.Text(testStatusSig.Get).Style(s.Width(s.Fill), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
									})
								})
								return
							}

							// OpenAI-compatible service
							modeToLabel := func(m translate.ServiceMode) string {
								switch m {
								case translate.ModePolish:
									return "润色"
								case translate.ModeCustom:
									return "自定义 Prompt"
								default:
									return "翻译"
								}
							}
							labelToMode := func(l string) translate.ServiceMode {
								switch l {
								case "润色":
									return translate.ModePolish
								case "自定义 Prompt":
									return translate.ModeCustom
								default:
									return translate.ModeTranslate
								}
							}
							modeVal := svc.Mode
							if modeVal == "" {
								modeVal = translate.ModeTranslate
							}
							modeSig := ui.NewSignal(modeVal)
							modeLabelSig := ui.NewSignal(modeToLabel(modeVal))
							apiPath := svc.APIPath
							if apiPath == "" {
								apiPath = "/v1/chat/completions"
							}
							apiPathSig := ui.NewSignal(apiPath)
							modelSig := ui.NewSignal(svc.Model)
							cardTitle := "OpenAI 兼容服务配置"
							var modelPresets []string
							switch svc.Preset {
							case "deepseek":
								cardTitle = "DeepSeek 配置"
								modelPresets = []string{"deepseek-flash", "deepseek-v4-pro", "自定义模型"}
							case "chatgpt":
								cardTitle = "ChatGPT 配置"
								modelPresets = []string{"gpt-6-luna", "gpt-5.4-mini", "gpt-6.1-terra", "gpt-5.4", "自定义模型"}
							}
							initialPreset := "自定义模型"
							if len(modelPresets) > 0 {
								for _, p := range modelPresets[:len(modelPresets)-1] {
									if p == svc.Model {
										initialPreset = p
										break
									}
								}
							}
							modelPresetSig := ui.NewSignal(initialPreset)
							sysPromptSig := ui.NewSignal(svc.SystemPrompt)
							userPromptSig := ui.NewSignal(svc.UserPrompt)

							settingsCard(cardTitle, func() {
								settingsRow("服务名称", "", func() {
									ui.TextInput(nameSig).Style(s.Width(220)).OnChange(func() {
										v := nameSig.Peek()
										updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Name = v })
									})
								})
								settingsHairline()
								settingsRow("工作模式", "选择翻译、文本润色或自定义 Prompt 模板", func() {
									ui.Select(modeLabelSig, []string{"翻译", "润色", "自定义 Prompt"}).Label("工作模式").Style(s.Width(220)).OnChange(func() {
										m := labelToMode(modeLabelSig.Peek())
										modeSig.Set(m)
										updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Mode = m })
									})
								})
								settingsHairline()
								renderAPIKeyRow("sk-...")
								settingsHairline()
								settingsRow("API Base URL", "", func() {
									ui.TextInput(baseURLSig).Placeholder("https://api.openai.com").Style(s.Width(220)).OnChange(func() {
										v := strings.TrimSpace(baseURLSig.Peek())
										updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.BaseURL = v })
									})
								})
								settingsHairline()
								settingsRow("API Path", "默认 /v1/chat/completions", func() {
									ui.TextInput(apiPathSig).Placeholder("/v1/chat/completions").Style(s.Width(220)).OnChange(func() {
										v := strings.TrimSpace(apiPathSig.Peek())
										updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.APIPath = v })
									})
								})
								settingsHairline()
								if len(modelPresets) > 0 {
									settingsRow("模型", "选择预设模型或切换为自定义模型 ID", func() {
										ui.Select(modelPresetSig, modelPresets).Label("模型").Style(s.Width(220)).OnChange(func() {
											p := modelPresetSig.Peek()
											if p != "自定义模型" {
												modelSig.Set(p)
												updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Model = p })
											}
										})
									})
									ui.Show(func() bool { return modelPresetSig.Get() == "自定义模型" }, func() {
										settingsHairline()
										settingsRow("自定义模型 ID", "输入兼容 OpenAI 接口的模型名称", func() {
											ui.TextInput(modelSig).Placeholder("例如：gpt-6-luna / deepseek-flash").Style(s.Width(220)).OnChange(func() {
												v := strings.TrimSpace(modelSig.Peek())
												updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Model = v })
											})
										})
									})
								} else {
									settingsRow("模型", "输入兼容 OpenAI 接口的模型名称", func() {
										ui.TextInput(modelSig).Placeholder("例如：gpt-6-luna / deepseek-flash").Style(s.Width(220)).OnChange(func() {
											v := strings.TrimSpace(modelSig.Peek())
											updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.Model = v })
										})
									})
								}
								ui.Show(func() bool { return modeSig.Get() == translate.ModeCustom }, func() {
									settingsHairline()
									ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
										ui.Text("System Prompt").Style(s.FontSize(12), s.FontWeight(s.Medium))
										ui.TextArea(sysPromptSig).Placeholder("可选系统提示词").Style(s.Width(s.Fill), s.Height(68)).OnChange(func() {
											v := sysPromptSig.Peek()
											updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.SystemPrompt = v })
										})
									})
									ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
										ui.Text("User Prompt").Style(s.FontSize(12), s.FontWeight(s.Medium))
										ui.TextArea(userPromptSig).Placeholder("支持 {{text}}、{{source_lang}}、{{target_lang}}").Style(s.Width(s.Fill), s.Height(76)).OnChange(func() {
											v := userPromptSig.Peek()
											updateServiceField(svc.ID, func(t *translate.ServiceConfig) { t.UserPrompt = v })
										})
									})
								})
								settingsHairline()
								settingsRow("连接测试", "发送示例文本测试当前配置与密钥是否可用", func() {
									ui.Button(func() string {
										if testBusySig.Get() {
											return "测试中…"
										}
										return "测试连接"
									}).Disabled(testBusySig.Get).OnClick(func() {
										runTestConn(strings.TrimSpace(apiKeySig.Peek()))
									})
								})
								ui.Show(func() bool { return testStatusSig.Get() != "" }, func() {
									ui.Text(testStatusSig.Get).Style(s.Width(s.Fill), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
								})
							})
						})
					})
				})
			})
		})
		}

		renderTTSServices := func() {
			appleOnSig := ui.NewSignal(ttsCfgSig.Peek().Provider == translate.TTSProviderApple)
			azureOnSig := ui.NewSignal(ttsCfgSig.Peek().Provider == translate.TTSProviderAzure)

			updateTTS := func(mut func(*translate.TTSConfig)) {
				cur := ttsCfgSig.Peek()
				mut(&cur)
				cur = translate.NormalizeTTSConfig(cur)
				ttsCfgSig.Set(cur)
				appleOnSig.Set(cur.Provider == translate.TTSProviderApple)
				azureOnSig.Set(cur.Provider == translate.TTSProviderAzure)
				a.setTranslateTTS(cur)
			}

			rateOptions := []string{"0.8 倍", "1.0 倍", "1.2 倍", "1.5 倍"}
			rateToLabel := func(r float64) string {
				switch {
				case r <= 0.85:
					return "0.8 倍"
				case r >= 1.4:
					return "1.5 倍"
				case r >= 1.15:
					return "1.2 倍"
				default:
					return "1.0 倍"
				}
			}
			labelToRate := func(l string) float64 {
				switch l {
				case "0.8 倍":
					return 0.8
				case "1.2 倍":
					return 1.2
				case "1.5 倍":
					return 1.5
				default:
					return 1.0
				}
			}

			ui.Row().Style(
				s.Width(s.Fill),
				s.Height(0),
				s.Grow(1),
				s.MinHeight(0),
				s.Gap(0),
			).Children(func() {
				// Left card: 语音引擎
				ui.Column().Style(
					s.Width(252),
					s.NoShrink(true),
					s.Height(s.Fill),
					s.MinHeight(0),
					s.Padding(10),
					s.Radius(10),
					s.Background(s.Palette.Surface),
					s.BorderWidth(1),
					s.BorderColor(s.Palette.Border),
					s.Gap(8),
				).Children(func() {
					ui.Row().Style(
						s.Width(s.Fill),
						s.NoShrink(true),
						s.Align(s.Center),
						s.Justify(s.SpaceBetween),
						s.Padding(0, 2),
					).Children(func() {
						ui.Text("语音引擎").Style(s.FontSize(12), s.FontWeight(s.Semibold), s.TextColor(s.Palette.TextMuted))
					})

					settingsHairline()

					renderEngineRow := func(provider translate.TTSProviderKind, title, badgeText string, isBuiltin bool, switchSig *ui.Signal[bool], onToggle func(bool)) {
						badgeBg := s.LightDark(s.RGBA(59, 130, 246, 0.14), s.RGBA(96, 165, 250, 0.18))
						badgeFg := s.LightDark(s.RGBA(37, 99, 235, 1), s.RGBA(147, 197, 253, 1))
						if isBuiltin {
							badgeBg = s.LightDark(s.RGBA(16, 185, 129, 0.14), s.RGBA(52, 211, 153, 0.18))
							badgeFg = s.LightDark(s.RGBA(5, 150, 105, 1), s.RGBA(110, 231, 183, 1))
						}
						ui.Row().Style(
							s.Width(s.Fill),
							s.Height(40),
							s.Align(s.Center),
							s.Padding(0, 10),
							s.Radius(8),
							s.Gap(6),
							s.BorderWidth(1),
							s.BorderColor(s.Transparent),
							s.Cursor(s.CursorPointer),
							s.Hover(s.Background(s.Palette.SurfaceHover)),
							s.When(func() bool { return selectedTTSProviderSig.Get() == provider },
								s.Background(settingsAccentTint),
								s.BorderColor(settingsAccentBorder),
							),
						).OnClick(func() {
							selectedTTSProviderSig.Set(provider)
						}).Children(func() {
							ui.Text(title).Style(
								s.FontSize(12.5),
								s.FontWeight(s.Medium),
								s.MaxLines(1),
								s.TextColor(s.Palette.Text),
							)
							ui.Box().Style(
								s.NoShrink(true),
								s.Padding(2, 6),
								s.Radius(4),
								s.Background(badgeBg),
							).Children(func() {
								ui.Text(badgeText).Style(
									s.FontSize(10),
									s.FontWeight(s.Medium),
									s.TextColor(badgeFg),
								)
							})
							ui.Box().Style(s.Width(0), s.Grow(1))
							ui.Switch(switchSig, "").Label("启用 " + title).OnChange(func() {
								onToggle(switchSig.Peek())
							})
						})
					}

					ui.Column().Style(s.Width(s.Fill), s.Gap(4)).Children(func() {
						renderEngineRow(translate.TTSProviderApple, "离线语音合成", "内置", true, appleOnSig, func(on bool) {
							if on {
								updateTTS(func(c *translate.TTSConfig) { c.Provider = translate.TTSProviderApple })
							} else {
								updateTTS(func(c *translate.TTSConfig) { c.Provider = translate.TTSProviderAzure })
							}
						})
						renderEngineRow(translate.TTSProviderAzure, "Microsoft 语音合成", "密钥", false, azureOnSig, func(on bool) {
							if on {
								updateTTS(func(c *translate.TTSConfig) { c.Provider = translate.TTSProviderAzure })
							} else {
								updateTTS(func(c *translate.TTSConfig) { c.Provider = translate.TTSProviderApple })
							}
						})
					})
				})

				// Right column: TTS config form
				ui.Column().Style(
					s.Width(0),
					s.Grow(1),
					s.Height(s.Fill),
					s.MinHeight(0),
					s.Padding(0, 0, 0, 12),
				).Children(func() {
					ui.DynamicOn(func() translate.TTSProviderKind {
						return selectedTTSProviderSig.Get()
					}, func(provider translate.TTSProviderKind) {
						cur := ttsCfgSig.Peek()
						rateLabelSig := ui.NewSignal(rateToLabel(cur.Rate))
						ttsTestBusySig := ui.NewSignal(false)
						ttsTestStatusSig := ui.NewSignal("")

						runTTSTest := func(testProvider translate.TTSProviderKind, apiKeyOverride string) {
							if ttsTestBusySig.Peek() {
								return
							}
							ttsTestBusySig.Set(true)
							ttsTestStatusSig.Set("正在准备试听…")
							testCfg := ttsCfgSig.Peek()
							testCfg.Provider = testProvider
							go func() {
								ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
								defer cancel()
								err := a.testTTS(ctx, testCfg, apiKeyOverride)
								updateWin(func() {
									ttsTestBusySig.Set(false)
									if err != nil {
										ttsTestStatusSig.Set("失败：" + err.Error())
										return
									}
									ttsTestStatusSig.Set("正在播放示例语音")
								})
							}()
						}

						ui.ScrollView().Style(
							s.Width(s.Fill),
							s.Height(0),
							s.Grow(1),
							s.MinHeight(0),
						).Children(func() {
							ui.Column().Style(s.Width(s.Fill), s.Gap(10), s.Padding(0, 4, 12, 0)).Children(func() {
								if provider == translate.TTSProviderApple {
									settingsCard("离线语音合成 (macOS)", func() {
										settingsRow("语速", "调整离线朗读的语速倍率", func() {
											ui.Select(rateLabelSig, rateOptions).Label("语速").Style(s.Width(220)).OnChange(func() {
												r := labelToRate(rateLabelSig.Peek())
												updateTTS(func(c *translate.TTSConfig) { c.Rate = r })
											})
										})
										settingsHairline()
										settingsRow("试听", "使用当前语速朗读英文示例句", func() {
											ui.Button(func() string {
												if ttsTestBusySig.Get() {
													return "播放中…"
												}
												return "试听"
											}).Disabled(ttsTestBusySig.Get).OnClick(func() {
												runTTSTest(translate.TTSProviderApple, "")
											})
										})
										ui.Show(func() bool { return ttsTestStatusSig.Get() != "" }, func() {
											ui.Text(ttsTestStatusSig.Get).Style(s.Width(s.Fill), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
										})
									})
									return
								}

								// Microsoft Azure Speech TTS
								apiKeySig := ui.NewSignal("")
								keyStatusSig := ui.NewSignal("检查中…")
								regionSig := ui.NewSignal(cur.AzureRegion)
								enVoiceSig := ui.NewSignal(cur.AzureEnglishVoice)
								zhVoiceSig := ui.NewSignal(cur.AzureChineseVoice)

								go func() {
									a.mu.Lock()
									capSvc := a.captureSvc
									a.mu.Unlock()
									if capSvc == nil {
										updateWin(func() { keyStatusSig.Set("不可用") })
										return
									}
									k, err := capSvc.KeychainGet(translate.TTSKeychainAccount())
									updateWin(func() {
										if err == nil && strings.TrimSpace(k) != "" {
											apiKeySig.Set(k)
											keyStatusSig.Set("已保存")
										} else {
											keyStatusSig.Set("未设置")
										}
									})
								}()

								saveAzureKey := func() {
									val := strings.TrimSpace(apiKeySig.Peek())
									go func() {
										a.mu.Lock()
										capSvc := a.captureSvc
										a.mu.Unlock()
										if capSvc == nil {
											return
										}
										if val == "" {
											_ = capSvc.KeychainDelete(translate.TTSKeychainAccount())
											updateWin(func() { keyStatusSig.Set("未设置") })
											return
										}
										if err := capSvc.KeychainSet(translate.TTSKeychainAccount(), val); err != nil {
											updateWin(func() { keyStatusSig.Set("保存失败") })
											return
										}
										updateWin(func() { keyStatusSig.Set("已保存") })
									}()
								}

								settingsCard("Microsoft 语音合成 (Azure TTS)", func() {
									ui.Row().Style(
										s.Width(s.Fill),
										s.Align(s.Center),
										s.Justify(s.SpaceBetween),
										s.Gap(12),
									).Children(func() {
										ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
											ui.Row().Style(s.Align(s.Center), s.Gap(6)).Children(func() {
												ui.Text("API Key").Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
												ui.Box().Style(
													s.NoShrink(true),
													s.Padding(1, 6),
													s.Radius(4),
													s.Background(settingsChipBg),
													s.When(func() bool { return keyStatusSig.Get() == "已保存" },
														s.Background(s.LightDark(s.RGBA(16, 185, 129, 0.14), s.RGBA(52, 211, 153, 0.18))),
													),
												).Children(func() {
													ui.Text(keyStatusSig.Get).Style(
														s.FontSize(10),
														s.FontWeight(s.Medium),
														s.TextColor(s.Palette.TextMuted),
														s.When(func() bool { return keyStatusSig.Get() == "已保存" },
															s.TextColor(s.LightDark(s.RGBA(5, 150, 105, 1), s.RGBA(110, 231, 183, 1))),
														),
													)
												})
											})
											ui.Text("仅保存在 macOS 钥匙串中，不会写入配置文件").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
										})
										ui.Row().Style(s.Align(s.Center), s.Gap(6), s.NoShrink(true)).Children(func() {
											ui.TextInput(apiKeySig).Password(true).Placeholder("输入 Azure Speech Key").Style(s.Width(164))
											ui.Button("保存").OnClick(saveAzureKey)
										})
									})
									settingsHairline()
									settingsRow("位置 / 区域", "Azure 语音服务资源所在区域，例如 eastasia", func() {
										ui.TextInput(regionSig).Placeholder("eastasia").Style(s.Width(220)).OnChange(func() {
											v := strings.TrimSpace(regionSig.Peek())
											updateTTS(func(c *translate.TTSConfig) { c.AzureRegion = v })
										})
									})
									settingsHairline()
									settingsRow("语速", "调整在线神经网络语音的语速倍率", func() {
										ui.Select(rateLabelSig, rateOptions).Label("语速").Style(s.Width(220)).OnChange(func() {
											r := labelToRate(rateLabelSig.Peek())
											updateTTS(func(c *translate.TTSConfig) { c.Rate = r })
										})
									})
									settingsHairline()
									settingsRow("英语声音", "", func() {
										ui.Select(enVoiceSig, translate.AzureEnglishVoices).Label("英语声音").Style(s.Width(220)).OnChange(func() {
											v := enVoiceSig.Peek()
											updateTTS(func(c *translate.TTSConfig) { c.AzureEnglishVoice = v })
										})
									})
									settingsHairline()
									settingsRow("中文声音", "", func() {
										ui.Select(zhVoiceSig, translate.AzureChineseVoices).Label("中文声音").Style(s.Width(220)).OnChange(func() {
											v := zhVoiceSig.Peek()
											updateTTS(func(c *translate.TTSConfig) { c.AzureChineseVoice = v })
										})
									})
									settingsHairline()
									settingsRow("验证并试听", "合成示例英文语音并立即播放", func() {
										ui.Button(func() string {
											if ttsTestBusySig.Get() {
												return "合成中…"
											}
											return "验证试听"
										}).Disabled(ttsTestBusySig.Get).OnClick(func() {
											runTTSTest(translate.TTSProviderAzure, strings.TrimSpace(apiKeySig.Peek()))
										})
									})
									ui.Show(func() bool { return ttsTestStatusSig.Get() != "" }, func() {
										ui.Text(ttsTestStatusSig.Get).Style(s.Width(s.Fill), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
									})
								})
							})
						})
					})
				})
			})
		}

		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(8)).Children(func() {
			ui.Row().Style(s.Width(s.Fill), s.NoShrink(true)).Children(func() {
				ui.Segmented(serviceCatSig, "文本翻译", "语音合成").Label("翻译服务子分类")
			})
			ui.TabPanels(serviceCatSig,
				renderTextTranslateServices,
				renderTTSServices,
			).Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0))
		})
	}

	return func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(10)).Children(func() {
			settingsPageHeader("识别与翻译", "配置识别与翻译快捷键、管理多引擎翻译服务，并查看历史与收藏记录", nil)
			ui.Segmented(subTabSig, "识别与快捷键", "翻译服务", "历史记录").FillEqually().Label("识别与翻译分类").Style(s.NoShrink(true))
			ui.TabPanels(subTabSig,
				renderSettings,
				renderTranslateServices,
				renderHistory,
			).Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0))
		})
	}
}
