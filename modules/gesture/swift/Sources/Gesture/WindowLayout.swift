import AppKit
import ApplicationServices
import OSLog

private struct LayoutWindow: @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    let bundle: String

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    // Resolve only after mouse-up. Many apps defer AX updates while tracking
    // a title-bar drag. Match the moved window, never just the frontmost app.
    static func resolve(_ snapshot: LayoutSnapshot) -> Self? {
        let app = AXUIElementCreateApplication(snapshot.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        func match(_ element: AXUIElement) -> Self? {
            let window = Self(element: element, pid: snapshot.pid, bundle: snapshot.bundle)
            AXUIElementSetMessagingTimeout(element, 0.12)
            guard let frame = window.readableFrame(), snapshot.matches(frame) else { return nil }
            return window
        }
        if let focused = attribute(app, kAXFocusedWindowAttribute),
           CFGetTypeID(focused) == AXUIElementGetTypeID(),
           let window = match(focused as! AXUIElement) { return window }
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.lazy.compactMap(match).first
    }

    func readableFrame() -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let pos = Self.attribute(element, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dim = Self.attribute(element, kAXSizeAttribute), CFGetTypeID(dim) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dim as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func valid() -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.08)
        var movable = DarwinBoolean(false)
        return Self.attribute(element, "AXFullScreen") as? Bool != true &&
            Self.attribute(element, kAXMinimizedAttribute) as? Bool != true &&
            AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &movable) == .success &&
            movable.boolValue
    }

    func apply(_ frame: CGRect) -> Bool {
        guard let current = readableFrame() else { return false }
        var origin = frame.origin, size = frame.size
        guard let pos = AXValueCreate(.cgPoint, &origin), let dim = AXValueCreate(.cgSize, &size) else { return false }
        let resize = current.size != size
        if resize {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &writable) == .success,
                  writable.boolValue else { return false }
            // Shrink before moving to a smaller display, then retry on the destination.
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dim)
        }
        let moved = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pos) == .success
        if resize {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dim)
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pos)
        }
        return moved || readableFrame().map { $0 != current } == true
    }
}

struct LayoutSnapshot {
    let id: CGWindowID
    let pid: pid_t
    let bundle: String
    let frame: CGRect

    static func capture(at point: CGPoint, excluding: Set<String>) -> [Self] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let frame = bounds(row), frame.contains(point), frame.width >= 160, frame.height >= 100,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let bundle = app.bundleIdentifier, !excluding.contains(bundle) else { return nil }
            return Self(id: id, pid: pid, bundle: bundle, frame: frame)
        }
    }

    private static func bounds(_ row: [String: Any]) -> CGRect? {
        guard let dict = row[kCGWindowBounds as String] as? [String: Any] else { return nil }
        return CGRect(dictionaryRepresentation: dict as CFDictionary)
    }

    @MainActor func updated() -> Self? {
        if pid == getpid(), let local = NSApp.window(withWindowNumber: Int(id)), let main = NSScreen.screens.first {
            let current = LayoutGeometry.flip(local.frame, primaryTop: main.frame.maxY)
            return Self(id: id, pid: pid, bundle: bundle, frame: current)
        }
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let row = rows.first, row[kCGWindowOwnerPID as String] as? pid_t == pid,
              let rect = Self.bounds(row) else { return nil }
        return Self(id: id, pid: pid, bundle: bundle, frame: rect)
    }

    func matches(_ other: CGRect) -> Bool {
        abs(frame.minX - other.minX) <= 2 && abs(frame.minY - other.minY) <= 2 &&
        abs(frame.width - other.width) <= 2 && abs(frame.height - other.height) <= 2
    }

    func moved(to other: Self) -> Bool {
        id == other.id && pid == other.pid && frame.size == other.frame.size &&
        hypot(frame.minX - other.frame.minX, frame.minY - other.frame.minY) >= 4
    }
}

@MainActor
final class WindowLayout {
    private let log = Logger(subsystem: "dev.sgaxun.tack", category: "WindowLayout")
    struct Drag {
        var didShake = false
        let candidates: [LayoutSnapshot]
        private(set) var selected: LayoutSnapshot?
        var moving: Bool { selected != nil }
        private(set) var lastCheck: TimeInterval = 0

        init(_ candidates: [LayoutSnapshot]) { self.candidates = candidates }

        mutating func sample(at now: TimeInterval, read: (LayoutSnapshot) -> LayoutSnapshot?) -> Bool {
            guard !moving, now - lastCheck > 0.03 else { return true }
            lastCheck = now
            for initial in candidates {
                guard let live = read(initial) else { continue }
                if live.frame.size != initial.frame.size { return false }
                if initial.moved(to: live) {
                    selected = initial
                    break
                }
            }
            return true
        }

        var hasDragged: Bool { lastCheck > 0 }
    }
    private struct Saved {
        let window: LayoutWindow
        let frame: CGRect
    }

    private let dock = DockMinimizer()
    private let shake = ShakeFocus()
    private var shakeEnabled = false
    private var shakeMotion = ShakeMotion()
    private lazy var overlay = LayoutOverlay()
    private var island = false, edges = false
    private var gap: CGFloat = 0
    private var excluded = Set<String>()
    private var pending: DispatchWorkItem?
    private var recheck: DispatchWorkItem?
    private var drag: Drag?
    private var pendingDownPoint: CGPoint?
    private var saved: [Saved] = []
    private let localFrames = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()
    private var primaryTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    func configure(_ cfg: NativeConfig) {
        let ids = Set(cfg.layoutExcluded)
        dock.configure(enabled: cfg.dockMinimize, excluded: ids)
        if island != cfg.layoutIsland || edges != cfg.layoutEdges || excluded != ids || shakeEnabled != cfg.layoutShake {
            cancel()
        }
        if shakeEnabled && !cfg.layoutShake { shake.restore() }
        shakeEnabled = cfg.layoutShake
        island = cfg.layoutIsland
        edges = cfg.layoutEdges
        gap = CGFloat(max(0, min(32, cfg.layoutGap)))
        excluded = ids
    }

    func perform(_ action: String, on element: AXUIElement, app: NSRunningApplication) {
        guard let bundle = app.bundleIdentifier, !excluded.contains(bundle) else { return }
        let window = LayoutWindow(element: element, pid: app.processIdentifier, bundle: bundle)
        guard window.valid(), let ax = window.readableFrame() else { return }
        let original = LayoutGeometry.flip(ax, primaryTop: primaryTop)
        let restore = savedIndex(window).map { saved[$0].frame }
        if let destination = destination(action, original: original, restore: restore) {
            commit(action, window: window, original: original, destination: destination)
        }
    }

    func performLocal(_ action: String, on window: NSWindow) {
        guard !excluded.contains(Bundle.main.bundleIdentifier ?? ""),
              let frame = destination(action, original: window.frame,
                                      restore: localFrames.object(forKey: window)?.rectValue) else { return }
        commitLocal(action, window: window, original: window.frame, destination: frame)
    }

    private func commitLocal(_ action: String, window: NSWindow, original: CGRect, destination: CGRect) {
        guard window.styleMask.contains(.titled), !window.styleMask.contains(.fullScreen),
              window.styleMask.contains(.resizable) || window.frame.size == destination.size else { return }
        if action == "restore" {
            localFrames.removeObject(forKey: window)
        } else if localFrames.object(forKey: window) == nil {
            localFrames.setObject(NSValue(rect: original), forKey: window)
        }
        window.setFrame(destination, display: true)
    }

    private func destination(_ action: String, original: CGRect, restore: CGRect?) -> CGRect? {
        let screens = NSScreen.screens.sorted {
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.frame.maxY > $1.frame.maxY
        }
        guard !screens.isEmpty else { return nil }
        let i = LayoutGeometry.screenIndex(for: original, in: screens.map { $0.frame }) ?? 0
        if action == "next" || action == "previous" {
            guard screens.count > 1 else { return nil }
            let offset = action == "next" ? 1 : screens.count - 1
            return LayoutGeometry.transfer(original, from: screens[i].visibleFrame,
                                           to: screens[(i + offset) % screens.count].visibleFrame)
        }
        return target(action, restore: restore, original: original, screen: screens[i])
    }

    private func savedIndex(_ window: LayoutWindow) -> Int? {
        saved.firstIndex { $0.window.pid == window.pid && CFEqual($0.window.element, window.element) }
    }

    private func target(_ action: String, restore: CGRect?, original: CGRect, screen: NSScreen) -> CGRect? {
        if action == "restore" {
            guard let rect = restore else { return nil }
            if NSScreen.screens.contains(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) {
                return rect
            }
            return LayoutGeometry.fit(rect, inside: screen.visibleFrame)
        }
        return LayoutGeometry.tile(action, in: screen.visibleFrame, size: original.size, gap: gap)
    }

    private func commit(_ action: String, window: LayoutWindow, original: CGRect, destination: CGRect) {
        guard !excluded.contains(window.bundle), window.valid(),
              window.apply(LayoutGeometry.flip(destination, primaryTop: primaryTop)) else { return }
        if action == "restore" {
            if let i = savedIndex(window) { saved.remove(at: i) }
        } else if savedIndex(window) == nil {
            // Keep the pre-layout frame across a sequence of different layouts.
            if saved.count >= 128 { saved.removeFirst() }
            saved.append(Saved(window: window, frame: original))
        }
    }

    func cancel() {
        pendingDownPoint = nil
        recheck?.cancel()
        recheck = nil
        pending?.cancel()
        pending = nil
        if drag?.moving == true && (island || edges) { overlay.hide() }
        drag = nil
    }

    // Events arrive in order on the main queue. No AX or window server calls
    // run on the event tap thread. The mouse event always goes to the app.
    func observe(_ type: CGEventType, at point: CGPoint) {
        guard island || edges || shakeEnabled else { return }
        switch type {
        case .keyDown:
            cancel()
        case .leftMouseDown:
            cancel()
            shakeMotion = ShakeMotion()
            pendingDownPoint = point
        case .leftMouseDragged:
            if drag == nil, let down = pendingDownPoint, hypot(point.x - down.x, point.y - down.y) >= 4 {
                pendingDownPoint = nil
                let candidates = LayoutSnapshot.capture(at: down, excluding: excluded)
                if !candidates.isEmpty { drag = Drag(candidates) }
            }
            updatePreview(point, retry: true)
        case .leftMouseUp:
            pendingDownPoint = nil
            recheck?.cancel()
            recheck = nil
            guard let current = drag else { return }
            drag = nil
            if current.moving && (island || edges) { overlay.hide() }
            guard !current.didShake else { return }
            guard island || edges else { return }
            guard current.hasDragged else { return }
            // A quick drag can have just one sample, before the target has moved.
            // Let the receiving application finish its native drag first.
            let work = DispatchWorkItem { [weak self] in
                var final = current
                guard let self, final.sample(at: ProcessInfo.processInfo.systemUptime, read: { $0.updated() }),
                      let initial = final.selected, let live = initial.updated(), initial.moved(to: live) else { return }
                guard let (action, frame) = self.selection(point, initial: initial, show: false) else { return }
                let original = LayoutGeometry.flip(initial.frame, primaryTop: self.primaryTop)
                // Accessory apps can have ordinary windows too. For Tack's own
                // settings window use AppKit directly instead of AX calls to self.
                if live.pid == getpid() {
                    guard let window = NSApp.window(withWindowNumber: Int(live.id)) else { return }
                    self.commitLocal(action, window: window, original: original, destination: frame)
                    return
                }
                guard let window = LayoutWindow.resolve(live) else {
                    self.log.debug("No matching accessibility window for drop")
                    return
                }
                self.log.debug("Applying layout: \(action, privacy: .public)")
                self.commit(action, window: window, original: original, destination: frame)
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
        default: break
        }
    }

    private func updatePreview(_ point: CGPoint, retry: Bool) {
        guard var current = drag else { return }
        if !current.moving {
            guard current.sample(at: ProcessInfo.processInfo.systemUptime, read: { $0.updated() }) else {
                cancel()
                return
            }
            drag = current
            recheck?.cancel()
            recheck = nil
            if !current.moving && retry {
                // WindowServer may publish the frame after the last drag event.
                // Check once more if the pointer pauses with the button held.
                let work = DispatchWorkItem { [weak self] in self?.updatePreview(point, retry: false) }
                recheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
            }
        }
        guard let initial = current.selected else { return }
        if shakeEnabled && retry && shakeMotion.push(point, at: ProcessInfo.processInfo.systemUptime),
           let live = initial.updated(), live.frame.size == initial.frame.size,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == initial.pid {
            current.didShake = true
            drag = current
            if island || edges { overlay.hide() }
            shake.toggle(keeping: initial.pid, excluding: excluded)
            return
        }
        if !current.didShake && (island || edges) { overlay.preview(selection(point, initial: initial)?.1) }
    }

    private func selection(_ point: CGPoint, initial: LayoutSnapshot, show: Bool = true) -> (String, CGRect)? {
        let cocoa = CGPoint(x: point.x, y: primaryTop - point.y)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(cocoa, $0.frame, false) }) else {
            overlay.hide()
            return nil
        }
        guard let action = overlay.choose(point: cocoa, screen: screen, island: island, edges: edges, show: show) else { return nil }
        if action == "restore" {
            if initial.pid == getpid() {
                guard let window = NSApp.window(withWindowNumber: Int(initial.id)),
                      let frame = localFrames.object(forKey: window) else { return nil }
                return (action, frame.rectValue)
            }
            guard let live = initial.updated(), let window = LayoutWindow.resolve(live),
                  let index = savedIndex(window),
                  let rect = target(action, restore: saved[index].frame, original: initial.frame, screen: screen) else { return nil }
            return (action, rect)
        }
        guard let rect = LayoutGeometry.tile(action, in: screen.visibleFrame, size: initial.frame.size, gap: gap)
        else { return nil }
        return (action, rect)
    }
}
