package main

import (
	"cmp"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"

	"tack/internal/capture"
	"tack/internal/gesture"
)

type captureShortcut struct {
	label string
	key   *ui.Signal[string]
}

type captureSettings struct {
	cfg            capture.Config
	revision       *ui.Signal[int]
	save           func(capture.Config)
	run            func(string)
	displays       func() []string
	otherShortcuts []captureShortcut
}

func newCaptureSettings(cfg capture.Config, save func(capture.Config), run func(string), displays func() []string) *captureSettings {
	return &captureSettings{
		cfg: capture.NormalizeConfig(cfg), revision: ui.NewSignal(0),
		save: save, run: run, displays: displays,
	}
}

// Import can finish after the user has returned to this page. Replace the
// mounted controls together, without registering partially imported shortcuts.
func (p *captureSettings) load(cfg capture.Config) {
	p.cfg = capture.NormalizeConfig(cfg)
	p.revision.Set(p.revision.Peek() + 1)
	p.save(p.cfg)
}

func (p *captureSettings) view(win *mygo.Window, section *ui.Signal[int], trusted *ui.Signal[bool], open, refresh func()) {
	ui.Segmented(section, "截图", "贴图", "拖放架").FillEqually().Label("截图与贴图分类").Style(s.NoShrink(true))
	ui.DynamicOn(p.revision.Get, func(revision int) {
		c := &p.cfg
		keys := []captureShortcut{
			{"开始截图", ui.NewSignal(c.Shortcut)},
			{"框选识别二维码", ui.NewSignal(c.QRShortcut)},
			{"框选识别文字 (OCR)", ui.NewSignal(c.OCRShortcut)},
			{"剪贴板贴图", ui.NewSignal(c.PinShortcut)},
			{"显示或隐藏全部贴图", ui.NewSignal(c.ToggleShortcut)},
			{"显示或隐藏拖放架", ui.NewSignal(c.ShelfShortcut)},
		}
		allKeys := append(keys, p.otherShortcuts...)
		save := func() { p.save(*c) }
		action := func(i int, id string, dst *string) {
			key := keys[i]
			title := key.label
			if id == "capture" {
				title = "截图快捷键"
			}
			if id == "shelf" {
				title = "显示/隐藏悬挂架"
			}
			ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
				captureRow(func() {
					ui.Text(title).Style(s.Width(146), s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
					ui.Row().Style(s.Width(0), s.Grow(1)).Children(func() {
						shortcutRecorderField(key.key).Label(key.label + "快捷键")
					})
					ui.Button("执行").Label("执行" + key.label).OnClick(func() { p.run(id) })
				})
				ui.Watch(key.key.Get, func(v, _ string) {
					if v != *dst {
						*dst = v
						save()
					}
				})
				conflict := func() string {
					value := gesture.FormatShortcut(key.key.Get())
					if value != "" {
						for _, other := range allKeys {
							if key.key != other.key && strings.EqualFold(value, gesture.FormatShortcut(other.key.Get())) {
								return "快捷键与「" + other.label + "」重复，请重新录制"
							}
						}
					}
					return ""
				}
				ui.Show(func() bool { return conflict() != "" }, func() {
					captureNote(conflict, s.Palette.Warning)
				})
			})
		}
		toggle := func(label string, dst *bool) {
			settingsRow(label, "", func() {
				value := ui.NewSignal(*dst)
				ui.Switch(value, "").Label(label).OnChange(func() {
					*dst = value.Peek()
					save()
				})
			})
		}
		number := func(label string, dst *int, lo, hi float64) {
			value := ui.NewSignal(float64(*dst))
			settingsRow(label, "", func() {
				ui.NumberInput(value, lo, hi, 1).Label(label).OnChange(func() {
					*dst = int(value.Peek())
					save()
				})
			})
		}
		ui.TabPanels(section, func() {
			captureScroll(func() {
				settingsCard("快捷键与操作", func() {
					ui.Show(func() bool { return !trusted.Get() }, func() {
						settingsWarningBanner("截图和框选识别需要「屏幕录制」权限", func() {
							ui.Button("前往开启").OnClick(open)
							ui.Button("刷新").OnClick(refresh)
						})
					})

					action(0, "capture", &c.Shortcut)
					settingsHairline()
					action(1, "qr", &c.QRShortcut)
					settingsHairline()
					action(2, "ocr", &c.OCRShortcut)
					settingsHairline()
					ui.Row().Style(s.Width(s.Fill), s.Gap(8)).Children(func() {
						ui.Button("识别剪贴板图片二维码").Style(s.Width(0), s.Grow(1)).OnClick(func() { p.run("clipboardQR") })
						ui.Button("识别剪贴板图片文字 (OCR)").Style(s.Width(0), s.Grow(1)).OnClick(func() { p.run("clipboardOCR") })
					})
				})
				settingsCard("保存图片", func() {
					dir := ui.NewSignal(c.Directory)
					ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
						settingsRow("保存位置", "", func() {
							ui.Button(func() string { return filepath.Base(dir.Get()) + "…" }).Label("选择目录…").Style(s.MaxWidth(240)).OnClick(func() {
								go func() {
									paths, err := mygo.Dialog.Open(mygo.OpenDialogOptions{
										Parent: win, Title: "选择截图保存目录", Directory: true, CreateDirectories: true,
									})
									if err == nil && len(paths) > 0 {
										win.Update(func() {
											if revision == p.revision.Peek() {
												c.Directory = paths[0]
												dir.Set(c.Directory)
												save()
											}
										})
									}
								}()

							})
						})
						capturePathNote(dir.Get)
					})
					settingsHairline()
					prefix := ui.NewSignal(c.Prefix)
					invalid := func() bool {
						return strings.TrimSpace(prefix.Get()) == "" || strings.ContainsAny(prefix.Get(), "/:\x00")
					}
					format := ui.NewSignal(strings.ToUpper(c.Format))
					ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
						settingsRow("保存格式", "", func() {
							ui.Select(format, []string{"PNG", "JPEG"}).Label("图片格式").OnChange(func() {
								c.Format = strings.ToLower(format.Peek())
								save()
							})
						})
						captureNote(func() string {
							if format.Get() == "JPEG" {
								return "文件体积小，透明区域使用白色背景"
							}
							return "文件体积大、支持阴影"
						}, s.Palette.TextMuted)
					})
					ui.Show(func() bool { return format.Get() == "JPEG" }, func() {
						settingsHairline()
						number("JPEG 质量", &c.Quality, 1, 100)
					})
					settingsHairline()
					editingPrefix := ui.NewSignal(false)
					ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
						settingsRow("文件名称", "", func() {
							ui.Button(func() string {
								if editingPrefix.Get() {
									return "完成"
								}
								return "编辑"
							}).Label("编辑文件名称").OnClick(func() {
								if editingPrefix.Peek() && invalid() {
									return
								}
								editingPrefix.Set(!editingPrefix.Peek())
							})
							ui.Show(editingPrefix.Get, func() {
								ui.TextInput(prefix).Label("文件名前缀").Style(s.Width(160), s.Height(24)).OnChange(func() {
									if !invalid() {
										c.Prefix = strings.TrimSpace(prefix.Peek())
										save()
									}
								})
							})
						})
						stamp := time.Now().Format("2006-01-02_15.04.05")
						ui.Show(func() bool { return !invalid() }, func() {
							captureNote(func() string {
								return strings.TrimSpace(prefix.Get()) + "_" + stamp
							}, s.Palette.TextMuted)
						})
						ui.Show(invalid, func() {
							captureNote(func() string { return "前缀不能为空或包含 / 和冒号，仍使用上次有效值" }, s.Palette.Warning)
						})
					})
					settingsHairline()
					toggle("添加 1 px 边框", &c.Border)
					settingsHairline()
					soundLabel := "关闭"
					if c.Sound {
						soundLabel = "声音"
					}
					sound := ui.NewSignal(soundLabel)
					settingsRow("截图音效", "", func() {
						ui.Select(sound, []string{"声音", "关闭"}).Label("截图音效").OnChange(func() {
							c.Sound = sound.Peek() == "声音"
							save()
						})
					})
				})
				settingsCard("截图偏好", func() {
					type mouseOption struct{ id, label string }
					options := []mouseOption{
						{"none", "无"},
						{"copy", "拷贝"},
						{"save", "保存"},
						{"copySave", "拷贝并保存"},
						{"pin", "钉至桌面"},
						{"cancel", "退出截屏"},
					}
					labels := make([]string, len(options))
					for i, o := range options {
						labels[i] = o.label
					}
					mouseAction := func(title string, dst *string) {
						current := options[0].label
						for _, o := range options {
							if o.id == *dst {
								current = o.label
								break
							}
						}
						sig := ui.NewSignal(current)
						settingsRow(title, "", func() {
							ui.Select(sig, labels).Label(title).OnChange(func() {
								if i := slices.Index(labels, sig.Peek()); i >= 0 {
									*dst = options[i].id
									save()
								}
							})
						})
					}
					mouseAction("双击左键", &c.DoubleLeftAction)
					settingsHairline()
					mouseAction("单击右键", &c.SingleRightAction)
					settingsHairline()
					ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
						mouseAction("双击右键", &c.DoubleRightAction)
						captureNote(func() string { return "拷贝、保存和贴图需先框选区域；按回车默认完成截图" }, s.Palette.TextMuted)
					})
					settingsHairline()
					toggle("显示十字线", &c.Crosshair)
					settingsHairline()
					toggle("显示光标预览框", &c.Magnifier)
					settingsHairline()
					toggle("截取光标", &c.Cursor)
					settingsHairline()
					toggle("显示截图提示", &c.Hint)
					settingsHairline()
					toggle("保留窗口阴影", &c.Shadow)
				})
			})
		}, func() {
			captureScroll(func() {
				settingsCard("快捷键", func() {
					action(3, "pin", &c.PinShortcut)
					settingsHairline()
					action(4, "toggle", &c.ToggleShortcut)
				})
				settingsCard("贴图外观", func() {
					number("初始缩放（%）", &c.Scale, 10, 400)
					settingsHairline()
					number("初始不透明度（%）", &c.Opacity, 10, 100)
					settingsHairline()
					toggle("边框", &c.PinBorder)
					settingsHairline()
					toggle("阴影", &c.PinShadow)
					settingsHairline()
					toggle("圆角", &c.Rounded)
				})
				settingsCard("贴图操作", func() {
					methods := []string{"鼠标滚轮", "⌘ + 鼠标滚轮"}
					methodLabel := methods[0]
					if c.Reverse {
						methodLabel = methods[1]
					}
					method := ui.NewSignal(methodLabel)
					ui.Column().Style(s.Width(s.Fill), s.NoShrink(true), s.Gap(2)).Children(func() {
						settingsRow("钉图缩放", "", func() {
							ui.Select(method, methods).Label("钉图缩放").OnChange(func() {
								c.Reverse = method.Peek() == methods[1]
								save()
							})
						})
						captureNote(func() string {
							if method.Get() == methods[1] {
								return "鼠标滚轮调整不透明度"
							}
							return "⌘ + 鼠标滚轮调整不透明度"
						}, s.Palette.TextMuted)
					})
					settingsHairline()
					toggle("双击关闭贴图", &c.DoubleClose)
					settingsHairline()
					toggle("启动时恢复贴图", &c.Restore)
				})
			})
		}, func() {
			mode := ui.NewSignal(c.ShelfMode)
			captureScroll(func() {
				settingsCard("显示方式", func() {
					captureModes(mode, func(id string) { c.ShelfMode = id; save() })
				})
				ui.Show(func() bool { return mode.Get() != "off" }, func() {
					settingsCard("显示与操作", func() {
						const mainScreen = "默认（主屏幕）"
						options := func() []string {
							names := []string{mainScreen}
							for _, name := range append(slices.Clone(p.displays()), c.ShelfDisplay) {
								if name != "" && !slices.Contains(names, name) {
									names = append(names, name)
								}
							}
							return names
						}
						list := ui.NewSignalFunc(options(), slices.Equal[[]string])
						display := ui.NewSignal(cmp.Or(c.ShelfDisplay, mainScreen))
						settingsRow("显示屏幕", "", func() {
							ui.Select(display, list).Label("拖放架显示器").Style(s.MaxWidth(240)).OnChange(func() {
								c.ShelfDisplay = display.Peek()
								if c.ShelfDisplay == mainScreen {
									c.ShelfDisplay = ""
								}
								save()
							})
							ui.Button("刷新显示器").OnClick(func() { list.Set(options()) })
						})
						ui.Show(func() bool { return mode.Get() == "mini" || mode.Get() == "preview" }, func() {
							settingsHairline()
							keys := []string{"topLeft", "bottomLeft", "bottomRight", "topRight"}
							labels := []string{"左上角", "左下角", "右下角", "右上角"}
							i := slices.Index(keys, c.ShelfCorner)
							if i < 0 {
								i = 3
							}
							corner := ui.NewSignal(labels[i])
							settingsRow("默认位置", "", func() {
								ui.Select(corner, labels).Label("默认位置").OnChange(func() {
									if index := slices.Index(labels, corner.Peek()); index >= 0 {
										c.ShelfCorner = keys[index]
										save()
									}
								})
							})
						})
						ui.Show(func() bool { return mode.Get() == "hanging" }, func() {
							settingsHairline()
							action(5, "shelf", &c.ShelfShortcut)
							settingsHairline()
							settingsRow("鼠标悬停屏幕顶边时显示", "离开后自动收起，保留暂存内容", func() {
								value := ui.NewSignal(c.Hover)
								ui.Switch(value, "").Label("鼠标悬停屏幕顶边时显示").OnChange(func() {
									c.Hover = value.Peek()
									save()
								})
							})
						})
					})
					settingsCard("暂存图片", func() {
						seconds := []int{3, 5, 10, 15, 20, 30, 60, 120, 300, 600, 1200, 0}
						if !slices.Contains(seconds, c.Duration) {
							seconds = append(seconds, c.Duration)
						}
						durations := make([]string, len(seconds))
						for i, n := range seconds {
							switch {
							case n == 0:
								durations[i] = "永不"
							case n%60 == 0:
								durations[i] = fmt.Sprintf("%d 分钟", n/60)
							default:
								durations[i] = fmt.Sprintf("%d 秒", n)
							}
						}
						duration := ui.NewSignal(durations[slices.Index(seconds, c.Duration)])
						settingsRow("持续时间", "", func() {
							ui.Select(duration, durations).Label("持续时间").OnChange(func() {
								if i := slices.Index(durations, duration.Peek()); i >= 0 {
									c.Duration = seconds[i]
									save()
								}
							})
						})
						settingsHairline()
						number("最多保留图片数", &c.Capacity, 1, 50)
						settingsHairline()
						toggle("拖放成功后移除图片", &c.RemoveOnDrop)
					})
				})
			})
		}).Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0))
	})
}

func captureRow(content func()) {
	ui.Row().Style(s.Width(s.Fill), s.Align(s.Center), s.Gap(8), s.NoShrink(true)).Children(content)
}

// The same wallpaper makes the location of each shelf easy to compare.
func captureScreen(overlay string) *ui.SVG {
	return ui.MustParseSVG([]byte(`<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" viewBox="0 0 80 60">
<defs><linearGradient id="sky" x2="0%" y2="100%"><stop stop-color="#169dea"/><stop offset=".55" stop-color="#ffedc1"/><stop offset="1" stop-color="#00bafa"/></linearGradient></defs>
<rect width="80" height="60" fill="url(#sky)"/>
<defs><linearGradient id="wave" x2="25%" y2="100%"><stop stop-color="#82e7ff"/><stop offset=".6" stop-color="#00a8fc"/><stop offset="1" stop-color="#1037ad"/></linearGradient></defs>
<path fill="url(#wave)" d="M0 39C12 36 18 59 40 46S65 19 80 12V60H0Z"/>
<path fill="#b1f4ff" d="M22 60C43 46 60 21 80 13V16Q60 24 22 60Z"/>
<path fill="#0051ca" d="M0 55C24 47 45 64 80 22V60H0Z"/>
<path fill="url(#wave)" d="M25 60C50 55 49 50 80 32V60Z"/>
<path fill="#20affb" d="M49 60Q65 58 80 41V60Z"/>
` + overlay + `</svg>`))
}

var shelfModePreviews = []struct {
	id, name, detail string
	screen           *ui.SVG
}{
	{"preview", "预览", "截图在屏幕角落竖排显示，悬停后可点右上角收起到迷你模式。", captureScreen(`<g fill="white" fill-opacity=".85"><rect x="41" y="7" width="32" height="20" rx="4"/><rect x="41" y="31" width="32" height="20" rx="4"/></g>`)},
	{"mini", "迷你", "收在屏幕侧边，点击小箭头展开。", captureScreen(`<rect x="66" y="8" width="28" height="44" rx="9" fill="#acb2b8" fill-opacity=".85"/><path d="M74 25L72 30L74 35 M72 44L73 43V46" stroke="#202225" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" fill="none"/>`)},
	{"hanging", "悬挂", "从屏幕顶部展开，集中暂存最近的截图。", captureScreen(`<path d="M0 4Q40 14 80 4M40 9V18" fill="none" stroke="white" stroke-width="2"/><rect x="23" y="17" width="34" height="26" rx="7" fill="white" fill-opacity=".8"/>`)},
	{"off", "无", "关闭拖放架并清空暂存图片。", captureScreen("")},
}

func captureModes(mode *ui.Signal[string], change func(string)) {
	ui.Row().Style(s.Width(s.Fill), s.Justify(s.Center), s.Gap(20), s.NoShrink(true)).Children(func() {
		for _, o := range shelfModePreviews {
			selected := func() bool { return mode.Get() == o.id }
			ui.ButtonBase().Label(o.name).Checked(selected).Tooltip(o.detail).OnClick(func() {
				if mode.Peek() != o.id {
					mode.Set(o.id)
					change(o.id)
				}
			}).Style(s.Direction(s.Vertical), s.Align(s.Center), s.Gap(10), s.Cursor(s.CursorPointer), s.Radius(16)).Children(func() {
				ui.Box().Style(s.Width(80), s.Height(60)).Children(func() {
					ui.Image(o.screen).Style(s.Width(80), s.Height(60), s.Radius(16))
					ui.Box().Style(s.Position(s.Absolute), s.Left(-1), s.Top(-1), s.Width(82), s.Height(62),
						s.Radius(17), s.BorderWidth(3), s.BorderColor(s.RGBA(0, 0, 0, 0)),
						s.Hover(s.BorderColor(s.Palette.BorderStrong)), s.When(selected, s.BorderColor(s.Palette.Accent)))
				})
				ui.Text(o.name).Style(s.FontSize(13), s.FontWeight(s.Medium))
			})
		}
	})
	captureNote(func() string {
		for _, o := range shelfModePreviews {
			if o.id == mode.Get() {
				return o.detail
			}
		}
		return ""
	}, s.Palette.TextMuted)
}

func captureField(label string, content func()) {
	captureRow(func() {
		ui.Text(label).Style(s.Grow(1), s.FontSize(12.5), s.FontWeight(s.Medium))
		content()
	})
}
func captureNote(text func() string, color s.Color) {
	ui.Text(text).Style(s.Width(s.Fill), s.FontSize(11), s.TextColor(color))
}
func capturePathNote(text func() string) {
	ui.Text(text).Style(s.Width(s.Fill), s.FontSize(11), s.TextColor(s.Palette.TextMuted), s.NoWrap(true)).TruncateMiddle().TooltipTruncated()
}
func captureScroll(content func()) {
	ui.ScrollView().Style(s.Width(s.Fill), s.Grow(1), s.MinHeight(0)).Children(func() {
		ui.Column().Style(s.Width(s.Fill), s.Gap(10), s.Padding(0, 0, 12, 0)).Children(content)
	})
}
