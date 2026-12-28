package translate

import (
	"context"
	"regexp"
	"strings"
	"unicode"
)

// Language represents a supported translation language with its code and display label.
type Language struct {
	Code  string `json:"code"`
	Label string `json:"label"`
}

// SupportedLanguages lists all languages supported by the translation engine.
var SupportedLanguages = []Language{
	{Code: "auto", Label: "自动检测"},
	{Code: "zh-Hans", Label: "简体中文"},
	{Code: "zh-Hant", Label: "繁体中文"},
	{Code: "en", Label: "English"},
	{Code: "ja", Label: "日本語"},
	{Code: "ko", Label: "한국어"},
	{Code: "fr", Label: "Français"},
	{Code: "de", Label: "Deutsch"},
	{Code: "es", Label: "Español"},
	{Code: "ru", Label: "Русский"},
}

// LangLabel returns the display label for a language code, or the code itself if unknown.
func LangLabel(code string) string {
	for _, l := range SupportedLanguages {
		if l.Code == code {
			return l.Label
		}
	}
	return code
}

// DetectSourceLang uses a lightweight Unicode script heuristic to infer the source language.
func DetectSourceLang(text string) string {
	var hasKana, hasHangul, hasHan, hasCyrillic, hasLatin bool

	for _, r := range text {
		switch {
		case unicode.In(r, unicode.Hiragana, unicode.Katakana):
			hasKana = true
		case unicode.Is(unicode.Hangul, r):
			hasHangul = true
		case unicode.Is(unicode.Han, r):
			hasHan = true
		case unicode.Is(unicode.Cyrillic, r):
			hasCyrillic = true
		case unicode.Is(unicode.Latin, r):
			hasLatin = true
		}
	}

	switch {
	case hasKana:
		return "ja"
	case hasHangul:
		return "ko"
	case hasHan:
		return "zh-Hans"
	case hasCyrillic:
		return "ru"
	case hasLatin:
		return "en"
	default:
		return "en"
	}
}

// ResolveTargetLang resolves automatic source and target languages.
// When sourceLang is empty or "auto", it is detected from text.
// When targetLang is empty or "auto", defaultTarget (default "zh-Hans") is used.
// When sourceLang is empty or "auto" and the detected source matches the target language
// family, it automatically flips to secondaryTarget (if target matches defaultTarget) or
// back to defaultTarget (otherwise).
func ResolveTargetLang(text, sourceLang, targetLang, defaultTarget, secondaryTarget string) (resolvedSource, resolvedTarget string) {
	return ResolveTargetLangWithDetector(text, sourceLang, targetLang, defaultTarget, secondaryTarget, nil)
}

// ResolveTargetLangWithDetector resolves automatic source and target languages using
// detectFn when provided (falling back to DetectSourceLang if detectFn is nil or returns "").
func ResolveTargetLangWithDetector(text, sourceLang, targetLang, defaultTarget, secondaryTarget string, detectFn func(string) string) (resolvedSource, resolvedTarget string) {
	autoSource := sourceLang == "" || sourceLang == "auto"
	if autoSource {
		if detectFn != nil {
			resolvedSource = detectFn(text)
		}
		if resolvedSource == "" {
			resolvedSource = DetectSourceLang(text)
		}
	} else {
		resolvedSource = sourceLang
	}

	if defaultTarget == "" {
		defaultTarget = "zh-Hans"
	}
	if secondaryTarget == "" {
		secondaryTarget = "en"
	}

	if targetLang == "" || targetLang == "auto" {
		resolvedTarget = defaultTarget
	} else {
		resolvedTarget = targetLang
	}

	if autoSource && sameLanguageFamily(resolvedSource, resolvedTarget) {
		if sameLanguageFamily(resolvedTarget, defaultTarget) {
			resolvedTarget = secondaryTarget
		} else {
			resolvedTarget = defaultTarget
		}
	}

	return resolvedSource, resolvedTarget
}

func sameLanguageFamily(a, b string) bool {
	if a == b {
		return true
	}
	return strings.HasPrefix(a, "zh") && strings.HasPrefix(b, "zh")
}

// ServiceKind identifies the backend protocol for a translation service.
type ServiceKind string

const (
	KindOpenAI ServiceKind = "openai"
	KindDeepL  ServiceKind = "deepl"
	KindApple  ServiceKind = "apple"
)

// ServiceMode controls how LLM-based translation services process the input text.
type ServiceMode string

const (
	ModeTranslate ServiceMode = "translate"
	ModePolish    ServiceMode = "polish"
	ModeCustom    ServiceMode = "custom"
)

// ServiceStrategy controls when a translation service runs automatically vs on demand.
type ServiceStrategy string

const (
	StrategyNormal           ServiceStrategy = "normal"
	StrategyRememberCollapse ServiceStrategy = "remember_collapse"
	StrategyAlwaysCollapse   ServiceStrategy = "always_collapse"
	StrategyPinToBar         ServiceStrategy = "pin_to_bar"
	StrategyDisabled         ServiceStrategy = "disabled"
)

// ServiceConfig describes a configured translation provider.
// API keys are never stored in ServiceConfig; they are retrieved via SecretStore using KeychainAccount(ID).
type ServiceConfig struct {
	ID           string          `json:"id"`
	Name         string          `json:"name"`
	Kind         ServiceKind     `json:"kind"`
	Preset       string          `json:"preset"` // "apple" | "chatgpt" | "deepseek" | "deepl" | "custom"
	Enabled      bool            `json:"enabled"`
	Strategy     ServiceStrategy `json:"strategy,omitempty"`
	Collapsed    bool            `json:"collapsed,omitempty"`
	Mode         ServiceMode     `json:"mode,omitempty"`
	BaseURL      string          `json:"base_url,omitempty"`
	APIPath      string          `json:"api_path,omitempty"`
	Model        string          `json:"model,omitempty"`
	SystemPrompt string          `json:"system_prompt,omitempty"`
	UserPrompt   string          `json:"user_prompt,omitempty"`
}

// EffectiveStrategy returns the resolved execution strategy for the service.
func (s ServiceConfig) EffectiveStrategy() ServiceStrategy {
	if !s.Enabled {
		return StrategyDisabled
	}
	if s.Strategy == "" {
		return StrategyNormal
	}
	return s.Strategy
}

// DefaultServices returns the built-in default translation service presets.
func DefaultServices() []ServiceConfig {
	return []ServiceConfig{
		{
			ID:      "apple",
			Name:    "系统翻译",
			Kind:    KindApple,
			Preset:  "apple",
			Enabled: true,
		},
		{
			ID:      "chatgpt",
			Name:    "ChatGPT",
			Kind:    KindOpenAI,
			Preset:  "chatgpt",
			Enabled: false,
			Mode:    ModeTranslate,
			BaseURL: "https://api.openai.com",
			APIPath: "/v1/chat/completions",
			Model:   "gpt-6-luna",
		},
		{
			ID:      "deepseek",
			Name:    "DeepSeek",
			Kind:    KindOpenAI,
			Preset:  "deepseek",
			Enabled: false,
			Mode:    ModeTranslate,
			BaseURL: "https://api.deepseek.com",
			APIPath: "/v1/chat/completions",
			Model:   "deepseek-flash",
		},
		{
			ID:      "deepl",
			Name:    "DeepL 翻译",
			Kind:    KindDeepL,
			Preset:  "deepl",
			Enabled: false,
		},
	}
}

// Request represents a translation request.
type Request struct {
	Text            string `json:"text"`
	SourceLang      string `json:"source_lang"`
	TargetLang      string `json:"target_lang"`
	DefaultTarget   string `json:"default_target"`
	SecondaryTarget string `json:"secondary_target"`
	BypassCache     bool   `json:"bypass_cache,omitempty"`
}

// SectionUpdate represents a live streaming or completed UI section for a single service.
type SectionUpdate struct {
	ServiceID   string          `json:"service_id"`
	ServiceName string          `json:"service_name"`
	Body        string          `json:"body"`
	IsStreaming bool            `json:"is_streaming"`
	IsError     bool            `json:"is_error"`
	Strategy    ServiceStrategy `json:"strategy,omitempty"`
	Collapsed   bool            `json:"collapsed,omitempty"`
	Idle        bool            `json:"idle,omitempty"`
}

// TranslatePrefs stores Bob-style translation window and workflow preferences.
type TranslatePrefs struct {
	SelectionWindowLocation string  `json:"selection_window_location,omitempty"`
	InputWindowLocation     string  `json:"input_window_location,omitempty"`
	KeepViewState           bool    `json:"keep_view_state,omitempty"`
	PinStaysInSpace         bool    `json:"pin_stays_in_space,omitempty"`
	AutoCopyResult          bool    `json:"auto_copy_result,omitempty"`
	AutoCopyOCR             bool    `json:"auto_copy_ocr,omitempty"`
	ReplaceNewlines         bool    `json:"replace_newlines,omitempty"`
	RemoveHyphenSpace       bool    `json:"remove_hyphen_space,omitempty"`
	AutoSpeakSource         bool    `json:"auto_speak_source,omitempty"`
	FontSize                float64 `json:"font_size,omitempty"`
}

// DefaultTranslatePrefs returns the default translation window preferences.
func DefaultTranslatePrefs() TranslatePrefs {
	return TranslatePrefs{
		SelectionWindowLocation: "cursor",
		InputWindowLocation:     "center",
		FontSize:                13,
	}
}

// NormalizeTranslatePrefs fills empty fields with defaults and clamps FontSize to [11, 20].
func NormalizeTranslatePrefs(p TranslatePrefs) TranslatePrefs {
	switch p.SelectionWindowLocation {
	case "cursor", "last", "center":
	default:
		p.SelectionWindowLocation = "cursor"
	}
	switch p.InputWindowLocation {
	case "cursor", "last", "center":
	default:
		p.InputWindowLocation = "center"
	}
	if p.FontSize <= 0 {
		p.FontSize = 13
	} else if p.FontSize < 11 {
		p.FontSize = 11
	} else if p.FontSize > 20 {
		p.FontSize = 20
	}
	return p
}

var pdfHyphenRe = regexp.MustCompile(`([A-Za-z])-(?:\r?\n[ \t]*| )([A-Za-z])`)

// CleanSelectionText normalizes PDF hyphenated line breaks and newlines in grabbed text.
func CleanSelectionText(text string, replaceNewlines, removeHyphenSpace bool) string {
	out := text
	if removeHyphenSpace {
		for {
			next := pdfHyphenRe.ReplaceAllString(out, "$1$2")
			if next == out {
				break
			}
			out = next
		}
	}
	if replaceNewlines {
		out = strings.ReplaceAll(out, "\r\n", "\n")
		out = strings.ReplaceAll(out, "\n", " ")
		out = strings.Join(strings.Fields(out), " ")
	}
	return out
}

// Result represents the final translation output for a single service.
type Result struct {
	ServiceID   string `json:"service_id"`
	ServiceName string `json:"service_name"`
	Text        string `json:"text"`
	IsError     bool   `json:"is_error"`
}

// SecretStore abstracts secure credential storage (e.g. macOS Keychain).
type SecretStore interface {
	Get(key string) (string, error)
	Set(key, val string) error
	Delete(key string) error
}

// AppleTranslator abstracts the native macOS Apple Translation bridge.
type AppleTranslator interface {
	Available() bool
	Translate(ctx context.Context, text, sourceLang, targetLang string) (string, error)
}

// KeychainAccount returns the secret storage key for a translation service's API key.
func KeychainAccount(serviceID string) string {
	return "translate.apikey." + serviceID
}
