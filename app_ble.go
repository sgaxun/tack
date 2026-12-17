package main

import (
	"tack/internal/ble"
	gesturemod "tack/modules/gesture"
)

func toNativeBLEConfig(cfg ble.Config) gesturemod.BLEConfig {
	extraIDs := make([]string, 0, len(cfg.ExtraDevices))
	extraNames := make([]string, 0, len(cfg.ExtraDevices))
	for _, dev := range cfg.ExtraDevices {
		extraIDs = append(extraIDs, dev.ID)
		extraNames = append(extraNames, dev.Name)
	}
	return gesturemod.BLEConfig{
		Enabled:                cfg.Enabled,
		DeviceID:               cfg.DeviceID,
		DeviceName:             cfg.DeviceName,
		ExtraDeviceIDs:         extraIDs,
		ExtraDeviceNames:       extraNames,
		MultiDeviceLockMode:    cfg.MultiDeviceLockMode,
		SafeWiFiSSIDs:          append([]string(nil), cfg.SafeWiFiSSIDs...),
		LockRSSI:               cfg.LockRSSI,
		UnlockRSSI:             cfg.UnlockRSSI,
		MinRSSI:                cfg.MinRSSI,
		LockDelaySeconds:       cfg.LockDelaySeconds,
		NoSignalTimeoutSeconds: cfg.NoSignalTimeoutSeconds,
		WakeOnProximity:        cfg.WakeOnProximity,
		WakeWithoutUnlock:      cfg.WakeWithoutUnlock,
		PauseMediaOnLock:       cfg.PauseMediaOnLock,
		UseScreensaverToLock:   cfg.UseScreensaverToLock,
		TurnOffDisplayOnLock:   cfg.TurnOffDisplayOnLock,
		PassiveMode:            cfg.PassiveMode,
	}
}

func toNativeBluetoothDeviceSettings(cfg ble.Config) gesturemod.BluetoothDeviceSettings {
	return gesturemod.BluetoothDeviceSettings{
		ShowConnectHUD:         cfg.ShowConnectHUD,
		LowBatteryAlertEnabled: cfg.LowBatteryAlertEnabled,
		LowBatteryThreshold:    cfg.LowBatteryThreshold,
		HiddenDeviceIDs:        append([]string(nil), cfg.HiddenDeviceIDs...),
	}
}

func (a *app) setBLEConfig(cfg ble.Config) {
	cfg = ble.NormalizeConfig(cfg)
	a.mu.Lock()
	a.cfg.BLE = cfg
	svc := a.gestureSvc
	a.mu.Unlock()
	a.save()
	if svc != nil {
		_ = svc.SetBLEConfig(toNativeBLEConfig(cfg))
		_ = svc.SetBluetoothDeviceSettings(toNativeBluetoothDeviceSettings(cfg))
	}
	a.syncControlCenter()
}


func (a *app) notifySettingsBluetoothSync() {
	a.mu.Lock()
	syncFn := a.settingsBluetoothSync
	a.mu.Unlock()
	if syncFn != nil {
		syncFn()
	}
}

