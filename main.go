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
	"strings"
	"sync"
	"testing"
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
	"tack/internal/translate"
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
	Capture  capture.Config `json:"capture"`
	Locked   bool           `json:"locked"`
	LockedID string         `json:"lockedID"`
	Input    tis.Config     `json:"input,omitempty"`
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
	SystemMonitorDisabled bool                `json:"systemMonitorDisabled"`
	MenuBar               menuBarConfig       `json:"menuBar"`
	ControlCenter         controlCenterConfig `json:"controlCenter,omitempty"`

	TranslateSelectionShortcut  string                    `json:"translateSelectionShortcut,omitempty"`
	TranslateScreenshotShortcut string                    `json:"translateScreenshotShortcut,omitempty"`
	TranslateInputShortcut      string                    `json:"translateInputShortcut,omitempty"`
	TranslateDefaultTarget      string                    `json:"translateDefaultTarget,omitempty"`
	TranslateSecondaryTarget    string                    `json:"translateSecondaryTarget,omitempty"`
	TranslateServices           []translate.ServiceConfig `json:"translateServices,omitempty"`
	TranslateTTS                translate.TTSConfig       `json:"translateTTS,omitempty"`
	TranslatePrefs              translate.TranslatePrefs  `json:"translatePrefs,omitempty"`
}

func (c *config) normalizeTranslate() {
	if strings.TrimSpace(c.TranslateDefaultTarget) == "" {
		c.TranslateDefaultTarget = "zh-Hans"
	}
	if strings.TrimSpace(c.TranslateSecondaryTarget) == "" {
		c.TranslateSecondaryTarget = "en"
	}
	if len(c.TranslateServices) == 0 {
		c.TranslateServices = translate.DefaultServices()
	}
	c.TranslateTTS = translate.NormalizeTTSConfig(c.TranslateTTS)
	c.TranslatePrefs = translate.NormalizeTranslatePrefs(c.TranslatePrefs)
}

func (c config) autoCheckUpdateEnabled() bool {
	if c.AutoCheckUpdate == nil {
		return true
	}
	return *c.AutoCheckUpdate
}

func exportFullConfigJSON(c config) ([]byte, error) {
	c.normalizeInput()
	c.MenuBar = c.MenuBar.migrate(c.Battery.MenuBarStyle)
	c.ControlCenter = c.ControlCenter.normalized()
	c.Capture = capture.NormalizeConfig(c.Capture)
	gesture.NormalizeConfig(&c.Gesture)
	c.Display = display.NormalizeConfig(c.Display)
	c.BLE = ble.NormalizeConfig(c.BLE)
	c.Battery = battery.NormalizeConfig(c.Battery)
	c.Keymap = keymap.NormalizeConfig(c.Keymap)
	c.normalizeTranslate()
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
		if _, hasInput := probe["input"]; hasInput {
			next.Input = tis.Config{}
		} else if _, hasLocked := probe["locked"]; hasLocked {
			next.Input = tis.Config{}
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
		next.ControlCenter = next.ControlCenter.normalized()
		next.Keymap = keymap.NormalizeConfig(next.Keymap)
		next.normalizeInput()
		next.normalizeTranslate()
		return next, nil
	}
	gcfg, err := gesture.ImportConfigJSON(data)
	if err != nil {
		return config{}, err
	}
	next := fallback
	next.Gesture = gcfg
	next.normalizeInput()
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
	captureSvc  capturemod.Service
	captureKeys map[string]string
	layoutKeys  map[string]string

	translateMgr                *translate.Manager
	translateMu                 sync.Mutex
	translateCancel             context.CancelFunc
	translateSessionID          string
	lastTranslateText           string
	lastTranslateSource         string
	lastTranslateTarget         string
	lastTranslateSections       []capturemod.TranslateSection
	lastTranslateHistoryID      string
	lastTranslateStarred        bool
	lastTranslateDetectedLang   string
	lastTranslateResolvedTarget string

	ttsMu     sync.Mutex
	ttsCancel context.CancelFunc
	mu       sync.Mutex
	cfg      config
	sources  []tis.Source
	names    map[string]string
	current  string
	login    bool
	firstRun bool
	lastErr  string

	tray        *mygo.Tray
	inputWakeCh chan struct{}
	inputState  inputRuntimeState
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
	settingsInputSync     func(inputCfg tis.Config, lockedID, currentID string, sources []tis.Source)
	settingsDisplaySync     func()
	settingsBluetoothSync   func()
	settingsBatterySync     func()
	settingsTextHistorySync   func()
	settingsTextHistorySubTab *ui.Signal[int]
	pendingTextHistorySubTab  int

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
	batteryLastCalRemindDay string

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
	if testing.Testing() && os.Getenv("TACK_CONFIG") == "" {
		panic("refusing to access real Tack config.json during go test without TACK_CONFIG")
	}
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
		a.cfg.normalizeInput()
		a.cfg.normalizeTranslate()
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
	a.cfg.normalizeInput()
	a.cfg.normalizeTranslate()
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
	if testing.Testing() && os.Getenv("TACK_CONFIG") == "" {
		panic("refusing to write real Tack config.json during go test without TACK_CONFIG")
	}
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
		if prev, rerr := os.ReadFile(path); rerr == nil && len(prev) > 2 {
			_ = os.WriteFile(path+".bak", prev, 0o644)
		}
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
		{ID: "lock", Label: "锁定输入法", Type: mygo.MenuItemCheckbox, Click: func(*mygo.MenuItem, *mygo.Window) {
			a.toggleInputEnabled()
		}},
		{ID: "input_mode_menu", Label: "输入法模式", Submenu: []*mygo.MenuItem{
			{ID: "input_mode:" + tis.ModeOff, Label: "关闭", Type: mygo.MenuItemRadio, Click: func(*mygo.MenuItem, *mygo.Window) { a.setInputMode(tis.ModeOff) }},
			{ID: "input_mode:" + tis.ModeLock, Label: "全局锁定", Type: mygo.MenuItemRadio, Click: func(*mygo.MenuItem, *mygo.Window) { a.setInputMode(tis.ModeLock) }},
			{ID: "input_mode:" + tis.ModePerApp, Label: "分应用规则", Type: mygo.MenuItemRadio, Click: func(*mygo.MenuItem, *mygo.Window) { a.setInputMode(tis.ModePerApp) }},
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
	inputRev := a.inputState.configRev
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
	inputMode := st.cfg.Input.EffectiveMode()
	key := fmt.Sprintf("%s|%d|%s|%s|%s|%v|%v|%v|%s",
		inputMode, inputRev, st.cfg.LockedID, st.current, st.err,
		st.cfg.Gesture.Enabled, trusted, needInputPerm, updateVer)
	if key == a.drawn && a.menu != nil {
		return
	}
	a.drawn = key

	if a.tray != nil {
		switch inputMode {
		case tis.ModeLock:
			a.tray.SetToolTip("Tack 正在锁定：" + lockedName + "（当前：" + currentName + "）")
		case tis.ModePerApp:
			a.tray.SetToolTip("Tack 分应用规则，当前：" + currentName)
		default:
			a.tray.SetToolTip("Tack 未锁定，当前：" + currentName)
		}
	}
	a.syncControlCenter()
	if a.menu == nil {
		return
	}
	lockLabel := "输入法管理：已关闭（当前：" + currentName + "）"
	switch inputMode {
	case tis.ModeLock:
		lockLabel = "锁定输入法：" + lockedName
	case tis.ModePerApp:
		lockLabel = "分应用规则（当前：" + currentName + "）"
	}
	if st.err != "" {
		lockLabel += "（" + st.err + "）"
	}
	if it := a.menu.ItemByID("lock"); it != nil {
		it.SetLabel(lockLabel)
		it.SetChecked(inputMode != tis.ModeOff)
	}
	for _, m := range []string{tis.ModeOff, tis.ModeLock, tis.ModePerApp} {
		if it := a.menu.ItemByID("input_mode:" + m); it != nil {
			it.SetChecked(inputMode == m)
		}
	}
	checkedSourceID := st.cfg.LockedID
	if inputMode != tis.ModeLock && st.current != "" {
		checkedSourceID = st.current
	}
	for _, s := range st.sources {
		if it := a.menu.ItemByID("src:" + s.ID); it != nil {
			it.SetChecked(s.ID == checkedSourceID)
		}
	}
	a.mu.Lock()
	settingsWin := a.settingsWin
	inputSync := a.settingsInputSync
	a.mu.Unlock()
	if settingsWin != nil && inputSync != nil {
		inputCfg := st.cfg.Input.Clone()
		lockedID := st.cfg.LockedID
		curID := st.current
		srcs := append([]tis.Source(nil), st.sources...)
		settingsWin.Update(func() {
			inputSync(inputCfg, lockedID, curID, srcs)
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
	a.runInputLoop()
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
