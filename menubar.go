package main

import (
	"encoding/json"
	"fmt"
	"log"
	"slices"
	"strings"
	"time"

	"github.com/egoist/mygo"

	"tack/internal/battery"
	gesturemod "tack/modules/gesture"
)

type menuItem struct{ key, label string }

var menuItems = []menuItem{
	{"icon", "应用图标"}, {"battery", "电池图标"}, {"percent", "数字电量"}, {"network", "网速"},
	{"cpu", "CPU 占用"}, {"memory", "内存占用"}, {"gpu", "GPU 占用"}, {"disk", "磁盘占用"},
	{"cpuTemp", "CPU 温度"}, {"gpuTemp", "GPU 温度"}, {"fan", "风扇转速"},
}

func menuTitle(key string) string {
	for _, item := range menuItems {
		if item.key == key {
			return item.label
		}
	}
	return ""
}

func liveItem(key string) bool {
	return key != "icon" && key != "battery" && key != "percent"
}

type menuBarConfig struct {
	Hidden   bool     `json:"hidden"`
	Items    []string `json:"items"`
	Compact  bool     `json:"compact"`
	Seconds  int      `json:"seconds"`
	Clicks   string   `json:"clicks"`
	Shortcut string   `json:"shortcut"`
}

// Decode old modes once. Icon-only configurations need the sibling battery
// style, which is available after the full configuration has been decoded.
func (m *menuBarConfig) UnmarshalJSON(data []byte) error {
	type plain menuBarConfig
	var v struct {
		plain
		Mode    string
		Network bool
		Slots   []string
	}
	if err := json.Unmarshal(data, &v); err != nil {
		return err
	}
	*m = menuBarConfig(v.plain)
	if m.Items != nil {
		return nil
	}
	switch v.Mode {
	case "network":
		m.Items = []string{"network"}
	case "metrics", "both":
		if v.Mode == "both" {
			m.Items = append(m.Items, "icon")
		}
		for _, key := range v.Slots {
			if key != "" {
				m.Items = append(m.Items, key)
			}
		}
		if v.Network {
			m.Items = append(m.Items, "network")
		}
	}
	return nil
}

func (m menuBarConfig) migrate(style string) menuBarConfig {
	if m.Items == nil {
		switch style {
		case battery.MenuBarBatteryPercent:
			m.Items = []string{"battery"}
		case battery.MenuBarIconPercent:
			m.Items = []string{"icon", "percent"}
		}
	}
	return m.normalized()
}

func (m menuBarConfig) normalized() menuBarConfig {
	items := make([]string, 0, len(menuItems))
	for _, key := range m.Items {
		if menuTitle(key) != "" && !slices.Contains(items, key) {
			items = append(items, key)
		}
	}
	if len(items) == 0 {
		items = append(items, "icon")
	}
	m.Items = items
	if m.Seconds != 1 && m.Seconds != 5 {
		m.Seconds = 2
	}
	m.Shortcut = strings.TrimSpace(m.Shortcut)
	if m.Clicks != "default" && m.Clicks != "swap" {
		m.Clicks = "split"
	}
	return m
}

func (m menuBarConfig) visibleItems(disabled, present bool) []string {
	if m.Hidden {
		return nil
	}
	var items []string
	for _, key := range m.Items {
		if disabled && liveItem(key) || !present && (key == "battery" || key == "percent") {
			continue
		}
		items = append(items, key)
	}
	if len(items) == 0 {
		return []string{"icon"}
	}
	return items
}

type menuBarRenderKey struct {
	order, state     string
	percent, seconds int
	compact          bool
}

// Both the tray and its listeners belong to the main thread. Rebuilding the
// input-source menu must not register a second set of click handlers.
func (a *app) configureMenuBar() {
	cfg := a.state().cfg
	m := cfg.MenuBar.normalized()
	if m.Hidden && a.tray != nil {
		a.tray.Destroy()
		a.tray = nil
	} else if !m.Hidden && a.tray == nil {
		tray, err := mygo.NewTray(mygo.TrayOptions{ID: "main", Icon: trayPNG, IconIsTemplate: true, ToolTip: "Tack"})
		if err != nil {
			log.Println("tray:", err)
		} else {
			a.tray = tray
			tray.OnAppearanceChange(func() {
				if a.tray == tray && a.settingsMenuBarSync != nil {
					a.settingsMenuBarSync()
				}
			})
			tray.OnClick(func() { a.menuBarClick(false) })
			tray.OnRightClick(func() { a.menuBarClick(true) })
			a.drawn = ""
		}
	}
	if a.panelShortcut != m.Shortcut {
		if a.panelShortcut != "" {
			mygo.GlobalShortcut.Unregister(a.panelShortcut)
			a.panelShortcut = ""
		}
		if m.Shortcut != "" {
			if validCaptureKey(m.Shortcut, cfg) && mygo.GlobalShortcut.Register(m.Shortcut, func() { a.togglePanel("") }) == nil {
				a.panelShortcut = m.Shortcut
			} else {
				_, _ = mygo.Dialog.Message(mygo.MessageOptions{Title: "Tack", Message: "菜单栏面板快捷键不可用", Detail: "请在「菜单栏」设置中更换快捷键，避免与其他操作重复。"})
			}
		}
	}
	a.syncMenuData()
}

func (m menuBarConfig) clickAction(right, option, disabled bool) string {
	if option {
		return "menu"
	}
	if m.Clicks == "split" {
		if !right {
			return "control"
		}
		if !disabled {
			return "monitor"
		}
		return "menu"
	}
	if right == (m.Clicks == "swap") {
		return ""
	}
	return "menu"
}

func (a *app) menuBarClick(right bool) {
	cfg := a.state().cfg
	cfg.MenuBar = cfg.MenuBar.normalized()
	svc := a.gestureSvc
	action := cfg.MenuBar.clickAction(right, svc != nil && svc.MenuOptionDown(), cfg.SystemMonitorDisabled)
	if action != "menu" && svc != nil {
		a.togglePanel(action)
	} else if a.menu != nil {
		if svc != nil {
			_ = svc.HideControlCenter()
		}
		a.menu.Popup(nil)
	}
}

func (a *app) togglePanel(page string) {
	a.mu.Lock()
	svc := a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	wasVisible := svc.IsControlCenterVisible()
	var b mygo.Rectangle
	if a.tray != nil {
		b = a.tray.Bounds()
	}
	_ = svc.ToggleControlCenter(float64(b.X), float64(b.Y), float64(b.Width), float64(b.Height), page)
	if !wasVisible {
		go a.syncControlCenterForce()
	}
}

func (a *app) setMenuBar(m menuBarConfig) {
	a.mu.Lock()
	a.cfg.MenuBar = m.normalized()
	a.mu.Unlock()
	a.configureMenuBar()
	a.save()
}

// Send a new composition only when the visible inputs change.
func (a *app) syncMenuData() {
	st := a.state()
	svc := a.gestureSvc
	m, info := st.cfg.MenuBar, st.batteryInfo
	items := m.visibleItems(st.cfg.SystemMonitorDisabled, info.Present)
	if a.tray == nil {
		items = nil
	}
	key := menuBarRenderKey{order: strings.Join(items, ","), compact: m.Compact, seconds: m.Seconds}
	if slices.Contains(items, "percent") || slices.Contains(items, "battery") {
		key.percent = info.Percent
	}
	if slices.Contains(items, "battery") {
		a.mu.Lock()
		opt := ""
		if time.Now().Before(a.batteryOptimisticUntil) {
			opt = a.batteryOptimisticState
		}
		a.mu.Unlock()
		key.state = battery.ResolveTrayState(st.cfg.Battery, info, st.batteryTopUp, st.batteryCal, opt)
	}
	if key == a.menuBarActive {
		return
	}
	a.menuBarActive = key
	a.menuBarGeneration++
	generation := a.menuBarGeneration
	if len(items) == 0 {
		a.publishMenuBarFrame(nil)
	}
	opts := gesturemod.MenuBarOptions{Items: items, Compact: m.Compact}
	if slices.ContainsFunc(items, liveItem) {
		opts.Seconds = m.Seconds
	}
	if slices.Contains(items, "icon") || svc == nil {
		opts.Icon = trayPNG
	}
	if slices.Contains(items, "percent") {
		opts.Percent = fmt.Sprintf("%d%%", info.Percent)
	}
	if slices.Contains(items, "battery") {
		if svc != nil {
			opts.Battery = svc.TrayBatteryPNG(info.Percent, key.state)
		}
		if len(opts.Battery) == 0 {
			opts.Battery = battery.RenderTrayBatteryPNG(info.Percent, key.state == "charging", key.state == "paused", key.state == "discharging")
		}
	}
	if svc == nil {
		if a.tray != nil {
			if len(opts.Battery) > 0 {
				opts.Icon = opts.Battery
			}
			_ = a.tray.SetIcon(opts.Icon, true)
			a.tray.SetTitle(opts.Percent)
			a.publishMenuBarFrame(&menuBarFrame{png: slices.Clone(opts.Icon)})
		}
		return
	}
	svc.ConfigureMenuBar(opts, func(png []byte, columns []gesturemod.MenuBarColumn) {
		if generation == a.menuBarGeneration && a.tray != nil && len(png) > 0 {
			if err := a.tray.SetIcon(png, true); err == nil {
				a.publishMenuBarFrame(&menuBarFrame{png: slices.Clone(png), items: items, columns: columns})
			}
		}
	})
}

type menuBarFrame struct {
	png     []byte
	items   []string
	columns []gesturemod.MenuBarColumn
}

// Native icon callbacks and settings window events both run on the UI thread.
// Keep only the last accepted PNG. Decoding is deferred until the page is open.
func (a *app) publishMenuBarFrame(frame *menuBarFrame) {
	a.menuBarFrame = frame
	if a.settingsMenuBarSync != nil {
		a.settingsMenuBarSync()
	}
}
