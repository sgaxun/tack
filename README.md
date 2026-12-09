# Tack

**Pin one input method. Navigate with right-click gestures. Everywhere on macOS.**

Tack is a tiny macOS menu bar app that keeps your chosen input method locked and adds customizable global right-click & scroll-wheel mouse gestures with a translucent trail and center-screen HUD.

Written in Go and Swift with [MyGo](https://mygo.run) (`v1.0.0-beta.9`) — no cgo, no webview, no Electron. The menu bar shows a single pin and nothing else.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)](#requirements)

---

## The problem

macOS remembers an input method **per app**, so the moment you move around you get a mix of
ABC, Pinyin and whatever else each app last used. For people who type Chinese (or Japanese,
Korean, Vietnamese) all day, that means correcting the input method dozens of times a day.

Tack pins one source and puts it back whenever the system changes it.

| | |
| --- | --- |
| ![App icon](resources/icon.png) | A pushpin: *tack* means to pin something in place. |

## Install

Download `tack-<version>-arm64.dmg` from the [latest release](https://github.com/sgaxun/tack/releases),
open it, drag **Tack** into *Applications*, and launch it. The app is signed with a Developer ID
certificate and notarized by Apple, so it opens without Gatekeeper warnings.

Then click the pin in the menu bar and tick **锁定输入法** (Lock input method).

Requires macOS 14 or later, Apple Silicon. To build it yourself, see [Development](#development).

> The UI is in Simplified Chinese. Pull requests for a localized menu are welcome.

## How it works

macOS keeps one system-wide answer to "which input source is selected", and every app that
comes to the front restores the one it remembers. There is no public "lock" API, so Tack polls
that answer and puts it back:

```
every 120 ms, on the main thread:
    current = TISCopyCurrentKeyboardInputSource()
    if locked and current != lockedID:
        TISSelectInputSource(lockedID)
```

Details that matter, all learned the hard way:

- **Carbon's Text Input Sources API, through `purego`.** No cgo and no Accessibility permission
  is needed. `internal/tis` binds `TISCreateInputSourceList`, `TISGetInputSourceProperty` and
  `TISSelectInputSource` by `dlopen`-ing the Carbon framework.
- **`kTISProperty…` are variables, not functions.** They hold a `CFStringRef`; you must `dlsym`
  the address and dereference it. Creating a new `CFString` with the same text returns NULL for
  some of these properties.
- **TIS belongs to the main thread.** Polling in a goroutine and calling TIS there is an instant
  `SIGABRT`; Tack reads the state on the main thread through `mygo.RunOnMain`.
- **Apps that fight back.** A few apps re-apply their own source right after the switch. Tack
  detects a switch that did not hold and backs off — 300 ms, doubling to 4.8 s — instead of
  hammering the system every tick.
- **No system preferences are touched.** Tack does not write `com.apple.HIToolbox`. Quit it and
  macOS behaves exactly as before; uninstalling leaves nothing behind.

## Features

### Input Method Pinning
- **Lock** any keyboard layout or input method, from the menu.
- **Switch** sources from the same menu — picking one makes it the lock target.
- **Icon only** in the menu bar; the pin is crossed out while the lock is paused. Hover for the
  current source.
- **Live list**: install a new input method and the menu picks it up, or click *刷新输入法列表*.

### Global Right-Click & Wheel Gestures
- **Right-click stroke & wheel gestures**: draw 8-direction strokes (`↑ ↓ ← → ↖ ↗ ↙ ↘`, 1–4 segments) or hold right-click and scroll up/down (`⇅↑` / `⇅↓`). Normal right-click menus stay untouched below the drag threshold.
- **Translucent trail & center-screen HUD**: real-time stroke trail and action preview on any display or fullscreen app, plus animated directional previews in Settings.
- **Cancel anytime**: press `Esc` or pause moving (configurable idle timeout) to cancel mid-gesture.
- **3 action types**:
  - **Keyboard shortcuts** (customizable via built-in shortcut recorder)
  - **11 native macOS system actions** (Quit App bypassing "Hold ⌘Q", Hide App, Hide Others, Minimize Window, Maximize/Fill Screen, Toggle Fullscreen, Switch to Previous App, Mission Control, Lock Screen, Media Play/Pause, Mute)
  - **Open App / URL / Shell command**
- **Per-app rules & exclusions**: configure app-specific gesture overrides, or exclude apps from the menu bar or Settings (with app icons & JSON import/export).
- **Accessibility permission**: only required when mouse gestures are enabled; Tack detects permission changes live without restarting.

### General
- **Launch at login**, from the menu.
- **Light**: menu bar resident (`LSUIElement`), Settings window created on demand.

### The menu

```
已锁定：微信输入法　当前：微信输入法
────────────
✓ 锁定输入法
  锁定到 ▸
────────────
✓ 启用右键手势
  在「Finder」中禁用手势
  手势设置…
────────────
  开机自动启动
  关于 Tack
  退出
```

## Requirements

- macOS 14 or later (Apple Silicon; an Intel build needs `mygo build -platform darwin/amd64`)
- To build: Go 1.27+ — MyGo needs nothing else, no Xcode, no Bun

## Development

```sh
go tool mygo dev      # run with live reload
go test ./...         # unit tests: icon, config, path resolution
go build ./...        # compile everything, including the tools
go tool mygo build    # package Tack.app and a dmg into build/darwin-arm64/
```

Handy tools:

```sh
go run ./cmd/icon      # regenerate resources/icon.png, tray.png and tray-struck.png
go run ./cmd/tisctl    # list input sources, marking the current one
go run ./cmd/tisctl com.apple.keylayout.ABC   # select one, for debugging
```

Runtime knobs: `TACK_CONFIG` points the app at another config file, `TACK_DEBUG=1` logs every
poll tick.

### Project layout

```
main.go                         state, menu, TIS polling and gesture dispatch
settings.go                     native MyGo UI Settings window
internal/tis/tis.go             purego bindings for Carbon's TIS API
internal/gesture/               8-direction + angular recognizer, rules, import/export
modules/gesture/                MyGo Swift native module (CGEventTap, HUD, AX, media)
cmd/icon/main.go                draws the app icon and the two menu bar icons
cmd/tisctl/main.go              a small input source CLI, for debugging
mygo.json                       name, identifier, version, LSUIElement
scripts/                        signing, notarization, release
```

The configuration lives in `~/Library/Application Support/Tack/config.json`:

```json
{
  "locked": true,
  "lockedID": "com.tencent.inputmethod.wetype.pinyin"
}
```

It is written atomically (write, then rename), so an interrupted save leaves the previous
configuration intact rather than an empty one.

## Signing and distribution

| How it is signed | What someone else sees |
| --- | --- |
| ad hoc (`mygo build` without an identity) | Gatekeeper blocks it; right-click → Open, or clear the quarantine flag |
| **Developer ID + notarization** | Double-click, drag to Applications, no warnings |

`mygo build` adds `--options runtime` (hardened runtime) and a timestamp when given a real
identity; the app was tested under the hardened runtime and keeps switching input sources.

Releases are made with:

```sh
./scripts/release.sh --check   # what is missing on this Mac, and how to add it
./scripts/release.sh           # build → sign → notarize → staple → verify
```

One-time setup — a **Developer ID Application** certificate and a notarytool keychain profile:

```sh
./scripts/signing-setup.sh csr                            # private key + CSR
# upload the CSR at developer.apple.com, download the .cer
./scripts/signing-setup.sh import ~/Downloads/developerID_application.cer
xcrun notarytool store-credentials tack-notary \
  --apple-id <Apple ID> --team-id <TEAM ID> --password <app-specific password>
```

`scripts/signing-setup.sh status` shows the code signing identities in the keychain.
`scripts/release.sh` polls the notary service instead of holding one long request, so a dropped
connection does not abandon a submission.

## Limitations

- While the lock is on, switching the input method with a system shortcut is undone within a
  fraction of a second. That is the point of a lock; change the target in the menu first, or
  untick it.
- A handful of apps insist on their own source and may flicker; the back-off keeps it from
  becoming a fight.
- The lock is global. Per-app rules (like InputSourcePro) are not implemented.
- During secure keyboard input (password fields) macOS blocks source switching; Tack cannot
  override that.

## Credits

Inspired by [InputLock](https://www.inputlock.app/), which does the same thing as a paid app.
The back-off idea and the focus-switch analysis come from reading how
[InputSourcePro](https://github.com/runjuu/inputsourcepro) approaches source switching.

## License

[MIT](LICENSE) © 2026 Gong Xun Hu
