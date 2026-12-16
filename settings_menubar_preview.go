package main

import (
	"bytes"
	"fmt"
	"image"
	"image/draw"
	"image/png"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

type previewColumn struct {
	width int
	keys  []string
}

type menuPreview struct {
	layout  string
	dark    bool
	width   int
	columns []previewColumn
	images  map[string]*ui.Bitmap
}

// The native status item is a Retina template. Apply the same light/dark
// ink to its alpha mask and slice at the renderer's exact pixel boundaries.
func decodeMenuPreview(frame *menuBarFrame, dark bool) *menuPreview {
	if frame == nil {
		return nil
	}
	src, err := png.Decode(bytes.NewReader(frame.png))
	if err != nil {
		return nil
	}
	bounds := src.Bounds()
	ink := image.Black
	if dark {
		ink = image.White
	}
	mask := image.NewRGBA(bounds)
	draw.DrawMask(mask, bounds, ink, image.Point{}, src, bounds.Min, draw.Src)
	result := &menuPreview{dark: dark, images: make(map[string]*ui.Bitmap)}
	if len(frame.columns) == 0 {
		// The fallback tray has only a static icon, no sortable metrics.
		result.width = bounds.Dx() / 2
		result.columns = []previewColumn{{result.width, []string{""}}}
		result.images[""] = ui.NewBitmap(mask)
	} else {
		remaining := frame.items
		for _, col := range frame.columns {
			n := 1
			if col.Stacked {
				n = 2
			}
			if col.Width <= 0 || len(remaining) < n || 2*(result.width+col.Width) > bounds.Dx() {
				return nil
			}
			keys := remaining[:n]
			remaining = remaining[n:]
			for i, key := range keys {
				r := image.Rect(2*result.width, bounds.Dy()*i/n, 2*(result.width+col.Width), bounds.Dy()*(i+1)/n)
				result.images[key] = ui.NewBitmap(mask.SubImage(r))
			}
			result.columns = append(result.columns, previewColumn{col.Width, keys})
			result.width += col.Width
		}
		if len(remaining) > 0 || result.width*2 != bounds.Dx() {
			return nil
		}
	}
	result.layout = fmt.Sprint(dark, result.columns)
	return result
}

func (p *menuBarSettings) updatePreview(frame *menuBarFrame, dark bool) {
	p.preview.Set(decodeMenuPreview(frame, dark))
}

func (p *menuBarSettings) previewView() {
	ui.Show(func() bool { return p.preview.Get() != nil }, func() {
		// Only rebuild drag targets when geometry changes. Data updates replace
		// the image in each existing target, even during an active drag.
		ui.DynamicOn(func() string {
			frame := p.preview.Get()
			if frame == nil {
				return ""
			}
			return frame.layout
		}, func(layout string) {
			if layout == "" {
				return
			}
			frame := p.preview.Peek()
			background := s.RGB(220, 226, 235)
			if frame.dark {
				background = s.RGB(42, 49, 61)
			}
			captureField("实时预览", func() {
				if len(frame.images) > 1 {
					ui.Text("拖动预览中的项目排序").Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
				}
				ui.Button(func() string {
					if p.zoom.Get() {
						return "实际大小"
					}
					return "放大预览"
				}).Label("切换预览大小").OnClick(func() { p.zoom.Set(!p.zoom.Peek()) })
			})
			ui.DynamicOn(p.zoom.Get, func(zoom bool) {
				scale := float32(1)
				if zoom {
					scale = min(2, 460/float32(frame.width))
				}
				ui.Row().Style(s.Width(s.Fill), s.Height(52), s.Radius(9), s.Background(background), s.Align(s.Center), s.Justify(s.Center), s.Gap(0), s.NoShrink(true)).Children(func() {
					for _, column := range frame.columns {
						w := float32(column.width) * scale
						h := 18 * scale / float32(len(column.keys))
						ui.Column().Style(s.Width(w), s.Gap(0), s.NoShrink(true)).Children(func() {
							for _, key := range column.keys {
								p.previewItem(key, w, h, len(frame.images) > 1)
							}
						})
					}
				})
			})
		})
	})
}

func (p *menuBarSettings) previewItem(key string, w, h float32, sortable bool) {
	name := menuTitle(key)
	over := ui.NewSignal(false)
	box := ui.Box().Label("预览"+name).Style(s.Width(w), s.Height(h), s.NoShrink(true), s.Radius(3))
	if sortable {
		box.Drag(key).Tooltip(name+" · 拖动排序").OnDrop(func(source string, _ ui.Point) { p.move(source, key) }).
			OnDragOver(func(source string, active bool) { over.Set(active && source != key) }).
			Style(s.Cursor(s.CursorPointer), s.Hover(s.Background(s.Palette.Accent.Alpha(0.22))),
				s.When(over.Get, s.Background(s.Palette.Accent.Alpha(0.48))))
	}
	box.Children(func() {
		ui.Image(func() ui.ImageSource {
			if f := p.preview.Get(); f != nil && f.images[key] != nil {
				return f.images[key]
			}
			return nil
		}).Style(s.Width(w), s.Height(h), s.NoShrink(true))
	})
}
