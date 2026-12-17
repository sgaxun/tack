package ble

import "testing"

func TestDefaultConfig(t *testing.T) {
	cfg := DefaultConfig()
	if cfg.Enabled {
		t.Fatalf("expected default Enabled=false")
	}
	if cfg.LockRSSI != -80 || cfg.UnlockRSSI != -60 || cfg.MinRSSI != -90 {
		t.Fatalf("unexpected RSSI defaults: %+v", cfg)
	}
	if cfg.LockDelaySeconds != 5 || cfg.NoSignalTimeoutSeconds != 10 {
		t.Fatalf("unexpected timing defaults: %+v", cfg)
	}
	if !cfg.WakeOnProximity || !cfg.PauseMediaOnLock {
		t.Fatalf("expected WakeOnProximity and PauseMediaOnLock true by default")
	}
	if !cfg.DeviceSettingsInitialized || !cfg.ShowConnectHUD || !cfg.ShowDevicesInControlCenter || !cfg.LowBatteryAlertEnabled || cfg.LowBatteryThreshold != 15 {
		t.Fatalf("unexpected device settings defaults: %+v", cfg)
	}
}

func TestNormalizeConfig(t *testing.T) {
	cfg := NormalizeConfig(Config{})
	if cfg.LockRSSI != -80 || cfg.UnlockRSSI != -60 || cfg.MinRSSI != -90 {
		t.Fatalf("zero config should fill defaults: %+v", cfg)
	}
	if cfg.LockDelaySeconds != 5 || cfg.NoSignalTimeoutSeconds != 10 {
		t.Fatalf("zero timing should fill defaults: %+v", cfg)
	}
	if !cfg.DeviceSettingsInitialized || !cfg.ShowConnectHUD || !cfg.ShowDevicesInControlCenter || !cfg.LowBatteryAlertEnabled || cfg.LowBatteryThreshold != 15 {
		t.Fatalf("legacy config should migrate device settings defaults: %+v", cfg)
	}

	clamped := NormalizeConfig(Config{
		LockRSSI:                  -50,
		UnlockRSSI:                -70,
		MinRSSI:                   -150,
		LockDelaySeconds:          200,
		NoSignalTimeoutSeconds:    300,
		DeviceSettingsInitialized: true,
		LowBatteryThreshold:       80,
		HiddenDeviceIDs:           []string{" AA:BB ", "", "AA:BB", "CC:DD"},
	})
	if clamped.UnlockRSSI != clamped.LockRSSI {
		t.Fatalf("expected UnlockRSSI >= LockRSSI, got %d < %d", clamped.UnlockRSSI, clamped.LockRSSI)
	}
	if clamped.MinRSSI != -110 {
		t.Fatalf("expected MinRSSI clamped to -110, got %d", clamped.MinRSSI)
	}
	if clamped.LockDelaySeconds != 60 || clamped.NoSignalTimeoutSeconds != 120 {
		t.Fatalf("expected timings clamped to 60/120, got %d/%d", clamped.LockDelaySeconds, clamped.NoSignalTimeoutSeconds)
	}
	if clamped.LowBatteryThreshold != 50 {
		t.Fatalf("expected LowBatteryThreshold clamped to 50, got %d", clamped.LowBatteryThreshold)
	}
	if len(clamped.HiddenDeviceIDs) != 2 || clamped.HiddenDeviceIDs[0] != "AA:BB" || clamped.HiddenDeviceIDs[1] != "CC:DD" {
		t.Fatalf("expected deduplicated HiddenDeviceIDs, got %+v", clamped.HiddenDeviceIDs)
	}

	multi := NormalizeConfig(Config{
		DeviceID: "DEV-1",
		ExtraDevices: []BeaconDevice{
			{ID: "DEV-1", Name: "Primary Dup"},
			{ID: "dev-2", Name: "Watch"},
			{ID: "DEV-2", Name: "Watch Dup"},
			{ID: "", Name: "Empty"},
		},
		SafeWiFiSSIDs: []string{" HomeWiFi ", "homewifi", "", "Office-5G"},
	})
	if len(multi.ExtraDevices) != 1 || multi.ExtraDevices[0].ID != "dev-2" {
		t.Fatalf("unexpected normalized ExtraDevices: %+v", multi.ExtraDevices)
	}
	if len(multi.SafeWiFiSSIDs) != 2 || multi.SafeWiFiSSIDs[0] != "HomeWiFi" || multi.SafeWiFiSSIDs[1] != "Office-5G" {
		t.Fatalf("unexpected normalized SafeWiFiSSIDs: %+v", multi.SafeWiFiSSIDs)
	}
	if multi.MultiDeviceLockMode != MultiDeviceLockAnyPresent {
		t.Fatalf("expected default MultiDeviceLockMode=%q, got %q", MultiDeviceLockAnyPresent, multi.MultiDeviceLockMode)
	}
	customMode := NormalizeConfig(Config{MultiDeviceLockMode: MultiDeviceLockPrimaryOnly})
	if customMode.MultiDeviceLockMode != MultiDeviceLockPrimaryOnly {
		t.Fatalf("expected MultiDeviceLockPrimaryOnly preserved, got %q", customMode.MultiDeviceLockMode)
	}
}
