package main

import (
	"fmt"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/texthistory"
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
	subTabSig := ui.NewSignal(initialSubTab) // 0: 历史记录, 1: 收藏夹, 2: 识别设置
	a.mu.Lock()
	a.settingsTextHistorySubTab = subTabSig
	a.mu.Unlock()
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

	ocrShortcutSig := ui.NewSignal(a.state().cfg.Capture.OCRShortcut)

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

	renderMasterDetail := func(starredOnly bool) {
		filteredMemo := ui.NewMemoFunc(func() []texthistory.Entry {
			return texthistory.Filter(entriesSig.Get(), querySig.Get(), starredOnly)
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

					if !starredOnly {
						ui.Show(func() bool { return len(filteredMemo.Get()) > 0 }, func() {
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
					}
				})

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
						return fmt.Sprintf("empty:%v:%s", starredOnly, querySig.Get())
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
							if starredOnly {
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
		settingsScrollPage(nil, func() {
			settingsCard("识别快捷键", func() {
				ui.Watch(ocrShortcutSig.Get, func(v, _ string) {
					cfg := a.state().cfg.Capture
					if v != cfg.OCRShortcut {
						cfg.OCRShortcut = v
						a.setCaptureConfig(cfg)
					}
				})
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
			})

			settingsCard("历史记录与翻译", func() {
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
				settingsHairline()
				settingsRow("翻译服务", "后续将在此配置多引擎翻译服务与语言偏好", func() {
					ui.Box().Style(
						s.Padding(3, 8),
						s.Radius(6),
						s.Background(settingsChipBg),
					).Children(func() {
						ui.Text("即将支持").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
					})
				})
			})
		})
	}

	return func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MinHeight(0), s.Gap(10)).Children(func() {
			settingsPageHeader("识别与翻译", "查看文字识别与翻译历史、管理收藏记录，并配置识别偏好", nil)
			ui.Segmented(subTabSig, "历史记录", "收藏夹", "识别设置").FillEqually().Label("识别与翻译分类").Style(s.NoShrink(true))
			ui.TabPanels(subTabSig,
				func() { renderMasterDetail(false) },
				func() { renderMasterDetail(true) },
				renderSettings,
			).Style(s.Width(s.Fill), s.Height(0), s.Grow(1), s.MinHeight(0))
		})
	}
}
