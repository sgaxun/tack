// Tack pins one input source, whichever app is in front: a menu bar app
// written with MyGo, the Go desktop framework. It has no window, and the menu
// bar shows only its icon: the menu of that icon is the whole interface.
package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"

	"tack/internal/gesture"
	"tack/internal/tis"
	gesturemod "tack/modules/gesture"
)

// trayPNG is the menu bar icon, the same pin as the app icon, in black and
// transparent so that macOS tints it for the menu bar.
//
//go:embed resources/tray.png
var trayPNG []byte

// trayStruckPNG is the same pin, switched off: the lock is paused, and the
// icon in the menu bar says so before the menu is opened.
//
//go:embed resources/tray-struck.png
var trayStruckPNG []byte

// config is what the app keeps between launches.
type config struct {
	Locked   bool   `json:"locked"`
	LockedID string `json:"lockedID"`
	// Seen lists the input sources at the last refresh, so that a source the
	// user installs shows up without relaunching.
	Seen    string         `json:"seen,omitempty"`
	Gesture gesture.Config `json:"gesture"`
}

// app is the state of the app: the configuration, the input sources the
// system has, and the menu the user works with.
type app struct {
	mu       sync.Mutex
	cfg      config
	sources  []tis.Source
	names    map[string]string
	current  string
	login    bool
	firstRun bool
	lastErr  string

	tray *mygo.Tray
	menu *mygo.Menu

	gestureSvc      gesturemod.Service
	gestureMu       sync.Mutex
	gesturePoints   []gesture.Point
	lastHUDLabel    string
	lastHUDDetail   string
	lastHUDMatched  bool
	tapRunning      bool
	trusted         bool
	lastFrontApp    gesturemod.AppInfo
	settingsWin     *mygo.Window
	settingsTrusted *ui.Signal[bool]
	settingsSync    func(gesture.Config)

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
	data, err := os.ReadFile(configPath())
	if err != nil {
		// The app was called IMLock at first: keep its settings.
		if dir, derr := os.UserConfigDir(); derr == nil && os.Getenv("TACK_CONFIG") == "" {
			data, err = os.ReadFile(filepath.Join(dir, "IMLock", "config.json"))
		}
	}
	if err != nil {
		a.firstRun = true
		gesture.NormalizeConfig(&a.cfg.Gesture)
		a.mu.Unlock()
		return
	}
	_ = json.Unmarshal(data, &a.cfg)
	prevVer := a.cfg.Gesture.ConfigVersion
	gesture.NormalizeConfig(&a.cfg.Gesture)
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
	cfg     config
	sources []tis.Source
	current string
	err     string
}

func (a *app) state() state {
	a.mu.Lock()
	defer a.mu.Unlock()
	return state{cfg: a.cfg, sources: a.sources, current: a.current, err: a.lastErr}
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

// syncIcon shows whether the lock is on: the pin as is when it is, the pin
// crossed out when it is paused.
func (a *app) syncIcon() {
	if a.tray == nil {
		return
	}
	a.mu.Lock()
	locked := a.cfg.Locked
	a.mu.Unlock()
	icon := trayStruckPNG
	if locked {
		icon = trayPNG
	}
	_ = a.tray.SetIcon(icon, true)
}

// buildMenu makes the menu once: its items are updated in place from then on,
// so that the menu keeps its state while it is open.
func (a *app) buildMenu() {
	st := a.state()
	items := []*mygo.MenuItem{
		{ID: "status", Label: "…", Disabled: true},
		mygo.Separator(),
		{ID: "lock", Label: "锁定输入法", Type: mygo.MenuItemCheckbox, Click: func(item *mygo.MenuItem, _ *mygo.Window) {
			a.setLocked(item.Checked)
		}},
		mygo.Separator(),
		{ID: "targets", Label: "锁定到", Disabled: true},
	}
	for _, s := range st.sources {
		id := s.ID
		items = append(items, &mygo.MenuItem{
			ID:    "src:" + id,
			Label: s.Name,
			Type:  mygo.MenuItemRadio,
			Click: func(*mygo.MenuItem, *mygo.Window) { a.setSource(id) },
		})
	}
	items = append(items,
		&mygo.MenuItem{
			Label: "刷新输入法列表",
			Click: func(*mygo.MenuItem, *mygo.Window) { mygo.RunOnMain(a.reload) },
		},
		mygo.Separator(),
		&mygo.MenuItem{
			ID:    "gesture_enabled",
			Label: "启用右键手势",
			Type:  mygo.MenuItemCheckbox,
			Click: func(item *mygo.MenuItem, _ *mygo.Window) {
				a.setGestureEnabled(item.Checked)
			},
		},
		&mygo.MenuItem{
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
		&mygo.MenuItem{
			ID:    "gesture_exclude_front",
			Label: "在当前应用中禁用手势",
			Type:  mygo.MenuItemCheckbox,
			Click: func(item *mygo.MenuItem, _ *mygo.Window) {
				a.toggleExcludeFrontApp(item.Checked)
			},
		},
		&mygo.MenuItem{
			ID:    "gesture_settings",
			Label: "手势设置…",
			Click: func(*mygo.MenuItem, *mygo.Window) {
				mygo.RunOnMain(a.openSettings)
			},
		},
		mygo.Separator(),
		&mygo.MenuItem{ID: "login", Label: "开机自动启动", Type: mygo.MenuItemCheckbox, Click: func(item *mygo.MenuItem, _ *mygo.Window) {
			a.setLogin(item.Checked)
		}},
		&mygo.MenuItem{Label: "关于 Tack", Click: func(*mygo.MenuItem, *mygo.Window) {
			mygo.App.ShowAboutPanel(mygo.AboutPanelOptions{})
		}},
		&mygo.MenuItem{Role: mygo.RoleQuit},
	)
	a.menu = mygo.NewMenu(items)
	if a.tray != nil {
		a.tray.SetMenu(a.menu)
	}
	a.syncIcon()
	a.update()
}

// reload reads the input sources again, after the user installed one, and
// redraws the menu with them.
func (a *app) reload() {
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
	front := a.lastFrontApp
	a.mu.Unlock()
	frontExcluded := isBundleExcluded(st.cfg.Gesture.Excluded, front.BundleID)
	key := fmt.Sprintf("%v|%s|%s|%s|%v|%v|%v|%s|%v",
		st.cfg.Locked, st.cfg.LockedID, st.current, st.err, a.loginNow(),
		st.cfg.Gesture.Enabled, trusted, front.BundleID, frontExcluded)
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
	if a.menu == nil {
		return
	}
	status := "当前：" + currentName
	if st.cfg.Locked {
		status = "已锁定：" + lockedName + "　当前：" + currentName
	}
	if st.err != "" {
		status += "（" + st.err + "）"
	}
	if it := a.menu.ItemByID("status"); it != nil {
		it.SetLabel(status)
	}
	if it := a.menu.ItemByID("lock"); it != nil {
		it.SetChecked(st.cfg.Locked)
	}
	for _, s := range st.sources {
		if it := a.menu.ItemByID("src:" + s.ID); it != nil {
			it.SetChecked(s.ID == st.cfg.LockedID)
		}
	}
	if it := a.menu.ItemByID("login"); it != nil {
		it.SetChecked(a.loginNow())
	}
	if it := a.menu.ItemByID("gesture_enabled"); it != nil {
		it.SetChecked(st.cfg.Gesture.Enabled)
	}
	if it := a.menu.ItemByID("gesture_perm"); it != nil {
		it.SetVisible(!trusted)
	}
	if it := a.menu.ItemByID("gesture_exclude_front"); it != nil {
		if front.BundleID == "" {
			it.SetLabel("在当前应用中禁用手势")
			it.SetEnabled(false)
			it.SetChecked(false)
		} else {
			name := front.Name
			if name == "" {
				name = front.BundleID
			}
			it.SetLabel("在「" + name + "」中禁用手势")
			it.SetEnabled(true)
			it.SetChecked(frontExcluded)
		}
	}
}

func (a *app) loginNow() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.login
}

// loop keeps the locked input source current: the system gives every app the
// input source it remembers, so a lock is enforced by looking often, on the
// main thread, and switching back.
//
// An app that puts its own input source back right after the switch would be
// fought forever, so a select that does not hold is retried later and later.
func (a *app) loop() {
	ticker := time.NewTicker(120 * time.Millisecond)
	defer ticker.Stop()
	var (
		misses          int       // selects that came back
		awaiting        time.Time // when the last select was made
		nextTry         time.Time
		lastGesturePoll time.Time
	)
	for range ticker.C {
		if a.gestureSvc != nil && time.Since(lastGesturePoll) >= time.Second {
			lastGesturePoll = time.Now()
			a.pollGestureState()
		}
		a.mu.Lock()
		locked := a.cfg.Locked
		target := a.cfg.LockedID
		previous := a.current
		a.mu.Unlock()

		var current string
		var err error
		mygo.RunOnMain(func() { current, err = tis.Current() })
		if err != nil {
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
			continue
		}
		if !locked || target == "" {
			continue
		}
		// A source that is no longer installed (uninstalled, or disabled in
		// System Settings) cannot be selected: retrying it every 120ms would
		// only log and fail, so the menu says so instead (see refresh).
		a.mu.Lock()
		installed := a.names[target] != ""
		a.mu.Unlock()
		if !installed {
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
		if time.Now().Before(nextTry) {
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
			continue
		}
		awaiting = time.Now()
		if a.debug {
			log.Printf("selected %q", target)
		}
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
	excluded := make([]string, 0, len(cfg.Excluded))
	for _, ex := range cfg.Excluded {
		if ex.BundleID != "" {
			excluded = append(excluded, ex.BundleID)
		}
	}
	return gesturemod.NativeConfig{
		Threshold:         cfg.Threshold,
		IdleCancelMs:      cfg.IdleCancelMs,
		ShowTrail:         cfg.ShowTrail,
		ShowHUD:           cfg.ShowHUD,
		TrailColor:        cfg.TrailColor,
		TrailWidth:        cfg.TrailWidth,
		ExcludedBundleIDs: excluded,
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
	trusted := svc.IsTrusted()
	a.trusted = trusted
	front := svc.FrontmostApp()
	if front.BundleID != "" && front.BundleID != "dev.sgaxun.tack" {
		a.lastFrontApp = front
	}
	a.mu.Unlock()

	svc.SetConfig(a.toNativeGestureConfig(cfg))
	if cfg.Enabled && trusted {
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
	enabled := a.cfg.Gesture.Enabled
	trusted := a.trusted
	running := a.tapRunning
	a.mu.Unlock()

	if svc == nil {
		return
	}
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
	front := svc.FrontmostApp()

	a.mu.Lock()
	prevTrusted := a.trusted
	a.trusted = trusted
	prevFront := a.lastFrontApp
	if front.BundleID != "" && front.BundleID != "dev.sgaxun.tack" {
		a.lastFrontApp = front
	}
	curFront := a.lastFrontApp
	win := a.settingsWin
	trustedSig := a.settingsTrusted
	a.mu.Unlock()

	if trusted != prevTrusted {
		a.syncGestureTap()
		if win != nil && trustedSig != nil {
			win.Update(func() {
				trustedSig.Set(trusted)
			})
		}
	}
	if trusted != prevTrusted || curFront.BundleID != prevFront.BundleID {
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

	case "cancel":
		a.gestureMu.Lock()
		a.gesturePoints = nil
		a.lastHUDLabel = ""
		a.lastHUDDetail = ""
		a.lastHUDMatched = false
		a.gestureMu.Unlock()
	}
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

func main() {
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

		tray, err := mygo.NewTray(mygo.TrayOptions{
			ID:             "main",
			Icon:           trayPNG,
			IconIsTemplate: true,
			ToolTip:        "Tack",
		})
		if err != nil {
			log.Println("tray:", err)
			return
		}
		a.tray = tray
		a.initGesture()
		a.buildMenu()
		go a.loop()
	})
	// The app lives in the menu bar, with no window to keep it running.
	mygo.App.OnWindowAllClosed(func() {})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
