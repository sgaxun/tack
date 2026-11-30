// IMLock keeps one input source, whichever app is in front: a menu bar app
// written with MyGo, the Go desktop framework. It has no window: the menu of
// its icon in the menu bar is the whole interface.
package main

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/egoist/mygo"

	"imlock/internal/tis"
)

// config is what the app keeps between launches.
type config struct {
	Locked   bool   `json:"locked"`
	LockedID string `json:"lockedID"`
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
}

func configPath() string {
	if p := os.Getenv("IMLOCK_CONFIG"); p != "" {
		return p
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = os.TempDir()
	}
	return filepath.Join(dir, "IMLock", "config.json")
}

func (a *app) load() {
	a.mu.Lock()
	defer a.mu.Unlock()
	data, err := os.ReadFile(configPath())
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
	_ = os.WriteFile(path, append(data, '\n'), 0o644)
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
	for _, s := range sources {
		names[s.ID] = s.Name
	}
	a.mu.Lock()
	a.sources = sources
	a.names = names
	a.current = current
	if cerr != nil {
		a.lastErr = "读取当前输入法失败：" + cerr.Error()
	}
	if a.cfg.LockedID == "" && current != "" {
		a.cfg.LockedID = current
	}
	a.mu.Unlock()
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

// shortName is the name for the menu bar, where every point counts:
// 输入法 drops off the name of an input method, which the icon already says.
func shortName(name string) string {
	name = strings.TrimSuffix(name, "输入法")
	if name == "" {
		return "?"
	}
	return name
}

func (a *app) setLocked(locked bool) {
	a.mu.Lock()
	a.cfg.Locked = locked
	a.mu.Unlock()
	a.save()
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
		mygo.Separator(),
		&mygo.MenuItem{ID: "login", Label: "开机自动启动", Type: mygo.MenuItemCheckbox, Click: func(item *mygo.MenuItem, _ *mygo.Window) {
			a.setLogin(item.Checked)
		}},
		&mygo.MenuItem{Label: "关于 IMLock", Click: func(*mygo.MenuItem, *mygo.Window) {
			mygo.App.ShowAboutPanel(mygo.AboutPanelOptions{})
		}},
		&mygo.MenuItem{Role: mygo.RoleQuit},
	)
	a.menu = mygo.NewMenu(items)
	if a.tray != nil {
		a.tray.SetMenu(a.menu)
	}
	a.update()
}

// update shows the state in the menu and in the menu bar.
func (a *app) update() {
	st := a.state()
	lockedName := a.name(st.cfg.LockedID)
	currentName := a.name(st.current)

	if a.tray != nil {
		if st.cfg.Locked {
			a.tray.SetTitle("锁 " + shortName(lockedName))
			a.tray.SetToolTip("IMLock 正在锁定：" + lockedName + "（当前：" + currentName + "）")
		} else {
			a.tray.SetTitle(shortName(currentName))
			a.tray.SetToolTip("IMLock 未锁定，当前：" + currentName)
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
		if os.Getenv("IMLOCK_DEBUG") == "1" {
			log.Printf("tick current=%q locked=%v target=%q", current, locked, target)
		}
		if current != previous {
			a.mu.Lock()
			a.current = current
			a.mu.Unlock()
			mygo.RunOnMain(a.update)
		}
		if current == target {
			misses, awaiting, nextTry = 0, time.Time{}, time.Time{}
			continue
		}
		if !locked || target == "" {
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
			if os.Getenv("IMLOCK_DEBUG") == "1" {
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
			a.mu.Unlock()
		}
		if selErr != nil {
			a.fail(selErr.Error())
			continue
		}
		awaiting = time.Now()
		if os.Getenv("IMLOCK_DEBUG") == "1" {
			log.Printf("selected %q", target)
		}
	}
}

// trayIcon draws a lock, black on transparent: macOS tints a template icon
// for the menu bar, light or dark.
func trayIcon() []byte {
	const size = 32
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	ink := color.NRGBA{A: 255}
	set := func(x, y int) {
		if x >= 0 && y >= 0 && x < size && y < size {
			img.SetNRGBA(x, y, ink)
		}
	}
	// The body: a rounded rectangle from y=15 to y=27.
	for y := 15; y <= 27; y++ {
		for x := 9; x <= 23; x++ {
			const corner = 3
			dx, dy := 0, 0
			switch {
			case x < 9+corner && y < 15+corner:
				dx, dy = 9+corner-x, 15+corner-y
			case x > 23-corner && y < 15+corner:
				dx, dy = x-(23-corner), 15+corner-y
			case x < 9+corner && y > 27-corner:
				dx, dy = 9+corner-x, y-(27-corner)
			case x > 23-corner && y > 27-corner:
				dx, dy = x-(23-corner), y-(27-corner)
			}
			if dx*dx+dy*dy <= corner*corner {
				set(x, y)
			}
		}
	}
	// The shackle: a ring around (16, 15).
	for y := 6; y <= 15; y++ {
		for x := 8; x <= 24; x++ {
			dx, dy := float64(x-16), float64(y-15)
			d := dx*dx + dy*dy
			if d >= 5*5 && d <= 7*7 {
				set(x, y)
			}
		}
	}
	// The keyhole.
	for y := 19; y <= 24; y++ {
		for x := 14; x <= 18; x++ {
			dx, dy := float64(x-16), float64(y-21)
			if dx*dx+dy*dy <= 2.2*2.2 {
				img.SetNRGBA(x, y, color.NRGBA{})
			}
		}
	}
	var b bytes.Buffer
	_ = png.Encode(&b, img)
	return b.Bytes()
}

func main() {
	a := &app{}
	a.load()
	a.refresh()

	mygo.App.WhenReady(func() {
		// No Dock icon, no menu bar of its own: the icon in the menu bar is
		// the whole app.
		mygo.App.SetActivationPolicy(mygo.ActivationPolicyAccessory)
		a.mu.Lock()
		a.login = mygo.App.OpenAtLogin()
		a.mu.Unlock()

		tray, err := mygo.NewTray(mygo.TrayOptions{
			Icon:           trayIcon(),
			IconIsTemplate: true,
			ToolTip:        "IMLock",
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
