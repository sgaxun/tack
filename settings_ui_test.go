package main

import (
	"testing"

	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

func TestSettingsUIPageAndCards(t *testing.T) {
	var trailingClicked bool
	var switchOn = ui.NewSignal(false)

	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Padding(12)).Children(func() {
			settingsScrollPage(
				func() {
					settingsPageHeader("General", "System behavior and shortcuts", func() {
						ui.Button("Reset").OnClick(func() { trailingClicked = true })
					})
				},
				func() {
					settingsCard("Appearance", func() {
						settingsRow("Compact Mode", "Reduce row vertical spacing", func() {
							ui.Switch(switchOn, "Compact Mode")
						})
						settingsHairline()
						settingsFlatRow(func() {
							ui.Text("KEY_A").Style(settingsMonoFont(), s.FontSize(12), s.TextColor(s.Palette.Text))
						})
					})
					settingsCardRaw(func() {
						ui.Text("Raw Card Body").Style(s.FontSize(12.5))
					})
				},
			)
		})
	}, 760, 520)
	defer tt.Close()

	for _, want := range []string{"General", "System behavior and shortcuts", "Reset", "Appearance", "Compact Mode", "Reduce row vertical spacing", "KEY_A", "Raw Card Body"} {
		if !tt.HasText(want) {
			t.Fatalf("missing text %q in %v", want, tt.Texts())
		}
	}

	if err := tt.Click("Reset"); err != nil {
		t.Fatalf("click Reset: %v", err)
	}
	tt.Frame()
	if !trailingClicked {
		t.Fatal("trailing button callback was not invoked")
	}

	if err := tt.Click("Compact Mode"); err != nil {
		t.Fatalf("click Compact Mode: %v", err)
	}
	tt.Frame()
	if !switchOn.Peek() {
		t.Fatal("switch signal did not toggle on")
	}
}

func TestSettingsUIMasterDetailAndWarningBanner(t *testing.T) {
	warnMsg := ui.NewSignal("Permission required")
	var actionClicks int

	tt := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.Padding(12), s.Gap(10)).Children(func() {
			settingsWarningBanner(warnMsg, func() {
				ui.Button("Grant").OnClick(func() { actionClicks++ })
			})
			settingsWarningBanner(func() string { return "Static-like fn warning" }, nil)
			settingsMasterDetail(0,
				func() {
					ui.Text("Device A").Style(s.FontSize(12.5), s.Background(settingsAccentTint))
				},
				func() {
					ui.Text("Detail Pane").Style(s.FontSize(13))
				},
			)
		})
	}, 860, 580)
	defer tt.Close()

	for _, want := range []string{"Permission required", "Grant", "Static-like fn warning", "Device A", "Detail Pane"} {
		if !tt.HasText(want) {
			t.Fatalf("missing text %q in %v", want, tt.Texts())
		}
	}

	if err := tt.Click("Grant"); err != nil {
		t.Fatalf("click Grant: %v", err)
	}
	tt.Frame()
	if actionClicks != 1 {
		t.Fatalf("expected 1 action click, got %d", actionClicks)
	}

	warnMsg.Set("Permission updated")
	tt.Frame()
	if !tt.HasText("Permission updated") {
		t.Fatalf("expected updated reactive warning text, got %v", tt.Texts())
	}
}

func TestSettingsUITokens(t *testing.T) {
	if settingsMasterWidth != 228 {
		t.Fatalf("settingsMasterWidth = %v, want 228", settingsMasterWidth)
	}
	if settingsDisabledOpacity != 0.45 {
		t.Fatalf("settingsDisabledOpacity = %v, want 0.45", settingsDisabledOpacity)
	}
	if settingsAccentTint == (s.Color{}) || settingsAccentBorder == (s.Color{}) || settingsFlatRowBg == (s.Color{}) || settingsChipBg == (s.Color{}) || settingsWarningTint == (s.Color{}) || settingsDangerHoverBg == (s.Color{}) {
		t.Fatal("settings color tokens should be non-zero")
	}
}
