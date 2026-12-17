package main

import (
	"context"
	"fmt"
	"math"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/egoist/mygo/ui"

	"tack/internal/battery"
	gesturemod "tack/modules/gesture"
)

func formatDisplayResLabel(w, h int, hiDPI bool) string {
	if w <= 0 || h <= 0 {
		return "未知"
	}
	if hiDPI {
		return fmt.Sprintf("%d×%d (HiDPI)", w, h)
	}
	return fmt.Sprintf("%d×%d", w, h)
}

func formatDisplayHzLabel(hz float64) string {
	if hz <= 0 {
		return "默认"
	}
	return fmt.Sprintf("%.0f Hz", math.Round(hz))
}

func computeDisplayCanvasRects(list []gesturemod.DisplayInfo, dragOrigins map[uint32][2]int, bounds ui.Rect) (map[uint32]ui.Rect, float32) {
	out := make(map[uint32]ui.Rect, len(list))
	if len(list) == 0 || bounds.W <= 32 || bounds.H <= 32 {
		return out, 1
	}
	type vRect struct {
		id         uint32
		x, y, w, h float64
	}
	var vRects []vRect
	maxEnabledRight := 0.0
	hasEnabled := false
	for _, d := range list {
		if d.Enabled && d.Width > 0 && d.Height > 0 {
			hasEnabled = true
			ox := d.OriginX
			if pos, ok := dragOrigins[d.DisplayID]; ok {
				ox = pos[0]
			}
			r := float64(ox + d.Width)
			if r > maxEnabledRight {
				maxEnabledRight = r
			}
		}
	}
	disabledOffsetX := 0.0
	if hasEnabled {
		disabledOffsetX = maxEnabledRight + 160
	}
	for _, d := range list {
		if d.Enabled && d.Width > 0 && d.Height > 0 {
			ox, oy := d.OriginX, d.OriginY
			if pos, ok := dragOrigins[d.DisplayID]; ok {
				ox, oy = pos[0], pos[1]
			}
			vRects = append(vRects, vRect{id: d.DisplayID, x: float64(ox), y: float64(oy), w: float64(d.Width), h: float64(d.Height)})
		} else {
			w, h := 1280.0, 800.0
			vRects = append(vRects, vRect{id: d.DisplayID, x: disabledOffsetX, y: 0, w: w, h: h})
			disabledOffsetX += w + 120
		}
	}

	minX, minY := vRects[0].x, vRects[0].y
	maxX, maxY := vRects[0].x+vRects[0].w, vRects[0].y+vRects[0].h
	for _, vr := range vRects[1:] {
		if vr.x < minX {
			minX = vr.x
		}
		if vr.y < minY {
			minY = vr.y
		}
		if vr.x+vr.w > maxX {
			maxX = vr.x + vr.w
		}
		if vr.y+vr.h > maxY {
			maxY = vr.y + vr.h
		}
	}

	totalW := maxX - minX
	totalH := maxY - minY
	if totalW <= 0 {
		totalW = 1
	}
	if totalH <= 0 {
		totalH = 1
	}
	pad := 18.0
	scaleX := (float64(bounds.W) - 2*pad) / totalW
	scaleY := (float64(bounds.H) - 2*pad) / totalH
	scale := scaleX
	if scaleY < scale {
		scale = scaleY
	}
	if scale <= 0 {
		scale = 0.05
	}
	offsetX := float64(bounds.X) + (float64(bounds.W)-totalW*scale)/2 - minX*scale
	offsetY := float64(bounds.Y) + (float64(bounds.H)-totalH*scale)/2 - minY*scale

	for _, vr := range vRects {
		out[vr.id] = ui.Rect{
			X: float32(offsetX + vr.x*scale),
			Y: float32(offsetY + vr.y*scale),
			W: float32(math.Max(28, vr.w*scale)),
			H: float32(math.Max(20, vr.h*scale)),
		}
	}
	return out, float32(scale)
}

func snapDisplayOrigin(dragID uint32, ox, oy int, list []gesturemod.DisplayInfo) (int, int) {
	var dragW, dragH int
	for _, d := range list {
		if d.DisplayID == dragID {
			dragW, dragH = d.Width, d.Height
			break
		}
	}
	if dragW <= 0 || dragH <= 0 {
		return ox, oy
	}
	const snapThresh = 60
	bestX, bestY := ox, oy
	bestDX, bestDY := snapThresh+1, snapThresh+1

	for _, other := range list {
		if !other.Enabled || other.DisplayID == dragID || other.Width <= 0 || other.Height <= 0 {
			continue
		}
		xCandidates := []int{
			other.OriginX,
			other.OriginX + other.Width,
			other.OriginX - dragW,
			other.OriginX + other.Width - dragW,
		}
		for _, cx := range xCandidates {
			if diff := absInt(ox - cx); diff < bestDX {
				bestDX = diff
				bestX = cx
			}
		}
		yCandidates := []int{
			other.OriginY,
			other.OriginY + other.Height,
			other.OriginY - dragH,
			other.OriginY + other.Height - dragH,
		}
		for _, cy := range yCandidates {
			if diff := absInt(oy - cy); diff < bestDY {
				bestDY = diff
				bestY = cy
			}
		}
	}
	return bestX, bestY
}

func absInt(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

var conflictingMouseProcessMap = map[string]string{
	"logioptionsplus_agent": "Logi Options+",
	"logioptionsplus":       "Logi Options+",
	"logimgrdaemon":         "Logitech Options",
	"logi options":          "Logitech Options",
	"logitech options":      "Logitech Options",
	"lghub_agent":           "Logitech G HUB",
	"lghub":                 "Logitech G HUB",
	"mac mouse fix helper":  "Mac Mouse Fix",
	"mac mouse fix":         "Mac Mouse Fix",
	"bettermouse":           "BetterMouse",
	"linearmouse":           "LinearMouse",
	"mos":                   "Mos",
	"steermouse":            "SteerMouse",
	"steermousemanager":     "SteerMouse",
	"bettertouchtool":       "BetterTouchTool",
	"karabiner_grabber":     "Karabiner-Elements",
	"karabiner-elements":    "Karabiner-Elements",
}

func parseConflictingMouseApps(psOutput string) []string {
	seen := make(map[string]bool)
	var out []string
	for _, rawLine := range strings.Split(psOutput, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" {
			continue
		}
		base := strings.ToLower(filepath.Base(line))
		if name, ok := conflictingMouseProcessMap[base]; ok && !seen[name] {
			seen[name] = true
			out = append(out, name)
		}
	}
	return out
}

func detectConflictingMouseApps() []string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "ps", "-Axo", "comm=").Output()
	if err != nil {
		return nil
	}
	return parseConflictingMouseApps(string(out))
}

func magSafeLEDToIdx(mode string) int {
	switch mode {
	case battery.MagSafeLEDAuto:
		return 1
	case battery.MagSafeLEDGreen:
		return 2
	case battery.MagSafeLEDAmber:
		return 3
	case battery.MagSafeLEDOff:
		return 4
	default:
		return 0
	}
}

func idxToMagSafeLED(idx int) string {
	switch idx {
	case 1:
		return battery.MagSafeLEDAuto
	case 2:
		return battery.MagSafeLEDGreen
	case 3:
		return battery.MagSafeLEDAmber
	case 4:
		return battery.MagSafeLEDOff
	default:
		return battery.MagSafeLEDSystem
	}
}

func calRemindToIdx(days int) int {
	switch days {
	case 14:
		return 1
	case 30:
		return 2
	case 60:
		return 3
	default:
		return 0
	}
}

func idxToCalRemind(idx int) int {
	switch idx {
	case 1:
		return 14
	case 2:
		return 30
	case 3:
		return 60
	default:
		return 0
	}
}

func multiLockModeToIdx(mode string) int {
	switch mode {
	case "primary_only":
		return 1
	case "all_away":
		return 2
	default:
		return 0
	}
}

func idxToMultiLockMode(idx int) string {
	switch idx {
	case 1:
		return "primary_only"
	case 2:
		return "all_away"
	default:
		return "any_present"
	}
}
