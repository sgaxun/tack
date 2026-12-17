package main

import (
	"tack/internal/display"
	gesturemod "tack/modules/gesture"
)

func (a *app) setDisplayConfig(cfg display.Config) {
	cfg = display.NormalizeConfig(cfg)
	a.mu.Lock()
	prevAuto := a.cfg.Display.AutoDisconnectBuiltIn
	prevKbShortcut := a.cfg.Display.KeyboardBacklightShortcut
	prevSyncExt := a.cfg.Display.SyncExternalBrightness
	a.cfg.Display = cfg
	curGesture := a.cfg.Gesture
	svc := a.gestureSvc
	a.mu.Unlock()
	a.save()
	if svc != nil && cfg.SyncExternalBrightness != prevSyncExt {
		_ = svc.SetSyncExternalBrightness(cfg.SyncExternalBrightness)
	}
	if cfg.KeyboardBacklightShortcut != prevKbShortcut {
		if svc != nil {
			svc.SetConfig(a.toNativeGestureConfig(curGesture))
		}
		a.syncGestureTap()
	}
	if cfg.AutoDisconnectBuiltIn {
		go func() {
			a.applyAutoDisconnectBuiltIn()
			a.syncControlCenter()
			a.notifySettingsDisplaySync()
		}()
	} else if prevAuto && !cfg.AutoDisconnectBuiltIn {
		go func() {
			a.reconnectBuiltInDisplayIfDisabled()
			a.syncControlCenter()
			a.notifySettingsDisplaySync()
		}()
	} else {
		go a.syncControlCenter()
	}
}

func (a *app) reconnectBuiltInDisplayIfDisabled() {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	displays, err := svc.GetDisplays()
	if err != nil {
		return
	}
	for _, d := range displays {
		if d.IsBuiltIn && !d.Enabled {
			_ = svc.SetDisplayEnabled(d.DisplayID, true)
			break
		}
	}
}

func (a *app) notifySettingsDisplaySync() {
	a.mu.Lock()
	syncFn := a.settingsDisplaySync
	a.mu.Unlock()
	if syncFn != nil {
		syncFn()
	}
}


func (a *app) setDisplayBrightnessAsync(displayID uint32, level float64) {
	a.dispSliderMu.Lock()
	if a.pendingBright == nil {
		a.pendingBright = make(map[uint32]float64)
	}
	a.pendingBright[displayID] = level
	if a.brightWorkerActive {
		a.dispSliderMu.Unlock()
		return
	}
	a.brightWorkerActive = true
	a.dispSliderMu.Unlock()

	go func() {
		for {
			a.dispSliderMu.Lock()
			if len(a.pendingBright) == 0 {
				a.brightWorkerActive = false
				a.dispSliderMu.Unlock()
				return
			}
			batch := a.pendingBright
			a.pendingBright = make(map[uint32]float64)
			a.dispSliderMu.Unlock()

			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				for id, val := range batch {
					_ = svc.SetDisplayBrightness(id, val)
				}
			}
		}
	}()
}

func (a *app) setDisplayVolumeAsync(displayID uint32, level float64) {
	a.dispSliderMu.Lock()
	if a.pendingVol == nil {
		a.pendingVol = make(map[uint32]float64)
	}
	a.pendingVol[displayID] = level
	if a.volWorkerActive {
		a.dispSliderMu.Unlock()
		return
	}
	a.volWorkerActive = true
	a.dispSliderMu.Unlock()

	go func() {
		for {
			a.dispSliderMu.Lock()
			if len(a.pendingVol) == 0 {
				a.volWorkerActive = false
				a.dispSliderMu.Unlock()
				return
			}
			batch := a.pendingVol
			a.pendingVol = make(map[uint32]float64)
			a.dispSliderMu.Unlock()

			a.mu.Lock()
			svc := a.gestureSvc
			a.mu.Unlock()
			if svc != nil {
				for id, val := range batch {
					_ = svc.SetDisplayVolume(id, val)
				}
			}
		}
	}()
}

func (a *app) applyAutoDisconnectBuiltIn() {
	a.mu.Lock()
	autoDisconnect := a.cfg.Display.AutoDisconnectBuiltIn
	svc := a.gestureSvc
	a.mu.Unlock()
	if !autoDisconnect || svc == nil {
		return
	}
	displays, err := svc.GetDisplays()
	if err != nil {
		return
	}
	hasExternal := false
	var builtInID uint32
	builtInEnabled := false
	for _, d := range displays {
		if d.IsBuiltIn {
			builtInID = d.DisplayID
			builtInEnabled = d.Enabled
		} else if d.Enabled {
			hasExternal = true
		}
	}
	if hasExternal && builtInEnabled && builtInID != 0 {
		_ = svc.SetDisplayEnabled(builtInID, false)
	}
}

func (a *app) applyDisplayPreset(preset display.Preset) {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	displays, err := svc.GetDisplays()
	if err != nil {
		return
	}

	matchDisplay := func(list []gesturemod.DisplayInfo, pd display.PresetDisplay) (gesturemod.DisplayInfo, bool) {
		if pd.UUID != "" {
			for _, d := range list {
				if d.UUID == pd.UUID {
					return d, true
				}
			}
		}
		if pd.Name != "" {
			for _, d := range list {
				if d.Name == pd.Name {
					return d, true
				}
			}
		}
		return gesturemod.DisplayInfo{}, false
	}

	enableChanged := false
	for _, pd := range preset.Displays {
		if d, ok := matchDisplay(displays, pd); ok && d.Enabled != pd.Enabled {
			if err := svc.SetDisplayEnabled(d.DisplayID, pd.Enabled); err == nil {
				enableChanged = true
			}
		}
	}
	if enableChanged {
		if updated, err := svc.GetDisplays(); err == nil {
			displays = updated
		}
	}

	var arrangement []gesturemod.DisplayArrangementItem
	for _, pd := range preset.Displays {
		if !pd.Enabled {
			continue
		}
		d, ok := matchDisplay(displays, pd)
		if !ok || !d.Enabled {
			continue
		}
		if pd.Width > 0 && pd.Height > 0 && len(d.Modes) > 0 {
			bestIdx := -1
			bestDiff := 1e9
			for _, m := range d.Modes {
				if m.Width == pd.Width && m.Height == pd.Height && m.HiDPI == pd.HiDPI {
					diff := m.RefreshHz - pd.RefreshHz
					if diff < 0 {
						diff = -diff
					}
					if diff < bestDiff {
						bestDiff = diff
						bestIdx = m.ModeIndex
					}
				}
			}
			if bestIdx >= 0 {
				_ = svc.SetDisplayMode(d.DisplayID, bestIdx)
			}
		}
		arrangement = append(arrangement, gesturemod.DisplayArrangementItem{
			DisplayID: d.DisplayID,
			OriginX:   pd.OriginX,
			OriginY:   pd.OriginY,
			IsMain:    pd.IsMain,
		})
		_ = svc.SetDisplayBrightness(d.DisplayID, pd.Brightness)
	}
	if len(arrangement) > 0 {
		_ = svc.SetDisplayArrangement(arrangement)
	}
	a.syncControlCenter()
	a.mu.Lock()
	syncFn := a.settingsDisplaySync
	a.mu.Unlock()
	if syncFn != nil {
		syncFn()
	}
}

