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
    eyebrow: 'v0.18.1 · Cross-Space & Fullscreen Window Switching & Previews',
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
        { text: 'multi-display DDC controls, Bluetooth batteries, 3-mode input switching, Keep Awake, and Screen Clean / Keyboard Lock', strong: true },
        { text: '—with global hotkey summon and customizable card order.' },
      ],
      fit: 'popover',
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
        { text: 'P/E core CPU curves, memory pressure (App/Wired/Compressed), fan RPM, and per-core process load', strong: true },
        { text: '—hover any app to quit or ⌥-click to force quit.' },
      ],
      fit: 'popover',
      tone: 'indigo',
    },
    {
      slot: 'display',
      kicker: 'Display',
      title: 'Multi-display control, all in one place.',
      body: [
        { text: 'Visual display arrangement with real wallpapers, main display switching, one-click disconnect, ' },
        { text: 'auto-disconnect built-in screen, scene presets, and DDC/CI brightness & volume', strong: true },
        { text: '—plus brightness key routing, HiDPI/refresh rate switching, and a keyboard backlight hotkey.' },
      ],
      tone: 'teal',
    },
    {
      slot: 'window-layout',
      kicker: 'Windows & Layout',
      title: 'Switch fast. Snap clean.',
      body: [
        { text: 'Pinned app grid (1–9 jump keys, live multi-window previews, Dock unread badges) and compact MRU switcher bar; ' },
        { text: 'top layout bar, edge snapping, gaps, cross-display moves, shake-to-focus, and Dock previews', strong: true },
        { text: ' with standalone hotkeys and restore.' },
      ],
      animatedHint: true,
      tone: 'blue',
    },
    {
      slot: 'gestures',
      kicker: 'Right-Click Gestures',
      title: 'Draw a stroke. Trigger anything.',
      body: [
        { text: 'Hold right-click for 8-direction trails or wheel combos without breaking native context menus; supports ' },
        { text: 'per-app rules, idle auto-cancel, custom trail color & width', strong: true },
        { text: ', bypassing hold-⌘Q confirmation, and running apps/URLs/commands.' },
      ],
      animatedHint: true,
      tone: 'indigo',
    },
    {
      slot: 'keyboard-mouse',
      kicker: 'Keyboard & Mouse',
      title: 'Per-device remaps. Effortless scroll.',
      body: [
        { text: 'Zero-permission per-keyboard remapping (HHKB, Caps→Ctrl/Esc, Win↔Mac presets) and ' },
        { text: 'HoldCombo auto-repeat shortcuts, per-mouse scroll speed (0.5×–3.0×), and pixel-smooth scrolling', strong: true },
        { text: '; remaps middle, side, extended HID buttons, and Logitech HID++ 2.0 controls.' },
      ],
      tone: 'teal',
    },
    {
      slot: 'capture',
      kicker: 'Capture & Pins',
      title: 'Snap, annotate, pin to screen.',
      body: [
        { text: 'Two-row annotations and corner rounding with ' },
        { text: '64 MP auto/manual scroll capture, click-through/restorable pins, 3-mode drag shelf, and local Vision OCR/QR', strong: true },
        { text: ' (including direct clipboard recognition).' },
      ],
      animatedHint: true,
      tone: 'violet',
    },
    {
      slot: 'battery-ble',
      kicker: 'Battery & Unlock',
      title: 'Walk up to unlock. Cap at 80%.',
      body: [
        { text: 'AirPods L/R/case battery, audio output switch, and low-battery alerts; multi-beacon BLE lock/unlock with Wi-Fi safe zones and wake-only mode; ' },
        { text: '80%–100% PowerUI charge limits, Sailing Mode, MagSafe LED control, and 4-step calibration', strong: true },
        { text: ' on macOS 26.4+.' },
      ],
      tone: 'blue',
    },
  ],
  gallery: {
    title: 'Thoughtful down to the details.',
    sub: 'No steep learning curve. Ready out of the box.',
    items: [
      {
        slot: 'menubar',
        caption: 'Menu bar builder: 11 metrics, 1s/2s/5s intervals, compact rows, hide icon & hotkey summon',
        tone: 'blue',
      },
      {
        slot: 'settings',
        caption: '12 native settings tabs: light/dark appearance, global shortcut conflict check & JSON import/export',
        tone: 'indigo',
      },
    ],
  },
  allFeatures: {
    title: 'All 12 Modules at a Glance',
    sub: 'Aligned directly with Tack’s 12 native settings tabs and underlying capabilities.',
    groups: [
      {
        title: 'Input Method',
        items: [
          '3 mutually exclusive modes: Off, Global Lock, and Per-App Rules',
          'Priority: fixed rule → auto-memory → shared default (or keep current)',
          'Non-activating icon + short-name HUD with trigger & position options',
          'Zero-intrusion Carbon TIS API without modifying system plists',
        ],
      },
      {
        title: 'Keyboard',
        items: [
          'Zero-permission IOHIDUserDevice per-keyboard key remapping',
          '4 presets: HHKB Backspace swap, Caps→Ctrl, Caps→Esc, Win↔Mac',
          'HoldCombo hold-key shortcuts with auto-repeat & 100–500ms threshold',
          'Per-app exclusion list to pause HoldCombo where needed',
        ],
      },
      {
        title: 'Right-Click Gestures',
        items: [
          '1–4 segment 8-direction trails & right-click wheel combos',
          'Zero impact on native context menus, with idle cancel timeout',
          'Per-app override rules, exclusions & custom trail color/width',
          'Shortcuts, apps/URLs/shell commands & 35+ native system actions',
        ],
      },
      {
        title: 'Mouse & Scroll',
        items: [
          'Per-mouse scroll reverse, 0.5×–3.0× speed & pixel-smooth scrolling',
          'Leaves trackpad natural scrolling & gestures completely untouched',
          'Customize middle, side & extended HID buttons (button 5–31)',
          'Logitech HID++ 2.0 divert (Mode Shift, Thumb Gesture, DPI, Easy-Switch)',
        ],
      },
      {
        title: 'Window Switcher',
        items: [
          'Pinned grid (1–9 jump keys, drag reorder, click-to-launch)',
          'Compact horizontal MRU bar (hold Tab/⇧Tab and release to switch)',
          'Hover multi-window live thumbnails & single-window close button',
          'Syncs Dock unread badges & supports dragging running app order',
          'Filter by current display & active Space with split badges (e.g. 1/2) & previews',
        ],
      },
      {
        title: 'Window Layout',
        items: [
          'Top layout bar & screen-edge snapping (halves, quarters, thirds, center)',
          'Window gaps, cross-display move, standalone hotkeys & size restore',
          'Shake title bar to focus current app (shake again to restore)',
          'Dock hover previews, click-to-minimize & Mission Control enhancements',
        ],
      },
      {
        title: 'Capture & Pins',
        items: [
          'Two-row annotations, corner rounding & custom left/right mouse actions',
          '64 MP auto/manual scrolling capture',
          'Floating pins (zoom, opacity, rotate/flip, click-through & restore)',
          '3-mode drag shelf, local Vision OCR & QR (including clipboard direct scan)',
        ],
      },
      {
        title: 'Bluetooth',
        items: [
          'Battery levels (incl. AirPods L/R & case) and hide unused devices',
          'One-click connect/disconnect, audio output switch, HUD & low-battery alert',
          'Multi-beacon (iPhone + Watch) proximity unlock & 3 lock strategies',
          'Wi-Fi safe zones, wake-without-unlock & Keychain password typing',
        ],
      },
      {
        title: 'Display',
        items: [
          'Visual arrangement with real wallpapers, main display & disconnect',
          'Auto-disconnect built-in screen & save/apply multi-display presets',
          'DDC/CI brightness/volume, software dimming & brightness sync',
          'Brightness key routing (mouse/all/built-in), HiDPI & backlight hotkey',
        ],
      },
      {
        title: 'Battery',
        items: [
          'Native macOS 26.4+ PowerUI 80%–100% charge limits & Top-Up',
          'Sailing Mode, auto-discharge & Touch ID SMAppService helper daemon',
          '4-step calibration (with Keep Awake) & 14/30/60-day reminders',
          'MagSafe LED auto-sync, solid green/amber, or off control',
        ],
      },
      {
        title: 'Menu Bar',
        items: [
          'Mix & match 11 metrics (icon, battery, %, network, CPU/RAM/GPU/disk/temps/fan)',
          'Compact 2-row mode, 1s/2s/5s refresh, drag reorder & zoom preview',
          'Hide menu bar icon completely & summon Control Center via global hotkey',
          'Customize Control Center section order/visibility & dual-panel clicks',
        ],
      },
      {
        title: 'General & Utilities',
        items: [
          'Screen Clean black overlay blocking all input (hold Esc to exit)',
          'Keyboard Lock blocking keys/media keys while keeping mouse active',
          'Keep Awake timer (1h/2h/4h/unlimited) & display/system modes',
          'Global shortcut conflict overview, full JSON backup & signed auto-updates',
        ],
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
        a: 'Permissions are strictly on demand. Input Method Switching & HUD and per-keyboard HID remapping need zero permissions. Accessibility is only requested for gestures, mouse/HoldCombo tuning, window controls, and typing Keychain passwords on unlock. Screen Recording is only for region/scroll capture and window thumbnails (clipboard pins and clipboard OCR/QR need none). Input Monitoring is only for Logitech HID++ 2.0. Bluetooth is for proximity unlock & battery levels, Location Services is only for reading Wi-Fi SSID in safe zones, and the SMAppService daemon is only for battery discharge & calibration.',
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
