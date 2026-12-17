// Package capture holds Tack's persistent screenshot preferences.
package capture

import (
	"encoding/json"
	"path/filepath"
	"strings"
)

type Config struct {
	Shortcut          string `json:"shortcut"`
	PinShortcut       string `json:"pinShortcut"`
	ToggleShortcut    string `json:"toggleShortcut"`
	ShelfShortcut     string `json:"shelfShortcut"`
	QRShortcut        string `json:"qrShortcut"`
	OCRShortcut       string `json:"ocrShortcut"`
	Directory         string `json:"directory"`
	Format            string `json:"format"`
	Prefix            string `json:"prefix"`
	ShelfMode         string `json:"shelfMode"`
	ShelfDisplay      string `json:"shelfDisplay"`
	ShelfCorner       string `json:"shelfCorner"`
	Quality           int    `json:"quality"`
	Scale             int    `json:"scale"`
	Opacity           int    `json:"opacity"`
	Duration          int    `json:"duration"`
	Capacity          int    `json:"capacity"`
	Border            bool   `json:"border"`
	Sound             bool   `json:"sound"`
	DoubleLeftAction  string `json:"doubleLeftAction"`
	SingleRightAction string `json:"singleRightAction"`
	DoubleRightAction string `json:"doubleRightAction"`
	Crosshair         bool   `json:"crosshair"`
	Magnifier         bool   `json:"magnifier"`
	Cursor            bool   `json:"cursor"`
	Hint              bool   `json:"hint"`
	Shadow            bool   `json:"shadow"`
	PinBorder         bool   `json:"pinBorder"`
	PinShadow         bool   `json:"pinShadow"`
	Rounded           bool   `json:"rounded"`
	DoubleClose       bool   `json:"doubleClose"`
	Restore           bool   `json:"restore"`
	Reverse           bool   `json:"reverse"`
	Hover             bool   `json:"hover"`
	RemoveOnDrop      bool   `json:"removeOnDrop"`
}

func validMouseAction(v string) bool {
	switch v {
	case "none", "copy", "save", "copySave", "pin", "cancel":
		return true
	}
	return false
}

func (c *Config) UnmarshalJSON(data []byte) error {
	type alias Config
	var parsed alias
	if err := json.Unmarshal(data, &parsed); err != nil {
		return err
	}
	var legacy struct {
		DoubleCopy   *bool `json:"doubleCopy"`
		DoubleSave   *bool `json:"doubleSave"`
		DoublePin    *bool `json:"doublePin"`
		DoubleRight  *bool `json:"doubleRight"`
		DisableRight *bool `json:"disableRight"`
	}
	_ = json.Unmarshal(data, &legacy)
	if parsed.DoubleLeftAction == "" && (legacy.DoubleCopy != nil || legacy.DoubleSave != nil || legacy.DoublePin != nil) {
		dc := legacy.DoubleCopy != nil && *legacy.DoubleCopy
		ds := legacy.DoubleSave != nil && *legacy.DoubleSave
		dp := legacy.DoublePin != nil && *legacy.DoublePin
		switch {
		case dc && ds:
			parsed.DoubleLeftAction = "copySave"
		case ds:
			parsed.DoubleLeftAction = "save"
		case dp:
			parsed.DoubleLeftAction = "pin"
		case dc:
			parsed.DoubleLeftAction = "copy"
		}
	}
	if parsed.SingleRightAction == "" && parsed.DoubleRightAction == "" && (legacy.DoubleRight != nil || legacy.DisableRight != nil) {
		disable := legacy.DisableRight != nil && *legacy.DisableRight
		double := legacy.DoubleRight != nil && *legacy.DoubleRight
		switch {
		case disable:
			parsed.SingleRightAction = "none"
			parsed.DoubleRightAction = "none"
		case double:
			parsed.SingleRightAction = "none"
			parsed.DoubleRightAction = "cancel"
		default:
			parsed.SingleRightAction = "cancel"
			parsed.DoubleRightAction = "none"
		}
	}
	*c = Config(parsed)
	return nil
}

func DefaultConfig() Config {
	return Config{
		Directory: "~/Pictures/Tack", Prefix: "Tack", Format: "png", Quality: 90,
		Border: true, Sound: true,
		DoubleLeftAction: "copy", SingleRightAction: "none", DoubleRightAction: "cancel",
		Crosshair: true, Magnifier: true, Cursor: true, Hint: true, Scale: 100, Opacity: 100,
		PinShadow: true, DoubleClose: true, ShelfMode: "off", ShelfCorner: "topRight", Duration: 60, Capacity: 10,
	}
}

func NormalizeConfig(c Config) Config {
	if c == (Config{}) {
		return DefaultConfig()
	}
	if c.Format != "jpeg" {
		c.Format = "png"
	}
	switch c.ShelfCorner {
	case "topLeft", "bottomLeft", "bottomRight", "topRight":
	default:
		c.ShelfCorner = "topRight"
	}
	switch c.ShelfMode {
	case "preview", "mini", "off", "hanging":
	default:
		c.ShelfMode = DefaultConfig().ShelfMode
	}
	if !validMouseAction(c.DoubleLeftAction) {
		c.DoubleLeftAction = "copy"
	}
	if !validMouseAction(c.SingleRightAction) {
		c.SingleRightAction = "none"
	}
	if !validMouseAction(c.DoubleRightAction) {
		c.DoubleRightAction = "cancel"
	}
	c.Directory = strings.TrimSpace(c.Directory)
	if !filepath.IsAbs(c.Directory) && !strings.HasPrefix(c.Directory, "~/") {
		c.Directory = DefaultConfig().Directory
	}
	c.Prefix = strings.TrimSpace(c.Prefix)
	if c.Prefix == "" || strings.ContainsAny(c.Prefix, "/:\x00") {
		c.Prefix = "Tack"
	}
	c.Scale = max(10, min(400, c.Scale))
	c.Opacity = max(10, min(100, c.Opacity))
	c.Capacity = max(1, min(50, c.Capacity))
	c.Duration = max(0, min(86400, c.Duration))
	c.Quality = max(1, min(100, c.Quality))
	return c
}
