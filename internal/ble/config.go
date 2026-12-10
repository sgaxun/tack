package ble

// Config configures Bluetooth proximity auto-lock and auto-unlock.
type Config struct {
	Enabled                 bool   `json:"enabled"`
	DeviceID                string `json:"deviceId"`
	DeviceName              string `json:"deviceName"`
	LockRSSI                int    `json:"lockRssi"`
	UnlockRSSI              int    `json:"unlockRssi"`
	MinRSSI                 int    `json:"minRssi"`
	LockDelaySeconds        int    `json:"lockDelaySeconds"`
	NoSignalTimeoutSeconds  int    `json:"noSignalTimeoutSeconds"`
	WakeOnProximity         bool   `json:"wakeOnProximity"`
	WakeWithoutUnlock       bool   `json:"wakeWithoutUnlock"`
	PauseMediaOnLock        bool   `json:"pauseMediaOnLock"`
	UseScreensaverToLock    bool   `json:"useScreensaverToLock"`
	TurnOffDisplayOnLock    bool   `json:"turnOffDisplayOnLock"`
	PassiveMode             bool   `json:"passiveMode"`
}

// DefaultConfig returns sensible defaults modeled after BLEUnlock.
func DefaultConfig() Config {
	return Config{
		Enabled:                false,
		LockRSSI:               -80,
		UnlockRSSI:             -60,
		MinRSSI:                -90,
		LockDelaySeconds:       5,
		NoSignalTimeoutSeconds: 10,
		WakeOnProximity:        true,
		PauseMediaOnLock:       true,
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
	return cfg
}
