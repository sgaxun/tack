# Tack

[中文](README.md) | **English**

**A lightweight, all-in-one macOS menu bar utility** — combining a **Control Center popover, Bluetooth proximity auto-lock & unlock, input method pinning, global mouse & wheel gestures, external mouse button & scroll customization, and an app & window switcher** in a single pin icon.

Built with Go and Swift ([MyGo](https://mygo.run) `v1.0.0-beta.9`) — zero cgo, zero WebView, zero Electron.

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
- **Left-click frosted-glass popover**: Displays live **Bluetooth Auto-Unlock** status (bound device, real-time RSSI, quick toggle), an **Input Method Lock** tile (click to toggle lock, click `▾` to switch input sources), a **Right-Click Gestures** toggle, plus quick links to Settings, Check for Updates, and Quit.
- **Right-click classic menu**: Keeps the full native menu as a quick fallback.

### 2. Bluetooth Proximity Auto-Lock & Auto-Unlock (BLE Unlock)
- **CoreBluetooth powered**: Modeled after `ts1/BLEUnlock`, allowing you to bind a nearby phone or watch (e.g., iPhone, Apple Watch) as a proximity beacon. Bluetooth permissions are requested lazily only when enabled or scanning.
- **Active + Passive modes**: Uses active connection `readRSSI()` polling (and reads Device Information manufacturer/model) with automatic fallback to passive scanning or battery-saving passive mode.
- **Walk away to lock, return to unlock**:
  - Configurable Lock RSSI, Unlock RSSI, Minimum Valid RSSI, Lock Delay, and No-Signal Timeout.
  - Optionally pauses playing media (`MediaRemote`), locks via screensaver, or turns off the display on lock.
  - Wakes the display on approach and, once the login prompt is ready, rapidly enters your macOS password from Keychain using 20-char batched `CGEvent` keystrokes.

### 3. Input Method Pinning
- **Zero-intrusion pinning**: Calls Carbon TIS APIs directly via `purego` (`TISCreateInputSourceList`, `TISGetInputSourceProperty`, `TISSelectInputSource`) without modifying `com.apple.HIToolbox` or system preferences.
- **Smart backoff & auto-refresh**: Applies exponential backoff (starting at 300 ms up to 4.8 s) for apps that aggressively reclaim their own input source, automatically detects newly installed input sources, and includes a dedicated settings tab.

### 4. Global Right-Click & Wheel Gestures
- **8-direction trails + wheel combos**: Supports 1–4 segment 8-direction gestures (`↑ ↓ ← → ↖ ↗ ↙ ↘`) and right-button + scroll wheel (`⇅↑` / `⇅↓`). Normal right-click context menus remain untouched below the drag threshold.
- **Translucent trail & bottom HUD**: Draws smooth translucent trails across multiple displays and fullscreen apps with a bottom-center action preview HUD, plus an animated direction preview and trail recorder in Settings.
- **Rich actions**:
  - **Keyboard shortcuts**: Built-in shortcut recorder for any key combination.
  - **Native system actions**: Quit App (bypasses "Hold ⌘Q to Quit"), Hide App / Hide Others, Minimize / Maximize / Toggle Fullscreen, Previous App, Mission Control, Lock Screen, Switch Space Left/Right, Media Play/Pause, Mute, Open Window Switcher, and more.
  - **Open App / URL / Shell Command**.
- **Per-app overrides & blacklist**: Override global gestures for specific apps or disable gestures in any app from Settings or the menu.

### 5. Mouse Button Mapping & Logitech HID++ 2.0
- **Standard mouse buttons**: Customize Middle Click, Back, and Forward buttons to trigger shortcuts, system actions, or apps/commands.
- **Logitech HID++ 2.0 takeover**: Automatically detects supported Logitech mice (e.g., MX Anywhere 3S) and diverts the top **Mode Shift** button for custom actions—no bulky vendor suite required.
- **Independent mouse scroll direction & speed**: Reverses scroll direction and adjusts speed (`0.5×`, `1.0×`, `1.5×`, `2.0×`, `3.0×`) **for external mice only**, leaving trackpad Natural Scrolling untouched.

### 6. App & Window Switcher
- **Flexible triggers**: Open or dismiss via mouse button, gesture, or global keyboard shortcut.
- **Pinned apps & drag reordering**: Pin favorite apps, drag cards to reorder, and launch unrunning pinned apps on click. The first 9 pinned apps map directly to keys `1–9`.
- **Multi-window thumbnails & per-window close**: Hovering a multi-window app expands live ScreenCaptureKit window previews with a hover `×` button to close individual windows directly, while filtering out invisible helper overlay windows.

### 7. Unified Settings & Online Auto-Update
- **Sidebar settings**: Clean sidebar covering Input Method, Gestures, Mouse & Scroll, Window Switcher, Bluetooth Unlock, and General (with full-config JSON export/import).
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
| **Accessibility** | Global gesture recognition, mouse button mapping, scroll customization, window switcher control, and typing the login password on BLE unlock. **Not required if you only use Input Method pinning.** | Required for gestures, mouse, window switcher, or BLE unlock |
| **Bluetooth** | Scanning nearby BLE devices and monitoring bound device RSSI for proximity auto-lock & unlock. | Required only for Bluetooth Unlock |
| **Input Monitoring** | Listening to and diverting the Logitech **Mode Shift** button via HID++ 2.0. | Required only for Logitech Mode Shift mapping |
| **Screen Recording** | Rendering live window thumbnail previews via ScreenCaptureKit when hovering multi-window cards. | Optional (app & window switching still works without it) |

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
main.go                         Entry point, menu bar state, TIS polling, updater & event dispatch
settings.go                     MyGo native Settings window
internal/tis/                   purego bindings for Carbon TIS APIs
internal/gesture/               8-direction gesture recognizer, rule matching & config types
internal/ble/                   BLE auto-lock/unlock config & threshold normalization
internal/updater/               GitHub Releases update checker & installer
modules/gesture/                MyGo Swift native module (CGEventTap, HUD, HID++, WindowSwitcher, BLEUnlock, ControlCenter)
cmd/icon/                       Icon generator CLI
cmd/tisctl/                     Input source inspection & switching CLI
resources/                      App & menu bar icon assets
scripts/                        Signing, notarization & release scripts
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
