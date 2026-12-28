package translate

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"
)

const streamCoalesceInterval = 20 * time.Millisecond

var defaultOptimizedClient = NewOptimizedHTTPClient()

// NewOptimizedHTTPClient returns an HTTP/2-capable client tuned for concurrent
// translation API calls and SSE streaming (with no Client.Timeout; streaming
// timeouts are controlled via context).
func NewOptimizedHTTPClient() *http.Client {
	transport := &http.Transport{
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          32,
		MaxIdleConnsPerHost:   8,
		IdleConnTimeout:       120 * time.Second,
		TLSHandshakeTimeout:   5 * time.Second,
		ResponseHeaderTimeout: 20 * time.Second,
	}
	return &http.Client{
		Transport: transport,
	}
}

// Manager orchestrates concurrent translation across configured services.
type Manager struct {
	Secrets    SecretStore
	Apple      AppleTranslator
	Client     *http.Client
	Cache      *TranslationCache
	DetectLang func(text string) string

	cacheMu sync.Mutex
}

func (m *Manager) httpClient() *http.Client {
	if m.Client != nil {
		return m.Client
	}
	return defaultOptimizedClient
}

func (m *Manager) getCache() *TranslationCache {
	m.cacheMu.Lock()
	defer m.cacheMu.Unlock()
	if m.Cache == nil {
		m.Cache = NewTranslationCache(DefaultCacheCapacity, DefaultCacheTTL)
	}
	return m.Cache
}

func (m *Manager) getAPIKey(serviceID string) string {
	if m.Secrets == nil {
		return ""
	}
	key, err := m.Secrets.Get(KeychainAccount(serviceID))
	if err != nil {
		return ""
	}
	return key
}

// ShouldAutoTranslate reports whether a service should run automatically on TranslateAll.
func ShouldAutoTranslate(svc ServiceConfig) bool {
	switch svc.EffectiveStrategy() {
	case StrategyNormal:
		return true
	case StrategyRememberCollapse:
		return !svc.Collapsed
	default:
		return false
	}
}

func (m *Manager) executeServiceBackend(
	ctx context.Context,
	svc ServiceConfig,
	req Request,
	resolvedSource, resolvedTarget string,
	onDelta func(string),
) (string, error) {
	switch svc.Kind {
	case KindApple:
		if m.Apple == nil || !m.Apple.Available() {
			return "", errors.New("系统翻译不可用")
		}
		return m.Apple.Translate(ctx, req.Text, resolvedSource, resolvedTarget)
	case KindOpenAI:
		apiKey := m.getAPIKey(svc.ID)
		return translateOpenAI(ctx, m.httpClient(), svc, apiKey, req.Text, resolvedSource, resolvedTarget, onDelta)
	case KindDeepL:
		apiKey := m.getAPIKey(svc.ID)
		deepLSource := resolvedSource
		if req.SourceLang == "" || req.SourceLang == "auto" {
			deepLSource = ""
		}
		return translateDeepL(ctx, m.httpClient(), svc, apiKey, req.Text, deepLSource, resolvedTarget)
	default:
		return "", fmt.Errorf("unsupported service kind: %s", svc.Kind)
	}
}

func (m *Manager) executeService(
	ctx context.Context,
	svc ServiceConfig,
	req Request,
	resolvedSource, resolvedTarget string,
	onDelta func(string),
) (string, error) {
	cache := m.getCache()
	key := BuildCacheKey(svc, resolvedSource, resolvedTarget, req.Text)

	if req.BypassCache {
		out, err := m.executeServiceBackend(ctx, svc, req, resolvedSource, resolvedTarget, onDelta)
		if err == nil {
			cache.Set(key, out)
		}
		return out, err
	}

	out, _, err := cache.Do(key, func() (string, error) {
		return m.executeServiceBackend(ctx, svc, req, resolvedSource, resolvedTarget, onDelta)
	})
	return out, err
}

// TranslateAll runs all auto-translating active services concurrently, emits idle sections
// for collapsed/pinned-to-bar services without firing requests, streams updates to onUpdate
// in deterministic service order, and returns the final ordered results for executed services.
func (m *Manager) TranslateAll(ctx context.Context, services []ServiceConfig, req Request, onUpdate func([]SectionUpdate)) []Result {
	resolvedSource, resolvedTarget := ResolveTargetLangWithDetector(
		req.Text,
		req.SourceLang,
		req.TargetLang,
		req.DefaultTarget,
		req.SecondaryTarget,
		m.DetectLang,
	)

	var active []ServiceConfig
	for _, svc := range services {
		if svc.EffectiveStrategy() != StrategyDisabled {
			active = append(active, svc)
		}
	}

	if len(active) == 0 {
		if m.Apple != nil && m.Apple.Available() {
			active = []ServiceConfig{{
				ID:       "apple",
				Name:     "系统翻译",
				Kind:     KindApple,
				Preset:   "apple",
				Enabled:  true,
				Strategy: StrategyNormal,
			}}
		} else {
			errMsg := "没有可用的翻译服务，请在设置中启用"
			if onUpdate != nil {
				onUpdate([]SectionUpdate{{
					ServiceID:   "none",
					ServiceName: "翻译服务",
					Body:        errMsg,
					IsError:     true,
				}})
			}
			return []Result{{
				ServiceID:   "none",
				ServiceName: "翻译服务",
				Text:        errMsg,
				IsError:     true,
			}}
		}
	}

	sections := make([]SectionUpdate, len(active))
	builders := make([]strings.Builder, len(active))
	hasFirstDelta := make([]bool, len(active))
	autoFlags := make([]bool, len(active))
	for i, svc := range active {
		strat := svc.EffectiveStrategy()
		auto := ShouldAutoTranslate(svc)
		autoFlags[i] = auto
		sections[i] = SectionUpdate{
			ServiceID:   svc.ID,
			ServiceName: svc.Name,
			IsStreaming: auto,
			Strategy:    strat,
			Collapsed:   !auto,
			Idle:        !auto,
		}
	}

	var (
		mu       sync.Mutex
		notifyMu sync.Mutex
		dirty    bool
		closed   bool
		timer    *time.Timer
	)

	flush := func() {
		if onUpdate == nil {
			return
		}
		notifyMu.Lock()
		defer notifyMu.Unlock()

		mu.Lock()
		if closed || !dirty {
			mu.Unlock()
			return
		}
		dirty = false
		if timer != nil {
			timer.Stop()
			timer = nil
		}
		snap := make([]SectionUpdate, len(sections))
		for i := range sections {
			snap[i] = sections[i]
			if sections[i].IsStreaming && builders[i].Len() > 0 {
				snap[i].Body = builders[i].String()
			}
		}
		mu.Unlock()

		onUpdate(snap)
	}

	// Emit initial state immediately.
	if onUpdate != nil {
		mu.Lock()
		dirty = true
		mu.Unlock()
		flush()
	}

	var wg sync.WaitGroup
	for i, svc := range active {
		if !autoFlags[i] {
			continue
		}
		wg.Add(1)
		go func(idx int, s ServiceConfig) {
			defer wg.Done()

			var deltaFn func(string)
			if onUpdate != nil {
				deltaFn = func(delta string) {
					if delta == "" {
						return
					}
					mu.Lock()
					builders[idx].WriteString(delta)
					dirty = true
					immediate := !hasFirstDelta[idx]
					if immediate {
						hasFirstDelta[idx] = true
						if timer != nil {
							timer.Stop()
							timer = nil
						}
						mu.Unlock()
						flush()
						return
					}
					if timer == nil {
						timer = time.AfterFunc(streamCoalesceInterval, flush)
					}
					mu.Unlock()
				}
			}

			out, err := m.executeService(ctx, s, req, resolvedSource, resolvedTarget, deltaFn)

			mu.Lock()
			sections[idx].IsStreaming = false
			if err != nil {
				sections[idx].IsError = true
				sections[idx].Body = err.Error()
			} else {
				sections[idx].IsError = false
				sections[idx].Body = out
			}
			dirty = true
			if timer != nil {
				timer.Stop()
				timer = nil
			}
			mu.Unlock()

			flush()
		}(i, svc)
	}

	wg.Wait()

	if onUpdate != nil {
		flush()
		notifyMu.Lock()
		mu.Lock()
		closed = true
		if timer != nil {
			timer.Stop()
			timer = nil
		}
		mu.Unlock()
		notifyMu.Unlock()
	}

	results := make([]Result, 0, len(sections))
	for i, sec := range sections {
		if !autoFlags[i] {
			continue
		}
		results = append(results, Result{
			ServiceID:   sec.ServiceID,
			ServiceName: sec.ServiceName,
			Text:        sec.Body,
			IsError:     sec.IsError,
		})
	}
	return results
}

// TranslateSingle runs a single service on demand (e.g. expanding an idle card, clicking a
// pinned-to-bar icon, or retrying), streaming updates via onDelta and returning the final Result.
func (m *Manager) TranslateSingle(ctx context.Context, svc ServiceConfig, req Request, onDelta func(SectionUpdate)) Result {
	resolvedSource, resolvedTarget := ResolveTargetLangWithDetector(
		req.Text,
		req.SourceLang,
		req.TargetLang,
		req.DefaultTarget,
		req.SecondaryTarget,
		m.DetectLang,
	)

	strat := svc.EffectiveStrategy()
	sec := SectionUpdate{
		ServiceID:   svc.ID,
		ServiceName: svc.Name,
		IsStreaming: true,
		Strategy:    strat,
		Collapsed:   false,
		Idle:        false,
	}
	if onDelta != nil {
		onDelta(sec)
	}

	var bodyBuilder strings.Builder
	var deltaFn func(string)
	if onDelta != nil {
		deltaFn = func(delta string) {
			if delta == "" {
				return
			}
			bodyBuilder.WriteString(delta)
			sec.Body = bodyBuilder.String()
			onDelta(sec)
		}
	}

	out, err := m.executeService(ctx, svc, req, resolvedSource, resolvedTarget, deltaFn)

	sec.IsStreaming = false
	if err != nil {
		sec.IsError = true
		sec.Body = err.Error()
	} else {
		sec.IsError = false
		sec.Body = out
	}
	if onDelta != nil {
		onDelta(sec)
	}

	return Result{
		ServiceID:   svc.ID,
		ServiceName: svc.Name,
		Text:        sec.Body,
		IsError:     sec.IsError,
	}
}

// TestService verifies a service configuration by translating "Hello, world!" into zh-Hans.
func (m *Manager) TestService(ctx context.Context, svc ServiceConfig, apiKeyOverride string) (string, error) {
	const sampleText = "Hello, world!"
	const sourceLang = "en"
	const targetLang = "zh-Hans"

	apiKey := apiKeyOverride
	if apiKey == "" {
		apiKey = m.getAPIKey(svc.ID)
	}

	switch svc.Kind {
	case KindApple:
		if m.Apple == nil || !m.Apple.Available() {
			return "", errors.New("系统翻译不可用")
		}
		return m.Apple.Translate(ctx, sampleText, sourceLang, targetLang)
	case KindOpenAI:
		testSvc := svc
		testSvc.Mode = ModeTranslate
		return translateOpenAI(ctx, m.httpClient(), testSvc, apiKey, sampleText, sourceLang, targetLang, nil)
	case KindDeepL:
		return translateDeepL(ctx, m.httpClient(), svc, apiKey, sampleText, sourceLang, targetLang)
	default:
		return "", fmt.Errorf("unsupported service kind: %s", svc.Kind)
	}
}
