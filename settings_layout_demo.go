package main

import (
	"math"
	"time"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

type layoutDemo int

const (
	demoIdle layoutDemo = iota
	demoIsland
	demoEdges
	demoGap
	demoDock
	demoDockPreview
	demoShake
	demoMission
)

var demoCaptions = [...]string{
	demoIdle:        "悬停左侧选项，查看操作演示",
	demoIsland:      "将窗口拖到顶部布局栏，选中布局后松手",
	demoEdges:       "拖到屏幕边缘或四角，松手分屏",
	demoGap:         "分屏时，在窗口之间留出间距",
	demoDock:        "再次点击程序坞图标，最小化当前窗口",
	demoDockPreview: "悬停在程序坞图标上，切换或关闭窗口\n无录屏权限时仅显示标题",
	demoShake:       "左右摇动窗口隐藏其他应用，再摇恢复",
	demoMission:     "在调度中心悬停窗口，点左上角 × 关闭\n⌘W 关闭窗口，⌘Q 退出应用",
}

func layoutDemoView(hovered *ui.Signal[layoutDemo]) {
	ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(7), s.Align(s.Center)).Children(func() {
		ui.Dynamic(func() {
			scene := hovered.Get()
			start := ui.Current().Now()
			ui.Box().Style(s.Width(s.Fill), s.Height(204)).Draw(func(p *ui.Painter, r ui.Rect) {
				// Only visible drawings ask for frames. Hold the default preview
				// still after its introduction; hovering a row replays its scene.
				elapsed := p.Now().Sub(start)
				const cycle = 4 * time.Second
				t := float32(elapsed%cycle) / float32(cycle)
				if p.ReduceMotion() || (scene == demoIdle && elapsed >= 2200*time.Millisecond) {
					t = 0.55
				} else {
					p.AnimationFrameRate(30)
				}
				scene.draw(p, r, t)
			})
			ui.Text(demoCaptions[scene]).Style(s.Width(s.Fill), s.MinHeight(52), s.FontSize(11.5), s.TextColor(s.Palette.TextMuted), s.TextAlign(s.Center))
		})
	})
}

// Coordinates describe a 280 × 164 desktop inside a laptop bezel.
type demoCanvas struct {
	p           *ui.Painter
	x, y, scale float32
}

func (c demoCanvas) rect(x, y, w, h float32) ui.Rect {
	return ui.Rect{X: c.x + x*c.scale, Y: c.y + y*c.scale, W: w * c.scale, H: h * c.scale}
}

func (c demoCanvas) box(x, y, w, h, radius float32, color s.Color) {
	c.p.Fill(c.rect(x, y, w, h), color, radius*c.scale)
}

func demoEase(t, start, end float32) float32 {
	u := min(max((t-start)/(end-start), 0), 1)
	return u * u * (3 - 2*u)
}

func (d layoutDemo) draw(p *ui.Painter, r ui.Rect, t float32) {
	k := min(r.W/320, r.H/184)
	if k <= 0 {
		return
	}
	c := demoCanvas{p, r.X + r.W/2 - 140*k, r.Y + r.H/2 - 86*k, k}
	c.box(-5, -5, 290, 176, 10, s.Hex("#858995"))
	c.box(-4, -4, 288, 175, 9, s.Hex("#14151B"))
	screen := c.rect(0, 0, 280, 164)
	p.Clip(screen, 6*k, func() {
		p.FillGradient(screen, ui.LinearGradient{From: s.Hex("#172255"), To: s.Hex("#8172EB"), Angle: 135}, 0)
		for i, color := range []string{"#8EABFA", "#5176D8", "#303485", "#27235D"} {
			y := c.y + float32(i)*14*k
			var wave ui.Path
			wave.MoveTo(c.x, y+98*k).CubeTo(c.x+118*k, y+151*k, c.x+157*k, y-45*k, c.x+280*k, y+23*k).
				LineTo(c.x+280*k, c.y+164*k).LineTo(c.x, c.y+164*k).Close()
			p.FillPath(&wave, s.Hex(color))
		}
		c.box(0, 0, 280, 9, 0, s.RGBA(255, 255, 255, 0.16))
		c.box(124, -2, 32, 10, 3, s.Hex("#14151B"))
		for _, x := range []float32{7, 16, 32, 47, 248, 258, 266} {
			c.box(x, 3, 6, 2, 1, s.RGBA(255, 255, 255, 0.75))
		}
		if d != demoMission {
			c.dock(d, t)
		}
		c.scene(d, t)
	})
	p.FillGradient(c.rect(-19, 170, 318, 7), ui.LinearGradient{From: s.Hex("#E3E5EC"), To: s.Hex("#858A98"), Angle: 180}, 3*k)
	c.box(116, 170, 48, 3, 1.5, s.Hex("#858994"))
}

func (c demoCanvas) dock(kind layoutDemo, t float32) {
	c.box(78, 141, 124, 20, 5, s.RGBA(255, 255, 255, 0.40))
	for i, col := range []string{"#379FF7", "#45CB82", "#FC7364", "#FABB35", "#7361E9", "#FAFAFC", "#4B9FEC"} {
		x := float32(82 + i*17)
		bump := float32(0)
		if kind == demoDock && i == 4 {
			bump = 4 * (demoEase(t, 0.22, 0.34) - demoEase(t, 0.55, 0.69))
		} else if kind == demoDockPreview && i == 4 {
			bump = 4 * (demoEase(t, 0.14, 0.25) - demoEase(t, 0.67, 0.77))
		}
		c.box(x-bump/2, 144-bump, 14+bump, 14+bump, 4, s.Hex(col))
		c.box(x+4, 148-bump, 6, 6, 3, s.RGBA(255, 255, 255, 0.74))
	}
	c.box(156, 159, 2, 2, 1, s.Hex("#FFFFFF"))
}

func (c demoCanvas) window(x, y, w, h float32, secondary bool) {
	if w < 2 || h < 2 {
		return
	}
	c.box(x-1, y+1, w+2, h+2, 6, s.RGBA(6, 11, 47, 0.24))
	c.box(x, y, w, h, 5, s.Hex("#F8FAFF"))
	c.p.Clip(c.rect(x, y, w, h), 5*c.scale, func() {
		c.box(x, y, w, 13, 0, s.Hex("#E3E7F4"))
		for i, col := range []string{"#FF645D", "#FFBD44", "#36C986"} {
			c.box(x+5+float32(i)*6, y+5, 4, 4, 2, s.Hex(col))
		}
		c.box(x+w*0.32, y+4, w*0.42, 5, 2, s.Hex("#FBFCFF"))
		c.box(x, y+13, w*0.23, h, 0, s.Hex("#EDF0FA"))
		for i := 0; i < 4; i++ {
			c.box(x+5, y+21+float32(i)*9, w*0.15, 3, 1.5, s.Hex("#CED6EB"))
		}
		accent := s.Hex("#7469E8")
		if secondary {
			accent = s.Hex("#21ABAD")
		}
		c.box(x+w*0.29, y+21, w*0.38, 4, 2, accent)
		for i, v := range []float32{0.42, 0.72, 0.57, 0.89, 0.69, 1} {
			height := h * 0.30 * v
			c.box(x+w*(0.29+float32(i)*0.11), y+h*0.76-height, w*0.075, height, 1.5, accent)
		}
		c.box(x+w*0.29, y+h*0.85, w*0.58, 3, 1, s.Hex("#D8DFF1"))
	})
}

func (c demoCanvas) cursor(x, y float32, pressed bool) {
	if pressed {
		c.box(x-8, y-8, 16, 16, 8, s.RGBA(255, 255, 255, 0.36))
	}
	var arrow ui.Path
	arrow.MoveTo(c.x+x*c.scale, c.y+y*c.scale)
	for _, pt := range [][2]float32{{2, 14}, {5, 10}, {8, 16}, {11, 14}, {8, 9}, {14, 9}} {
		arrow.LineTo(c.x+(x+pt[0])*c.scale, c.y+(y+pt[1])*c.scale)
	}
	arrow.Close()
	c.p.StrokePath(&arrow, 2.5*c.scale, s.Hex("#FFFFFF"))
	c.p.FillPath(&arrow, s.Hex("#161827"))
}

func (c demoCanvas) mission(t, reset float32) {
	open := demoEase(t, 0.04, 0.22) - reset
	shrink := demoEase(t, 0.66, 0.76) - reset
	reflow := demoEase(t, 0.71, 0.84) - reset
	c.box(0, 0, 280, 164, 0, s.RGBA(9, 13, 36, 0.36*open))
	dock := c
	dock.y += 25 * open * c.scale
	dock.dock(demoMission, t)
	bar := c
	bar.y -= 46 * (1 - open) * c.scale
	bar.box(0, 0, 280, 45, 0, s.RGBA(13, 16, 32, 0.9))
	white := s.Hex("#FFFFFF")
	for i, title := range []string{"桌面 1", "桌面 2", "桌面 3"} {
		x := 54 + 61*float32(i)
		if i == 0 {
			bar.box(x-2, 3, 54, 30, 5, s.Hex("#6CB5FF"))
		}
		bar.box(x, 5, 50, 26, 3, s.Hex([]string{"#6358AB", "#237C99", "#B26180"}[i]))
		bar.box(x+4, 8, 28, 17, 2, s.Hex("#E2EAF8"))
		bar.box(x+7, 12, 17, 2, 1, s.Hex("#96A2D1"))
		if i != 1 {
			bar.box(x+20, 13, 25, 15, 2, s.Hex("#363857"))
			bar.box(x+23, 16, 14, 2, 1, s.Hex("#73DAC2"))
		}
		label := bar.p.ShapeText(title, s.FontSize(8*bar.scale), 46*bar.scale)
		bar.p.Text(label, bar.x+(x+13)*bar.scale, bar.y+33*bar.scale, white)
	}
	bar.box(255, 20, 13, 1.8, 1, white)
	bar.box(260.6, 14.4, 1.8, 13, 1, white)

	c.window(24-12*open, 20+37*open, 166-46*open, 103-20*open, false)
	x, y := 68+90*open-12*reflow, 51+56*open-39*reflow
	w, h := 159-61*open+23*reflow, 89-45*open+25*reflow
	c.box(x, y, w, h, 4, s.Hex("#171D32"))
	c.box(x, y, w, 9, 3, s.Hex("#383E56"))
	for i, color := range []string{"#FC756A", "#FFBF54", "#59D19E"} {
		c.box(x+5+5*float32(i), y+3, 3, 3, 1.5, s.Hex(color))
	}
	for i, length := range []float32{0.5, 0.7, 0.39, 0.56} {
		c.box(x+7+float32(i%2)*7, y+14+float32(i)*7, w*length, 2.5, 1, s.Hex([]string{"#66D7CA", "#C2ACFF"}[i%2]))
	}
	highlight := t >= 0.33 && t < 0.66
	x, y = 111+33*open+57*shrink, 33+19*open+23*shrink
	w, h = (138-24*open)*(1-shrink), (87-41*open)*(1-shrink)
	if highlight {
		c.box(x-2, y-2, w+4, h+4, 6, s.Hex("#63B6FF"))
	}
	if w > 2 {
		c.box(x, y, w, h, 4, s.Hex("#FFF9DC"))
		c.box(x, y, w, h*0.23, 3, s.Hex("#F7C44C"))
		for i, length := range []float32{0.45, 0.77, 0.62} {
			c.box(x+w*0.1, y+h*(0.36+float32(i)*0.2), w*length, h*0.07, 1, s.Hex("#AC9866"))
		}
	}
	pressed := t >= 0.59 && t < 0.66
	if highlight {
		r := float32(10)
		if pressed {
			r = 8
		}
		c.box(152-r-1, 58-r-1, 2*r+2, 2*r+2, r+1, white)
		c.box(152-r, 58-r, 2*r, 2*r, r, s.Hex("#E83646"))
		var cross ui.Path
		for _, d := range []float32{-3.5, 3.5} {
			cross.MoveTo(c.x+148.5*c.scale, c.y+(58+d)*c.scale)
			cross.LineTo(c.x+155.5*c.scale, c.y+(58-d)*c.scale)
		}
		c.p.StrokePath(&cross, 2*c.scale, white)
	}
	hover := demoEase(t, 0.22, 0.37) - reset
	aim := demoEase(t, 0.42, 0.55) - reset
	c.cursor(96+110*hover-51*aim, 112-31*hover-20*aim, pressed)
}

func (c demoCanvas) scene(d layoutDemo, t float32) {
	move := demoEase(t, 0.09, 0.48)
	settle := demoEase(t, 0.59, 0.72)
	reset := demoEase(t, 0.87, 1)
	switch d {
	case demoDockPreview:
		selectWindow := demoEase(t, 0.68, 0.78) - reset
		c.window(30, 24, 170, 100, false)
		if selectWindow > 0 {
			c.window(155-68*selectWindow, 80-46*selectWindow, 93+77*selectWindow, 53+47*selectWindow, true)
		}
		if t >= 0.28 && t < 0.68 {
			c.box(49, 72, 210, 66, 7, s.Hex("#23253B"))
			c.window(55, 78, 96, 54, false)
			c.window(157, 78, 96, 54, true)
			if t > 0.47 {
				c.p.Border(c.rect(155, 76, 100, 58), s.Hex("#6DBAFF"), 2*c.scale, 6*c.scale)
				c.box(241, 74, 14, 14, 7, s.Hex("#ED5353"))
				for _, d := range []float32{-3, 3} {
					c.p.Line(c.x+245*c.scale, c.y+(81+d)*c.scale, c.x+251*c.scale, c.y+(81-d)*c.scale, 1.5*c.scale, s.Hex("#FFFFFF"))
				}
			}
		}
		hover := demoEase(t, 0.04, 0.22) - reset
		pick := demoEase(t, 0.35, 0.56) - reset
		c.cursor(112+45*hover+44*pick, 86+62*hover-46*pick, t > 0.61 && t < 0.69)
	case demoShake:
		hide := demoEase(t, 0.31, 0.41) - demoEase(t, 0.79, 0.89)
		c.window(12-130*hide, 19, 114, 76, true)
		c.window(153+130*hide, 53, 114, 76, true)
		phase := demoEase(t, 0.06, 0.36) + demoEase(t, 0.54, 0.84)
		dx := 25 * float32(math.Sin(float64(phase)*4*math.Pi))
		c.window(69+dx, 37, 142, 86, false)
		c.cursor(140+dx, 43, t > 0.04 && t < 0.86)
	case demoMission:
		c.mission(t, reset)
	case demoGap:
		gap := 5 * (demoEase(t, 0.18, 0.42) - reset)
		c.window(gap, 10+gap, 140-1.5*gap, 129-2*gap, false)
		c.window(140+gap/2, 10+gap, 140-1.5*gap, 129-2*gap, true)
	case demoDock:
		shrink := demoEase(t, 0.39, 0.63) - reset
		c.window(49+108*shrink, 28+124*shrink, 182*(1-shrink), 100*(1-shrink), false)
		pointer := demoEase(t, 0.05, 0.34) - reset
		c.cursor(204-47*pointer, 86+65*pointer, t > 0.34 && t < 0.44)
	default:
		island := d != demoEdges
		tx, ty := float32(2), float32(65)
		if island {
			tx, ty = 113, 23
		}
		cx, cy := 141+(tx-141)*move, 48+(ty-48)*move
		if move > 0.88 && settle < 1 {
			c.box(1, 10, 138, 129, 5, s.RGBA(255, 255, 255, 0.85))
			c.box(2, 11, 136, 127, 4, s.Hex("#A6C8FC"))
		}
		free := 1 - settle
		snap := settle * (1 - reset)
		c.window((cx-70)*free+71*reset, (cy-6)*free+10*snap+42*reset, 143-3*snap, 82+47*snap, false)
		if island && t > 0.08 && t < 0.64 {
			c.island(move > 0.88)
		}
		c.cursor(cx+(141-cx)*reset, cy+(48-cy)*reset, t > 0.08 && t < 0.59)
	}
}

func (c demoCanvas) island(selected bool) {
	c.box(64, 12, 152, 23, 6, s.Hex("#23253B"))
	tile, ink := s.Hex("#606782"), s.Hex("#E3E9FF")
	for _, x := range []float32{69, 87} {
		c.box(x, 16, 15, 15, 3, tile)
	}
	// Maximize and center precede split layouts in the real palette.
	c.p.Line(c.x+73*c.scale, c.y+20*c.scale, c.x+80*c.scale, c.y+27*c.scale, c.scale, ink)
	for _, pt := range [][2]float32{{73, 20}, {78, 25}} {
		c.box(pt[0], pt[1], 2.5, 2.5, 0.5, ink)
	}
	c.p.Border(c.rect(91, 20, 7, 7), ink, c.scale, 3.5*c.scale)
	c.box(94, 23, 1.5, 1.5, 0.75, ink)
	x := float32(105)
	for i, grid := range [][2]int{{2, 1}, {1, 2}, {2, 2}, {3, 1}} {
		w, h := 20/float32(grid[0]), 16/float32(grid[1])
		for col := 0; col < grid[0]; col++ {
			for row := 0; row < grid[1]; row++ {
				color := tile
				if selected && i == 0 && col == 0 {
					color = s.Hex("#5DABFF")
				}
				c.box(x+float32(col)*w, 16+float32(row)*h, w-1, h-1, 1.5, color)
			}
		}
		x += 22
	}
	c.box(x, 16, 18, 15, 2, tile)
	c.box(x, 16, 12, 15, 2, s.Hex("#A4ACCA"))
}
