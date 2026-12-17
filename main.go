// Tack pins one input source, whichever app is in front: a menu bar app
// written with MyGo, the Go desktop framework. It has no window, and the menu
// bar shows only its icon: the menu of that icon is the whole interface.
package main

import (
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"

	"tack/internal/battery"
	"tack/internal/ble"
	"tack/internal/capture"
	"tack/internal/display"
	"tack/internal/gesture"
	"tack/internal/keymap"
	"tack/internal/tis"
	"tack/internal/updater"
	capturemod "tack/modules/capture"
	gesturemod "tack/modules/gesture"
)

// trayPNG is the menu bar icon, the same pin as the app icon, in black and
// transparent so that macOS tints it for the menu bar.
//
//go:embed resources/tray.png
var trayPNG []byte

//go:embed mygo.json
var mygoManifest []byte

var appVersion = parseAppVersion(mygoManifest)

func parseAppVersion(data []byte) string {
	var meta struct {
		Version string `json:"version"`
	}
	if err := json.Unmarshal(data, &meta); err != nil {
		return "0.2.0"
	}
	v := strings.TrimSpace(meta.Version)
	v = strings.TrimPrefix(v, "v")
	v = strings.TrimPrefix(v, "V")
	if v == "" {
		return "0.2.0"
	}
	return v
}

// config is what the app keeps between launches.
type config struct {
	Capture capture.Config `json:"capture"`
	Locked   bool   `json:"locked"`
	LockedID string `json:"lockedID"`
	// Seen lists the input sources at the last refresh, so that a source the
	// user installs shows up without relaunching.
	Seen            string         `json:"seen,omitempty"`
	Gesture              gesture.Config `json:"gesture"`
	BLE                  ble.Config     `json:"ble"`
	Display              display.Config `json:"display"`
	Battery              battery.Config `json:"battery"`
	Keymap               keymap.Config  `json:"keymap"`
	KeepAwakeMode        string         `json:"keepAwakeMode,omitempty"`
	KeepAwakeDurationMin int            `json:"keepAwakeDurationMin,omitempty"`
	KeepAwakeActive      bool           `json:"keepAwakeActive,omitempty"`
	KeepAwakeExpiresAt   int64          `json:"keepAwakeExpiresAt,omitempty"`
	ScreenCleanShortcut  string         `json:"screenCleanShortcut,omitempty"`
	KeyboardLockShortcut string         `json:"keyboardLockShortcut,omitempty"`
	AutoCheckUpdate      *bool          `json:"autoCheckUpdate,omitempty"`
	SystemMonitorDisabled bool          `json:"systemMonitorDisabled"`
	MenuBar menuBarConfig `json:"menuBar"`
}

func (c config) autoCheckUpdateEnabled() bool {
	if c.AutoCheckUpdate == nil {
		return true
	}
	return *c.AutoCheckUpdate
}

func exportFullConfigJSON(c config) ([]byte, error) {
	c.MenuBar = c.MenuBar.migrate(c.Battery.MenuBarStyle)
	c.Capture = capture.NormalizeConfig(c.Capture)
	gesture.NormalizeConfig(&c.Gesture)
	c.Display = display.NormalizeConfig(c.Display)
	c.BLE = ble.NormalizeConfig(c.BLE)
	c.Battery = battery.NormalizeConfig(c.Battery)
	c.Keymap = keymap.NormalizeConfig(c.Keymap)
	return json.MarshalIndent(c, "", "  ")
}

func importFullConfigJSON(data []byte, fallback config) (config, error) {
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(data, &probe); err != nil {
		return config{}, err
	}
	if _, hasGesture := probe["gesture"]; hasGesture {
		next := fallback
		if _, ok := probe["capture"]; ok {
			next.Capture = capture.DefaultConfig()
		}
		// A missing layout or omitted exclusion list must not inherit stale settings.
		next.Gesture.Layout = gesture.LayoutConfig{}
		if err := json.Unmarshal(data, &next); err != nil {
			return config{}, err
		}
		gesture.NormalizeConfig(&next.Gesture)
		next.Capture = capture.NormalizeConfig(next.Capture)
		next.Display = display.NormalizeConfig(next.Display)
		next.BLE = ble.NormalizeConfig(next.BLE)
		next.Battery = battery.NormalizeConfig(next.Battery)
		if _, hasMenu := probe["menuBar"]; !hasMenu && probe["battery"] != nil {
			next.MenuBar.Items = nil
		}
		next.MenuBar = next.MenuBar.migrate(next.Battery.MenuBarStyle)
		next.Keymap = keymap.NormalizeConfig(next.Keymap)
		return next, nil
	}
	gcfg, err := gesture.ImportConfigJSON(data)
	if err != nil {
		return config{}, err
	}
	next := fallback
	next.Gesture = gcfg
	return next, nil
}

type updateState struct {
	checking   bool
	installing bool
	status     string
	release    *updater.ReleaseInfo
}

// app is the state of the app: the configuration, the input sources the
// system has, and the menu the user works with.
type app struct {
	captureSvc capturemod.Service
	captureKeys map[string]string
	mu       sync.Mutex
	cfg      config
	sources  []tis.Source
	names    map[string]string
	current  string
	login    bool
	firstRun bool
	lastErr  string

	tray *mygo.Tray
	inputWakeCh chan struct{}
	menuBarGeneration uint64
	menuBarActive menuBarRenderKey
	menuBarFrame *menuBarFrame
	settingsMenuBarSync func()
	panelShortcut string
	menu *mygo.Menu

	gestureSvc      gesturemod.Service
	gestureMu       sync.Mutex
	gesturePoints   []gesture.Point
	lastHUDLabel    string
	lastHUDDetail   string
	lastHUDMatched  bool
	tapRunning           bool
	trusted              bool
	inputTrusted         bool
	logiStatus           string
	lastFrontApp         gesturemod.AppInfo
	settingsWin          *mygo.Window
	settingsTrusted       *ui.Signal[bool]
	settingsInputTrusted  *ui.Signal[bool]
	settingsLogiStatus   *ui.Signal[string]
	settingsMouseDevices *ui.Signal[[]gesturemod.MouseDeviceInfo]
	settingsTabSig       *ui.Signal[int]
	settingsSync         func(gesture.Config)
	settingsUpdateSync   func(updateState)
	settingsInputSync     func(locked bool, lockedID, current string, sources []tis.Source)
	settingsDisplaySync   func()
	settingsBluetoothSync func()
	settingsBatterySync   func()

	batteryInfo            battery.LiveInfo
	batteryTopUp           bool
	batteryCal             battery.CalibrationState
	batteryHelperOK        bool
	batteryHelperOutdated  bool
	batteryHelperUpgrading bool
	batterySailingOK       bool
	batteryMagSafeOK       bool
	batteryDaemonStatus string
	batteryBackend      string
	batteryApplyErr     string
	batteryLastApplied  string
	batteryLastPowerUI  string
	batteryLastLEDSet   bool
	batteryLastLED      byte
	batteryCalKeepAwake    bool
	batteryWakeCh          chan struct{}
	batteryBurstSeq        uint64
	batteryOptimisticState string
	batteryOptimisticUntil time.Time

	updateMu    sync.Mutex
	updateState updateState

	dispSliderMu       sync.Mutex
	pendingBright      map[uint32]float64
	pendingVol         map[uint32]float64
	brightWorkerActive bool
	volWorkerActive    bool

	// The state the menu was last drawn from, to skip redraws that change
	// nothing: update runs on every input source change.
	drawn     string
	debug     bool
	scheduled bool // a menu refresh is pending on the main thread
}

func configPath() string {
	if p := os.Getenv("TACK_CONFIG"); p != "" {
		return p
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = os.TempDir()
	}
	return filepath.Join(dir, "Tack", "config.json")
}

func (a *app) load() {
	a.mu.Lock()
	a.cfg.Capture = capture.DefaultConfig()
	data, err := os.ReadFile(configPath())
	if err != nil {
		// The app was called IMLock at first: keep its settings.
		if dir, derr := os.UserConfigDir(); derr == nil && os.Getenv("TACK_CONFIG") == "" {
			data, err = os.ReadFile(filepath.Join(dir, "IMLock", "config.json"))
		}
	}
	if err != nil {
		a.firstRun = true
		a.cfg.MenuBar = a.cfg.MenuBar.normalized()
		gesture.NormalizeConfig(&a.cfg.Gesture)
		a.cfg.BLE = ble.NormalizeConfig(a.cfg.BLE)
		a.cfg.Display = display.NormalizeConfig(a.cfg.Display)
		a.cfg.Battery = battery.NormalizeConfig(a.cfg.Battery)
		a.cfg.Keymap = keymap.NormalizeConfig(a.cfg.Keymap)
		a.cfg.KeepAwakeMode = "both"
		a.mu.Unlock()
		return
	}
	_ = json.Unmarshal(data, &a.cfg)
	a.cfg.MenuBar = a.cfg.MenuBar.migrate(a.cfg.Battery.MenuBarStyle)
	a.cfg.Capture = capture.NormalizeConfig(a.cfg.Capture)
	prevVer := a.cfg.Gesture.ConfigVersion
	gesture.NormalizeConfig(&a.cfg.Gesture)
	a.cfg.BLE = ble.NormalizeConfig(a.cfg.BLE)
	a.cfg.Display = display.NormalizeConfig(a.cfg.Display)
	a.cfg.Battery = battery.NormalizeConfig(a.cfg.Battery)
	a.cfg.Keymap = keymap.NormalizeConfig(a.cfg.Keymap)
	if a.cfg.KeepAwakeMode == "" {
		a.cfg.KeepAwakeMode = "both"
	}
	migrated := a.cfg.Gesture.ConfigVersion != prevVer
	a.mu.Unlock()
	if migrated {
		a.save()
	}
}

func (a *app) save() {
	a.mu.Lock()
	data, _ := json.MarshalIndent(a.cfg, "", "  ")
	a.mu.Unlock()
	path := configPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return
	}
	// Write and rename: a crash while writing leaves the old file, not a
	// config that loads empty and forgets the lock.
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(data, '\n'), 0o644); err == nil {
		_ = os.Rename(tmp, path)
	}
}

type state struct {
	cfg                   config
	sources               []tis.Source
	current               string
	err                   string
	batteryInfo           battery.LiveInfo
	batteryTopUp          bool
	batteryCal            battery.CalibrationState
	batteryHelperOK       bool
	batteryHelperOutdated bool
	batterySailingOK      bool
	batteryMagSafeOK      bool
	batteryDaemonStatus   string
	batteryBackend        string
	batteryApplyErr       string
}

func (a *app) state() state {
	a.mu.Lock()
	defer a.mu.Unlock()
	return state{
		cfg:                   a.cfg,
		sources:               a.sources,
		current:               a.current,
		err:                   a.lastErr,
		batteryInfo:           a.batteryInfo,
		batteryTopUp:          a.batteryTopUp,
		batteryCal:            a.batteryCal,
		batteryHelperOK:       a.batteryHelperOK,
		batteryHelperOutdated: a.batteryHelperOutdated,
		batterySailingOK:      a.batterySailingOK,
		batteryMagSafeOK:      a.batteryMagSafeOK,
		batteryDaemonStatus:   a.batteryDaemonStatus,
		batteryBackend:        a.batteryBackend,
		batteryApplyErr:       a.batteryApplyErr,
	}
}

// refresh reads the input sources and the current one. The TIS API belongs to
// the main thread, so call it from there.
func (a *app) refresh() {
	sources, err := tis.Keyboard()
	current, cerr := tis.Current()
	if err != nil {
		a.fail("读取输入法失败：" + err.Error())
		return
	}
	names := make(map[string]string, len(sources))
	ids := make([]string, 0, len(sources))
	for _, s := range sources {
		names[s.ID] = s.Name
		ids = append(ids, s.ID)
	}
	seen := fmt.Sprint(ids)
	a.mu.Lock()
	a.sources = sources
	a.names = names
	a.current = current
	a.cfg.Seen = seen
	if cerr != nil {
		a.lastErr = "读取当前输入法失败：" + cerr.Error()
	}
	if a.cfg.LockedID == "" && current != "" {
		a.cfg.LockedID = current
	}
	stale := a.cfg.LockedID != "" && names[a.cfg.LockedID] == ""
	a.mu.Unlock()

	// The source the user locked is gone (uninstalled, or disabled in System
	// Settings): keep hunting for it would switch to an ID that no longer
	// exists, so say so instead.
	if stale {
		a.fail("锁定的输入法已不在系统中：" + tis.Name(a.cfg.LockedID))
	}
}

func (a *app) fail(msg string) {
	a.mu.Lock()
	a.lastErr = msg
	a.mu.Unlock()
}

func (a *app) name(id string) string {
	if id == "" {
		return "未选择"
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if n, ok := a.names[id]; ok {
		return n
	}
	return id
}

func (a *app) setLocked(locked bool) {
	a.mu.Lock()
	a.cfg.Locked = locked
	a.mu.Unlock()
	a.save()
	a.syncIcon()
	a.update()
	a.wakeInputLoop()
}

func (a *app) setSource(id string) {
	a.mu.Lock()
	a.cfg.LockedID = id
	a.mu.Unlock()
	a.save()
	if err := tis.Select(id); err != nil {
		a.fail(err.Error())
	} else {
		a.mu.Lock()
		a.current = id
		a.lastErr = ""
		a.mu.Unlock()
	}
	a.update()
	a.wakeInputLoop()
}

func (a *app) setLogin(open bool) {
	a.mu.Lock()
	a.login = open
	a.mu.Unlock()
	if mygo.App.IsReady() {
		if err := mygo.App.SetOpenAtLogin(open); err != nil {
			a.fail("开机启动：" + err.Error())
		}
	}
	a.update()
}

func (a *app) syncIcon() {
	mygo.RunOnMain(a.syncMenuData)
}

// buildMenu makes the menu once: its items are updated in place from then on,
// so that the menu keeps its state while it is open.
func (a *app) buildMenu() {
	st := a.state()
	sourceSubmenu := make([]*mygo.MenuItem, 0, len(st.sources))
	for _, s := range st.sources {
		id := s.ID
		sourceSubmenu = append(sourceSubmenu, &mygo.MenuItem{
			ID:    "src:" + id,
			Label: s.Name,
			Type:  mygo.MenuItemRadio,
			Click: func(*mygo.MenuItem, *mygo.Window) { a.setSource(id) },
		})
	}

	items := []*mygo.MenuItem{
		{ID: "capture_menu", Label: "截图与贴图", Submenu: a.captureMenu()},
		mygo.Separator(),
		{ID: "lock", Label: "锁定输入法", Type: mygo.MenuItemCheckbox, Click: func(item *mygo.MenuItem, _ *mygo.Window) {
			a.setLocked(item.Checked)
		}},
		{ID: "sources_menu", Label: "切换输入法", Submenu: sourceSubmenu},
		mygo.Separator(),
		{
			ID:    "gesture_enabled",
			Label: "启用右键手势",
			Type:  mygo.MenuItemCheckbox,
			Click: func(item *mygo.MenuItem, _ *mygo.Window) {
				a.setGestureEnabled(item.Checked)
			},
		},
		{
			ID:     "gesture_perm",
			Label:  "⚠ 需要辅助功能权限（点击开启）",
			Hidden: true,
			Click: func(*mygo.MenuItem, *mygo.Window) {
				if a.gestureSvc != nil {
					a.gestureSvc.PromptTrust()
					_ = a.gestureSvc.OpenAccessibilitySettings()
				}
			},
		},
		{
			ID:     "input_perm",
			Label:  "⚠ 需要输入监控权限（罗技模式键，点击开启）",
			Hidden: true,
			Click: func(*mygo.MenuItem, *mygo.Window) {
				if a.gestureSvc != nil {
					a.gestureSvc.RequestInputMonitoring()
					_ = a.gestureSvc.OpenInputMonitoringSettings()
				}
			},
		},
		mygo.Separator(),
		{
			ID:    "gesture_settings",
			Label: "设置…",
			Click: func(*mygo.MenuItem, *mygo.Window) {
				mygo.RunOnMain(a.openSettings)
			},
		},
		{
			ID:    "check_update",
			Label: "检查更新…",
			Click: func(*mygo.MenuItem, *mygo.Window) {
				mygo.RunOnMain(a.openSettingsForUpdate)
			},
		},
		{Label: "关于 Tack", Click: func(*mygo.MenuItem, *mygo.Window) {
			mygo.App.ShowAboutPanel(mygo.AboutPanelOptions{})
		}},
		{Role: mygo.RoleQuit},
	}
	a.menu = mygo.NewMenu(items)
	a.syncIcon()
	a.update()
}

// reload reads the input sources again, after the user installed one, and
// redraws the menu with them.
func (a *app) reload() {
	tis.RefreshSettingsApps()
	a.refresh()
	a.buildMenu()
}

// scheduleReload checks, off the ticker's thread, whether the input sources
// changed in the system; a menu redraw on every tick would make the icon
// flicker. It runs at most once a second.
func (a *app) scheduleReload() {
	a.mu.Lock()
	if a.scheduled {
		a.mu.Unlock()
		return
	}
	a.scheduled = true
	a.mu.Unlock()
	time.AfterFunc(time.Second, func() {
		a.mu.Lock()
		a.scheduled = false
		before := a.cfg.Seen
		a.mu.Unlock()
		mygo.RunOnMain(func() {
			sources, err := tis.Keyboard()
			if err != nil {
				return
			}
			ids := make([]string, 0, len(sources))
			for _, s := range sources {
				ids = append(ids, s.ID)
			}
			if fmt.Sprint(ids) != before {
				a.reload()
			}
		})
	})
}

// update shows the state in the menu and in the menu bar.
func (a *app) update() {
	st := a.state()
	lockedName := a.name(st.cfg.LockedID)
	currentName := a.name(st.current)

	// Every edit of the menu is a round trip to AppKit; skip the ones that
	// would set what is already set.
	a.mu.Lock()
	trusted := a.trusted
	inputTrusted := a.inputTrusted
	svc := a.gestureSvc
	a.mu.Unlock()
	a.updateMu.Lock()
	updateVer := ""
	if a.updateState.release != nil {
		updateVer = a.updateState.release.Version
	}
	a.updateMu.Unlock()
	var logiProducts []string
	if svc != nil {
		for _, m := range svc.ConnectedMice() {
			if m.IsLogitech && m.Product != "" {
				logiProducts = append(logiProducts, m.Product)
			}
		}
	}
	needInputPerm := !inputTrusted && gesture.ConfigNeedsLogiInputMonitoring(st.cfg.Gesture, logiProducts)
	key := fmt.Sprintf("%v|%s|%s|%s|%v|%v|%v|%s",
		st.cfg.Locked, st.cfg.LockedID, st.current, st.err,
		st.cfg.Gesture.Enabled, trusted, needInputPerm, updateVer)
	if key == a.drawn && a.menu != nil {
		return
	}
	a.drawn = key

	if a.tray != nil {
		if st.cfg.Locked {
			a.tray.SetToolTip("Tack 正在锁定：" + lockedName + "（当前：" + currentName + "）")
		} else {
			a.tray.SetToolTip("Tack 未锁定，当前：" + currentName)
		}
	}
	a.syncControlCenter()
	if a.menu == nil {
		return
	}
	lockLabel := "锁定输入法（当前：" + currentName + "）"
	if st.cfg.Locked {
		lockLabel = "锁定输入法：" + lockedName
	}
	if st.err != "" {
		lockLabel += "（" + st.err + "）"
	}
	if it := a.menu.ItemByID("lock"); it != nil {
		it.SetLabel(lockLabel)
		it.SetChecked(st.cfg.Locked)
	}
	for _, s := range st.sources {
		if it := a.menu.ItemByID("src:" + s.ID); it != nil {
			it.SetChecked(s.ID == st.cfg.LockedID)
		}
	}
	a.mu.Lock()
	settingsWin := a.settingsWin
	inputSync := a.settingsInputSync
	a.mu.Unlock()
	if settingsWin != nil && inputSync != nil {
		locked := st.cfg.Locked
		lockedID := st.cfg.LockedID
		curID := st.current
		srcs := append([]tis.Source(nil), st.sources...)
		settingsWin.Update(func() {
			inputSync(locked, lockedID, curID, srcs)
		})
	}
	if it := a.menu.ItemByID("gesture_enabled"); it != nil {
		it.SetChecked(st.cfg.Gesture.Enabled)
	}
	if it := a.menu.ItemByID("gesture_perm"); it != nil {
		it.SetVisible(!trusted)
	}
	if it := a.menu.ItemByID("input_perm"); it != nil {
		it.SetVisible(needInputPerm)
	}
	if it := a.menu.ItemByID("check_update"); it != nil {
		if updateVer != "" {
			it.SetLabel("发现新版本 v" + updateVer + "…")
		} else {
			it.SetLabel("检查更新…")
		}
	}
}

func (a *app) loginNow() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.login
}

func (a *app) wakeInputLoop() {
	a.mu.Lock()
	ch := a.inputWakeCh
	a.mu.Unlock()
	if ch != nil {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

// loop keeps the locked input source current: the system gives every app the
// input source it remembers, so a lock is enforced by reacting to input-source
// and app-activation notifications (plus a short settle burst and slow safety
// fallback), rather than polling at 120ms.
//
// An app that puts its own input source back right after the switch would be
// fought forever, so a select that does not hold is retried later and later.
func (a *app) loop() {
	a.mu.Lock()
	if a.inputWakeCh == nil {
		a.inputWakeCh = make(chan struct{}, 1)
	}
	ch := a.inputWakeCh
	a.mu.Unlock()

	burstDelays := []time.Duration{150 * time.Millisecond, 300 * time.Millisecond, 500 * time.Millisecond}
	burstIdx := len(burstDelays)

	timer := time.NewTimer(100 * time.Millisecond)
	defer timer.Stop()

	var (
		misses          int       // selects that came back
		awaiting        time.Time // when the last select was made
		nextTry         time.Time
		lastGesturePoll time.Time
	)

	for {
		select {
		case <-ch:
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			burstIdx = 0
		case <-timer.C:
		}

		a.mu.Lock()
		locked := a.cfg.Locked
		target := a.cfg.LockedID
		previous := a.current
		installed := a.names[target] != ""
		needGesturePoll := a.gestureSvc != nil && (a.settingsWin != nil || !a.trusted)
		a.mu.Unlock()

		if needGesturePoll && time.Since(lastGesturePoll) >= 2*time.Second {
			lastGesturePoll = time.Now()
			a.pollGestureState()
		}

		nextWait := func(d time.Duration) {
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
			log.Printf("tick current=%q locked=%v target=%q", current, locked, target)
		}
		if current != previous {
			a.mu.Lock()
			a.current = current
			a.mu.Unlock()
			mygo.RunOnMain(a.update)
		}
		a.scheduleReload()
		if current == target {
			misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
			if locked && burstIdx < len(burstDelays) {
				d := burstDelays[burstIdx]
				burstIdx++
				nextWait(d)
			} else {
				nextWait(30 * time.Second)
			}
			continue
		}
		if !locked || target == "" || !installed {
			misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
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
			d := nextTry.Sub(now)
			if d < 50*time.Millisecond {
				d = 50 * time.Millisecond
			}
			nextWait(d)
			continue
		}
		var selErr error
		mygo.RunOnMain(func() { selErr = tis.Select(target) })
		if selErr == nil {
			a.mu.Lock()
			a.current = target
			a.lastErr = ""
			a.mu.Unlock()
		}
		if selErr != nil {
			a.fail(selErr.Error())
			nextWait(2 * time.Second)
			continue
		}
		awaiting = time.Now()
		if a.debug {
			log.Printf("selected %q", target)
		}
		nextWait(150 * time.Millisecond)
	}
}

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
		DefaultInterceptButtons:      defStdBtns,
		DefaultDivertLogiCIDs:        defLogiCIDs,
		MouseProfiles:                nativeMouseProfiles,
		SwitcherHotkeyKey:            hotkeyKey,
		SwitcherHotkeyCmd:            hotkeyCmd,
		SwitcherHotkeyOpt:            hotkeyOpt,
		SwitcherHotkeyCtrl:           hotkeyCtrl,
		SwitcherHotkeyShift:          hotkeyShift,
		SwitcherShortcutMode:         cfg.SwitcherShortcutMode,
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
	if !fromSettings && win != nil && syncFn != nil {
		win.Update(func() {
			syncFn(cfg)
		})
	}
	if mygo.App.IsReady() {
		mygo.RunOnMain(a.update)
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
		if ev.BundleID != "" {
			a.mu.Lock()
			changed := a.lastFrontApp.BundleID != ev.BundleID
			a.lastFrontApp = gesturemod.AppInfo{BundleID: ev.BundleID, Name: ev.Extra}
			a.mu.Unlock()
			if changed {
				mygo.RunOnMain(a.update)
			}
		}
		a.wakeInputLoop()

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
		st := a.state()
		a.setLocked(!st.cfg.Locked)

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

func toNativeBLEConfig(cfg ble.Config) gesturemod.BLEConfig {
	return gesturemod.BLEConfig{
		Enabled:                cfg.Enabled,
		DeviceID:               cfg.DeviceID,
		DeviceName:             cfg.DeviceName,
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

func (a *app) syncControlCenterForce() {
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
	activeSourceID := st.cfg.LockedID
	if !st.cfg.Locked && st.current != "" {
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
		BatteryHealthPercent:     st.batteryInfo.HealthPercent,
		BatteryCycleCount:        st.batteryInfo.CycleCount,
		BatteryTemperatureC:      st.batteryInfo.TemperatureC,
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
		interval := 15 * time.Second
		if st.batteryTopUp || st.batteryCal.IsActive() || st.batteryInfo.IsCharging {
			interval = 5 * time.Second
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
	powerUIOK := svc != nil && svc.PowerUISupported()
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
	a.mu.Unlock()

	if svc != nil {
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
		if sig != lastApplied || act.Mode != battery.ModeNormal {
			if err := battery.ApplyViaDaemon(act.Mode, act.Limit, act.Delta, act.Inhibit); err == nil {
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
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		devs, err := keymap.ListKeyboards()
		if err != nil {
			continue
		}
		sig := keyboardListSignature(devs)
		if sig != lastSig {
			lastSig = sig
			cur := a.state().cfg.Keymap
			if cur.HasEnabledDevice() {
				if err := keymap.ApplyAll(cur); err != nil && a.debug {
					log.Println("keymap hotplug apply:", err)
				}
			}
		}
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

func (a *app) notifySettingsBluetoothSync() {
	a.mu.Lock()
	syncFn := a.settingsBluetoothSync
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

func (a *app) setAutoCheckUpdate(enabled bool) {
	a.mu.Lock()
	v := enabled
	a.cfg.AutoCheckUpdate = &v
	a.mu.Unlock()
	a.save()
}

func (a *app) syncUpdateUI() {
	a.updateMu.Lock()
	st := a.updateState
	a.updateMu.Unlock()

	a.mu.Lock()
	win := a.settingsWin
	syncFn := a.settingsUpdateSync
	a.mu.Unlock()

	if win != nil && syncFn != nil {
		win.Update(func() {
			syncFn(st)
		})
	}
	mygo.RunOnMain(a.update)
}

func (a *app) startUpdateCheck() {
	a.updateMu.Lock()
	if a.updateState.checking || a.updateState.installing {
		a.updateMu.Unlock()
		return
	}
	a.updateState.checking = true
	a.updateState.status = "正在检查更新…"
	a.updateMu.Unlock()
	a.syncUpdateUI()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()

		res, err := updater.CheckLatest(ctx, updater.DefaultRepo, appVersion)
		a.updateMu.Lock()
		a.updateState.checking = false
		if err != nil {
			a.updateState.status = "检查更新失败：" + err.Error()
		} else if res == nil || !res.Available || res.Release == nil {
			a.updateState.release = nil
			a.updateState.status = fmt.Sprintf("当前已是最新版本（v%s）", appVersion)
		} else {
			a.updateState.release = res.Release
			a.updateState.status = fmt.Sprintf("发现新版本 v%s", res.Release.Version)
		}
		a.updateMu.Unlock()
		a.syncUpdateUI()
	}()
}

func (a *app) startUpdateInstall() {
	a.updateMu.Lock()
	if a.updateState.installing || a.updateState.checking || a.updateState.release == nil {
		a.updateMu.Unlock()
		return
	}
	rel := *a.updateState.release
	a.updateState.installing = true
	a.updateState.status = "正在下载 0%…"
	a.updateMu.Unlock()
	a.syncUpdateUI()

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 180*time.Second)
		defer cancel()

		lastPct := -1
		var lastReport time.Time
		staged, tmpDir, err := updater.DownloadAndStage(ctx, &rel, func(downloaded, total int64) {
			var status string
			if total > 0 {
				if downloaded >= total {
					status = "正在校验签名并安装…"
				} else {
					pct := int(downloaded * 100 / total)
					if pct == lastPct && time.Since(lastReport) < 200*time.Millisecond {
						return
					}
					lastPct = pct
					lastReport = time.Now()
					status = fmt.Sprintf("正在下载 %d%%…", pct)
				}
			} else {
				if time.Since(lastReport) < 250*time.Millisecond && downloaded > 0 {
					return
				}
				lastReport = time.Now()
				status = "正在下载…"
			}
			a.updateMu.Lock()
			changed := a.updateState.status != status
			a.updateState.status = status
			a.updateMu.Unlock()
			if changed {
				a.syncUpdateUI()
			}
		})
		if err != nil {
			a.updateMu.Lock()
			a.updateState.installing = false
			a.updateState.status = "更新失败：" + err.Error()
			a.updateMu.Unlock()
			a.syncUpdateUI()
			return
		}

		a.updateMu.Lock()
		a.updateState.status = "正在校验签名并安装…"
		a.updateMu.Unlock()
		a.syncUpdateUI()

		if err := updater.LaunchReplaceAndRestart(staged, updater.TargetAppBundlePath(), tmpDir, os.Getpid()); err != nil {
			_ = os.RemoveAll(tmpDir)
			a.updateMu.Lock()
			a.updateState.installing = false
			a.updateState.status = "启动安装程序失败：" + err.Error()
			a.updateMu.Unlock()
			a.syncUpdateUI()
			return
		}
		mygo.App.Quit()
	}()
}

func handleCLIArgs(args []string) {
	for _, arg := range args {
		switch arg {
		case "--version":
			fmt.Println(appVersion)
			os.Exit(0)
		case "--self-update-now":
			runSelfUpdateNow()
			os.Exit(0)
		case "--smc-daemon":
			if err := battery.RunSMCDaemon(); err != nil {
				log.Fatal(err)
			}
			os.Exit(0)
		}
	}
}

func runSelfUpdateNow() {
	checkCtx, checkCancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer checkCancel()

	res, err := updater.CheckLatest(checkCtx, updater.DefaultRepo, appVersion)
	if err != nil {
		fmt.Fprintf(os.Stderr, "检查更新失败: %v\n", err)
		os.Exit(1)
	}
	if res == nil || !res.Available || res.Release == nil {
		fmt.Printf("当前已是最新版本 v%s\n", appVersion)
		return
	}

	fmt.Printf("发现新版本 v%s，开始下载 %s…\n", res.Release.Version, res.Release.AssetName)
	dlCtx, dlCancel := context.WithTimeout(context.Background(), 180*time.Second)
	defer dlCancel()

	lastPct := -1
	staged, tmpDir, err := updater.DownloadAndStage(dlCtx, res.Release, func(downloaded, total int64) {
		if total > 0 {
			pct := int(downloaded * 100 / total)
			if pct >= lastPct+10 || pct == 100 {
				lastPct = pct
				fmt.Printf("下载进度: %d%% (%d/%d bytes)\n", pct, downloaded, total)
			}
		} else if downloaded > 0 && lastPct < 0 {
			lastPct = 0
			fmt.Printf("正在下载 (%d bytes)…\n", downloaded)
		}
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "下载或校验更新失败: %v\n", err)
		os.Exit(1)
	}

	target := updater.TargetAppBundlePath()
	fmt.Printf("正在安装更新到 %s 并重启…\n", target)
	if err := updater.LaunchReplaceAndRestart(staged, target, tmpDir, os.Getpid()); err != nil {
		_ = os.RemoveAll(tmpDir)
		fmt.Fprintf(os.Stderr, "启动安装程序失败: %v\n", err)
		os.Exit(1)
	}
}

func main() {
	handleCLIArgs(os.Args[1:])

	a := &app{debug: os.Getenv("TACK_DEBUG") == "1"}
	a.load()

	mygo.App.WhenReady(func() {
		// No Dock icon, no menu bar of its own: the icon in the menu bar is
		// the whole app.
		mygo.App.SetActivationPolicy(mygo.ActivationPolicyAccessory)
		a.refresh()
		a.mu.Lock()
		a.login = mygo.App.OpenAtLogin()
		a.mu.Unlock()

		a.initGesture()
		a.initCapture()
		a.configureMenuBar()
		a.buildMenu()
		go a.loop()
		go a.batteryLoop()
		go a.keymapLoop()

		go func() {
			time.Sleep(5 * time.Second)
			if a.state().cfg.autoCheckUpdateEnabled() {
				a.startUpdateCheck()
			}
			ticker := time.NewTicker(6 * time.Hour)
			defer ticker.Stop()
			for range ticker.C {
				if a.state().cfg.autoCheckUpdateEnabled() {
					a.startUpdateCheck()
				}
			}
		}()
	})
	// The app lives in the menu bar, with no window to keep it running.
	mygo.App.OnActivate(func(bool) {
		if a.tray == nil {
			a.openSettingsTab(11, false)
		}
	})
	mygo.App.OnWindowAllClosed(func() {})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
