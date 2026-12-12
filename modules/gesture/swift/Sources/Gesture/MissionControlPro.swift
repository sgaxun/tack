import AppKit
import ApplicationServices

// Keep paired releases and repeats captured even if the overview has since closed.
struct MissionKeys {
    private var down = Set<Int64>()

    mutating func consume(code: Int64, up: Bool, repeated: Bool, flags: CGEventFlags,
                          capture: () -> Bool) -> (eat: Bool, perform: Bool) {
        if up { return (down.remove(code) != nil, false) }
        if repeated && down.contains(code) { return (true, false) }
        down.remove(code)
        guard code == 13 || code == 12,
              flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn]) == .maskCommand,
              capture() else { return (false, false) }
        down.insert(code)
        return (true, !repeated)
    }
}

struct MissionTile: Equatable {
    let frame: CGRect
    let number: CGWindowID?
    let bundle: String?
    let title: String

    static func hovered(_ tiles: [Self], at point: CGPoint) -> Self? {
        let hits = tiles.filter { $0.frame.contains(point) }
        guard hits.count == 1, let tile = hits.first else { return nil }
        if let id = tile.number {
            guard id != 0, tiles.filter({ $0.number == id }).count == 1 else { return nil }
        } else {
            guard !tile.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  tiles.filter({ $0.title == tile.title }).count == 1 else { return nil }
        }
        return tile
    }

    func accepts(id: CGWindowID, owner: String, name: String?, excluded: Set<String>) -> Bool {
        guard !owner.isEmpty, !excluded.contains(owner), bundle == nil || owner == bundle else { return false }
        if let number { return number == id && id != 0 }
        return !title.isEmpty && title == name
    }
}

enum AXWindowNumber {
    private typealias GetID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetID.self) }

    static func read(_ window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getID, getID(window, &id) == .success, id != 0 else { return nil }
        return id
    }
}

private enum MissionAX {
    static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.035)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func children(_ element: AXUIElement) -> [AXUIElement]? {
        read(element, kAXChildrenAttribute) as? [AXUIElement]
    }

    static func identifier(_ element: AXUIElement) -> String {
        read(element, kAXIdentifierAttribute) as? String ?? ""
    }

    // nil means the host could not be queried. Never assume that means closed.
    static func displays() -> [AXUIElement]? {
        let modern = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        let host = modern ? "com.apple.WindowManager" : "com.apple.dock"
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: host)
        guard apps.count == 1, let app = apps.first,
              app.executableURL?.path.hasPrefix("/System/Library/") == true,
              var roots = children(AXUIElementCreateApplication(app.processIdentifier)) else { return nil }
        if !modern {
            guard let overview = roots.first(where: { identifier($0) == "mc" }) else { return [] }
            guard let groups = children(overview) else { return nil }
            roots = groups
        }
        return roots.filter { identifier($0) == "mc.display" }
    }

    static func hover(at point: CGPoint, displays: [AXUIElement]) -> MissionTile? {
        var tiles = [MissionTile]()
        for display in displays {
            guard let groups = children(display) else { return nil }
            let buttons: [AXUIElement]
            if let windows = groups.first(where: { identifier($0) == "mc.windows" }) {
                guard let nested = children(windows) else { return nil }
                buttons = nested
            } else {
                buttons = groups.filter { !identifier($0).hasPrefix("mc.") && read($0, kAXRoleAttribute) as? String == "AXButton" }
            }
            for button in buttons {
                let names = ["AXPosition", "AXSize", "AXIdentifier", "wid", "AXTitle"]
                var raw: CFArray?
                AXUIElementSetMessagingTimeout(button, 0.035)
                guard AXUIElementCopyMultipleAttributeValues(button, names as CFArray, [], &raw) == .success,
                      let values = raw as? [AnyObject], values.count == names.count,
                      CFGetTypeID(values[0]) == AXValueGetTypeID(),
                      CFGetTypeID(values[1]) == AXValueGetTypeID() else { return nil }
                var p = CGPoint.zero
                var s = CGSize.zero
                guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &p),
                      AXValueGetValue(values[1] as! AXValue, .cgSize, &s) else { return nil }
                let ident = values[2] as? String ?? ""
                let bundle = ident.range(of: ".space.", options: .backwards).map { String(ident[..<$0.lowerBound]) }
                let id = (values[3] as? NSNumber)?.uint32Value
                let title = values[4] as? String ?? ""
                tiles.append(MissionTile(frame: CGRect(origin: p, size: s), number: id, bundle: bundle, title: title))
            }
        }
        return MissionTile.hovered(tiles, at: point)
    }

    // Resolve the WindowServer id on the actual AX window. No positional guess,
    // frontmost-window fallback, synthetic keys, or force termination.
    struct Target {
        let tile: MissionTile
        let id: CGWindowID
        let app: NSRunningApplication
        let window: AXUIElement?
        let button: AXUIElement?

        var local: Bool { app.processIdentifier == getpid() }

        @MainActor func localWindow() -> NSWindow? {
            guard local, let win = tackDocumentWindow(NSApp.window(withWindowNumber: Int(id))),
                  win.styleMask.contains(.closable), win.standardWindowButton(.closeButton)?.isEnabled == true,
                  tile.number != nil || tile.title == win.title else { return nil }
            return win
        }

        func matches(_ other: Self) -> Bool {
            guard tile == other.tile, id == other.id, app.isEqual(other.app) else { return false }
            if local { return other.local }
            guard let window, let next = other.window else { return false }
            return CFEqual(window, next)
        }
    }

    static func resolve(_ tile: MissionTile, excluded: Set<String>) -> Target? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] else { return nil }
        let matches = list.filter { row in
            guard row[kCGWindowLayer as String] as? Int == 0 else { return false }
            if let id = tile.number { return row[kCGWindowNumber as String] as? CGWindowID == id }
            return row[kCGWindowName as String] as? String == tile.title
        }
        guard matches.count == 1, let row = matches.first,
              let id = row[kCGWindowNumber as String] as? CGWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
              let bundle = app.bundleIdentifier,
              tile.accepts(id: id, owner: bundle, name: row[kCGWindowName as String] as? String, excluded: excluded) else { return nil }
        if pid == getpid() {
            return Target(tile: tile, id: id, app: app, window: nil, button: nil)
        }
        guard let windows = read(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let candidates = windows.filter { AXWindowNumber.read($0) == id }
        guard candidates.count == 1, let win = candidates.first,
              read(win, kAXRoleAttribute) as? String == "AXWindow",
              tile.number != nil || read(win, kAXTitleAttribute) as? String == tile.title else { return nil }
        var close: AXUIElement?
        if let raw = read(win, kAXCloseButtonAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let button = raw as! AXUIElement
            if read(button, kAXEnabledAttribute) as? Bool == true,
               let parent = read(button, kAXWindowAttribute), CFEqual(parent, win) { close = button }
        }
        return Target(tile: tile, id: id, app: app, window: win, button: close)
    }
}

final class MissionControlPro: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var keys = MissionKeys()
    private var generation = 0
    @MainActor private var excluded = Set<String>()
    @MainActor private var monitor: Any?
    @MainActor private var tap: CFMachPort?
    @MainActor private var panel: NSPanel?
    @MainActor private var current: MissionAX.Target?
    @MainActor private var hit: CGRect?
    @MainActor private var pressed: MissionAX.Target?
    @MainActor private var pending: Task<Void, Never>?
    @MainActor private var busy = false

    @MainActor func configure(enabled: Bool, excluded: Set<String>) {
        guard lock.withLock({ self.enabled }) != enabled || self.excluded != excluded else { return }
        lock.withLock {
            self.enabled = enabled
            generation += 1
            keys = MissionKeys()
        }
        self.excluded = excluded
        pending?.cancel()
        pending = nil
        pressed = nil
        hide()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        guard enabled else { return }

        // Mission Control owns mouse routing even above a non-activating panel.
        // Listen only to the two click edges and pass through everything off the badge.
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<MissionControlPro>.fromOpaque(info).takeUnretainedValue()
                let eat = MainActor.assumeIsolated { owner.click(type, event.location) }
                return eat ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let tap {
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .keyUp, .endGesture, .flagsChanged]) {
            [weak self] _ in self?.refresh()
        }
        refresh()
    }

    deinit {
        if let tap { CFMachPortInvalidate(tap) }
        if let monitor { NSEvent.removeMonitor(monitor) }
        pending?.cancel()
        if let panel { DispatchQueue.main.async { panel.orderOut(nil) } }
    }

    func handleKey(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .keyDown || type == .keyUp else { return false }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard code == 12 || code == 13 else { return false }
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags
        let point = event.location
        let epoch = lock.withLock { generation }
        // Query the host synchronously only on candidate shortcuts. A hover
        // snapshot alone misses the very first key after entering the overview.
        let capture = type == .keyDown && flags.contains(.maskCommand)
            && lock.withLock { enabled } && (MissionAX.displays()?.isEmpty == false || lock.withLock { overviewVisible })
        let decision = lock.withLock {
            keys.consume(code: code, up: type == .keyUp, repeated: repeated, flags: flags) { capture }
        }
        if decision.perform {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lock.withLock({ self.generation == epoch }) else { return }
                self.perform(self.current, at: point, quit: code == 12)
            }
        }
        return decision.eat
    }

    @MainActor private func click(_ type: CGEventType, _ point: CGPoint) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            pressed = nil
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if type == .leftMouseDown {
            pressed = nil
            guard hit?.contains(point) == true, let current else { return false }
            pressed = current
            return true
        }
        guard type == .leftMouseUp, let pressed else { return false }
        self.pressed = nil
        if hit?.contains(point) == true, let current, current.matches(pressed) {
            perform(pressed, at: point, quit: false)
        }
        return true
    }

    @MainActor private func perform(_ previous: MissionAX.Target?, at initial: CGPoint, quit: Bool) {
        guard !busy else { return }
        busy = true
        hide()
        let epoch = lock.withLock { generation }
        let exclusions = excluded
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer { Task { @MainActor in self.busy = false } }
            guard let groups = MissionAX.displays(),
                  let tile = MissionAX.hover(at: initial, displays: groups),
                  previous == nil || previous?.tile == tile,
                  let fresh = MissionAX.resolve(tile, excluded: exclusions),
                  previous?.matches(fresh) != false,
                  !fresh.app.isTerminated, let point = CGEvent(source: nil)?.location,
                  let finalGroups = MissionAX.displays(),
                  MissionAX.hover(at: point, displays: finalGroups) == tile,
                  let latest = CGEvent(source: nil)?.location, tile.frame.contains(latest),
                  self.lock.withLock({ self.enabled && self.generation == epoch }) else { return }
            if fresh.local {
                await MainActor.run {
                    guard self.lock.withLock({ self.enabled && self.generation == epoch }) else { return }
                    fresh.localWindow()?.performClose(nil)
                }
            } else if quit {
                _ = fresh.app.terminate()
            } else if let button = fresh.button {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
    }

    // Coalesce motion. No timer/polling while idle outside the overview.
    @MainActor private func refresh() {
        guard pending == nil, monitor != nil else { return }
        let exclusions = excluded
        pending = Task { [weak self] in
            repeat {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let point = CGEvent(source: nil)?.location else { return }
                let result = await Task.detached(priority: .utility) { () -> (Bool, MissionAX.Target?) in
                    guard let displays = MissionAX.displays(), !displays.isEmpty else { return (false, nil) }
                    guard let tile = MissionAX.hover(at: point, displays: displays) else { return (true, nil) }
                    return (true, MissionAX.resolve(tile, excluded: exclusions))
                }.value
                guard !Task.isCancelled, let self else { return }
                if !self.busy, let target = result.1, let now = CGEvent(source: nil)?.location,
                   target.tile.frame.contains(now) {
                    self.show(target)
                } else { self.hide() }
                if !result.0 { self.pending = nil; return }
            } while self != nil
        }
    }

    private var overviewVisible = false

    @MainActor private func hide() {
        lock.withLock { overviewVisible = false }
        current = nil
        hit = nil
        panel?.orderOut(nil)
    }

    @MainActor private func show(_ target: MissionAX.Target) {
        lock.withLock { overviewVisible = true }
        current = target
        let frame = target.tile.frame
        guard target.button != nil || target.localWindow() != nil, tap != nil, frame.width >= 32, frame.height >= 32,
              let top = NSScreen.screens.first?.frame.maxY else {
            panel?.orderOut(nil)
            hit = nil
            return
        }
        let rect = CGRect(x: frame.minX + 4, y: frame.minY + 4, width: 23, height: 23)
        if hit == rect, panel?.isVisible == true { return }
        hit = rect
        if panel == nil {
            let badge = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            badge.backgroundColor = .clear
            badge.isOpaque = false
            badge.ignoresMouseEvents = true
            badge.hidesOnDeactivate = false
            badge.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            badge.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭窗口")?
                .withSymbolConfiguration(.init(paletteColors: [.white, .systemRed]))
            icon.imageScaling = .scaleProportionallyUpOrDown
            badge.contentView = icon
            panel = badge
        }
        panel?.setFrame(CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height), display: true)
        panel?.orderFrontRegardless()
    }
}
