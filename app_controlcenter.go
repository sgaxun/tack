package main

import (
	"slices"
	"strings"
	"sync"
	"time"

	"tack/internal/battery"
	"tack/internal/tis"
	gesturemod "tack/modules/gesture"
)

type controlCenterSection struct {
	key, label string
}

var controlCenterSections = []controlCenterSection{
	{"displays", "显示器与外观"},
	{"bluetooth", "蓝牙设备与电量"},
	{"battery", "电池与充电控制"},
	{"ble", "蓝牙靠近自动解锁"},
	{"tiles", "输入法与右键手势"},
	{"keepAwake", "保持常亮"},
	{"cleanLock", "屏幕清洁与锁定键盘"},
}

type controlCenterConfig struct {
	Order  []string `json:"order,omitempty"`
	Hidden []string `json:"hidden,omitempty"`
}

func isValidControlCenterSection(key string) bool {
	for _, sec := range controlCenterSections {
		if sec.key == key {
			return true
		}
	}
	return false
}

func (c controlCenterConfig) normalized() controlCenterConfig {
	order := make([]string, 0, len(controlCenterSections))
	for _, key := range c.Order {
		if isValidControlCenterSection(key) && !slices.Contains(order, key) {
			order = append(order, key)
		}
	}
	for _, sec := range controlCenterSections {
		if !slices.Contains(order, sec.key) {
			order = append(order, sec.key)
		}
	}
	var hidden []string
	for _, key := range c.Hidden {
		if isValidControlCenterSection(key) && !slices.Contains(hidden, key) {
			hidden = append(hidden, key)
		}
	}
	return controlCenterConfig{Order: order, Hidden: hidden}
}

func (a *app) setControlCenterConfig(cfg controlCenterConfig) {
	cfg = cfg.normalized()
	a.mu.Lock()
	a.cfg.ControlCenter = cfg
	a.mu.Unlock()
	a.save()
	a.syncControlCenterForce()
}

func (a *app) restoreKeepAwake(svc gesturemod.Service) {
	if svc == nil {
		return
	}
	a.mu.Lock()
	active := a.cfg.KeepAwakeActive
	mode := a.cfg.KeepAwakeMode
	dur := a.cfg.KeepAwakeDurationMin
	exp := a.cfg.KeepAwakeExpiresAt
	a.mu.Unlock()
	if !active {
		return
	}
	if mode == "" {
		mode = "both"
	}
	if dur <= 0 || exp == 0 {
		_ = svc.SetKeepAwake(true, mode, 0)
		return
	}
	remSec := exp - time.Now().Unix()
	if remSec <= 0 {
		a.mu.Lock()
		a.cfg.KeepAwakeActive = false
		a.cfg.KeepAwakeExpiresAt = 0
		a.mu.Unlock()
		a.save()
		return
	}
	_ = svc.SetKeepAwake(true, mode, int((remSec+59)/60))
}

func (a *app) syncControlCenter() {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil || !svc.IsControlCenterVisible() {
		return
	}
	a.syncControlCenterForce()
}

type ccSyncEntry struct {
	inFlight bool
	pending  bool
}

var (
	ccSyncMu    sync.Mutex
	ccSyncState = map[*app]*ccSyncEntry{}
)

func (a *app) syncControlCenterForce() {
	ccSyncMu.Lock()
	entry := ccSyncState[a]
	if entry == nil {
		entry = &ccSyncEntry{}
		ccSyncState[a] = entry
	}
	if entry.inFlight {
		entry.pending = true
		ccSyncMu.Unlock()
		return
	}
	entry.inFlight = true
	ccSyncMu.Unlock()

	for {
		a.runSyncControlCenterOnce()

		ccSyncMu.Lock()
		if entry.pending {
			entry.pending = false
			ccSyncMu.Unlock()
			continue
		}
		entry.inFlight = false
		ccSyncMu.Unlock()
		return
	}
}

func (a *app) runSyncControlCenterOnce() {
	st := a.state()
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	bleSt, _ := svc.GetBLEStatus()
	kaSt, _ := svc.GetKeepAwakeStatus()
	kaMode := st.cfg.KeepAwakeMode
	if kaSt.Active && kaSt.Mode != "" {
		kaMode = kaSt.Mode
	}
	if kaMode == "" {
		kaMode = "both"
	}
	kaDur := st.cfg.KeepAwakeDurationMin
	if kaSt.Active {
		kaDur = kaSt.DurationMin
	}

	a.updateMu.Lock()
	updateAvail := a.updateState.release != nil
	updateVer := ""
	if a.updateState.release != nil {
		updateVer = a.updateState.release.Version
	}
	a.updateMu.Unlock()

	sources := make([]gesturemod.InputSourceInfo, 0, len(st.sources))
	for _, s := range st.sources {
		sources = append(sources, gesturemod.InputSourceInfo{
			ID:              s.ID,
			Name:            s.Name,
			SettingsAppPath: tis.FindSettingsApp(s.ID),
		})
	}
	inputMode := st.cfg.Input.EffectiveMode()
	activeSourceID := st.cfg.LockedID
	if inputMode != tis.ModeLock && st.current != "" {
		activeSourceID = st.current
	}
	activeSourceName := a.name(activeSourceID)
	deviceName := st.cfg.BLE.DeviceName
	if bleSt.DeviceName != "" {
		deviceName = bleSt.DeviceName
	}

	displays, _ := svc.GetDisplays()
	visState, _ := svc.GetSystemVisualState()
	presetSummaries := make([]gesturemod.DisplayPresetSummary, 0, len(st.cfg.Display.Presets))
	for _, p := range st.cfg.Display.Presets {
		presetSummaries = append(presetSummaries, gesturemod.DisplayPresetSummary{
			ID:   p.ID,
			Name: p.Name,
		})
	}

	var btDevices []gesturemod.BluetoothDeviceBattery
	if st.cfg.BLE.ShowDevicesInControlCenter {
		allBT, _ := svc.GetBluetoothDevices()
		hidden := make(map[string]struct{}, len(st.cfg.BLE.HiddenDeviceIDs))
		for _, id := range st.cfg.BLE.HiddenDeviceIDs {
			hidden[id] = struct{}{}
		}
		for _, d := range allBT {
			if _, ok := hidden[d.ID]; !ok {
				btDevices = append(btDevices, d)
			}
		}
	}

	clSt, _ := svc.GetCleanLockStatus()

	a.mu.Lock()
	optState := a.batteryOptimisticState
	optUntil := a.batteryOptimisticUntil
	a.mu.Unlock()
	activeOpt := ""
	if optState != "" && time.Now().Before(optUntil) {
		activeOpt = optState
	}
	ccCharging := battery.ResolveTrayState(st.cfg.Battery, st.batteryInfo, st.batteryTopUp, st.batteryCal, activeOpt) == "charging"

	_ = svc.UpdateControlCenter(gesturemod.ControlCenterState{
		BLEEnabled:        st.cfg.BLE.Enabled,
		BLEDeviceName:     deviceName,
		BLERSSI:           bleSt.RSSI,
		BLESignalMode:     bleSt.SignalMode,
		BLEProximityState: bleSt.ProximityState,
		BLEBluetoothState: bleSt.BluetoothState,
		InputLocked:       st.cfg.Locked,
		InputMode:         inputMode,
		InputSourceName:   activeSourceName,
		InputSourceID:     activeSourceID,
		InputSources:      sources,
		GestureEnabled:    st.cfg.Gesture.Enabled,
		UpdateAvailable:       updateAvail,
		UpdateVersion:         updateVer,
		AppVersion:            appVersion,
		KeepAwakeActive:       kaSt.Active,
		KeepAwakeMode:         kaMode,
		KeepAwakeDurationMin:  kaDur,
		KeepAwakeRemainingSec: kaSt.RemainingSec,
		Displays:              displays,
		DarkMode:              visState.DarkMode,
		NightShift:            visState.NightShift,
		TrueTone:              visState.TrueTone,
		AutoBrightness:         visState.AutoBrightness,
		KeyboardBacklightOff:   visState.KeyboardBacklightOff,
		SyncExternalBrightness: st.cfg.Display.SyncExternalBrightness,
		DisplayPresets:         presetSummaries,
		ShowBluetoothDevices:   st.cfg.BLE.ShowDevicesInControlCenter,
		BluetoothDevices:       btDevices,
		ScreenCleanActive:        clSt.ScreenCleanActive,
		KeyboardLockActive:       clSt.KeyboardLockActive,
		BatteryPresent:           st.batteryInfo.Present,
		BatteryControlEnabled:    st.cfg.Battery.Enabled,
		BatteryHelperInstalled:   st.batteryHelperOK || (svc != nil && svc.PowerUISupported()),
		BatteryPercent:           st.batteryInfo.Percent,
		BatteryChargeLimit:       st.cfg.Battery.ChargeLimit,
		BatteryIsCharging:        ccCharging,
		BatteryExternalConnected: st.batteryInfo.ExternalConnected,
		BatteryTopUp:             st.batteryTopUp,
		BatteryCalibrationPhase:  st.batteryCal.Phase,
		BatteryWatts:             st.batteryInfo.BatteryWatts,
		BatterySystemWatts:       st.batteryInfo.SystemWatts,
		BatteryHealthPercent:        st.batteryInfo.HealthPercent,
		BatteryCycleCount:           st.batteryInfo.CycleCount,
		BatteryTemperatureC:         st.batteryInfo.TemperatureC,
		BatteryCalibrationDue:       battery.NeedsCalibrationReminder(st.cfg.Battery, time.Now().Unix()),
		BatteryDaysSinceCalibration: battery.DaysSinceCalibration(st.cfg.Battery, time.Now().Unix()),
		SectionOrder:                st.cfg.ControlCenter.normalized().Order,
		HiddenSections:              st.cfg.ControlCenter.normalized().Hidden,
	})
}

func (a *app) setCleanLockShortcuts(screenClean, keyboardLock string) {
	a.mu.Lock()
	a.cfg.ScreenCleanShortcut = strings.TrimSpace(screenClean)
	a.cfg.KeyboardLockShortcut = strings.TrimSpace(keyboardLock)
	curGesture := a.cfg.Gesture
	svc := a.gestureSvc
	a.mu.Unlock()
	a.save()
	if svc != nil {
		svc.SetConfig(a.toNativeGestureConfig(curGesture))
	}
	a.syncGestureTap()
}

func (a *app) toggleScreenClean() {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	if !svc.IsTrusted() {
		svc.PromptTrust()
		svc.FlashHUD("需要辅助功能权限", "请在系统设置中授权后使用", false)
		return
	}
	st, _ := svc.GetCleanLockStatus()
	_ = svc.SetScreenClean(!st.ScreenCleanActive)
	a.syncControlCenter()
}

func (a *app) toggleKeyboardLock() {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	if !svc.IsTrusted() {
		svc.PromptTrust()
		svc.FlashHUD("需要辅助功能权限", "请在系统设置中授权后使用", false)
		return
	}
	st, _ := svc.GetCleanLockStatus()
	_ = svc.SetKeyboardLock(!st.KeyboardLockActive)
	a.syncControlCenter()
}


func (a *app) setSystemMonitorEnabled(enabled bool) {
	a.mu.Lock()
	a.cfg.SystemMonitorDisabled = !enabled
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc != nil {
		svc.SetSystemMonitorEnabled(enabled)
	}
	a.syncIcon()
	a.save()
}

