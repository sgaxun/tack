package main

import (
	"fmt"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

const (
	settingsDisabledOpacity = float32(0.45)
	settingsMasterWidth     = float32(228)
	settingsMonoFamily      = "SF Mono, Menlo, monospace"
)

var (
	settingsAccentTint    = s.Palette.Accent.Alpha(0.14)
	settingsAccentBorder  = s.Palette.Accent.Alpha(0.35)
	settingsFlatRowBg     = s.LightDark(s.RGBA(0, 0, 0, 0.04), s.RGBA(255, 255, 255, 0.03))
	settingsChipBg        = s.LightDark(s.RGBA(0, 0, 0, 0.07), s.RGBA(255, 255, 255, 0.08))
	settingsWarningTint   = s.LightDark(s.RGBA(217, 119, 6, 0.12), s.RGBA(245, 158, 11, 0.14))
	settingsDangerHoverBg = s.LightDark(s.RGBA(220, 38, 38, 0.18), s.RGBA(239, 68, 68, 0.35))
)

// settingsMonoFont returns a style attribute applying the monospace font stack
// for keycodes, percentages, and hardware metrics.
func settingsMonoFont() s.Attr {
	return s.Font(settingsMonoFamily)
}

// settingsPageHeader renders a standard settings page header with a 17px
// semibold title, optional 11.5px muted subtitle, and optional trailing actions.
func settingsPageHeader(title, subtitle string, trailing func()) {
	ui.Row().Style(
		s.Width(s.Fill),
		s.NoShrink(true),
		s.Align(s.Center),
		s.Gap(12),
		s.Padding(0, 2, 4, 2),
	).Children(func() {
		ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
			ui.Text(title).Style(s.FontSize(17), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
			if subtitle != "" {
				ui.Text(subtitle).Style(s.FontSize(11.5), s.TextColor(s.Palette.TextMuted))
			}
		})
		if trailing != nil {
			trailing()
		}
	})
}

// settingsHairline renders a 1px horizontal structural divider.
func settingsHairline() {
	ui.Box().Style(s.Width(s.Fill), s.Height(1), s.NoShrink(true), s.Background(s.Palette.Border))
}

// settingsVerticalHairline renders a 1px vertical structural divider.
func settingsVerticalHairline() {
	ui.Box().Style(s.Width(1), s.Height(s.Fill), s.NoShrink(true), s.Background(s.Palette.Border))
}

// settingsCardRaw renders a single-layer Surface container with 10px radius and
// 1px Border, without a built-in title.
func settingsCardRaw(content func()) {
	ui.Column().Style(
		s.Width(s.Fill),
		s.NoShrink(true),
		s.Background(s.Palette.Surface),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.Border),
		s.Radius(10),
		s.Padding(12, 14),
		s.Gap(10),
	).Children(func() {
		if content != nil {
			content()
		}
	})
}

// settingsCard renders a single-layer Surface section card with an optional
// 13px semibold title.
func settingsCard(title string, content func()) {
	settingsCardRaw(func() {
		if title != "" {
			ui.Text(title).Style(s.FontSize(13), s.FontWeight(s.Semibold), s.TextColor(s.Palette.Text))
		}
		if content != nil {
			content()
		}
	})
}

// settingsRow renders a standard settings row with a 12.5px medium label,
// optional 11px muted description, and right-aligned control slot.
func settingsRow(label, desc string, control func()) {
	ui.Row().Style(
		s.Width(s.Fill),
		s.NoShrink(true),
		s.Align(s.Center),
		s.Gap(12),
	).Children(func() {
		ui.Column().Style(s.Width(0), s.Grow(1), s.Gap(2)).Children(func() {
			ui.Text(label).Style(s.FontSize(12.5), s.FontWeight(s.Medium), s.TextColor(s.Palette.Text))
			if desc != "" {
				ui.Text(desc).Style(s.FontSize(11), s.TextColor(s.Palette.TextMuted))
			}
		})
		if control != nil {
			control()
		}
	})
}

// settingsFlatRow renders a subtle flat-filled internal row inside a card.
func settingsFlatRow(content func()) {
	ui.Row().Style(
		s.Width(s.Fill),
		s.NoShrink(true),
		s.Align(s.Center),
		s.Gap(10),
		s.Background(settingsFlatRowBg),
		s.Radius(8),
		s.Padding(8, 10),
	).Children(func() {
		if content != nil {
			content()
		}
	})
}

// settingsScrollPage renders a full-height flex page with an optional fixed
// header above a scrollable content column.
func settingsScrollPage(header func(), content func()) {
	ui.Column().Style(
		s.Width(s.Fill),
		s.Height(s.Fill),
		s.Grow(1),
		s.MinHeight(0),
		s.Gap(10),
	).Children(func() {
		if header != nil {
			header()
		}
		ui.ScrollView().Style(
			s.Width(s.Fill),
			s.Height(0),
			s.Grow(1),
			s.MinHeight(0),
		).Children(func() {
			ui.Column().Style(s.Width(s.Fill), s.Gap(10)).Children(func() {
				if content != nil {
					content()
				}
			})
		})
	})
}

// settingsMasterDetail renders a full-height two-pane split with a fixed-width
// left pane, a 1px vertical hairline, and a flexible right detail pane.
func settingsMasterDetail(leftWidth float32, left, right func()) {
	if leftWidth <= 0 {
		leftWidth = settingsMasterWidth
	}
	ui.Row().Style(
		s.Width(s.Fill),
		s.Height(0),
		s.Grow(1),
		s.MinHeight(0),
		s.Align(s.Stretch),
		s.Gap(12),
	).Children(func() {
		ui.Column().Style(
			s.Width(leftWidth),
			s.Height(s.Fill),
			s.MinHeight(0),
			s.NoShrink(true),
			s.Gap(8),
		).Children(func() {
			if left != nil {
				left()
			}
		})
		settingsVerticalHairline()
		ui.Column().Style(
			s.Width(0),
			s.Grow(1),
			s.Height(s.Fill),
			s.MinHeight(0),
			s.Gap(10),
		).Children(func() {
			if right != nil {
				right()
			}
		})
	})
}

// settingsWarningBanner renders an amber-tinted warning banner supporting
// static or reactive text and an optional trailing action slot.
func settingsWarningBanner(text any, action func()) {
	ui.Row().Style(
		s.Width(s.Fill),
		s.NoShrink(true),
		s.Align(s.Center),
		s.Gap(10),
		s.Background(settingsWarningTint),
		s.BorderWidth(1),
		s.BorderColor(s.Palette.Warning),
		s.Radius(8),
		s.Padding(8, 12),
	).Children(func() {
		settingsText(text).Style(s.Width(0), s.Grow(1), s.FontSize(12), s.TextColor(s.Palette.Warning))
		if action != nil {
			action()
		}
	})
}

func settingsText(text any) ui.Element {
	switch v := text.(type) {
	case nil:
		return ui.Text("")
	case string:
		return ui.Text(v)
	case func() string:
		return ui.Text(v)
	case *ui.Signal[string]:
		return ui.Text(v)
	case *ui.Memo[string]:
		return ui.Text(v)
	case *ui.Async[string]:
		return ui.Text(v)
	default:
		return ui.Text(fmt.Sprint(v))
	}
}
