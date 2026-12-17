import type { SiteCopy } from './types';

export const enCopy: SiteCopy = {
  lang: 'en',
  meta: {
    title: 'Tack — One pin. Everything Mac.',
    description:
      'Open-source, free, pure-native macOS menu bar utility. Control Center, System Monitor, per-app input switching & HUD, window switcher & layout, global mouse gestures, capture with OCR, battery care, and BLE unlock in 8.2 MB.',
  },
  nav: {
    features: 'Features',
    more: 'Native',
    install: 'Install',
    faq: 'FAQ',
    download: 'Download',
    altLangLabel: '中文',
  },
  hero: {
    eyebrow: 'v0.15.0 · Now with Per-App Input & HUD',
    title: 'Tack',
    lede: [
      { text: 'Twelve everyday Mac utilities distilled into one menu bar pin. ' },
      { text: 'No cluttered icons, no Electron bloat', strong: true },
      { text: '—just native macOS speed.' },
    ],
    primaryCta: 'Download Free',
    ghostCta: 'View on GitHub ›',
    metaSuffix: 'Apple Silicon · macOS 14+ · Apple Notarized',
    beforeLabel: 'Before',
    afterLabel: 'Tack',
    replayLabel: 'Replay',
  },
  featuresHeader: {
    title: 'Simplicity is the fastest workflow.',
    sub: [
      { text: 'From display brightness to window snapping, from right-click trails to offline OCR—' },
      { text: 'there when you reach for it, invisible when you don’t.', strong: true },
    ],
  },
  featureRows: [
    {
      slot: 'control-center',
      kicker: 'Control Center',
      title: 'Every toggle, one click away.',
      body: [
        { text: 'Left-click the pin for a frosted popover with ' },
        { text: 'multi-display DDC brightness, Bluetooth batteries, 3-mode input switching, and Keep Awake', strong: true },
        { text: '—with global lock, per-app auto-memory, and customizable card order.' },
      ],
      tone: 'blue',
    },
    {
      slot: 'input-method',
      kicker: 'Input Method',
      title: 'Switch apps. Keep the right input.',
      body: [
        { text: 'Three mutually exclusive modes — Off, Global Lock, and Per-App Rules — resolved by ' },
        { text: 'fixed rule → auto-memory → shared default (or keep current)', strong: true },
        { text: '. Manual switches stay put, paired with a non-activating icon + short-name HUD.' },
      ],
      tone: 'violet',
    },
    {
      slot: 'system-monitor',
      kicker: 'System Monitor',
      title: 'Vitals on a right-click.',
      body: [
        { text: 'Right-click to inspect ' },
        { text: 'P/E core CPU curves, memory pressure, fan RPM, and per-core process load', strong: true },
        { text: '—hover any app to quit or ⌥-click to force quit.' },
      ],
      tone: 'indigo',
    },
    {
      slot: 'window-layout',
      kicker: 'Windows & Layout',
      title: 'Switch fast. Snap clean.',
      body: [
        { text: 'Jump to pinned apps with keys 1–9 and live window thumbnails, or drag to the ' },
        { text: 'top layout island and screen edges', strong: true },
        { text: ' for halves, thirds, corners, and center.' },
      ],
      animatedHint: true,
      tone: 'teal',
    },
    {
      slot: 'gestures',
      kicker: 'Gestures & Input',
      title: 'One flick. Instant action.',
      body: [
        { text: 'Draw 8-direction right-click trails without breaking context menus. Tune external mouse ' },
        { text: 'direction and pixel-smooth scrolling', strong: true },
        { text: ' while leaving your trackpad untouched.' },
      ],
      animatedHint: true,
      tone: 'blue',
    },
    {
      slot: 'capture',
      kicker: 'Capture & Pins',
      title: 'Snap, mark, pin, and read.',
      body: [
        { text: 'Vector annotations with live corner radius, ' },
        { text: '64 MP scroll stitching, floating desktop pins, and offline Vision OCR', strong: true },
        { text: ' for text and QR codes.' },
      ],
      animatedHint: true,
      tone: 'violet',
    },
    {
      slot: 'battery-ble',
      kicker: 'Battery & Unlock',
      title: 'Walk up to unlock. Cap at 80%.',
      body: [
        { text: 'Pair iPhone and Apple Watch with Wi-Fi safe zones and Keychain fast unlock; enforce ' },
        { text: '80% charge limits, Sailing Mode, and 4-step calibration', strong: true },
        { text: ' on macOS 26.4+.' },
      ],
      tone: 'teal',
    },
  ],
  gallery: {
    title: 'Thoughtful down to the details.',
    sub: 'No steep learning curve. Ready out of the box.',
    items: [
      {
        slot: 'menubar',
        caption: 'Customizable menu bar layout with compact 80⚡ inside-pill battery',
        tone: 'blue',
      },
      {
        slot: 'settings',
        caption: 'Unified settings with light/dark appearance & global shortcut conflict check',
        tone: 'indigo',
      },
    ],
  },
  more: {
    title: 'Feels built into macOS.',
    sub: [
      { text: 'Compiled natively with Go and Swift—' },
      { text: 'zero WebView, zero cgo, zero telemetry', strong: true },
      { text: ', with atomic local configuration.' },
    ],
    tiles: [
      {
        icon: 'bolt',
        title: 'Pure Native & Light',
        desc: 'A tiny single-digit MB arm64 disk image—instant startup and negligible overhead.',
      },
      {
        icon: 'shield',
        title: 'On-Demand Permissions',
        desc: 'Unused modules never prompt. BLE unlock credentials stay encrypted in macOS Keychain.',
      },
      {
        icon: 'check',
        title: 'Apple Notarized Updates',
        desc: 'Signed with Developer ID, notarized by Apple, and verified on every in-app update.',
      },
    ],
    chips: [
      'Per-App Input Auto-Memory',
      'Input Switch HUD',
      'Logitech HID++ 2.0',
      'Per-Keyboard HoldCombo',
      'Drag Shelf',
      'Screen Clean Blackout',
      'Keyboard Lock',
      'Keep Awake Timer',
      'Shake to Focus',
      'Dock Hover Preview',
      'Mission Control Actions',
      'MagSafe LED Control',
      'Desktop Mac Adaptation',
    ],
    note: 'Requires macOS 14.0 (Sonoma) or later · Apple Silicon native; Intel Macs can build from source.',
  },
  install: {
    title: 'Ready in a minute.',
    sub: 'Signed and notarized. Drag to Applications and launch.',
    steps: [
      {
        num: '1',
        title: 'Download',
        desc: 'Grab the latest tack-arm64.dmg release.',
      },
      {
        num: '2',
        title: 'Drag to Applications',
        desc: 'Open the disk image and drop Tack into Applications.',
      },
      {
        num: '3',
        title: 'Click the Pin',
        desc: 'Enable only the modules you want in your workflow.',
      },
    ],
    sourceLabel: 'Intel Mac / Build from Source',
    sourceCmd: 'git clone https://github.com/sgaxun/tack.git && cd tack && go tool mygo build -platform darwin/amd64',
    copyBtn: 'Copy',
    copiedBtn: 'Copied',
  },
  faq: {
    title: 'Frequently Asked Questions',
    items: [
      {
        q: 'Which permissions does Tack ask for, and are they required?',
        a: 'Permissions are strictly on demand. Input Method Switching & HUD need zero permissions. Accessibility is only requested for gestures, mouse/keyboard tuning, window controls, and typing Keychain passwords on unlock. Screen Recording is only for region/scroll capture and window thumbnails (clipboard pins need none). Input Monitoring is only for Logitech HID++ 2.0, and the SMAppService daemon is only for battery discharge & calibration.',
      },
      {
        q: 'What macOS versions and Macs are supported?',
        a: 'Tack requires macOS 14.0 (Sonoma) or later. Prebuilt notarized releases target Apple Silicon (arm64). Intel Macs can build from source with Go 1.27+ using go tool mygo build -platform darwin/amd64.',
      },
      {
        q: 'Does the 80% battery limit work on every Mac?',
        a: 'Native PowerUI charge limits (80%–100%) require macOS 26.4+ / 27+ on Mac notebooks. On desktop Macs (Mac mini, Mac Studio, iMac), Tack automatically hides battery sections.',
      },
      {
        q: 'Does Input Method Switching modify system plists?',
        a: 'No. Tack uses purego to call Carbon TIS APIs directly in memory (supporting Off, Global Lock, and Per-App Rules with auto-memory and a native icon + short-name HUD) without touching com.apple.HIToolbox. Quitting or removing Tack leaves your system completely untouched.',
      },
      {
        q: 'What is on the Roadmap?',
        a: 'Planned additions in ROADMAP.md include per-app mouse button rules and native clipboard history with one-click Pin & OCR.',
      },
    ],
  },
  footer: {
    left: 'MIT License © 2026 Gong Xun Hu · Built with Go & Swift',
    links: {
      github: 'GitHub',
      releases: 'Releases',
      roadmap: 'Roadmap',
      readme: 'Documentation',
    },
  },
};
