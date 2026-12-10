package tis

import (
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
)

var (
	settingsAppsMu    sync.Mutex
	settingsAppsCache map[string]string
	bundleIDRe        = regexp.MustCompile(`<key>\s*CFBundleIdentifier\s*</key>\s*<string>\s*([^<\s]+)\s*</string>`)
)

// RefreshSettingsApps clears the cached IME settings app map so the next lookup
// rescans /Library/Input Methods and ~/Library/Input Methods.
func RefreshSettingsApps() {
	settingsAppsMu.Lock()
	settingsAppsCache = nil
	settingsAppsMu.Unlock()
}

// FindSettingsApp returns the path to the settings helper .app inside the macOS
// Input Method bundle matching sourceID, or "" if none is found.
func FindSettingsApp(sourceID string) string {
	sourceID = strings.TrimSpace(sourceID)
	if sourceID == "" {
		return ""
	}
	settingsAppsMu.Lock()
	if settingsAppsCache == nil {
		settingsAppsCache = scanInputMethodSettingsApps()
	}
	cache := settingsAppsCache
	settingsAppsMu.Unlock()

	return matchSettingsApp(cache, sourceID)
}

func matchSettingsApp(cache map[string]string, sourceID string) string {
	bestLen := 0
	bestPath := ""
	for bundleID, appPath := range cache {
		if sourceID == bundleID || strings.HasPrefix(sourceID, bundleID+".") {
			if len(bundleID) > bestLen {
				bestLen = len(bundleID)
				bestPath = appPath
			}
		}
	}
	return bestPath
}

func scanInputMethodSettingsApps() map[string]string {
	out := make(map[string]string)
	dirs := []string{"/Library/Input Methods"}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		dirs = append(dirs, filepath.Join(home, "Library", "Input Methods"))
	}
	for _, dir := range dirs {
		entries, err := os.ReadDir(dir)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			if !strings.HasSuffix(strings.ToLower(ent.Name()), ".app") {
				continue
			}
			bundlePath := filepath.Join(dir, ent.Name())
			bundleID := readBundleIdentifier(bundlePath)
			if bundleID == "" {
				continue
			}
			if settingsApp := findNestedSettingsApp(bundlePath); settingsApp != "" {
				out[bundleID] = settingsApp
			}
		}
	}
	return out
}

func readBundleIdentifier(bundlePath string) string {
	plistPath := filepath.Join(bundlePath, "Contents", "Info.plist")
	raw, err := os.ReadFile(plistPath)
	if err == nil {
		if m := bundleIDRe.FindSubmatch(raw); len(m) == 2 {
			return strings.TrimSpace(string(m[1]))
		}
	}
	cmd := exec.Command("/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", plistPath)
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

func findNestedSettingsApp(bundlePath string) string {
	subDirs := []string{
		filepath.Join(bundlePath, "Contents", "Applications"),
		filepath.Join(bundlePath, "Contents", "MacOS"),
		filepath.Join(bundlePath, "Contents", "Helpers"),
		filepath.Join(bundlePath, "Contents", "Resources"),
	}
	for _, sub := range subDirs {
		entries, err := os.ReadDir(sub)
		if err != nil {
			continue
		}
		for _, ent := range entries {
			lower := strings.ToLower(ent.Name())
			if !strings.HasSuffix(lower, ".app") {
				continue
			}
			if strings.Contains(lower, "setting") || strings.Contains(lower, "preference") {
				return filepath.Join(sub, ent.Name())
			}
		}
	}
	return ""
}
