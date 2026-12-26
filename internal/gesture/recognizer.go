package gesture

import "math"

// Point represents a 2D coordinate with top-left origin (Y increasing downward).
type Point struct {
	X float64
	Y float64
}

type leg struct {
	dir    Dir
	dx     float64
	dy     float64
	angle  float64 // degrees in [0, 360)
	length float64
}

const (
	minSampleStepPt  = 10.0
	minTotalLenPt    = 12.0
	minSegmentAbsPt  = 16.0
	minSegmentRatio  = 0.16
	maxPatternDirs           = 4
	maxAngleDiffDeg          = 36.0 // strictly < 45 deg so adjacent 8-dir templates never collide
	maxSingleLegAngleDiffDeg = 32.0 // allows slightly skewed cardinal strokes without matching 45-deg diagonals
)

// Recognize converts a raw pointer stroke into a sequence of up to 4 quantized
// directions, preserving the stroke endpoint and filtering jitter/rounded corners.
func Recognize(points []Point) []Dir {
	legs := extractLegs(points)
	if len(legs) == 0 {
		return nil
	}
	return legsToDirs(legs)
}

// MatchPoints matches a raw pointer stroke against enabled rules.
// It first tries exact direction-sequence matching, then falls back to angular
// matching for multi-segment gestures (e.g. narrow-angle '<' strokes).
func MatchPoints(rules []Rule, points []Point) (Rule, []Dir, bool) {
	legs := extractLegs(points)
	if len(legs) == 0 {
		return Rule{}, nil, false
	}
	pattern := legsToDirs(legs)
	if r, ok := Match(rules, pattern); ok {
		return r, pattern, true
	}

	maxDiff := maxAngleDiffDeg
	if len(legs) == 1 {
		maxDiff = maxSingleLegAngleDiffDeg
	}

	var (
		bestRule  Rule
		bestScore float64
		found     bool
	)
	for _, r := range rules {
		if !r.Enabled || RuleTrigger(r) != TriggerStroke || len(r.Pattern) != len(legs) {
			continue
		}
		score := 0.0
		ok := true
		for i, targetDir := range r.Pattern {
			diff := angleDiffDeg(legs[i].angle, dirAngleDeg(targetDir))
			if diff > maxDiff {
				ok = false
				break
			}
			score += diff * diff
		}
		if ok && (!found || score < bestScore) {
			bestRule = r
			bestScore = score
			found = true
		}
	}
	if found {
		return bestRule, bestRule.Pattern, true
	}
	return Rule{}, pattern, false
}

func extractLegs(points []Point) []leg {
	if len(points) < 2 {
		return nil
	}

	const (
		minSampleStepSq = minSampleStepPt * minSampleStepPt
		minEndStepSq    = 1.0
	)
	filtered := make([]Point, 0, len(points))
	filtered = append(filtered, points[0])
	last := points[0]
	for _, p := range points[1:] {
		dx, dy := p.X-last.X, p.Y-last.Y
		if dx*dx+dy*dy >= minSampleStepSq {
			filtered = append(filtered, p)
			last = p
		}
	}
	// Always preserve the final endpoint so short trailing strokes aren't clipped.
	end := points[len(points)-1]
	if dx, dy := end.X-last.X, end.Y-last.Y; dx*dx+dy*dy > minEndStepSq {
		filtered = append(filtered, end)
	}
	if len(filtered) < 2 {
		return nil
	}

	var totalLen float64
	for i := 1; i < len(filtered); i++ {
		dx := filtered[i].X - filtered[i-1].X
		dy := filtered[i].Y - filtered[i-1].Y
		totalLen += math.Sqrt(dx*dx + dy*dy)
	}
	if totalLen < minTotalLenPt {
		return nil
	}

	eps := math.Max(14.0, 0.07*totalLen)
	verts := rdpSimplify(filtered, eps)
	if len(verts) < 2 {
		return nil
	}

	legs := make([]leg, 0, len(verts)-1)
	for i := 1; i < len(verts); i++ {
		dx := verts[i].X - verts[i-1].X
		dy := verts[i].Y - verts[i-1].Y
		if dx == 0 && dy == 0 {
			continue
		}
		legs = append(legs, makeLeg(dx, dy))
	}
	if len(legs) == 0 {
		return nil
	}

	legs = mergeAdjacentLegs(legs)
	minSegLen := math.Max(minSegmentAbsPt, minSegmentRatio*totalLen)
	for pass := 0; pass < 2; pass++ {
		legs = pruneShortLegs(legs, minSegLen)
		legs = mergeAdjacentLegs(legs)
	}

	if len(legs) == 0 || len(legs) > maxPatternDirs {
		return nil
	}
	return legs
}

func makeLeg(dx, dy float64) leg {
	deg := math.Atan2(dy, dx) * 180.0 / math.Pi
	if deg < 0 {
		deg += 360.0
	}
	return leg{
		dir:    quantizeAngle(deg),
		dx:     dx,
		dy:     dy,
		angle:  deg,
		length: math.Sqrt(dx*dx + dy*dy),
	}
}

func legsToDirs(legs []leg) []Dir {
	out := make([]Dir, len(legs))
	for i, l := range legs {
		out[i] = l.dir
	}
	return out
}

func rdpSimplify(pts []Point, epsilon float64) []Point {
	n := len(pts)
	if n <= 2 {
		return pts
	}
	var keepBuf [128]bool
	var keep []bool
	if n <= len(keepBuf) {
		keep = keepBuf[:n]
	} else {
		keep = make([]bool, n)
	}
	keep[0] = true
	keep[n-1] = true

	epsSq := epsilon * epsilon
	var stackBuf [32][2]int
	stack := append(stackBuf[:0], [2]int{0, n - 1})

	for len(stack) > 0 {
		span := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		start, end := span[0], span[1]
		if end-start <= 1 {
			continue
		}
		a, b := pts[start], pts[end]
		dx := b.X - a.X
		dy := b.Y - a.Y
		lenSq := dx*dx + dy*dy

		maxScore := -1.0
		idx := 0
		if lenSq == 0 {
			for i := start + 1; i < end; i++ {
				px, py := pts[i].X-a.X, pts[i].Y-a.Y
				dSq := px*px + py*py
				if dSq > maxScore {
					maxScore = dSq
					idx = i
				}
			}
			if maxScore > epsSq {
				keep[idx] = true
				stack = append(stack, [2]int{idx, end}, [2]int{start, idx})
			}
		} else {
			for i := start + 1; i < end; i++ {
				c := dx*(a.Y-pts[i].Y) - (a.X-pts[i].X)*dy
				cSq := c * c
				if cSq > maxScore {
					maxScore = cSq
					idx = i
				}
			}
			if maxScore > epsSq*lenSq {
				keep[idx] = true
				stack = append(stack, [2]int{idx, end}, [2]int{start, idx})
			}
		}
	}

	out := pts[:0]
	for i := 0; i < n; i++ {
		if keep[i] {
			out = append(out, pts[i])
		}
	}
	return out
}

func quantizeAngle(deg float64) Dir {
	sector := int(math.Floor((deg+22.5)/45.0)) % 8
	switch sector {
	case 0:
		return DirR
	case 1:
		return DirDR
	case 2:
		return DirD
	case 3:
		return DirDL
	case 4:
		return DirL
	case 5:
		return DirUL
	case 6:
		return DirU
	case 7:
		return DirUR
	default:
		return DirR
	}
}

func dirAngleDeg(d Dir) float64 {
	switch d {
	case DirR:
		return 0
	case DirDR:
		return 45
	case DirD:
		return 90
	case DirDL:
		return 135
	case DirL:
		return 180
	case DirUL:
		return 225
	case DirU:
		return 270
	case DirUR:
		return 315
	default:
		return 0
	}
}

func angleDiffDeg(a, b float64) float64 {
	d := math.Abs(a - b)
	if d > 180 {
		d = 360 - d
	}
	return d
}

func mergeAdjacentLegs(legs []leg) []leg {
	if len(legs) <= 1 {
		return legs
	}
	merged := make([]leg, 0, len(legs))
	for _, l := range legs {
		if n := len(merged); n > 0 && merged[n-1].dir == l.dir {
			merged[n-1] = makeLeg(merged[n-1].dx+l.dx, merged[n-1].dy+l.dy)
		} else {
			merged = append(merged, l)
		}
	}
	return merged
}

func pruneShortLegs(legs []leg, minLen float64) []leg {
	if len(legs) <= 1 {
		return legs
	}
	hasLong := false
	for _, l := range legs {
		if l.length >= minLen {
			hasLong = true
			break
		}
	}
	if !hasLong {
		return legs
	}
	pruned := make([]leg, 0, len(legs))
	for _, l := range legs {
		if l.length >= minLen {
			pruned = append(pruned, l)
		}
	}
	return pruned
}

// Match returns the first enabled stroke rule whose pattern matches pattern.
func Match(rules []Rule, pattern []Dir) (Rule, bool) {
	if len(pattern) == 0 {
		return Rule{}, false
	}
	for _, r := range rules {
		if r.Enabled && RuleTrigger(r) == TriggerStroke && PatternEqual(r.Pattern, pattern) {
			return r, true
		}
	}
	return Rule{}, false
}

// MatchPointsForApp matches a raw pointer stroke for bundleID first, falling
// back to global rules (AppBundleID == "").
func MatchPointsForApp(rules []Rule, points []Point, bundleID string) (Rule, []Dir, bool) {
	if bundleID != "" {
		appRules := make([]Rule, 0)
		for _, r := range rules {
			if r.Enabled && RuleTrigger(r) == TriggerStroke && r.AppBundleID == bundleID {
				appRules = append(appRules, r)
			}
		}
		if len(appRules) > 0 {
			if r, pat, ok := MatchPoints(appRules, points); ok {
				return r, pat, true
			}
		}
	}
	globalRules := make([]Rule, 0, len(rules))
	for _, r := range rules {
		if r.Enabled && RuleTrigger(r) == TriggerStroke && r.AppBundleID == "" {
			globalRules = append(globalRules, r)
		}
	}
	return MatchPoints(globalRules, points)
}

// MatchWheelForApp matches a scroll-wheel trigger for bundleID first, falling
// back to global rules.
func MatchWheelForApp(rules []Rule, trigger TriggerType, bundleID string) (Rule, bool) {
	if trigger != TriggerWheelUp && trigger != TriggerWheelDown {
		return Rule{}, false
	}
	if bundleID != "" {
		for _, r := range rules {
			if r.Enabled && RuleTrigger(r) == trigger && r.AppBundleID == bundleID {
				return r, true
			}
		}
	}
	for _, r := range rules {
		if r.Enabled && RuleTrigger(r) == trigger && r.AppBundleID == "" {
			return r, true
		}
	}
	return Rule{}, false
}

// FindConflict returns the first enabled global stroke rule other than excludeID
// whose pattern matches pattern.
func FindConflict(rules []Rule, excludeID string, pattern []Dir) (Rule, bool) {
	return FindRuleConflict(rules, excludeID, "", TriggerStroke, pattern)
}

// FindRuleConflict returns the first enabled rule other than excludeID in the
// same appBundleID scope and trigger type that conflicts with pattern.
func FindRuleConflict(rules []Rule, excludeID, appBundleID string, trigger TriggerType, pattern []Dir) (Rule, bool) {
	if trigger == "" {
		trigger = TriggerStroke
	}
	if trigger == TriggerStroke && len(pattern) == 0 {
		return Rule{}, false
	}
	for _, r := range rules {
		if !r.Enabled || r.ID == excludeID || r.AppBundleID != appBundleID || RuleTrigger(r) != trigger {
			continue
		}
		if trigger == TriggerStroke {
			if PatternEqual(r.Pattern, pattern) {
				return r, true
			}
		} else {
			return r, true
		}
	}
	return Rule{}, false
}
