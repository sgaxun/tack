package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"tack/internal/texthistory"
	"tack/internal/translate"
	capturemod "tack/modules/capture"
)

type mockCaptureService struct {
	mu           sync.Mutex
	opened       []string
	sections     [][]capturemod.TranslateSection
	secrets      map[string]string
	appleAvail   bool
	appleOut     string
	ranActions   []string
	selectedText string
	updateCh     chan []capturemod.TranslateSection
	spoken       []string
	playedAudio  [][]byte
	stoppedSpeak int
	speakCh      chan string
	audioCh      chan []byte
	panelPrefs   []capturemod.TranslatePanelPrefs
	metas        []string
	detectedLang string
	dictLookup   string
	copied       []string
	keychainGets int
}

func newMockCaptureService() *mockCaptureService {
	return &mockCaptureService{
		secrets:  make(map[string]string),
		updateCh: make(chan []capturemod.TranslateSection, 16),
		speakCh:  make(chan string, 16),
		audioCh:  make(chan []byte, 16),
	}
}

func (m *mockCaptureService) Configure(capturemod.Options) {}
func (m *mockCaptureService) Run(action string) {
	m.mu.Lock()
	m.ranActions = append(m.ranActions, action)
	m.mu.Unlock()
}
func (m *mockCaptureService) Displays() []string { return nil }
func (m *mockCaptureService) Shutdown()          {}
func (m *mockCaptureService) SetTranslateHandler(func(capturemod.TranslateEvent)) {
}
func (m *mockCaptureService) ConfigureTranslatePanel(prefs capturemod.TranslatePanelPrefs) {
	m.mu.Lock()
	m.panelPrefs = append(m.panelPrefs, prefs)
	m.mu.Unlock()
}
func (m *mockCaptureService) OpenTranslatePanel(sessionID, text, sourceLang, targetLang string, focusInput bool) {
	m.mu.Lock()
	m.opened = append(m.opened, sessionID+":"+text+":"+sourceLang+":"+targetLang)
	m.mu.Unlock()
}
func (m *mockCaptureService) SetTranslateMeta(sessionID, detectedLang, resolvedTarget, historyID string, starred bool) {
	m.mu.Lock()
	m.metas = append(m.metas, sessionID+":"+detectedLang+":"+resolvedTarget+":"+historyID)
	m.mu.Unlock()
}
func (m *mockCaptureService) UpdateTranslateSections(_ string, sections []capturemod.TranslateSection) {
	m.mu.Lock()
	cp := make([]capturemod.TranslateSection, len(sections))
	copy(cp, sections)
	m.sections = append(m.sections, cp)
	m.mu.Unlock()
	select {
	case m.updateCh <- cp:
	default:
	}
}
func (m *mockCaptureService) GrabSelectedText(context.Context) (string, error) {
	return m.selectedText, nil
}
func (m *mockCaptureService) KeychainGet(account string) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.keychainGets++
	return m.secrets[account], nil
}
func (m *mockCaptureService) KeychainSet(account, value string) error {
	m.mu.Lock()
	m.secrets[account] = value
	m.mu.Unlock()
	return nil
}
func (m *mockCaptureService) KeychainDelete(account string) error {
	m.mu.Lock()
	delete(m.secrets, account)
	m.mu.Unlock()
	return nil
}
func (m *mockCaptureService) AppleTranslateAvailable() bool { return m.appleAvail }
func (m *mockCaptureService) AppleTranslate(context.Context, string, string, string) (string, error) {
	return m.appleOut, nil
}
func (m *mockCaptureService) SpeakOffline(text, lang string, rate float64) {
	m.mu.Lock()
	m.spoken = append(m.spoken, text+":"+lang)
	m.mu.Unlock()
	select {
	case m.speakCh <- text + ":" + lang:
	default:
	}
}
func (m *mockCaptureService) PlayAudioData(data []byte) error {
	m.mu.Lock()
	cp := make([]byte, len(data))
	copy(cp, data)
	m.playedAudio = append(m.playedAudio, cp)
	m.mu.Unlock()
	select {
	case m.audioCh <- cp:
	default:
	}
	return nil
}
func (m *mockCaptureService) StopSpeaking() {
	m.mu.Lock()
	m.stoppedSpeak++
	m.mu.Unlock()
}
func (m *mockCaptureService) DetectLanguage(string) string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.detectedLang
}
func (m *mockCaptureService) LookupDictionary(string) string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.dictLookup
}
func (m *mockCaptureService) CopyText(text string) {
	m.mu.Lock()
	m.copied = append(m.copied, text)
	m.mu.Unlock()
}

func TestTranslateConfigDefaultsAndExport(t *testing.T) {
	var cfg config
	cfg.normalizeTranslate()

	if cfg.TranslateDefaultTarget != "zh-Hans" {
		t.Fatalf("expected default target zh-Hans, got %q", cfg.TranslateDefaultTarget)
	}
	if cfg.TranslateSecondaryTarget != "en" {
		t.Fatalf("expected secondary target en, got %q", cfg.TranslateSecondaryTarget)
	}
	if len(cfg.TranslateServices) != len(translate.DefaultServices()) {
		t.Fatalf("expected %d default services, got %d", len(translate.DefaultServices()), len(cfg.TranslateServices))
	}

	data, err := exportFullConfigJSON(cfg)
	if err != nil {
		t.Fatalf("exportFullConfigJSON failed: %v", err)
	}
	if strings.Contains(strings.ToLower(string(data)), "apikey") || strings.Contains(strings.ToLower(string(data)), "api_key") {
		t.Fatalf("exported config should never contain API key fields: %s", string(data))
	}

	var roundTrip config
	if err := json.Unmarshal(data, &roundTrip); err != nil {
		t.Fatalf("unmarshal exported config failed: %v", err)
	}
	if len(roundTrip.TranslateServices) != len(cfg.TranslateServices) {
		t.Fatalf("round-trip services count mismatch: %d vs %d", len(roundTrip.TranslateServices), len(cfg.TranslateServices))
	}
}

func TestTranslateShortcutsOverview(t *testing.T) {
	var cfg config
	cfg.TranslateSelectionShortcut = "cmd+shift+t"
	cfg.TranslateScreenshotShortcut = "cmd+shift+s"
	cfg.TranslateInputShortcut = "cmd+shift+i"

	entries := collectAllShortcuts(cfg)
	var count int
	for _, e := range entries {
		if e.Module == "识别与翻译" && e.TabIndex == 12 {
			count++
		}
	}
	if count != 3 {
		t.Fatalf("expected 3 translate shortcuts in overview, got %d", count)
	}
}

func TestHandleTranslateEventAndHistoryUpgrade(t *testing.T) {
	tmpDir := t.TempDir()
	t.Setenv("TACK_CONFIG", tmpDir+"/config.json")

	// Seed an OCR entry to upgrade.
	if err := texthistory.Save(textHistoryPath(), []texthistory.Entry{
		{
			ID:         "ocr-1",
			CreatedAt:  1700000000,
			Kind:       "ocr",
			SourceText: "Hello",
			RawText:    "Hello",
		},
	}); err != nil {
		t.Fatalf("seed texthistory failed: %v", err)
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"你好"}}]}`))
	}))
	defer srv.Close()

	mockSvc := newMockCaptureService()
	_ = mockSvc.KeychainSet(translate.KeychainAccount("custom-test"), "sk-test")

	a := &app{
		captureSvc: mockSvc,
		translateMgr: &translate.Manager{
			Secrets: captureSecretStore{svc: mockSvc},
			Apple:   captureAppleTranslator{svc: mockSvc},
			Client:  srv.Client(),
		},
	}
	a.cfg.normalizeTranslate()
	a.cfg.TranslateServices = []translate.ServiceConfig{
		{
			ID:      "custom-test",
			Name:    "Test LLM",
			Kind:    translate.KindOpenAI,
			Preset:  "custom",
			Enabled: true,
			Mode:    translate.ModeTranslate,
			BaseURL: srv.URL,
			APIPath: "/v1/chat/completions",
			Model:   "gpt-4.1-mini",
		},
	}

	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:       "ocr_translate",
		SessionID:  "sess-1",
		Text:       "Hello",
		SourceLang: "auto",
		TargetLang: "auto",
		HistoryID:  "ocr-1",
	})

	deadline := time.After(3 * time.Second)
	for {
		entries, err := texthistory.Load(textHistoryPath())
		if err == nil && len(entries) == 1 && entries[0].Kind == "ocr_translate" {
			if len(entries[0].Results) != 1 || entries[0].Results[0].Text != "你好" {
				t.Fatalf("unexpected upgraded results: %+v", entries[0].Results)
			}
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for ocr_translate history upgrade")
		case <-time.After(20 * time.Millisecond):
		}
	}
}

func TestRunInputTranslateDualAutoAndIdlePlaceholders(t *testing.T) {
	t.Setenv("TACK_CONFIG", t.TempDir()+"/config.json")
	mockSvc := newMockCaptureService()
	a := &app{captureSvc: mockSvc}
	a.cfg.normalizeTranslate()

	a.runInputTranslate()

	mockSvc.mu.Lock()
	opened := append([]string(nil), mockSvc.opened...)
	sections := append([][]capturemod.TranslateSection(nil), mockSvc.sections...)
	mockSvc.mu.Unlock()

	if len(opened) != 1 || !strings.HasSuffix(opened[0], "::auto:auto") {
		t.Fatalf("expected OpenTranslatePanel with auto:auto, got %v", opened)
	}
	if len(sections) != 1 || len(sections[0]) != 1 || sections[0][0].ID != "apple" || sections[0][0].Body != "" || sections[0][0].IsStreaming {
		t.Fatalf("expected idle apple placeholder section, got %+v", sections)
	}

	a.handleTranslateEvent(capturemod.TranslateEvent{Kind: "screenshot_translate"})
	deadline := time.After(2 * time.Second)
	for {
		mockSvc.mu.Lock()
		ran := append([]string(nil), mockSvc.ranActions...)
		mockSvc.mu.Unlock()
		if len(ran) == 1 && ran[0] == "screenshotTranslate" {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for screenshotTranslate action, got %v", ran)
		case <-time.After(10 * time.Millisecond):
		}
	}
}

func TestSpeakTextAndTTSFallback(t *testing.T) {
	t.Setenv("TACK_CONFIG", t.TempDir()+"/config.json")
	mockSvc := newMockCaptureService()
	a := &app{captureSvc: mockSvc}
	a.cfg.normalizeTranslate()

	// Offline provider via handleTranslateEvent("speak")
	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:       "speak",
		Text:       "Hello Tack",
		SourceLang: "auto",
	})
	select {
	case got := <-mockSvc.speakCh:
		if got != "Hello Tack:en" {
			t.Fatalf("expected Hello Tack:en, got %q", got)
		}
	case <-time.After(time.Second):
		t.Fatalf("timed out waiting for offline speech")
	}

	// Azure provider with missing Keychain key falls back to offline speech
	tts := translate.DefaultTTSConfig()
	tts.Provider = translate.TTSProviderAzure
	a.setTranslateTTS(tts)
	a.speakText("你好", "auto")
	select {
	case got := <-mockSvc.speakCh:
		if got != "你好:zh-Hans" {
			t.Fatalf("expected fallback 你好:zh-Hans, got %q", got)
		}
	case <-time.After(time.Second):
		t.Fatalf("timed out waiting for azure fallback speech")
	}

	// panel_closed stops speaking
	a.handleTranslateEvent(capturemod.TranslateEvent{Kind: "panel_closed"})
	mockSvc.mu.Lock()
	stopped := mockSvc.stoppedSpeak
	mockSvc.mu.Unlock()
	if stopped == 0 {
		t.Fatalf("expected StopSpeaking to be called on panel_closed")
	}
}

func TestTriggerServiceSetStrategyToggleStarAndCleanSelection(t *testing.T) {
	t.Setenv("TACK_CONFIG", t.TempDir()+"/config.json")

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"choices":[{"message":{"content":"你好，世界"}}]}`))
	}))
	defer srv.Close()

	mockSvc := newMockCaptureService()
	_ = mockSvc.KeychainSet(translate.KeychainAccount("svc-1"), "sk-test")

	a := &app{
		captureSvc: mockSvc,
		translateMgr: &translate.Manager{
			Secrets: captureSecretStore{svc: mockSvc},
			Apple:   captureAppleTranslator{svc: mockSvc},
			Client:  srv.Client(),
		},
	}
	a.cfg.normalizeTranslate()
	a.cfg.TranslateServices = []translate.ServiceConfig{
		{
			ID:       "svc-1",
			Name:     "Svc 1",
			Kind:     translate.KindOpenAI,
			Preset:   "custom",
			Enabled:  true,
			Strategy: translate.StrategyAlwaysCollapse,
			Mode:     translate.ModeTranslate,
			BaseURL:  srv.URL,
			APIPath:  "/v1/chat/completions",
			Model:    "gpt-6-luna",
		},
	}

	// Seed history entry so toggle_star and trigger_service history upsert can be tested.
	rec, err := texthistory.RecordTranslation(textHistoryPath(), texthistory.Entry{
		ID:         "hist-1",
		Kind:       "translate",
		SourceText: "Hello world",
		RawText:    "Hello world",
		SourceLang: "en",
		TargetLang: "zh-Hans",
		Results:    []texthistory.ResultItem{},
	})
	if err != nil {
		t.Fatalf("seed history failed: %v", err)
	}
	a.resetSessionState("sess-1", "Hello world", "auto", "auto", rec.ID, false)
	a.setSessionSections("sess-1", idleTranslateSections(a.cfg, mockSvc))

	// trigger_service executes Svc 1 and updates texthistory
	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:       "trigger_service",
		SessionID:  "sess-1",
		ServiceID:  "svc-1",
		Text:       "Hello world",
		SourceLang: "auto",
		TargetLang: "auto",
		HistoryID:  rec.ID,
	})

	deadline := time.After(3 * time.Second)
	for {
		entries, err := texthistory.Load(textHistoryPath())
		if err == nil && len(entries) == 1 && len(entries[0].Results) == 1 && entries[0].Results[0].Text == "你好，世界" {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for trigger_service history upsert")
		case <-time.After(15 * time.Millisecond):
		}
	}

	// set_service_strategy updates config
	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:      "set_service_strategy",
		ServiceID: "svc-1",
		Strategy:  string(translate.StrategyPinToBar),
	})
	if got := a.state().cfg.TranslateServices[0].Strategy; got != translate.StrategyPinToBar {
		t.Fatalf("expected StrategyPinToBar, got %q", got)
	}

	// toggle_star toggles Starred in texthistory
	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:      "toggle_star",
		SessionID: "sess-1",
		HistoryID: rec.ID,
	})
	deadline2 := time.After(2 * time.Second)
	for {
		entries, err := texthistory.Load(textHistoryPath())
		if err == nil && len(entries) == 1 && entries[0].Starred {
			break
		}
		select {
		case <-deadline2:
			t.Fatalf("timed out waiting for toggle_star")
		case <-time.After(15 * time.Millisecond):
		}
	}

	// CleanSelectionText removes PDF hyphenation & collapses newlines
	cleaned := translate.CleanSelectionText("multi-\nline\ntext", true, true)
	if cleaned != "multiline text" {
		t.Fatalf("expected 'multiline text', got %q", cleaned)
	}
}

func TestSecretStoreCacheAndCopyTextAndOCRRecordAndDictionary(t *testing.T) {
	t.Setenv("TACK_CONFIG", t.TempDir()+"/config.json")

	mockSvc := newMockCaptureService()
	store := newCaptureSecretStore(mockSvc)
	if err := store.Set("acct-1", "secret-v1"); err != nil {
		t.Fatalf("Set failed: %v", err)
	}
	for i := 0; i < 3; i++ {
		got, err := store.Get("acct-1")
		if err != nil || got != "secret-v1" {
			t.Fatalf("Get(%d) = %q, %v", i, got, err)
		}
	}
	mockSvc.mu.Lock()
	gets := mockSvc.keychainGets
	mockSvc.mu.Unlock()
	if gets != 0 {
		t.Fatalf("expected 0 KeychainGet calls after write-through Set, got %d", gets)
	}
	if err := store.Delete("acct-1"); err != nil {
		t.Fatalf("Delete failed: %v", err)
	}
	got, _ := store.Get("acct-1")
	if got != "" {
		t.Fatalf("expected empty after Delete, got %q", got)
	}
	mockSvc.mu.Lock()
	getsAfterDelete := mockSvc.keychainGets
	mockSvc.mu.Unlock()
	if getsAfterDelete != 1 {
		t.Fatalf("expected 1 KeychainGet call after Delete, got %d", getsAfterDelete)
	}

	// copyText uses svc.CopyText
	a := &app{captureSvc: mockSvc}
	a.copyText("hello clipboard")
	mockSvc.mu.Lock()
	copied := append([]string(nil), mockSvc.copied...)
	mockSvc.mu.Unlock()
	if len(copied) != 1 || copied[0] != "hello clipboard" {
		t.Fatalf("expected CopyText('hello clipboard'), got %v", copied)
	}

	// ocr_record event writes to texthistory and pushes historyID via SetTranslateMeta
	a.handleTranslateEvent(capturemod.TranslateEvent{
		Kind:     "ocr_record",
		Text:     "Recognized paragraph",
		Strategy: "Recognized\nparagraph",
	})
	deadline := time.After(2 * time.Second)
	for {
		entries, err := texthistory.Load(textHistoryPath())
		if err == nil && len(entries) == 1 && entries[0].Kind == "ocr" {
			if entries[0].SourceText != "Recognized paragraph" || entries[0].RawText != "Recognized\nparagraph" {
				t.Fatalf("unexpected ocr_record entry: %+v", entries[0])
			}
			break
		}
		select {
		case <-deadline:
			t.Fatalf("timed out waiting for ocr_record")
		case <-time.After(15 * time.Millisecond):
		}
	}

	// Single-word translate prepends system-dictionary section when LookupDictionary returns non-empty
	mockSvc.mu.Lock()
	mockSvc.dictLookup = "n. 测试；试验"
	mockSvc.mu.Unlock()
	a.translateMgr = &translate.Manager{
		Secrets: store,
		Apple:   captureAppleTranslator{svc: mockSvc},
		Client:  translate.NewOptimizedHTTPClient(),
	}
	a.cfg.normalizeTranslate()
	a.cfg.TranslateServices = nil
	a.startTranslation("sess-dict", "translate", "", "test", "", "en", "zh-Hans")

	select {
	case secs := <-mockSvc.updateCh:
		if len(secs) < 1 || secs[0].ID != "system-dictionary" || secs[0].Title != "系统词典" || secs[0].Body != "n. 测试；试验" {
			t.Fatalf("unexpected dictionary sections: %+v", secs)
		}
	case <-time.After(2 * time.Second):
		t.Fatalf("timed out waiting for system-dictionary section")
	}
}
