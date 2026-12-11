package battery

import (
	"bytes"
	"image/png"
	"testing"
)

func TestNormalizeConfig(t *testing.T) {
	def := NormalizeConfig(Config{})
	if def.ChargeLimit != 80 || def.SailingDelta != 5 || def.CalibrationMin != 15 || def.MenuBarStyle != MenuBarIcon {
		t.Fatalf("unexpected defaults: %+v", def)
	}

	clamped := NormalizeConfig(Config{
		ChargeLimit:    30,
		SailingDelta:   40,
		CalibrationMin: 5,
		MenuBarStyle:   "invalid",
	})
	if clamped.ChargeLimit != 50 || clamped.SailingDelta != 20 || clamped.CalibrationMin != 10 || clamped.MenuBarStyle != MenuBarIcon {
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
