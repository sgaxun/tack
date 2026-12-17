package tis

import (
	"maps"
	"slices"
	"sort"
	"strings"
)

const (
	ModeOff    = "off"
	ModeLock   = "lock"
	ModePerApp = "per_app"

	FallbackDefault = "default"
	FallbackKeep    = "keep"

	HUDTriggerAll = "all"
	HUDTriggerApp = "app"

	HUDPosCursor = "cursor"
	HUDPosBottom = "bottom"

	maxMemoryEntries = 200
)

// AppRule binds a specific application bundle ID to an input source ID.
type AppRule struct {
	BundleID string `json:"bundleId"`
	Name     string `json:"name"`
	SourceID string `json:"sourceId"`
}

// HUDConfig configures the floating input source indicator.
type HUDConfig struct {
	Enabled  bool   `json:"enabled"`
	Trigger  string `json:"trigger,omitempty"`
	Position string `json:"position,omitempty"`
}

// Config holds the user's input source switching, per-app rules, auto-memory,
// and HUD preferences.
type Config struct {
	Mode                 string            `json:"mode,omitempty"`
	LastActiveMode       string            `json:"lastActiveMode,omitempty"`
	Fallback             string            `json:"fallback,omitempty"`
	RememberUnconfigured *bool             `json:"rememberUnconfigured,omitempty"`
	Rules                []AppRule         `json:"rules,omitempty"`
	Memory               map[string]string `json:"memory,omitempty"`
	HUD                  HUDConfig         `json:"hud,omitempty"`
}

// EffectiveMode returns a valid mode constant, defaulting to ModeOff.
func (c Config) EffectiveMode() string {
	switch c.Mode {
	case ModeOff, ModeLock, ModePerApp:
		return c.Mode
	default:
		return ModeOff
	}
}

// EffectiveLastActiveMode returns the last active mode, defaulting to ModeLock.
func (c Config) EffectiveLastActiveMode() string {
	if c.LastActiveMode == ModeLock || c.LastActiveMode == ModePerApp {
		return c.LastActiveMode
	}
	return ModeLock
}

// RememberEnabled reports whether unconfigured apps remember their last
// manually selected input source. Defaults to true when unset.
func (c Config) RememberEnabled() bool {
	if c.RememberUnconfigured == nil {
		return true
	}
	return *c.RememberUnconfigured
}

// Clone returns a deep copy of Config so callers cannot share mutable slices,
// maps, or pointers across goroutines.
func (c Config) Clone() Config {
	out := c
	if c.RememberUnconfigured != nil {
		v := *c.RememberUnconfigured
		out.RememberUnconfigured = &v
	}
	if len(c.Rules) > 0 {
		out.Rules = slices.Clone(c.Rules)
	} else {
		out.Rules = nil
	}
	if len(c.Memory) > 0 {
		out.Memory = maps.Clone(c.Memory)
	} else {
		out.Memory = nil
	}
	return out
}

// Normalize returns a cleaned copy of c with defaults applied and legacyLocked
// migrated when Mode is empty or invalid.
func (c Config) Normalize(legacyLocked bool) Config {
	out := c.Clone()
	switch out.Mode {
	case ModeOff, ModeLock, ModePerApp:
	default:
		if legacyLocked {
			out.Mode = ModeLock
		} else {
			out.Mode = ModeOff
		}
	}

	if out.LastActiveMode != ModeLock && out.LastActiveMode != ModePerApp {
		if out.Mode == ModeLock || out.Mode == ModePerApp {
			out.LastActiveMode = out.Mode
		} else {
			out.LastActiveMode = ModeLock
		}
	}

	if out.Fallback != FallbackKeep {
		out.Fallback = FallbackDefault
	}
	if out.HUD.Trigger != HUDTriggerApp {
		out.HUD.Trigger = HUDTriggerAll
	}
	if out.HUD.Position != HUDPosBottom {
		out.HUD.Position = HUDPosCursor
	}

	if len(out.Rules) > 0 {
		dedup := make([]AppRule, 0, len(out.Rules))
		idxByID := make(map[string]int, len(out.Rules))
		for _, r := range out.Rules {
			r.BundleID = strings.TrimSpace(r.BundleID)
			r.Name = strings.TrimSpace(r.Name)
			r.SourceID = strings.TrimSpace(r.SourceID)
			if r.BundleID == "" || r.SourceID == "" {
				continue
			}
			if idx, ok := idxByID[r.BundleID]; ok {
				dedup[idx] = r
			} else {
				idxByID[r.BundleID] = len(dedup)
				dedup = append(dedup, r)
			}
		}
		if len(dedup) == 0 {
			out.Rules = nil
		} else {
			out.Rules = dedup
		}
	} else {
		out.Rules = nil
	}

	if len(out.Memory) > 0 {
		cleaned := make(map[string]string, len(out.Memory))
		for k, v := range out.Memory {
			k = strings.TrimSpace(k)
			v = strings.TrimSpace(v)
			if k == "" || v == "" {
				continue
			}
			cleaned[k] = v
		}
		if len(cleaned) > maxMemoryEntries {
			keys := make([]string, 0, len(cleaned))
			for k := range cleaned {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			for _, k := range keys[maxMemoryEntries:] {
				delete(cleaned, k)
			}
		}
		if len(cleaned) == 0 {
			out.Memory = nil
		} else {
			out.Memory = cleaned
		}
	} else {
		out.Memory = nil
	}

	return out
}

// HasRule reports whether an explicit AppRule exists for bundleID.
func (c Config) HasRule(bundleID string) bool {
	bundleID = strings.TrimSpace(bundleID)
	if bundleID == "" {
		return false
	}
	for _, r := range c.Rules {
		if strings.TrimSpace(r.BundleID) == bundleID && strings.TrimSpace(r.SourceID) != "" {
			return true
		}
	}
	return false
}

// ResolveTarget returns the input source ID to switch to for bundleID using the
// 3-tier priority: explicit rule -> remembered source -> default lockedID.
func (c Config) ResolveTarget(bundleID, lockedID string) (target string, shouldSwitch bool) {
	bundleID = strings.TrimSpace(bundleID)
	lockedID = strings.TrimSpace(lockedID)
	if bundleID != "" {
		for _, r := range c.Rules {
			if strings.TrimSpace(r.BundleID) == bundleID {
				if src := strings.TrimSpace(r.SourceID); src != "" {
					return src, true
				}
			}
		}
		if c.RememberEnabled() && len(c.Memory) > 0 {
			if mem := strings.TrimSpace(c.Memory[bundleID]); mem != "" {
				return mem, true
			}
		}
	}
	if c.Fallback != FallbackKeep && lockedID != "" {
		return lockedID, true
	}
	return "", false
}

// ShortLabel returns a concise HUD label derived from an input source's name
// (or the last non-empty segment of id when name is empty), stripping common
// redundant suffixes without collapsing distinct IMEs into generic badges.
func ShortLabel(id, name string) string {
	orig := strings.TrimSpace(name)
	if orig == "" {
		orig = lastNonEmptySegment(strings.TrimSpace(id))
	}
	if orig == "" {
		return ""
	}
	short := orig
	lower := strings.ToLower(short)
	for _, suf := range []string{"输入法", " input method", " ime"} {
		if strings.HasSuffix(lower, suf) {
			short = strings.TrimSpace(short[:len(short)-len(suf)])
			lower = strings.ToLower(short)
		}
	}
	if short == "" {
		return orig
	}
	return short
}

func lastNonEmptySegment(id string) string {
	parts := strings.Split(id, ".")
	for i := len(parts) - 1; i >= 0; i-- {
		if seg := strings.TrimSpace(parts[i]); seg != "" {
			return seg
		}
	}
	return ""
}
