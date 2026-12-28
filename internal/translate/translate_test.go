package translate

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type memSecretStore struct {
	mu   sync.Mutex
	data map[string]string
}

func newMemSecretStore(initial map[string]string) *memSecretStore {
	cp := make(map[string]string, len(initial))
	for k, v := range initial {
		cp[k] = v
	}
	return &memSecretStore{data: cp}
}

func (m *memSecretStore) Get(key string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	v, ok := m.data[key]
	if !ok {
		return "", errors.New("not found")
	}
	return v, nil
}

func (m *memSecretStore) Set(key, val string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.data[key] = val
	return nil
}

func (m *memSecretStore) Delete(key string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.data, key)
	return nil
}

type mockAppleTranslator struct {
	available bool
	fn        func(ctx context.Context, text, sourceLang, targetLang string) (string, error)
}

func (m *mockAppleTranslator) Available() bool { return m.available }
func (m *mockAppleTranslator) Translate(ctx context.Context, text, sourceLang, targetLang string) (string, error) {
	if m.fn != nil {
		return m.fn(ctx, text, sourceLang, targetLang)
	}
	return "", errors.New("not implemented")
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

func TestDetectSourceLang(t *testing.T) {
	cases := []struct {
		text string
		want string
	}{
		{"Hello, world!", "en"},
		{"你好，世界", "zh-Hans"},
		{"Go语言编程", "zh-Hans"},
		{"日本語を勉強しています", "ja"},
		{"カタカナ", "ja"},
		{"안녕하세요", "ko"},
		{"Привет мир", "ru"},
		{"12345 !@#", "en"},
		{"", "en"},
	}

	for _, tc := range cases {
		if got := DetectSourceLang(tc.text); got != tc.want {
			t.Errorf("DetectSourceLang(%q) = %q, want %q", tc.text, got, tc.want)
		}
	}
}

func TestResolveTargetLang(t *testing.T) {
	src, tgt := ResolveTargetLang("Hello world", "auto", "auto", "", "")
	if src != "en" || tgt != "zh-Hans" {
		t.Fatalf("got (%q, %q), want (en, zh-Hans)", src, tgt)
	}

	src, tgt = ResolveTargetLang("你好世界", "", "", "", "")
	if src != "zh-Hans" || tgt != "en" {
		t.Fatalf("got (%q, %q), want (zh-Hans, en)", src, tgt)
	}

	src, tgt = ResolveTargetLang("测试", "auto", "zh-Hans", "zh-Hans", "en")
	if src != "zh-Hans" || tgt != "en" {
		t.Fatalf("got (%q, %q), want (zh-Hans, en)", src, tgt)
	}

	src, tgt = ResolveTargetLang("Hello", "auto", "en", "zh-Hans", "en")
	if src != "en" || tgt != "zh-Hans" {
		t.Fatalf("got (%q, %q), want (en, zh-Hans)", src, tgt)
	}

	src, tgt = ResolveTargetLang("繁體中文", "zh-Hant", "auto", "zh-Hans", "en")
	if src != "zh-Hant" || tgt != "zh-Hans" {
		t.Fatalf("got (%q, %q), want (zh-Hant, zh-Hans)", src, tgt)
	}

	src, tgt = ResolveTargetLang("Bonjour", "fr", "ja", "zh-Hans", "en")
	if src != "fr" || tgt != "ja" {
		t.Fatalf("got (%q, %q), want (fr, ja)", src, tgt)
	}
}

func TestDefaultServicesAndKeychainAccount(t *testing.T) {
	svcs := DefaultServices()
	if len(svcs) != 4 {
		t.Fatalf("DefaultServices() len = %d, want 4", len(svcs))
	}
	if svcs[0].ID != "apple" || !svcs[0].Enabled || svcs[0].Kind != KindApple {
		t.Fatalf("unexpected first preset: %+v", svcs[0])
	}
	if svcs[1].ID != "chatgpt" || svcs[1].Model != "gpt-6-luna" {
		t.Fatalf("unexpected chatgpt preset: %+v", svcs[1])
	}
	if svcs[2].ID != "deepseek" || svcs[2].Model != "deepseek-flash" {
		t.Fatalf("unexpected deepseek preset: %+v", svcs[2])
	}
	if KeychainAccount("chatgpt") != "translate.apikey.chatgpt" {
		t.Fatalf("KeychainAccount(chatgpt) = %q", KeychainAccount("chatgpt"))
	}
	if LangLabel("zh-Hans") != "简体中文" {
		t.Fatalf("LangLabel(zh-Hans) = %q", LangLabel("zh-Hans"))
	}
}

func TestBuildOpenAIURL(t *testing.T) {
	cases := []struct {
		base, path, want string
	}{
		{"https://api.openai.com", "/v1/chat/completions", "https://api.openai.com/v1/chat/completions"},
		{"https://api.openai.com/", "v1/chat/completions", "https://api.openai.com/v1/chat/completions"},
		{"https://example.com/proxy/", "/chat/completions", "https://example.com/proxy/chat/completions"},
		{"", "", "https://api.openai.com/v1/chat/completions"},
	}
	for _, tc := range cases {
		if got := buildOpenAIURL(tc.base, tc.path); got != tc.want {
			t.Errorf("buildOpenAIURL(%q, %q) = %q, want %q", tc.base, tc.path, got, tc.want)
		}
	}
}

func TestOpenAISSEStreamingAndReasoningFilter(t *testing.T) {
	var gotAuth string
	var gotReq openAIChatRequest

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		body, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(body, &gotReq)

		w.Header().Set("Content-Type", "text/event-stream")
		flusher, _ := w.(http.Flusher)

		events := []string{
			`data: {"choices":[{"delta":{"reasoning_content":"let me think..."}}]}`,
			`data: {"choices":[{"delta":{"content":"你好"}}]}`,
			`data: {"choices":[{"delta":{"reasoning_content":"more thinking","content":"，世界"}}]}`,
			`data: [DONE]`,
		}
		for _, ev := range events {
			fmt.Fprintf(w, "%s\n\n", ev)
			if flusher != nil {
				flusher.Flush()
			}
		}
	}))
	defer srv.Close()

	svc := ServiceConfig{
		ID:      "deepseek",
		Kind:    KindOpenAI,
		Mode:    ModeTranslate,
		BaseURL: srv.URL + "/",
		APIPath: "v1/chat/completions",
		Model:   "deepseek-reasoner",
	}

	var deltas []string
	out, err := translateOpenAI(context.Background(), srv.Client(), svc, "sk-test", "Hello, world", "en", "zh-Hans", func(d string) {
		deltas = append(deltas, d)
	})
	if err != nil {
		t.Fatalf("translateOpenAI failed: %v", err)
	}
	if out != "你好，世界" {
		t.Fatalf("out = %q, want %q", out, "你好，世界")
	}
	if strings.Join(deltas, "|") != "你好|，世界" {
		t.Fatalf("deltas = %v, want [你好 ，世界]", deltas)
	}
	if gotAuth != "Bearer sk-test" {
		t.Fatalf("Authorization = %q, want Bearer sk-test", gotAuth)
	}
	if !gotReq.Stream || gotReq.Model != "deepseek-reasoner" {
		t.Fatalf("unexpected request: %+v", gotReq)
	}
}

func TestOpenAICustomAndPolishModes(t *testing.T) {
	var captured []openAIChatRequest
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var req openAIChatRequest
		_ = json.Unmarshal(body, &req)
		captured = append(captured, req)

		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"choices": []map[string]any{
				{"message": map[string]string{"content": "ok"}},
			},
		})
	}))
	defer srv.Close()

	// Polish mode + JSON fallback
	polishSvc := ServiceConfig{
		Kind:    KindOpenAI,
		Mode:    ModePolish,
		BaseURL: srv.URL,
		Model:   "gpt-4.1-mini",
	}
	out, err := translateOpenAI(context.Background(), srv.Client(), polishSvc, "k", "me go store", "en", "en", nil)
	if err != nil || out != "ok" {
		t.Fatalf("polish fallback got (%q, %v)", out, err)
	}

	// Custom mode with template variables
	customSvc := ServiceConfig{
		Kind:         KindOpenAI,
		Mode:         ModeCustom,
		BaseURL:      srv.URL,
		Model:        "gpt-4.1-mini",
		SystemPrompt: "From {{source_lang}} to {{target_lang}}",
		UserPrompt:   "Translate: {{text}}",
	}
	_, err = translateOpenAI(context.Background(), srv.Client(), customSvc, "k", "hello", "en", "ja", nil)
	if err != nil {
		t.Fatalf("custom mode failed: %v", err)
	}

	if len(captured) != 2 {
		t.Fatalf("captured len = %d, want 2", len(captured))
	}
	if !strings.Contains(captured[0].Messages[0].Content, "Polish") {
		t.Fatalf("expected polish system prompt, got %q", captured[0].Messages[0].Content)
	}
	if captured[1].Messages[0].Content != "From en to ja" || captured[1].Messages[1].Content != "Translate: hello" {
		t.Fatalf("unexpected custom messages: %+v", captured[1].Messages)
	}
}

func TestOpenAIHTTPErrorAndCancellation(t *testing.T) {
	errSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"error":{"message":"invalid api key"}}`))
	}))
	defer errSrv.Close()

	_, err := translateOpenAI(context.Background(), errSrv.Client(), ServiceConfig{
		Kind:    KindOpenAI,
		BaseURL: errSrv.URL,
	}, "bad", "hi", "en", "zh-Hans", nil)
	if err == nil || !strings.Contains(err.Error(), "HTTP 401: invalid api key") {
		t.Fatalf("expected 401 error, got %v", err)
	}

	// Cancellation mid-stream
	started := make(chan struct{})
	slowSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher, _ := w.(http.Flusher)
		_, _ = fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"part1\"}}]}\n\n")
		if flusher != nil {
			flusher.Flush()
		}
		close(started)
		<-r.Context().Done()
	}))
	defer slowSrv.Close()

	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		<-started
		time.Sleep(20 * time.Millisecond)
		cancel()
	}()

	_, err = translateOpenAI(ctx, slowSrv.Client(), ServiceConfig{
		Kind:    KindOpenAI,
		BaseURL: slowSrv.URL,
	}, "k", "hi", "en", "zh-Hans", nil)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("expected context.Canceled, got %v", err)
	}
}

func TestDeepLRoutingAndLanguageMapping(t *testing.T) {
	var seenHost string
	var seenAuth string
	var seenBody deepLRequest

	client := &http.Client{
		Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			seenHost = r.URL.Host
			seenAuth = r.Header.Get("Authorization")
			raw, _ := io.ReadAll(r.Body)
			_ = json.Unmarshal(raw, &seenBody)

			respBody := `{"translations":[{"detected_source_language":"EN","text":"你好"}]}`
			return &http.Response{
				StatusCode: http.StatusOK,
				Header:     http.Header{"Content-Type": []string{"application/json"}},
				Body:       io.NopCloser(strings.NewReader(respBody)),
			}, nil
		}),
	}

	// Free key (:fx) -> api-free.deepl.com
	out, err := translateDeepL(context.Background(), client, ServiceConfig{Kind: KindDeepL}, "abc:fx", "Hello", "en", "zh-Hans")
	if err != nil {
		t.Fatalf("DeepL free failed: %v", err)
	}
	if out != "你好" {
		t.Fatalf("out = %q, want 你好", out)
	}
	if seenHost != "api-free.deepl.com" {
		t.Fatalf("free host = %q, want api-free.deepl.com", seenHost)
	}
	if seenAuth != "DeepL-Auth-Key abc:fx" {
		t.Fatalf("auth = %q", seenAuth)
	}
	if seenBody.SourceLang != "EN" || seenBody.TargetLang != "ZH-HANS" {
		t.Fatalf("lang mapping got source=%q target=%q", seenBody.SourceLang, seenBody.TargetLang)
	}

	// Pro key -> api.deepl.com, target en -> EN-US
	_, err = translateDeepL(context.Background(), client, ServiceConfig{Kind: KindDeepL}, "pro-key", "こんにちは", "ja", "en")
	if err != nil {
		t.Fatalf("DeepL pro failed: %v", err)
	}
	if seenHost != "api.deepl.com" {
		t.Fatalf("pro host = %q, want api.deepl.com", seenHost)
	}
	if seenBody.SourceLang != "JA" || seenBody.TargetLang != "EN-US" {
		t.Fatalf("lang mapping got source=%q target=%q", seenBody.SourceLang, seenBody.TargetLang)
	}

	// zh-Hans / zh-Hant source_lang -> ZH; pt-br -> PT
	_, err = translateDeepL(context.Background(), client, ServiceConfig{Kind: KindDeepL}, "pro-key", "测试", "zh-Hans", "en")
	if err != nil {
		t.Fatalf("DeepL zh-Hans source failed: %v", err)
	}
	if seenBody.SourceLang != "ZH" || seenBody.TargetLang != "EN-US" {
		t.Fatalf("zh-Hans source mapping got source=%q target=%q", seenBody.SourceLang, seenBody.TargetLang)
	}
	_, err = translateDeepL(context.Background(), client, ServiceConfig{Kind: KindDeepL}, "pro-key", "測試", "zh-Hant", "en")
	if err != nil {
		t.Fatalf("DeepL zh-Hant source failed: %v", err)
	}
	if seenBody.SourceLang != "ZH" {
		t.Fatalf("zh-Hant source mapping got source=%q, want ZH", seenBody.SourceLang)
	}

	// auto source -> source_lang omitted from JSON payload
	var rawPayload map[string]any
	omittedClient := &http.Client{
		Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			raw, _ := io.ReadAll(r.Body)
			_ = json.Unmarshal(raw, &rawPayload)
			return &http.Response{
				StatusCode: http.StatusOK,
				Header:     http.Header{"Content-Type": []string{"application/json"}},
				Body:       io.NopCloser(strings.NewReader(`{"translations":[{"text":"Test"}]}`)),
			}, nil
		}),
	}
	_, err = translateDeepL(context.Background(), omittedClient, ServiceConfig{Kind: KindDeepL}, "pro-key", "测试", "auto", "en")
	if err != nil {
		t.Fatalf("DeepL auto source failed: %v", err)
	}
	if _, exists := rawPayload["source_lang"]; exists {
		t.Fatalf("expected source_lang to be omitted when auto, got %v", rawPayload["source_lang"])
	}

	// Missing key
	if _, err := translateDeepL(context.Background(), client, ServiceConfig{Kind: KindDeepL}, "", "hi", "en", "zh-Hans"); err == nil {
		t.Fatal("expected error for empty DeepL key")
	}
}

func TestManagerTranslateAllConcurrencyAndOrder(t *testing.T) {
	openAISrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher, _ := w.(http.Flusher)
		_, _ = fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"Open\"}}]}\n\n")
		if flusher != nil {
			flusher.Flush()
		}
		time.Sleep(15 * time.Millisecond)
		_, _ = fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"AI译文\"}}]}\n\n")
		_, _ = fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer openAISrv.Close()

	var seenDeepLPayload map[string]any
	deepLSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &seenDeepLPayload)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"translations":[{"text":"DeepL译文"}]}`))
	}))
	defer deepLSrv.Close()

	mgr := &Manager{
		Secrets: newMemSecretStore(map[string]string{
			KeychainAccount("chatgpt"): "sk-openai",
			KeychainAccount("deepl"):   "dl-key:fx",
		}),
		Apple: &mockAppleTranslator{
			available: true,
			fn: func(ctx context.Context, text, src, tgt string) (string, error) {
				return fmt.Sprintf("Apple(%s->%s):%s", src, tgt, text), nil
			},
		},
		Client: openAISrv.Client(),
	}

	services := []ServiceConfig{
		{ID: "apple", Name: "系统翻译", Kind: KindApple, Preset: "apple", Enabled: true},
		{ID: "chatgpt", Name: "ChatGPT", Kind: KindOpenAI, Preset: "chatgpt", Enabled: true, Mode: ModeTranslate, BaseURL: openAISrv.URL},
		{ID: "deepl", Name: "DeepL 翻译", Kind: KindDeepL, Preset: "deepl", Enabled: true, BaseURL: deepLSrv.URL},
		{ID: "disabled", Name: "Disabled", Kind: KindOpenAI, Enabled: false},
	}

	var snapshots [][]SectionUpdate
	results := mgr.TranslateAll(context.Background(), services, Request{
		Text: "Hello",
	}, func(u []SectionUpdate) {
		snapshots = append(snapshots, u)
	})

	if len(snapshots) < 2 {
		t.Fatalf("expected multiple snapshots, got %d", len(snapshots))
	}
	// First snapshot should have all 3 active services in IsStreaming state.
	first := snapshots[0]
	if len(first) != 3 || !first[0].IsStreaming || !first[1].IsStreaming || !first[2].IsStreaming {
		t.Fatalf("unexpected initial snapshot: %+v", first)
	}

	if len(results) != 3 {
		t.Fatalf("results len = %d, want 3", len(results))
	}
	if results[0].ServiceID != "apple" || results[0].Text != "Apple(en->zh-Hans):Hello" {
		t.Fatalf("unexpected result[0]: %+v", results[0])
	}
	if results[1].ServiceID != "chatgpt" || results[1].Text != "OpenAI译文" {
		t.Fatalf("unexpected result[1]: %+v", results[1])
	}
	if results[2].ServiceID != "deepl" || results[2].Text != "DeepL译文" {
		t.Fatalf("unexpected result[2]: %+v", results[2])
	}
	if _, exists := seenDeepLPayload["source_lang"]; exists {
		t.Fatalf("expected DeepL source_lang omitted when req.SourceLang is empty/auto, got %v", seenDeepLPayload["source_lang"])
	}
}

func TestManagerFallbackWhenNoneEnabled(t *testing.T) {
	// With Apple available -> falls back to Apple.
	mgr := &Manager{
		Apple: &mockAppleTranslator{
			available: true,
			fn: func(ctx context.Context, text, src, tgt string) (string, error) {
				return "苹果翻译", nil
			},
		},
	}
	res := mgr.TranslateAll(context.Background(), nil, Request{Text: "Hello"}, nil)
	if len(res) != 1 || res[0].ServiceID != "apple" || res[0].Text != "苹果翻译" || res[0].IsError {
		t.Fatalf("unexpected fallback result: %+v", res)
	}

	// Without Apple available -> returns error result.
	mgrNoApple := &Manager{}
	res = mgrNoApple.TranslateAll(context.Background(), nil, Request{Text: "Hello"}, nil)
	if len(res) != 1 || !res[0].IsError {
		t.Fatalf("expected error result when no services available, got %+v", res)
	}
}

func TestManagerTestService(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer override-key" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"你好，世界！"}}]}`))
	}))
	defer srv.Close()

	mgr := &Manager{
		Secrets: newMemSecretStore(map[string]string{
			KeychainAccount("chatgpt"): "stored-key",
		}),
		Client: srv.Client(),
	}

	out, err := mgr.TestService(context.Background(), ServiceConfig{
		ID:      "chatgpt",
		Kind:    KindOpenAI,
		Mode:    ModePolish, // TestService should still run translation for "Hello, world!"
		BaseURL: srv.URL,
		Model:   "gpt-4.1-mini",
	}, "override-key")
	if err != nil {
		t.Fatalf("TestService failed: %v", err)
	}
	if out != "你好，世界！" {
		t.Fatalf("out = %q, want 你好，世界！", out)
	}
}

func TestServiceStrategyAndPrefs(t *testing.T) {
	if got := (ServiceConfig{Enabled: false, Strategy: StrategyNormal}).EffectiveStrategy(); got != StrategyDisabled {
		t.Fatalf("disabled service EffectiveStrategy = %q, want disabled", got)
	}
	if got := (ServiceConfig{Enabled: true}).EffectiveStrategy(); got != StrategyNormal {
		t.Fatalf("empty strategy EffectiveStrategy = %q, want normal", got)
	}
	if got := (ServiceConfig{Enabled: true, Strategy: StrategyPinToBar}).EffectiveStrategy(); got != StrategyPinToBar {
		t.Fatalf("pin_to_bar EffectiveStrategy = %q", got)
	}

	if !ShouldAutoTranslate(ServiceConfig{Enabled: true, Strategy: StrategyNormal}) {
		t.Fatal("normal should auto translate")
	}
	if !ShouldAutoTranslate(ServiceConfig{Enabled: true, Strategy: StrategyRememberCollapse, Collapsed: false}) {
		t.Fatal("expanded remember_collapse should auto translate")
	}
	if ShouldAutoTranslate(ServiceConfig{Enabled: true, Strategy: StrategyRememberCollapse, Collapsed: true}) {
		t.Fatal("collapsed remember_collapse should not auto translate")
	}
	if ShouldAutoTranslate(ServiceConfig{Enabled: true, Strategy: StrategyAlwaysCollapse}) {
		t.Fatal("always_collapse should not auto translate")
	}
	if ShouldAutoTranslate(ServiceConfig{Enabled: true, Strategy: StrategyPinToBar}) {
		t.Fatal("pin_to_bar should not auto translate")
	}

	def := DefaultTranslatePrefs()
	if def.SelectionWindowLocation != "cursor" || def.InputWindowLocation != "center" || def.FontSize != 13 {
		t.Fatalf("unexpected DefaultTranslatePrefs: %+v", def)
	}
	norm := NormalizeTranslatePrefs(TranslatePrefs{SelectionWindowLocation: "bad", InputWindowLocation: "last", FontSize: 30})
	if norm.SelectionWindowLocation != "cursor" || norm.InputWindowLocation != "last" || norm.FontSize != 20 {
		t.Fatalf("unexpected NormalizeTranslatePrefs: %+v", norm)
	}
	normLow := NormalizeTranslatePrefs(TranslatePrefs{FontSize: 5})
	if normLow.FontSize != 11 {
		t.Fatalf("expected FontSize clamped to 11, got %v", normLow.FontSize)
	}
}

func TestCleanSelectionText(t *testing.T) {
	raw := "This is a hyphen-\nated word and algo- rithm.\r\nSecond   line."
	if got := CleanSelectionText(raw, false, false); got != raw {
		t.Fatalf("expected unchanged text when flags false, got %q", got)
	}
	if got := CleanSelectionText(raw, false, true); got != "This is a hyphenated word and algorithm.\r\nSecond   line." {
		t.Fatalf("removeHyphenSpace only = %q", got)
	}
	if got := CleanSelectionText(raw, true, true); got != "This is a hyphenated word and algorithm. Second line." {
		t.Fatalf("both flags = %q", got)
	}
}

func TestTranslateAllStrategiesAndTranslateSingle(t *testing.T) {
	var called []string
	var mu sync.Mutex
	recordCall := func(id string) {
		mu.Lock()
		defer mu.Unlock()
		called = append(called, id)
	}

	openAISrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		recordCall("openai")
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"Single\"}}]}\n\n")
		_, _ = fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":\"译文\"}}]}\n\n")
		_, _ = fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer openAISrv.Close()

	mgr := &Manager{
		Apple: &mockAppleTranslator{
			available: true,
			fn: func(ctx context.Context, text, src, tgt string) (string, error) {
				recordCall("apple")
				return "Apple译文", nil
			},
		},
		Client: openAISrv.Client(),
	}

	services := []ServiceConfig{
		{ID: "apple", Name: "系统翻译", Kind: KindApple, Enabled: true, Strategy: StrategyNormal},
		{ID: "chatgpt", Name: "ChatGPT", Kind: KindOpenAI, Enabled: true, Strategy: StrategyAlwaysCollapse, BaseURL: openAISrv.URL},
		{ID: "deepseek", Name: "DeepSeek", Kind: KindOpenAI, Enabled: true, Strategy: StrategyPinToBar, BaseURL: openAISrv.URL},
		{ID: "rem", Name: "Remember", Kind: KindOpenAI, Enabled: true, Strategy: StrategyRememberCollapse, Collapsed: true, BaseURL: openAISrv.URL},
		{ID: "off", Name: "Off", Kind: KindOpenAI, Enabled: false, Strategy: StrategyNormal, BaseURL: openAISrv.URL},
	}

	var lastSnap []SectionUpdate
	results := mgr.TranslateAll(context.Background(), services, Request{Text: "Hello"}, func(u []SectionUpdate) {
		lastSnap = u
	})

	if len(called) != 1 || called[0] != "apple" {
		t.Fatalf("expected only apple to auto-execute, got %v", called)
	}
	if len(results) != 1 || results[0].ServiceID != "apple" || results[0].Text != "Apple译文" {
		t.Fatalf("unexpected executed results: %+v", results)
	}
	if len(lastSnap) != 4 {
		t.Fatalf("expected 4 active sections (excluding disabled), got %d", len(lastSnap))
	}
	for _, idx := range []int{1, 2, 3} {
		if !lastSnap[idx].Idle || !lastSnap[idx].Collapsed || lastSnap[idx].IsStreaming {
			t.Fatalf("expected section %d to be idle+collapsed, got %+v", idx, lastSnap[idx])
		}
	}

	// Now trigger TranslateSingle on the always_collapse ChatGPT service.
	var singleUpdates []SectionUpdate
	res := mgr.TranslateSingle(context.Background(), services[1], Request{Text: "Hello"}, func(u SectionUpdate) {
		singleUpdates = append(singleUpdates, u)
	})
	if res.IsError || res.Text != "Single译文" {
		t.Fatalf("unexpected TranslateSingle result: %+v", res)
	}
	if len(singleUpdates) < 2 || singleUpdates[0].Idle || singleUpdates[0].Collapsed || !singleUpdates[0].IsStreaming {
		t.Fatalf("unexpected initial TranslateSingle update: %+v", singleUpdates)
	}
	last := singleUpdates[len(singleUpdates)-1]
	if last.IsStreaming || last.Idle || last.Collapsed || last.Body != "Single译文" {
		t.Fatalf("unexpected final TranslateSingle update: %+v", last)
	}
}

func TestTranslationCacheLRUAndTTL(t *testing.T) {
	now := time.Unix(1700000000, 0)
	cache := NewTranslationCache(2, 30*time.Minute)
	cache.now = func() time.Time { return now }

	k1 := CacheKey{ServiceID: "s1", NormalizedText: "a"}
	k2 := CacheKey{ServiceID: "s1", NormalizedText: "b"}
	k3 := CacheKey{ServiceID: "s1", NormalizedText: "c"}

	cache.Set(k1, "1")
	cache.Set(k2, "2")
	// Access k1 so k2 becomes LRU.
	if v, ok := cache.Get(k1); !ok || v != "1" {
		t.Fatalf("expected hit for k1, got (%q, %v)", v, ok)
	}
	// Inserting k3 should evict k2.
	cache.Set(k3, "3")
	if _, ok := cache.Get(k2); ok {
		t.Fatal("expected k2 to be evicted")
	}
	if v, ok := cache.Get(k1); !ok || v != "1" {
		t.Fatalf("expected k1 still present, got (%q, %v)", v, ok)
	}

	// Advance past TTL -> k1 expires.
	now = now.Add(31 * time.Minute)
	if _, ok := cache.Get(k1); ok {
		t.Fatal("expected k1 to expire after TTL")
	}
}

func TestManagerCacheHitMissBypassAndSingleflight(t *testing.T) {
	var calls atomic.Int32
	gate := make(chan struct{})

	mgr := &Manager{
		Apple: &mockAppleTranslator{
			available: true,
			fn: func(ctx context.Context, text, src, tgt string) (string, error) {
				calls.Add(1)
				<-gate
				return "译文:" + text, nil
			},
		},
	}
	svc := ServiceConfig{ID: "apple", Name: "Apple", Kind: KindApple, Enabled: true}

	// Launch 5 concurrent identical requests -> singleflight should coalesce into 1 backend call.
	var wg sync.WaitGroup
	results := make([]Result, 5)
	for i := 0; i < 5; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			results[idx] = mgr.TranslateSingle(context.Background(), svc, Request{Text: "  hello  "}, nil)
		}(i)
	}
	time.Sleep(15 * time.Millisecond)
	close(gate)
	wg.Wait()

	if got := calls.Load(); got != 1 {
		t.Fatalf("expected 1 backend call via singleflight, got %d", got)
	}
	for i, r := range results {
		if r.IsError || r.Text != "译文:  hello  " {
			t.Fatalf("unexpected result[%d]: %+v", i, r)
		}
	}

	// Subsequent identical request (even with different surrounding whitespace) hits cache.
	res2 := mgr.TranslateSingle(context.Background(), svc, Request{Text: "hello"}, nil)
	if res2.IsError || res2.Text != "译文:  hello  " {
		t.Fatalf("expected cache hit, got %+v", res2)
	}
	if got := calls.Load(); got != 1 {
		t.Fatalf("expected cache hit without backend call, got calls=%d", got)
	}

	// BypassCache=true forces a fresh backend call.
	res3 := mgr.TranslateSingle(context.Background(), svc, Request{Text: "hello", BypassCache: true}, nil)
	if res3.IsError || res3.Text != "译文:hello" {
		t.Fatalf("unexpected bypass result: %+v", res3)
	}
	if got := calls.Load(); got != 2 {
		t.Fatalf("expected 2 backend calls after BypassCache, got %d", got)
	}
}

func TestManagerDetectLangHook(t *testing.T) {
	var seenSrc, seenTgt string
	mgr := &Manager{
		DetectLang: func(text string) string {
			return "fr"
		},
		Apple: &mockAppleTranslator{
			available: true,
			fn: func(ctx context.Context, text, src, tgt string) (string, error) {
				seenSrc = src
				seenTgt = tgt
				return "ok", nil
			},
		},
	}
	svc := ServiceConfig{ID: "apple", Name: "Apple", Kind: KindApple, Enabled: true}
	res := mgr.TranslateSingle(context.Background(), svc, Request{
		Text:       "hello", // heuristic would say "en", hook overrides to "fr"
		SourceLang: "auto",
		TargetLang: "zh-Hans",
	}, nil)
	if res.IsError || seenSrc != "fr" || seenTgt != "zh-Hans" {
		t.Fatalf("expected DetectLang hook to resolve (fr, zh-Hans), got (%q, %q), res=%+v", seenSrc, seenTgt, res)
	}

	// Explicit SourceLang should not invoke DetectLang.
	res2 := mgr.TranslateSingle(context.Background(), svc, Request{
		Text:       "hello",
		SourceLang: "de",
		TargetLang: "en",
	}, nil)
	if res2.IsError || seenSrc != "de" || seenTgt != "en" {
		t.Fatalf("expected explicit (de, en), got (%q, %q)", seenSrc, seenTgt)
	}
}

func TestStreamingCoalescingAndTemperature(t *testing.T) {
	var gotTemp *float64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var req openAIChatRequest
		_ = json.Unmarshal(body, &req)
		gotTemp = req.Temperature

		w.Header().Set("Content-Type", "text/event-stream")
		flusher, _ := w.(http.Flusher)
		for i := 0; i < 100; i++ {
			_, _ = fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"x\"}}]}\n\n")
			if flusher != nil && i%20 == 0 {
				flusher.Flush()
			}
		}
		_, _ = fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer srv.Close()

	mgr := &Manager{Client: srv.Client()}
	svc := ServiceConfig{
		ID:      "openai",
		Name:    "OpenAI",
		Kind:    KindOpenAI,
		Enabled: true,
		Mode:    ModeTranslate,
		BaseURL: srv.URL,
		Model:   "gpt-4.1-mini",
	}

	var updateCount atomic.Int32
	var lastSnap []SectionUpdate
	results := mgr.TranslateAll(context.Background(), []ServiceConfig{svc}, Request{Text: "hello"}, func(u []SectionUpdate) {
		updateCount.Add(1)
		lastSnap = u
	})

	if len(results) != 1 || results[0].IsError || len(results[0].Text) != 100 {
		t.Fatalf("unexpected results: %+v", results)
	}
	if gotTemp == nil || *gotTemp != 0.0 {
		t.Fatalf("expected temperature 0.0 for ModeTranslate, got %v", gotTemp)
	}
	// With 100 rapid deltas and 20ms coalescing, updateCount should be far less than 100.
	if c := updateCount.Load(); c >= 30 {
		t.Fatalf("expected coalesced updates < 30 for 100 rapid tokens, got %d", c)
	}
	if len(lastSnap) != 1 || lastSnap[0].IsStreaming || len(lastSnap[0].Body) != 100 {
		t.Fatalf("unexpected final snapshot: %+v", lastSnap)
	}

	// Verify NewOptimizedHTTPClient settings.
	optClient := NewOptimizedHTTPClient()
	if optClient.Timeout != 0 {
		t.Fatalf("expected Timeout == 0 on optimized client, got %v", optClient.Timeout)
	}
	tr, ok := optClient.Transport.(*http.Transport)
	if !ok || !tr.ForceAttemptHTTP2 || tr.MaxIdleConns != 32 || tr.MaxIdleConnsPerHost != 8 {
		t.Fatalf("unexpected transport config: %+v", optClient.Transport)
	}
}

func BenchmarkTranslateAllStreaming(b *testing.B) {
	// Pre-build 500 SSE token lines.
	var ssePayload strings.Builder
	for i := 0; i < 500; i++ {
		ssePayload.WriteString("data: {\"choices\":[{\"delta\":{\"content\":\"tok\"}}]}\n\n")
	}
	ssePayload.WriteString("data: [DONE]\n\n")
	payloadBytes := []byte(ssePayload.String())

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = w.Write(payloadBytes)
	}))
	defer srv.Close()

	services := []ServiceConfig{
		{ID: "svc1", Name: "S1", Kind: KindOpenAI, Enabled: true, Mode: ModeTranslate, BaseURL: srv.URL, Model: "m1"},
		{ID: "svc2", Name: "S2", Kind: KindOpenAI, Enabled: true, Mode: ModeTranslate, BaseURL: srv.URL, Model: "m2"},
		{ID: "svc3", Name: "S3", Kind: KindOpenAI, Enabled: true, Mode: ModeTranslate, BaseURL: srv.URL, Model: "m3"},
	}

	mgr := &Manager{Client: srv.Client()}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		res := mgr.TranslateAll(context.Background(), services, Request{
			Text:        "benchmark",
			BypassCache: true,
		}, func(u []SectionUpdate) {})
		if len(res) != 3 {
			b.Fatalf("expected 3 results, got %d", len(res))
		}
	}
}
