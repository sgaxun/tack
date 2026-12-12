import AppKit

// Measure genuine horizontal reversals rather than the number of mouse events.
// A straight drag with endpoint jitter should never hide the desktop.
struct ShakeMotion {
    private var peak: CGPoint?
    private var since: TimeInterval = 0
    private var last: TimeInterval = 0
    private var direction: CGFloat = 0
    private var reversals = 0

    mutating func push(_ point: CGPoint, at time: TimeInterval) -> Bool {
        // A continuous shake fires once. A pause re-arms it without mouse-up.
        if reversals >= 3 {
            let pause = time - last
            last = time
            if pause >= 0.22 {
                self = ShakeMotion(peak: point, since: time, last: time)
            }
            return false
        }
        guard let peak, time >= last, time - last < 0.32, time - since <= 0.95,
              abs(point.y - peak.y) < 65 else {
            self = ShakeMotion(peak: point, since: time, last: time)
            return false
        }
        last = time
        let dx = point.x - peak.x
        if direction * dx > 0 {
            self.peak = point
            return false
        }
        guard abs(dx) >= 44, abs(dx) >= abs(point.y - peak.y) * 1.5 else { return false }
        if direction != 0 { reversals += 1 }
        direction = dx > 0 ? 1 : -1
        self.peak = point
        return reversals >= 3
    }
}

protocol ShakeApplication: AnyObject {
    var isTerminated: Bool { get }
    var isHidden: Bool { get }
    func hide() -> Bool
    func unhide() -> Bool
}

extension NSRunningApplication: ShakeApplication {}

struct ShakeSession {
    private(set) var targets: [ShakeApplication] = []

    mutating func hide(_ app: ShakeApplication) {
        guard !app.isTerminated, !app.isHidden else { return }
        // On macOS hide() can return false even when the app hides on the next run loop.
        targets.append(app)
        _ = app.hide()
    }

    mutating func reconcile() {
        targets.removeAll { $0.isTerminated || !$0.isHidden }
    }

    func restore() {
        for app in targets where !app.isTerminated && app.isHidden { _ = app.unhide() }
    }
}

@MainActor
final class ShakeFocus {
    private var session = ShakeSession()
    private var retry: Task<Void, Never>?

    func toggle(keeping pid: pid_t, excluding: Set<String>) {
        retry?.cancel()
        session.reconcile()
        if !session.targets.isEmpty {
            restore()
            return
        }
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return }
        let visible = Set(rows.compactMap { row -> pid_t? in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 160, rect.height >= 100 else { return nil }
            return row[kCGWindowOwnerPID as String] as? pid_t
        })
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular, !app.isHidden, !app.isTerminated,
                  app.processIdentifier != pid, app.processIdentifier != getpid(),
                  visible.contains(app.processIdentifier),
                  let bundle = app.bundleIdentifier, !excluding.contains(bundle) else { continue }
            session.hide(app)
        }
        if !session.targets.isEmpty {
            retry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                self?.session.reconcile()
            }
        }
    }

    func restore() {
        retry?.cancel()
        session.restore()
        guard !session.targets.isEmpty else { return }
        // unhide() reports dispatch, not completion. Wait for AppKit's next snapshot.
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let self else { return }
            self.session.reconcile()
            for case let app as NSRunningApplication in self.session.targets {
                let target = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(target, 0.05)
                if AXUIElementSetAttributeValue(target, kAXHiddenAttribute as CFString, kCFBooleanFalse) != .success {
                    _ = app.unhide()
                }
            }
        }
    }
}
