package gesture

import "testing"

func TestLayoutTapWithoutOtherGestures(t *testing.T) {
	for _, layout := range []LayoutConfig{{Shake: true}, {MissionControlPro: true}, {Island: true}, {Edges: true}} {
		if !layout.NeedsEventTap() {
			t.Errorf("missing event tap for %+v", layout)
		}
	}
	if (LayoutConfig{DockPreview: true, DockMinimize: true}).NeedsEventTap() {
		t.Fatal("independent monitors should not start the global event tap")
	}
}

func TestLayoutFeatureRoundTrip(t *testing.T) {
	cfg := DefaultConfig()
	if cfg.Layout.NeedsEventTap() || cfg.Layout.DockPreview {
		t.Fatal("extra window features must default to off")
	}
	cfg.Layout = LayoutConfig{DockPreview: true, MissionControlPro: true, Shake: true}
	raw, err := ExportConfigJSON(cfg)
	if err != nil {
		t.Fatal(err)
	}
	got, err := ImportConfigJSON(raw)
	if err != nil {
		t.Fatal(err)
	}
	if !got.Layout.Shake || !got.Layout.DockPreview || !got.Layout.MissionControlPro {
		t.Fatalf("lost window settings: %+v", got.Layout)
	}
}
