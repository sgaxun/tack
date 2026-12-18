# Tack

[中文](README.md) | **English**

**A lightweight, all-in-one macOS menu bar utility** — combining a **Control Center popover, multi-display & brightness management, battery charge limit & calibration, Bluetooth device battery & proximity auto-unlock, input method pinning, per-app switching & HUD, global mouse & wheel gestures, external mouse button & scroll customization, app & window switcher, and Screen Clean / Keyboard Lock** in a single pin icon.

Built with Go and Swift ([MyGo](https://mygo.run) `v1.0.0-beta.9`) — zero cgo, zero WebView, zero Electron (optionally switching the menu bar pin to a compact inside-pill battery indicator).

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)](#system-requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange.svg)](#system-requirements)

---

| | |
| --- | --- |
| <img src="resources/icon.png" alt="Tack icon" width="72" /> | **Tack** means "pushpin" — pin your preferred input source in place while keeping Bluetooth auto-unlock, mouse gestures, scroll tuning, and window switching right at your fingertips. |

---

## Screenshots

### Control Center & System Monitor
Click the menu bar pin to toggle Bluetooth Unlock, pin/switch input sources, enable gestures, or switch to System Monitor for CPU/memory pressure and process controls:

<p align="center">
  <img src="docs/screenshots/control-center.png" alt="Control Center Popover" width="300" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="docs/screenshots/system-monitor.png" alt="System Monitor Popover" width="300" />
</p>

### Input Method (3 Modes & Switch HUD)
Switch between Off, Global Lock, and Per-App Rules with a shared default source (or keep current), auto-memory for unconfigured apps, and a non-activating icon + short-name switch HUD:

![Input Method Settings & Switch HUD](docs/screenshots/settings-input.png)

### App & Window Switcher
Two switcher styles, both supporting live multi-window hover previews and single-window close:

- **Fixed Grid Panel**: Pin favorite apps, drag to reorder, jump with `1–9`, and launch unrunning pinned apps on click.

![Fixed Grid Window Switcher](docs/screenshots/window-switcher-grid.png)

- **Compact Horizontal Bar**: Ordered by most recently used — tap to quick-switch to the previous app, or hold and press `Tab / ⇧Tab` and release to switch.

![Compact Horizontal Window Switcher](docs/screenshots/window-switcher.png)

### Right-Click Gestures (Animated Trail)
Animated gesture previews, live trail recorder, and per-app rules:

![Gesture Settings Demo](docs/screenshots/settings-gestures.gif)

### Window Layout (Live Demo)
Hover any option on the left to preview the top layout bar, edge snapping, shake-to-focus, and Dock previews:

![Window Layout Live Demo](docs/screenshots/settings-layout.gif)

<details>
<summary>More Settings (Mouse & Scroll / Screenshots & Pins / Bluetooth)</summary>

#### Mouse & Scroll
Per-device external mouse scroll tuning, button mapping, and Logitech HID++ 2.0 support:

![Mouse & Scroll Settings](docs/screenshots/settings-mouse.png)

#### Screenshots & Pins
Customize double-left, single-right, and double-right click actions alongside pins and the shelf:

![Screenshot & Pin Settings](docs/screenshots/settings-capture.png)

#### Bluetooth & Auto-Unlock
Monitor device batteries, view connection HUDs, and bind nearby BLE devices for proximity lock/unlock:

![Bluetooth Unlock Settings](docs/screenshots/settings-ble.png)

</details>

---

## Features

### 1. Control Center-Style Menu Bar Popover
- **Left-click frosted-glass popover**: Displays **display brightness/volume & visual toggles** (Dark Mode, Night Shift, True Tone, Auto-Brightness, Keyboard Backlight), **Bluetooth device batteries & one-click connect**, **battery status & Top-Up**, **Bluetooth Auto-Unlock**, **Input Method** (shows current mode & active source; click to toggle on/off using the last active mode, or click `▾` to switch modes and active source), **Right-Click Gestures**, **Keep Awake** (with duration & mode presets), and **Screen Clean & Keyboard Lock**, plus Settings, Check for Updates, and Quit.
- **Menu bar builder & Control Center layout**: Customize 11 live items (app icon, battery icon, percentage, network speed, CPU/RAM/GPU/disk usage, CPU/GPU temps, fan RPM) with compact 2-row mode, `1s / 2s / 5s` refresh intervals, optional hidden icon + global hotkey summon, and drag-and-drop live preview; reorder or hide Control Center sections in Settings.

### 2. Display Management & Visual Controls
- **Arrangement, main display & presets**: Reorder displays (with real wallpaper previews), toggle main/enabled displays, save and apply multi-monitor scene presets, and auto-disconnect the built-in display when an external monitor is active.
- **Native / DDC / software brightness & volume**: Adjust brightness and volume across built-in and external monitors (DDC/CI with software fallback), sync external brightness with the built-in display, and route brightness keys (`Mouse` / `All` / `Built-in`).
- **Resolution, refresh rate & quick toggles**: Switch HiDPI resolutions/refresh rates, toggle Dark Mode, Night Shift, True Tone, Auto-Brightness, and bind a global hotkey to toggle Mac keyboard backlighting.

### 3. Battery Charge Limit, Calibration & Menu Bar Battery Icon
- **Native charge limit (off by default)**: On macOS 26.4+/27+, enforces `80% / 85% / 90% / 95% / 100%` charge limits via `PowerUI`, with one-click **Top Up to 100%**, **Sailing Mode** (e.g., resume below 75%), and **Auto Discharge**.
- **4-step battery calibration & reminders**: Automates `Charge to 100% -> Discharge to 10%/15%/20% -> Charge to 100% & hold 30 min -> Discharge to limit`, automatically engaging Keep Awake and recording the last calibration date, with optional periodic reminders (14 / 30 / 60 days).
- **MagSafe LED control**: Set the MagSafe charger LED to system default, auto status-linked, solid green/amber, or off.
- **Native background helper (Touch ID approval)**: Registers an `SMAppService.daemon` (`CHIE`) helper through macOS Login Items & Extensions (Touch ID / Apple Watch supported, no AppleScript warning, auto-cleaned on app removal).
- **Compact inside-pill menu bar icon**: Choose between `App Icon Only`, `Battery Icon + Percentage`, or `App Icon + Percentage`; renders `80⚡` (charging), `80🔌` (paused at limit), `80↓` (discharging), and `80` (on battery) inside a compact template pill.
- **Control Center customization**: Toggle visibility and reorder cards in Control Center from Settings → 菜单栏.

### 4. Bluetooth Device Batteries & Proximity Auto-Unlock (BLE Unlock)
- **Device battery monitor & audio switch**: View connected device batteries (including AirPods L/R/Case), hide unused devices, connect/disconnect or switch audio output in one click, with animated connect HUDs (previewable) and low-battery alerts.
- **CoreBluetooth proximity lock/unlock (multi-beacon & Wi-Fi safe zones)**: Bind multiple nearby devices (e.g., iPhone + Apple Watch) with selectable lock policies (**Any Present Leaves** with stationary-device unlock guard, **Primary Device Only**, or **All Devices Away**), define safe Wi-Fi SSIDs where auto-lock on departure is paused, and trigger **Lock Screen Now**.
- **Active + Passive modes & fast unlock**: Polls `readRSSI()` with passive fallback, configurable RSSI thresholds/timeouts, optional media pause/screensaver/display-off on lock, **Wake Without Unlock**, and 20-char batched `CGEvent` Keychain unlock.

### 5. Input Method Pinning & Per-App Switching
- **Three mutually exclusive modes**: Choose between **Off**, **Global Lock**, and **Per-App Rules** (backward compatible with legacy `locked` configs).
  - **Global Lock**: Continuously enforces the target input source with settle bursts and exponential backoff (300 ms up to 4.8 s) for apps that aggressively reclaim their own source, suppressing transient HUD flicker during snap-back.
  - **Per-App Rules**: Switches only when the frontmost app changes, using a 3-tier priority: **fixed app rule → auto-remembered last input source** (optional toggle for unconfigured apps, enabled by default) **→ shared default input source** (or **Don't Switch** to keep the current source without clearing the saved default). Manual switching within the same app is never pulled back.
- **Control Center & tray menu**: The main tile displays the current mode and active input source (click to toggle on/off using the last active mode). The dropdown and tray menu let you switch between the 3 modes and change the active source; in **Per-App Rules** mode, switching from the menu or Control Center changes only the current source and updates memory for unconfigured apps without overwriting the shared default.
- **Input-switch HUD**: A borderless, non-activating frosted-glass `NSPanel` overlay that never steals focus and respects macOS Reduce Motion. Displays the native macOS input source icon with a concise short name (cursor-side) or the icon with its full name (bottom-center pill)—never a misleading generic CN/EN badge, since TIS does not expose internal Shift CN/EN state. Supports configurable trigger (**App Switch Only** / **Every Change**), position (**Near Cursor** / **Bottom of Screen**), and an instant **Preview** button.
- **Zero-intrusion & auto-refresh**: Calls Carbon TIS APIs directly via `purego` (`TISCreateInputSourceList`, `TISGetInputSourceProperty`, `TISSelectInputSource`) without modifying `com.apple.HIToolbox` or system preferences, and automatically detects newly installed input sources.

### 6. Global Right-Click & Wheel Gestures
- **8-direction trails + wheel combos**: Supports 1–4 segment 8-direction gestures (`↑ ↓ ← → ↖ ↗ ↙ ↘`) and right-button + scroll wheel (`⇅↑` / `⇅↓`). Normal right-click context menus remain untouched below the drag threshold.
- **Translucent trail & bottom HUD**: Draws smooth translucent trails across multiple displays and fullscreen apps (with customizable color, width, and idle auto-cancel timeout) with a bottom-center action preview HUD, plus an animated direction preview and trail recorder in Settings.
- **Rich actions**:
  - **Keyboard shortcuts**: Built-in shortcut recorder for any key combination.
  - **Native system actions**: Quit App (bypasses "Hold ⌘Q to Quit"), Hide App / Hide Others, Minimize / Maximize / Toggle Fullscreen, Previous App, Mission Control, Lock Screen, Switch Space Left/Right, Media Play/Pause, Mute, Open Window Switcher, **Screen Clean**, **Lock Keyboard**, and more.
  - **Open App / URL / Shell Command**.
- **Per-app overrides & blacklist**: Override global gestures for specific apps or disable gestures in any app from Settings or the menu.

### 7. Mouse Button Mapping & Logitech HID++ 2.0
- **Standard mouse buttons**: Customize Middle Click, Back, Forward, and extended HID buttons (`button 5–31`) to trigger shortcuts, system actions, or apps/commands, with per-mouse profiles.
- **Logitech HID++ 2.0 takeover**: Automatically detects supported Logitech mice (e.g., MX Anywhere 3S) and diverts **Mode Shift** (`0x00C4`), **Thumb Gesture** (`0x00C3`), **DPI** (`0x00FD`), and **Easy-Switch** (`0x00D7`) buttons for custom actions—no bulky vendor suite required.
- **Independent mouse scroll direction, speed & smooth scrolling**: Reverses scroll direction, adjusts speed (`0.5×`–`3.0×`), and interpolates discrete wheel steps into smooth pixel-level scrolling **for external mice only**, leaving trackpad Natural Scrolling untouched.
- **Per-keyboard native remapping & Hold-Key Combos**: Configure zero-permission `IOHIDUserDevice` key remaps (with `HHKB Backspace`, `Caps→Ctrl`, `Caps→Esc`, `Win↔Mac` presets) and hold-key combos with optional auto-repeat (e.g., `Space + H/J/K/L`) per physical keyboard, with app exclusions and `100–500 ms` overlap threshold.

### 8. App & Window Switcher
- **Flexible triggers & styles**: Open or dismiss via mouse button, gesture, or global keyboard shortcut, with both a **Fixed Grid Panel** and a **Compact Horizontal MRU Bar**.
- **Pinned apps, unread badges & drag reordering**: Pin favorite apps, sync Dock unread badges, drag cards/running apps to reorder, and launch unrunning pinned apps on click. The first 9 pinned apps map directly to keys `1–9`.
- **Multi-window thumbnails & per-window close**: Hovering a multi-window app expands live ScreenCaptureKit window previews with a hover `×` button to close individual windows directly, while filtering out invisible helper overlay windows.

### 9. Window Layout
- Features in Settings → Window Layout start disabled and use Accessibility permission. Hover over a switch to see its demo.
- **Shake** a window horizontally by its title bar to hide other visible apps. Shake again or turn the feature off to restore them. Other windows of the same app stay visible.
- **Dock preview** shows windows when you hover over a Dock icon. Click a window to switch or × to close. Without Screen Recording permission, the panel lists titles.
- **Quick close in Mission Control** lets you hover over a window and click × or press ⌘W to close it, or ⌘Q to quit its app normally. It relies on macOS exposing the overview through Accessibility and requires a unique window match.
- Drag a window onto the palette to preview halves, quarters, thirds, two-thirds, maximize, center or restore. Release to apply or press Esc to cancel snapping. Turn on window spacing to leave a gap between tiles.
- Drag to a side for half the screen, the top to maximize, the bottom for the lower half, or a corner for a quarter. Clicking the active app’s Dock icon again minimizes its focused window. The layout exclusion list also applies to Dock clicks.
- Bind standalone global shortcuts directly in Settings → Window Layout, or assign layout/display/restore actions to mouse gestures, mouse buttons, or hold-key combos. Displays cycle from left to right and then top to bottom within a column. Restore returns a window to its original frame before the first layout in a sequence. History lasts for the current session.

### 10. Screen Clean, Keyboard Lock & Keep Awake
- **Screen Clean mode**: Covers all displays with a pure-black overlay, hides the cursor, and blocks all keyboard and mouse input for safe wiping; exit via custom shortcut, **long-press `Esc` (1.5s)**, or **`Control + Option + Esc`**.
- **Keyboard Lock mode**: Blocks keyboard and media/brightness/volume keys while keeping mouse input active so you can click **Unlock** on the top floating pill (or exit via shortcut / long-press `Esc` 1.5s).
- **Keep Awake**: One-click prevent system/display sleep from Control Center with preset durations (`Indefinite / 1h / 2h / 4h`).

### 11. Unified Settings & Online Auto-Update
- The sidebar includes Input Method, Keyboard, Gestures, Mouse & Scroll, Window Switcher, Window Layout, Capture & Pins, Bluetooth, Displays, Battery, Menu Bar, and General (featuring a **Global Shortcuts Overview & Conflict Detector** plus full-config JSON export/import).
- **Online updates**: Built-in **GitHub Releases** updater with Developer ID signature and Apple notarization verification.

### 12. Screenshots and pins
- Start from Control Center or the tray menu. Assign shortcuts in Settings → 截图与贴图. Drag a region, click a window or press F for the current display. Return before selection saves and copies the current display.
- Press `R`, `O`, `L`, `A`, `B`, `H`, `T`, `1`, `M`, or `E` for rectangle, ellipse, line, arrow, pen, highlighter, text, counter, mosaic, or eraser. Copy and close with ⌘C, save with Space or ⌘S, or pin with P or ⌘P. The More menu lets you copy and keep editing or choose a name and location with Save As. Double-click or Return on a selection copies by default. The default save folder is `~/Pictures/Tack`.
- For long pages, select a region on one display and scroll vertically or horizontally. Choose Annotate to edit or Finish to run the configured actions. Automatic scrolling under More falls back to manual without Accessibility permission. Images are limited to 64 million pixels and 65,535 pixels along the scrolling axis.
- Drag pins to move, scroll to zoom, or hold Command while scrolling to adjust opacity. Swap the two gestures in Settings. Press S to toggle thumbnail size or Z for original size. Right-click to rotate or flip. Option-click to restore mouse input on a click-through pin, or unlock all pins from the menu bar; optionally restore pins on relaunch and toggle crosshair/magnifier/cursor/border/shadow/sound.
- The temporary shelf is off by default on new installations. Choose hanging, compact or preview mode to enable it. Compact and preview shelves can dock in any corner, with the top right as the default. Drag a single preview directly or hover to reveal its controls. Command-click or Shift-click to drag several images together (with optional remove-on-drop, 1–50 capacity, and auto-clean duration). Older images can be evicted to limit memory. Disabling the shelf or quitting clears its contents.
- Scan QR codes and recognize text (OCR via macOS Vision) locally from a selection, clipboard image (directly), pin, or shelf. Compare the result with the image, edit the text, rescan, or choose a copy format / auto-copy option.

> See [ROADMAP.md](ROADMAP.md) for upcoming planned features.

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
| **Accessibility** | Global gesture recognition, mouse button mapping, scroll customization, window switcher control, Screen Clean / Keyboard Lock, and typing the login password on BLE unlock. **Not required if you only use Input Method features.** | Required for gestures, mouse, window switcher, clean/lock, or BLE unlock |
| **Bluetooth** | Scanning nearby BLE devices and monitoring device batteries and RSSI for proximity auto-unlock. | Required only for Bluetooth Unlock or battery monitor |
| **Location Services** | Only used to read the current Wi-Fi SSID to determine whether BLE auto-lock is in a safe zone (never collects or uploads location). | Required only for BLE Wi-Fi safe zones |
| **Input Monitoring** | Listening to and diverting Logitech HID++ 2.0 special buttons (Mode Shift, Thumb Gesture, etc.). | Required only for Logitech HID++ button mapping |
| **Screen Recording** | Screenshots, scrolling capture, on-screen QR codes and live window previews. | Required for screen capture. Clipboard images work without it. |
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
./scripts/deploy-site.sh       # Check, build, and deploy website locally to Cloudflare Pages
```

### Project Structure

```text
main.go                         Entry point, menu bar state, TIS polling, battery loop, updater & event dispatch
app_input.go                    Input method mode dispatch, per-app rules/memory & TIS enforcement
settings.go                     MyGo native Settings window (Input, Gestures, Mouse, Switcher, Bluetooth, Displays, Battery, General)
settings_input.go               Input method settings view (mode, default, app rules & HUD)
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
