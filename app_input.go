package main

import (
	"log"
	"maps"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"

	"tack/internal/tis"
)

const (
	inputProgrammaticWindow = 500 * time.Millisecond
	inputHUDDebounceWindow  = 120 * time.Millisecond
	inputPerAppSettleCap    = 600 * time.Millisecond
)

type inputRuntimeState struct {
	configRev uint64

	lastProgrammaticID string
	lastProgrammaticAt time.Time

	lastHUDID string
	lastHUDAt time.Time

	pendingAppBundleID string
	pendingAppSeq      uint64
	cancelSettle       bool
}

func (c *config) normalizeInput() {
	c.Input = c.Input.Normalize(c.Locked)
	c.Locked = c.Input.Mode == tis.ModeLock
}

func (a *app) setLocked(locked bool) {
	if locked {
		a.setInputMode(tis.ModeLock)
	} else {
		a.setInputMode(tis.ModeOff)
	}
}

func (a *app) setInputMode(mode string) {
	switch mode {
	case tis.ModeOff, tis.ModeLock, tis.ModePerApp:
	default:
		return
	}
	a.mu.Lock()
	prev := a.cfg.Input.EffectiveMode()
	if mode == tis.ModeOff {
		if prev == tis.ModeLock || prev == tis.ModePerApp {
			a.cfg.Input.LastActiveMode = prev
		}
	} else {
		a.cfg.Input.LastActiveMode = mode
	}
	a.cfg.Input.Mode = mode
	a.cfg.Locked = mode == tis.ModeLock
	a.inputState.configRev++
	if mode == tis.ModePerApp {
		if bid := strings.TrimSpace(a.lastFrontApp.BundleID); bid != "" {
			a.inputState.pendingAppBundleID = bid
			a.inputState.pendingAppSeq++
			a.inputState.cancelSettle = false
		}
	}
	a.mu.Unlock()
	a.save()
	a.syncIcon()
	a.update()
	a.wakeInputLoop()
}

func (a *app) toggleInputEnabled() {
	a.mu.Lock()
	cur := a.cfg.Input.EffectiveMode()
	last := a.cfg.Input.EffectiveLastActiveMode()
	a.mu.Unlock()
	if cur == tis.ModeOff {
		a.setInputMode(last)
	} else {
		a.setInputMode(tis.ModeOff)
	}
}

func (a *app) setInputFallback(fallback string) {
	if fallback != tis.FallbackKeep {
		fallback = tis.FallbackDefault
	}
	a.mu.Lock()
	a.cfg.Input.Fallback = fallback
	a.inputState.configRev++
	a.mu.Unlock()
	a.save()
	a.update()
}

func (a *app) setInputRemember(enabled bool) {
	a.mu.Lock()
	v := enabled
	a.cfg.Input.RememberUnconfigured = &v
	a.inputState.configRev++
	a.mu.Unlock()
	a.save()
	a.update()
}

func (a *app) setSource(id string) {
	id = strings.TrimSpace(id)
	if id == "" {
		return
	}
	a.mu.Lock()
	mode := a.cfg.Input.EffectiveMode()
	prevCurrent := a.current
	hud := a.cfg.Input.HUD
	needSave := false
	if mode == tis.ModePerApp {
		if bid := strings.TrimSpace(a.lastFrontApp.BundleID); bid != "" && a.cfg.Input.RememberEnabled() && !a.cfg.Input.HasRule(bid) {
			if a.cfg.Input.Memory == nil {
				a.cfg.Input.Memory = make(map[string]string)
			}
			a.cfg.Input.Memory[bid] = id
			a.cfg.Input = a.cfg.Input.Normalize(a.cfg.Locked)
			needSave = true
		}
		a.inputState.cancelSettle = true
	} else {
		a.cfg.LockedID = id
		needSave = true
	}
	a.inputState.configRev++
	a.inputState.lastProgrammaticID = id
	a.inputState.lastProgrammaticAt = time.Now()
	a.mu.Unlock()
	if needSave {
		a.save()
	}
	if err := tis.Select(id); err != nil {
		a.fail(err.Error())
	} else {
		a.mu.Lock()
		a.current = id
		a.lastErr = ""
		a.mu.Unlock()
		if id != prevCurrent {
			a.maybeShowInputHUD(id, false, hud)
		}
	}
	a.update()
	a.wakeInputLoop()
}

func (a *app) setDefaultInputSource(id string) {
	id = strings.TrimSpace(id)
	if id == "" {
		return
	}
	a.mu.Lock()
	a.cfg.LockedID = id
	mode := a.cfg.Input.EffectiveMode()
	prevCurrent := a.current
	hud := a.cfg.Input.HUD
	if mode == tis.ModePerApp {
		a.cfg.Input.Fallback = tis.FallbackDefault
	}
	a.inputState.configRev++
	if mode == tis.ModeLock {
		a.inputState.lastProgrammaticID = id
		a.inputState.lastProgrammaticAt = time.Now()
	}
	a.mu.Unlock()
	a.save()
	if mode == tis.ModeLock {
		if err := tis.Select(id); err != nil {
			a.fail(err.Error())
		} else {
			a.mu.Lock()
			a.current = id
			a.lastErr = ""
			a.mu.Unlock()
			if id != prevCurrent {
				a.maybeShowInputHUD(id, false, hud)
			}
		}
	}
	a.update()
	a.wakeInputLoop()
}

func (a *app) setInputRule(rule tis.AppRule) {
	rule.BundleID = strings.TrimSpace(rule.BundleID)
	rule.Name = strings.TrimSpace(rule.Name)
	rule.SourceID = strings.TrimSpace(rule.SourceID)
	if rule.BundleID == "" || rule.SourceID == "" {
		return
	}
	a.mu.Lock()
	rules := slices.Clone(a.cfg.Input.Rules)
	updated := false
	for i := range rules {
		if strings.TrimSpace(rules[i].BundleID) == rule.BundleID {
			rules[i] = rule
			updated = true
			break
		}
	}
	if !updated {
		rules = append(rules, rule)
	}
	a.cfg.Input.Rules = rules
	a.cfg.Input = a.cfg.Input.Normalize(a.cfg.Locked)
	a.inputState.configRev++
	if a.cfg.Input.Mode == tis.ModePerApp && strings.TrimSpace(a.lastFrontApp.BundleID) == rule.BundleID {
		a.inputState.pendingAppBundleID = rule.BundleID
		a.inputState.pendingAppSeq++
		a.inputState.cancelSettle = false
	}
	a.mu.Unlock()
	a.save()
	a.update()
	a.wakeInputLoop()
}

func (a *app) removeInputRule(bundleID string) {
	bundleID = strings.TrimSpace(bundleID)
	if bundleID == "" {
		return
	}
	a.mu.Lock()
	if len(a.cfg.Input.Rules) > 0 {
		rules := make([]tis.AppRule, 0, len(a.cfg.Input.Rules))
		for _, r := range a.cfg.Input.Rules {
			if strings.TrimSpace(r.BundleID) != bundleID {
				rules = append(rules, r)
			}
		}
		if len(rules) == 0 {
			a.cfg.Input.Rules = nil
		} else {
			a.cfg.Input.Rules = rules
		}
		a.inputState.configRev++
	}
	a.mu.Unlock()
	a.save()
	a.update()
}

func (a *app) setInputConfig(cfg tis.Config, lockedID string) {
	cfg = cfg.Normalize(false)
	lockedID = strings.TrimSpace(lockedID)
	a.mu.Lock()
	a.cfg.Input = cfg
	a.cfg.Locked = cfg.Mode == tis.ModeLock
	if lockedID != "" {
		a.cfg.LockedID = lockedID
	}
	a.inputState.configRev++
	if cfg.Mode == tis.ModePerApp {
		if bid := strings.TrimSpace(a.lastFrontApp.BundleID); bid != "" {
			a.inputState.pendingAppBundleID = bid
			a.inputState.pendingAppSeq++
			a.inputState.cancelSettle = false
		}
	}
	a.mu.Unlock()
	a.save()
	a.syncIcon()
	a.update()
	a.wakeInputLoop()
}

func (a *app) setInputHUD(hud tis.HUDConfig) {
	a.mu.Lock()
	a.cfg.Input.HUD = hud
	a.cfg.Input = a.cfg.Input.Normalize(a.cfg.Locked)
	a.inputState.configRev++
	a.mu.Unlock()
	a.save()
	a.update()
}

func (a *app) previewInputHUD() {
	a.mu.Lock()
	svc := a.gestureSvc
	pos := a.cfg.Input.HUD.Position
	if pos != tis.HUDPosBottom {
		pos = tis.HUDPosCursor
	}
	id := a.current
	if id == "" {
		id = a.cfg.LockedID
	}
	name := a.names[id]
	if name == "" {
		name = id
	}
	a.mu.Unlock()
	if id == "" {
		id = "com.apple.keylayout.ABC"
		name = "ABC"
	}
	if svc != nil {
		svc.ShowInputHUD(id, tis.ShortLabel(id, name), name, pos)
	}
}

func (a *app) onFrontmostAppChanged(bundleID string) {
	bundleID = strings.TrimSpace(bundleID)
	a.mu.Lock()
	a.inputState.pendingAppBundleID = bundleID
	a.inputState.pendingAppSeq++
	a.inputState.cancelSettle = false
	a.mu.Unlock()
	a.wakeInputLoop()
}

func (a *app) markProgrammaticSelect(id string) {
	a.mu.Lock()
	a.inputState.lastProgrammaticID = id
	a.inputState.lastProgrammaticAt = time.Now()
	a.mu.Unlock()
}

func (a *app) consumeProgrammatic(id string, window time.Duration) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.inputState.lastProgrammaticID == "" {
		return false
	}
	if a.inputState.lastProgrammaticID == id && time.Since(a.inputState.lastProgrammaticAt) <= window {
		a.inputState.lastProgrammaticID = ""
		return true
	}
	// A different manual source clears the pending programmatic marker.
	a.inputState.lastProgrammaticID = ""
	return false
}

func (a *app) recordInputMemory(bundleID, sourceID string) {
	bundleID = strings.TrimSpace(bundleID)
	sourceID = strings.TrimSpace(sourceID)
	if bundleID == "" || sourceID == "" {
		return
	}
	a.mu.Lock()
	if !a.cfg.Input.RememberEnabled() || a.cfg.Input.HasRule(bundleID) {
		a.mu.Unlock()
		return
	}
	if a.cfg.Input.Memory[bundleID] == sourceID {
		a.mu.Unlock()
		return
	}
	if a.cfg.Input.Memory == nil {
		a.cfg.Input.Memory = make(map[string]string)
	}
	a.cfg.Input.Memory[bundleID] = sourceID
	a.cfg.Input = a.cfg.Input.Normalize(a.cfg.Locked)
	a.mu.Unlock()
	a.save()
}

func (a *app) maybeShowInputHUD(sourceID string, isAppSwitch bool, hud tis.HUDConfig) {
	if !hud.Enabled || sourceID == "" {
		return
	}
	if hud.Trigger == tis.HUDTriggerApp && !isAppSwitch {
		return
	}
	pos := hud.Position
	if pos != tis.HUDPosBottom {
		pos = tis.HUDPosCursor
	}
	now := time.Now()
	a.mu.Lock()
	if a.inputState.lastHUDID == sourceID && now.Sub(a.inputState.lastHUDAt) < inputHUDDebounceWindow {
		a.mu.Unlock()
		return
	}
	a.inputState.lastHUDID = sourceID
	a.inputState.lastHUDAt = now
	name := a.names[sourceID]
	if name == "" {
		name = sourceID
	}
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc != nil {
		svc.ShowInputHUD(sourceID, tis.ShortLabel(sourceID, name), name, pos)
	}
}

func (a *app) runInputLoop() {
	a.mu.Lock()
	if a.inputWakeCh == nil {
		a.inputWakeCh = make(chan struct{}, 1)
	}
	ch := a.inputWakeCh
	a.mu.Unlock()

	lockBurstDelays := []time.Duration{150 * time.Millisecond, 300 * time.Millisecond, 500 * time.Millisecond}
	lockBurstIdx := len(lockBurstDelays)

	perAppSettleDelays := []time.Duration{150 * time.Millisecond, 300 * time.Millisecond}

	timer := time.NewTimer(100 * time.Millisecond)
	defer timer.Stop()

	var (
		misses              int       // selects that came back in ModeLock
		awaiting            time.Time // when the last ModeLock select was made
		nextTry             time.Time
		suppressLockSnapHUD bool
		lastGesturePoll     time.Time

		handledAppSeq    uint64
		perAppTarget     string
		perAppSettleIdx  int
		perAppSettled    = true
		perAppDeadline   time.Time
		perAppPrevSource string
	)

	for {
		wokenByChan := false
		select {
		case <-ch:
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			wokenByChan = true
			lockBurstIdx = 0
		case <-timer.C:
		}

		a.mu.Lock()
		inputCfg := a.cfg.Input.Clone()
		mode := inputCfg.EffectiveMode()
		lockedID := a.cfg.LockedID
		previous := a.current
		names := maps.Clone(a.names)
		frontBundle := strings.TrimSpace(a.lastFrontApp.BundleID)
		appSeq := a.inputState.pendingAppSeq
		pendingBundle := a.inputState.pendingAppBundleID
		cancelSettle := a.inputState.cancelSettle
		a.inputState.cancelSettle = false
		needGesturePoll := a.gestureSvc != nil && (a.settingsWin != nil || !a.trusted)
		a.mu.Unlock()

		if needGesturePoll && time.Since(lastGesturePoll) >= 2*time.Second {
			lastGesturePoll = time.Now()
			a.pollGestureState()
		}

		nextWait := func(d time.Duration) {
			if d < 50*time.Millisecond {
				d = 50 * time.Millisecond
			}
			if needGesturePoll && d > 2*time.Second {
				d = 2 * time.Second
			}
			timer.Reset(d)
		}

		var current string
		var err error
		mygo.RunOnMain(func() { current, err = tis.Current() })
		if err != nil {
			nextWait(5 * time.Second)
			continue
		}
		if a.debug {
			log.Printf("tick current=%q mode=%s lockedID=%q front=%q", current, mode, lockedID, frontBundle)
		}

		appJustChanged := false
		if appSeq != handledAppSeq {
			handledAppSeq = appSeq
			appJustChanged = true
			perAppPrevSource = previous
			if mode == tis.ModePerApp && pendingBundle != "" {
				if tgt, ok := inputCfg.ResolveTarget(pendingBundle, lockedID); ok && tgt != "" && names[tgt] != "" {
					perAppTarget = tgt
					perAppSettleIdx = 0
					perAppSettled = false
					perAppDeadline = time.Now().Add(inputPerAppSettleCap)
				} else {
					perAppTarget = ""
					perAppSettled = true
				}
			} else {
				perAppTarget = ""
				perAppSettled = true
			}
		}
		if cancelSettle || mode != tis.ModePerApp {
			perAppSettled = true
			if mode != tis.ModePerApp {
				perAppTarget = ""
			}
		}
		if mode != tis.ModeLock {
			misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
			suppressLockSnapHUD = false
		}

		if current != previous {
			a.mu.Lock()
			a.current = current
			a.mu.Unlock()
			mygo.RunOnMain(a.update)
		}
		a.scheduleReload()

		switch mode {
		case tis.ModeOff:
			if current != previous {
				a.maybeShowInputHUD(current, appJustChanged, inputCfg.HUD)
			}
			nextWait(30 * time.Second)

		case tis.ModePerApp:
			if !perAppSettled && perAppTarget != "" {
				if time.Now().After(perAppDeadline) {
					perAppSettled = true
				} else if current != perAppTarget {
					a.markProgrammaticSelect(perAppTarget)
					var selErr error
					mygo.RunOnMain(func() { selErr = tis.Select(perAppTarget) })
					if selErr != nil {
						a.fail(selErr.Error())
						perAppSettled = true
						nextWait(2 * time.Second)
						continue
					}
					a.mu.Lock()
					a.current = perAppTarget
					a.lastErr = ""
					a.mu.Unlock()
					mygo.RunOnMain(a.update)
					if a.debug {
						log.Printf("per-app selected %q for %q", perAppTarget, pendingBundle)
					}
					if perAppTarget != perAppPrevSource {
						a.maybeShowInputHUD(perAppTarget, true, inputCfg.HUD)
						perAppPrevSource = perAppTarget
					}
					if perAppSettleIdx < len(perAppSettleDelays) {
						d := perAppSettleDelays[perAppSettleIdx]
						if !wokenByChan {
							perAppSettleIdx++
						}
						if rem := time.Until(perAppDeadline); rem < d {
							d = rem
						}
						nextWait(d)
					} else {
						perAppSettled = true
						nextWait(30 * time.Second)
					}
					continue
				} else {
					if appJustChanged && current != perAppPrevSource {
						a.maybeShowInputHUD(current, true, inputCfg.HUD)
						perAppPrevSource = current
					}
					if perAppSettleIdx < len(perAppSettleDelays) {
						d := perAppSettleDelays[perAppSettleIdx]
						if !wokenByChan {
							perAppSettleIdx++
						}
						if rem := time.Until(perAppDeadline); rem < d {
							d = rem
						}
						nextWait(d)
					} else {
						perAppSettled = true
						nextWait(30 * time.Second)
					}
					continue
				}
			}

			// Settled in current app: never pull back manual input source switches.
			if current != previous {
				isProg := a.consumeProgrammatic(current, inputProgrammaticWindow)
				if !isProg && !appJustChanged && frontBundle != "" && inputCfg.RememberEnabled() && !inputCfg.HasRule(frontBundle) {
					a.recordInputMemory(frontBundle, current)
				}
				a.maybeShowInputHUD(current, appJustChanged, inputCfg.HUD)
			}
			nextWait(30 * time.Second)

		case tis.ModeLock:
			target := lockedID
			installed := names[target] != ""
			if current == target {
				misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
				if current != previous && !suppressLockSnapHUD && !a.consumeProgrammatic(current, inputProgrammaticWindow) {
					a.maybeShowInputHUD(current, appJustChanged, inputCfg.HUD)
				}
				suppressLockSnapHUD = false
				if lockBurstIdx < len(lockBurstDelays) {
					d := lockBurstDelays[lockBurstIdx]
					lockBurstIdx++
					nextWait(d)
				} else {
					nextWait(30 * time.Second)
				}
				continue
			}
			if target == "" || !installed {
				misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
				if current != previous {
					a.maybeShowInputHUD(current, appJustChanged, inputCfg.HUD)
				}
				nextWait(30 * time.Second)
				continue
			}
			if !awaiting.IsZero() {
				// The switch we made did not hold: back off, 300ms and doubling
				// to 4.8s, rather than switching every tick.
				misses++
				if misses > 4 {
					misses = 4
				}
				nextTry = time.Now().Add(300 * time.Millisecond << misses)
				awaiting = time.Time{}
				if a.debug {
					log.Printf("%s came back, trying again in %s", target, time.Until(nextTry).Round(time.Millisecond))
				}
			}
			if now := time.Now(); now.Before(nextTry) {
				nextWait(nextTry.Sub(now))
				continue
			}
			a.markProgrammaticSelect(target)
			var selErr error
			mygo.RunOnMain(func() { selErr = tis.Select(target) })
			if selErr != nil {
				a.fail(selErr.Error())
				nextWait(2 * time.Second)
				continue
			}
			a.mu.Lock()
			a.current = target
			a.lastErr = ""
			a.mu.Unlock()
			suppressLockSnapHUD = true
			awaiting = time.Now()
			if a.debug {
				log.Printf("selected %q", target)
			}
			nextWait(150 * time.Millisecond)
		}
	}
}
