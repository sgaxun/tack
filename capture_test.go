package main

import (
	"tack/internal/capture"
	capturemod "tack/modules/capture"
	gesturemod "tack/modules/gesture"
	"testing"
)

type captureRecorder struct {
	capturemod.Service
	action string
}

func (r *captureRecorder) Run(action string) { r.action = action }

type capturePanel struct {
	gesturemod.Service
	visible bool
}

func (p *capturePanel) IsControlCenterVisible() bool { return p.visible }
func (p *capturePanel) HideControlCenter() error {
	p.visible = false
	return nil
}

func TestCapturePanelVisibility(t *testing.T) {
	for _, tc := range []struct {
		action, want string
		visible      bool
	}{
		{"captureHotkey", "captureHotkey", true},
		{"capture", "capture", false},
		{"qrHotkey", "qr", false},
		{"qr", "qr", false},
	} {
		panel := &capturePanel{visible: true}
		recorder := &captureRecorder{}
		a := &app{gestureSvc: panel, captureSvc: recorder}
		a.runCapture(tc.action)
		if panel.visible != tc.visible || recorder.action != tc.want {
			t.Errorf("%s: visible=%t, dispatched=%s", tc.action, panel.visible, recorder.action)
		}
	}
}

func TestCaptureShelfStartsOff(t *testing.T) {
	t.Setenv("TACK_CONFIG", t.TempDir()+"/config.json")
	a := &app{}
	a.load()
	if !a.firstRun || captureOptions(a.cfg.Capture).ShelfMode != "off" {
		t.Fatal("a new installation should start with the shelf disabled")
	}
	for _, mode := range []string{"preview", "mini", "hanging", "off"} {
		if capture.NormalizeConfig(capture.Config{ShelfMode: mode}).ShelfMode != mode {
			t.Errorf("lost saved shelf mode %q", mode)
		}
	}
}

func TestCapturePreferences(t *testing.T) {
	c := capture.DefaultConfig()
	c.Hover = true
	c.DoubleLeftAction = "pin"
	c.SingleRightAction = "save"
	c.DoubleRightAction = "copySave"
	c.Shortcut = "Ctrl+Super+F1"
	c.ShelfMode = "mini"
	c.ShelfCorner = "bottomLeft"
	data, err := exportFullConfigJSON(config{Capture: c})
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := importFullConfigJSON(data, config{})
	if err != nil || cfg.Capture != c {
		t.Fatalf("round trip: %+v %v", cfg.Capture, err)
	}
	cfg, err = importFullConfigJSON([]byte(`{"gesture":{}}`), cfg)
	if err != nil || cfg.Capture != c {
		t.Fatal("legacy import lost capture settings")
	}
	cfg, err = importFullConfigJSON([]byte(`{"gesture":{},"capture":{"capacity":-1,"prefix":"../path","scale":999,"shelfMode":"unknown"}}`), cfg)
	if err != nil {
		t.Fatal(err)
	}
	o := captureOptions(cfg.Capture)
	if o.Capacity != 1 || o.Prefix != "Tack" || o.Scale != 400 || o.ShelfMode != "off" || o.ShelfCorner != "topRight" || o.DoubleLeftAction != "copy" || o.SingleRightAction != "none" || o.DoubleRightAction != "cancel" {
		t.Fatalf("unsafe settings: %+v", o)
	}
	migratedPin, err := importFullConfigJSON([]byte(`{"gesture":{},"capture":{"doubleCopy":false,"doublePin":true,"disableRight":false,"doubleRight":false}}`), config{})
	if err != nil {
		t.Fatal(err)
	}
	if migratedPin.Capture.DoubleLeftAction != "pin" || migratedPin.Capture.SingleRightAction != "cancel" || migratedPin.Capture.DoubleRightAction != "none" {
		t.Fatalf("legacy migration (pin + single right): %+v", migratedPin.Capture)
	}
	migratedCopySave, err := importFullConfigJSON([]byte(`{"gesture":{},"capture":{"doubleCopy":true,"doubleSave":true,"disableRight":true}}`), config{})
	if err != nil {
		t.Fatal(err)
	}
	if migratedCopySave.Capture.DoubleLeftAction != "copySave" || migratedCopySave.Capture.SingleRightAction != "none" || migratedCopySave.Capture.DoubleRightAction != "none" {
		t.Fatalf("legacy migration (copySave + disable right): %+v", migratedCopySave.Capture)
	}
}

func TestCaptureShortcutConflict(t *testing.T) {
	c := config{ScreenCleanShortcut: "Super+Ctrl+F1"}
	for key, want := range map[string]bool{"Ctrl+Cmd+F1": false, "Super+Shift+F1": true, "a": false, "Shift+X": false, "F8": true} {
		if validCaptureKey(key, c) != want {
			t.Errorf("wrong validation for %s", key)
		}
	}
}
