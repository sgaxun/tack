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

	"tack/internal/tis"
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
	Seen string `json:"seen,omitempty"`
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
	defer a.mu.Unlock()
	data, err := os.ReadFile(configPath())
	if err != nil {
		// The app was called IMLock at first: keep its settings.
		if dir, derr := os.UserConfigDir(); derr == nil && os.Getenv("TACK_CONFIG") == "" {
			data, err = os.ReadFile(filepath.Join(dir, "IMLock", "config.json"))
		}
	}
	if err != nil {
		a.firstRun = true
		return
	}
	_ = json.Unmarshal(data, &a.cfg)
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
	key := fmt.Sprintf("%v|%s|%s|%s|%v", st.cfg.Locked, st.cfg.LockedID, st.current, st.err, a.loginNow())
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
		misses   int       // selects that came back
		awaiting time.Time // when the last select was made
		nextTry  time.Time
	)
	for range ticker.C {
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
		a.buildMenu()
		go a.loop()
	})
	// The app lives in the menu bar, with no window to keep it running.
	mygo.App.OnWindowAllClosed(func() {})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
