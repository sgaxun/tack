package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log"
	"net/http"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"

	"tack/internal/texthistory"
	"tack/internal/translate"
	capturemod "tack/modules/capture"
)

type secretCacheState struct {
	mu    sync.RWMutex
	cache map[string]string
}

type captureSecretStore struct {
	svc   capturemod.Service
	state *secretCacheState
}

func newCaptureSecretStore(svc capturemod.Service) captureSecretStore {
	return captureSecretStore{
		svc:   svc,
		state: &secretCacheState{cache: make(map[string]string)},
	}
}

func (s captureSecretStore) Get(key string) (string, error) {
	if s.svc == nil {
		return "", fmt.Errorf("capture service unavailable")
	}
	if s.state != nil {
		s.state.mu.RLock()
		val, ok := s.state.cache[key]
		s.state.mu.RUnlock()
		if ok {
			return val, nil
		}
	}
	val, err := s.svc.KeychainGet(key)
	if err == nil && s.state != nil {
		s.state.mu.Lock()
		s.state.cache[key] = val
		s.state.mu.Unlock()
	}
	return val, err
}

func (s captureSecretStore) Set(key, val string) error {
	if s.svc == nil {
		return fmt.Errorf("capture service unavailable")
	}
	err := s.svc.KeychainSet(key, val)
	if err == nil && s.state != nil {
		s.state.mu.Lock()
		s.state.cache[key] = val
		s.state.mu.Unlock()
	}
	return err
}

func (s captureSecretStore) Delete(key string) error {
	if s.svc == nil {
		return fmt.Errorf("capture service unavailable")
	}
	err := s.svc.KeychainDelete(key)
	if err == nil && s.state != nil {
		s.state.mu.Lock()
		delete(s.state.cache, key)
		s.state.mu.Unlock()
	}
	return err
}

type captureAppleTranslator struct {
	svc capturemod.Service
}

func (a captureAppleTranslator) Available() bool {
	if a.svc == nil {
		return false
	}
	return a.svc.AppleTranslateAvailable()
}

func (a captureAppleTranslator) Translate(ctx context.Context, text, sourceLang, targetLang string) (string, error) {
	if a.svc == nil {
		return "", fmt.Errorf("capture service unavailable")
	}
	return a.svc.AppleTranslate(ctx, text, sourceLang, targetLang)
}

func newTranslateSessionID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err == nil {
		b[6] = (b[6] & 0x0f) | 0x40
		b[8] = (b[8] & 0x3f) | 0x80
		return fmt.Sprintf("%s-%s-%s-%s-%s",
			hex.EncodeToString(b[0:4]),
			hex.EncodeToString(b[4:6]),
			hex.EncodeToString(b[6:8]),
			hex.EncodeToString(b[8:10]),
			hex.EncodeToString(b[10:16]),
		)
	}
	return fmt.Sprintf("tr-%d", time.Now().UnixNano())
}

func (a *app) copyText(text string) {
	if text == "" {
		return
	}
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc != nil {
		svc.CopyText(text)
		return
	}
	cmd := exec.Command("pbcopy")
	cmd.Stdin = strings.NewReader(text)
	if err := cmd.Run(); err != nil {
		log.Println("pbcopy failed:", err)
	}
}

func (a *app) setTranslateShortcuts(selection, screenshot, input string) {
	a.mu.Lock()
	changed := a.cfg.TranslateSelectionShortcut != selection ||
		a.cfg.TranslateScreenshotShortcut != screenshot ||
		a.cfg.TranslateInputShortcut != input
	if !changed {
		a.mu.Unlock()
		return
	}
	a.cfg.TranslateSelectionShortcut = selection
	a.cfg.TranslateScreenshotShortcut = screenshot
	a.cfg.TranslateInputShortcut = input
	cfg := a.cfg.Capture
	a.mu.Unlock()
	a.save()
	a.syncCaptureKeys(cfg)
}

func (a *app) setTranslateLanguages(defaultTarget, secondaryTarget string) {
	a.mu.Lock()
	a.cfg.TranslateDefaultTarget = defaultTarget
	a.cfg.TranslateSecondaryTarget = secondaryTarget
	a.cfg.normalizeTranslate()
	a.mu.Unlock()
	a.save()
}

func (a *app) setTranslateServices(services []translate.ServiceConfig) {
	cp := make([]translate.ServiceConfig, len(services))
	copy(cp, services)
	a.mu.Lock()
	a.cfg.TranslateServices = cp
	a.cfg.normalizeTranslate()
	a.mu.Unlock()
	a.save()
}

func (a *app) getTranslateTTS() translate.TTSConfig {
	a.mu.Lock()
	cfg := a.cfg.TranslateTTS
	a.mu.Unlock()
	return translate.NormalizeTTSConfig(cfg)
}

func (a *app) setTranslateTTS(cfg translate.TTSConfig) {
	cfg = translate.NormalizeTTSConfig(cfg)
	a.mu.Lock()
	a.cfg.TranslateTTS = cfg
	a.mu.Unlock()
	a.save()
}

func (a *app) getTranslatePrefs() translate.TranslatePrefs {
	a.mu.Lock()
	prefs := a.cfg.TranslatePrefs
	a.mu.Unlock()
	return translate.NormalizeTranslatePrefs(prefs)
}

func (a *app) setTranslatePrefs(prefs translate.TranslatePrefs) {
	prefs = translate.NormalizeTranslatePrefs(prefs)
	a.mu.Lock()
	a.cfg.TranslatePrefs = prefs
	a.mu.Unlock()
	a.save()
	a.syncTranslatePanelPrefs()
}

func (a *app) syncTranslatePanelPrefs() {
	a.mu.Lock()
	svc := a.captureSvc
	prefs := translate.NormalizeTranslatePrefs(a.cfg.TranslatePrefs)
	a.mu.Unlock()
	if svc == nil {
		return
	}
	svc.ConfigureTranslatePanel(capturemod.TranslatePanelPrefs{
		SelectionWindowLocation: prefs.SelectionWindowLocation,
		InputWindowLocation:     prefs.InputWindowLocation,
		PinStaysInSpace:         prefs.PinStaysInSpace,
		FontSize:                prefs.FontSize,
	})
}

func idleTranslateSections(cfg config, svc capturemod.Service) []capturemod.TranslateSection {
	cfg.normalizeTranslate()
	var sections []capturemod.TranslateSection
	for _, s := range cfg.TranslateServices {
		strat := s.EffectiveStrategy()
		if strat == translate.StrategyDisabled {
			continue
		}
		sections = append(sections, capturemod.TranslateSection{
			ID:        s.ID,
			Title:     s.Name,
			Strategy:  string(strat),
			Collapsed: true,
			Idle:      true,
		})
	}
	if len(sections) == 0 && svc != nil && svc.AppleTranslateAvailable() {
		sections = append(sections, capturemod.TranslateSection{
			ID:        "apple",
			Title:     "系统翻译",
			Strategy:  string(translate.StrategyNormal),
			Collapsed: true,
			Idle:      true,
		})
	}
	return sections
}

func toCaptureSections(updates []translate.SectionUpdate) []capturemod.TranslateSection {
	sections := make([]capturemod.TranslateSection, len(updates))
	for i, u := range updates {
		sections[i] = capturemod.TranslateSection{
			ID:          u.ServiceID,
			Title:       u.ServiceName,
			Body:        u.Body,
			IsStreaming: u.IsStreaming,
			IsError:     u.IsError,
			Strategy:    string(u.Strategy),
			Collapsed:   u.Collapsed,
			Idle:        u.Idle,
		}
	}
	return sections
}

func (a *app) runSelectionTranslate() {
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()

		text, err := svc.GrabSelectedText(ctx)
		prefs := a.getTranslatePrefs()
		text = strings.TrimSpace(translate.CleanSelectionText(text, prefs.ReplaceNewlines, prefs.RemoveHyphenSpace))

		cfg := a.state().cfg
		cfg.normalizeTranslate()

		if err != nil || text == "" {
			if err != nil {
				log.Println("selection translate grab:", err)
			}
			sessionID := newTranslateSessionID()
			a.resetSessionState(sessionID, "", "auto", "auto", "", false)
			svc.OpenTranslatePanel(sessionID, "", "auto", "auto", true)
			if placeholders := idleTranslateSections(cfg, svc); len(placeholders) > 0 {
				a.setSessionSections(sessionID, placeholders)
				svc.UpdateTranslateSections(sessionID, placeholders)
			}
			return
		}

		sessionID := newTranslateSessionID()
		a.resetSessionState(sessionID, text, "auto", "auto", "", false)
		svc.OpenTranslatePanel(sessionID, text, "auto", "auto", false)
		a.startTranslation(sessionID, "translate", "", text, "", "auto", "auto")
	}()
}

func (a *app) runScreenshotTranslate() {
	a.runCapture("screenshotTranslate")
}

func (a *app) runInputTranslate() {
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	cfg := a.state().cfg
	cfg.normalizeTranslate()
	prefs := translate.NormalizeTranslatePrefs(cfg.TranslatePrefs)

	if prefs.KeepViewState {
		a.translateMu.Lock()
		lastText := a.lastTranslateText
		lastSource := a.lastTranslateSource
		lastTarget := a.lastTranslateTarget
		lastSections := append([]capturemod.TranslateSection(nil), a.lastTranslateSections...)
		lastHistoryID := a.lastTranslateHistoryID
		lastStarred := a.lastTranslateStarred
		lastDetected := a.lastTranslateDetectedLang
		lastResolved := a.lastTranslateResolvedTarget
		a.translateMu.Unlock()

		if strings.TrimSpace(lastText) != "" {
			sessionID := newTranslateSessionID()
			a.translateMu.Lock()
			a.translateSessionID = sessionID
			a.translateMu.Unlock()

			if lastSource == "" {
				lastSource = "auto"
			}
			if lastTarget == "" {
				lastTarget = "auto"
			}
			svc.OpenTranslatePanel(sessionID, lastText, lastSource, lastTarget, true)
			svc.SetTranslateMeta(sessionID, lastDetected, lastResolved, lastHistoryID, lastStarred)
			if len(lastSections) > 0 {
				svc.UpdateTranslateSections(sessionID, lastSections)
			}
			return
		}
	}

	sessionID := newTranslateSessionID()
	a.resetSessionState(sessionID, "", "auto", "auto", "", false)
	svc.OpenTranslatePanel(sessionID, "", "auto", "auto", true)
	if placeholders := idleTranslateSections(cfg, svc); len(placeholders) > 0 {
		a.setSessionSections(sessionID, placeholders)
		svc.UpdateTranslateSections(sessionID, placeholders)
	}
}

func (a *app) resetSessionState(sessionID, text, sourceLang, targetLang, historyID string, starred bool) {
	a.translateMu.Lock()
	a.translateSessionID = sessionID
	a.lastTranslateText = text
	a.lastTranslateSource = sourceLang
	a.lastTranslateTarget = targetLang
	a.lastTranslateSections = nil
	a.lastTranslateHistoryID = historyID
	a.lastTranslateStarred = starred
	a.lastTranslateDetectedLang = ""
	a.lastTranslateResolvedTarget = ""
	a.translateMu.Unlock()
}

func (a *app) setSessionSections(sessionID string, sections []capturemod.TranslateSection) {
	cp := make([]capturemod.TranslateSection, len(sections))
	copy(cp, sections)
	a.translateMu.Lock()
	if a.translateSessionID == sessionID || a.translateSessionID == "" {
		a.lastTranslateSections = cp
	}
	a.translateMu.Unlock()
}

func (a *app) cancelActiveTranslation(sessionID string) {
	a.translateMu.Lock()
	cancel := a.translateCancel
	activeID := a.translateSessionID
	if cancel != nil && (sessionID == "" || sessionID == activeID) {
		a.translateCancel = nil
		a.translateMu.Unlock()
		cancel()
		return
	}
	a.translateMu.Unlock()
}

func (a *app) cancelActiveTTS() {
	a.ttsMu.Lock()
	cancel := a.ttsCancel
	a.ttsCancel = nil
	a.ttsMu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (a *app) ttsHTTPClient() *http.Client {
	a.mu.Lock()
	mgr := a.translateMgr
	a.mu.Unlock()
	if mgr != nil && mgr.Client != nil {
		return mgr.Client
	}
	return &http.Client{Timeout: 15 * time.Second}
}

func (a *app) speakText(text, lang string) {
	text = strings.TrimSpace(text)
	if text == "" {
		return
	}
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}

	a.cancelActiveTTS()
	svc.StopSpeaking()

	ttsCfg := a.getTranslateTTS()
	if lang == "" || lang == "auto" {
		lang = translate.DetectSourceLang(text)
	}

	if ttsCfg.Provider != translate.TTSProviderAzure {
		svc.SpeakOffline(text, lang, ttsCfg.Rate)
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	a.ttsMu.Lock()
	a.ttsCancel = cancel
	a.ttsMu.Unlock()

	go func() {
		defer cancel()

		apiKey, err := svc.KeychainGet(translate.TTSKeychainAccount())
		apiKey = strings.TrimSpace(apiKey)
		if err == nil && apiKey != "" {
			audio, synthErr := translate.SynthesizeAzure(ctx, a.ttsHTTPClient(), apiKey, ttsCfg, text, lang)
			if ctx.Err() != nil {
				return
			}
			if synthErr == nil && len(audio) > 0 {
				if playErr := svc.PlayAudioData(audio); playErr == nil {
					return
				} else {
					log.Println("azure tts play failed, falling back to offline:", playErr)
				}
			} else if synthErr != nil {
				log.Println("azure tts failed, falling back to offline:", synthErr)
			}
		}
		if ctx.Err() != nil {
			return
		}
		svc.SpeakOffline(text, lang, ttsCfg.Rate)
	}()
}

func (a *app) testTTS(ctx context.Context, cfg translate.TTSConfig, apiKeyOverride string) error {
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc == nil {
		return fmt.Errorf("语音服务尚未初始化")
	}

	cfg = translate.NormalizeTTSConfig(cfg)
	a.cancelActiveTTS()
	svc.StopSpeaking()

	const sampleText = "Hello, welcome to Tack."
	const sampleLang = "en"

	if cfg.Provider == translate.TTSProviderApple {
		svc.SpeakOffline(sampleText, sampleLang, cfg.Rate)
		return nil
	}

	apiKey := strings.TrimSpace(apiKeyOverride)
	if apiKey == "" {
		k, err := svc.KeychainGet(translate.TTSKeychainAccount())
		if err == nil {
			apiKey = strings.TrimSpace(k)
		}
	}
	audio, err := translate.SynthesizeAzure(ctx, a.ttsHTTPClient(), apiKey, cfg, sampleText, sampleLang)
	if err != nil {
		return err
	}
	return svc.PlayAudioData(audio)
}

func (a *app) handleTranslateEvent(ev capturemod.TranslateEvent) {
	switch ev.Kind {
	case "cancel", "panel_closed":
		a.cancelActiveTranslation(ev.SessionID)
		a.cancelActiveTTS()
		a.mu.Lock()
		svc := a.captureSvc
		a.mu.Unlock()
		if svc != nil {
			svc.StopSpeaking()
		}
	case "speak":
		a.speakText(ev.Text, ev.SourceLang)
	case "screenshot_translate":
		go a.runScreenshotTranslate()
	case "font_size_changed":
		if sz, err := strconv.ParseFloat(strings.TrimSpace(ev.Strategy), 64); err == nil && sz > 0 {
			prefs := a.getTranslatePrefs()
			prefs.FontSize = sz
			a.setTranslatePrefs(prefs)
		}
	case "toggle_star":
		a.handleToggleStar(ev)
	case "set_service_collapsed":
		a.handleSetServiceCollapsed(ev.ServiceID, ev.Strategy == "collapsed")
	case "set_service_strategy":
		a.handleSetServiceStrategy(ev.ServiceID, translate.ServiceStrategy(ev.Strategy))
	case "trigger_service":
		a.handleTriggerService(ev)
	case "ocr_record":
		text := strings.TrimSpace(ev.Text)
		if text == "" {
			return
		}
		go a.recordOCRHistory(text, ev.Strategy)
	case "translate_request", "ocr_translate":
		text := strings.TrimSpace(ev.Text)
		if text == "" {
			return
		}
		kind := "translate"
		rawText := ""
		if ev.Kind == "ocr_translate" {
			kind = "ocr_translate"
			rawText = strings.TrimSpace(ev.Strategy)
		}
		a.startTranslation(ev.SessionID, kind, ev.HistoryID, text, rawText, ev.SourceLang, ev.TargetLang)
	}
}

func (a *app) recordOCRHistory(sourceText, rawText string) {
	entry, err := texthistory.RecordOCR(textHistoryPath(), sourceText, rawText)
	if err != nil {
		log.Println("record ocr history:", err)
		return
	}
	a.mu.Lock()
	svc := a.captureSvc
	syncFn := a.settingsTextHistorySync
	a.mu.Unlock()
	if svc != nil && entry.ID != "" {
		svc.SetTranslateMeta("", "", "", entry.ID, entry.Starred)
	}
	if syncFn != nil {
		syncFn()
	}
}

func (a *app) handleToggleStar(ev capturemod.TranslateEvent) {
	a.translateMu.Lock()
	id := strings.TrimSpace(ev.HistoryID)
	if id == "" {
		id = a.lastTranslateHistoryID
	}
	sessionID := ev.SessionID
	if sessionID == "" {
		sessionID = a.translateSessionID
	}
	detected := a.lastTranslateDetectedLang
	resolvedTarget := a.lastTranslateResolvedTarget
	a.translateMu.Unlock()
	if id == "" {
		return
	}

	go func() {
		entries, err := texthistory.ToggleStar(textHistoryPath(), id)
		if err != nil {
			log.Println("toggle star:", err)
			return
		}
		starred := false
		for _, e := range entries {
			if e.ID == id {
				starred = e.Starred
				break
			}
		}

		a.translateMu.Lock()
		if a.lastTranslateHistoryID == id {
			a.lastTranslateStarred = starred
		}
		a.translateMu.Unlock()

		a.mu.Lock()
		svc := a.captureSvc
		syncFn := a.settingsTextHistorySync
		a.mu.Unlock()
		if svc != nil && sessionID != "" {
			svc.SetTranslateMeta(sessionID, detected, resolvedTarget, id, starred)
		}
		if syncFn != nil {
			syncFn()
		}
	}()
}

func (a *app) handleSetServiceCollapsed(serviceID string, collapsed bool) {
	if strings.TrimSpace(serviceID) == "" {
		return
	}
	cfg := a.state().cfg
	cfg.normalizeTranslate()
	next := make([]translate.ServiceConfig, len(cfg.TranslateServices))
	copy(next, cfg.TranslateServices)
	changed := false
	for i := range next {
		if next[i].ID == serviceID {
			if next[i].Collapsed != collapsed {
				next[i].Collapsed = collapsed
				changed = true
			}
			break
		}
	}
	if changed {
		a.setTranslateServices(next)
	}
}

func (a *app) handleSetServiceStrategy(serviceID string, strat translate.ServiceStrategy) {
	if strings.TrimSpace(serviceID) == "" {
		return
	}
	switch strat {
	case translate.StrategyNormal, translate.StrategyRememberCollapse, translate.StrategyAlwaysCollapse, translate.StrategyPinToBar, translate.StrategyDisabled:
	default:
		return
	}

	cfg := a.state().cfg
	cfg.normalizeTranslate()
	next := make([]translate.ServiceConfig, len(cfg.TranslateServices))
	copy(next, cfg.TranslateServices)
	for i := range next {
		if next[i].ID == serviceID {
			next[i].Strategy = strat
			next[i].Enabled = (strat != translate.StrategyDisabled)
			break
		}
	}
	a.setTranslateServices(next)

	a.translateMu.Lock()
	sessionID := a.translateSessionID
	sections := make([]capturemod.TranslateSection, 0, len(a.lastTranslateSections))
	if strat == translate.StrategyDisabled {
		for _, sec := range a.lastTranslateSections {
			if sec.ID != serviceID {
				sections = append(sections, sec)
			}
		}
	} else {
		for _, sec := range a.lastTranslateSections {
			if sec.ID == serviceID {
				sec.Strategy = string(strat)
			}
			sections = append(sections, sec)
		}
	}
	a.lastTranslateSections = sections
	a.translateMu.Unlock()

	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc != nil && sessionID != "" {
		svc.UpdateTranslateSections(sessionID, sections)
	}
}

func (a *app) handleTriggerService(ev capturemod.TranslateEvent) {
	text := strings.TrimSpace(ev.Text)
	if text == "" || strings.TrimSpace(ev.ServiceID) == "" {
		return
	}

	a.mu.Lock()
	svc := a.captureSvc
	mgr := a.translateMgr
	a.mu.Unlock()
	if svc == nil || mgr == nil {
		return
	}

	cfg := a.state().cfg
	cfg.normalizeTranslate()
	var targetSvc *translate.ServiceConfig
	for _, s := range cfg.TranslateServices {
		if s.ID == ev.ServiceID {
			cp := s
			targetSvc = &cp
			break
		}
	}
	if targetSvc == nil {
		return
	}

	sessionID := ev.SessionID
	historyID := strings.TrimSpace(ev.HistoryID)
	a.translateMu.Lock()
	if historyID == "" && a.translateSessionID == sessionID {
		historyID = a.lastTranslateHistoryID
	}
	isRetry := false
	for _, cur := range a.lastTranslateSections {
		if cur.ID == ev.ServiceID && (cur.IsError || !cur.Idle) {
			isRetry = true
			break
		}
	}
	a.translateMu.Unlock()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()

		resolvedSource, resolvedTarget := translate.ResolveTargetLangWithDetector(
			text, ev.SourceLang, ev.TargetLang, cfg.TranslateDefaultTarget, cfg.TranslateSecondaryTarget, mgr.DetectLang,
		)
		req := translate.Request{
			Text:            text,
			SourceLang:      resolvedSource,
			TargetLang:      resolvedTarget,
			DefaultTarget:   cfg.TranslateDefaultTarget,
			SecondaryTarget: cfg.TranslateSecondaryTarget,
			BypassCache:     isRetry,
		}

		updateSection := func(u translate.SectionUpdate) {
			sec := capturemod.TranslateSection{
				ID:          u.ServiceID,
				Title:       u.ServiceName,
				Body:        u.Body,
				IsStreaming: u.IsStreaming,
				IsError:     u.IsError,
				Strategy:    string(u.Strategy),
				Collapsed:   u.Collapsed,
				Idle:        u.Idle,
			}

			a.translateMu.Lock()
			var updated []capturemod.TranslateSection
			found := false
			for _, cur := range a.lastTranslateSections {
				if cur.ID == sec.ID {
					updated = append(updated, sec)
					found = true
				} else {
					updated = append(updated, cur)
				}
			}
			if !found {
				updated = append(updated, sec)
			}
			a.lastTranslateSections = updated
			a.translateMu.Unlock()

			svc.UpdateTranslateSections(sessionID, updated)
		}

		res := mgr.TranslateSingle(ctx, *targetSvc, req, updateSection)
		if ctx.Err() != nil {
			return
		}

		if historyID != "" {
			_, _, _ = texthistory.UpsertResult(textHistoryPath(), historyID, texthistory.ResultItem{
				ServiceID:   res.ServiceID,
				ServiceName: res.ServiceName,
				Text:        res.Text,
				IsError:     res.IsError,
			})
			a.mu.Lock()
			syncFn := a.settingsTextHistorySync
			a.mu.Unlock()
			if syncFn != nil {
				syncFn()
			}
		}
	}()
}

func (a *app) startTranslation(sessionID, kind, historyID, text, rawText, sourceLang, targetLang string) {
	a.mu.Lock()
	svc := a.captureSvc
	mgr := a.translateMgr
	a.mu.Unlock()
	if svc == nil || mgr == nil {
		return
	}

	ctx, cancel := context.WithCancel(context.Background())

	a.translateMu.Lock()
	prevCancel := a.translateCancel
	a.translateCancel = cancel
	a.translateSessionID = sessionID
	a.lastTranslateText = text
	a.lastTranslateSource = sourceLang
	a.lastTranslateTarget = targetLang
	a.lastTranslateHistoryID = historyID
	a.lastTranslateStarred = false
	a.translateMu.Unlock()

	if prevCancel != nil {
		prevCancel()
	}

	go func() {
		defer cancel()

		cfg := a.state().cfg
		cfg.normalizeTranslate()
		prefs := translate.NormalizeTranslatePrefs(cfg.TranslatePrefs)
		services := make([]translate.ServiceConfig, len(cfg.TranslateServices))
		copy(services, cfg.TranslateServices)

		resolvedSource, resolvedTarget := translate.ResolveTargetLangWithDetector(
			text, sourceLang, targetLang, cfg.TranslateDefaultTarget, cfg.TranslateSecondaryTarget, mgr.DetectLang,
		)

		a.translateMu.Lock()
		a.lastTranslateDetectedLang = resolvedSource
		a.lastTranslateResolvedTarget = resolvedTarget
		a.translateMu.Unlock()

		svc.SetTranslateMeta(sessionID, resolvedSource, resolvedTarget, historyID, false)

		if prefs.AutoSpeakSource {
			a.speakText(text, resolvedSource)
		}
		if prefs.AutoCopyOCR && kind == "ocr_translate" {
			go a.copyText(text)
		}

		var dictSection *capturemod.TranslateSection
		if kind == "translate" && !strings.ContainsAny(text, " \t\n\r") && len([]rune(text)) <= 32 {
			if def := strings.TrimSpace(svc.LookupDictionary(text)); def != "" {
				dictSection = &capturemod.TranslateSection{
					ID:       "system-dictionary",
					Title:    "系统词典",
					Body:     def,
					Strategy: string(translate.StrategyNormal),
				}
			}
		}

		req := translate.Request{
			Text:            text,
			SourceLang:      sourceLang,
			TargetLang:      targetLang,
			DefaultTarget:   cfg.TranslateDefaultTarget,
			SecondaryTarget: cfg.TranslateSecondaryTarget,
		}

		results := mgr.TranslateAll(ctx, services, req, func(updates []translate.SectionUpdate) {
			if ctx.Err() != nil {
				return
			}
			sections := toCaptureSections(updates)
			if dictSection != nil {
				sections = append([]capturemod.TranslateSection{*dictSection}, sections...)
			}
			a.setSessionSections(sessionID, sections)
			svc.UpdateTranslateSections(sessionID, sections)
		})

		if ctx.Err() != nil {
			return
		}

		if len(results) == 0 && dictSection != nil {
			sections := []capturemod.TranslateSection{*dictSection}
			a.setSessionSections(sessionID, sections)
			svc.UpdateTranslateSections(sessionID, sections)
		}

		if prefs.AutoCopyResult {
			for _, r := range results {
				if !r.IsError && strings.TrimSpace(r.Text) != "" {
					go a.copyText(r.Text)
					break
				}
			}
		}

		if len(results) == 0 {
			return
		}

		histResults := make([]texthistory.ResultItem, len(results))
		for i, r := range results {
			histResults[i] = texthistory.ResultItem{
				ServiceID:   r.ServiceID,
				ServiceName: r.ServiceName,
				Text:        r.Text,
				IsError:     r.IsError,
			}
		}

		effectiveRaw := rawText
		if effectiveRaw == "" {
			effectiveRaw = text
		}

		path := textHistoryPath()
		var savedEntry texthistory.Entry
		if kind == "ocr_translate" && strings.TrimSpace(historyID) != "" {
			if upgraded, ok, err := texthistory.UpgradeOCRToTranslate(path, historyID, resolvedSource, resolvedTarget, histResults); err == nil && ok {
				savedEntry = upgraded
			} else if rec, recErr := texthistory.RecordTranslation(path, texthistory.Entry{
				Kind:       "ocr_translate",
				SourceText: text,
				RawText:    effectiveRaw,
				SourceLang: resolvedSource,
				TargetLang: resolvedTarget,
				Results:    histResults,
			}); recErr == nil {
				savedEntry = rec
			} else {
				log.Println("record ocr_translate history:", recErr)
			}
		} else {
			if rec, recErr := texthistory.RecordTranslation(path, texthistory.Entry{
				Kind:       kind,
				SourceText: text,
				RawText:    effectiveRaw,
				SourceLang: resolvedSource,
				TargetLang: resolvedTarget,
				Results:    histResults,
			}); recErr == nil {
				savedEntry = rec
			} else {
				log.Println("record translate history:", recErr)
			}
		}

		if savedEntry.ID != "" {
			a.translateMu.Lock()
			if a.translateSessionID == sessionID {
				a.lastTranslateHistoryID = savedEntry.ID
				a.lastTranslateStarred = savedEntry.Starred
			}
			a.translateMu.Unlock()
			svc.SetTranslateMeta(sessionID, resolvedSource, resolvedTarget, savedEntry.ID, savedEntry.Starred)
		}

		a.mu.Lock()
		syncFn := a.settingsTextHistorySync
		a.mu.Unlock()
		if syncFn != nil {
			syncFn()
		}
	}()
}
