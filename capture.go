package main

import (
	"log"
	"strings"

	"github.com/egoist/mygo"
	"tack/internal/capture"
	"tack/internal/gesture"
	"tack/internal/translate"
	capturemod "tack/modules/capture"
)

func (a *app) captureMenu() []*mygo.MenuItem {
	var menu []*mygo.MenuItem
	for _, entry := range []struct{ action, label string }{
		{"capture", "开始截图…"}, {"pin", "剪贴板贴图"}, {"toggle", "显示或隐藏全部贴图"},
		{"unlock", "解除所有贴图锁定和穿透"}, {"shelf", "显示或隐藏拖放架"},
		{"qr", "框选识别二维码…"}, {"clipboardQR", "识别剪贴板图片二维码"},
		{"ocr", "框选识别文字 (OCR)…"}, {"clipboardOCR", "识别剪贴板图片文字 (OCR)"},
	} {
		menu = append(menu, &mygo.MenuItem{ID: "capture_" + entry.action, Label: entry.label, Click: func(*mygo.MenuItem, *mygo.Window) { a.runCapture(entry.action) }})
	}
	return menu
}

func (a *app) initCapture() {
	svc, err := capturemod.NewService()
	if err != nil {
		log.Println("capture service:", err)
		return
	}
	a.mu.Lock()
	a.captureSvc = svc
	a.translateMgr = &translate.Manager{
		Secrets:    newCaptureSecretStore(svc),
		Apple:      captureAppleTranslator{svc: svc},
		Client:     translate.NewOptimizedHTTPClient(),
		DetectLang: svc.DetectLanguage,
	}
	cfg := a.cfg.Capture
	a.mu.Unlock()
	svc.Configure(captureOptions(cfg))
	svc.SetTranslateHandler(a.handleTranslateEvent)
	a.syncTranslatePanelPrefs()
	a.syncCaptureKeys(cfg)
	mygo.App.OnWillQuit(func(*mygo.QuitEvent) { svc.Shutdown() })
}

func (a *app) runCapture(action string) {
	a.mu.Lock()
	svc, gs := a.captureSvc, a.gestureSvc
	a.mu.Unlock()
	if svc == nil {
		return
	}
	// Keep the panel key until the screenshot overlay covers the frozen desktop.
	if gs != nil && (action == "capture" || action == "qr" || action == "qrHotkey" || action == "ocr" || action == "ocrHotkey" || action == "screenshotTranslate" || action == "screenshotTranslateHotkey") && gs.IsControlCenterVisible() {
		_ = gs.HideControlCenter()
		action = strings.TrimSuffix(action, "Hotkey")
	}
	svc.Run(action)
}

func (a *app) captureDisplays() []string {
	a.mu.Lock()
	svc := a.captureSvc
	a.mu.Unlock()
	if svc != nil {
		return svc.Displays()
	}
	return nil
}

func (a *app) setCaptureConfig(c capture.Config) {
	c = capture.NormalizeConfig(c)
	a.mu.Lock()
	if a.cfg.Capture == c {
		a.mu.Unlock()
		return
	}
	a.cfg.Capture = c
	svc := a.captureSvc
	a.mu.Unlock()
	a.save()
	if svc != nil {
		svc.Configure(captureOptions(c))
		a.syncCaptureKeys(c)
	}
}

func captureOptions(c capture.Config) capturemod.Options {
	return capturemod.Options{
		Directory:    c.Directory,
		Format:       c.Format,
		Prefix:       c.Prefix,
		ShelfMode:    c.ShelfMode,
		ShelfDisplay: c.ShelfDisplay,
		ShelfCorner:  c.ShelfCorner,
		Quality:      c.Quality,
		Scale:        c.Scale,
		Opacity:      c.Opacity,
		Duration:     c.Duration,
		Capacity:     c.Capacity,
		Border:            c.Border,
		Sound:             c.Sound,
		DoubleLeftAction:  c.DoubleLeftAction,
		SingleRightAction: c.SingleRightAction,
		DoubleRightAction: c.DoubleRightAction,
		Crosshair:         c.Crosshair,
		Magnifier:    c.Magnifier,
		Cursor:       c.Cursor,
		Hint:         c.Hint,
		Shadow:       c.Shadow,
		PinBorder:    c.PinBorder,
		PinShadow:    c.PinShadow,
		Rounded:      c.Rounded,
		DoubleClose:  c.DoubleClose,
		Restore:      c.Restore,
		Reverse:      c.Reverse,
		Hover:        c.Hover,
		RemoveOnDrop: c.RemoveOnDrop,
	}
}

// The menu and settings run on the UI thread. Keep shortcuts independent of the
// gesture event tap so taking a screenshot doesn't require Accessibility access.
func (a *app) syncCaptureKeys(c capture.Config) {
	cfg := a.state().cfg
	keys := map[string]string{
		"capture":             c.Shortcut,
		"pin":                 c.PinShortcut,
		"toggle":              c.ToggleShortcut,
		"shelf":               c.ShelfShortcut,
		"qr":                  c.QRShortcut,
		"ocr":                 c.OCRShortcut,
		"translateSelection":  cfg.TranslateSelectionShortcut,
		"translateScreenshot": cfg.TranslateScreenshotShortcut,
		"translateInput":      cfg.TranslateInputShortcut,
	}
	if a.captureKeys == nil {
		a.captureKeys = map[string]string{}
	}
	for action, acc := range a.captureKeys {
		if keys[action] != acc {
			mygo.GlobalShortcut.Unregister(acc)
			delete(a.captureKeys, action)
		}
	}
	var failed []string
	for _, action := range []string{"capture", "pin", "toggle", "shelf", "qr", "ocr", "translateSelection", "translateScreenshot", "translateInput"} {
		key := keys[action]
		if key == "" || a.captureKeys[action] == key {
			continue
		}
		if validCaptureKey(key, cfg) {
			if err := mygo.GlobalShortcut.Register(key, func() {
				switch action {
				case "capture", "qr", "ocr":
					a.runCapture(action + "Hotkey")
				case "translateSelection":
					a.runSelectionTranslate()
				case "translateScreenshot":
					a.runCapture("screenshotTranslateHotkey")
				case "translateInput":
					a.runInputTranslate()
				default:
					a.runCapture(action)
				}
			}); err == nil {
				a.captureKeys[action] = key
				continue
			}
		}
		failed = append(failed, gesture.FormatShortcut(key))
	}
	if len(failed) > 0 {
		_, _ = mygo.Dialog.Message(mygo.MessageOptions{Title: "Tack", Message: "截图快捷键不可用", Detail: strings.Join(failed, "、") + " 可能已被占用或不受支持，请在「截图与贴图」中更换。"})
	}
}

func validCaptureKey(key string, c config) bool {
	k, cmd, opt, ctrl, shift, ok := gesture.ParseAccelerator(key)
	if !ok || (!cmd && !opt && !ctrl && !isFunctionKey(k)) {
		return false
	}
	for _, other := range []string{c.Gesture.SwitcherShortcut, c.Display.KeyboardBacklightShortcut, c.ScreenCleanShortcut, c.KeyboardLockShortcut} {
		v, m, o, t, s, valid := gesture.ParseAccelerator(other)
		if valid && strings.EqualFold(k, v) && cmd == m && opt == o && ctrl == t && shift == s {
			return false
		}
	}
	return true
}

func isFunctionKey(k string) bool {
	switch k {
	case "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12":
		return true
	}
	return false
}
