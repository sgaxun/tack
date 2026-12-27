package translate

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"strings"
)

// TTSProviderKind identifies the speech synthesis backend.
type TTSProviderKind string

const (
	TTSProviderApple TTSProviderKind = "apple"
	TTSProviderAzure TTSProviderKind = "azure"
)

const (
	defaultAzureRegion       = "eastasia"
	defaultTTSRate           = 1.0
	minTTSRate               = 0.5
	maxTTSRate               = 2.0
	defaultAzureEnglishVoice = "en-US-JennyNeural"
	defaultAzureChineseVoice = "zh-CN-XiaoxiaoNeural"
	maxTTSAudioBytes         = 16 << 20 // 16 MiB
)

// AzureEnglishVoices lists curated Azure Neural English voices.
var AzureEnglishVoices = []string{
	"en-US-JennyNeural",
	"en-US-AriaNeural",
	"en-US-GuyNeural",
	"en-GB-SoniaNeural",
	"en-GB-RyanNeural",
}

// AzureChineseVoices lists curated Azure Neural Chinese voices.
var AzureChineseVoices = []string{
	"zh-CN-XiaoxiaoNeural",
	"zh-CN-YunxiNeural",
	"zh-CN-XiaoyiNeural",
}

// TTSConfig stores text-to-speech preferences.
// Azure Speech API keys are stored in Keychain under TTSKeychainAccount(), never in config JSON.
type TTSConfig struct {
	Provider          TTSProviderKind `json:"provider,omitempty"`
	AzureRegion       string          `json:"azure_region,omitempty"`
	Rate              float64         `json:"rate,omitempty"`
	AzureEnglishVoice string          `json:"azure_english_voice,omitempty"`
	AzureChineseVoice string          `json:"azure_chinese_voice,omitempty"`
}

// DefaultTTSConfig returns the default TTS configuration.
func DefaultTTSConfig() TTSConfig {
	return TTSConfig{
		Provider:          TTSProviderApple,
		AzureRegion:       defaultAzureRegion,
		Rate:              defaultTTSRate,
		AzureEnglishVoice: defaultAzureEnglishVoice,
		AzureChineseVoice: defaultAzureChineseVoice,
	}
}

// NormalizeTTSConfig fills empty fields with defaults and clamps Rate to [0.5, 2.0].
func NormalizeTTSConfig(cfg TTSConfig) TTSConfig {
	if cfg.Provider != TTSProviderApple && cfg.Provider != TTSProviderAzure {
		cfg.Provider = TTSProviderApple
	}
	if strings.TrimSpace(cfg.AzureRegion) == "" {
		cfg.AzureRegion = defaultAzureRegion
	} else {
		cfg.AzureRegion = strings.TrimSpace(cfg.AzureRegion)
	}
	if cfg.Rate <= 0 {
		cfg.Rate = defaultTTSRate
	} else if cfg.Rate < minTTSRate {
		cfg.Rate = minTTSRate
	} else if cfg.Rate > maxTTSRate {
		cfg.Rate = maxTTSRate
	}
	if strings.TrimSpace(cfg.AzureEnglishVoice) == "" {
		cfg.AzureEnglishVoice = defaultAzureEnglishVoice
	}
	if strings.TrimSpace(cfg.AzureChineseVoice) == "" {
		cfg.AzureChineseVoice = defaultAzureChineseVoice
	}
	return cfg
}

// TTSKeychainAccount returns the Keychain account name for the Azure Speech API key.
func TTSKeychainAccount() string {
	return "translate.tts.azure.key"
}

func selectAzureVoice(cfg TTSConfig, lang string) string {
	switch strings.ToLower(strings.TrimSpace(lang)) {
	case "zh-hans", "zh-hant", "zh", "zh-cn", "zh-tw":
		return cfg.AzureChineseVoice
	case "ja":
		return "ja-JP-NanamiNeural"
	case "ko":
		return "ko-KR-SunHiNeural"
	case "fr":
		return "fr-FR-DeniseNeural"
	case "de":
		return "de-DE-KatjaNeural"
	case "es":
		return "es-ES-ElviraNeural"
	case "ru":
		return "ru-RU-SvetlanaNeural"
	default:
		return cfg.AzureEnglishVoice
	}
}

func voiceLocale(voiceName string) string {
	parts := strings.SplitN(voiceName, "-", 3)
	if len(parts) >= 2 {
		return parts[0] + "-" + parts[1]
	}
	return "en-US"
}

func formatSSMLRate(rate float64) string {
	pct := int(math.Round((rate - 1.0) * 100))
	if pct > 0 {
		return fmt.Sprintf("+%d%%", pct)
	}
	return fmt.Sprintf("%d%%", pct)
}

func buildAzureSSML(cfg TTSConfig, text, lang string) (string, error) {
	if lang == "" || lang == "auto" {
		lang = DetectSourceLang(text)
	}
	voice := selectAzureVoice(cfg, lang)
	locale := voiceLocale(voice)
	rateStr := formatSSMLRate(cfg.Rate)

	var escaped bytes.Buffer
	if err := xml.EscapeText(&escaped, []byte(text)); err != nil {
		return "", fmt.Errorf("escape ssml text: %w", err)
	}

	return fmt.Sprintf(
		`<speak version="1.0" xml:lang="%s"><voice xml:lang="%s" name="%s"><prosody rate="%s">%s</prosody></voice></speak>`,
		locale,
		locale,
		voice,
		rateStr,
		escaped.String(),
	), nil
}

// SynthesizeAzure synthesizes speech audio (MP3) using Microsoft Azure Speech TTS.
func SynthesizeAzure(ctx context.Context, client *http.Client, apiKey string, cfg TTSConfig, text, lang string) ([]byte, error) {
	norm := NormalizeTTSConfig(cfg)
	endpoint := fmt.Sprintf("https://%s.tts.speech.microsoft.com/cognitiveservices/v1", norm.AzureRegion)
	return synthesizeAzureWithEndpoint(ctx, client, endpoint, apiKey, norm, text, lang)
}

func synthesizeAzureWithEndpoint(
	ctx context.Context,
	client *http.Client,
	endpoint string,
	apiKey string,
	cfg TTSConfig,
	text, lang string,
) ([]byte, error) {
	apiKey = strings.TrimSpace(apiKey)
	if apiKey == "" {
		return nil, errors.New("Azure Speech API key is required")
	}
	trimmedText := strings.TrimSpace(text)
	if trimmedText == "" {
		return nil, errors.New("TTS text is empty")
	}
	if client == nil {
		client = http.DefaultClient
	}

	cfg = NormalizeTTSConfig(cfg)
	ssml, err := buildAzureSSML(cfg, trimmedText, lang)
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, strings.NewReader(ssml))
	if err != nil {
		return nil, fmt.Errorf("create request: %w", err)
	}
	req.Header.Set("Ocp-Apim-Subscription-Key", apiKey)
	req.Header.Set("Content-Type", "application/ssml+xml")
	req.Header.Set("X-Microsoft-OutputFormat", "audio-24khz-48kbitrate-mono-mp3")
	req.Header.Set("User-Agent", "Tack")

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, parseHTTPError(resp)
	}

	audio, err := io.ReadAll(io.LimitReader(resp.Body, maxTTSAudioBytes))
	if err != nil {
		return nil, fmt.Errorf("read audio: %w", err)
	}
	if len(audio) == 0 {
		return nil, errors.New("empty audio response from Azure TTS")
	}
	return audio, nil
}
