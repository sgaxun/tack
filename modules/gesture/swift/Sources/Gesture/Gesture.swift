import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

private let kTackSyntheticTag: Int64 = 0x5441434B // "TACK"

func makeService() -> any Service {
    MacGestureService()
}

private enum GestureServiceError: LocalizedError {
    case failedToOpenSettings
    case failedToCreateEventTap
    case unknownKey(String)

    var errorDescription: String? {
        switch self {
        case .failedToOpenSettings:
            return "Failed to open macOS Accessibility settings."
        case .failedToCreateEventTap:
            return "Failed to create CGEventTap; ensure Accessibility permission is granted."
        case .unknownKey(let key):
            return "Unknown shortcut key: \(key)"
        }
    }
}

final class MacGestureService: Service, @unchecked Sendable {
    private let lock = NSLock()
    private var config = NativeConfig(
        threshold: 12.0,
        idleCancelMs: 1000,
        showTrail: true,
        showHUD: true,
        trailColor: "#38BDF8",
        trailWidth: 3.0,
        excludedBundleIDs: []
    )
    private var onEvent: (@Sendable (Event) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    private var isTracking = false
    private var isGestureActive = false
    private var wheelTriggered = false
    private var lastWheelTime: CFAbsoluteTime = 0
    private var activeBundleID = ""
    private var startPoint = CGPoint.zero
    private var lastEmittedPoint = CGPoint.zero
    private var lastIdleResetPoint = CGPoint.zero
    private var downFlags: CGEventFlags = []
    private var downClickState: Int64 = 1
    private var idleWorkItem: DispatchWorkItem?

    private var currentActiveBundleID: String?
    private var previousActiveBundleID: String?
    private var appObserver: NSObjectProtocol?

    @MainActor
    private lazy var overlay = OverlayController()

    init() {
        let selfID = Bundle.main.bundleIdentifier
        if let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, frontID != selfID {
            currentActiveBundleID = frontID
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            guard app.activationPolicy == .regular, let bid = app.bundleIdentifier, !bid.isEmpty else { return }
            if let selfID = Bundle.main.bundleIdentifier, bid == selfID {
                return
            }
            self.lock.lock()
            if let cur = self.currentActiveBundleID, cur != bid {
                self.previousActiveBundleID = cur
            }
            self.currentActiveBundleID = bid
            self.lock.unlock()
        }
    }

    deinit {
        if let obs = appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        stop()
    }

    func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func promptTrust() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() throws {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            throw GestureServiceError.failedToOpenSettings
        }
        if !NSWorkspace.shared.open(url) {
            throw GestureServiceError.failedToOpenSettings
        }
    }

    func frontmostApp() -> AppInfo {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return AppInfo(bundleID: "", name: "")
        }
        return AppInfo(
            bundleID: app.bundleIdentifier ?? "",
            name: app.localizedName ?? ""
        )
    }

    func runningApps() -> [AppInfo] {
        var seen = Set<String>()
        var result: [AppInfo] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            if seen.insert(bundleID).inserted {
                let name = app.localizedName ?? bundleID
                result.append(AppInfo(bundleID: bundleID, name: name))
            }
        }

        result.sort { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.bundleID < rhs.bundleID
        }
        return result
    }

    func appIconPNG(bundleID: String) -> Data {
        guard !bundleID.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return Data()
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let size = NSSize(width: 64, height: 64)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return Data()
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    func setConfig(cfg: NativeConfig) {
        lock.lock()
        config = cfg
        lock.unlock()

        Task { @MainActor [weak self] in
            self?.overlay.applyConfig(cfg)
        }
    }

    func start(onEvent: @escaping @Sendable (Event) -> Void) throws {
        stop()

        lock.lock()
        self.onEvent = onEvent
        let currentCfg = self.config
        lock.unlock()

        Task { @MainActor [weak self] in
            self?.overlay.applyConfig(currentCfg)
        }

        let mask: CGEventMask =
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let service = Unmanaged<MacGestureService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            lock.lock()
            self.onEvent = nil
            lock.unlock()
            throw GestureServiceError.failedToCreateEventTap
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        lock.lock()
        self.eventTap = tap
        self.runLoopSource = source
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let rl = CFRunLoopGetCurrent()
            if let source {
                CFRunLoopAddSource(rl, source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: true)

            self?.lock.lock()
            self?.tapRunLoop = rl
            self?.lock.unlock()

            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "tack.gesture.eventtap"
        thread.qualityOfService = .userInteractive

        lock.lock()
        self.tapThread = thread
        lock.unlock()

        thread.start()
        ready.wait()
    }

    func stop() {
        lock.lock()
        let tap = eventTap
        let source = runLoopSource
        let rl = tapRunLoop
        let work = idleWorkItem
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        onEvent = nil
        isTracking = false
        isGestureActive = false
        wheelTriggered = false
        lastWheelTime = 0
        activeBundleID = ""
        startPoint = .zero
        lastEmittedPoint = .zero
        lastIdleResetPoint = .zero
        downFlags = []
        downClickState = 1
        idleWorkItem = nil
        lock.unlock()
        work?.cancel()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let rl, let source {
            CFRunLoopRemoveSource(rl, source, .commonModes)
        }
        if let rl {
            CFRunLoopStop(rl)
        }

        Task { @MainActor [weak self] in
            self?.overlay.hideImmediately()
        }
    }

    func updateHUD(label: String, detail: String, matched: Bool) {
        Task { @MainActor [weak self] in
            self?.overlay.updateHUD(label: label, detail: detail, matched: matched)
        }
    }

    func flashHUD(label: String, detail: String, matched: Bool) {
        let mouseLoc = NSEvent.mouseLocation
        lock.lock()
        let cfg = config
        lock.unlock()
        Task { @MainActor [weak self] in
            self?.overlay.flashHUD(label: label, detail: detail, matched: matched, nearCocoaPoint: mouseLoc, config: cfg)
        }
    }

    func sendShortcut(key: String, cmd: Bool, opt: Bool, ctrl: Bool, shift: Bool) throws {
        guard let keyCode = Self.virtualKeyCode(for: key) else {
            throw GestureServiceError.unknownKey(key)
        }

        var flags: CGEventFlags = []
        if cmd { flags.insert(.maskCommand) }
        if opt { flags.insert(.maskAlternate) }
        if ctrl { flags.insert(.maskControl) }
        if shift { flags.insert(.maskShift) }

        let source = CGEventSource(stateID: .hidSystemState)
        guard
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return
        }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    func performSystemAction(action: String) throws {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch action {
            case "quit_app":
                guard let front = self.frontmostNonSelfApp() else { return }
                if front.bundleIdentifier == "com.apple.finder" {
                    return
                }
                front.terminate()

            case "hide_app":
                guard let front = self.frontmostNonSelfApp() else { return }
                front.hide()

            case "hide_others":
                guard let front = self.frontmostNonSelfApp() else { return }
                let frontPID = front.processIdentifier
                let selfID = Bundle.main.bundleIdentifier
                for app in NSWorkspace.shared.runningApplications {
                    guard app.activationPolicy == .regular else { continue }
                    guard app.processIdentifier != frontPID else { continue }
                    if let selfID, app.bundleIdentifier == selfID { continue }
                    app.hide()
                }

            case "minimize_window":
                guard let front = self.frontmostNonSelfApp(),
                      let win = Self.focusedAXWindow(for: front.processIdentifier) else { return }
                AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)

            case "maximize_window":
                guard let front = self.frontmostNonSelfApp(),
                      let win = Self.focusedAXWindow(for: front.processIdentifier) else { return }
                Self.maximizeAXWindow(win)

            case "toggle_fullscreen":
                guard let front = self.frontmostNonSelfApp(),
                      let win = Self.focusedAXWindow(for: front.processIdentifier) else { return }
                Self.toggleFullscreenAXWindow(win)

            case "switch_prev_app":
                self.switchToPreviousApp()

            case "mission_control":
                let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
                let cfg = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: cfg)

            case "lock_screen":
                Self.lockScreenNow()

            case "media_play_pause":
                Self.postMediaKey(16) // NX_KEYTYPE_PLAY

            case "media_mute":
                Self.postMediaKey(7) // NX_KEYTYPE_MUTE

            default:
                break
            }
        }
    }

    private func frontmostNonSelfApp() -> NSRunningApplication? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        if let selfID = Bundle.main.bundleIdentifier, front.bundleIdentifier == selfID {
            return nil
        }
        return front
    }

    private func switchToPreviousApp() {
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let selfID = Bundle.main.bundleIdentifier

        lock.lock()
        let prevID = previousActiveBundleID
        lock.unlock()

        if let prevID, prevID != frontID, prevID != selfID,
           let target = NSRunningApplication.runningApplications(withBundleIdentifier: prevID).first {
            target.activate()
            return
        }

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bid = app.bundleIdentifier, bid != frontID, bid != selfID else { continue }
            app.activate()
            return
        }
    }

    private static func focusedAXWindow(for pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &value)
        guard err == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    private static func maximizeAXWindow(_ win: AXUIElement) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height

        var targetScreen: NSScreen?
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posVal) == .success,
           AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeVal) == .success,
           let posAX = posVal, let sizeAX = sizeVal {
            var cgPos = CGPoint.zero
            var cgSize = CGSize.zero
            AXValueGetValue(posAX as! AXValue, .cgPoint, &cgPos)
            AXValueGetValue(sizeAX as! AXValue, .cgSize, &cgSize)
            let centerCG = CGPoint(x: cgPos.x + cgSize.width / 2.0, y: cgPos.y + cgSize.height / 2.0)
            let centerCocoa = NSPoint(x: centerCG.x, y: primaryHeight - centerCG.y)
            targetScreen = NSScreen.screens.first { NSPointInRect(centerCocoa, $0.frame) }
        }
        let screen = targetScreen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        var newPos = CGPoint(x: visible.origin.x, y: primaryHeight - visible.maxY)
        var newSize = CGSize(width: visible.width, height: visible.height)
        if let posRef = AXValueCreate(.cgPoint, &newPos) {
            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posRef)
        }
        if let sizeRef = AXValueCreate(.cgSize, &newSize) {
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeRef)
        }
    }

    private static func toggleFullscreenAXWindow(_ win: AXUIElement) {
        let attr = "AXFullScreen" as CFString
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, attr, &value) == .success, let boolVal = value as? Bool {
            let next: CFBoolean = boolVal ? kCFBooleanFalse : kCFBooleanTrue
            if AXUIElementSetAttributeValue(win, attr, next) == .success {
                return
            }
        }
        var btnVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXFullScreenButtonAttribute as CFString, &btnVal) == .success,
           let btn = btnVal {
            AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString)
        }
    }

    private static func lockScreenNow() {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let handle = dlopen(path, RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            let fn = unsafeBitCast(sym, to: (@convention(c) () -> Void).self)
            fn()
            return
        }
        let source = CGEventSource(stateID: .hidSystemState)
        let code = CGKeyCode(kVK_ANSI_Q)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
            let flags: CGEventFlags = [.maskControl, .maskCommand]
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func postMediaKey(_ keyType: Int) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = (keyType << 16) | ((down ? 0xa : 0xb) << 8)
            if let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) {
                ev.cgEvent?.post(tap: .cghidEventTap)
            }
        }
        post(down: true)
        post(down: false)
    }

    // MARK: - Event Tap Handling

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == kTackSyntheticTag {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let cfg = config
        let callback = onEvent
        let tracking = isTracking
        let active = isGestureActive
        let didWheel = wheelTriggered
        let origin = startPoint
        let prevEmitted = lastEmittedPoint
        let prevIdlePoint = lastIdleResetPoint
        let savedFlags = downFlags
        let savedClickState = downClickState
        let bundleID = activeBundleID
        lock.unlock()

        let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if !tracking && isBundleExcluded(frontBundleID, excluded: cfg.excludedBundleIDs) {
            return Unmanaged.passUnretained(event)
        }

        let loc = event.location

        switch type {
        case .rightMouseDown:
            lock.lock()
            idleWorkItem?.cancel()
            idleWorkItem = nil
            isTracking = true
            isGestureActive = false
            wheelTriggered = false
            activeBundleID = frontBundleID
            startPoint = loc
            lastEmittedPoint = loc
            lastIdleResetPoint = loc
            downFlags = event.flags
            downClickState = event.getIntegerValueField(.mouseEventClickState)
            lock.unlock()
            return nil

        case .rightMouseDragged:
            guard tracking else {
                return Unmanaged.passUnretained(event)
            }
            if didWheel {
                return nil
            }

            if !active {
                let dist = hypot(loc.x - origin.x, loc.y - origin.y)
                if dist < cfg.threshold {
                    return nil
                }

                lock.lock()
                isGestureActive = true
                lastEmittedPoint = loc
                lastIdleResetPoint = loc
                lock.unlock()

                scheduleIdleCancel(timeoutMs: cfg.idleCancelMs)

                Task { @MainActor [weak self] in
                    self?.overlay.begin(at: origin, config: cfg)
                    self?.overlay.appendPoint(loc)
                }
                callback?(Event(kind: "start", x: Double(origin.x), y: Double(origin.y), bundleID: bundleID))
                callback?(Event(kind: "move", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
                return nil
            } else {
                Task { @MainActor [weak self] in
                    self?.overlay.appendPoint(loc)
                }
                if hypot(loc.x - prevIdlePoint.x, loc.y - prevIdlePoint.y) >= 4.0 {
                    lock.lock()
                    lastIdleResetPoint = loc
                    lock.unlock()
                    scheduleIdleCancel(timeoutMs: cfg.idleCancelMs)
                }
                if hypot(loc.x - prevEmitted.x, loc.y - prevEmitted.y) >= 6.0 {
                    lock.lock()
                    lastEmittedPoint = loc
                    lock.unlock()
                    callback?(Event(kind: "move", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
                }
                return nil
            }

        case .rightMouseUp:
            guard tracking else {
                return Unmanaged.passUnretained(event)
            }

            lock.lock()
            let work = idleWorkItem
            idleWorkItem = nil
            isTracking = false
            isGestureActive = false
            wheelTriggered = false
            lock.unlock()
            work?.cancel()

            if didWheel {
                return nil
            }
            if active {
                Task { @MainActor [weak self] in
                    self?.overlay.finish()
                }
                callback?(Event(kind: "end", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
            } else {
                replayRightClick(downAt: origin, upAt: loc, flags: savedFlags, clickState: savedClickState)
            }
            return nil

        case .scrollWheel:
            guard tracking else {
                return Unmanaged.passUnretained(event)
            }
            var deltaY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            if deltaY == 0 {
                deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            }
            if deltaY == 0 {
                return nil
            }

            let now = CFAbsoluteTimeGetCurrent()
            var shouldEmit = false
            lock.lock()
            let work = idleWorkItem
            idleWorkItem = nil
            wheelTriggered = true
            isGestureActive = false
            if now - lastWheelTime >= 0.14 {
                lastWheelTime = now
                shouldEmit = true
            }
            lock.unlock()
            work?.cancel()

            if active {
                Task { @MainActor [weak self] in
                    self?.overlay.finish()
                }
            }
            if shouldEmit {
                let kind = deltaY > 0 ? "wheel_up" : "wheel_down"
                callback?(Event(kind: kind, x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
            }
            return nil

        case .keyDown:
            guard tracking else {
                return Unmanaged.passUnretained(event)
            }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == 53 else {
                return Unmanaged.passUnretained(event)
            }

            lock.lock()
            let work = idleWorkItem
            idleWorkItem = nil
            isTracking = false
            isGestureActive = false
            wheelTriggered = false
            lock.unlock()
            work?.cancel()

            if active {
                Task { @MainActor [weak self] in
                    self?.overlay.finish()
                }
                callback?(Event(kind: "cancel", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
            }
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func scheduleIdleCancel(timeoutMs: Int) {
        lock.lock()
        idleWorkItem?.cancel()
        idleWorkItem = nil
        guard timeoutMs > 0 else {
            lock.unlock()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let wasActive = self.isTracking && self.isGestureActive && !self.wheelTriggered
            let callback = self.onEvent
            let bundleID = self.activeBundleID
            let loc = self.lastEmittedPoint
            if wasActive {
                self.isTracking = false
                self.isGestureActive = false
                self.idleWorkItem = nil
            }
            self.lock.unlock()

            if wasActive {
                Task { @MainActor [weak self] in
                    self?.overlay.finish()
                }
                callback?(Event(kind: "cancel", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID))
            }
        }
        idleWorkItem = item
        lock.unlock()
        DispatchQueue.global(qos: .userInteractive).asyncAfter(
            deadline: .now() + .milliseconds(timeoutMs),
            execute: item
        )
    }

    private func isBundleExcluded(_ frontID: String, excluded: [String]) -> Bool {
        if frontID.isEmpty {
            return false
        }
        if let selfID = Bundle.main.bundleIdentifier, frontID == selfID {
            return true
        }
        return excluded.contains(frontID)
    }

    private func replayRightClick(downAt: CGPoint, upAt: CGPoint, flags: CGEventFlags, clickState: Int64) {
        let source = CGEventSource(stateID: .hidSystemState)
        let state = max(1, clickState)
        if let down = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: downAt, mouseButton: .right) {
            down.flags = flags
            down.setIntegerValueField(.mouseEventClickState, value: state)
            down.setIntegerValueField(.eventSourceUserData, value: kTackSyntheticTag)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: upAt, mouseButton: .right) {
            up.flags = flags
            up.setIntegerValueField(.mouseEventClickState, value: state)
            up.setIntegerValueField(.eventSourceUserData, value: kTackSyntheticTag)
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Virtual Key Code Map

    private static func virtualKeyCode(for rawKey: String) -> CGKeyCode? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return keyMap[key]
    }

    private static let keyMap: [String: CGKeyCode] = [
        // Letters
        "a": CGKeyCode(kVK_ANSI_A),
        "b": CGKeyCode(kVK_ANSI_B),
        "c": CGKeyCode(kVK_ANSI_C),
        "d": CGKeyCode(kVK_ANSI_D),
        "e": CGKeyCode(kVK_ANSI_E),
        "f": CGKeyCode(kVK_ANSI_F),
        "g": CGKeyCode(kVK_ANSI_G),
        "h": CGKeyCode(kVK_ANSI_H),
        "i": CGKeyCode(kVK_ANSI_I),
        "j": CGKeyCode(kVK_ANSI_J),
        "k": CGKeyCode(kVK_ANSI_K),
        "l": CGKeyCode(kVK_ANSI_L),
        "m": CGKeyCode(kVK_ANSI_M),
        "n": CGKeyCode(kVK_ANSI_N),
        "o": CGKeyCode(kVK_ANSI_O),
        "p": CGKeyCode(kVK_ANSI_P),
        "q": CGKeyCode(kVK_ANSI_Q),
        "r": CGKeyCode(kVK_ANSI_R),
        "s": CGKeyCode(kVK_ANSI_S),
        "t": CGKeyCode(kVK_ANSI_T),
        "u": CGKeyCode(kVK_ANSI_U),
        "v": CGKeyCode(kVK_ANSI_V),
        "w": CGKeyCode(kVK_ANSI_W),
        "x": CGKeyCode(kVK_ANSI_X),
        "y": CGKeyCode(kVK_ANSI_Y),
        "z": CGKeyCode(kVK_ANSI_Z),

        // Digits
        "0": CGKeyCode(kVK_ANSI_0),
        "1": CGKeyCode(kVK_ANSI_1),
        "2": CGKeyCode(kVK_ANSI_2),
        "3": CGKeyCode(kVK_ANSI_3),
        "4": CGKeyCode(kVK_ANSI_4),
        "5": CGKeyCode(kVK_ANSI_5),
        "6": CGKeyCode(kVK_ANSI_6),
        "7": CGKeyCode(kVK_ANSI_7),
        "8": CGKeyCode(kVK_ANSI_8),
        "9": CGKeyCode(kVK_ANSI_9),

        // Punctuation
        "[": CGKeyCode(kVK_ANSI_LeftBracket),
        "]": CGKeyCode(kVK_ANSI_RightBracket),
        "-": CGKeyCode(kVK_ANSI_Minus),
        "=": CGKeyCode(kVK_ANSI_Equal),
        ";": CGKeyCode(kVK_ANSI_Semicolon),
        "'": CGKeyCode(kVK_ANSI_Quote),
        ",": CGKeyCode(kVK_ANSI_Comma),
        ".": CGKeyCode(kVK_ANSI_Period),
        "/": CGKeyCode(kVK_ANSI_Slash),
        "\\": CGKeyCode(kVK_ANSI_Backslash),
        "`": CGKeyCode(kVK_ANSI_Grave),

        // Whitespace / Editing / Navigation
        "space": CGKeyCode(kVK_Space),
        " ": CGKeyCode(kVK_Space),
        "enter": CGKeyCode(kVK_Return),
        "return": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "backspace": CGKeyCode(kVK_Delete),
        "delete": CGKeyCode(kVK_ForwardDelete),
        "escape": CGKeyCode(kVK_Escape),
        "esc": CGKeyCode(kVK_Escape),
        "up": CGKeyCode(kVK_UpArrow),
        "down": CGKeyCode(kVK_DownArrow),
        "left": CGKeyCode(kVK_LeftArrow),
        "right": CGKeyCode(kVK_RightArrow),
        "home": CGKeyCode(kVK_Home),
        "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp),
        "pagedown": CGKeyCode(kVK_PageDown),

        // Function keys
        "f1": CGKeyCode(kVK_F1),
        "f2": CGKeyCode(kVK_F2),
        "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4),
        "f5": CGKeyCode(kVK_F5),
        "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7),
        "f8": CGKeyCode(kVK_F8),
        "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10),
        "f11": CGKeyCode(kVK_F11),
        "f12": CGKeyCode(kVK_F12),
    ]
}

// MARK: - OverlayController

@MainActor
private final class OverlayController {
    private let panel: NSPanel
    private let canvasView: OverlayCanvasView
    private var generation: UInt64 = 0
    private var activeScreenFrame: NSRect = .zero

    init() {
        let initialFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.ignoresMouseEvents = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        let view = OverlayCanvasView(frame: NSRect(origin: .zero, size: initialFrame.size))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view

        self.panel = panel
        self.canvasView = view
        self.activeScreenFrame = initialFrame
    }

    func applyConfig(_ cfg: NativeConfig) {
        canvasView.showTrail = cfg.showTrail
        canvasView.showHUD = cfg.showHUD
        canvasView.trailColor = Self.parseHexColor(cfg.trailColor) ?? .systemBlue
        canvasView.trailWidth = max(1.0, CGFloat(cfg.trailWidth))
        canvasView.needsDisplay = true
    }

    func begin(at cgPoint: CGPoint, config: NativeConfig) {
        generation &+= 1
        applyConfig(config)

        let cocoaPoint = Self.cocoaPoint(fromCG: cgPoint)
        let screen = Self.screen(containing: cocoaPoint) ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        activeScreenFrame = frame

        panel.setFrame(frame, display: false)
        canvasView.frame = NSRect(origin: .zero, size: frame.size)
        canvasView.reset()
        canvasView.appendPoint(Self.localPoint(cocoaPoint, in: frame))

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
    }

    func appendPoint(_ cgPoint: CGPoint) {
        let cocoaPoint = Self.cocoaPoint(fromCG: cgPoint)
        let local = Self.localPoint(cocoaPoint, in: activeScreenFrame)
        canvasView.appendPoint(local)
    }

    func updateHUD(label: String, detail: String, matched: Bool) {
        canvasView.hudLabel = label
        canvasView.hudDetail = detail
        canvasView.hudMatched = matched
        canvasView.needsDisplay = true
    }

    func flashHUD(label: String, detail: String, matched: Bool, nearCocoaPoint cocoaPoint: NSPoint, config: NativeConfig) {
        generation &+= 1
        let currentGen = generation
        applyConfig(config)

        let screen = Self.screen(containing: cocoaPoint) ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        activeScreenFrame = frame

        panel.setFrame(frame, display: false)
        canvasView.frame = NSRect(origin: .zero, size: frame.size)
        canvasView.reset()
        canvasView.hudLabel = label
        canvasView.hudDetail = detail
        canvasView.hudMatched = matched
        canvasView.needsDisplay = true

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.generation == currentGen else { return }
            self.finish()
        }
    }

    func finish() {
        let currentGen = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGen else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1.0
                self.canvasView.reset()
            }
        })
    }

    func hideImmediately() {
        generation &+= 1
        panel.orderOut(nil)
        panel.alphaValue = 1.0
        canvasView.reset()
    }

    private static func cocoaPoint(fromCG cgPoint: CGPoint) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height
            ?? CGDisplayBounds(CGMainDisplayID()).height
        return NSPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
    }

    private static func screen(containing cocoaPoint: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSPointInRect(cocoaPoint, $0.frame) }
    }

    private static func localPoint(_ cocoaPoint: NSPoint, in screenFrame: NSRect) -> NSPoint {
        NSPoint(
            x: cocoaPoint.x - screenFrame.origin.x,
            y: cocoaPoint.y - screenFrame.origin.y
        )
    }

    private static func parseHexColor(_ hex: String) -> NSColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        guard cleaned.count == 6 || cleaned.count == 8, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        if cleaned.count == 6 {
            let r = CGFloat((value >> 16) & 0xFF) / 255.0
            let g = CGFloat((value >> 8) & 0xFF) / 255.0
            let b = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        } else {
            let r = CGFloat((value >> 24) & 0xFF) / 255.0
            let g = CGFloat((value >> 16) & 0xFF) / 255.0
            let b = CGFloat((value >> 8) & 0xFF) / 255.0
            let a = CGFloat(value & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
    }
}

private final class OverlayCanvasView: NSView {
    var showTrail = true
    var showHUD = true
    var trailColor: NSColor = .systemBlue
    var trailWidth: CGFloat = 3.0

    var hudLabel: String = ""
    var hudDetail: String = ""
    var hudMatched: Bool = false

    private var points: [NSPoint] = []

    func reset() {
        points.removeAll(keepingCapacity: true)
        hudLabel = ""
        hudDetail = ""
        hudMatched = false
        needsDisplay = true
    }

    func appendPoint(_ point: NSPoint) {
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 1.5 {
            return
        }
        points.append(point)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if showTrail, !points.isEmpty {
            drawTrail()
        }
        if showHUD, (!hudLabel.isEmpty || !hudDetail.isEmpty) {
            drawHUD()
        }
    }

    private func drawTrail() {
        let dotRadius = max(trailWidth * 1.6, 4.5)
        let start = points[0]
        let dotRect = NSRect(
            x: start.x - dotRadius,
            y: start.y - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        )
        trailColor.withAlphaComponent(0.95).setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        guard points.count > 1 else { return }

        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = trailWidth
        path.move(to: points[0])

        if points.count == 2 {
            path.line(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = NSPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.curve(to: mid, controlPoint1: points[i], controlPoint2: points[i])
            }
            path.line(to: points[points.count - 1])
        }

        trailColor.withAlphaComponent(0.9).setStroke()
        path.stroke()
    }

    private func drawHUD() {
        let titleColor: NSColor = hudMatched
            ? .white
            : NSColor(white: 1.0, alpha: 0.55)
        let detailColor: NSColor = hudMatched
            ? NSColor(white: 1.0, alpha: 0.78)
            : NSColor(white: 1.0, alpha: 0.42)

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
            .foregroundColor: titleColor,
        ]
        let detailAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: detailColor,
        ]

        let titleStr = NSAttributedString(string: hudLabel, attributes: titleAttrs)
        let detailStr = NSAttributedString(string: hudDetail, attributes: detailAttrs)

        let titleSize = hudLabel.isEmpty ? .zero : titleStr.size()
        let detailSize = hudDetail.isEmpty ? .zero : detailStr.size()
        let spacing: CGFloat = (!hudLabel.isEmpty && !hudDetail.isEmpty) ? 4.0 : 0.0

        let horizontalPad: CGFloat = 24.0
        let verticalPad: CGFloat = 14.0
        let contentWidth = max(titleSize.width, detailSize.width)
        let contentHeight = titleSize.height + spacing + detailSize.height

        let pillWidth = max(140.0, contentWidth + horizontalPad * 2)
        let pillHeight = contentHeight + verticalPad * 2
        let pillRect = NSRect(
            x: (bounds.width - pillWidth) * 0.5,
            y: (bounds.height - pillHeight) * 0.5,
            width: pillWidth,
            height: pillHeight
        )

        let bgPath = NSBezierPath(roundedRect: pillRect, xRadius: 14, yRadius: 14)
        NSColor(white: 0.08, alpha: hudMatched ? 0.85 : 0.68).setFill()
        bgPath.fill()

        NSColor(white: 1.0, alpha: hudMatched ? 0.18 : 0.10).setStroke()
        bgPath.lineWidth = 1.0
        bgPath.stroke()

        var cursorY = pillRect.maxY - verticalPad
        if !hudLabel.isEmpty {
            cursorY -= titleSize.height
            let titleOrigin = NSPoint(
                x: pillRect.midX - titleSize.width * 0.5,
                y: cursorY
            )
            titleStr.draw(at: titleOrigin)
            cursorY -= spacing
        }
        if !hudDetail.isEmpty {
            cursorY -= detailSize.height
            let detailOrigin = NSPoint(
                x: pillRect.midX - detailSize.width * 0.5,
                y: cursorY
            )
            detailStr.draw(at: detailOrigin)
        }
    }
}
