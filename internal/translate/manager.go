package translate

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"sync"
)

// Manager orchestrates concurrent translation across configured services.
type Manager struct {
	Secrets SecretStore
	Apple   AppleTranslator
	Client  *http.Client
}

func (m *Manager) httpClient() *http.Client {
	if m.Client != nil {
		return m.Client
	}
	return http.DefaultClient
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

func (m *Manager) executeService(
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

// TranslateAll runs all auto-translating active services concurrently, emits idle sections
// for collapsed/pinned-to-bar services without firing requests, streams updates to onUpdate
// in deterministic service order, and returns the final ordered results for executed services.
func (m *Manager) TranslateAll(ctx context.Context, services []ServiceConfig, req Request, onUpdate func([]SectionUpdate)) []Result {
	resolvedSource, resolvedTarget := ResolveTargetLang(
		req.Text,
		req.SourceLang,
		req.TargetLang,
		req.DefaultTarget,
		req.SecondaryTarget,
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

	var mu sync.Mutex
	var notifyMu sync.Mutex

	emit := func(updateFn func()) {
		notifyMu.Lock()
		defer notifyMu.Unlock()

		mu.Lock()
		if updateFn != nil {
			updateFn()
		}
		var snap []SectionUpdate
		if onUpdate != nil {
			snap = make([]SectionUpdate, len(sections))
			copy(snap, sections)
		}
		mu.Unlock()

		if onUpdate != nil {
			onUpdate(snap)
		}
	}

	// Emit initial state immediately.
	emit(nil)

	var wg sync.WaitGroup
	for i, svc := range active {
		if !autoFlags[i] {
			continue
		}
		wg.Add(1)
		go func(idx int, s ServiceConfig) {
			defer wg.Done()

			out, err := m.executeService(ctx, s, req, resolvedSource, resolvedTarget, func(delta string) {
				emit(func() {
					sections[idx].Body += delta
				})
			})

			emit(func() {
				sections[idx].IsStreaming = false
				if err != nil {
					sections[idx].IsError = true
					sections[idx].Body = err.Error()
				} else {
					sections[idx].IsError = false
					sections[idx].Body = out
				}
			})
		}(i, svc)
	}

	wg.Wait()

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
	resolvedSource, resolvedTarget := ResolveTargetLang(
		req.Text,
		req.SourceLang,
		req.TargetLang,
		req.DefaultTarget,
		req.SecondaryTarget,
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

	out, err := m.executeService(ctx, svc, req, resolvedSource, resolvedTarget, func(delta string) {
		sec.Body += delta
		if onDelta != nil {
			onDelta(sec)
		}
	})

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
