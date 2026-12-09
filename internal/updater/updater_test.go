package updater

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestCompareVersion(t *testing.T) {
	tests := []struct {
		a    string
		b    string
		want int
	}{
		{"1.0.0", "1.0.0", 0},
		{"v1.0.0", "1.0.0", 0},
		{"V1.2.3", "v1.2.3", 0},
		{"v1.2.3-beta.1", "1.2.3", 0},
		{"1.2.3+build.45", "1.2.3-rc1", 0},
		{"1.2", "1.2.0", 0},
		{"1.2.0", "1.2.1", -1},
		{"1.2.1", "1.2.0", 1},
		{"1.10.0", "1.2.0", 1},
		{"0.9.9", "1.0.0", -1},
		{"v2.0.0-alpha", "v1.9.9", 1},
		{"", "0.0.1", -1},
		{"", "0.0.0", 0},
	}

	for _, tc := range tests {
		got := CompareVersion(tc.a, tc.b)
		if got != tc.want {
			t.Errorf("CompareVersion(%q, %q) = %d, want %d", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestCheckLatest(t *testing.T) {
	archAsset := fmt.Sprintf("Tack-1.2.0-%s.dmg", runtime.GOARCH)
	otherArch := "amd64"
	if runtime.GOARCH == "amd64" {
		otherArch = "arm64"
	}
	otherAsset := fmt.Sprintf("Tack-1.2.0-%s.dmg", otherArch)

	t.Run("newer release selects arch dmg and sends headers", func(t *testing.T) {
		var gotAccept, gotUA, gotPath string
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			gotAccept = r.Header.Get("Accept")
			gotUA = r.Header.Get("User-Agent")
			gotPath = r.URL.Path
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName:     "v1.2.0",
				Name:        "Tack 1.2.0",
				Body:        "Release notes",
				HTMLURL:     "https://github.com/sgaxun/tack/releases/tag/v1.2.0",
				PublishedAt: "2026-12-09T00:00:00Z",
				Assets: []githubAsset{
					{Name: "Tack-1.2.0.zip", BrowserDownloadURL: "https://example.com/Tack.zip", Size: 100},
					{Name: otherAsset, BrowserDownloadURL: "https://example.com/" + otherAsset, Size: 200},
					{Name: archAsset, BrowserDownloadURL: "https://example.com/" + archAsset, Size: 300},
				},
			})
		}))
		defer srv.Close()

		res, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.1.0")
		if err != nil {
			t.Fatalf("checkLatest returned error: %v", err)
		}
		if gotPath != "/repos/sgaxun/tack/releases/latest" {
			t.Errorf("request path = %q, want /repos/sgaxun/tack/releases/latest", gotPath)
		}
		if gotAccept != "application/vnd.github+json" {
			t.Errorf("Accept header = %q, want application/vnd.github+json", gotAccept)
		}
		if gotUA != "Tack/1.1.0" {
			t.Errorf("User-Agent header = %q, want Tack/1.1.0", gotUA)
		}
		if !res.Available {
			t.Fatalf("Available = false, want true")
		}
		if res.Release == nil {
			t.Fatalf("Release is nil")
		}
		if res.Release.Version != "1.2.0" {
			t.Errorf("Version = %q, want 1.2.0", res.Release.Version)
		}
		if res.Release.AssetName != archAsset {
			t.Errorf("AssetName = %q, want %q", res.Release.AssetName, archAsset)
		}
		if res.Release.AssetSize != 300 {
			t.Errorf("AssetSize = %d, want 300", res.Release.AssetSize)
		}
	})

	t.Run("equal version is not available", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.0",
				Assets: []githubAsset{
					{Name: archAsset, BrowserDownloadURL: "https://example.com/" + archAsset, Size: 300},
				},
			})
		}))
		defer srv.Close()

		res, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.2.0")
		if err != nil {
			t.Fatalf("checkLatest returned error: %v", err)
		}
		if res.Available {
			t.Errorf("Available = true, want false")
		}
	})

	t.Run("older version is not available", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.0.0",
				Assets: []githubAsset{
					{Name: archAsset, BrowserDownloadURL: "https://example.com/" + archAsset, Size: 300},
				},
			})
		}))
		defer srv.Close()

		res, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.2.0")
		if err != nil {
			t.Fatalf("checkLatest returned error: %v", err)
		}
		if res.Available {
			t.Errorf("Available = true, want false")
		}
	})

	t.Run("no dmg asset is not available", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v2.0.0",
				Assets: []githubAsset{
					{Name: "Tack-2.0.0.tar.gz", BrowserDownloadURL: "https://example.com/Tack.tar.gz", Size: 100},
				},
			})
		}))
		defer srv.Close()

		res, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.0.0")
		if err != nil {
			t.Fatalf("checkLatest returned error: %v", err)
		}
		if res.Available {
			t.Errorf("Available = true, want false when no dmg asset exists")
		}
		if res.Release.AssetURL != "" {
			t.Errorf("AssetURL = %q, want empty", res.Release.AssetURL)
		}
	})

	t.Run("falls back to generic dmg when arch dmg absent", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.5.0",
				Assets: []githubAsset{
					{Name: "Tack-universal.dmg", BrowserDownloadURL: "https://example.com/Tack-universal.dmg", Size: 500},
				},
			})
		}))
		defer srv.Close()

		res, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.0.0")
		if err != nil {
			t.Fatalf("checkLatest returned error: %v", err)
		}
		if !res.Available {
			t.Fatalf("Available = false, want true")
		}
		if res.Release.AssetName != "Tack-universal.dmg" {
			t.Errorf("AssetName = %q, want Tack-universal.dmg", res.Release.AssetName)
		}
	})

	t.Run("http error returns error", func(t *testing.T) {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(`{"message":"Not Found"}`))
		}))
		defer srv.Close()

		if _, err := checkLatest(context.Background(), srv.URL, "sgaxun/tack", "1.0.0"); err == nil {
			t.Fatalf("expected error on 404, got nil")
		}
	})
}

func TestTargetAppBundlePathFrom(t *testing.T) {
	tests := []struct {
		exe  string
		want string
	}{
		{"/Applications/Tack.app/Contents/MacOS/Tack", "/Applications/Tack.app"},
		{"/Users/alice/Downloads/Tack.app/Contents/MacOS/tack", "/Users/alice/Downloads/Tack.app"},
		{"/usr/local/bin/tack", "/Applications/Tack.app"},
		{"/tmp/tack", "/Applications/Tack.app"},
	}

	for _, tc := range tests {
		got := targetAppBundlePathFrom(tc.exe)
		if got != tc.want {
			t.Errorf("targetAppBundlePathFrom(%q) = %q, want %q", tc.exe, got, tc.want)
		}
	}
}

func TestDownloadFileProgress(t *testing.T) {
	payload := bytes.Repeat([]byte("tack-update-payload-"), 5000) // ~100KB
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", fmt.Sprintf("%d", len(payload)))
		_, _ = w.Write(payload)
	}))
	defer srv.Close()

	dest := filepath.Join(t.TempDir(), "update.dmg")
	type event struct {
		downloaded int64
		total      int64
	}
	var events []event
	err := downloadFile(context.Background(), srv.URL, dest, int64(len(payload)), func(downloaded, total int64) {
		events = append(events, event{downloaded: downloaded, total: total})
	})
	if err != nil {
		t.Fatalf("downloadFile returned error: %v", err)
	}

	if len(events) < 2 {
		t.Fatalf("expected at least 2 progress callbacks, got %d", len(events))
	}
	var prev int64 = -1
	for i, ev := range events {
		if ev.total != int64(len(payload)) {
			t.Errorf("event[%d].total = %d, want %d", i, ev.total, len(payload))
		}
		if ev.downloaded < prev {
			t.Errorf("event[%d].downloaded = %d < prev %d", i, ev.downloaded, prev)
		}
		prev = ev.downloaded
	}
	last := events[len(events)-1]
	if last.downloaded != int64(len(payload)) {
		t.Errorf("final downloaded = %d, want %d", last.downloaded, len(payload))
	}

	gotBytes, err := os.ReadFile(dest)
	if err != nil {
		t.Fatalf("read downloaded file: %v", err)
	}
	if !bytes.Equal(gotBytes, payload) {
		t.Errorf("downloaded file contents mismatch (got %d bytes, want %d bytes)", len(gotBytes), len(payload))
	}
}
