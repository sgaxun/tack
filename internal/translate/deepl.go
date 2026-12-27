package translate

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
)

const (
	deepLFreeBaseURL = "https://api-free.deepl.com"
	deepLProBaseURL  = "https://api.deepl.com"
	deepLTranslatePath = "/v2/translate"
)

type deepLRequest struct {
	Text       []string `json:"text"`
	TargetLang string   `json:"target_lang"`
	SourceLang string   `json:"source_lang,omitempty"`
}

type deepLResponse struct {
	Translations []struct {
		DetectedSourceLanguage string `json:"detected_source_language"`
		Text                   string `json:"text"`
	} `json:"translations"`
}

func deepLBaseURL(customBaseURL, apiKey string) string {
	if trimmed := strings.TrimSpace(customBaseURL); trimmed != "" {
		return strings.TrimRight(trimmed, "/")
	}
	if strings.HasSuffix(strings.TrimSpace(apiKey), ":fx") {
		return deepLFreeBaseURL
	}
	return deepLProBaseURL
}

func mapDeepLSourceLang(code string) string {
	switch strings.ToLower(strings.TrimSpace(code)) {
	case "", "auto":
		return ""
	case "zh-hans", "zh-hant", "zh":
		return "ZH"
	case "en", "en-us", "en-gb":
		return "EN"
	case "pt-br", "pt-pt", "pt":
		return "PT"
	case "ja":
		return "JA"
	case "ko":
		return "KO"
	case "fr":
		return "FR"
	case "de":
		return "DE"
	case "es":
		return "ES"
	case "ru":
		return "RU"
	default:
		return strings.ToUpper(strings.TrimSpace(code))
	}
}

func mapDeepLTargetLang(code string) string {
	switch strings.ToLower(strings.TrimSpace(code)) {
	case "", "auto":
		return ""
	case "zh-hans", "zh":
		return "ZH-HANS"
	case "zh-hant":
		return "ZH-HANT"
	case "en":
		return "EN-US"
	case "ja":
		return "JA"
	case "ko":
		return "KO"
	case "fr":
		return "FR"
	case "de":
		return "DE"
	case "es":
		return "ES"
	case "ru":
		return "RU"
	default:
		return strings.ToUpper(strings.TrimSpace(code))
	}
}

func translateDeepL(
	ctx context.Context,
	client *http.Client,
	svc ServiceConfig,
	apiKey string,
	text, sourceLang, targetLang string,
) (string, error) {
	apiKey = strings.TrimSpace(apiKey)
	if apiKey == "" {
		return "", errors.New("DeepL API key is required")
	}
	if client == nil {
		client = http.DefaultClient
	}

	endpoint := deepLBaseURL(svc.BaseURL, apiKey) + deepLTranslatePath
	reqBody := deepLRequest{
		Text:       []string{text},
		TargetLang: mapDeepLTargetLang(targetLang),
		SourceLang: mapDeepLSourceLang(sourceLang),
	}

	payload, err := json.Marshal(reqBody)
	if err != nil {
		return "", fmt.Errorf("marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return "", fmt.Errorf("create request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "DeepL-Auth-Key "+apiKey)

	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", parseHTTPError(resp)
	}

	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", fmt.Errorf("read response: %w", err)
	}

	var parsed deepLResponse
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return "", fmt.Errorf("decode response: %w", err)
	}
	if len(parsed.Translations) == 0 {
		return "", errors.New("empty DeepL response")
	}
	return parsed.Translations[0].Text, nil
}
