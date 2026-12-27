package main

import (
	"strings"

	"tack/internal/gesture"
)

type shortcutEntry struct {
	Module      string
	Label       string
	Accelerator string
	TabIndex    int
}

func normalizeShortcutKey(accel string) string {
	s := strings.TrimSpace(accel)
	if s == "" {
		return ""
	}
	return strings.ToUpper(gesture.FormatShortcut(s))
}

func collectAllShortcuts(cfg config) []shortcutEntry {
	var out []shortcutEntry
	add := func(module, label, accel string, tabIndex int) {
		accel = strings.TrimSpace(accel)
		if accel == "" {
			return
		}
		out = append(out, shortcutEntry{
			Module:      module,
			Label:       label,
			Accelerator: accel,
			TabIndex:    tabIndex,
		})
	}

	add("菜单栏", "控制中心浮窗", cfg.MenuBar.Shortcut, 11)
	add("窗口切换", "呼出切换面板", cfg.Gesture.SwitcherShortcut, 4)
	add("截图与贴图", "开始截图", cfg.Capture.Shortcut, 10)
	add("截图与贴图", "框选识别二维码", cfg.Capture.QRShortcut, 10)
	add("识别与翻译", "框选识别文字 (OCR)", cfg.Capture.OCRShortcut, 12)
	add("识别与翻译", "划词翻译", cfg.TranslateSelectionShortcut, 12)
	add("识别与翻译", "截图翻译", cfg.TranslateScreenshotShortcut, 12)
	add("识别与翻译", "输入翻译", cfg.TranslateInputShortcut, 12)
	add("截图与贴图", "剪贴板贴图", cfg.Capture.PinShortcut, 10)
	add("截图与贴图", "显示/隐藏全部贴图", cfg.Capture.ToggleShortcut, 10)
	add("截图与贴图", "显示/隐藏拖放架", cfg.Capture.ShelfShortcut, 10)
	add("通用", "屏幕清洁", cfg.ScreenCleanShortcut, 8)
	add("通用", "锁定键盘", cfg.KeyboardLockShortcut, 8)
	add("显示器", "关闭/恢复键盘背光", cfg.Display.KeyboardBacklightShortcut, 6)

	for _, opt := range gesture.LayoutShortcutActions() {
		if acc := strings.TrimSpace(cfg.Gesture.Layout.Shortcuts[opt.ID]); acc != "" {
			add("窗口布局", opt.Label, acc, 9)
		}
	}
	return out
}

func detectShortcutConflicts(entries []shortcutEntry) map[string][]shortcutEntry {
	groups := make(map[string][]shortcutEntry)
	for _, e := range entries {
		k := normalizeShortcutKey(e.Accelerator)
		if k == "" {
			continue
		}
		groups[k] = append(groups[k], e)
	}
	conflicts := make(map[string][]shortcutEntry)
	for k, list := range groups {
		if len(list) > 1 {
			conflicts[k] = list
		}
	}
	return conflicts
}
