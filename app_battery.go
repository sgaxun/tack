package main

import (
	"fmt"
	"log"
	"os/exec"
	"sync"
	"time"

	"tack/internal/battery"
)

var (
	powerUICacheMu  sync.Mutex
	powerUICacheSet bool
	powerUICacheVal bool

	batteryApplyMu     sync.Mutex
	batteryLastApplyAt time.Time
)

func (a *app) notifySettingsBatterySync() {
	a.mu.Lock()
	fn := a.settingsBatterySync
	a.mu.Unlock()
	if fn != nil {
		fn()
	}
}

func (a *app) wakeBatteryLoop() {
	a.mu.Lock()
	ch := a.batteryWakeCh
	a.mu.Unlock()
	if ch != nil {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

func (a *app) scheduleBatteryBurstRefresh() {
	a.mu.Lock()
	a.batteryBurstSeq++
	seq := a.batteryBurstSeq
	a.mu.Unlock()
	go func() {
		for i := 0; i < 15; i++ {
			time.Sleep(1 * time.Second)
			a.mu.Lock()
			cur := a.batteryBurstSeq
			a.mu.Unlock()
			if cur != seq {
				return
			}
			a.wakeBatteryLoop()
		}
	}()
}

func (a *app) batteryLoop() {
	a.mu.Lock()
	if a.batteryWakeCh == nil {
		a.batteryWakeCh = make(chan struct{}, 1)
	}
	ch := a.batteryWakeCh
	a.mu.Unlock()

	a.batteryTick()
	for {
		st := a.state()
		interval := 30 * time.Second
		if st.batteryTopUp || st.batteryCal.IsActive() || st.batteryInfo.IsCharging {
			interval = 10 * time.Second
		}
		timer := time.NewTimer(interval)
		select {
		case <-timer.C:
		case <-ch:
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
		}
		a.batteryTick()
	}
}

func (a *app) batteryTick() {
	info, err := battery.ReadLiveInfo()
	if err != nil && a.debug {
		log.Println("battery read:", err)
	}

	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()

	daemonSt, pingErr := battery.PingDaemon()
	outdated := (pingErr == nil && daemonSt.IsOutdated())
	helperOK := (pingErr == nil && daemonSt.OK && !outdated)
	sailingOK := helperOK && daemonSt.SailingSupported()
	magSafeOK := helperOK && daemonSt.MagSafeLEDSupported

	var powerUIOK bool
	if svc != nil {
		powerUICacheMu.Lock()
		if !powerUICacheSet {
			powerUICacheVal = svc.PowerUISupported()
			powerUICacheSet = true
		}
		powerUIOK = powerUICacheVal
		powerUICacheMu.Unlock()
	}
	backend := ""
	if powerUIOK {
		backend = "PowerUI"
	}
	if helperOK {
		if daemonSt.LimitBackend != "" {
			if backend != "" {
				backend += " + "
			}
			backend += daemonSt.LimitBackend
		}
		if daemonSt.DischargeBackend != "" {
			if backend != "" {
				backend += " + "
			}
			backend += daemonSt.DischargeBackend
		}
	}

	a.mu.Lock()
	cfg := a.cfg.Battery
	topUp := a.batteryTopUp
	cal := a.batteryCal
	lastApplied := a.batteryLastApplied
	lastPowerUI := a.batteryLastPowerUI
	lastLEDSet := a.batteryLastLEDSet
	lastLED := a.batteryLastLED
	prevCalKeepAwake := a.batteryCalKeepAwake
	if err == nil {
		a.batteryInfo = info
	} else {
		info = a.batteryInfo
	}
	a.batteryHelperOK = helperOK
	a.batterySailingOK = sailingOK
	a.batteryMagSafeOK = magSafeOK
	if helperOK {
		a.batteryHelperOutdated = false
	}
	var startUpgrade bool
	if outdated {
		a.batteryHelperOutdated = true
		a.batteryLastApplied = ""
		a.batteryLastLEDSet = false
		if !a.batteryHelperUpgrading {
			a.batteryHelperUpgrading = true
			startUpgrade = true
		}
	}
	if !magSafeOK {
		a.batteryLastLEDSet = false
	}
	a.batteryBackend = backend
	if a.batteryOptimisticState != "" {
		expired := time.Now().After(a.batteryOptimisticUntil)
		matched := !info.PluggedIn() ||
			(a.batteryOptimisticState == "charging" && info.IsCharging) ||
			(a.batteryOptimisticState == "paused" && !info.IsCharging && info.BatteryWatts >= -0.5) ||
			(a.batteryOptimisticState == "discharging" && info.BatteryWatts < -0.5)
		if expired || matched {
			a.batteryOptimisticState = ""
		}
	}
	prevDaemonStatus := a.batteryDaemonStatus
	a.mu.Unlock()

	if svc != nil && (!helperOK || prevDaemonStatus == "" || lastApplied == "") {
		ds := svc.BatteryDaemonStatus()
		a.mu.Lock()
		a.batteryDaemonStatus = ds
		a.mu.Unlock()
	}
	if startUpgrade {
		go a.upgradeOutdatedBatteryDaemon(daemonSt.ProtocolVersion)
	}

	act, nextCal := battery.DecideAction(cfg, info, topUp, cal, time.Now().Unix())

	var saveNeeded bool
	a.mu.Lock()
	if act.TopUpDone {
		a.batteryTopUp = false
	}
	a.batteryCal = nextCal
	if act.CalibrationCompleted {
		a.cfg.Battery.LastCalibratedAt = time.Now().Unix()
		saveNeeded = true
	}
	a.mu.Unlock()
	if saveNeeded {
		a.save()
	}

	var applyErrStr string
	applyDaemon := func() {
		if !helperOK {
			return
		}
		sig := fmt.Sprintf("%s:%d:%d:%v", act.Mode, act.Limit, act.Delta, act.Inhibit)
		batteryApplyMu.Lock()
		lastApplyAt := batteryLastApplyAt
		batteryApplyMu.Unlock()
		if sig != lastApplied || time.Since(lastApplyAt) >= 5*time.Minute {
			if err := battery.ApplyViaDaemon(act.Mode, act.Limit, act.Delta, act.Inhibit); err == nil {
				now := time.Now()
				batteryApplyMu.Lock()
				batteryLastApplyAt = now
				batteryApplyMu.Unlock()
				a.mu.Lock()
				a.batteryLastApplied = sig
				a.mu.Unlock()
			} else {
				if applyErrStr == "" {
					applyErrStr = err.Error()
				}
				if a.debug {
					log.Println("battery apply:", err)
				}
			}
		}
	}

	if act.Mode != battery.ModeForceDischarge {
		applyDaemon()
	}

	if powerUIOK && (cfg.Enabled || topUp || cal.IsActive() || lastPowerUI != "") {
		var pOp string
		var pErr error
		if topUp && cfg.Enabled && cfg.ChargeLimit < 100 && !cal.IsActive() {
			pOp = "limit:100"
		} else if act.Mode == battery.ModeNormal {
			pOp = "limit:100"
		} else {
			pOp = fmt.Sprintf("limit:%d", act.Limit)
		}
		if pOp != lastPowerUI {
			if pOp == "limit:100" {
				pErr = svc.PowerUISetChargeLimit(100)
			} else {
				pErr = svc.PowerUISetChargeLimit(act.Limit)
			}
			if pErr == nil {
				a.mu.Lock()
				a.batteryLastPowerUI = pOp
				a.mu.Unlock()
				a.scheduleBatteryBurstRefresh()
			} else {
				applyErrStr = pErr.Error()
				if a.debug {
					log.Println("battery PowerUI:", pErr)
				}
			}
		}
	}

	if act.Mode == battery.ModeForceDischarge {
		applyDaemon()
	}
	if magSafeOK {
		trayState := battery.ResolveTrayState(cfg, info, topUp, cal, "")
		ledCode := battery.ResolveMagSafeLEDCode(cfg, info, trayState)
		if !lastLEDSet || ledCode != lastLED || ledCode != battery.MagSafeCodeSystem {
			if err := battery.SetMagSafeLEDViaDaemon(ledCode); err == nil {
				a.mu.Lock()
				a.batteryLastLED = ledCode
				a.batteryLastLEDSet = true
				a.mu.Unlock()
			} else {
				if a.debug {
					log.Println("battery magsafe led:", err)
				}
				if applyErrStr == "" && cfg.MagSafeLED != "" && cfg.MagSafeLED != battery.MagSafeLEDSystem {
					applyErrStr = err.Error()
				}
			}
		}
	}
	a.mu.Lock()
	a.batteryApplyErr = applyErrStr
	a.mu.Unlock()

	if svc != nil && act.KeepAwake != prevCalKeepAwake {
		if act.KeepAwake {
			_ = svc.SetKeepAwake(true, "system", 0)
		} else if !a.state().cfg.KeepAwakeActive {
			_ = svc.SetKeepAwake(false, "both", 0)
		} else {
			a.restoreKeepAwake(svc)
		}
		a.mu.Lock()
		a.batteryCalKeepAwake = act.KeepAwake
		a.mu.Unlock()
	}

	a.syncIcon()
	a.syncControlCenter()
	a.notifySettingsBatterySync()

	if info.Present && !cal.IsActive() {
		now := time.Now()
		if battery.NeedsCalibrationReminder(cfg, now.Unix()) {
			today := now.Format("2006-01-02")
			a.mu.Lock()
			alreadyNotified := a.batteryLastCalRemindDay == today
			if !alreadyNotified {
				a.batteryLastCalRemindDay = today
			}
			a.mu.Unlock()
			if !alreadyNotified {
				days := battery.DaysSinceCalibration(cfg, now.Unix())
				msg := fmt.Sprintf("距离上次电池校准已过去 %d 天，建议在插电空闲时进行一次电池校准。", days)
				go func() {
					script := fmt.Sprintf(`display notification %q with title "Tack 电池校准提醒"`, msg)
					_ = exec.Command("osascript", "-e", script).Run()
				}()
			}
		}
	}
}

func (a *app) setBatteryOptimisticLocked(state string) {
	if state == "" || !a.batteryInfo.PluggedIn() {
		a.batteryOptimisticState = ""
		return
	}
	a.batteryOptimisticState = state
	a.batteryOptimisticUntil = time.Now().Add(25 * time.Second)
}

func (a *app) setBatteryConfig(cfg battery.Config) {
	cfg = battery.NormalizeConfig(cfg)
	a.mu.Lock()
	a.cfg.Battery = cfg
	a.batteryLastApplied = ""
	a.batteryLastPowerUI = ""
	a.batteryLastLEDSet = false
	if !cfg.Enabled || cfg.ChargeLimit >= 100 {
		if a.batteryInfo.Percent < 100 {
			a.setBatteryOptimisticLocked("charging")
		}
	} else if cfg.AutoDischarge && a.batteryInfo.Percent > cfg.ChargeLimit {
		a.setBatteryOptimisticLocked("discharging")
	} else if a.batteryInfo.Percent >= cfg.ChargeLimit {
		a.setBatteryOptimisticLocked("paused")
	}
	a.mu.Unlock()
	a.save()
	a.syncIcon()
	a.syncControlCenter()
	a.notifySettingsBatterySync()
	a.wakeBatteryLoop()
	a.scheduleBatteryBurstRefresh()
}

func (a *app) toggleBatteryTopUp() {
	a.mu.Lock()
	a.batteryTopUp = !a.batteryTopUp
	a.batteryLastApplied = ""
	a.batteryLastPowerUI = ""
	a.batteryLastLEDSet = false
	if a.batteryTopUp {
		a.setBatteryOptimisticLocked("charging")
	} else if a.cfg.Battery.Enabled {
		if a.cfg.Battery.AutoDischarge && a.batteryInfo.Percent > a.cfg.Battery.ChargeLimit {
			a.setBatteryOptimisticLocked("discharging")
		} else if a.batteryInfo.Percent >= a.cfg.Battery.ChargeLimit {
			a.setBatteryOptimisticLocked("paused")
		}
	}
	a.mu.Unlock()
	a.syncIcon()
	a.syncControlCenter()
	a.notifySettingsBatterySync()
	a.wakeBatteryLoop()
	a.scheduleBatteryBurstRefresh()
}

func (a *app) startBatteryCalibration() {
	a.mu.Lock()
	a.batteryTopUp = false
	a.batteryCal = battery.CalibrationState{
		Phase:     battery.CalChargeFull1,
		StartedAt: time.Now().Unix(),
	}
	a.batteryLastApplied = ""
	a.batteryLastPowerUI = ""
	a.batteryLastLEDSet = false
	if a.batteryInfo.Percent < 100 {
		a.setBatteryOptimisticLocked("charging")
	} else {
		a.setBatteryOptimisticLocked("discharging")
	}
	a.mu.Unlock()
	a.syncIcon()
	a.syncControlCenter()
	a.notifySettingsBatterySync()
	a.wakeBatteryLoop()
	a.scheduleBatteryBurstRefresh()
}

func (a *app) stopBatteryCalibration() {
	a.mu.Lock()
	a.batteryCal = battery.CalibrationState{Phase: battery.CalIdle}
	a.batteryLastApplied = ""
	a.batteryLastPowerUI = ""
	a.batteryLastLEDSet = false
	if a.cfg.Battery.Enabled && a.batteryInfo.Percent >= a.cfg.Battery.ChargeLimit {
		a.setBatteryOptimisticLocked("paused")
	}
	a.mu.Unlock()
	a.syncIcon()
	a.syncControlCenter()
	a.notifySettingsBatterySync()
	a.wakeBatteryLoop()
	a.scheduleBatteryBurstRefresh()
}

func (a *app) upgradeOutdatedBatteryDaemon(oldProto int) {
	defer func() {
		a.mu.Lock()
		a.batteryHelperUpgrading = false
		a.mu.Unlock()
	}()

	if oldProto >= 2 {
		if err := battery.RestartDaemon(); err == nil {
			for i := 0; i < 15; i++ {
				if st, err := battery.PingDaemon(); err == nil && st.OK && !st.IsOutdated() {
					a.mu.Lock()
					a.batteryHelperOutdated = false
					a.batteryLastApplied = ""
					a.batteryLastLEDSet = false
					a.mu.Unlock()
					a.notifySettingsBatterySync()
					a.wakeBatteryLoop()
					return
				}
				time.Sleep(200 * time.Millisecond)
			}
		}
	}

	_ = battery.ResetViaDaemon()
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc != nil {
		_ = svc.UnregisterBatteryDaemon()
	}
	for i := 0; i < 10; i++ {
		if !battery.DaemonAvailable() {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}

	a.mu.Lock()
	a.batteryHelperOutdated = true
	a.batteryHelperOK = false
	a.batterySailingOK = false
	a.batteryMagSafeOK = false
	a.batteryDaemonStatus = "not_registered"
	a.batteryBackend = ""
	a.batteryLastApplied = ""
	a.batteryLastLEDSet = false
	a.mu.Unlock()
	a.notifySettingsBatterySync()
	a.wakeBatteryLoop()
}

func (a *app) installBatteryDaemon() (string, error) {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return "", fmt.Errorf("gesture service unavailable")
	}
	status, err := svc.RegisterBatteryDaemon()
	if err != nil {
		return status, err
	}
	outdated := false
	if status == "enabled" {
		for i := 0; i < 15; i++ {
			if st, perr := battery.PingDaemon(); perr == nil && st.OK {
				outdated = st.IsOutdated()
				break
			}
			time.Sleep(200 * time.Millisecond)
		}
	}
	a.mu.Lock()
	a.batteryDaemonStatus = status
	if status == "enabled" && !outdated {
		a.batteryHelperOutdated = false
	}
	a.batteryLastApplied = ""
	a.batteryLastLEDSet = false
	a.mu.Unlock()
	a.wakeBatteryLoop()
	return status, nil
}

func (a *app) uninstallBatteryDaemon() error {
	_ = battery.ResetViaDaemon()
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return fmt.Errorf("gesture service unavailable")
	}
	if err := svc.UnregisterBatteryDaemon(); err != nil {
		return err
	}
	a.mu.Lock()
	a.batteryLastApplied = ""
	a.batteryLastLEDSet = false
	a.batteryHelperOK = false
	a.batteryHelperOutdated = false
	a.batterySailingOK = false
	a.batteryMagSafeOK = false
	a.batteryDaemonStatus = "not_registered"
	a.batteryBackend = ""
	a.mu.Unlock()
	a.wakeBatteryLoop()
	return nil
}

func (a *app) openLoginItemsSettings() {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc != nil {
		_ = svc.OpenLoginItemsSettings()
	}
}

func (a *app) refreshBatteryNow() {
	a.wakeBatteryLoop()
}

