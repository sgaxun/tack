// Package battery provides macOS AppleSmartBattery telemetry, AppleSMC
// charge-limit / force-discharge control via a privileged LaunchDaemon,
// 4-step battery calibration, and menu bar battery icon rendering.
package battery

// MenuBarStyle controls how Tack renders its menu bar status item.
const (
	MenuBarIcon           = "icon"
	MenuBarBatteryPercent = "battery_percent"
	MenuBarIconPercent    = "icon_percent"
)

// CalibrationPhase identifies the current step of the 4-step battery calibration.
const (
	CalIdle           = "idle"
	CalChargeFull1    = "charge_full_1"
	CalDischargeLow   = "discharge_low"
	CalChargeFull2    = "charge_full_2"
	CalHoldFull       = "hold_full"
	CalDischargeLimit = "discharge_limit"
)

// ControlMode is the SMC charging control state applied by the daemon.
const (
	ModeNormal         = "normal"
	ModeLimit          = "limit"
	ModeInhibit        = "inhibit"
	ModeForceDischarge = "force_discharge"
)

// MagSafeLED mode values for Config.MagSafeLED.
const (
	MagSafeLEDSystem = "system"
	MagSafeLEDAuto   = "auto"
	MagSafeLEDGreen  = "green"
	MagSafeLEDAmber  = "amber"
	MagSafeLEDOff    = "off"
)

// AppleSMC ACLC raw byte codes for MagSafe LED state.
const (
	MagSafeCodeSystem    byte = 0x00
	MagSafeCodeOff       byte = 0x01
	MagSafeCodeGreen     byte = 0x03
	MagSafeCodeAmber     byte = 0x04
	MagSafeCodeBlinkSlow byte = 0x06
	MagSafeCodeBlinkFast byte = 0x07
)

// Config holds user-configurable battery charge limiting and calibration settings.
type Config struct {
	Enabled          bool   `json:"enabled"`
	ChargeLimit      int    `json:"chargeLimit"`
	SailingEnabled   bool   `json:"sailingEnabled"`
	SailingDelta     int    `json:"sailingDelta"`
	AutoDischarge    bool   `json:"autoDischarge"`
	CalibrationMin        int    `json:"calibrationMin"`
	CalibrationRemindDays int    `json:"calibrationRemindDays,omitempty"`
	LastCalibratedAt      int64  `json:"lastCalibratedAt,omitempty"`
	MenuBarStyle     string `json:"menuBarStyle,omitempty"`
	MagSafeLED       string `json:"magSafeLED,omitempty"`
}

// DefaultConfig returns the recommended defaults (80% limit, 5% sailing, auto-discharge on).
func DefaultConfig() Config {
	return Config{
		Enabled:        false,
		ChargeLimit:    80,
		SailingEnabled: true,
		SailingDelta:   5,
		AutoDischarge:  true,
		CalibrationMin: 15,
		MenuBarStyle:   MenuBarIcon,
		MagSafeLED:     MagSafeLEDSystem,
	}
}

// NormalizeConfig clamps all fields of cfg to safe valid ranges.
func NormalizeConfig(cfg Config) Config {
	if cfg.ChargeLimit == 0 {
		cfg.ChargeLimit = 80
	}
	if cfg.ChargeLimit < 50 {
		cfg.ChargeLimit = 50
	}
	if cfg.ChargeLimit > 100 {
		cfg.ChargeLimit = 100
	}
	if cfg.SailingDelta <= 0 {
		cfg.SailingDelta = 5
	}
	if cfg.SailingDelta < 1 {
		cfg.SailingDelta = 1
	}
	if cfg.SailingDelta > 20 {
		cfg.SailingDelta = 20
	}
	if cfg.CalibrationMin <= 0 {
		cfg.CalibrationMin = 15
	}
	if cfg.CalibrationMin < 10 {
		cfg.CalibrationMin = 10
	}
	if cfg.CalibrationMin > 25 {
		cfg.CalibrationMin = 25
	}
	switch cfg.MenuBarStyle {
	case MenuBarIcon, MenuBarBatteryPercent, MenuBarIconPercent:
	default:
		cfg.MenuBarStyle = MenuBarIcon
	}
	switch cfg.MagSafeLED {
	case MagSafeLEDSystem, MagSafeLEDAuto, MagSafeLEDGreen, MagSafeLEDAmber, MagSafeLEDOff:
	default:
		cfg.MagSafeLED = MagSafeLEDSystem
	}
	switch cfg.CalibrationRemindDays {
	case 0, 14, 30, 60:
	default:
		if cfg.CalibrationRemindDays < 14 {
			cfg.CalibrationRemindDays = 0
		} else if cfg.CalibrationRemindDays < 30 {
			cfg.CalibrationRemindDays = 14
		} else if cfg.CalibrationRemindDays < 60 {
			cfg.CalibrationRemindDays = 30
		} else {
			cfg.CalibrationRemindDays = 60
		}
	}
	return cfg
}

// LiveInfo holds real-time battery and power adapter telemetry from IOKit / SMC.
type LiveInfo struct {
	Present           bool
	Percent           int
	IsCharging        bool
	ExternalConnected bool
	FullyCharged      bool
	CycleCount        int
	DesignCapacity    int
	MaxCapacity       int
	HealthPercent     int
	VoltageMV         int
	AmperageMA        int
	BatteryWatts      float64
	SystemWatts       float64
	AdapterWatts      int
	AdapterName       string
	TemperatureC      float64
	NotChargingReason int
}

// PluggedIn reports whether an external charger is physically attached,
// accounting for macOS reporting ExternalConnected=false while CHIE=0x08
// force-discharge is active.
func (i LiveInfo) PluggedIn() bool {
	return i.ExternalConnected || i.AdapterWatts > 0
}

// CalibrationState tracks the progress of an active 4-step calibration run.
type CalibrationState struct {
	Phase         string
	StartedAt     int64
	HoldStartedAt int64
}

// IsActive returns true when calibration is in progress.
func (s CalibrationState) IsActive() bool {
	return s.Phase != "" && s.Phase != CalIdle
}

// CalibrationPhaseLabel returns a localized label for the given calibration phase.
func CalibrationPhaseLabel(phase string) string {
	switch phase {
	case CalChargeFull1:
		return "第 1/4 步：充至 100%"
	case CalDischargeLow:
		return "第 2/4 步：放电至低电量"
	case CalChargeFull2:
		return "第 3/4 步：再次充至 100%"
	case CalHoldFull:
		return "第 3/4 步：满电静置校准中"
	case CalDischargeLimit:
		return "第 4/4 步：放回充电上限"
	default:
		return "未在运行"
	}
}

// Action is the output of DecideAction for the current polling tick.
type Action struct {
	Mode                 string
	Limit                int
	Delta                int
	Inhibit              bool
	KeepAwake            bool
	TopUpDone            bool
	CalibrationCompleted bool
}

const calibrationHoldSeconds = 1800 // 30 minutes at 100%

// DecideAction computes the target SMC control mode and next calibration state.
func DecideAction(cfg Config, info LiveInfo, topUp bool, cal CalibrationState, now int64) (Action, CalibrationState) {
	cfg = NormalizeConfig(cfg)
	nextCal := cal
	if nextCal.Phase == "" {
		nextCal.Phase = CalIdle
	}

	// 1. Calibration state machine takes highest priority.
	if nextCal.IsActive() {
		switch nextCal.Phase {
		case CalChargeFull1:
			if info.Percent >= 100 && (!info.IsCharging || info.FullyCharged) {
				nextCal.Phase = CalDischargeLow
				return Action{
					Mode:      ModeForceDischarge,
					Limit:     100,
					KeepAwake: true,
				}, nextCal
			}
			return Action{
				Mode:      ModeNormal,
				Limit:     100,
				KeepAwake: true,
			}, nextCal

		case CalDischargeLow:
			if info.Percent <= cfg.CalibrationMin {
				nextCal.Phase = CalChargeFull2
				return Action{
					Mode:      ModeNormal,
					Limit:     100,
					KeepAwake: true,
				}, nextCal
			}
			return Action{
				Mode:      ModeForceDischarge,
				Limit:     100,
				KeepAwake: true,
			}, nextCal

		case CalChargeFull2:
			if info.Percent >= 100 && (!info.IsCharging || info.FullyCharged) {
				nextCal.Phase = CalHoldFull
				nextCal.HoldStartedAt = now
				return Action{
					Mode:      ModeNormal,
					Limit:     100,
					KeepAwake: true,
				}, nextCal
			}
			return Action{
				Mode:      ModeNormal,
				Limit:     100,
				KeepAwake: true,
			}, nextCal

		case CalHoldFull:
			if nextCal.HoldStartedAt <= 0 {
				nextCal.HoldStartedAt = now
			}
			if now-nextCal.HoldStartedAt >= calibrationHoldSeconds {
				if cfg.Enabled && cfg.ChargeLimit < 100 {
					nextCal.Phase = CalDischargeLimit
					return Action{
						Mode:      ModeForceDischarge,
						Limit:     cfg.ChargeLimit,
						KeepAwake: true,
					}, nextCal
				}
				nextCal = CalibrationState{Phase: CalIdle}
				return Action{
					Mode:                 ModeNormal,
					Limit:                100,
					CalibrationCompleted: true,
				}, nextCal
			}
			return Action{
				Mode:      ModeNormal,
				Limit:     100,
				KeepAwake: true,
			}, nextCal

		case CalDischargeLimit:
			if info.Percent <= cfg.ChargeLimit {
				nextCal = CalibrationState{Phase: CalIdle}
				return Action{
					Mode:                 ModeLimit,
					Limit:                cfg.ChargeLimit,
					Delta:                sailingDelta(cfg),
					Inhibit:              info.Percent >= cfg.ChargeLimit,
					CalibrationCompleted: true,
				}, nextCal
			}
			return Action{
				Mode:      ModeForceDischarge,
				Limit:     cfg.ChargeLimit,
				KeepAwake: true,
			}, nextCal
		}
	}

	// 2. Temporary Top-Up to 100%.
	if topUp {
		if !info.PluggedIn() || (info.Percent >= 100 && (!info.IsCharging || info.FullyCharged)) {
			return Action{
				Mode:      ModeNormal,
				Limit:     100,
				TopUpDone: true,
			}, nextCal
		}
		return Action{
			Mode:  ModeNormal,
			Limit: 100,
		}, nextCal
	}

	// 3. Normal charge limit mode.
	if cfg.Enabled && cfg.ChargeLimit < 100 {
		if cfg.AutoDischarge && info.PluggedIn() && info.Percent > cfg.ChargeLimit {
			return Action{
				Mode:  ModeForceDischarge,
				Limit: cfg.ChargeLimit,
				Delta: sailingDelta(cfg),
			}, nextCal
		}
		delta := sailingDelta(cfg)
		inhibit := info.Percent >= cfg.ChargeLimit
		if cfg.SailingEnabled && info.Percent > cfg.ChargeLimit-delta && !info.IsCharging {
			inhibit = true
		}
		return Action{
			Mode:    ModeLimit,
			Limit:   cfg.ChargeLimit,
			Delta:   delta,
			Inhibit: inhibit,
		}, nextCal
	}

	// 4. Disabled / 100%.
	return Action{
		Mode:  ModeNormal,
		Limit: 100,
	}, nextCal
}

func sailingDelta(cfg Config) int {
	if !cfg.SailingEnabled {
		return 0
	}
	switch cfg.CalibrationRemindDays {
	case 0, 14, 30, 60:
	default:
		if cfg.CalibrationRemindDays < 14 {
			cfg.CalibrationRemindDays = 0
		} else if cfg.CalibrationRemindDays < 30 {
			cfg.CalibrationRemindDays = 14
		} else if cfg.CalibrationRemindDays < 60 {
			cfg.CalibrationRemindDays = 30
		} else {
			cfg.CalibrationRemindDays = 60
		}
	}
	return cfg.SailingDelta
}

// ResolveTrayState determines the menu bar battery icon state ("charging",
// "discharging", "paused", or "normal") as a single source of truth shared by
// the menu bar icon and Control Center.
func ResolveTrayState(cfg Config, info LiveInfo, topUp bool, cal CalibrationState, optState string) string {
	cfg = NormalizeConfig(cfg)
	if !info.PluggedIn() {
		return "normal"
	}
	if cal.IsActive() {
		switch cal.Phase {
		case CalChargeFull1, CalChargeFull2:
			if info.Percent < 100 || info.IsCharging {
				return "charging"
			}
			return "paused"
		case CalDischargeLow, CalDischargeLimit:
			return "discharging"
		case CalHoldFull:
			return "paused"
		}
	}
	if topUp {
		if info.Percent < 100 || info.IsCharging {
			return "charging"
		}
		return "paused"
	}
	if optState != "" {
		return optState
	}
	if cfg.Enabled && cfg.ChargeLimit < 100 {
		if cfg.AutoDischarge && info.Percent > cfg.ChargeLimit {
			return "discharging"
		}
		if !info.IsCharging && info.Percent >= cfg.ChargeLimit {
			return "paused"
		}
	}
	if info.IsCharging {
		return "charging"
	}
	return "normal"
}

// ResolveMagSafeLEDCode returns the target AppleSMC ACLC byte for the given
// battery config, live info, and resolved tray state ("charging", "paused",
// "discharging", "normal").
func ResolveMagSafeLEDCode(cfg Config, info LiveInfo, trayState string) byte {
	cfg = NormalizeConfig(cfg)
	if !info.PluggedIn() {
		return MagSafeCodeSystem
	}
	switch cfg.MagSafeLED {
	case MagSafeLEDOff:
		return MagSafeCodeOff
	case MagSafeLEDGreen:
		return MagSafeCodeGreen
	case MagSafeLEDAmber:
		return MagSafeCodeAmber
	case MagSafeLEDAuto:
		switch trayState {
		case "paused":
			return MagSafeCodeGreen
		case "charging":
			return MagSafeCodeAmber
		case "discharging":
			return MagSafeCodeBlinkSlow
		default:
			return MagSafeCodeSystem
		}
	default:
		return MagSafeCodeSystem
	}
}

// DaysSinceCalibration returns whole days elapsed since LastCalibratedAt, or -1 if never calibrated.
func DaysSinceCalibration(cfg Config, now int64) int {
	if cfg.LastCalibratedAt <= 0 || now <= cfg.LastCalibratedAt {
		if cfg.LastCalibratedAt <= 0 {
			return -1
		}
		return 0
	}
	return int((now - cfg.LastCalibratedAt) / 86400)
}

// NeedsCalibrationReminder reports whether a periodic battery calibration reminder is due.
func NeedsCalibrationReminder(cfg Config, now int64) bool {
	cfg = NormalizeConfig(cfg)
	if !cfg.Enabled || cfg.CalibrationRemindDays <= 0 || cfg.LastCalibratedAt <= 0 {
		return false
	}
	return now-cfg.LastCalibratedAt >= int64(cfg.CalibrationRemindDays)*86400
}
