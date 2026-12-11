package battery

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"math"
)

// RenderTrayBatteryPNG renders a 48x36 (2x retina) macOS template PNG battery icon
// reflecting charge percentage and charging/paused/discharging state.
func RenderTrayBatteryPNG(percent int, charging, paused, discharging bool) []byte {
	const w, h = 48, 36
	img := image.NewNRGBA(image.Rect(0, 0, w, h))

	if percent < 0 {
		percent = 0
	}
	if percent > 100 {
		percent = 100
	}

	// Battery body: x in [4..40], y in [8..28], stroke width 2.5
	bodyX0, bodyY0, bodyX1, bodyY1 := 4.0, 8.0, 40.0, 28.0
	radius := 4.5
	stroke := 2.4

	drawPixel := func(x, y int, a uint8) {
		if x < 0 || x >= w || y < 0 || y >= h || a == 0 {
			return
		}
		cur := img.NRGBAAt(x, y)
		if a > cur.A {
			img.SetNRGBA(x, y, color.NRGBA{R: 0, G: 0, B: 0, A: a})
		}
	}

	// Rounded rectangle outline
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			px, py := float64(x)+0.5, float64(y)+0.5
			dOuter := sdRoundedBox(px, py, bodyX0, bodyY0, bodyX1, bodyY1, radius)
			dInner := sdRoundedBox(px, py, bodyX0+stroke, bodyY0+stroke, bodyX1-stroke, bodyY1-stroke, math.Max(1.5, radius-stroke))
			// Outline band
			if dOuter <= 0.6 && dInner >= -0.6 {
				a := clampAlpha(math.Min(0.6-dOuter, dInner+0.6))
				drawPixel(x, y, a)
			}
			// Terminal nub on right: x in [41.5..44.5], y in [14..22]
			dNub := sdRoundedBox(px, py, 41.2, 13.8, 44.5, 22.2, 1.5)
			if dNub <= 0.6 {
				drawPixel(x, y, clampAlpha(0.6-dNub))
			}
		}
	}

	// Fill bar inside body
	fillPad := stroke + 1.8
	fx0 := bodyX0 + fillPad
	fy0 := bodyY0 + fillPad
	fxMax := bodyX1 - fillPad
	fy1 := bodyY1 - fillPad
	fillW := (fxMax - fx0) * (float64(percent) / 100.0)
	if percent > 0 && fillW < 2.2 {
		fillW = 2.2
	}
	fx1 := fx0 + fillW
	if fillW > 0 {
		for y := int(fy0) - 1; y <= int(fy1)+1; y++ {
			for x := int(fx0) - 1; x <= int(fx1)+1; x++ {
				px, py := float64(x)+0.5, float64(y)+0.5
				d := sdRoundedBox(px, py, fx0, fy0, fx1, fy1, 1.4)
				if d <= 0.5 {
					drawPixel(x, y, clampAlpha((0.5-d)*215.0/255.0))
				}
			}
		}
	}

	// Small status cue in center (cutout/badge)
	if paused {
		// Two tiny vertical pause bars punched or drawn cleanly in center
		clearRect(img, 18, 13, 21, 23)
		clearRect(img, 23, 13, 26, 23)
		fillRect(img, 19, 14, 20, 22, 245)
		fillRect(img, 24, 14, 25, 22, 245)
	} else if charging {
		// Small lightning bolt cue in center
		pts := [][2]int{
			{23, 11}, {22, 12}, {21, 13}, {20, 14}, {19, 15}, {18, 16}, {19, 17}, {20, 17}, {21, 17}, {22, 17},
			{21, 18}, {20, 19}, {19, 20}, {18, 21}, {17, 22}, {18, 23}, {19, 22}, {20, 21}, {21, 20}, {22, 19},
			{23, 18}, {24, 17}, {25, 16}, {24, 15}, {23, 15}, {22, 15}, {23, 14}, {24, 13}, {24, 12},
		}
		for _, p := range pts {
			for dy := -1; dy <= 1; dy++ {
				for dx := -1; dx <= 1; dx++ {
					img.SetNRGBA(p[0]+dx, p[1]+dy, color.NRGBA{0, 0, 0, 0})
				}
			}
		}
		for _, p := range pts {
			img.SetNRGBA(p[0], p[1], color.NRGBA{0, 0, 0, 255})
		}
	} else if discharging {
		// Small downward chevron cue
		for i := 0; i < 4; i++ {
			img.SetNRGBA(18+i, 16+i, color.NRGBA{0, 0, 0, 255})
			img.SetNRGBA(25-i, 16+i, color.NRGBA{0, 0, 0, 255})
		}
	}

	var buf bytes.Buffer
	_ = png.Encode(&buf, img)
	return buf.Bytes()
}

func clearRect(img *image.NRGBA, x0, y0, x1, y1 int) {
	for y := y0; y <= y1; y++ {
		for x := x0; x <= x1; x++ {
			if x >= 0 && x < img.Bounds().Dx() && y >= 0 && y < img.Bounds().Dy() {
				img.SetNRGBA(x, y, color.NRGBA{0, 0, 0, 0})
			}
		}
	}
}

func fillRect(img *image.NRGBA, x0, y0, x1, y1 int, a uint8) {
	for y := y0; y <= y1; y++ {
		for x := x0; x <= x1; x++ {
			if x >= 0 && x < img.Bounds().Dx() && y >= 0 && y < img.Bounds().Dy() {
				img.SetNRGBA(x, y, color.NRGBA{0, 0, 0, a})
			}
		}
	}
}

func sdRoundedBox(px, py, x0, y0, x1, y1, r float64) float64 {
	cx := (x0 + x1) * 0.5
	cy := (y0 + y1) * 0.5
	hx := (x1-x0)*0.5 - r
	hy := (y1-y0)*0.5 - r
	qx := math.Abs(px-cx) - hx
	qy := math.Abs(py-cy) - hy
	out := math.Hypot(math.Max(qx, 0), math.Max(qy, 0))
	in := math.Min(math.Max(qx, qy), 0)
	return out + in - r
}

func clampAlpha(v float64) uint8 {
	if v <= 0 {
		return 0
	}
	if v >= 1 {
		return 255
	}
	return uint8(math.Round(v * 255))
}
