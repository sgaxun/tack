package tis

import (
	"fmt"
	"testing"
)

func boolPtr(v bool) *bool { return &v }

func TestNormalizeLegacyAndDefaults(t *testing.T) {
	off := Config{}.Normalize(false)
	if off.Mode != ModeOff || off.LastActiveMode != ModeLock || off.Fallback != FallbackDefault {
		t.Fatalf("unexpected off defaults: %+v", off)
	}
	if off.HUD.Trigger != HUDTriggerAll || off.HUD.Position != HUDPosCursor {
		t.Fatalf("unexpected HUD defaults: %+v", off.HUD)
	}
	if !off.RememberEnabled() {
		t.Fatal("RememberEnabled should default to true")
	}

	locked := Config{}.Normalize(true)
	if locked.Mode != ModeLock || locked.LastActiveMode != ModeLock {
		t.Fatalf("unexpected legacy locked defaults: %+v", locked)
	}

	perApp := Config{
		Mode:                 ModePerApp,
		Fallback:             FallbackKeep,
		RememberUnconfigured: boolPtr(false),
		HUD:                  HUDConfig{Enabled: true, Trigger: HUDTriggerApp, Position: HUDPosBottom},
	}.Normalize(true)
	if perApp.Mode != ModePerApp || perApp.LastActiveMode != ModePerApp {
		t.Fatalf("explicit mode must override legacyLocked: %+v", perApp)
	}
	if perApp.Fallback != FallbackKeep || perApp.RememberEnabled() {
		t.Fatalf("unexpected perApp flags: %+v", perApp)
	}
	if !perApp.HUD.Enabled || perApp.HUD.Trigger != HUDTriggerApp || perApp.HUD.Position != HUDPosBottom {
		t.Fatalf("unexpected HUD config: %+v", perApp.HUD)
	}

	invalid := Config{Mode: "bogus", Fallback: "bogus", HUD: HUDConfig{Trigger: "x", Position: "y"}}.Normalize(false)
	if invalid.Mode != ModeOff || invalid.Fallback != FallbackDefault || invalid.HUD.Trigger != HUDTriggerAll || invalid.HUD.Position != HUDPosCursor {
		t.Fatalf("invalid fields not normalized: %+v", invalid)
	}
}

func TestNormalizeRulesAndMemory(t *testing.T) {
	mem := make(map[string]string, 250)
	mem[""] = "com.apple.keylayout.ABC"
	mem["com.empty.val"] = "   "
	for i := 0; i < 220; i++ {
		mem[fmt.Sprintf("com.app.%03d", i)] = "com.apple.keylayout.ABC"
	}

	cfg := Config{
		Rules: []AppRule{
			{BundleID: " ", Name: "Empty", SourceID: "com.apple.keylayout.ABC"},
			{BundleID: "com.no.src", Name: "NoSrc", SourceID: ""},
			{BundleID: " com.apple.Terminal ", Name: " Terminal ", SourceID: " com.apple.keylayout.ABC "},
			{BundleID: "com.apple.Terminal", Name: "Terminal", SourceID: "com.apple.keylayout.US"},
			{BundleID: "com.tencent.xinWeChat", Name: "WeChat", SourceID: "com.tencent.inputmethod.wetype.pinyin"},
		},
		Memory: mem,
	}.Normalize(false)

	if len(cfg.Rules) != 2 {
		t.Fatalf("got %d rules, want 2: %+v", len(cfg.Rules), cfg.Rules)
	}
	if cfg.Rules[0].BundleID != "com.apple.Terminal" || cfg.Rules[0].SourceID != "com.apple.keylayout.US" {
		t.Fatalf("rule dedup failed: %+v", cfg.Rules[0])
	}
	if len(cfg.Memory) != maxMemoryEntries {
		t.Fatalf("got %d memory entries, want %d", len(cfg.Memory), maxMemoryEntries)
	}
	if _, ok := cfg.Memory[""]; ok {
		t.Fatal("empty memory key was not removed")
	}
	if _, ok := cfg.Memory["com.empty.val"]; ok {
		t.Fatal("empty memory value was not removed")
	}
}

func TestResolveTargetAndHasRule(t *testing.T) {
	cfg := Config{
		Mode:     ModePerApp,
		Fallback: FallbackDefault,
		Rules: []AppRule{
			{BundleID: "com.apple.Terminal", Name: "Terminal", SourceID: "com.apple.keylayout.ABC"},
		},
		Memory: map[string]string{
			"com.apple.Terminal":    "com.apple.inputmethod.SCIM.ITABC",
			"com.tencent.xinWeChat": "com.tencent.inputmethod.wetype.pinyin",
		},
	}.Normalize(false)

	if !cfg.HasRule("com.apple.Terminal") || cfg.HasRule("com.tencent.xinWeChat") || cfg.HasRule("") {
		t.Fatal("HasRule returned unexpected result")
	}

	// 1. Explicit rule wins over memory and fallback.
	if tgt, ok := cfg.ResolveTarget("com.apple.Terminal", "com.apple.keylayout.US"); !ok || tgt != "com.apple.keylayout.ABC" {
		t.Fatalf("tier 1 failed: %q, %v", tgt, ok)
	}

	// 2. Memory wins over fallback when RememberEnabled is true.
	if tgt, ok := cfg.ResolveTarget("com.tencent.xinWeChat", "com.apple.keylayout.US"); !ok || tgt != "com.tencent.inputmethod.wetype.pinyin" {
		t.Fatalf("tier 2 failed: %q, %v", tgt, ok)
	}

	// 2b. Memory ignored when RememberEnabled is false.
	cfgNoMem := cfg.Clone()
	cfgNoMem.RememberUnconfigured = boolPtr(false)
	if tgt, ok := cfgNoMem.ResolveTarget("com.tencent.xinWeChat", "com.apple.keylayout.US"); !ok || tgt != "com.apple.keylayout.US" {
		t.Fatalf("tier 2 disabled failed: %q, %v", tgt, ok)
	}

	// 3. Fallback default when no rule or memory.
	if tgt, ok := cfg.ResolveTarget("com.apple.Safari", "com.apple.keylayout.US"); !ok || tgt != "com.apple.keylayout.US" {
		t.Fatalf("tier 3 default failed: %q, %v", tgt, ok)
	}

	// 3b. Fallback keep returns ("", false).
	cfgKeep := cfg.Clone()
	cfgKeep.Fallback = FallbackKeep
	if tgt, ok := cfgKeep.ResolveTarget("com.apple.Safari", "com.apple.keylayout.US"); ok || tgt != "" {
		t.Fatalf("tier 3 keep failed: %q, %v", tgt, ok)
	}
	// Memory still applies when FallbackKeep.
	if tgt, ok := cfgKeep.ResolveTarget("com.tencent.xinWeChat", "com.apple.keylayout.US"); !ok || tgt != "com.tencent.inputmethod.wetype.pinyin" {
		t.Fatalf("memory under keep failed: %q, %v", tgt, ok)
	}
}

func TestShortLabel(t *testing.T) {
	cases := []struct {
		id, name, want string
	}{
		{"com.apple.keylayout.ABC", "ABC", "ABC"},
		{"com.apple.keylayout.US", "U.S.", "U.S."},
		{"com.apple.keylayout.US", "US", "US"},
		{"com.apple.inputmethod.SCIM.ITABC", "简体拼音", "简体拼音"},
		{"com.tencent.inputmethod.wetype.pinyin", "微信输入法", "微信"},
		{"com.sogou.inputmethod.sogou", "搜狗输入法", "搜狗"},
		{"im.rime.inputmethod.Squirrel.Hans", "鼠须管", "鼠须管"},
		{"com.bytedance.inputmethod.doubao", "豆包输入法", "豆包"},
		{"com.example.google", "Google Input Method", "Google"},
		{"com.example.rime", "Rime IME", "Rime"},
		{"com.example.only", "输入法", "输入法"},
		{"com.apple.keylayout.German", "", "German"},
		{"com.apple.keylayout.ABC.", "  ", "ABC"},
		{"", "", ""},
	}
	for _, tc := range cases {
		if got := ShortLabel(tc.id, tc.name); got != tc.want {
			t.Errorf("ShortLabel(%q, %q) = %q, want %q", tc.id, tc.name, got, tc.want)
		}
	}
}
