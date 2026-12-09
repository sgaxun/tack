package updater

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	DefaultRepo    = "sgaxun/tack"
	ExpectedTeamID = "578A2MW824"

	defaultGitHubAPIBaseURL = "https://api.github.com"
)

// ReleaseInfo describes a GitHub release and its selected macOS DMG asset.
type ReleaseInfo struct {
	Version     string
	TagName     string
	Name        string
	Body        string
	HTMLURL     string
	AssetName   string
	AssetURL    string
	AssetSize   int64
	PublishedAt string
}

// CheckResult is the result of checking GitHub Releases for a newer version.
type CheckResult struct {
	CurrentVersion string
	Available      bool
	Release        *ReleaseInfo
}

// ProgressFunc is called during download with the number of bytes downloaded and total bytes (-1 if unknown).
type ProgressFunc func(downloaded, total int64)

type githubRelease struct {
	TagName     string        `json:"tag_name"`
	Name        string        `json:"name"`
	Body        string        `json:"body"`
	HTMLURL     string        `json:"html_url"`
	PublishedAt string        `json:"published_at"`
	Assets      []githubAsset `json:"assets"`
}

type githubAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

// CompareVersion compares two semver strings, stripping leading 'v'/'V' and pre-release/build suffixes.
// Returns -1 if a < b, 0 if a == b, and 1 if a > b.
func CompareVersion(a, b string) int {
	pa := parseVersion(a)
	pb := parseVersion(b)
	n := len(pa)
	if len(pb) > n {
		n = len(pb)
	}
	for i := 0; i < n; i++ {
		var va, vb int
		if i < len(pa) {
			va = pa[i]
		}
		if i < len(pb) {
			vb = pb[i]
		}
		if va < vb {
			return -1
		}
		if va > vb {
			return 1
		}
	}
	return 0
}

func parseVersion(s string) []int {
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "v")
	s = strings.TrimPrefix(s, "V")
	if idx := strings.IndexAny(s, "-+"); idx >= 0 {
		s = s[:idx]
	}
	if s == "" {
		return []int{0, 0, 0}
	}
	parts := strings.Split(s, ".")
	nums := make([]int, 0, max(3, len(parts)))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			nums = append(nums, 0)
			continue
		}
		v, err := strconv.Atoi(p)
		if err != nil {
			v = 0
		}
		nums = append(nums, v)
	}
	for len(nums) < 3 {
		nums = append(nums, 0)
	}
	return nums
}

// CheckLatest queries GitHub Releases for the latest release of repo and compares it against currentVersion.
func CheckLatest(ctx context.Context, repo, currentVersion string) (*CheckResult, error) {
	return checkLatest(ctx, defaultGitHubAPIBaseURL, repo, currentVersion)
}

func checkLatest(ctx context.Context, apiBaseURL, repo, currentVersion string) (*CheckResult, error) {
	if strings.TrimSpace(repo) == "" {
		repo = DefaultRepo
	}
	base := strings.TrimRight(strings.TrimSpace(apiBaseURL), "/")
	if base == "" {
		base = defaultGitHubAPIBaseURL
	}

	url := fmt.Sprintf("%s/repos/%s/releases/latest", base, repo)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, fmt.Errorf("build release check request: %w", err)
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", fmt.Sprintf("Tack/%s", strings.TrimSpace(currentVersion)))

	client := &http.Client{Timeout: 20 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("request latest release: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		return nil, fmt.Errorf("github releases API returned %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}

	var gh githubRelease
	if err := json.NewDecoder(resp.Body).Decode(&gh); err != nil {
		return nil, fmt.Errorf("decode latest release: %w", err)
	}

	version := strings.TrimSpace(gh.TagName)
	version = strings.TrimPrefix(version, "v")
	version = strings.TrimPrefix(version, "V")

	asset := selectDMGAsset(gh.Assets, runtime.GOARCH)
	rel := &ReleaseInfo{
		Version:     version,
		TagName:     gh.TagName,
		Name:        gh.Name,
		Body:        gh.Body,
		HTMLURL:     gh.HTMLURL,
		PublishedAt: gh.PublishedAt,
	}
	if asset != nil {
		rel.AssetName = asset.Name
		rel.AssetURL = asset.BrowserDownloadURL
		rel.AssetSize = asset.Size
	}

	available := rel.AssetURL != "" && CompareVersion(rel.Version, currentVersion) > 0
	return &CheckResult{
		CurrentVersion: currentVersion,
		Available:      available,
		Release:        rel,
	}, nil
}

func selectDMGAsset(assets []githubAsset, goarch string) *githubAsset {
	var dmgs []githubAsset
	for _, a := range assets {
		if a.BrowserDownloadURL == "" {
			continue
		}
		if strings.HasSuffix(strings.ToLower(a.Name), ".dmg") {
			dmgs = append(dmgs, a)
		}
	}
	if len(dmgs) == 0 {
		return nil
	}

	for i := range dmgs {
		if matchesArch(dmgs[i].Name, goarch) {
			return &dmgs[i]
		}
	}
	return &dmgs[0]
}

func matchesArch(name, goarch string) bool {
	lower := strings.ToLower(name)
	switch strings.ToLower(goarch) {
	case "arm64":
		return strings.Contains(lower, "arm64") || strings.Contains(lower, "aarch64")
	case "amd64":
		return strings.Contains(lower, "amd64") || strings.Contains(lower, "x86_64") || strings.Contains(lower, "x64")
	default:
		return goarch != "" && strings.Contains(lower, strings.ToLower(goarch))
	}
}

// TargetAppBundlePath returns the path to the Tack.app bundle to be replaced.
// If the current executable is running inside a .app/Contents/MacOS/ bundle, that bundle path is returned;
// otherwise it falls back to /Applications/Tack.app.
func TargetAppBundlePath() string {
	exe, err := os.Executable()
	if err != nil {
		return "/Applications/Tack.app"
	}
	if resolved, err := filepath.EvalSymlinks(exe); err == nil {
		exe = resolved
	}
	return targetAppBundlePathFrom(exe)
}

func targetAppBundlePathFrom(exePath string) string {
	macOSDir := filepath.Dir(exePath)
	contentsDir := filepath.Dir(macOSDir)
	appDir := filepath.Dir(contentsDir)
	if filepath.Base(macOSDir) == "MacOS" &&
		filepath.Base(contentsDir) == "Contents" &&
		strings.HasSuffix(strings.ToLower(appDir), ".app") {
		return appDir
	}
	return "/Applications/Tack.app"
}

// DownloadAndStage downloads the release DMG, mounts it, verifies the embedded Tack.app signature and Team ID,
// and copies Tack.app into a temporary staging directory so it persists after detaching the DMG.
func DownloadAndStage(ctx context.Context, rel *ReleaseInfo, progress ProgressFunc) (stagedAppPath string, tempDir string, err error) {
	if rel == nil || strings.TrimSpace(rel.AssetURL) == "" {
		return "", "", errors.New("release asset URL is empty")
	}

	tempDir, err = os.MkdirTemp("", "tack-update-*")
	if err != nil {
		return "", "", fmt.Errorf("create temp dir: %w", err)
	}
	cleanupOnErr := true
	defer func() {
		if cleanupOnErr {
			_ = os.RemoveAll(tempDir)
		}
	}()

	dmgPath := filepath.Join(tempDir, "update.dmg")
	if err := downloadFile(ctx, rel.AssetURL, dmgPath, rel.AssetSize, progress); err != nil {
		return "", "", err
	}

	mountDir := filepath.Join(tempDir, "mount")
	if err := os.MkdirAll(mountDir, 0o755); err != nil {
		return "", "", fmt.Errorf("create mount dir: %w", err)
	}

	attachCmd := exec.CommandContext(ctx, "hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mountDir, dmgPath)
	if out, err := attachCmd.CombinedOutput(); err != nil {
		return "", "", fmt.Errorf("attach dmg: %w: %s", err, strings.TrimSpace(string(out)))
	}
	defer func() {
		_ = exec.Command("hdiutil", "detach", mountDir, "-force").Run()
	}()

	srcApp := filepath.Join(mountDir, "Tack.app")
	if _, err := os.Stat(srcApp); err != nil {
		return "", "", fmt.Errorf("locate Tack.app in dmg: %w", err)
	}

	verifyCmd := exec.CommandContext(ctx, "codesign", "--verify", "--deep", "--strict", srcApp)
	if out, err := verifyCmd.CombinedOutput(); err != nil {
		return "", "", fmt.Errorf("verify code signature: %w: %s", err, strings.TrimSpace(string(out)))
	}

	if ExpectedTeamID != "" {
		infoCmd := exec.CommandContext(ctx, "codesign", "-dvv", srcApp)
		out, err := infoCmd.CombinedOutput()
		if err != nil {
			return "", "", fmt.Errorf("inspect code signature: %w: %s", err, strings.TrimSpace(string(out)))
		}
		if !strings.Contains(string(out), "TeamIdentifier="+ExpectedTeamID) {
			return "", "", fmt.Errorf("unexpected TeamIdentifier in code signature (expected %s)", ExpectedTeamID)
		}
	}

	stagedAppPath = filepath.Join(tempDir, "Tack.app")
	dittoCmd := exec.CommandContext(ctx, "ditto", srcApp, stagedAppPath)
	if out, err := dittoCmd.CombinedOutput(); err != nil {
		return "", "", fmt.Errorf("stage Tack.app: %w: %s", err, strings.TrimSpace(string(out)))
	}

	cleanupOnErr = false
	return stagedAppPath, tempDir, nil
}

func downloadFile(ctx context.Context, url, destPath string, expectedSize int64, progress ProgressFunc) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return fmt.Errorf("build download request: %w", err)
	}

	client := &http.Client{}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("download update: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("download update returned status %d", resp.StatusCode)
	}

	total := resp.ContentLength
	if total <= 0 && expectedSize > 0 {
		total = expectedSize
	}

	f, err := os.Create(destPath)
	if err != nil {
		return fmt.Errorf("create dmg file: %w", err)
	}
	defer f.Close()

	buf := make([]byte, 32*1024)
	var downloaded int64
	if progress != nil {
		progress(0, total)
	}
	for {
		n, readErr := resp.Body.Read(buf)
		if n > 0 {
			if _, writeErr := f.Write(buf[:n]); writeErr != nil {
				return fmt.Errorf("write dmg file: %w", writeErr)
			}
			downloaded += int64(n)
			if progress != nil {
				progress(downloaded, total)
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return fmt.Errorf("read update stream: %w", readErr)
		}
	}
	if err := f.Close(); err != nil {
		return fmt.Errorf("close dmg file: %w", err)
	}
	return nil
}

// LaunchReplaceAndRestart spawns a detached shell process that waits for waitPID to exit (up to 15s),
// atomically swaps targetAppPath with stagedAppPath (restoring a backup on failure), cleans up temporary files,
// and relaunches targetAppPath via `open -a`.
func LaunchReplaceAndRestart(stagedAppPath, targetAppPath, tempDir string, waitPID int) error {
	if strings.TrimSpace(stagedAppPath) == "" || strings.TrimSpace(targetAppPath) == "" {
		return errors.New("stagedAppPath and targetAppPath must be non-empty")
	}

	const script = `
STAGED="$1"
TARGET="$2"
TEMPDIR="$3"
WAIT_PID="$4"
BAK="${TARGET}.bak"

if [ -n "$WAIT_PID" ] && [ "$WAIT_PID" -gt 0 ] 2>/dev/null; then
  i=0
  while kill -0 "$WAIT_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
    sleep 0.1
    i=$((i + 1))
  done
fi

mkdir -p "$(dirname "$TARGET")" || exit 1
rm -rf "$BAK"

if [ -e "$TARGET" ]; then
  if ! mv "$TARGET" "$BAK"; then
    exit 1
  fi
fi

if ! mv "$STAGED" "$TARGET"; then
  if [ -e "$BAK" ]; then
    mv "$BAK" "$TARGET" || true
  fi
  exit 1
fi

rm -rf "$BAK"
if [ -n "$TEMPDIR" ]; then
  rm -rf "$TEMPDIR"
fi

open -a "$TARGET"
`

	cmd := exec.Command("/bin/sh", "-c", script, "_", stagedAppPath, targetAppPath, tempDir, strconv.Itoa(waitPID))
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	cmd.Stdin = nil
	cmd.Stdout = nil
	cmd.Stderr = nil
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("launch updater helper: %w", err)
	}
	return nil
}
