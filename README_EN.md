# Tack

[中文](README.md) | **English**

**A lightweight, all-in-one macOS menu bar utility** — combining a **Control Center popover, multi-display & brightness management, battery charge limit & calibration, Bluetooth device battery & proximity auto-unlock, input method pinning, global mouse & wheel gestures, external mouse button & scroll customization, app & window switcher, and Screen Clean / Keyboard Lock** in a single pin icon.

Built with Go and Swift ([MyGo](https://mygo.run) `v1.0.0-beta.9`) — zero cgo, zero WebView, zero Electron (optionally switching the menu bar pin to a compact inside-pill battery indicator).

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)](#system-requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange.svg)](#system-requirements)

---

| | |
| --- | --- |
| <img src="resources/icon.png" alt="Tack icon" width="72" /> | **Tack** means "pushpin" — pin your preferred input source in place while keeping Bluetooth auto-unlock, mouse gestures, scroll tuning, and window switching right at your fingertips. |

---

## Features

### 1. Control Center-Style Menu Bar Popover
- **Left-click frosted-glass popover**: Displays **display brightness/volume & visual toggles** (Dark Mode, Night Shift, True Tone, Auto-Brightness, Keyboard Backlight), **Bluetooth device batteries & one-click connect**, **battery status & Top-Up**, **Bluetooth Auto-Unlock**, **Input Method Lock** (click `▾` to switch sources), **Right-Click Gestures**, **Keep Awake** (with duration & mode presets), and **Screen Clean & Keyboard Lock**, plus Settings, Check for Updates, and Quit.
- **Right-click classic menu**: Keeps the full native menu as a quick fallback.

### 2. Display Management & Visual Controls
- **Arrangement, main display & presets**: Reorder displays, toggle main/enabled displays, save and apply multi-monitor scene presets, and auto-disconnect the built-in display when an external monitor is active.
- **Native / DDC / software brightness & volume**: Adjust brightness and volume across built-in and external monitors (DDC/CI with software fallback), and sync external brightness with the built-in display.
- **Resolution, refresh rate & quick toggles**: Switch HiDPI resolutions/refresh rates, toggle Dark Mode, Night Shift, True Tone, Auto-Brightness, and bind a global hotkey to toggle Mac keyboard backlighting.

### 3. Battery Charge Limit, Calibration & Menu Bar Battery Icon
- **Native charge limit (off by default)**: On macOS 26.4+/27+, enforces `80% / 85% / 90% / 95% / 100%` charge limits via `PowerUI`, with one-click **Top Up to 100%**, **Sailing Mode** (e.g., resume below 75%), and **Auto Discharge**.
- **4-step battery calibration**: Automates `Charge to 100% -> Discharge to 10%/15%/20% -> Charge to 100% & hold 30 min -> Discharge to limit`, automatically engaging Keep Awake and recording the last calibration date.
- **Native background helper (Touch ID approval)**: Registers an `SMAppService.daemon` (`CHIE`) helper through macOS Login Items & Extensions (Touch ID / Apple Watch supported, no AppleScript warning, auto-cleaned on app removal).
- **Compact inside-pill menu bar icon**: Choose between `App Icon Only`, `Battery Icon + Percentage`, or `App Icon + Percentage`; renders `80⚡` (charging), `80🔌` (paused at limit), `80↓` (discharging), and `80` (on battery) inside a compact template pill.

### 4. Bluetooth Device Batteries & Proximity Auto-Unlock (BLE Unlock)
- **Device battery monitor & audio switch**: View connected device batteries (including AirPods L/R/Case), connect/disconnect or switch audio output in one click, with animated connect HUDs and low-battery alerts.
- **CoreBluetooth proximity lock/unlock**: Bind a nearby iPhone or Apple Watch as a proximity beacon (permissions requested lazily only when enabled or scanning).
- **Active + Passive modes & fast unlock**: Polls `readRSSI()` with passive fallback, configurable RSSI thresholds/timeouts, optional media pause/screensaver/display-off on lock, and 20-char batched `CGEvent` Keychain unlock.

### 5. Input Method Pinning
- **Zero-intrusion pinning**: Calls Carbon TIS APIs directly via `purego` (`TISCreateInputSourceList`, `TISGetInputSourceProperty`, `TISSelectInputSource`) without modifying `com.apple.HIToolbox` or system preferences.
- **Smart backoff & auto-refresh**: Applies exponential backoff (starting at 300 ms up to 4.8 s) for apps that aggressively reclaim their own input source, automatically detects newly installed input sources, and includes a dedicated settings tab.

### 6. Global Right-Click & Wheel Gestures
- **8-direction trails + wheel combos**: Supports 1–4 segment 8-direction gestures (`↑ ↓ ← → ↖ ↗ ↙ ↘`) and right-button + scroll wheel (`⇅↑` / `⇅↓`). Normal right-click context menus remain untouched below the drag threshold.
- **Translucent trail & bottom HUD**: Draws smooth translucent trails across multiple displays and fullscreen apps with a bottom-center action preview HUD, plus an animated direction preview and trail recorder in Settings.
- **Rich actions**:
  - **Keyboard shortcuts**: Built-in shortcut recorder for any key combination.
  - **Native system actions**: Quit App (bypasses "Hold ⌘Q to Quit"), Hide App / Hide Others, Minimize / Maximize / Toggle Fullscreen, Previous App, Mission Control, Lock Screen, Switch Space Left/Right, Media Play/Pause, Mute, Open Window Switcher, **Screen Clean**, **Lock Keyboard**, and more.
  - **Open App / URL / Shell Command**.
- **Per-app overrides & blacklist**: Override global gestures for specific apps or disable gestures in any app from Settings or the menu.

### 7. Mouse Button Mapping & Logitech HID++ 2.0
- **Standard mouse buttons**: Customize Middle Click, Back, and Forward buttons to trigger shortcuts, system actions, or apps/commands.
- **Logitech HID++ 2.0 takeover**: Automatically detects supported Logitech mice (e.g., MX Anywhere 3S) and diverts the top **Mode Shift** button for custom actions—no bulky vendor suite required.
- **Independent mouse scroll direction & speed**: Reverses scroll direction and adjusts speed (`0.5×`, `1.0×`, `1.5×`, `2.0×`, `3.0×`) **for external mice only**, leaving trackpad Natural Scrolling untouched.

### 8. App & Window Switcher
- **Flexible triggers & styles**: Open or dismiss via mouse button, gesture, or global keyboard shortcut, with both a **Fixed Grid Panel** and a **Compact Horizontal MRU Bar**.
- **Pinned apps & drag reordering**: Pin favorite apps, drag cards to reorder, and launch unrunning pinned apps on click. The first 9 pinned apps map directly to keys `1–9`.
- **Multi-window thumbnails & per-window close**: Hovering a multi-window app expands live ScreenCaptureKit window previews with a hover `×` button to close individual windows directly, while filtering out invisible helper overlay windows.

### 9. Window Layout
- Features in Settings → Window Layout start disabled and use Accessibility permission. Hover over a switch to see its demo.
- **Shake** a window horizontally by its title bar to hide other visible apps. Shake again or turn the feature off to restore them. Other windows of the same app stay visible.
- **Dock preview** shows windows when you hover over a Dock icon. Click a window to switch or × to close. Without Screen Recording permission, the panel lists titles.
- **Quick close in Mission Control** lets you hover over a window and click × or press ⌘W to close it, or ⌘Q to quit its app normally. It relies on macOS exposing the overview through Accessibility and requires a unique window match.
- Drag a window onto the palette to preview halves, quarters, thirds, two-thirds, maximize, center or restore. Release to apply or press Esc to cancel snapping. Turn on window spacing to leave a gap between tiles.
- Drag to a side for half the screen, the top to maximize, the bottom for the lower half, or a corner for a quarter. Clicking the active app’s Dock icon again minimizes its focused window. The layout exclusion list also applies to Dock clicks.
- Bind layouts, display transfers and restore through system actions in mouse gestures, mouse buttons or hold-key combinations. Displays cycle from left to right and then top to bottom within a column. Restore returns a window to its original frame before the first layout in a sequence. History lasts for the current session.

### 10. Screen Clean, Keyboard Lock & Keep Awake
- **Screen Clean mode**: Covers all displays with a pure-black overlay, hides the cursor, and blocks all keyboard and mouse input for safe wiping; exit via custom shortcut, **long-press `Esc` (1.5s)**, or **`Control + Option + Esc`**.
- **Keyboard Lock mode**: Blocks keyboard and media/brightness/volume keys while keeping mouse input active so you can click **Unlock** on the top floating pill (or exit via shortcut / long-press `Esc` 1.5s).
- **Keep Awake**: One-click prevent system/display sleep from Control Center with preset durations (`Indefinite / 1h / 2h / 4h`).

### 11. Unified Settings & Online Auto-Update
- The sidebar includes Input Method, Keyboard, Gestures, Mouse & Scroll, Window Switcher, Window Layout, Bluetooth, Displays, Battery, and General (with full-config JSON export/import).
- **Online updates**: Built-in **GitHub Releases** updater with Developer ID signature and Apple notarization verification.

---

## Screenshots

### Control Center Menu Bar Popover
Click the menu bar pin to toggle Bluetooth Unlock, lock or switch input sources, and enable/disable gestures:

<img src="docs/screenshots/control-center.png" alt="Control Center Popover" width="360" />

### App & Window Switcher
Pin apps, drag to reorder, jump with keys `1–9`, hover multi-window apps for live previews, and close individual windows:

![App & Window Switcher](docs/screenshots/window-switcher.png)

### Gesture Settings (Trail Recorder & Per-App Rules)
Manage all modules from a unified sidebar with animated gesture previews and a live trail recorder:

![Gesture Settings](docs/screenshots/settings-gestures.png)

### Mouse & Scroll Settings (Independent Scroll & Logitech HID++)
Independent external-mouse scroll reversal/speed plus Middle, Side, and Logitech Mode Shift button customization:

![Mouse & Scroll Settings](docs/screenshots/settings-mouse.png)

### Bluetooth Unlock Settings (Proximity Auto-Lock & Unlock)
Bind nearby BLE devices, tune Lock/Unlock RSSI thresholds and no-signal timeout, and store your login password in Keychain:

![Bluetooth Unlock Settings](docs/screenshots/settings-ble.png)

---

## Installation

1. Download the latest `tack-<version>-arm64.dmg` from [GitHub Releases](https://github.com/sgaxun/tack/releases).
2. Open the `.dmg` and drag **Tack** into **Applications**.
3. Launch Tack directly: builds are signed with a **Developer ID** certificate and **Notarized by Apple**, so Gatekeeper opens them without warnings.
4. Click the Tack pin in the menu bar to open the Control Center popover or open **Settings…** to configure Bluetooth Unlock, gestures, and mouse buttons.

### System Requirements
- **macOS 14.0 (Sonoma) or later**
- **Apple Silicon (`arm64`)** (Intel Macs can build from source via `mygo build -platform darwin/amd64`)

---

## Permissions

Tack requests system permissions on demand—if you don't use a feature, you don't need its permission:

| Permission | Purpose | Requirement |
| --- | --- | --- |
| **Accessibility** | Global gesture recognition, mouse button mapping, scroll customization, window switcher control, Screen Clean / Keyboard Lock, and typing the login password on BLE unlock. **Not required if you only use Input Method pinning.** | Required for gestures, mouse, window switcher, clean/lock, or BLE unlock |
| **Bluetooth** | Scanning nearby BLE devices and monitoring device batteries and RSSI for proximity auto-unlock. | Required only for Bluetooth Unlock or battery monitor |
| **Input Monitoring** | Listening to and diverting the Logitech **Mode Shift** button via HID++ 2.0. | Required only for Logitech Mode Shift mapping |
| **Screen Recording** | Rendering live window thumbnail previews via ScreenCaptureKit when hovering multi-window cards. | Optional (app & window switching still works without it) |
| **Background Daemon (`SMAppService`)** | Writing `CHIE` to `AppleSMC` for battery auto-discharge and 4-step calibration, approved in System Settings → Login Items & Extensions (Touch ID supported). | Required only for battery auto-discharge & calibration |

---

## Development & Building

Only **Go 1.27+** is required—MyGo handles building and bundling the native Swift module automatically (no Xcode project or Node/Bun needed).

### Common Commands

```sh
go tool mygo dev      # Run in hot-reload development mode
go test ./...         # Run unit tests
go build ./...        # Build all Go packages and helper CLIs
go tool mygo build    # Package Tack.app and dmg under build/darwin-arm64/
```

### Helper CLIs

```sh
go run ./cmd/icon                               # Regenerate app and menu bar icons
go run ./cmd/tisctl                             # List all input sources and highlight active one
go run ./cmd/tisctl com.apple.keylayout.ABC     # Switch to a specific input source (for debugging)
```

Runtime environment variables: `TACK_CONFIG` overrides the config file path; `TACK_DEBUG=1` enables verbose debug logging.

### Signed & Notarized Release

```sh
./scripts/release.sh --check   # Verify local signing certificate and notarization credentials
./scripts/release.sh           # Build -> Developer ID sign -> Notarize -> Staple -> Verify
```

### Project Structure

```text
main.go                         Entry point, menu bar state, TIS polling, battery loop, updater & event dispatch
settings.go                     MyGo native Settings window (Input, Gestures, Mouse, Switcher, Bluetooth, Displays, Battery, General)
internal/tis/                   purego bindings for Carbon TIS APIs
internal/gesture/               8-direction gesture recognizer, rule matching & config types
internal/ble/                   BLE auto-lock/unlock config & threshold normalization
internal/display/               Display arrangement, presets & config normalization
internal/battery/               Battery telemetry, SMC daemon, 4-step calibration & tray icon renderer
internal/updater/               GitHub Releases update checker & installer
modules/gesture/                MyGo Swift native module (CGEventTap, HUD, HID++, WindowSwitcher, BLEUnlock, DisplayManager, BluetoothDevices, KeepAwake, CleanLock, PowerUIBattery, ControlCenter)
cmd/icon/                       Icon generator CLI
cmd/tisctl/                     Input source inspection & switching CLI
resources/                      App & menu bar icon assets
scripts/                        Signing, notarization, local install & release scripts
docs/screenshots/               Screenshots for README
```

Settings are stored atomically in `~/Library/Application Support/Tack/config.json`. Your Bluetooth unlock password is stored exclusively in the macOS Keychain.

---

## Credits

- Bluetooth proximity lock/unlock design inspired by [BLEUnlock](https://github.com/ts1/BLEUnlock).
- Input method locking inspired by [InputLock](https://www.inputlock.app/).
- Backoff strategy and focus-switch handling informed by [InputSourcePro](https://github.com/runjuu/inputsourcepro).

## License

[MIT](LICENSE) © 2026 Gong Xun Hu
