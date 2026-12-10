package tis

import (
	"os"
	"path/filepath"
	"testing"
)

func TestMatchSettingsApp(t *testing.T) {
	cache := map[string]string{
		"com.tencent.inputmethod.wetype":    "/Library/Input Methods/WeType.app/Contents/MacOS/WeTypeSettings.app",
		"com.bytedance.inputmethod.doubaoime": "/Library/Input Methods/DoubaoIme.app/Contents/Applications/DoubaoImeSettings.app",
	}
	if got := matchSettingsApp(cache, "com.tencent.inputmethod.wetype.pinyin"); got != cache["com.tencent.inputmethod.wetype"] {
		t.Fatalf("wetype match = %q, want %q", got, cache["com.tencent.inputmethod.wetype"])
	}
	if got := matchSettingsApp(cache, "com.bytedance.inputmethod.doubaoime"); got != cache["com.bytedance.inputmethod.doubaoime"] {
		t.Fatalf("doubao match = %q, want %q", got, cache["com.bytedance.inputmethod.doubaoime"])
	}
	if got := matchSettingsApp(cache, "com.apple.keylayout.ABC"); got != "" {
		t.Fatalf("ABC match = %q, want empty", got)
	}
}

func TestReadBundleIdentifierXML(t *testing.T) {
	dir := t.TempDir()
	contents := filepath.Join(dir, "TestIME.app", "Contents")
	if err := os.MkdirAll(contents, 0o755); err != nil {
		t.Fatal(err)
	}
	plist := `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key>
  <string>com.example.inputmethod.test</string>
</dict></plist>`
	if err := os.WriteFile(filepath.Join(contents, "Info.plist"), []byte(plist), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := readBundleIdentifier(filepath.Join(dir, "TestIME.app")); got != "com.example.inputmethod.test" {
		t.Fatalf("readBundleIdentifier = %q, want com.example.inputmethod.test", got)
	}
}

func TestDiscoverLocalInstalledIMESettings(t *testing.T) {
	RefreshSettingsApps()
	if _, err := os.Stat("/Library/Input Methods/WeType.app"); err == nil {
		if got := FindSettingsApp("com.tencent.inputmethod.wetype.pinyin"); got == "" {
			t.Fatal("expected WeType settings app to be discovered")
		}
	}
	if _, err := os.Stat("/Library/Input Methods/DoubaoIme.app"); err == nil {
		if got := FindSettingsApp("com.bytedance.inputmethod.doubaoime.pinyin"); got == "" {
			t.Fatal("expected DoubaoIme settings app to be discovered")
		}
	}
}
