package main

import (
	"log"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo"

	"tack/internal/battery"
	"tack/internal/display"
	"tack/internal/gesture"
	"tack/internal/keymap"
	gesturemod "tack/modules/gesture"
)

func isBundleExcluded(list []gesture.ExcludedApp, bundleID string) bool {
	if bundleID == "" {
		return false
	}
	for _, ex := range list {
		if ex.BundleID == bundleID {
			return true
		}
	}
	return false
}

func (a *app) toNativeGestureConfig(cfg gesture.Config) gesturemod.NativeConfig {
	var layoutExcluded []string
	for _, ex := range cfg.Layout.Excluded {
		if id := strings.TrimSpace(ex.BundleID); id != "" {
			layoutExcluded = append(layoutExcluded, id)
		}
	}
	excluded := make([]string, 0, len(cfg.Excluded))
	for _, ex := range cfg.Excluded {
		if ex.BundleID != "" {
			excluded = append(excluded, ex.BundleID)
		}
	}
	midRule, midOK := gesture.FindButtonRule(cfg.Buttons, gesture.ButtonMiddle)
	backRule, backOK := gesture.FindButtonRule(cfg.Buttons, gesture.ButtonBack)
	fwdRule, fwdOK := gesture.FindButtonRule(cfg.Buttons, gesture.ButtonForward)
	logiRule, logiOK := gesture.FindButtonRule(cfg.Buttons, gesture.ButtonLogiModeShift)
	collectButtonTargets := func(rules []gesture.ButtonRule) (stdBtns []int, logiCIDs []int) {
		for _, r := range rules {
			if !r.Enabled {
				continue
			}
			if btnNum, ok := gesture.ParseStandardButtonNumber(r.Button); ok {
				stdBtns = append(stdBtns, btnNum)
			} else if cid, ok := gesture.ParseLogiCID(r.Button); ok {
				logiCIDs = append(logiCIDs, cid)
			}
		}
		return stdBtns, logiCIDs
	}
	defStdBtns, defLogiCIDs := collectButtonTargets(cfg.Buttons)
	nativeMouseProfiles := make([]gesturemod.MouseProfileNative, 0, len(cfg.MouseProfiles))
	for _, mp := range cfg.MouseProfiles {
		stdBtns, logiCIDs := collectButtonTargets(mp.Buttons)
		nativeMouseProfiles = append(nativeMouseProfiles, gesturemod.MouseProfileNative{
			Product:          mp.Product,
			ReverseScroll:    mp.ReverseScroll,
			ScrollSpeed:      mp.ScrollSpeed,
			SmoothScroll:     mp.SmoothScroll,
			ButtonsEnabled:   mp.ButtonsEnabled,
			InterceptButtons: stdBtns,
			DivertLogiCIDs:   logiCIDs,
		})
	}
	pinned := make([]gesturemod.AppInfo, 0, len(cfg.PinnedApps))
	for _, p := range cfg.PinnedApps {
		if p.BundleID != "" {
			pinned = append(pinned, gesturemod.AppInfo{
				BundleID: p.BundleID,
				Name:     p.Name,
			})
		}
	}
	var hotkeyKey string
	var hotkeyCmd, hotkeyOpt, hotkeyCtrl, hotkeyShift bool
	if sc := strings.TrimSpace(cfg.SwitcherShortcut); sc != "" {
		if k, c, o, ct, sh, ok := gesture.ParseAccelerator(sc); ok {
			hotkeyKey = k
			hotkeyCmd = c
			hotkeyOpt = o
			hotkeyCtrl = ct
			hotkeyShift = sh
		}
	}
	var kbKey string
	var kbCmd, kbOpt, kbCtrl, kbShift bool
	if kbSc := strings.TrimSpace(a.state().cfg.Display.KeyboardBacklightShortcut); kbSc != "" {
		if k, c, o, ct, sh, ok := gesture.ParseAccelerator(kbSc); ok {
			kbKey = k
			kbCmd = c
			kbOpt = o
			kbCtrl = ct
			kbShift = sh
		}
	}
	var scKey string
	var scCmd, scOpt, scCtrl, scShift bool
	if scSc := strings.TrimSpace(a.state().cfg.ScreenCleanShortcut); scSc != "" {
		if k, c, o, ct, sh, ok := gesture.ParseAccelerator(scSc); ok {
			scKey = k
			scCmd = c
			scOpt = o
			scCtrl = ct
			scShift = sh
		}
	}
	var klKey string
	var klCmd, klOpt, klCtrl, klShift bool
	if klSc := strings.TrimSpace(a.state().cfg.KeyboardLockShortcut); klSc != "" {
		if k, c, o, ct, sh, ok := gesture.ParseAccelerator(klSc); ok {
			klKey = k
			klCmd = c
			klOpt = o
			klCtrl = ct
			klShift = sh
		}
	}
	return gesturemod.NativeConfig{
		GesturesEnabled:              cfg.Enabled,
		LayoutIsland:                 cfg.Layout.Island,
		LayoutEdges:                  cfg.Layout.Edges,
		DockMinimize:                 cfg.Layout.DockMinimize,
		LayoutShake:                  cfg.Layout.Shake,
		DockPreview:                  cfg.Layout.DockPreview,
		MissionControlPro:            cfg.Layout.MissionControlPro,
		LayoutGap:                    cfg.Layout.Gap,
		LayoutExcluded:               layoutExcluded,
		Threshold:                    cfg.Threshold,
		IdleCancelMs:                 cfg.IdleCancelMs,
		ShowTrail:                    cfg.ShowTrail,
		ShowHUD:                      cfg.ShowHUD,
		TrailColor:                   cfg.TrailColor,
		TrailWidth:                   cfg.TrailWidth,
		ExcludedBundleIDs:            excluded,
		ButtonsEnabled:               cfg.ButtonsEnabled,
		InterceptMiddle:              midOK && midRule.Enabled,
		InterceptBack:                backOK && backRule.Enabled,
		InterceptForward:             fwdOK && fwdRule.Enabled,
		DivertLogiModeShift:          logiOK && logiRule.Enabled,
		ReverseScroll:                cfg.ReverseScroll,
		ScrollSpeed:                  cfg.ScrollSpeed,
		SmoothScroll:                 cfg.SmoothScroll,
		DefaultInterceptButtons:      defStdBtns,
		DefaultDivertLogiCIDs:        defLogiCIDs,
		MouseProfiles:                nativeMouseProfiles,
		SwitcherHotkeyKey:            hotkeyKey,
		SwitcherHotkeyCmd:            hotkeyCmd,
		SwitcherHotkeyOpt:            hotkeyOpt,
		SwitcherHotkeyCtrl:           hotkeyCtrl,
		SwitcherHotkeyShift:          hotkeyShift,
		SwitcherShortcutMode:         cfg.SwitcherShortcutMode,
		SwitcherFilterCurrentScreen:  cfg.SwitcherFilterCurrentScreen,
		KeyboardBacklightHotkeyKey:   kbKey,
		KeyboardBacklightHotkeyCmd:   kbCmd,
		KeyboardBacklightHotkeyOpt:   kbOpt,
		KeyboardBacklightHotkeyCtrl:  kbCtrl,
		KeyboardBacklightHotkeyShift: kbShift,
		ScreenCleanHotkeyKey:         scKey,
		ScreenCleanHotkeyCmd:         scCmd,
		ScreenCleanHotkeyOpt:         scOpt,
		ScreenCleanHotkeyCtrl:        scCtrl,
		ScreenCleanHotkeyShift:       scShift,
		KeyboardLockHotkeyKey:        klKey,
		KeyboardLockHotkeyCmd:        klCmd,
		KeyboardLockHotkeyOpt:        klOpt,
		KeyboardLockHotkeyCtrl:       klCtrl,
		KeyboardLockHotkeyShift:      klShift,
		PinnedApps:                   pinned,
		RunningAppOrder:              append([]string(nil), cfg.RunningAppOrder...),
	}
}

func (a *app) initGesture() {
	svc, err := gesturemod.NewService()
	if err != nil {
		if a.debug {
			log.Println("gesture service:", err)
		}
		return
	}
	a.mu.Lock()
	a.gestureSvc = svc
	cfg := a.cfg.Gesture
	bleCfg := a.cfg.BLE
	dispCfg := a.cfg.Display
	monitorEnabled := !a.cfg.SystemMonitorDisabled
	trusted := svc.IsTrusted()
	a.trusted = trusted
	a.inputTrusted = svc.IsInputMonitoringTrusted()
	a.logiStatus = svc.LogiDeviceStatus()
	front := svc.FrontmostApp()
	if front.BundleID != "" {
		a.lastFrontApp = front
	}
	a.mu.Unlock()

	svc.SetAuxEventHandler(a.handleGestureEvent)
	svc.SetMonitorReader(func() gesturemod.MonitorSensors {
		cpu, gpu, rpm, limits := battery.ReadMonitorSensors()
		return gesturemod.MonitorSensors{CPUC: cpu, GPUC: gpu, FanRPM: rpm, FanMax: limits}
	})
	svc.SetSystemMonitorEnabled(monitorEnabled)
	svc.SetConfig(a.toNativeGestureConfig(cfg))
	_ = svc.SetBLEConfig(toNativeBLEConfig(bleCfg))
	_ = svc.SetBluetoothDeviceSettings(toNativeBluetoothDeviceSettings(bleCfg))
	_ = svc.SetSyncExternalBrightness(dispCfg.SyncExternalBrightness)
	a.restoreKeepAwake(svc)
	a.applyAutoDisconnectBuiltIn()
	a.syncControlCenter()
	a.syncLayoutKeys(cfg.Layout)
	needTap := cfg.Enabled || gesture.ConfigNeedsMouseTap(cfg) || strings.TrimSpace(cfg.SwitcherShortcut) != "" || strings.TrimSpace(dispCfg.KeyboardBacklightShortcut) != "" || strings.TrimSpace(a.cfg.ScreenCleanShortcut) != "" || strings.TrimSpace(a.cfg.KeyboardLockShortcut) != ""
	if (needTap || cfg.Layout.NeedsEventTap()) && trusted {
		if err := svc.Start(a.handleGestureEvent); err == nil {
			a.mu.Lock()
			a.tapRunning = true
			a.mu.Unlock()
		} else if a.debug {
			log.Println("gesture start:", err)
		}
	}
}

func (a *app) syncGestureTap() {
	a.mu.Lock()
	svc := a.gestureSvc
	cfg := a.cfg.Gesture
	enabled := cfg.Enabled || gesture.ConfigNeedsMouseTap(cfg) || strings.TrimSpace(cfg.SwitcherShortcut) != "" || strings.TrimSpace(a.cfg.Display.KeyboardBacklightShortcut) != "" || strings.TrimSpace(a.cfg.ScreenCleanShortcut) != "" || strings.TrimSpace(a.cfg.KeyboardLockShortcut) != "" || a.cfg.Keymap.HasEnabledHoldCombo()
	trusted := a.trusted
	running := a.tapRunning
	a.mu.Unlock()

	if svc == nil {
		return
	}
	enabled = enabled || cfg.Layout.NeedsEventTap()
	if enabled && trusted && !running {
		if err := svc.Start(a.handleGestureEvent); err == nil {
			a.mu.Lock()
			a.tapRunning = true
			a.mu.Unlock()
		} else if a.debug {
			log.Println("gesture start:", err)
		}
	} else if (!enabled || !trusted) && running {
		svc.Stop()
		a.mu.Lock()
		a.tapRunning = false
		a.mu.Unlock()
	}
}

func (a *app) applyGestureConfig(cfg gesture.Config) {
	a.applyGestureConfigWithSource(cfg, false)
}

func (a *app) applyGestureConfigWithSource(cfg gesture.Config, fromSettings bool) {
	gesture.NormalizeConfig(&cfg)
	a.mu.Lock()
	a.cfg.Gesture = cfg
	svc := a.gestureSvc
	win := a.settingsWin
	syncFn := a.settingsSync
	a.mu.Unlock()

	a.save()
	if svc != nil {
		svc.SetConfig(a.toNativeGestureConfig(cfg))
	}
	a.syncGestureTap()
	if mygo.App.IsReady() {
		layoutCfg := cfg.Layout
		mygo.RunOnMain(func() {
			a.syncLayoutKeys(layoutCfg)
			a.update()
		})
	}
	if !fromSettings && win != nil && syncFn != nil {
		win.Update(func() {
			syncFn(cfg)
		})
	}
}

func (a *app) syncLayoutKeys(cfg gesture.LayoutConfig) {
	if !mygo.App.IsReady() {
		return
	}
	if a.layoutKeys == nil {
		a.layoutKeys = map[string]string{}
	}
	for actionID, acc := range a.layoutKeys {
		if cfg.Shortcuts[actionID] != acc {
			mygo.GlobalShortcut.Unregister(acc)
			delete(a.layoutKeys, actionID)
		}
	}
	for _, opt := range gesture.LayoutShortcutActions() {
		acc := strings.TrimSpace(cfg.Shortcuts[opt.ID])
		if acc == "" || a.layoutKeys[opt.ID] == acc {
			continue
		}
		actionID := opt.ID
		if err := mygo.GlobalShortcut.Register(acc, func() {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				go func() {
					if err := svc.PerformSystemAction(actionID); err != nil && a.debug {
						log.Println("layout shortcut:", actionID, err)
					}
				}()
			}
		}); err == nil {
			a.layoutKeys[actionID] = acc
		} else if a.debug {
			log.Println("layout shortcut register:", actionID, acc, err)
		}
	}
}

func (a *app) setGestureEnabled(enabled bool) {
	a.mu.Lock()
	cfg := a.cfg.Gesture
	cfg.Enabled = enabled
	svc := a.gestureSvc
	trusted := a.trusted
	a.mu.Unlock()
	if enabled && svc != nil && !trusted {
		svc.PromptTrust()
	}
	a.applyGestureConfig(cfg)
}

func (a *app) toggleExcludeFrontApp(exclude bool) {
	a.mu.Lock()
	front := a.lastFrontApp
	cfg := a.cfg.Gesture
	a.mu.Unlock()

	if front.BundleID == "" {
		return
	}
	next := make([]gesture.ExcludedApp, 0, len(cfg.Excluded)+1)
	for _, ex := range cfg.Excluded {
		if ex.BundleID != front.BundleID {
			next = append(next, ex)
		}
	}
	if exclude {
		next = append(next, gesture.ExcludedApp{
			BundleID: front.BundleID,
			Name:     front.Name,
		})
	}
	cfg.Excluded = next
	a.applyGestureConfig(cfg)
}

func (a *app) pollGestureState() {
	svc := a.gestureSvc
	if svc == nil {
		return
	}
	trusted := svc.IsTrusted()
	inputTrusted := svc.IsInputMonitoringTrusted()
	logiStatus := svc.LogiDeviceStatus()
	front := svc.FrontmostApp()

	a.mu.Lock()
	prevTrusted := a.trusted
	a.trusted = trusted
	prevInputTrusted := a.inputTrusted
	a.inputTrusted = inputTrusted
	prevLogiStatus := a.logiStatus
	a.logiStatus = logiStatus
	prevFront := a.lastFrontApp
	if front.BundleID != "" {
		a.lastFrontApp = front
	}
	curFront := a.lastFrontApp
	win := a.settingsWin
	trustedSig := a.settingsTrusted
	inputTrustedSig := a.settingsInputTrusted
	logiStatusSig := a.settingsLogiStatus
	a.mu.Unlock()

	if trusted != prevTrusted {
		a.syncGestureTap()
		if win != nil && trustedSig != nil {
			win.Update(func() {
				trustedSig.Set(trusted)
			})
		}
	}
	if inputTrusted != prevInputTrusted {
		if inputTrusted {
			svc.ReconnectLogiDevices()
		}
		if win != nil && inputTrustedSig != nil {
			win.Update(func() {
				inputTrustedSig.Set(inputTrusted)
			})
		}
	}
	if logiStatus != prevLogiStatus && win != nil && logiStatusSig != nil {
		win.Update(func() {
			logiStatusSig.Set(logiStatus)
		})
	}
	if trusted != prevTrusted || inputTrusted != prevInputTrusted || curFront.BundleID != prevFront.BundleID {
		mygo.RunOnMain(a.update)
	}
}

func (a *app) handleGestureEvent(ev gesturemod.Event) {
	switch ev.Kind {
	case "start":
		a.gestureMu.Lock()
		a.gesturePoints = []gesture.Point{{X: ev.X, Y: ev.Y}}
		a.lastHUDLabel = ""
		a.lastHUDDetail = ""
		a.lastHUDMatched = false
		a.gestureMu.Unlock()
		if a.gestureSvc != nil {
			a.gestureSvc.UpdateHUD("", "", false)
		}

	case "move":
		a.gestureMu.Lock()
		a.gesturePoints = append(a.gesturePoints, gesture.Point{X: ev.X, Y: ev.Y})
		pts := append([]gesture.Point(nil), a.gesturePoints...)
		a.gestureMu.Unlock()

		if a.gestureSvc == nil {
			return
		}
		a.mu.Lock()
		rules := a.cfg.Gesture.Rules
		a.mu.Unlock()

		var label, detail string
		var matched bool
		if rule, pat, ok := gesture.MatchPointsForApp(rules, pts, ev.BundleID); ok {
			label, detail, matched = rule.Name, ruleActionSummary(rule), true
			_ = pat
		} else if len(pat) > 0 {
			label, detail, matched = gesture.PatternDisplay(pat), "未匹配手势", false
		}

		a.gestureMu.Lock()
		changed := label != a.lastHUDLabel || detail != a.lastHUDDetail || matched != a.lastHUDMatched
		if changed {
			a.lastHUDLabel = label
			a.lastHUDDetail = detail
			a.lastHUDMatched = matched
		}
		a.gestureMu.Unlock()
		if changed {
			a.gestureSvc.UpdateHUD(label, detail, matched)
		}

	case "end":
		a.gestureMu.Lock()
		pts := append(append([]gesture.Point(nil), a.gesturePoints...), gesture.Point{X: ev.X, Y: ev.Y})
		a.gesturePoints = nil
		a.lastHUDLabel = ""
		a.lastHUDDetail = ""
		a.lastHUDMatched = false
		a.gestureMu.Unlock()

		a.mu.Lock()
		rules := a.cfg.Gesture.Rules
		svc := a.gestureSvc
		a.mu.Unlock()

		rule, _, ok := gesture.MatchPointsForApp(rules, pts, ev.BundleID)
		if !ok {
			return
		}
		a.executeGestureRule(rule, svc)

	case "wheel_up", "wheel_down":
		trigger := gesture.TriggerWheelUp
		if ev.Kind == "wheel_down" {
			trigger = gesture.TriggerWheelDown
		}
		a.mu.Lock()
		rules := a.cfg.Gesture.Rules
		svc := a.gestureSvc
		a.mu.Unlock()

		rule, ok := gesture.MatchWheelForApp(rules, trigger, ev.BundleID)
		if !ok {
			return
		}
		if svc != nil {
			svc.FlashHUD(rule.Name, ruleActionSummary(rule), true)
		}
		a.executeGestureRule(rule, svc)

	case "mouse_button":
		parts := strings.SplitN(ev.Extra, "|", 2)
		btnID := gesture.MouseButtonID(parts[0])
		product := ""
		if len(parts) > 1 {
			product = parts[1]
		}
		a.mu.Lock()
		cfg := a.cfg.Gesture
		svc := a.gestureSvc
		a.mu.Unlock()

		_, _, buttonsEnabled, buttons := gesture.ResolveMouseSettings(cfg, product)
		if !buttonsEnabled {
			return
		}
		btnRule, ok := gesture.FindButtonRule(buttons, btnID)
		if !ok || !btnRule.Enabled {
			return
		}
		if svc != nil && cfg.ShowHUD {
			svc.FlashHUD(btnRule.Name, buttonActionSummary(btnRule), true)
		}
		a.executeGestureRule(gesture.Rule{
			Name:         btnRule.Name,
			Enabled:      btnRule.Enabled,
			Action:       btnRule.Action,
			Shortcut:     btnRule.Shortcut,
			SystemAction: btnRule.SystemAction,
			Command:      btnRule.Command,
		}, svc)

	case "mouse_devices_changed":
		go func() {
			a.mu.Lock()
			svc := a.gestureSvc
			win := a.settingsWin
			miceSig := a.settingsMouseDevices
			logiSig := a.settingsLogiStatus
			a.mu.Unlock()
			if svc == nil {
				return
			}
			mice := svc.ConnectedMice()
			logiStatus := svc.LogiDeviceStatus()
			if win != nil {
				win.Update(func() {
					if miceSig != nil {
						miceSig.Set(mice)
					}
					if logiSig != nil {
						logiSig.Set(logiStatus)
					}
				})
			}
			mygo.RunOnMain(a.update)
		}()

	case "button_middle", "button_back", "button_forward", "button_logi_mode_shift":
		var btnID gesture.MouseButtonID
		switch ev.Kind {
		case "button_middle":
			btnID = gesture.ButtonMiddle
		case "button_back":
			btnID = gesture.ButtonBack
		case "button_forward":
			btnID = gesture.ButtonForward
		case "button_logi_mode_shift":
			btnID = gesture.ButtonLogiModeShift
		}
		a.mu.Lock()
		cfg := a.cfg.Gesture
		svc := a.gestureSvc
		a.mu.Unlock()

		if !cfg.ButtonsEnabled {
			return
		}
		btnRule, ok := gesture.FindButtonRule(cfg.Buttons, btnID)
		if !ok || !btnRule.Enabled {
			return
		}
		if svc != nil && cfg.ShowHUD {
			svc.FlashHUD(btnRule.Name, buttonActionSummary(btnRule), true)
		}
		a.executeGestureRule(gesture.Rule{
			Name:         btnRule.Name,
			Enabled:      btnRule.Enabled,
			Action:       btnRule.Action,
			Shortcut:     btnRule.Shortcut,
			SystemAction: btnRule.SystemAction,
			Command:      btnRule.Command,
		}, svc)

	case "switcher_pin_toggle", "switcher_pin_left", "switcher_pin_right", "switcher_pin_move":
		a.updatePinnedApp(ev.Kind, ev.BundleID, ev.Extra)

	case "switcher_running_order":
		a.updateRunningAppOrder(ev.Extra)

	case "switcher_open_settings":
		mygo.RunOnMain(a.openSettings)

	case "switcher_hotkey":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			go func() {
				_ = svc.PerformSystemAction(gesture.SystemWindowSwitcher)
			}()
		}

	case "cancel":
		a.gestureMu.Lock()
		a.gesturePoints = nil
		a.lastHUDLabel = ""
		a.lastHUDDetail = ""
		a.lastHUDMatched = false
		a.gestureMu.Unlock()

	case "input_source_changed":
		a.wakeInputLoop()

	case "frontmost_app_changed":
		changed := false
		if ev.BundleID != "" {
			a.mu.Lock()
			changed = a.lastFrontApp.BundleID != ev.BundleID
			a.lastFrontApp = gesturemod.AppInfo{BundleID: ev.BundleID, Name: ev.Extra}
			a.mu.Unlock()
			if changed {
				a.onFrontmostAppChanged(ev.BundleID)
				mygo.RunOnMain(a.update)
			}
		}
		if !changed {
			a.wakeInputLoop()
		}

	case "ble_status_changed":
		go a.syncControlCenter()

	case "keep_awake_changed":
		go func() {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				if ka, err := svc.GetKeepAwakeStatus(); err == nil && !ka.Active {
					a.mu.Lock()
					wasActive := a.cfg.KeepAwakeActive
					a.cfg.KeepAwakeActive = false
					a.cfg.KeepAwakeExpiresAt = 0
					a.mu.Unlock()
					if wasActive {
						a.save()
					}
				}
			}
			a.syncControlCenter()
		}()

	case "clean_lock_changed":
		go a.syncControlCenter()

	case "cc_toggle_screen_clean", "screen_clean_hotkey":
		go a.toggleScreenClean()
	case "cc_capture":
		a.runCapture("capture")
	case "capture_action":
		a.runCapture(ev.Extra)
	case "open_text_history":
		mygo.RunOnMain(func() { a.openTextHistoryTab(0) })
	case "open_text_settings":
		mygo.RunOnMain(func() { a.openTextHistoryTab(2) })
	case "text_history_changed":
		a.mu.Lock()
		syncFn := a.settingsTextHistorySync
		a.mu.Unlock()
		if syncFn != nil {
			syncFn()
		}

	case "cc_toggle_keyboard_lock", "keyboard_lock_hotkey":
		go a.toggleKeyboardLock()

	case "cc_battery_topup_toggle":
		go a.toggleBatteryTopUp()

	case "cc_battery_calibration_stop":
		go a.stopBatteryCalibration()

	case "displays_changed":
		go func() {
			a.applyAutoDisconnectBuiltIn()
			a.syncControlCenter()
			a.mu.Lock()
			syncFn := a.settingsDisplaySync
			a.mu.Unlock()
			if syncFn != nil {
				syncFn()
			}
		}()

	case "cc_display_brightness":
		if idStr, valStr, ok := strings.Cut(ev.Extra, ":"); ok {
			if id, err := strconv.ParseUint(idStr, 10, 32); err == nil {
				if val, err := strconv.ParseFloat(valStr, 64); err == nil {
					a.setDisplayBrightnessAsync(uint32(id), val)
				}
			}
		}

	case "cc_display_volume":
		if idStr, valStr, ok := strings.Cut(ev.Extra, ":"); ok {
			if id, err := strconv.ParseUint(idStr, 10, 32); err == nil {
				if val, err := strconv.ParseFloat(valStr, 64); err == nil {
					a.setDisplayVolumeAsync(uint32(id), val)
				}
			}
		}

	case "cc_toggle_dark_mode":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			if vs, err := svc.GetSystemVisualState(); err == nil {
				_ = svc.SetDarkMode(!vs.DarkMode)
				a.syncControlCenter()
			}
		}

	case "cc_toggle_night_shift":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			if vs, err := svc.GetSystemVisualState(); err == nil {
				_ = svc.SetNightShift(!vs.NightShift)
				a.syncControlCenter()
			}
		}

	case "cc_toggle_true_tone":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			if vs, err := svc.GetSystemVisualState(); err == nil {
				_ = svc.SetTrueTone(!vs.TrueTone)
				a.syncControlCenter()
			}
		}

	case "cc_toggle_auto_brightness":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			if vs, err := svc.GetSystemVisualState(); err == nil {
				_ = svc.SetAutoBrightness(!vs.AutoBrightness)
				a.syncControlCenter()
				a.notifySettingsDisplaySync()
			}
		}

	case "cc_toggle_keyboard_backlight", "keyboard_backlight_hotkey":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			if vs, err := svc.GetSystemVisualState(); err == nil {
				_ = svc.SetKeyboardBacklightOff(!vs.KeyboardBacklightOff)
				a.syncControlCenter()
				a.notifySettingsDisplaySync()
			}
		}

	case "cc_toggle_sync_external_brightness":
		a.mu.Lock()
		next := a.cfg.Display
		next.SyncExternalBrightness = !next.SyncExternalBrightness
		a.mu.Unlock()
		a.setDisplayConfig(next)
		a.notifySettingsDisplaySync()

	case "cc_apply_preset":
		if ev.Extra != "" {
			a.mu.Lock()
			presets := append([]display.Preset(nil), a.cfg.Display.Presets...)
			a.mu.Unlock()
			for _, p := range presets {
				if p.ID == ev.Extra {
					go a.applyDisplayPreset(p)
					break
				}
			}
		}

	case "cc_display_mode":
		if idStr, modeStr, ok := strings.Cut(ev.Extra, ":"); ok {
			if id, err := strconv.ParseUint(idStr, 10, 32); err == nil {
				if modeIdx, err := strconv.Atoi(modeStr); err == nil {
					a.mu.Lock()
					svc := a.gestureSvc
					a.mu.Unlock()
					if svc != nil {
						go func() {
							_ = svc.SetDisplayMode(uint32(id), modeIdx)
							a.syncControlCenter()
						}()
					}
				}
			}
		}

	case "cc_display_set_main":
		if id, err := strconv.ParseUint(ev.Extra, 10, 32); err == nil {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				go func() {
					_ = svc.SetMainDisplay(uint32(id))
					a.syncControlCenter()
				}()
			}
		}

	case "cc_display_set_enabled":
		if idStr, enStr, ok := strings.Cut(ev.Extra, ":"); ok {
			if id, err := strconv.ParseUint(idStr, 10, 32); err == nil {
				enabled := enStr == "1"
				a.mu.Lock()
				svc := a.gestureSvc
				a.mu.Unlock()
				if svc != nil {
					go func() {
						_ = svc.SetDisplayEnabled(uint32(id), enabled)
						a.syncControlCenter()
					}()
				}
			}
		}

	case "cc_keep_awake_toggle":
		a.mu.Lock()
		svc := a.gestureSvc
		mode := a.cfg.KeepAwakeMode
		dur := a.cfg.KeepAwakeDurationMin
		a.mu.Unlock()
		if mode == "" {
			mode = "both"
		}
		if svc != nil {
			ka, _ := svc.GetKeepAwakeStatus()
			nextActive := !ka.Active
			var exp int64
			if nextActive && dur > 0 {
				exp = time.Now().Unix() + int64(dur)*60
			}
			a.mu.Lock()
			a.cfg.KeepAwakeActive = nextActive
			a.cfg.KeepAwakeExpiresAt = exp
			a.mu.Unlock()
			a.save()
			_ = svc.SetKeepAwake(nextActive, mode, dur)
			a.syncControlCenter()
		}

	case "cc_keep_awake_duration":
		mins, err := strconv.Atoi(ev.Extra)
		if err != nil || mins < 0 {
			mins = 0
		}
		var exp int64
		if mins > 0 {
			exp = time.Now().Unix() + int64(mins)*60
		}
		a.mu.Lock()
		a.cfg.KeepAwakeDurationMin = mins
		a.cfg.KeepAwakeActive = true
		a.cfg.KeepAwakeExpiresAt = exp
		mode := a.cfg.KeepAwakeMode
		svc := a.gestureSvc
		a.mu.Unlock()
		if mode == "" {
			mode = "both"
		}
		a.save()
		if svc != nil {
			_ = svc.SetKeepAwake(true, mode, mins)
			a.syncControlCenter()
		}

	case "cc_keep_awake_mode":
		mode := ev.Extra
		if mode != "both" && mode != "system" && mode != "display" {
			mode = "both"
		}
		a.mu.Lock()
		dur := a.cfg.KeepAwakeDurationMin
		var exp int64
		if dur > 0 {
			exp = time.Now().Unix() + int64(dur)*60
		}
		a.cfg.KeepAwakeMode = mode
		a.cfg.KeepAwakeActive = true
		a.cfg.KeepAwakeExpiresAt = exp
		svc := a.gestureSvc
		a.mu.Unlock()
		a.save()
		if svc != nil {
			_ = svc.SetKeepAwake(true, mode, dur)
			a.syncControlCenter()
		}

	case "cc_ble_toggle":
		a.mu.Lock()
		bleCfg := a.cfg.BLE
		bleCfg.Enabled = ev.Extra == "1"
		a.mu.Unlock()
		a.setBLEConfig(bleCfg)

	case "bt_devices_changed":
		go func() {
			a.syncControlCenter()
			a.notifySettingsBluetoothSync()
		}()

	case "cc_bt_connect":
		if ev.Extra != "" {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				go func(id string) {
					_ = svc.ConnectBluetoothDevice(id)
					a.syncControlCenter()
					a.notifySettingsBluetoothSync()
				}(ev.Extra)
			}
		}

	case "cc_bt_disconnect":
		if ev.Extra != "" {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				go func(id string) {
					_ = svc.DisconnectBluetoothDevice(id)
					a.syncControlCenter()
					a.notifySettingsBluetoothSync()
				}(ev.Extra)
			}
		}

	case "cc_bt_audio_output":
		if ev.Extra != "" {
			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				go func(id string) {
					_ = svc.SetBluetoothAudioOutput(id)
					a.syncControlCenter()
				}(ev.Extra)
			}
		}

	case "cc_lock_now":
		a.mu.Lock()
		svc := a.gestureSvc
		a.mu.Unlock()
		if svc != nil {
			_ = svc.LockScreenNow()
		}

	case "cc_toggle_input_lock":
		a.toggleInputEnabled()

	case "cc_input_mode":
		if ev.Extra != "" {
			a.setInputMode(ev.Extra)
		}

	case "cc_select_input_source":
		if ev.Extra != "" {
			a.setSource(ev.Extra)
		}

	case "cc_toggle_gesture":
		st := a.state()
		a.setGestureEnabled(!st.cfg.Gesture.Enabled)

	case "cc_open_settings":
		mygo.RunOnMain(a.openSettings)

	case "cc_check_update":
		mygo.RunOnMain(a.openSettingsForUpdate)

	case "cc_quit":
		mygo.App.Quit()
	}
}


func (a *app) pushHoldComboConfig(cfg keymap.Config) {
	if a.gestureSvc == nil {
		return
	}
	cfg = keymap.NormalizeConfig(cfg)
	excluded := make([]string, 0, len(cfg.ExcludedApps))
	for _, ex := range cfg.ExcludedApps {
		if ex.BundleID != "" {
			excluded = append(excluded, ex.BundleID)
		}
	}
	var rules []gesturemod.HoldComboRuleNative
	for _, d := range cfg.Devices {
		if !d.Enabled {
			continue
		}
		for _, c := range d.Combos {
			if !c.Enabled {
				continue
			}
			rules = append(rules, gesturemod.HoldComboRuleNative{
				DeviceProduct: d.Product,
				TriggerKey:    c.TriggerKey,
				ComboKey:      c.ComboKey,
				ActionType:    c.ActionType,
				Action:        c.Action,
				Repeat:        c.Repeat,
			})
		}
	}
	a.gestureSvc.SetHoldComboConfig(gesturemod.HoldComboConfigNative{
		ThresholdMs:       cfg.HoldThresholdMs,
		ExcludedBundleIDs: excluded,
		Rules:             rules,
	})
}

func (a *app) setKeymapConfig(cfg keymap.Config) {
	cfg = keymap.NormalizeConfig(cfg)
	a.mu.Lock()
	a.cfg.Keymap = cfg
	a.mu.Unlock()
	a.save()
	a.pushHoldComboConfig(cfg)
	a.syncGestureTap()
	go func() {
		if err := keymap.ApplyAll(cfg); err != nil && a.debug {
			log.Println("keymap apply:", err)
		}
	}()
}

func (a *app) keymapLoop() {
	cfg := a.state().cfg.Keymap
	a.pushHoldComboConfig(cfg)
	a.syncGestureTap()
	if cfg.HasEnabledDevice() {
		if err := keymap.ApplyAll(cfg); err != nil && a.debug {
			log.Println("keymap init apply:", err)
		}
	}
	var lastSig string
	if devs, err := keymap.ListKeyboards(); err == nil {
		lastSig = keyboardListSignature(devs)
	}
	var sigMu sync.Mutex
	onHotplug := func() {
		devs, err := keymap.ListKeyboards()
		if err != nil {
			return
		}
		sig := keyboardListSignature(devs)
		sigMu.Lock()
		changed := sig != lastSig
		if changed {
			lastSig = sig
		}
		sigMu.Unlock()
		if changed {
			cur := a.state().cfg.Keymap
			if cur.HasEnabledDevice() {
				if err := keymap.ApplyAll(cur); err != nil && a.debug {
					log.Println("keymap hotplug apply:", err)
				}
			}
		}
	}
	if err := keymap.WatchKeyboards(nil, onHotplug); err == nil {
		return
	}
	ticker := time.NewTicker(60 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		onHotplug()
	}
}

func keyboardListSignature(devs []keymap.KeyboardDevice) string {
	if len(devs) == 0 {
		return ""
	}
	parts := make([]string, len(devs))
	for i, d := range devs {
		parts[i] = d.Product
	}
	return strings.Join(parts, "|")
}


func (a *app) updatePinnedApp(kind, bundleID, name string) {
	if bundleID == "" {
		return
	}
	a.mu.Lock()
	cfg := a.cfg.Gesture
	pinned := append([]gesture.PinnedApp(nil), cfg.PinnedApps...)
	a.mu.Unlock()

	idx := -1
	for i, p := range pinned {
		if p.BundleID == bundleID {
			idx = i
			break
		}
	}

	switch kind {
	case "switcher_pin_toggle":
		if idx >= 0 {
			pinned = append(pinned[:idx], pinned[idx+1:]...)
		} else {
			if name == "" {
				name = bundleID
			}
			pinned = append(pinned, gesture.PinnedApp{BundleID: bundleID, Name: name})
		}
	case "switcher_pin_left":
		if idx > 0 {
			pinned[idx-1], pinned[idx] = pinned[idx], pinned[idx-1]
		}
	case "switcher_pin_right":
		if idx >= 0 && idx+1 < len(pinned) {
			pinned[idx+1], pinned[idx] = pinned[idx], pinned[idx+1]
		}
	case "switcher_pin_move":
		if idx >= 0 {
			if target, err := strconv.Atoi(name); err == nil {
				if target < 0 {
					target = 0
				}
				if target >= len(pinned) {
					target = len(pinned) - 1
				}
				if target != idx {
					item := pinned[idx]
					pinned = append(pinned[:idx], pinned[idx+1:]...)
					pinned = append(pinned[:target], append([]gesture.PinnedApp{item}, pinned[target:]...)...)
				}
			}
		}
	}

	cfg.PinnedApps = pinned
	a.applyGestureConfig(cfg)
}

func (a *app) updateRunningAppOrder(csv string) {
	seen := make(map[string]struct{})
	var order []string
	for _, part := range strings.Split(csv, ",") {
		id := strings.TrimSpace(part)
		if id == "" {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		order = append(order, id)
	}
	a.mu.Lock()
	cfg := a.cfg.Gesture
	cfg.RunningAppOrder = order
	a.mu.Unlock()
	a.applyGestureConfig(cfg)
}

func (a *app) executeGestureRule(rule gesture.Rule, svc gesturemod.Service) {
	if rule.Action == gesture.ActionCommand {
		cmd := rule.Command
		go func() {
			if err := gesture.RunCommand(cmd); err != nil && a.debug {
				log.Println("gesture command:", err)
			}
		}()
		return
	}
	if svc == nil {
		return
	}
	if rule.Action == gesture.ActionSystem {
		sysAct := rule.SystemAction
		go func() {
			if err := svc.PerformSystemAction(sysAct); err != nil && a.debug {
				log.Println("gesture system action:", err)
			}
		}()
		return
	}
	if key, cmd, opt, ctrl, shift, ok := gesture.ParseAccelerator(rule.Shortcut); ok {
		go func() {
			if err := svc.SendShortcut(key, cmd, opt, ctrl, shift); err != nil && a.debug {
				log.Println("gesture shortcut:", err)
			}
		}()
	}
}

