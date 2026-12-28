package translate

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
)

const (
	defaultOpenAIBaseURL = "https://api.openai.com"
	defaultOpenAIAPIPath = "/v1/chat/completions"
	maxErrorBodyBytes    = 4096
)

type openAIChatRequest struct {
	Model       string              `json:"model"`
	Messages    []openAIChatMessage `json:"messages"`
	Stream      bool                `json:"stream"`
	Temperature *float64            `json:"temperature,omitempty"`
}

type openAIChatMessage struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

type openAIStreamChunk struct {
	Choices []struct {
		Delta struct {
			Content          string `json:"content"`
			ReasoningContent string `json:"reasoning_content"`
		} `json:"delta"`
		Message struct {
			Content string `json:"content"`
		} `json:"message"`
	} `json:"choices"`
	Error *struct {
		Message string `json:"message"`
	} `json:"error"`
}

func buildOpenAIURL(baseURL, apiPath string) string {
	base := strings.TrimSpace(baseURL)
	if base == "" {
		base = defaultOpenAIBaseURL
	}
	path := strings.TrimSpace(apiPath)
	if path == "" {
		path = defaultOpenAIAPIPath
	}
	return strings.TrimRight(base, "/") + "/" + strings.TrimLeft(path, "/")
}

func buildOpenAIMessages(svc ServiceConfig, text, sourceLang, targetLang string) []openAIChatMessage {
	var sysPrompt, userPrompt string

	switch svc.Mode {
	case ModePolish:
		sysPrompt = "You are a professional editor. Polish and refine the user's text in its original language for clarity, naturalness, and grammar. Output only the polished text without any commentary or explanation."
		userPrompt = text
	case ModeCustom:
		sysPrompt = replacePromptVars(svc.SystemPrompt, text, sourceLang, targetLang)
		if strings.TrimSpace(svc.UserPrompt) != "" {
			userPrompt = replacePromptVars(svc.UserPrompt, text, sourceLang, targetLang)
		} else {
			userPrompt = text
		}
	default: // ModeTranslate or empty
		targetDesc := langPromptName(targetLang)
		sysPrompt = fmt.Sprintf("You are a professional translator. Translate the user's text directly into %s. Output only the translation without any commentary, notes, or quotes.", targetDesc)
		userPrompt = text
	}

	var msgs []openAIChatMessage
	if strings.TrimSpace(sysPrompt) != "" {
		msgs = append(msgs, openAIChatMessage{Role: "system", Content: sysPrompt})
	}
	msgs = append(msgs, openAIChatMessage{Role: "user", Content: userPrompt})
	return msgs
}

func replacePromptVars(tmpl, text, sourceLang, targetLang string) string {
	r := strings.NewReplacer(
		"{{text}}", text,
		"{{source_lang}}", sourceLang,
		"{{target_lang}}", targetLang,
	)
	return r.Replace(tmpl)
}

func langPromptName(code string) string {
	switch code {
	case "zh-Hans":
		return "Simplified Chinese (zh-Hans)"
	case "zh-Hant":
		return "Traditional Chinese (zh-Hant)"
	case "en":
		return "English"
	case "ja":
		return "Japanese"
	case "ko":
		return "Korean"
	case "fr":
		return "French"
	case "de":
		return "German"
	case "es":
		return "Spanish"
	case "ru":
		return "Russian"
	default:
		return code
	}
}

func translateOpenAI(
	ctx context.Context,
	client *http.Client,
	svc ServiceConfig,
	apiKey string,
	text, sourceLang, targetLang string,
	onDelta func(string),
) (string, error) {
	if client == nil {
		client = http.DefaultClient
	}

	endpoint := buildOpenAIURL(svc.BaseURL, svc.APIPath)
	var temp *float64
	if svc.Mode == "" || svc.Mode == ModeTranslate {
		zero := 0.0
		temp = &zero
	}
	reqBody := openAIChatRequest{
		Model:       svc.Model,
		Messages:    buildOpenAIMessages(svc, text, sourceLang, targetLang),
		Stream:      true,
		Temperature: temp,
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
	req.Header.Set("Accept", "text/event-stream, application/json")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", parseHTTPError(resp)
	}

	contentType := strings.ToLower(resp.Header.Get("Content-Type"))
	if strings.Contains(contentType, "text/event-stream") {
		return readOpenAISSE(ctx, resp.Body, onDelta)
	}

	// Non-streaming JSON fallback.
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", fmt.Errorf("read response: %w", err)
	}

	var parsed openAIStreamChunk
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return "", fmt.Errorf("decode response: %w", err)
	}
	if parsed.Error != nil && parsed.Error.Message != "" {
		return "", fmt.Errorf("api error: %s", parsed.Error.Message)
	}
	if len(parsed.Choices) == 0 {
		return "", fmt.Errorf("empty response choices")
	}
	content := parsed.Choices[0].Message.Content
	if content == "" {
		content = parsed.Choices[0].Delta.Content
	}
	if content != "" && onDelta != nil {
		onDelta(content)
	}
	return content, nil
}

func readOpenAISSE(ctx context.Context, body io.Reader, onDelta func(string)) (string, error) {
	scanner := bufio.NewScanner(body)
	scanner.Buffer(make([]byte, 64*1024), 1024*1024)

	var out strings.Builder
	for scanner.Scan() {
		if err := ctx.Err(); err != nil {
			return out.String(), err
		}

		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, ":") {
			continue
		}
		if !strings.HasPrefix(line, "data:") {
			continue
		}

		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if data == "[DONE]" {
			break
		}

		var chunk openAIStreamChunk
		if err := json.Unmarshal([]byte(data), &chunk); err != nil {
			return out.String(), fmt.Errorf("decode stream chunk: %w", err)
		}
		if chunk.Error != nil && chunk.Error.Message != "" {
			return out.String(), fmt.Errorf("api error: %s", chunk.Error.Message)
		}
		if len(chunk.Choices) == 0 {
			continue
		}

		// Extract only delta.content; reasoning_content (e.g. deepseek-reasoner) is intentionally ignored.
		delta := chunk.Choices[0].Delta.Content
		if delta != "" {
			out.WriteString(delta)
			if onDelta != nil {
				onDelta(delta)
			}
		}
	}

	if err := scanner.Err(); err != nil {
		if ctxErr := ctx.Err(); ctxErr != nil {
			return out.String(), ctxErr
		}
		return out.String(), fmt.Errorf("read stream: %w", err)
	}
	if err := ctx.Err(); err != nil {
		return out.String(), err
	}

	return out.String(), nil
}

func parseHTTPError(resp *http.Response) error {
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, maxErrorBodyBytes))
	trimmed := strings.TrimSpace(string(raw))

	var errResp struct {
		Error struct {
			Message string `json:"message"`
		} `json:"error"`
		Message string `json:"message"`
	}
	if json.Unmarshal(raw, &errResp) == nil {
		if errResp.Error.Message != "" {
			return fmt.Errorf("HTTP %d: %s", resp.StatusCode, errResp.Error.Message)
		}
		if errResp.Message != "" {
			return fmt.Errorf("HTTP %d: %s", resp.StatusCode, errResp.Message)
		}
	}

	if trimmed != "" {
		return fmt.Errorf("HTTP %d: %s", resp.StatusCode, trimmed)
	}
	return fmt.Errorf("HTTP %d", resp.StatusCode)
}
