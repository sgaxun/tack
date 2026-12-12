# Design System: Tack

## 1. Visual Theme & Atmosphere
Restrained macOS native utility cockpit (**Daily App Balanced**, density 5/10). Dark-first charcoal surfaces with single-layer containers, 1px hairline dividers, and generous negative space. The interface prioritizes scannability, zero visual noise, and direct manipulation over decorative chrome or card-in-card nesting.

## 2. Color Palette & Roles
- **Canvas Charcoal** (`#1E1E20`) — Primary window and navigation background
- **Elevated Surface** (`#262629`) — Single-layer section container fill (`s.Palette.Surface`)
- **Subtle Hover** (`#2E2E32`) — Interactive list row and pill hover state (`s.Palette.SurfaceHover`)
- **Crisp Ink** (`#F4F4F5`) — Primary titles, active labels, and key mappings (`s.Palette.Text`)
- **Muted Slate** (`#9A9AA2`) — Subtitles, device transport metadata, and secondary labels (`s.Palette.TextMuted`)
- **Hairline Divider** (`rgba(255, 255, 255, 0.08)`) — 1px structural horizontal/vertical separators replacing nested card borders (`s.Palette.Border`)
- **Calibrated Accent** (`#38BDF8` Sky Blue, tint `rgba(56, 189, 248, 0.14)`) — Single accent for active selections, target pills, and primary focus (`s.Palette.Accent`)
- **Toggle Active** (`#34C759`) — Native macOS Switch ON state, reserved strictly for boolean switches

## 3. Typography Rules
- **Display / Page Title:** `SF Pro Text` / `PingFang SC`, `17px Semibold`, tight tracking, paired with `11.5px Regular` muted subtitle
- **Section Title:** `13px Semibold`, unobstructed single-line header
- **Row & Control Label:** `12.5px Medium`, `MaxLines(1)` with clean ellipsis only on secondary panes
- **Metadata & Badges:** `10.5px–11px Regular`, Muted Slate (`#9A9AA2`)
- **Mono:** `SF Mono` / `JetBrains Mono` for keycodes, percentages, and hardware metrics
- **Banned:** `Inter`, generic serif fonts (`Times New Roman`, `Georgia`, `Garamond`), and raw reverse-DNS bundle IDs (`com.vendor.app...`) in primary user-facing lists

## 4. Component Stylings
- **Containers:** Single-layer `Surface` (`#262629`) with `10px` radius and `1px` `Border`. Never nest bordered cards inside another bordered card; separate internal sections and rows with `1px` hairlines or subtle `rgba(255, 255, 255, 0.03)` flat fills.
- **Horizontal Pills:** Use compact horizontal pill chips (`6px 12px` padding, `7px` radius) for small option sets (2–5 items such as input sources) instead of tall full-width rows.
- **Master-Detail Split:** Use a `228–254px` fixed-width left list separated by a `1px` vertical hairline from a `Grow(1)` right detail pane for per-device or per-app rule management.
- **Buttons:** Tactile native push feedback, no neon outer glows. Preset actions sit on their own dedicated row so they never squeeze or truncate device titles.
- **Empty States:** Clear, actionable guidance pointing directly to the controls above or below (e.g., presets or custom add bar).

## 5. Layout Principles
- **Window Geometry:** Default `860×580`, minimum `760×520`.
- **Full-Height Flex First:** Prefer full-height flex splits (`Width(s.Fill), Height(s.Fill), Grow(1), MinHeight(0)`) with internal pane `ScrollView`s over long vertically stacked scroll pages.
- **Unobstructed Titles:** Device names and section titles occupy their own clean horizontal zone; action and preset button bars never share a narrow line with long device names.
- **Flex Shrink Safety:** Horizontally growing columns inside `ui.Row` use `Width(0), Grow(1)`; vertically growing panes inside `ui.Column` use `Height(0), Grow(1), MinHeight(0)`.

## 6. Motion & Interaction
- Native macOS tactile feedback and subtle background hover transitions (`SurfaceHover`).
- Optimistic immediate UI state updates for toggles and selection changes before background daemon/HID confirmation completes.

## 7. Anti-Patterns (Banned)
- No emojis in UI copy
- No pure black (`#000000`) surfaces
- No card-inside-card double borders
- No reverse-DNS bundle IDs in primary list rows
- No hardcoded third-party competitor app names in UI copy
- No truncated device/rule titles caused by inline button bars
- No fabricated metrics or fake telemetry numbers
