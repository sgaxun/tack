import AppKit
import ApplicationServices

@MainActor
final class DockMinimizer {
    private struct Press {
        let point: CGPoint
        let time: TimeInterval
        let pid: pid_t
        let target: Task<DockTarget?, Never>
    }

    private var monitor: Any?
    private var excluded: Set<String> = []
    private var press: Press?
    private var pending: Task<Void, Never>?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        press?.target.cancel()
        pending?.cancel()
    }

    func configure(enabled: Bool, excluded: Set<String>) {
        if !enabled || self.excluded != excluded { cancel() }
        self.excluded = excluded
        guard enabled else {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            return
        }
        guard monitor == nil else { return }
        // A global monitor observes events without consuming or replaying them.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .otherMouseDown, .flagsChanged
        ]) { [weak self] event in
            self?.observe(event)
        }
    }

    private func cancel() {
        press?.target.cancel()
        press = nil
        pending?.cancel()
        pending = nil
    }

    private func observe(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .leftMouseUp,
              event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty,
              let point = event.cgEvent?.location else {
            // Also cancel a drag that ends back on the original icon.
            cancel()
            return
        }

        if event.type == .leftMouseDown {
            cancel()
            guard event.clickCount == 1, NSEvent.pressedMouseButtons & ~1 == 0,
                  nearDockEdge(point),
                  let app = NSWorkspace.shared.frontmostApplication,
                  let id = app.bundleIdentifier, !excluded.contains(id),
                  let url = app.bundleURL else { return }
            let pid = app.processIdentifier
            // Capture focus before Dock processes the release. Keep all synchronous
            // accessibility calls off the main thread, including hit testing.
            let target = Task.detached(priority: .userInitiated) {
                DockTarget.capture(at: point, pid: pid, url: url)
            }
            press = Press(point: point, time: event.timestamp, pid: pid, target: target)
            return
        }

        guard let press, event.timestamp - press.time < 0.45,
              hypot(point.x - press.point.x, point.y - press.point.y) <= 4,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == press.pid else {
            cancel()
            return
        }
        self.press = nil
        pending = Task.detached(priority: .userInitiated) {
            // Let Dock finish its native reopen/activation action first.
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let target = await press.target.value,
                  !Task.isCancelled else { return }
            target.minimizeIfUnchanged(at: point)
        }
    }

    private func nearDockEdge(_ point: CGPoint) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        let location = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        return NSScreen.screens.contains { screen in
            let frame = screen.frame
            // Include magnified icons and auto-hidden Docks on any display.
            return frame.contains(location) && min(location.x - frame.minX,
                frame.maxX - location.x, location.y - frame.minY) <= 256
        }
    }
}

struct DockTarget {
    let app: AXUIElement
    let window: AXUIElement
    let url: URL

    static func capture(at point: CGPoint, pid: pid_t, url: URL) -> Self? {
        guard !Task.isCancelled, AXIsProcessTrusted(), matchesIcon(at: point, url: url),
              !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let window = focusedWindow(app) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.08)
        guard attribute(window, kAXMinimizedAttribute) as? Bool == false else { return nil }
        return Self(app: app, window: window, url: url)
    }

    func minimizeIfUnchanged(at point: CGPoint) {
        guard Self.matchesIcon(at: point, url: url),
              let current = Self.focusedWindow(app), CFEqual(current, window),
              Self.attribute(window, "AXFullScreen") as? Bool != true,
              Self.attribute(window, kAXMinimizedAttribute) as? Bool == false,
              Self.attribute(app, kAXFrontmostAttribute) as? Bool == true,
              !Task.isCancelled else { return }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    private static func matchesIcon(at point: CGPoint, url: URL) -> Bool {
        icon(at: point)?.url.standardizedFileURL.path == url.standardizedFileURL.path
    }

    static func icon(at point: CGPoint) -> (url: URL, frame: CGRect)? {
        var item: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
                  Float(point.x), Float(point.y), &item) == .success,
              let item else { return nil }
        AXUIElementSetMessagingTimeout(item, 0.08)
        var pid: pid_t = 0
        guard AXUIElementGetPid(item, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock",
              attribute(item, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
              let iconURL = attribute(item, kAXURLAttribute) as? URL else { return nil }
        var origin = point, size = CGSize.zero
        if let pos = attribute(item, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
           let dim = attribute(item, kAXSizeAttribute), CFGetTypeID(dim) == AXValueGetTypeID() {
            AXValueGetValue(pos as! AXValue, .cgPoint, &origin)
            AXValueGetValue(dim as! AXValue, .cgSize, &size)
        }
        return (iconURL, CGRect(origin: origin, size: size))
    }

    static func previewFrame(icon: CGRect, screen: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let left = icon.midX - screen.minX, right = screen.maxX - icon.midX
        let bottom = icon.midY - screen.minY
        let origin: CGPoint
        if bottom <= min(left, right) {
            origin = CGPoint(x: icon.midX - size.width / 2, y: icon.maxY + 4)
        } else {
            origin = CGPoint(x: left < right ? icon.maxX + 4 : icon.minX - size.width - 4,
                             y: icon.midY - size.height / 2)
        }
        return LayoutGeometry.fit(CGRect(origin: origin, size: size), inside: visible)
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        guard let value = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
            return nil
        }
        return value
    }
}
