// Command icon draws the app's icon and its menu bar icon: one pushpin, the
// mark of an app that pins the input method in place.
//
//	go run ./cmd/icon     # writes resources/icon.png and resources/tray.png
package main

import (
	"image"
	"image/color"
	"image/png"
	"log"
	"math"
	"os"
)

const supersample = 4

// canvas draws in normalized coordinates: 0..1 across the image.
type canvas struct {
	img image.RGBA
	n   int
}

func newCanvas(size int) *canvas {
	return &canvas{img: *image.NewRGBA(image.Rect(0, 0, size, size)), n: size}
}

func canvasOf(img *image.RGBA) *canvas {
	return &canvas{img: *img, n: img.Bounds().Dx()}
}

// blend puts col over the pixel, src-over.
func (c *canvas) blend(x, y int, col color.NRGBA) {
	if x < 0 || y < 0 || x >= c.n || y >= c.n || col.A == 0 {
		return
	}
	dst := c.img.RGBAAt(x, y)
	a := float64(col.A) / 255
	out := color.RGBA{
		R: uint8(float64(col.R)*a + float64(dst.R)*(1-a)),
		G: uint8(float64(col.G)*a + float64(dst.G)*(1-a)),
		B: uint8(float64(col.B)*a + float64(dst.B)*(1-a)),
		A: uint8(float64(col.A) + float64(dst.A)*(1-a)),
	}
	c.img.SetRGBA(x, y, out)
}

// gradient fills a rounded rectangle with a diagonal gradient. The corners
// outside the radius stay clear.
func (c *canvas) gradient(x0, y0, x1, y1, r float64, from, to color.RGBA) {
	for y := int(y0 * float64(c.n)); y <= int(y1*float64(c.n)); y++ {
		for x := int(x0 * float64(c.n)); x <= int(x1*float64(c.n)); x++ {
			fx, fy := float64(x)/float64(c.n), float64(y)/float64(c.n)
			if !insideRoundedRect(fx, fy, x0, y0, x1, y1, r) {
				continue
			}
			t := ((fx - x0) + (fy - y0)) / ((x1 - x0) + (y1 - y0))
			c.img.SetRGBA(x, y, color.RGBA{
				R: uint8(float64(from.R) + t*float64(int(to.R)-int(from.R))),
				G: uint8(float64(from.G) + t*float64(int(to.G)-int(from.G))),
				B: uint8(float64(from.B) + t*float64(int(to.B)-int(from.B))),
				A: 255,
			})
		}
	}
}

func insideRoundedRect(x, y, x0, y0, x1, y1, r float64) bool {
	if x < x0 || x > x1 || y < y0 || y > y1 {
		return false
	}
	cx := math.Max(x0+r, math.Min(x, x1-r))
	cy := math.Max(y0+r, math.Min(y, y1-r))
	dx, dy := x-cx, y-cy
	return dx*dx+dy*dy <= r*r
}

func (c *canvas) roundedRect(x0, y0, x1, y1, r float64, col color.NRGBA) {
	for y := int(y0 * float64(c.n)); y <= int(y1*float64(c.n)); y++ {
		for x := int(x0 * float64(c.n)); x <= int(x1*float64(c.n)); x++ {
			fx, fy := float64(x)/float64(c.n), float64(y)/float64(c.n)
			if insideRoundedRect(fx, fy, x0, y0, x1, y1, r) {
				c.blend(x, y, col)
			}
		}
	}
}

func (c *canvas) polygon(points [][2]float64, col color.NRGBA) {
	minX, minY := 1.0, 1.0
	maxX, maxY := 0.0, 0.0
	for _, p := range points {
		minX, minY = math.Min(minX, p[0]), math.Min(minY, p[1])
		maxX, maxY = math.Max(maxX, p[0]), math.Max(maxY, p[1])
	}
	for y := int(minY * float64(c.n)); y <= int(maxY*float64(c.n)); y++ {
		for x := int(minX * float64(c.n)); x <= int(maxX*float64(c.n)); x++ {
			fx, fy := float64(x)/float64(c.n), float64(y)/float64(c.n)
			if pointInPolygon(fx, fy, points) {
				c.blend(x, y, col)
			}
		}
	}
}

func pointInPolygon(x, y float64, points [][2]float64) bool {
	inside := false
	for i, j := 0, len(points)-1; i < len(points); j, i = i, i+1 {
		xi, yi := points[i][0], points[i][1]
		xj, yj := points[j][0], points[j][1]
		if (yi > y) != (yj > y) && x < (xj-xi)*(y-yi)/(yj-yi)+xi {
			inside = !inside
		}
	}
	return inside
}

// mark draws a pushpin: a flat head and one tapered body that ends in a
// needle.
func (c *canvas) mark(col color.NRGBA, weight, tip float64) {
	headHalf := 0.20 * weight
	bodyHalf := 0.058 * weight
	cx := 0.5
	c.roundedRect(cx-headHalf, 0.245, cx+headHalf, 0.325, 0.030, col) // head
	c.polygon([][2]float64{                                           // body and needle: a cone
		{cx - bodyHalf, 0.310},
		{cx + bodyHalf, 0.310},
		{cx, tip},
	}, col)
}

// rotate turns the image by deg degrees around its center, in its own size.
func rotate(src *image.RGBA, deg float64) *image.RGBA {
	n := src.Bounds().Dx()
	out := image.NewRGBA(src.Bounds())
	rad := deg * math.Pi / 180
	cos, sin := math.Cos(rad), math.Sin(rad)
	half := float64(n) / 2
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			sx := cos*(float64(x)-half) + sin*(float64(y)-half) + half
			sy := -sin*(float64(x)-half) + cos*(float64(y)-half) + half
			out.SetRGBA(x, y, bilinear(src, sx, sy))
		}
	}
	return out
}

// bilinear samples the premultiplied image at a point outside the edges as
// transparent.
func bilinear(img *image.RGBA, x, y float64) color.RGBA {
	if x < 0 || y < 0 || x >= float64(img.Bounds().Dx()) || y >= float64(img.Bounds().Dy()) {
		return color.RGBA{}
	}
	x0, y0 := int(x), int(y)
	x1, y1 := min(x0+1, img.Bounds().Dx()-1), min(y0+1, img.Bounds().Dy()-1)
	fx, fy := x-float64(x0), y-float64(y0)
	p00, p10 := img.RGBAAt(x0, y0), img.RGBAAt(x1, y0)
	p01, p11 := img.RGBAAt(x0, y1), img.RGBAAt(x1, y1)
	mix := func(a, b float64, t float64) float64 { return a*(1-t) + b*t }
	at := func(p color.RGBA, ch int) float64 {
		switch ch {
		case 0:
			return float64(p.R)
		case 1:
			return float64(p.G)
		case 2:
			return float64(p.B)
		}
		return float64(p.A)
	}
	var out color.RGBA
	vals := make([]uint8, 4)
	for ch := 0; ch < 4; ch++ {
		top := mix(at(p00, ch), at(p10, ch), fx)
		bottom := mix(at(p01, ch), at(p11, ch), fx)
		vals[ch] = uint8(mix(top, bottom, fy) + 0.5)
	}
	out = color.RGBA{R: vals[0], G: vals[1], B: vals[2], A: vals[3]}
	return out
}

// stamp draws the mark rotated on the canvas, with a soft shadow when asked.
func (c *canvas) stamp(deg float64, col color.NRGBA, scale, weight, tip float64) {
	layer := newCanvas(c.n)
	layer.mark(col, weight, tip)
	rotated := rotate(&layer.img, deg)
	// Move the mark so that its box is centered: a rotation about the canvas
	// center would leave a short mark off-center.
	minX, minY, maxX, maxY := c.n, c.n, -1, -1
	for y := 0; y < c.n; y++ {
		for x := 0; x < c.n; x++ {
			if rotated.RGBAAt(x, y).A > 0 {
				minX, minY = min(minX, x), min(minY, y)
				maxX, maxY = max(maxX, x), max(maxY, y)
			}
		}
	}
	shiftX := (c.n/2 - (minX+maxX)/2)
	shiftY := (c.n/2 - (minY+maxY)/2)
	rotated = shifted(rotated, shiftX, shiftY)
	// Scale the rotated layer around its center by compositing it smaller.
	for y := 0; y < c.n; y++ {
		for x := 0; x < c.n; x++ {
			dx := (float64(x) - float64(c.n)/2) / scale
			dy := (float64(y) - float64(c.n)/2) / scale
			sx := int(dx + float64(c.n)/2)
			sy := int(dy + float64(c.n)/2)
			p := rotated.RGBAAt(clamp(sx, c.n), clamp(sy, c.n))
			if p.A == 0 {
				continue
			}
			c.blend(x, y, color.NRGBA{col.R, col.G, col.B, uint8(uint32(p.A) * uint32(col.A) / 255)})
		}
	}
}

// shifted moves an image by dx, dy pixels.
func shifted(img *image.RGBA, dx, dy int) *image.RGBA {
	n := img.Bounds().Dx()
	out := image.NewRGBA(img.Bounds())
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			sx, sy := x-dx, y-dy
			if sx < 0 || sy < 0 || sx >= n || sy >= n {
				continue
			}
			out.SetRGBA(x, y, img.RGBAAt(sx, sy))
		}
	}
	return out
}

func clamp(v, n int) int {
	if v < 0 || v >= n {
		return 0
	}
	return v
}

func downsample(src *image.RGBA, factor int) *image.RGBA {
	w, h := src.Bounds().Dx()/factor, src.Bounds().Dy()/factor
	out := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			var r, g, b, a uint32
			for dy := 0; dy < factor; dy++ {
				for dx := 0; dx < factor; dx++ {
					p := src.RGBAAt(x*factor+dx, y*factor+dy)
					r += uint32(p.R) * uint32(p.A) / 255
					g += uint32(p.G) * uint32(p.A) / 255
					b += uint32(p.B) * uint32(p.A) / 255
					a += uint32(p.A)
				}
			}
			n := uint32(factor * factor)
			alpha := uint8(a / n)
			var rr, gg, bb uint8
			if alpha > 0 {
				rr = uint8(uint32(r/n) * 255 / uint32(alpha))
				gg = uint8(uint32(g/n) * 255 / uint32(alpha))
				bb = uint8(uint32(b/n) * 255 / uint32(alpha))
			}
			out.SetRGBA(x, y, color.RGBA{R: rr, G: gg, B: bb, A: alpha})
		}
	}
	return out
}

func write(path string, img *image.RGBA) {
	f, err := os.Create(path)
	if err != nil {
		log.Fatal(err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		log.Fatal(err)
	}
}

func main() {
	// The app icon: a squircle in indigo, the pin in white, pinned into a
	// surface.
	c := newCanvas(1024 * supersample)
	c.gradient(0, 0, 1, 1, 0.225, color.RGBA{67, 56, 202, 255}, color.RGBA{139, 52, 235, 255})
	c.stamp(-14, color.NRGBA{255, 255, 255, 255}, 1.05, 1.0, 0.745)

	write("resources/icon.png", downsample(&c.img, supersample))

	// The menu bar icon: the same pin, black on transparent, bolder so that
	// it reads at 18 points.
	t := newCanvas(64 * 8)
	t.stamp(-10, color.NRGBA{0, 0, 0, 255}, 1.55, 1.10, 0.690)
	write("resources/tray.png", downsample(&t.img, 8))

	// The same pin when the lock is paused: crossed out, as a lock that is
	// off is drawn.
	s := newCanvas(64 * 8)
	s.stamp(-10, color.NRGBA{0, 0, 0, 255}, 1.55, 1.10, 0.690)
	// A diagonal cut from the lower left to the upper right, with a gap
	// around it so that the pin reads under it.
	s.polygon([][2]float64{{0.12, 0.90}, {0.24, 0.98}, {0.90, 0.16}, {0.78, 0.08}},
		color.NRGBA{255, 255, 255, 255})
	s.polygon([][2]float64{{0.16, 0.88}, {0.24, 0.94}, {0.86, 0.18}, {0.78, 0.12}},
		color.NRGBA{0, 0, 0, 255})
	write("resources/tray-struck.png", downsample(&s.img, 8))
}
