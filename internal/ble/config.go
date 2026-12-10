package ble

import "strings"

// Config configures Bluetooth proximity auto-lock/unlock and Bluetooth device battery/HUD.
type Config struct {
	Enabled                    bool     `json:"enabled"`
	DeviceID                   string   `json:"deviceId"`
	DeviceName                 string   `json:"deviceName"`
	LockRSSI                   int      `json:"lockRssi"`
	UnlockRSSI                 int      `json:"unlockRssi"`
	MinRSSI                    int      `json:"minRssi"`
	LockDelaySeconds           int      `json:"lockDelaySeconds"`
	NoSignalTimeoutSeconds     int      `json:"noSignalTimeoutSeconds"`
	WakeOnProximity            bool     `json:"wakeOnProximity"`
	WakeWithoutUnlock          bool     `json:"wakeWithoutUnlock"`
	PauseMediaOnLock           bool     `json:"pauseMediaOnLock"`
	UseScreensaverToLock       bool     `json:"useScreensaverToLock"`
	TurnOffDisplayOnLock       bool     `json:"turnOffDisplayOnLock"`
	PassiveMode                bool     `json:"passiveMode"`
	DeviceSettingsInitialized  bool     `json:"deviceSettingsInitialized"`
	ShowConnectHUD             bool     `json:"showConnectHud"`
	ShowDevicesInControlCenter bool     `json:"showDevicesInControlCenter"`
	LowBatteryAlertEnabled     bool     `json:"lowBatteryAlertEnabled"`
	LowBatteryThreshold        int      `json:"lowBatteryThreshold"`
	HiddenDeviceIDs            []string `json:"hiddenDeviceIds,omitempty"`
}

// DefaultConfig returns sensible defaults modeled after BLEUnlock.
func DefaultConfig() Config {
	return Config{
		Enabled:                    false,
		LockRSSI:                   -80,
		UnlockRSSI:                 -60,
		MinRSSI:                    -90,
		LockDelaySeconds:           5,
		NoSignalTimeoutSeconds:     10,
		WakeOnProximity:            true,
		PauseMediaOnLock:           true,
		DeviceSettingsInitialized:  true,
		ShowConnectHUD:             true,
		ShowDevicesInControlCenter: true,
		LowBatteryAlertEnabled:     true,
		LowBatteryThreshold:        15,
	}
}

// NormalizeConfig clamps numeric thresholds and fills missing defaults.
func NormalizeConfig(cfg Config) Config {
	if cfg.LockRSSI == 0 {
		cfg.LockRSSI = -80
	}
	if cfg.UnlockRSSI == 0 {
		cfg.UnlockRSSI = -60
	}
	if cfg.MinRSSI == 0 {
		cfg.MinRSSI = -90
	}
	if cfg.LockRSSI < -100 {
		cfg.LockRSSI = -100
	} else if cfg.LockRSSI > -20 {
		cfg.LockRSSI = -20
	}
	if cfg.UnlockRSSI < -100 {
		cfg.UnlockRSSI = -100
	} else if cfg.UnlockRSSI > -20 {
		cfg.UnlockRSSI = -20
	}
	if cfg.UnlockRSSI < cfg.LockRSSI {
		cfg.UnlockRSSI = cfg.LockRSSI
	}
	if cfg.MinRSSI < -110 {
		cfg.MinRSSI = -110
	} else if cfg.MinRSSI > -40 {
		cfg.MinRSSI = -40
	}
	if cfg.LockDelaySeconds <= 0 {
		cfg.LockDelaySeconds = 5
	} else if cfg.LockDelaySeconds > 60 {
		cfg.LockDelaySeconds = 60
	}
	if cfg.NoSignalTimeoutSeconds <= 0 {
		cfg.NoSignalTimeoutSeconds = 10
	} else if cfg.NoSignalTimeoutSeconds > 120 {
		cfg.NoSignalTimeoutSeconds = 120
	}
	if !cfg.DeviceSettingsInitialized {
		cfg.ShowConnectHUD = true
		cfg.ShowDevicesInControlCenter = true
		cfg.LowBatteryAlertEnabled = true
		if cfg.LowBatteryThreshold <= 0 {
			cfg.LowBatteryThreshold = 15
		}
		cfg.DeviceSettingsInitialized = true
	}
	if cfg.LowBatteryThreshold <= 0 {
		cfg.LowBatteryThreshold = 15
	} else if cfg.LowBatteryThreshold < 5 {
		cfg.LowBatteryThreshold = 5
	} else if cfg.LowBatteryThreshold > 50 {
		cfg.LowBatteryThreshold = 50
	}
	if len(cfg.HiddenDeviceIDs) > 0 {
		seen := make(map[string]struct{}, len(cfg.HiddenDeviceIDs))
		cleaned := make([]string, 0, len(cfg.HiddenDeviceIDs))
		for _, id := range cfg.HiddenDeviceIDs {
			id = strings.TrimSpace(id)
			if id == "" {
				continue
			}
			if _, ok := seen[id]; ok {
				continue
			}
			seen[id] = struct{}{}
			cleaned = append(cleaned, id)
		}
		cfg.HiddenDeviceIDs = cleaned
	}
	return cfg
}
