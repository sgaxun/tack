package battery

import (
	"bytes"
	"image/png"
	"testing"
)

func TestNormalizeConfig(t *testing.T) {
	def := NormalizeConfig(Config{})
	if def.ChargeLimit != 80 || def.SailingDelta != 5 || def.CalibrationMin != 15 || def.MenuBarStyle != MenuBarIcon || def.MagSafeLED != MagSafeLEDSystem {
		t.Fatalf("unexpected defaults: %+v", def)
	}

	clamped := NormalizeConfig(Config{
		ChargeLimit:    30,
		SailingDelta:   40,
		CalibrationMin: 5,
		MenuBarStyle:   "invalid",
		MagSafeLED:     "invalid",
	})
	if clamped.ChargeLimit != 50 || clamped.SailingDelta != 20 || clamped.CalibrationMin != 10 || clamped.MenuBarStyle != MenuBarIcon || clamped.MagSafeLED != MagSafeLEDSystem {
		t.Fatalf("unexpected clamped config: %+v", clamped)
	}
}

func TestDecideActionLimitSailingAndAutoDischarge(t *testing.T) {
	cfg := DefaultConfig()
	cfg.Enabled = true

	// At 80% on AC: limit mode, inhibit true
	act, _ := DecideAction(cfg, LiveInfo{Percent: 80, ExternalConnected: true}, false, CalibrationState{}, 100)
	if act.Mode != ModeLimit || act.Limit != 80 || act.Delta != 5 || !act.Inhibit {
		t.Fatalf("at 80%% got %+v", act)
	}

	// Above 80% on AC with AutoDischarge: force discharge
	act, _ = DecideAction(cfg, LiveInfo{Percent: 86, ExternalConnected: true}, false, CalibrationState{}, 100)
	if act.Mode != ModeForceDischarge {
		t.Fatalf("above 80%% expected ModeForceDischarge, got %+v", act)
	}

	// Top-up overrides limit until 100%
	act, _ = DecideAction(cfg, LiveInfo{Percent: 86, ExternalConnected: true, IsCharging: true}, true, CalibrationState{}, 100)
	if act.Mode != ModeNormal || act.TopUpDone {
		t.Fatalf("during topUp got %+v", act)
	}
	act, _ = DecideAction(cfg, LiveInfo{Percent: 100, ExternalConnected: true, FullyCharged: true}, true, CalibrationState{}, 100)
	if !act.TopUpDone {
		t.Fatalf("expected TopUpDone at 100%%, got %+v", act)
	}
}

func TestDecideActionCalibrationFlow(t *testing.T) {
	cfg := DefaultConfig()
	cfg.Enabled = true
	cfg.ChargeLimit = 80
	cfg.CalibrationMin = 15

	cal := CalibrationState{Phase: CalChargeFull1, StartedAt: 100}
	act, cal := DecideAction(cfg, LiveInfo{Percent: 85, ExternalConnected: true, IsCharging: true}, false, cal, 200)
	if act.Mode != ModeNormal || !act.KeepAwake || cal.Phase != CalChargeFull1 {
		t.Fatalf("step 1 charging got act=%+v cal=%+v", act, cal)
	}

	// Reaches 100% -> step 2 discharge_low
	act, cal = DecideAction(cfg, LiveInfo{Percent: 100, ExternalConnected: true, FullyCharged: true}, false, cal, 300)
	if act.Mode != ModeForceDischarge || cal.Phase != CalDischargeLow {
		t.Fatalf("step 1->2 got act=%+v cal=%+v", act, cal)
	}

	// Reaches 15% -> step 3 charge_full_2
	act, cal = DecideAction(cfg, LiveInfo{Percent: 15, ExternalConnected: true}, false, cal, 400)
	if act.Mode != ModeNormal || cal.Phase != CalChargeFull2 {
		t.Fatalf("step 2->3 got act=%+v cal=%+v", act, cal)
	}

	// Reaches 100% -> hold_full
	act, cal = DecideAction(cfg, LiveInfo{Percent: 100, ExternalConnected: true, FullyCharged: true}, false, cal, 500)
	if act.Mode != ModeNormal || cal.Phase != CalHoldFull || cal.HoldStartedAt != 500 {
		t.Fatalf("step 3->hold got act=%+v cal=%+v", act, cal)
	}

	// Hold 30 min -> discharge_limit
	act, cal = DecideAction(cfg, LiveInfo{Percent: 100, ExternalConnected: true, FullyCharged: true}, false, cal, 500+1800)
	if act.Mode != ModeForceDischarge || cal.Phase != CalDischargeLimit {
		t.Fatalf("hold->discharge_limit got act=%+v cal=%+v", act, cal)
	}

	// Reaches 80% -> calibration completed
	act, cal = DecideAction(cfg, LiveInfo{Percent: 80, ExternalConnected: true}, false, cal, 2500)
	if !act.CalibrationCompleted || cal.Phase != CalIdle || act.Mode != ModeLimit {
		t.Fatalf("discharge_limit->done got act=%+v cal=%+v", act, cal)
	}
}

func TestRenderTrayBatteryPNGAndHardwareRead(t *testing.T) {
	b := RenderTrayBatteryPNG(80, false, true, false)
	if len(b) == 0 {
		t.Fatal("empty PNG")
	}
	img, err := png.Decode(bytes.NewReader(b))
	if err != nil {
		t.Fatalf("png.Decode: %v", err)
	}
	if img.Bounds().Dx() != 48 || img.Bounds().Dy() != 36 {
		t.Fatalf("unexpected PNG dimensions: %v", img.Bounds())
	}
}

func TestDecideActionWithCHIEForceDischargeOscillationFix(t *testing.T) {
	cfg := DefaultConfig()
	cfg.Enabled = true
	cfg.ChargeLimit = 80
	cfg.AutoDischarge = true

	// While CHIE=0x08 is active, macOS reports ExternalConnected=false even though
	// the 65W adapter is still physically attached (AdapterWatts=65).
	info := LiveInfo{
		Present:           true,
		Percent:           86,
		ExternalConnected: false,
		AdapterWatts:      65,
	}
	act, _ := DecideAction(cfg, info, false, CalibrationState{}, 100)
	if act.Mode != ModeForceDischarge {
		t.Fatalf("expected ModeForceDischarge to stay stable while CHIE active, got %+v", act)
	}

	// Top-up must not be prematurely cleared while CHIE is turning off.
	act, _ = DecideAction(cfg, info, true, CalibrationState{}, 100)
	if act.TopUpDone || act.Mode != ModeNormal {
		t.Fatalf("expected topUp to remain active while adapter attached, got %+v", act)
	}
}

func TestResolveTrayStateAllCases(t *testing.T) {
	cfg := DefaultConfig()
	cfg.Enabled = true
	cfg.ChargeLimit = 80
	cfg.AutoDischarge = true

	// 1. Calibration Step 1 at 86% while IsCharging is still false and AutoDischarge=true -> must be "charging"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 86, ExternalConnected: true, IsCharging: false}, false, CalibrationState{Phase: CalChargeFull1}, ""); got != "charging" {
		t.Fatalf("CalChargeFull1 at 86%% = %q, want charging", got)
	}

	// 2. Calibration Step 2 -> "discharging"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 86, ExternalConnected: false, AdapterWatts: 65}, false, CalibrationState{Phase: CalDischargeLow}, ""); got != "discharging" {
		t.Fatalf("CalDischargeLow = %q, want discharging", got)
	}

	// 3. Calibration Hold -> "paused"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 100, ExternalConnected: true}, false, CalibrationState{Phase: CalHoldFull}, ""); got != "paused" {
		t.Fatalf("CalHoldFull = %q, want paused", got)
	}

	// 4. Top-up at 86% with AutoDischarge=true -> "charging"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 86, ExternalConnected: true, IsCharging: false}, true, CalibrationState{}, ""); got != "charging" {
		t.Fatalf("topUp at 86%% = %q, want charging", got)
	}

	// 5. Normal 80% limit reached -> "paused"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 80, ExternalConnected: true, IsCharging: false}, false, CalibrationState{}, ""); got != "paused" {
		t.Fatalf("normal 80%% limit = %q, want paused", got)
	}

	// 6. Normal 85% with AutoDischarge=true -> "discharging"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 85, ExternalConnected: true, IsCharging: false}, false, CalibrationState{}, ""); got != "discharging" {
		t.Fatalf("normal 85%% auto-discharge = %q, want discharging", got)
	}

	// 7. Truly unplugged -> "normal"
	if got := ResolveTrayState(cfg, LiveInfo{Present: true, Percent: 85, ExternalConnected: false, AdapterWatts: 0}, false, CalibrationState{}, "charging"); got != "normal" {
		t.Fatalf("unplugged = %q, want normal", got)
	}
}

func TestResolveMagSafeLEDCode(t *testing.T) {
	plugged := LiveInfo{Present: true, ExternalConnected: true}
	unplugged := LiveInfo{Present: true, ExternalConnected: false, AdapterWatts: 0}

	// Unplugged always returns MagSafeCodeSystem regardless of mode or trayState.
	for _, mode := range []string{MagSafeLEDSystem, MagSafeLEDAuto, MagSafeLEDGreen, MagSafeLEDAmber, MagSafeLEDOff} {
		for _, state := range []string{"charging", "paused", "discharging", "normal"} {
			if got := ResolveMagSafeLEDCode(Config{MagSafeLED: mode}, unplugged, state); got != MagSafeCodeSystem {
				t.Fatalf("unplugged mode=%q state=%q: got 0x%02x, want 0x%02x", mode, state, got, MagSafeCodeSystem)
			}
		}
	}

	// Fixed modes when plugged in.
	fixedCases := []struct {
		mode string
		want byte
	}{
		{MagSafeLEDSystem, MagSafeCodeSystem},
		{MagSafeLEDOff, MagSafeCodeOff},
		{MagSafeLEDGreen, MagSafeCodeGreen},
		{MagSafeLEDAmber, MagSafeCodeAmber},
	}
	for _, tc := range fixedCases {
		for _, state := range []string{"charging", "paused", "discharging", "normal"} {
			if got := ResolveMagSafeLEDCode(Config{MagSafeLED: tc.mode}, plugged, state); got != tc.want {
				t.Fatalf("mode=%q state=%q: got 0x%02x, want 0x%02x", tc.mode, state, got, tc.want)
			}
		}
	}

	// Auto mode across tray states.
	autoCases := []struct {
		state string
		want  byte
	}{
		{"charging", MagSafeCodeAmber},
		{"paused", MagSafeCodeGreen},
		{"discharging", MagSafeCodeBlinkSlow},
		{"normal", MagSafeCodeSystem},
	}
	for _, tc := range autoCases {
		if got := ResolveMagSafeLEDCode(Config{MagSafeLED: MagSafeLEDAuto}, plugged, tc.state); got != tc.want {
			t.Fatalf("auto state=%q: got 0x%02x, want 0x%02x", tc.state, got, tc.want)
		}
	}
}

func TestDaemonStatusIsOutdated(t *testing.T) {
	cases := []struct {
		name string
		st   DaemonStatus
		want bool
	}{
		{"not ok", DaemonStatus{OK: false, ProtocolVersion: 0}, false},
		{"legacy v0", DaemonStatus{OK: true, ProtocolVersion: 0}, true},
		{"older proto", DaemonStatus{OK: true, ProtocolVersion: DaemonProtocolVersion - 1}, true},
		{"current proto", DaemonStatus{OK: true, ProtocolVersion: DaemonProtocolVersion}, false},
		{"newer proto", DaemonStatus{OK: true, ProtocolVersion: DaemonProtocolVersion + 1}, false},
	}
	for _, tc := range cases {
		if got := tc.st.IsOutdated(); got != tc.want {
			t.Fatalf("%s (%+v): IsOutdated() = %v, want %v", tc.name, tc.st, got, tc.want)
		}
	}
}

func TestDaemonStatusSailingSupported(t *testing.T) {
	cases := []struct {
		name string
		st   DaemonStatus
		want bool
	}{
		{"not ok", DaemonStatus{OK: false, LimitBackend: "CHLS"}, false},
		{"empty backend", DaemonStatus{OK: true, LimitBackend: ""}, false},
		{"BCLM", DaemonStatus{OK: true, LimitBackend: "BCLM"}, false},
		{"CHLS", DaemonStatus{OK: true, LimitBackend: "CHLS"}, true},
		{"CH0J", DaemonStatus{OK: true, LimitBackend: "CH0J"}, true},
		{"CHTE", DaemonStatus{OK: true, LimitBackend: "CHTE"}, true},
		{"CH0B", DaemonStatus{OK: true, LimitBackend: "CH0B"}, true},
	}
	for _, tc := range cases {
		if got := tc.st.SailingSupported(); got != tc.want {
			t.Fatalf("%s (%+v): SailingSupported() = %v, want %v", tc.name, tc.st, got, tc.want)
		}
	}
}

func TestCalibrationReminder(t *testing.T) {
	now := int64(1_700_000_000)
	cfg := DefaultConfig()
	cfg.Enabled = true
	cfg.CalibrationRemindDays = 30
	cfg.LastCalibratedAt = now - 29*86400
	if NeedsCalibrationReminder(cfg, now) {
		t.Fatal("should not trigger before 30 days")
	}
	cfg.LastCalibratedAt = now - 30*86400
	if !NeedsCalibrationReminder(cfg, now) {
		t.Fatal("should trigger at 30 days")
	}
	if d := DaysSinceCalibration(cfg, now); d != 30 {
		t.Fatalf("DaysSinceCalibration = %d, want 30", d)
	}
	cfg.CalibrationRemindDays = 0
	if NeedsCalibrationReminder(cfg, now) {
		t.Fatal("should not trigger when disabled")
	}
}
