package translate

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestTTSConfigDefaultsAndNormalize(t *testing.T) {
	def := DefaultTTSConfig()
	if def.Provider != TTSProviderApple || def.AzureRegion != "eastasia" || def.Rate != 1.0 {
		t.Fatalf("unexpected DefaultTTSConfig: %+v", def)
	}
	if def.AzureEnglishVoice != "en-US-JennyNeural" || def.AzureChineseVoice != "zh-CN-XiaoxiaoNeural" {
		t.Fatalf("unexpected default voices: %+v", def)
	}
	if TTSKeychainAccount() != "translate.tts.azure.key" {
		t.Fatalf("TTSKeychainAccount() = %q", TTSKeychainAccount())
	}

	norm := NormalizeTTSConfig(TTSConfig{Rate: 0.1})
	if norm.Rate != 0.5 || norm.Provider != TTSProviderApple || norm.AzureRegion != "eastasia" {
		t.Fatalf("unexpected low-clamped config: %+v", norm)
	}
	norm = NormalizeTTSConfig(TTSConfig{Provider: TTSProviderAzure, Rate: 5.0, AzureRegion: " westus2 "})
	if norm.Rate != 2.0 || norm.Provider != TTSProviderAzure || norm.AzureRegion != "westus2" {
		t.Fatalf("unexpected high-clamped config: %+v", norm)
	}
}

func TestBuildAzureSSML(t *testing.T) {
	cfg := DefaultTTSConfig()
	cfg.Rate = 1.2
	ssml, err := buildAzureSSML(cfg, `A < B & C > D "E" 'F'`, "en")
	if err != nil {
		t.Fatalf("buildAzureSSML failed: %v", err)
	}
	if !strings.Contains(ssml, `rate="+20%"`) {
		t.Fatalf("expected +20%% rate in SSML: %s", ssml)
	}
	if !strings.Contains(ssml, `name="en-US-JennyNeural"`) || !strings.Contains(ssml, `xml:lang="en-US"`) {
		t.Fatalf("expected en-US-JennyNeural voice in SSML: %s", ssml)
	}
	if !strings.Contains(ssml, `A &lt; B &amp; C &gt; D &#34;E&#34; &#39;F&#39;`) {
		t.Fatalf("expected XML-escaped text in SSML: %s", ssml)
	}

	cfg.Rate = 0.8
	cfg.AzureChineseVoice = "zh-CN-YunxiNeural"
	ssml, err = buildAzureSSML(cfg, "你好世界", "auto")
	if err != nil {
		t.Fatalf("buildAzureSSML auto Chinese failed: %v", err)
	}
	if !strings.Contains(ssml, `rate="-20%"`) {
		t.Fatalf("expected -20%% rate in SSML: %s", ssml)
	}
	if !strings.Contains(ssml, `name="zh-CN-YunxiNeural"`) || !strings.Contains(ssml, `xml:lang="zh-CN"`) {
		t.Fatalf("expected zh-CN-YunxiNeural voice in SSML: %s", ssml)
	}

	cfg.Rate = 1.0
	ssml, err = buildAzureSSML(cfg, "こんにちは", "ja")
	if err != nil {
		t.Fatalf("buildAzureSSML ja failed: %v", err)
	}
	if !strings.Contains(ssml, `rate="0%"`) || !strings.Contains(ssml, `name="ja-JP-NanamiNeural"`) {
		t.Fatalf("expected 0%% rate and ja-JP-NanamiNeural in SSML: %s", ssml)
	}
}

func TestSynthesizeAzureHTTP(t *testing.T) {
	var gotKey, gotCT, gotFormat, gotUA, gotBody string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotKey = r.Header.Get("Ocp-Apim-Subscription-Key")
		gotCT = r.Header.Get("Content-Type")
		gotFormat = r.Header.Get("X-Microsoft-OutputFormat")
		gotUA = r.Header.Get("User-Agent")
		raw, _ := io.ReadAll(r.Body)
		gotBody = string(raw)

		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("FAKE_MP3_BYTES"))
	}))
	defer srv.Close()

	cfg := DefaultTTSConfig()
	cfg.Provider = TTSProviderAzure
	cfg.Rate = 1.2

	audio, err := synthesizeAzureWithEndpoint(context.Background(), srv.Client(), srv.URL, "az-secret", cfg, "Hello & hi", "en")
	if err != nil {
		t.Fatalf("synthesizeAzureWithEndpoint failed: %v", err)
	}
	if string(audio) != "FAKE_MP3_BYTES" {
		t.Fatalf("audio = %q, want FAKE_MP3_BYTES", string(audio))
	}
	if gotKey != "az-secret" || gotCT != "application/ssml+xml" || gotFormat != "audio-24khz-48kbitrate-mono-mp3" || gotUA != "Tack" {
		t.Fatalf("unexpected headers: key=%q ct=%q fmt=%q ua=%q", gotKey, gotCT, gotFormat, gotUA)
	}
	if !strings.Contains(gotBody, "Hello &amp; hi") || !strings.Contains(gotBody, `rate="+20%"`) {
		t.Fatalf("unexpected SSML body: %s", gotBody)
	}

	// Error response
	errSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte("invalid subscription key"))
	}))
	defer errSrv.Close()

	_, err = synthesizeAzureWithEndpoint(context.Background(), errSrv.Client(), errSrv.URL, "bad", cfg, "Hello", "en")
	if err == nil || !strings.Contains(err.Error(), "HTTP 401: invalid subscription key") {
		t.Fatalf("expected HTTP 401 error, got %v", err)
	}

	// Missing API key / empty text
	if _, err := SynthesizeAzure(context.Background(), srv.Client(), "", cfg, "Hello", "en"); err == nil {
		t.Fatal("expected error for empty API key")
	}
	if _, err := SynthesizeAzure(context.Background(), srv.Client(), "az-secret", cfg, "   ", "en"); err == nil {
		t.Fatal("expected error for empty text")
	}
}
