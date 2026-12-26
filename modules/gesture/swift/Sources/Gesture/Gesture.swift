import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import IOKit.hid
import ServiceManagement

private let kTackSyntheticTag: Int64 = 0x5441434B // "TACK"

@MainActor
func tackDocumentWindow(_ window: NSWindow?) -> NSWindow? {
    guard let window, !(window is NSPanel), window.level == .normal,
          window.isVisible, window.styleMask.contains(.titled),
          window.sheetParent == nil, window.attachedSheet == nil else { return nil }
    return window
}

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

// Capture suppresses gestures, but physical wheel preferences still apply to the target app.
func usesMouseWheelPreferences(captureActive: Bool, tracking: Bool) -> Bool {
    captureActive || !tracking
}

func applyMouseWheelPreferences(_ event: CGEvent, reverse: Bool, speed: Double) {
    guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
          event.getIntegerValueField(.eventSourceUserData) != kTackSyntheticTag else { return }
    let scale = (reverse ? -1.0 : 1.0) * (speed > 0 ? speed : 1)
    guard scale != 1 else { return }
    let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    let f1 = event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1)
    var newD1 = Int64((Double(d1) * scale).rounded())
    if d1 != 0 && newD1 == 0 {
        newD1 = (Double(d1) * scale) >= 0 ? 1 : -1
    }
    let newP1 = Int64((Double(p1) * scale).rounded())
    let newF1 = Int64((Double(f1) * scale).rounded())
    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: newD1)
    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: newP1)
    event.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: newF1)
}

/// Converts a swallowed right-drag/up gesture event into `.mouseMoved` so WindowServer
/// keeps the session cursor position synchronized without delivering right-button events.
internal func convertGestureEventToMouseMoved(_ event: CGEvent) {
    event.type = .mouseMoved
    event.setIntegerValueField(.mouseEventButtonNumber, value: 0)
    event.setIntegerValueField(.mouseEventClickState, value: 0)
}

internal func resolveGestureWheelDelta(_ deltaY: Int64, isContinuous: Bool, reverseScroll: Bool) -> Int64 {
    (!isContinuous && reverseScroll) ? -deltaY : deltaY
}

internal func shouldBypassRightGesture(flags: CGEventFlags) -> Bool {
    flags.contains(.maskAlternate)
}

struct RecorderProtection {
    var shortcut = false
    var overPad = false

    func bypass(_ type: CGEventType, local: Bool, tracking: Bool) -> Bool {
        guard local else { return false }
        switch type {
        case .keyDown, .keyUp: return shortcut
        case .rightMouseDown: return overPad && !tracking
        default: return false
        }
    }
}

final class MacGestureService: Service, @unchecked Sendable {
    private let lock = NSLock()
    private var config = NativeConfig(
        gesturesEnabled: false,
        layoutIsland: false, layoutEdges: false, dockMinimize: false,
        layoutShake: false, dockPreview: false, missionControlPro: false,
        layoutGap: 0, layoutExcluded: [],
        threshold: 12.0,
        idleCancelMs: 1000,
        showTrail: true,
        showHUD: true,
        trailColor: "#38BDF8",
        trailWidth: 3.0,
        excludedBundleIDs: [],
        buttonsEnabled: false,
        interceptMiddle: false,
        interceptBack: false,
        interceptForward: false,
        divertLogiModeShift: false,
        reverseScroll: false,
        scrollSpeed: 1.0,
        smoothScroll: false,
        defaultInterceptButtons: [],
        defaultDivertLogiCIDs: [],
        mouseProfiles: [],
        switcherHotkeyKey: "",
        switcherHotkeyCmd: false,
        switcherHotkeyOpt: false,
        switcherHotkeyCtrl: false,
        switcherHotkeyShift: false,
        switcherShortcutMode: "grid",
        switcherFilterCurrentScreen: false,
        keyboardBacklightHotkeyKey: "",
        keyboardBacklightHotkeyCmd: false,
        keyboardBacklightHotkeyOpt: false,
        keyboardBacklightHotkeyCtrl: false,
        keyboardBacklightHotkeyShift: false,
        screenCleanHotkeyKey: "",
        screenCleanHotkeyCmd: false,
        screenCleanHotkeyOpt: false,
        screenCleanHotkeyCtrl: false,
        screenCleanHotkeyShift: false,
        keyboardLockHotkeyKey: "",
        keyboardLockHotkeyCmd: false,
        keyboardLockHotkeyOpt: false,
        keyboardLockHotkeyCtrl: false,
        keyboardLockHotkeyShift: false,
        pinnedApps: [],
        runningAppOrder: []
    )
    private var precompiledConfig = PrecompiledGestureConfig.empty
    private var frontmostAppCache = FrontmostAppCache()
    private var onEvent: (@Sendable (Event) -> Void)?
    private var auxEventHandler: (@Sendable (Event) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    private var isTracking = false
    private let smoothScroller = SmoothScrollAnimator()
    private var isGestureActive = false
    private var isCancelled = false
    private var wheelTriggered = false
    private var lastWheelTime: CFAbsoluteTime = 0
    private var activeBundleID = ""
    private var startPoint = CGPoint.zero
    private var lastEmittedPoint = CGPoint.zero
    private var lastIdleResetPoint = CGPoint.zero
    private var downFlags: CGEventFlags = []
    private var downClickState: Int64 = 1
    private var replayBypassUntil: CFAbsoluteTime = 0
    private var replayBypassDown: Int = 0
    private var replayBypassUp: Int = 0
    private var idleWorkItem: DispatchWorkItem?
    private var pendingOverlayPoints: [CGPoint] = []
    private var overlayFlushScheduled = false
    private var swallowedOtherButtons = Set<Int64>()
    private var mouseTracker: MouseDeviceTracker?
    private var logiController: LogiHIDPPController?
    private var switcherHoldModMask: CGEventFlags = []

    private var currentActiveBundleID: String?
    private var previousActiveBundleID: String?
    private var appObserver: NSObjectProtocol?
    private var inputSourceObserver: NSObjectProtocol?

    @MainActor
    private lazy var overlay = OverlayController()
    @MainActor
    private lazy var inputSourceHUD = InputSourceHUDController()
    @MainActor private lazy var windowLayout = WindowLayout()
    private let missionControl = MissionControlPro()

    private let switcher = WindowSwitcherController()
    private let bleController = BLEUnlockController()
    private var lastBLEStatusKey = ""
    private var controlCenterVisibleFlag = false
    private let btDevicesController = BluetoothDevicesController()
    private let keepAwakeController = KeepAwakeController()
    private let cleanLockController = CleanLockController()
    private let holdCombo = HoldComboEngine()
    private var recorder = RecorderProtection()
    private let powerUIController = PowerUIBatteryController()
    private let displayManager = DisplayManager()
    @MainActor
    private lazy var controlCenter = ControlCenterController()
    @MainActor private lazy var menuBarMetrics = MenuBarMetrics()
    private var captureObserver: NSObjectProtocol?
    private var textHistoryOpenObserver: NSObjectProtocol?
    private var textSettingsOpenObserver: NSObjectProtocol?
    private var textHistoryChangedObserver: NSObjectProtocol?
    private var captureActive = false

    init() {
        captureObserver = NotificationCenter.default.addObserver(
            forName: .init("dev.sgaxun.tack.capture.active"), object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let active = note.object as? Bool else { return }
            self.lock.lock()
            self.captureActive = active
            let interrupted = active && self.isTracking
            let callback = self.onEvent
            if interrupted {
                self.idleWorkItem?.cancel()
                self.isTracking = false
                self.isGestureActive = false
                self.wheelTriggered = false
            }
            self.lock.unlock()
            if interrupted {
                Task { @MainActor in self.overlay.finish() }
                callback?(Event(kind: "cancel", x: 0, y: 0, bundleID: "", extra: ""))
            }
        }
        bleController.onStatusChange = { [weak self] in
            guard let self else { return }
            let scanning = self.bleController.isScanning
            let stateKey = self.bleController.statusSummaryKey
            self.lock.lock()
            let ccVisible = self.controlCenterVisibleFlag
            let stateChanged = stateKey != self.lastBLEStatusKey
            if stateChanged {
                self.lastBLEStatusKey = stateKey
            }
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            guard ccVisible || scanning || stateChanged else { return }
            callback?(Event(kind: "ble_status_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }
        btDevicesController.onDevicesChanged = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "bt_devices_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }
        keepAwakeController.onStatusChange = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "keep_awake_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }
        cleanLockController.onStatusChange = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "clean_lock_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }
        displayManager.onDisplaysChanged = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "displays_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }
        precompiledConfig = PrecompiledGestureConfig.compile(from: config)
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            let bid = frontApp.bundleIdentifier ?? ""
            frontmostAppCache = FrontmostAppCache(
                pid: frontApp.processIdentifier,
                bundleID: bid,
                isExcluded: precompiledConfig.excludedBundleIDs.contains(bid)
            )
            if !bid.isEmpty {
                currentActiveBundleID = bid
            }
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let bid = app.bundleIdentifier ?? ""
            let pid = app.processIdentifier
            self.lock.lock()
            self.frontmostAppCache = FrontmostAppCache(
                pid: pid,
                bundleID: bid,
                isExcluded: self.precompiledConfig.excludedBundleIDs.contains(bid)
            )
            if app.activationPolicy == .regular, !bid.isEmpty {
                if let cur = self.currentActiveBundleID, cur != bid {
                    self.previousActiveBundleID = cur
                }
                self.currentActiveBundleID = bid
                let callback = self.auxEventHandler ?? self.onEvent
                self.lock.unlock()
                callback?(Event(kind: "frontmost_app_changed", x: 0, y: 0, bundleID: bid, extra: app.localizedName ?? ""))
            } else {
                self.lock.unlock()
            }
        }
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "input_source_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }

        textHistoryOpenObserver = NotificationCenter.default.addObserver(
            forName: .init("dev.sgaxun.tack.openTextHistory"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "open_text_history", x: 0, y: 0, bundleID: "", extra: ""))
        }

        textSettingsOpenObserver = NotificationCenter.default.addObserver(
            forName: .init("dev.sgaxun.tack.openTextSettings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "open_text_settings", x: 0, y: 0, bundleID: "", extra: ""))
        }

        textHistoryChangedObserver = NotificationCenter.default.addObserver(
            forName: .init("dev.sgaxun.tack.textHistoryChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let callback = self.auxEventHandler ?? self.onEvent
            self.lock.unlock()
            callback?(Event(kind: "text_history_changed", x: 0, y: 0, bundleID: "", extra: ""))
        }

        let tracker = MouseDeviceTracker { [weak self] in
            self?.notifyMouseDevicesChanged()
        }
        self.mouseTracker = tracker
        tracker.start()

        let logi = createLogiController(cfg: config)
        self.logiController = logi
        logi.start()
    }

    deinit {
        if let captureObserver { NotificationCenter.default.removeObserver(captureObserver) }
        if let textHistoryOpenObserver { NotificationCenter.default.removeObserver(textHistoryOpenObserver) }
        if let textSettingsOpenObserver { NotificationCenter.default.removeObserver(textSettingsOpenObserver) }
        if let textHistoryChangedObserver { NotificationCenter.default.removeObserver(textHistoryChangedObserver) }
        if let obs = appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let inputObs = inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(inputObs)
        }
        mouseTracker?.stop()
        logiController?.stop()
        cleanLockController.stop()
        holdCombo.stop()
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

    func isInputMonitoringTrusted() -> Bool {
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            return false
        }
        lock.lock()
        let controller = logiController
        lock.unlock()
        if let controller, controller.hasPermissionDenied() {
            return false
        }
        return true
    }

    func requestInputMonitoring() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    func isScreenRecordingTrusted() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    func openScreenRecordingSettings() throws {
        _ = CGRequestScreenCaptureAccess()
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            throw GestureServiceError.failedToOpenSettings
        }
        if !NSWorkspace.shared.open(url) {
            throw GestureServiceError.failedToOpenSettings
        }
    }

    func openInputMonitoringSettings() throws {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else {
            throw GestureServiceError.failedToOpenSettings
        }
        if !NSWorkspace.shared.open(url) {
            throw GestureServiceError.failedToOpenSettings
        }
    }

    func openDisplaySettings() throws {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") else {
            throw GestureServiceError.failedToOpenSettings
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
    }

    func logiDeviceStatus() -> String {
        lock.lock()
        let controller = logiController
        let cfg = config
        lock.unlock()
        if let controller {
            let (defaultCIDs, perDeviceCIDs) = buildLogiDivertConfig(cfg)
            return controller.statusString(
                defaultCIDs: defaultCIDs,
                perDeviceCIDs: perDeviceCIDs,
                inputMonitoringTrusted: isInputMonitoringTrusted()
            )
        }
        return "未检测到罗技 HID++ 鼠标"
    }

    func reconnectLogiDevices() {
        lock.lock()
        let old = logiController
        let currentCfg = config
        logiController = nil
        lock.unlock()

        old?.stop()
        let controller = createLogiController(cfg: currentCfg)
        lock.lock()
        self.logiController = controller
        lock.unlock()
        controller.start()
    }

    func connectedMice() -> [MouseDeviceInfo] {
        let tracked = mouseTracker?.connectedDevices() ?? []
        lock.lock()
        let logiStates = logiController?.deviceStates() ?? []
        lock.unlock()

        var byProduct: [String: MouseDeviceInfo] = [:]
        var order: [String] = []

        for dev in tracked {
            let key = dev.product.lowercased()
            if byProduct[key] == nil {
                order.append(key)
            }
            byProduct[key] = MouseDeviceInfo(
                product: dev.product,
                vendorID: dev.vendorID,
                productID: dev.productID,
                transport: dev.transport,
                isLogitech: dev.vendorID == 0x046D,
                logiHIDPPReady: false,
                logiPermDenied: false,
                logiSpecialCIDs: []
            )
        }

        for ls in logiStates {
            let key = ls.product.lowercased()
            if var existing = byProduct[key] {
                existing.isLogitech = true
                existing.logiHIDPPReady = ls.hidppReady
                existing.logiPermDenied = ls.permDenied
                existing.logiSpecialCIDs = ls.specialCIDs.map { Int($0) }
                byProduct[key] = existing
            } else {
                // e.g. Unifying/Bolt receiver subdevice where HID++ product differs or mouse interface wasn't matched
                order.append(key)
                byProduct[key] = MouseDeviceInfo(
                    product: ls.product,
                    vendorID: 0x046D,
                    productID: 0,
                    transport: ls.transport,
                    isLogitech: true,
                    logiHIDPPReady: ls.hidppReady,
                    logiPermDenied: ls.permDenied,
                    logiSpecialCIDs: ls.specialCIDs.map { Int($0) }
                )
            }
        }

        return order.compactMap { byProduct[$0] }.sorted {
            $0.product.localizedCaseInsensitiveCompare($1.product) == .orderedAscending
        }
    }

    func refreshMice() {
        mouseTracker?.refresh()
        reconnectLogiDevices()
        notifyMouseDevicesChanged()
    }

    private func notifyMouseDevicesChanged() {
        lock.lock()
        let callback = auxEventHandler ?? onEvent
        lock.unlock()
        callback?(Event(kind: "mouse_devices_changed", x: 0, y: 0, bundleID: "", extra: ""))
    }

    private func buildLogiDivertConfig(_ cfg: NativeConfig) -> (Set<UInt16>, [String: Set<UInt16>]) {
        var defaultCIDs = Set<UInt16>()
        if cfg.buttonsEnabled {
            for cid in cfg.defaultDivertLogiCIDs where cid > 0 && cid <= 0xFFFF {
                defaultCIDs.insert(UInt16(cid))
            }
            if cfg.divertLogiModeShift && defaultCIDs.isEmpty {
                defaultCIDs.insert(0x00C4)
            }
        }
        var perDevice: [String: Set<UInt16>] = [:]
        for p in cfg.mouseProfiles {
            let key = p.product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            var cids = Set<UInt16>()
            if p.buttonsEnabled {
                for cid in p.divertLogiCIDs where cid > 0 && cid <= 0xFFFF {
                    cids.insert(UInt16(cid))
                }
            }
            perDevice[key] = cids
        }
        return (defaultCIDs, perDevice)
    }

    private func createLogiController(cfg: NativeConfig) -> LogiHIDPPController {
        let (defaultCIDs, perDeviceCIDs) = buildLogiDivertConfig(cfg)
        return LogiHIDPPController(
            defaultDivertCIDs: defaultCIDs,
            perDeviceDivertCIDs: perDeviceCIDs,
            onButtonPressed: { [weak self] product, cid in
                self?.handleLogiButtonPressed(product: product, cid: cid)
            },
            onDevicesChanged: { [weak self] in
                self?.notifyMouseDevicesChanged()
            }
        )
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

    func sfSymbolBadgePNG(symbol: String, bgHex: String) -> Data {
        let px = 44
        let ptSize = NSSize(width: 22, height: 22)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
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
        rep.size = ptSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let bgColor = Self.parseHexColor(bgHex)
        bgColor.setFill()
        let path = NSBezierPath(roundedRect: NSRect(origin: .zero, size: ptSize), xRadius: 5.5, yRadius: 5.5)
        path.fill()

        if let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            let sym = base.withSymbolConfiguration(cfg) ?? base
            let tinted = NSImage(size: sym.size)
            tinted.lockFocus()
            NSColor.white.set()
            let r = NSRect(origin: .zero, size: sym.size)
            sym.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
            r.fill(using: .sourceIn)
            tinted.unlockFocus()

            let drawSize = sym.size
            let drawOrigin = NSPoint(
                x: (ptSize.width - drawSize.width) * 0.5,
                y: (ptSize.height - drawSize.height) * 0.5
            )
            tinted.draw(in: NSRect(origin: drawOrigin, size: drawSize), from: .zero, operation: .sourceOver, fraction: 1.0)
        }

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    func trayBatteryPNG(percent: Int, state: String) -> Data {
        let pxW = 66
        let pxH = 36
        let ptSize = NSSize(width: 33, height: 18)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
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
        rep.size = ptSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let pct = max(0, min(100, percent))
        let bodyRect = NSRect(x: 1.0, y: 2.5, width: 28.5, height: 13.0)
        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 3.8, yRadius: 3.8)

        // Translucent track background
        NSColor.black.withAlphaComponent(0.36).setFill()
        bodyPath.fill()

        // Proportional solid fill clipped to rounded pill
        if pct > 0 {
            NSGraphicsContext.saveGraphicsState()
            bodyPath.addClip()
            let fillW = bodyRect.width * CGFloat(pct) / 100.0
            let fillRect = NSRect(x: bodyRect.minX, y: bodyRect.minY, width: fillW, height: bodyRect.height)
            NSColor.black.withAlphaComponent(0.96).setFill()
            fillRect.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // Terminal nub on right
        let nubRect = NSRect(x: 30.3, y: 6.75, width: 1.7, height: 4.5)
        let nubPath = NSBezierPath(roundedRect: nubRect, xRadius: 0.85, yRadius: 0.85)
        NSColor.black.withAlphaComponent(pct >= 99 ? 0.85 : 0.55).setFill()
        nubPath.fill()

        // Determine status symbol
        let symbolName: String?
        switch state {
        case "paused":
            symbolName = "powerplug.fill"
        case "charging":
            symbolName = "bolt.fill"
        case "discharging":
            symbolName = "arrow.down"
        default:
            symbolName = nil
        }

        let hasSym = (symbolName != nil)
        let isThreeDigit = (pct >= 100)
        let fontSize: CGFloat
        if hasSym {
            fontSize = isThreeDigit ? 8.0 : 9.5
        } else {
            fontSize = isThreeDigit ? 8.8 : 10.0
        }

        let textStr = "\(pct)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        let textSize = textStr.size(withAttributes: attrs)

        var symImg: NSImage?
        var symSize = NSSize.zero
        if let symbolName, let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let symPt: CGFloat = isThreeDigit ? 7.2 : 8.0
            let cfg = NSImage.SymbolConfiguration(pointSize: symPt, weight: .bold)
            let sym = base.withSymbolConfiguration(cfg) ?? base
            symSize = sym.size
            let tinted = NSImage(size: symSize)
            tinted.lockFocus()
            NSColor.black.set()
            let r = NSRect(origin: .zero, size: symSize)
            sym.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
            r.fill(using: .sourceIn)
            tinted.unlockFocus()
            symImg = tinted
        }

        let gap: CGFloat = symImg != nil ? 1.0 : 0.0
        let totalW = textSize.width + gap + symSize.width
        let startX = bodyRect.midX - totalW * 0.5
        let textY = bodyRect.midY - textSize.height * 0.5

        // Render number + symbol into an offscreen mask and punch out of the pill
        let maskImg = NSImage(size: bodyRect.size)
        maskImg.lockFocus()
        let localTextOrigin = NSPoint(x: startX - bodyRect.minX, y: textY - bodyRect.minY)
        textStr.draw(at: localTextOrigin, withAttributes: attrs)
        if let symImg {
            let symX = (startX - bodyRect.minX) + textSize.width + gap
            let symY = (bodyRect.height - symSize.height) * 0.5
            symImg.draw(in: NSRect(origin: NSPoint(x: symX, y: symY), size: symSize), from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        maskImg.unlockFocus()

        maskImg.draw(in: bodyRect, from: .zero, operation: .destinationOut, fraction: 1.0)

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    private static func parseHexColor(_ hex: String) -> NSColor {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var val: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&val)
        if clean.count == 6 {
            return NSColor(
                srgbRed: CGFloat((val >> 16) & 0xFF) / 255.0,
                green: CGFloat((val >> 8) & 0xFF) / 255.0,
                blue: CGFloat(val & 0xFF) / 255.0,
                alpha: 1.0
            )
        }
        return .systemBlue
    }

    func setConfig(cfg: NativeConfig) {
        let compiled = PrecompiledGestureConfig.compile(from: cfg)
        lock.lock()
        config = cfg
        precompiledConfig = compiled
        frontmostAppCache.isExcluded = compiled.excludedBundleIDs.contains(frontmostAppCache.bundleID)
        let controller = logiController
        lock.unlock()

        let (defaultCIDs, perDeviceCIDs) = buildLogiDivertConfig(cfg)
        controller?.setDivertConfig(defaultCIDs: defaultCIDs, perDeviceCIDs: perDeviceCIDs)

        Task { @MainActor [weak self] in
            self?.overlay.applyConfig(cfg)
            self?.windowLayout.configure(cfg)
            let excluded = Set(cfg.layoutExcluded)
            self?.missionControl.configure(enabled: cfg.missionControlPro, excluded: excluded)
            self?.switcher.configureDockPreview(enabled: cfg.dockPreview, excluded: excluded)
            self?.switcher.configureScreenFilter(enabled: cfg.switcherFilterCurrentScreen)
            self?.switcher.updatePinnedApps(cfg.pinnedApps, runningAppOrder: cfg.runningAppOrder)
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
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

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
            guard let rl = CFRunLoopGetCurrent() else {
                ready.signal()
                return
            }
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
        isCancelled = false
        wheelTriggered = false
        lastWheelTime = 0
        activeBundleID = ""
        startPoint = .zero
        lastEmittedPoint = .zero
        lastIdleResetPoint = .zero
        downFlags = []
        downClickState = 1
        replayBypassUntil = 0
        replayBypassDown = 0
        replayBypassUp = 0
        idleWorkItem = nil
        pendingOverlayPoints.removeAll(keepingCapacity: true)
        overlayFlushScheduled = false
        swallowedOtherButtons.removeAll()
        switcherHoldModMask = []
        lock.unlock()
        switcher.resetKeys()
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

        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.overlay.hideImmediately()
                self?.windowLayout.cancel()
            }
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

    func showInputHUD(sourceID: String, shortLabel: String, fullName: String, position: String) {
        Task { @MainActor [weak self] in
            self?.inputSourceHUD.show(sourceID: sourceID, shortLabel: shortLabel, fullName: fullName, position: position)
        }
    }

    func setHoldComboConfig(cfg: HoldComboConfigNative) {
        holdCombo.updateConfig(cfg)
    }

    func setHoldComboPaused(paused: Bool) {
        lock.withLock { recorder.shortcut = paused }
        if paused { holdCombo.cancelPending() }
    }

    func setGesturePadHovered(hovered: Bool) {
        lock.withLock { recorder.overPad = hovered }
    }

    func sendShortcut(key: String, cmd: Bool, opt: Bool, ctrl: Bool, shift: Bool) throws {
        guard let keyCode = Self.virtualKeyCode(for: key) else {
            throw GestureServiceError.unknownKey(key)
        }
        if cmd && !opt && !ctrl && !shift,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
           [kVK_ANSI_W, kVK_ANSI_Q, kVK_ANSI_H, kVK_ANSI_M].contains(Int(keyCode)) {
            DispatchQueue.main.async {
                guard NSApp.isActive, let window = tackDocumentWindow(NSApp.keyWindow) else { return }
                switch Int(keyCode) {
                case kVK_ANSI_H: NSApp.hide(nil)
                case kVK_ANSI_M: window.performMiniaturize(nil)
                default: window.performClose(nil)
                }
            }
            return
        }

        var flags: CGEventFlags = []
        if cmd { flags.insert(.maskCommand) }
        if opt { flags.insert(.maskAlternate) }
        if ctrl { flags.insert(.maskControl) }
        if shift { flags.insert(.maskShift) }
        if Self.needsSecondaryFn(for: keyCode) {
            flags.insert(.maskSecondaryFn)
        }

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

    private static func needsSecondaryFn(for keyCode: CGKeyCode) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
             kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete:
            return true
        default:
            return false
        }
    }

    func performSystemAction(action: String) throws {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let frontApp = NSWorkspace.shared.frontmostApplication
            let local = frontApp?.processIdentifier == getpid()
            switch action {
            case "capture_capture", "capture_pin", "capture_toggle", "capture_shelf", "capture_qr", "capture_ocr":
                self.lock.lock()
                let callback = self.auxEventHandler ?? self.onEvent
                self.lock.unlock()
                callback?(Event(kind: "capture_action", x: 0, y: 0, bundleID: "",
                                extra: String(action.dropFirst("capture_".count))))
            case "quit_app":
                guard let front = frontApp else { return }
                if local {
                    tackDocumentWindow(NSApp.keyWindow)?.performClose(nil)
                    return
                }
                if front.bundleIdentifier == "com.apple.finder" {
                    return
                }
                front.terminate()

            case "hide_app":
                if local { NSApp.hide(nil) } else { frontApp?.hide() }

            case "hide_others":
                guard let front = frontApp else { return }
                let frontPID = front.processIdentifier
                for app in NSWorkspace.shared.runningApplications {
                    guard app.activationPolicy == .regular else { continue }
                    guard app.processIdentifier != frontPID else { continue }
                    app.hide()
                }

            case "minimize_window":
                if local {
                    tackDocumentWindow(NSApp.keyWindow)?.performMiniaturize(nil)
                    return
                }
                guard let front = frontApp,
                      let win = Self.focusedAXWindow(for: front.processIdentifier) else { return }
                AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue)

            case let action where action == "maximize_window" || action.hasPrefix("layout_"):
                let name = action == "maximize_window" ? "maximize" : String(action.dropFirst("layout_".count))
                if local {
                    if let window = tackDocumentWindow(NSApp.keyWindow) {
                        self.windowLayout.performLocal(name, on: window)
                    }
                    return
                }
                guard let front = frontApp,
                      let win = Self.focusedAXWindow(for: front.processIdentifier) else { return }
                self.windowLayout.perform(name, on: win, app: front)

            case "toggle_fullscreen":
                if local {
                    tackDocumentWindow(NSApp.keyWindow)?.toggleFullScreen(nil)
                    return
                }
                guard let front = frontApp,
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

            case "space_left":
                Self.postKeyWithFlags(CGKeyCode(kVK_LeftArrow), flags: [.maskControl, .maskSecondaryFn])

            case "space_right":
                Self.postKeyWithFlags(CGKeyCode(kVK_RightArrow), flags: [.maskControl, .maskSecondaryFn])

            case "window_switcher":
                self.lock.lock()
                let pinned = self.config.pinnedApps
                let runningOrder = self.config.runningAppOrder
                let callback = self.onEvent
                self.lock.unlock()
                self.switcher.toggle(pinnedApps: pinned, runningAppOrder: runningOrder) { kind, bid, name in
                    callback?(Event(kind: kind, x: 0, y: 0, bundleID: bid, extra: name))
                }

            case "window_switcher_compact":
                self.lock.lock()
                let pinned = self.config.pinnedApps
                let runningOrder = self.config.runningAppOrder
                let callback = self.onEvent
                self.lock.unlock()
                self.switcher.toggleCompact(pinnedApps: pinned, runningAppOrder: runningOrder) { kind, bid, name in
                    callback?(Event(kind: kind, x: 0, y: 0, bundleID: bid, extra: name))
                }

            case "screen_clean":
                let cur = self.cleanLockController.getStatus().screenCleanActive
                try? self.setScreenClean(active: !cur)

            case "lock_keyboard":
                let cur = self.cleanLockController.getStatus().keyboardLockActive
                try? self.setKeyboardLock(active: !cur)

            default:
                break
            }
        }
    }

    func setBLEConfig(cfg: BLEConfig) throws {
        bleController.setConfig(cfg)
    }

    func getBLEStatus() throws -> BLEStatus {
        bleController.getStatus()
    }

    func startBLEScan() throws {
        bleController.startScan()
    }

    func stopBLEScan() throws {
        bleController.stopScan()
    }

    func getBLEScannedDevices() throws -> [BLEDeviceInfo] {
        bleController.getScannedDevices()
    }

    func setBLEPassword(password: String) throws {
        try bleController.setPassword(password)
    }

    func clearBLEPassword() throws {
        bleController.clearPassword()
    }

    func hasBLEPassword() throws -> Bool {
        bleController.hasPassword()
    }

    func lockScreenNow() throws {
        bleController.lockScreenNow()
    }

    func currentWiFiSSID() -> String {
        bleController.currentWiFiSSID(forceRefresh: true)
    }

    func locationAuthStatus() -> String {
        bleController.locationAuthStatus()
    }

    func openLocationSettings() throws {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func setBluetoothDeviceSettings(cfg: BluetoothDeviceSettings) throws {
        btDevicesController.setSettings(cfg)
    }

    func getBluetoothDevices() throws -> [BluetoothDeviceBattery] {
        btDevicesController.getDevices()
    }

    func connectBluetoothDevice(deviceID: String) throws {
        btDevicesController.connectDevice(id: deviceID)
    }

    func disconnectBluetoothDevice(deviceID: String) throws {
        btDevicesController.disconnectDevice(id: deviceID)
    }

    func setBluetoothAudioOutput(deviceID: String) throws {
        btDevicesController.setAudioOutput(id: deviceID)
    }

    func previewBluetoothHUD() throws {
        btDevicesController.previewHUD()
    }

    func setAuxEventHandler(onEvent: @escaping @Sendable (Event) -> Void) {
        lock.lock()
        auxEventHandler = onEvent
        lock.unlock()
    }

    func configureMenuBar(options: MenuBarOptions, onIcon: @escaping @Sendable (Data, [MenuBarColumn]) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.menuBarMetrics.configure(options, sensors: self.controlCenter.readSensors, onIcon: onIcon)
        }
    }

    func setSystemMonitorEnabled(enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.controlCenter.setMonitorEnabled(enabled)
        }
    }

    func setMonitorReader(read: @escaping @Sendable () -> MonitorSensors) {
        DispatchQueue.main.async { [weak self] in
            self?.controlCenter.readSensors = read
        }
    }

    func menuOptionDown() -> Bool {
        NSEvent.modifierFlags.contains(.option)
    }

    func toggleControlCenter(trayX: Double, trayY: Double, trayW: Double, trayH: Double, page: String) throws {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ensureControlCenterCallback()
            self.controlCenter.toggle(trayX: trayX, trayY: trayY, trayW: trayW, trayH: trayH, page: page)
        }
    }

    func updateControlCenter(state: ControlCenterState) throws {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ensureControlCenterCallback()
            self.controlCenter.update(state: state)
        }
    }

    func hideControlCenter() throws {
        DispatchQueue.main.async { [weak self] in
            self?.controlCenter.hide()
        }
    }

    func setKeepAwake(active: Bool, mode: String, durationMin: Int) throws {
        keepAwakeController.setKeepAwake(active: active, mode: mode, durationMin: durationMin)
    }

    func getKeepAwakeStatus() throws -> KeepAwakeStatus {
        keepAwakeController.getStatus()
    }

    private func resolveHotkeyParams(
        key: String,
        cmd: Bool,
        opt: Bool,
        ctrl: Bool,
        shift: Bool
    ) -> (CGKeyCode?, CGEventFlags, String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let code = Self.virtualKeyCode(for: trimmed) else {
            return (nil, [], "")
        }
        var flags: CGEventFlags = []
        var label = ""
        if ctrl { flags.insert(.maskControl); label += "⌃" }
        if opt { flags.insert(.maskAlternate); label += "⌥" }
        if shift { flags.insert(.maskShift); label += "⇧" }
        if cmd { flags.insert(.maskCommand); label += "⌘" }
        label += trimmed.uppercased()
        return (code, flags, label)
    }

    func setScreenClean(active: Bool) throws {
        if active {
            DispatchQueue.main.async { [weak self] in
                self?.controlCenter.hide()
            }
        }
        lock.lock()
        let cfg = config
        lock.unlock()
        let (code, flags, label) = resolveHotkeyParams(
            key: cfg.screenCleanHotkeyKey,
            cmd: cfg.screenCleanHotkeyCmd,
            opt: cfg.screenCleanHotkeyOpt,
            ctrl: cfg.screenCleanHotkeyCtrl,
            shift: cfg.screenCleanHotkeyShift
        )
        try cleanLockController.setScreenClean(
            active: active,
            hotkeyKeyCode: code,
            hotkeyFlags: flags,
            hotkeyLabel: label
        )
    }

    func setKeyboardLock(active: Bool) throws {
        if active {
            DispatchQueue.main.async { [weak self] in
                self?.controlCenter.hide()
            }
        }
        lock.lock()
        let cfg = config
        lock.unlock()
        let (code, flags, label) = resolveHotkeyParams(
            key: cfg.keyboardLockHotkeyKey,
            cmd: cfg.keyboardLockHotkeyCmd,
            opt: cfg.keyboardLockHotkeyOpt,
            ctrl: cfg.keyboardLockHotkeyCtrl,
            shift: cfg.keyboardLockHotkeyShift
        )
        try cleanLockController.setKeyboardLock(
            active: active,
            hotkeyKeyCode: code,
            hotkeyFlags: flags,
            hotkeyLabel: label
        )
    }

    func getCleanLockStatus() throws -> CleanLockStatus {
        cleanLockController.getStatus()
    }

    func getDisplays() throws -> [DisplayInfo] {
        displayManager.getDisplays()
    }

    func setDisplayBrightness(displayID: UInt32, level: Double) throws {
        try displayManager.setDisplayBrightness(displayID: displayID, level: level)
    }

    func setDisplayVolume(displayID: UInt32, level: Double) throws {
        try displayManager.setDisplayVolume(displayID: displayID, level: level)
    }

    func setDisplayMode(displayID: UInt32, modeIndex: Int) throws {
        try displayManager.setDisplayMode(displayID: displayID, modeIndex: modeIndex)
    }

    func setMainDisplay(displayID: UInt32) throws {
        try displayManager.setMainDisplay(displayID: displayID)
    }

    func setDisplayEnabled(displayID: UInt32, enabled: Bool) throws {
        try displayManager.setDisplayEnabled(displayID: displayID, enabled: enabled)
    }

    func setDisplayArrangement(items: [DisplayArrangementItem]) throws {
        try displayManager.setDisplayArrangement(items: items)
    }

    func getSystemVisualState() throws -> SystemVisualState {
        displayManager.getSystemVisualState()
    }

    func setDarkMode(enabled: Bool) throws {
        try displayManager.setDarkMode(enabled: enabled)
    }

    func setNightShift(enabled: Bool) throws {
        try displayManager.setNightShift(enabled: enabled)
    }

    func setTrueTone(enabled: Bool) throws {
        try displayManager.setTrueTone(enabled: enabled)
    }

    func setAutoBrightness(enabled: Bool) throws {
        try displayManager.setAutoBrightness(enabled)
    }

    func setKeyboardBacklightOff(off: Bool) throws {
        try displayManager.setKeyboardBacklightOff(off)
    }

    func setSyncExternalBrightness(enabled: Bool) throws {
        displayManager.setSyncExternalBrightness(enabled)
    }

    func setBrightnessKeyMode(mode: String) throws {
        displayManager.setBrightnessKeyMode(mode: mode)
    }

    func displayWallpaperPNG(displayID: UInt32) -> Data {
        displayManager.displayWallpaperPNG(displayID: displayID)
    }

    private static let batteryDaemonPlist = "dev.sgaxun.tack.smc.plist"

    private static func mapSMStatus(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled:
            return "enabled"
        case .requiresApproval:
            return "requires_approval"
        case .notRegistered:
            return "not_registered"
        case .notFound:
            return "not_found"
        @unknown default:
            return "not_registered"
        }
    }

    func batteryDaemonStatus() -> String {
        Self.mapSMStatus(SMAppService.daemon(plistName: Self.batteryDaemonPlist).status)
    }

    func registerBatteryDaemon() throws -> String {
        let svc = SMAppService.daemon(plistName: Self.batteryDaemonPlist)
        var regErr: Error?
        do {
            try svc.register()
        } catch {
            regErr = error
        }
        let st = svc.status
        if st == .requiresApproval {
            DispatchQueue.main.async {
                SMAppService.openSystemSettingsLoginItems()
            }
            return "requires_approval"
        }
        if st == .enabled {
            return "enabled"
        }
        if let regErr {
            throw regErr
        }
        return Self.mapSMStatus(st)
    }

    func unregisterBatteryDaemon() throws {
        let svc = SMAppService.daemon(plistName: Self.batteryDaemonPlist)
        try svc.unregister()
    }

    func openLoginItemsSettings() throws {
        DispatchQueue.main.async {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func powerUISupported() -> Bool {
        powerUIController.isSupported()
    }

    func powerUIGetChargeLimit() throws -> Int {
        try powerUIController.getChargeLimit()
    }

    func powerUISetChargeLimit(limit: Int) throws {
        try powerUIController.setChargeLimit(limit)
    }

    func powerUITemporarilyFullCharge() throws {
        try powerUIController.temporarilyFullCharge()
    }

    func isControlCenterVisible() -> Bool {
        lock.lock()
        let visible = controlCenterVisibleFlag
        lock.unlock()
        return visible
    }

    @MainActor
    private func ensureControlCenterCallback() {
        if controlCenter.onVisibilityChange == nil {
            controlCenter.onVisibilityChange = { [weak self] visible in
                guard let self else { return }
                self.lock.lock()
                self.controlCenterVisibleFlag = visible
                self.lock.unlock()
            }
        }
        if controlCenter.onAction == nil {
            controlCenter.onAction = { [weak self] kind, extra in
                guard let self else { return }
                self.lock.lock()
                let callback = self.auxEventHandler ?? self.onEvent
                self.lock.unlock()
                callback?(Event(kind: kind, x: 0, y: 0, bundleID: "", extra: extra))
            }
        }
    }

    private func clearSwitcherHoldModMask() {
        lock.lock()
        switcherHoldModMask = []
        lock.unlock()
    }

    private func switchToPreviousApp() {
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let selfID = Bundle.main.bundleIdentifier

        lock.lock()
        let prevID = previousActiveBundleID
        lock.unlock()

        if let prevID, prevID != frontID,
           let target = NSRunningApplication.runningApplications(withBundleIdentifier: prevID).first,
           target.activationPolicy == .regular {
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

    private static func postKeyWithFlags(_ keyCode: CGKeyCode, flags: CGEventFlags) {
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
        if event.getIntegerValueField(.eventSourceUserData) == kTackSmoothScrollTag {
            return Unmanaged.passUnretained(event)
        }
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
            if type == .rightMouseDown || type == .rightMouseUp {
                lock.lock()
                if type == .rightMouseDown && replayBypassDown > 0 {
                    replayBypassDown -= 1
                } else if type == .rightMouseUp && replayBypassUp > 0 {
                    replayBypassUp -= 1
                }
                lock.unlock()
            }
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        if type == .scrollWheel && usesMouseWheelPreferences(captureActive: captureActive, tracking: isTracking) {
            let compiled = precompiledConfig
            let tracker = mouseTracker
            let isCapture = captureActive
            lock.unlock()
            let activeProduct = tracker?.resolveActiveMouseProduct() ?? ""
            let resolved = resolveMouseConfig(for: activeProduct, compiled: compiled)
            if !isCapture && resolved.smoothScroll && event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
                let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                let d2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
                let p2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                let (dx, dy) = computeSmoothWheelPixels(
                    deltaAxis1: d1, pointDeltaAxis1: p1,
                    deltaAxis2: d2, pointDeltaAxis2: p2,
                    reverse: resolved.reverseScroll,
                    speed: resolved.scrollSpeed,
                    shiftPressed: event.flags.contains(.maskShift)
                )
                if dx != 0 || dy != 0 {
                    smoothScroller.enqueue(dx: dx, dy: dy, flags: event.flags)
                    return nil
                }
            }
            applyMouseWheelPreferences(event, reverse: resolved.reverseScroll, speed: resolved.scrollSpeed)
            return Unmanaged.passUnretained(event)
        }
        if captureActive {
            lock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let cfg = config
        let compiled = precompiledConfig
        let frontCache = frontmostAppCache
        let callback = onEvent
        let tracking = isTracking
        let active = isGestureActive
        let cancelled = isCancelled
        let didWheel = wheelTriggered
        let origin = startPoint
        let prevEmitted = lastEmittedPoint
        let prevIdlePoint = lastIdleResetPoint
        let savedFlags = downFlags
        let savedClickState = downClickState
        let bundleID = activeBundleID
        let holdModMask = switcherHoldModMask
        let protection = recorder
        lock.unlock()

        let leftMouse = type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp
        if (cfg.layoutIsland || cfg.layoutEdges || cfg.layoutShake) &&
            (leftMouse || (type == .keyDown && event.getIntegerValueField(.keyboardEventKeycode) == 53)) {
            let point = event.location
            DispatchQueue.main.async { [weak self] in
                self?.windowLayout.observe(type, at: point)
            }
        }
        if leftMouse { return Unmanaged.passUnretained(event) }

        // Keep the compact switcher's held-modifier navigation (including
        // arrow repeats) on its existing path. Pair releases in both modes.
        let holdNavigation = type == .keyDown && !holdModMask.isEmpty &&
            [53, 123, 124, 36, 76].contains(event.getIntegerValueField(.keyboardEventKeycode))
        if !holdNavigation, type == .keyDown || type == .keyUp,
           switcher.interceptKey(type, event: event) { return nil }

        if cfg.missionControlPro, type == .keyDown || type == .keyUp,
           missionControl.handleKey(type: type, event: event) { return nil }

        if type == .flagsChanged {
            if !holdModMask.isEmpty && !event.flags.contains(holdModMask) {
                clearSwitcherHoldModMask()
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.switcher.commitHoldSessionOnModifierRelease()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown && !holdModMask.isEmpty {
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            switch keyCode {
            case 53: // Esc
                switcher.captureShortcut(keyCode)
                clearSwitcherHoldModMask()
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.switcher.hide()
                    }
                }
                return nil
            case 123: // Left
                switcher.captureShortcut(keyCode)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.switcher.stepHoldSelection(backward: true)
                    }
                }
                return nil
            case 124: // Right
                switcher.captureShortcut(keyCode)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.switcher.stepHoldSelection(backward: false)
                    }
                }
                return nil
            case 36, 76: // Return / Keypad Enter
                switcher.captureShortcut(keyCode)
                clearSwitcherHoldModMask()
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.switcher.commitHoldSessionOnModifierRelease()
                    }
                }
                return nil
            default:
                break
            }
        }

        let frontBundleID = frontCache.bundleID
        if protection.bypass(type, local: frontCache.pid == getpid(), tracking: tracking) {
            return Unmanaged.passUnretained(event)
        }

        if (type == .keyDown || type == .keyUp) && !tracking && !cleanLockController.isKeyboardLockActiveFast {
            let res = holdCombo.handleEvent(type: type, event: event, frontBundleID: frontBundleID, service: self)
            if res.handled {
                return res.passEvent
            }
        }

        if type == .keyDown && !tracking {
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isRepeat {
                let masked = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])

                if let hk = compiled.switcherHotkey, hk.keyCode == keyCode {
                    if cfg.switcherShortcutMode == "compact" && !hk.baseFlags.isEmpty {
                        let backwardMatch = (!holdModMask.isEmpty || switcher.isVisible) && masked == hk.baseFlags.union(.maskShift)
                        if masked == hk.wantFlags || backwardMatch {
                            switcher.captureShortcut(hk.keyCode)
                            lock.lock()
                            switcherHoldModMask = hk.baseFlags
                            lock.unlock()
                            let backward = masked.contains(.maskShift) && !hk.hasShift
                            DispatchQueue.main.async { [weak self] in
                                MainActor.assumeIsolated {
                                    guard let self else { return }
                                    self.switcher.beginOrStepHoldSession(
                                        pinnedApps: cfg.pinnedApps,
                                        runningAppOrder: cfg.runningAppOrder,
                                        backward: backward,
                                        holdModifiers: hk.baseFlags,
                                        onAutoCommit: { [weak self] in self?.clearSwitcherHoldModMask() }
                                    ) { kind, bid, extra in
                                        callback?(Event(kind: kind, x: 0, y: 0, bundleID: bid, extra: extra))
                                    }
                                }
                            }
                            return nil
                        }
                    } else if masked == hk.wantFlags {
                        switcher.captureShortcut(hk.keyCode)
                        callback?(Event(kind: "switcher_hotkey", x: 0, y: 0, bundleID: frontBundleID, extra: ""))
                        return nil
                    }
                }

                if let hk = compiled.keyboardBacklightHotkey, hk.matches(keyCode: keyCode, maskedFlags: masked) {
                    callback?(Event(kind: "keyboard_backlight_hotkey", x: 0, y: 0, bundleID: frontBundleID, extra: ""))
                    return nil
                }

                if let hk = compiled.screenCleanHotkey, hk.matches(keyCode: keyCode, maskedFlags: masked) {
                    callback?(Event(kind: "screen_clean_hotkey", x: 0, y: 0, bundleID: frontBundleID, extra: ""))
                    return nil
                }

                if let hk = compiled.keyboardLockHotkey, hk.matches(keyCode: keyCode, maskedFlags: masked) {
                    callback?(Event(kind: "keyboard_lock_hotkey", x: 0, y: 0, bundleID: frontBundleID, extra: ""))
                    return nil
                }
            }
        }

        if !tracking && type != .scrollWheel && frontCache.isExcluded {
            return Unmanaged.passUnretained(event)
        }

        let loc = event.location

        switch type {
        case .rightMouseDown:
            if !cfg.gesturesEnabled || shouldBypassRightGesture(flags: event.flags) || switcher.containsCGPoint(loc) {
                return Unmanaged.passUnretained(event)
            }
            lock.lock()
            if CFAbsoluteTimeGetCurrent() <= replayBypassUntil && replayBypassDown > 0 {
                replayBypassDown -= 1
                lock.unlock()
                return Unmanaged.passUnretained(event)
            }
            idleWorkItem?.cancel()
            idleWorkItem = nil
            isTracking = true
            isGestureActive = false
            isCancelled = false
            wheelTriggered = false
            pendingOverlayPoints.removeAll(keepingCapacity: true)
            overlayFlushScheduled = false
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
            if didWheel || cancelled {
                convertGestureEventToMouseMoved(event)
                return Unmanaged.passUnretained(event)
            }

            if !active {
                let dist = hypot(loc.x - origin.x, loc.y - origin.y)
                if dist < cfg.threshold {
                    convertGestureEventToMouseMoved(event)
                    return Unmanaged.passUnretained(event)
                }

                lock.lock()
                isGestureActive = true
                lastEmittedPoint = loc
                lastIdleResetPoint = loc
                pendingOverlayPoints.removeAll(keepingCapacity: true)
                overlayFlushScheduled = false
                lock.unlock()

                scheduleIdleCancel(timeoutMs: cfg.idleCancelMs)

                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.overlay.begin(at: origin, config: cfg)
                        self?.overlay.appendPoints([loc])
                    }
                }
                callback?(Event(kind: "start", x: Double(origin.x), y: Double(origin.y), bundleID: bundleID, extra: ""))
                callback?(Event(kind: "move", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
                convertGestureEventToMouseMoved(event)
                return Unmanaged.passUnretained(event)
            } else {
                var shouldScheduleFlush = false
                lock.lock()
                pendingOverlayPoints.append(loc)
                if !overlayFlushScheduled {
                    overlayFlushScheduled = true
                    shouldScheduleFlush = true
                }
                lock.unlock()
                if shouldScheduleFlush {
                    DispatchQueue.main.async { [weak self] in
                        self?.flushPendingOverlayPoints()
                    }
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
                    callback?(Event(kind: "move", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
                }
                convertGestureEventToMouseMoved(event)
                return Unmanaged.passUnretained(event)
            }

        case .rightMouseUp:
            guard tracking else {
                lock.lock()
                if CFAbsoluteTimeGetCurrent() <= replayBypassUntil && replayBypassUp > 0 {
                    replayBypassUp -= 1
                }
                lock.unlock()
                return Unmanaged.passUnretained(event)
            }

            lock.lock()
            let work = idleWorkItem
            idleWorkItem = nil
            isTracking = false
            isGestureActive = false
            isCancelled = false
            wheelTriggered = false
            pendingOverlayPoints.removeAll(keepingCapacity: true)
            overlayFlushScheduled = false
            lock.unlock()
            work?.cancel()

            if didWheel || cancelled {
                convertGestureEventToMouseMoved(event)
                return Unmanaged.passUnretained(event)
            }
            if active {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.overlay.finish()
                    }
                }
                callback?(Event(kind: "end", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
                convertGestureEventToMouseMoved(event)
                return Unmanaged.passUnretained(event)
            } else {
                replayRightClick(downAt: loc, upAt: loc, flags: savedFlags, clickState: savedClickState)
            }
            return nil

        case .scrollWheel:
            if cancelled {
                return nil
            }
            var deltaY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            if deltaY == 0 {
                deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            }
            if deltaY == 0 {
                return nil
            }
            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            if !isContinuous {
                let activeProduct = mouseTracker?.resolveActiveMouseProduct() ?? ""
                let resolved = resolveMouseConfig(for: activeProduct, compiled: compiled)
                deltaY = resolveGestureWheelDelta(deltaY, isContinuous: false, reverseScroll: resolved.reverseScroll)
            }

            let now = CFAbsoluteTimeGetCurrent()
            var shouldEmit = false
            lock.lock()
            let work = idleWorkItem
            idleWorkItem = nil
            wheelTriggered = true
            isGestureActive = false
            pendingOverlayPoints.removeAll(keepingCapacity: true)
            overlayFlushScheduled = false
            if now - lastWheelTime >= 0.14 {
                lastWheelTime = now
                shouldEmit = true
            }
            lock.unlock()
            work?.cancel()

            if active {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.overlay.finish()
                    }
                }
            }
            if shouldEmit {
                let kind = deltaY > 0 ? "wheel_up" : "wheel_down"
                callback?(Event(kind: kind, x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
            }
            return nil

        case .otherMouseDown:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            let activeProduct = mouseTracker?.resolveActiveMouseProduct() ?? ""

            let resolved = resolveMouseConfig(for: activeProduct, compiled: compiled)
            guard resolved.buttonsEnabled, resolved.interceptButtons.contains(btn) else {
                return Unmanaged.passUnretained(event)
            }
            let btnID: String
            switch btn {
            case 2:
                btnID = "middle"
            case 3:
                btnID = "back"
            case 4:
                btnID = "forward"
            default:
                btnID = "button_\(btn)"
            }
            lock.lock()
            swallowedOtherButtons.insert(btn)
            lock.unlock()
            callback?(Event(kind: "mouse_button", x: Double(loc.x), y: Double(loc.y), bundleID: frontBundleID, extra: "\(btnID)|\(activeProduct)"))
            return nil

        case .otherMouseUp:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            lock.lock()
            let wasSwallowed = swallowedOtherButtons.remove(btn) != nil
            lock.unlock()
            return wasSwallowed ? nil : Unmanaged.passUnretained(event)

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
            isGestureActive = false
            isCancelled = true
            wheelTriggered = false
            pendingOverlayPoints.removeAll(keepingCapacity: true)
            overlayFlushScheduled = false
            lock.unlock()
            work?.cancel()

            if active {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.overlay.finish()
                    }
                }
                callback?(Event(kind: "cancel", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
            }
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func flushPendingOverlayPoints() {
        lock.lock()
        let pts = pendingOverlayPoints
        pendingOverlayPoints.removeAll(keepingCapacity: true)
        overlayFlushScheduled = false
        lock.unlock()
        guard !pts.isEmpty else { return }
        MainActor.assumeIsolated {
            self.overlay.appendPoints(pts)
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
            let wasActive = self.isTracking && self.isGestureActive && !self.wheelTriggered && !self.isCancelled
            let callback = self.onEvent
            let bundleID = self.activeBundleID
            let loc = self.lastEmittedPoint
            if wasActive {
                self.isGestureActive = false
                self.isCancelled = true
                self.idleWorkItem = nil
                self.pendingOverlayPoints.removeAll(keepingCapacity: true)
                self.overlayFlushScheduled = false
            }
            self.lock.unlock()

            if wasActive {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.overlay.finish()
                    }
                }
                callback?(Event(kind: "cancel", x: Double(loc.x), y: Double(loc.y), bundleID: bundleID, extra: ""))
            }
        }
        idleWorkItem = item
        lock.unlock()
        DispatchQueue.global(qos: .userInteractive).asyncAfter(
            deadline: .now() + .milliseconds(timeoutMs),
            execute: item
        )
    }

    internal func resolveMouseConfig(for product: String, compiled: PrecompiledGestureConfig) -> ResolvedMouseConfig {
        if compiled.mouseConfigsByProduct.isEmpty || product.isEmpty {
            return compiled.defaultMouseConfig
        }
        let key = product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return compiled.mouseConfigsByProduct[key] ?? compiled.defaultMouseConfig
    }

    internal func setFrontmostAppForTesting(pid: pid_t, bundleID: String) {
        lock.lock()
        frontmostAppCache = FrontmostAppCache(
            pid: pid,
            bundleID: bundleID,
            isExcluded: precompiledConfig.excludedBundleIDs.contains(bundleID)
        )
        lock.unlock()
    }

    internal var currentPrecompiledConfig: PrecompiledGestureConfig {
        lock.lock()
        let c = precompiledConfig
        lock.unlock()
        return c
    }

    internal var currentFrontmostAppCache: FrontmostAppCache {
        lock.lock()
        let c = frontmostAppCache
        lock.unlock()
        return c
    }

    private func handleLogiButtonPressed(product: String, cid: UInt16) {
        lock.lock()
        let cfg = config
        let frontCache = frontmostAppCache
        let callback = onEvent
        lock.unlock()

        let key = product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var matchedProfile: MouseProfileNative?
        if !key.isEmpty {
            for p in cfg.mouseProfiles {
                if p.product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key {
                    matchedProfile = p
                    break
                }
            }
        }

        let buttonsEnabled: Bool
        let allowedCIDs: Set<UInt16>
        if let mp = matchedProfile {
            buttonsEnabled = mp.buttonsEnabled
            allowedCIDs = Set(mp.divertLogiCIDs.map { UInt16($0) })
        } else {
            buttonsEnabled = cfg.buttonsEnabled
            var cids = Set(cfg.defaultDivertLogiCIDs.map { UInt16($0) })
            if cfg.divertLogiModeShift && cids.isEmpty {
                cids.insert(0x00C4)
            }
            allowedCIDs = cids
        }

        guard buttonsEnabled, allowedCIDs.contains(cid) else { return }
        if frontCache.isExcluded {
            return
        }
        let frontBundleID = frontCache.bundleID
        let btnID: String
        switch cid {
        case 0x00C4:
            btnID = "logi_mode_shift"
        case 0x00C3:
            btnID = "logi_gesture"
        default:
            btnID = String(format: "logi_cid_%04x", cid)
        }
        callback?(Event(kind: "mouse_button", x: 0, y: 0, bundleID: frontBundleID, extra: "\(btnID)|\(product)"))
    }

    private func replayRightClick(downAt: CGPoint, upAt: CGPoint, flags: CGEventFlags, clickState: Int64) {
        let source = CGEventSource(stateID: .hidSystemState)
        let state = max(1, clickState)
        lock.lock()
        replayBypassUntil = CFAbsoluteTimeGetCurrent() + 0.25
        replayBypassDown += 1
        replayBypassUp += 1
        lock.unlock()
        if let down = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: downAt, mouseButton: .right) {
            down.flags = flags
            down.setIntegerValueField(.mouseEventClickState, value: state)
            down.setIntegerValueField(.eventSourceUserData, value: kTackSyntheticTag)
            down.post(tap: .cgSessionEventTap)
        }
        if let up = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: upAt, mouseButton: .right) {
            up.flags = flags
            up.setIntegerValueField(.mouseEventClickState, value: state)
            up.setIntegerValueField(.eventSourceUserData, value: kTackSyntheticTag)
            up.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - Virtual Key Code Map

    internal static func virtualKeyCode(for rawKey: String) -> CGKeyCode? {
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
        "capslock": CGKeyCode(kVK_CapsLock),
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
    private struct ScreenOverlay {
        var frame: NSRect
        let panel: NSPanel
        let canvas: OverlayCanvasView
    }

    private var screenOverlays: [ScreenOverlay] = []
    private var generation: UInt64 = 0

    init() {
        syncScreens()
    }

    private static func makeScreenOverlay(frame: NSRect) -> ScreenOverlay {
        let panel = NSPanel(
            contentRect: frame,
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

        let view = OverlayCanvasView(frame: NSRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view

        return ScreenOverlay(frame: frame, panel: panel, canvas: view)
    }

    private func syncScreens() {
        let screens = NSScreen.screens
        let frames = screens.isEmpty
            ? [NSRect(x: 0, y: 0, width: 1440, height: 900)]
            : screens.map { $0.frame }

        if screenOverlays.count == frames.count && zip(screenOverlays, frames).allSatisfy({ $0.frame == $1 }) {
            return
        }

        if screenOverlays.count == frames.count {
            for i in frames.indices {
                let f = frames[i]
                screenOverlays[i].frame = f
                screenOverlays[i].panel.setFrame(f, display: false)
                screenOverlays[i].canvas.frame = NSRect(origin: .zero, size: f.size)
            }
            return
        }

        for entry in screenOverlays {
            entry.panel.orderOut(nil)
        }
        screenOverlays = frames.map { Self.makeScreenOverlay(frame: $0) }
    }

    func applyConfig(_ cfg: NativeConfig) {
        let color = Self.parseHexColor(cfg.trailColor) ?? .systemBlue
        let width = max(1.0, CGFloat(cfg.trailWidth))
        for entry in screenOverlays {
            entry.canvas.showTrail = cfg.showTrail
            entry.canvas.showHUD = cfg.showHUD
            entry.canvas.trailColor = color
            entry.canvas.trailWidth = width
            entry.canvas.applyTrailStyle()
            entry.canvas.needsDisplay = true
        }
    }

    func begin(at cgPoint: CGPoint, config: NativeConfig) {
        generation &+= 1
        syncScreens()

        let cocoaPoint = Self.cocoaPoint(fromCG: cgPoint)
        let hudScreen = Self.screen(containing: cocoaPoint) ?? NSScreen.main ?? NSScreen.screens.first
        let hudFrame = hudScreen?.frame ?? screenOverlays.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let color = Self.parseHexColor(config.trailColor) ?? .systemBlue
        let width = max(1.0, CGFloat(config.trailWidth))

        for entry in screenOverlays {
            entry.canvas.showTrail = config.showTrail
            entry.canvas.showHUD = config.showHUD && (entry.frame == hudFrame)
            entry.canvas.trailColor = color
            entry.canvas.trailWidth = width
            entry.canvas.applyTrailStyle()
            entry.canvas.reset()
            entry.canvas.appendPoints([Self.localPoint(cocoaPoint, in: entry.frame)])

            entry.panel.alphaValue = 1.0
            entry.panel.orderFrontRegardless()
        }
    }

    func appendPoint(_ cgPoint: CGPoint) {
        appendPoints([cgPoint])
    }

    func appendPoints(_ cgPoints: [CGPoint]) {
        guard !cgPoints.isEmpty else { return }
        let cocoaPoints = cgPoints.map { Self.cocoaPoint(fromCG: $0) }
        for entry in screenOverlays {
            let localPoints = cocoaPoints.map { Self.localPoint($0, in: entry.frame) }
            entry.canvas.appendPoints(localPoints)
        }
    }

    func updateHUD(label: String, detail: String, matched: Bool) {
        for entry in screenOverlays where entry.canvas.showHUD {
            entry.canvas.hudLabel = label
            entry.canvas.hudDetail = detail
            entry.canvas.hudMatched = matched
            entry.canvas.needsDisplay = true
        }
    }

    func flashHUD(label: String, detail: String, matched: Bool, nearCocoaPoint cocoaPoint: NSPoint, config: NativeConfig) {
        generation &+= 1
        let currentGen = generation
        syncScreens()

        let hudScreen = Self.screen(containing: cocoaPoint) ?? NSScreen.main ?? NSScreen.screens.first
        let hudFrame = hudScreen?.frame ?? screenOverlays.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let color = Self.parseHexColor(config.trailColor) ?? .systemBlue
        let width = max(1.0, CGFloat(config.trailWidth))

        for entry in screenOverlays {
            let isTarget = (entry.frame == hudFrame)
            entry.canvas.showTrail = config.showTrail
            entry.canvas.showHUD = config.showHUD && isTarget
            entry.canvas.trailColor = color
            entry.canvas.trailWidth = width
            entry.canvas.applyTrailStyle()
            entry.canvas.reset()
            if isTarget {
                entry.canvas.hudLabel = label
                entry.canvas.hudDetail = detail
                entry.canvas.hudMatched = matched
                entry.canvas.needsDisplay = true
                entry.panel.alphaValue = 1.0
                entry.panel.orderFrontRegardless()
            } else {
                entry.panel.orderOut(nil)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.generation == currentGen else { return }
            self.finish()
        }
    }

    func finish() {
        let currentGen = generation
        let panels = screenOverlays.map { $0.panel }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            for panel in panels {
                panel.animator().alphaValue = 0.0
            }
        }, completionHandler: { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == currentGen else { return }
                    for entry in self.screenOverlays {
                        entry.panel.orderOut(nil)
                        entry.panel.alphaValue = 1.0
                        entry.canvas.reset()
                    }
                }
            }
        })
    }

    func hideImmediately() {
        generation &+= 1
        for entry in screenOverlays {
            entry.panel.orderOut(nil)
            entry.panel.alphaValue = 1.0
            entry.canvas.reset()
        }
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
    private let startDotLayer = CAShapeLayer()
    private let trailLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let root = layer ?? CALayer()
        layer = root

        startDotLayer.fillColor = trailColor.withAlphaComponent(0.95).cgColor
        trailLayer.fillColor = nil
        trailLayer.lineCap = .round
        trailLayer.lineJoin = .round

        root.addSublayer(trailLayer)
        root.addSublayer(startDotLayer)
        applyTrailStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        startDotLayer.frame = bounds
        trailLayer.frame = bounds
        startDotLayer.contentsScale = scale
        trailLayer.contentsScale = scale
        CATransaction.commit()
    }

    func applyTrailStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        startDotLayer.fillColor = trailColor.withAlphaComponent(0.95).cgColor
        startDotLayer.isHidden = !showTrail
        trailLayer.strokeColor = trailColor.withAlphaComponent(0.9).cgColor
        trailLayer.lineWidth = trailWidth
        trailLayer.isHidden = !showTrail
        CATransaction.commit()
    }

    func reset() {
        points.removeAll(keepingCapacity: true)
        hudLabel = ""
        hudDetail = ""
        hudMatched = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        startDotLayer.path = nil
        trailLayer.path = nil
        CATransaction.commit()
        needsDisplay = true
    }

    func appendPoint(_ point: NSPoint) {
        appendPoints([point])
    }

    func appendPoints(_ newPoints: [NSPoint]) {
        var appended = false
        for point in newPoints {
            if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 1.5 {
                continue
            }
            points.append(point)
            appended = true
        }
        guard appended else { return }
        updateTrailLayers()
    }

    private func updateTrailLayers() {
        guard !points.isEmpty else { return }
        let dotRadius = max(trailWidth * 1.6, 4.5)
        let start = points[0]
        let dotRect = CGRect(
            x: start.x - dotRadius,
            y: start.y - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        )
        let dotPath = CGPath(ellipseIn: dotRect, transform: nil)

        var strokePath: CGPath?
        if points.count > 1 {
            let path = CGMutablePath()
            path.move(to: points[0])
            if points.count == 2 {
                path.addLine(to: points[1])
            } else {
                for i in 1..<(points.count - 1) {
                    let mid = CGPoint(
                        x: (points[i].x + points[i + 1].x) * 0.5,
                        y: (points[i].y + points[i + 1].y) * 0.5
                    )
                    path.addQuadCurve(to: mid, control: points[i])
                }
                path.addLine(to: points[points.count - 1])
            }
            strokePath = path
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        startDotLayer.path = dotPath
        trailLayer.path = strokePath
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if showHUD, (!hudLabel.isEmpty || !hudDetail.isEmpty) {
            drawHUD()
        }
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
            y: min(bounds.height - pillHeight - 40.0, max(96.0, bounds.height * 0.15)),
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

// MARK: - Universal HID Mouse Tracker

internal final class MouseDeviceTracker: @unchecked Sendable {
    struct ConnectedDevice {
        let product: String
        let vendorID: Int
        let productID: Int
        let transport: String
    }

    private struct InterfaceEntry {
        let device: IOHIDDevice
        let product: String
        let vendorID: Int
        let productID: Int
        let transport: String
    }

    private let lock = NSLock()
    private let onDevicesChanged: @Sendable () -> Void
    private var manager: IOHIDManager?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    private var entries: [IOHIDDevice: InterfaceEntry] = [:]
    private var connectedProducts: Set<String> = []
    private var singleProduct: String?
    private(set) var multiMouseActive = false
    private(set) var lastActiveDevicePtr: UInt = 0
    private var lastConnectedProduct = ""
    private var lastActiveProduct = ""

    init(onDevicesChanged: @escaping @Sendable () -> Void) {
        self.onDevicesChanged = onDevicesChanged
    }

    deinit {
        stop()
    }

    func start() {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            guard let rl = CFRunLoopGetCurrent() else {
                ready.signal()
                return
            }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matchDict: [String: Any] = [
                kIOHIDDeviceUsagePageKey: 0x01,
                kIOHIDDeviceUsageKey: 0x02
            ]
            IOHIDManagerSetDeviceMatching(mgr, matchDict as CFDictionary)

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                let tracker = Unmanaged<MouseDeviceTracker>.fromOpaque(ctx).takeUnretainedValue()
                tracker.deviceMatched(device)
            }, ctx)
            IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                let tracker = Unmanaged<MouseDeviceTracker>.fromOpaque(ctx).takeUnretainedValue()
                tracker.deviceRemoved(device)
            }, ctx)
            IOHIDManagerRegisterInputValueCallback(mgr, { ctx, _, _, value in
                guard let ctx else { return }
                let tracker = Unmanaged<MouseDeviceTracker>.fromOpaque(ctx).takeUnretainedValue()
                guard tracker.multiMouseActive else { return }
                let element = IOHIDValueGetElement(value)
                let usagePage = IOHIDElementGetUsagePage(element)
                let usage = IOHIDElementGetUsage(element)
                let intVal = IOHIDValueGetIntegerValue(value)
                let isPointerOrWheel = (usagePage == 0x01) && (usage == 0x30 || usage == 0x31 || usage == 0x38 || usage == 0x3C) && (intVal != 0)
                let isButtonPress = (usagePage == 0x09) && (intVal != 0)
                guard isPointerOrWheel || isButtonPress else { return }
                let device = IOHIDElementGetDevice(element)
                let devPtr = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
                if devPtr == tracker.lastActiveDevicePtr { return }
                tracker.handleInputValue(device, ptr: devPtr)
            }, ctx)

            IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

            self.lock.lock()
            self.manager = mgr
            self.runLoop = rl
            self.lock.unlock()

            ready.signal()
            CFRunLoopRun()

            self.lock.lock()
            self.entries.removeAll()
            self.connectedProducts.removeAll()
            self.singleProduct = nil
            self.multiMouseActive = false
            self.lastActiveDevicePtr = 0
            self.lock.unlock()

            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        t.name = "tack.gesture.mousetracker"
        t.qualityOfService = QualityOfService.userInteractive

        lock.lock()
        self.thread = t
        lock.unlock()

        t.start()
        ready.wait()
    }

    func stop() {
        lock.lock()
        let rl = runLoop
        runLoop = nil
        manager = nil
        thread = nil
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
    }

    func refresh() {
        stop()
        start()
    }

    func connectedDevices() -> [ConnectedDevice] {
        lock.lock()
        let snapshot = Array(entries.values)
        lock.unlock()

        var seen = Set<String>()
        var out: [ConnectedDevice] = []
        for e in snapshot {
            let key = e.product.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(ConnectedDevice(
                product: e.product,
                vendorID: e.vendorID,
                productID: e.productID,
                transport: e.transport
            ))
        }
        return out
    }

    func resolveActiveMouseProduct() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let single = singleProduct {
            return single
        }
        if !lastActiveProduct.isEmpty && connectedProducts.contains(lastActiveProduct) {
            return lastActiveProduct
        }
        if !lastConnectedProduct.isEmpty && connectedProducts.contains(lastConnectedProduct) {
            return lastConnectedProduct
        }
        return connectedProducts.first ?? ""
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        let builtIn = (IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber)?.intValue ?? 0
        if builtIn == 1 { return }

        let rawProduct = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? ""
        let product = rawProduct.trimmingCharacters(in: .whitespacesAndNewlines)
        if product.isEmpty || product == "(null)" { return }

        let primaryUsagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
        let primaryUsage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
        let isStandardMouse = (primaryUsagePage == 0x01 && (primaryUsage == 0x02 || primaryUsage == 0x01))
        var isComboMouse = false
        if !isStandardMouse && IOHIDDeviceConformsTo(device, 0x01, 0x02) {
            let lower = product.lowercased()
            let kbdKeywords = ["keyboard", "hhkb", "keys", "keychron", "nuphy", "realforce", "leopold", "filco", "k380", "k580", "k860"]
            let mouseKeywords = ["mouse", "master", "anywhere", "vertical", "ergo", "lift", "trackball", "viper", "deathadder", "basilisk", "superlight", "pro x", "mx "]
            let looksLikeKbd = kbdKeywords.contains { lower.contains($0) }
            let looksLikeMouse = mouseKeywords.contains { lower.contains($0) } || IOHIDDeviceConformsTo(device, 0xFF43, 0x0202)
            isComboMouse = !looksLikeKbd && looksLikeMouse
        }
        guard isStandardMouse || isComboMouse else {
            return
        }

        let vid = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? ""

        let entry = InterfaceEntry(
            device: device,
            product: product,
            vendorID: vid,
            productID: pid,
            transport: transport
        )

        lock.lock()
        let prevProducts = Set(entries.values.map { $0.product.lowercased() })
        entries[device] = entry
        lastConnectedProduct = product
        connectedProducts = Set(entries.values.map { $0.product })
        singleProduct = connectedProducts.count == 1 ? connectedProducts.first : nil
        multiMouseActive = connectedProducts.count > 1
        let nowProducts = Set(entries.values.map { $0.product.lowercased() })
        lock.unlock()

        if prevProducts != nowProducts {
            onDevicesChanged()
        }
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        lock.lock()
        let prevProducts = Set(entries.values.map { $0.product.lowercased() })
        let removed = entries.removeValue(forKey: device)
        let nowProducts = Set(entries.values.map { $0.product.lowercased() })
        if removed != nil {
            connectedProducts = Set(entries.values.map { $0.product })
            singleProduct = connectedProducts.count == 1 ? connectedProducts.first : nil
            multiMouseActive = connectedProducts.count > 1
            if UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()) == lastActiveDevicePtr {
                lastActiveDevicePtr = 0
            }
        }
        if let rem = removed, !entries.values.contains(where: { $0.product == rem.product }) {
            if lastActiveProduct == rem.product { lastActiveProduct = "" }
            if lastConnectedProduct == rem.product { lastConnectedProduct = "" }
        }
        lock.unlock()

        if removed != nil && prevProducts != nowProducts {
            onDevicesChanged()
        }
    }

    private func handleInputValue(_ device: IOHIDDevice, ptr: UInt) {
        lock.lock()
        lastActiveDevicePtr = ptr
        if let entry = entries[device] {
            lastActiveProduct = entry.product
        }
        lock.unlock()
    }

    internal func setConnectedProductsForTesting(_ products: [String]) {
        lock.lock()
        connectedProducts = Set(products)
        singleProduct = connectedProducts.count == 1 ? connectedProducts.first : nil
        multiMouseActive = connectedProducts.count > 1
        lock.unlock()
    }
}

// MARK: - Logitech HID++ 2.0 Dynamic Button Controller

private final class LogiHIDPPController: @unchecked Sendable {
    struct DeviceState {
        let product: String
        let transport: String
        let hidppReady: Bool
        let permDenied: Bool
        let specialCIDs: [UInt16]
    }

    private final class TrackedDevice {
        let device: IOHIDDevice
        let product: String
        let transport: String
        let devIdx: UInt8
        let buffer: UnsafeMutablePointer<UInt8>
        let bufferSize: Int
        var isOpen = false
        var permissionDenied = false
        var reprogIdx: UInt8 = 0
        var cidCount: Int = 0
        var nextCidIndex: Int = 0
        var enumDone = false
        var specialCIDs: [UInt16] = []
        var pressedCIDs = Set<UInt16>()
        weak var owner: LogiHIDPPController?

        init(device: IOHIDDevice, product: String, transport: String, devIdx: UInt8, bufferSize: Int, owner: LogiHIDPPController) {
            self.device = device
            self.product = product
            self.transport = transport
            self.devIdx = devIdx
            self.bufferSize = max(bufferSize, 20)
            self.buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: self.bufferSize)
            self.buffer.initialize(repeating: 0, count: self.bufferSize)
            self.owner = owner
        }

        deinit {
            buffer.deallocate()
        }
    }

    private static let ignoredButtonCIDs: Set<UInt16> = [
        0x0050, 0x0051, 0x0052, 0x0053, 0x0056, // standard left/right/middle/back/forward
        0x00D7,                                 // Easy-Switch / Switch Receivers
    ]

    private let lock = NSLock()
    private var defaultDivertCIDs: Set<UInt16>
    private var perDeviceDivertCIDs: [String: Set<UInt16>]
    private let onButtonPressed: @Sendable (String, UInt16) -> Void
    private let onDevicesChanged: @Sendable () -> Void

    private var manager: IOHIDManager?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var devices: [IOHIDDevice: TrackedDevice] = [:]

    init(
        defaultDivertCIDs: Set<UInt16>,
        perDeviceDivertCIDs: [String: Set<UInt16>],
        onButtonPressed: @escaping @Sendable (String, UInt16) -> Void,
        onDevicesChanged: @escaping @Sendable () -> Void
    ) {
        self.defaultDivertCIDs = defaultDivertCIDs
        self.perDeviceDivertCIDs = perDeviceDivertCIDs
        self.onButtonPressed = onButtonPressed
        self.onDevicesChanged = onDevicesChanged
    }

    deinit {
        stop()
    }

    func start() {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            guard let rl = CFRunLoopGetCurrent() else {
                ready.signal()
                return
            }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matchDict: [String: Any] = [kIOHIDVendorIDKey: 0x046D]
            IOHIDManagerSetDeviceMatching(mgr, matchDict as CFDictionary)

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                let ctrl = Unmanaged<LogiHIDPPController>.fromOpaque(ctx).takeUnretainedValue()
                ctrl.deviceMatched(device)
            }, ctx)
            IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                let ctrl = Unmanaged<LogiHIDPPController>.fromOpaque(ctx).takeUnretainedValue()
                ctrl.deviceRemoved(device)
            }, ctx)

            IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

            self.lock.lock()
            self.manager = mgr
            self.runLoop = rl
            self.lock.unlock()

            ready.signal()
            CFRunLoopRun()

            self.closeAllDevicesOnRunLoop()
            IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        t.name = "tack.gesture.logihidpp"
        t.qualityOfService = QualityOfService.userInteractive

        lock.lock()
        self.thread = t
        lock.unlock()

        t.start()
        ready.wait()
    }

    func stop() {
        lock.lock()
        let rl = runLoop
        runLoop = nil
        manager = nil
        thread = nil
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
    }

    func setDivertConfig(defaultCIDs: Set<UInt16>, perDeviceCIDs: [String: Set<UInt16>]) {
        lock.lock()
        let changed = (defaultDivertCIDs != defaultCIDs) || (perDeviceDivertCIDs != perDeviceCIDs)
        defaultDivertCIDs = defaultCIDs
        perDeviceDivertCIDs = perDeviceCIDs
        let rl = runLoop
        lock.unlock()

        guard changed, let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.applyDivertToAll()
        }
        CFRunLoopWakeUp(rl)
    }

    func deviceStates() -> [DeviceState] {
        lock.lock()
        let all = Array(devices.values)
        lock.unlock()

        var byProduct: [String: DeviceState] = [:]
        for td in all {
            let key = td.product.lowercased()
            let ready = td.isOpen && td.reprogIdx != 0
            let denied = td.permissionDenied && !td.isOpen
            if let existing = byProduct[key] {
                var mergedCIDs = existing.specialCIDs
                for c in td.specialCIDs where !mergedCIDs.contains(c) {
                    mergedCIDs.append(c)
                }
                byProduct[key] = DeviceState(
                    product: existing.product,
                    transport: existing.transport.isEmpty ? td.transport : existing.transport,
                    hidppReady: existing.hidppReady || ready,
                    permDenied: existing.permDenied || denied,
                    specialCIDs: mergedCIDs
                )
            } else {
                byProduct[key] = DeviceState(
                    product: td.product,
                    transport: td.transport,
                    hidppReady: ready,
                    permDenied: denied,
                    specialCIDs: td.specialCIDs
                )
            }
        }
        return Array(byProduct.values)
    }

    func statusString(
        defaultCIDs: Set<UInt16>,
        perDeviceCIDs: [String: Set<UInt16>],
        inputMonitoringTrusted: Bool
    ) -> String {
        let states = deviceStates()
        guard let primary = states.first else {
            return "未检测到罗技 HID++ 鼠标"
        }

        if !inputMonitoringTrusted || states.contains(where: { $0.permDenied }) {
            return "已连接：\(primary.product)（需输入监控权限）"
        }
        let targetCIDs = targetDivertCIDs(for: primary.product, defaultCIDs: defaultCIDs, perDeviceCIDs: perDeviceCIDs)
        if !targetCIDs.isEmpty && primary.hidppReady {
            return "已连接：\(primary.product)（HID++ 已接管）"
        }
        return "已连接：\(primary.product)（未开启接管）"
    }

    func hasPermissionDenied() -> Bool {
        lock.lock()
        let denied = devices.values.contains { $0.permissionDenied && !$0.isOpen }
        lock.unlock()
        return denied
    }

    private func targetDivertCIDs(
        for product: String,
        defaultCIDs: Set<UInt16>,
        perDeviceCIDs: [String: Set<UInt16>]
    ) -> Set<UInt16> {
        let key = product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let specific = perDeviceCIDs[key] {
            return specific
        }
        return defaultCIDs
    }

    // MARK: - HID RunLoop Callbacks

    private func deviceMatched(_ device: IOHIDDevice) {
        let maxIn = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 0
        let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
        guard maxIn >= 20 || usagePage == 0xFF43 else {
            return
        }

        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? ""
        let rawProduct = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? "Logitech HID++"
        let product = rawProduct.trimmingCharacters(in: .whitespacesAndNewlines)
        let devIdx: UInt8 = (usagePage == 0xFF43 || transport == "Bluetooth Low Energy") ? 0xFF : 0x01

        let tracked = TrackedDevice(
            device: device,
            product: product.isEmpty ? "Logitech HID++" : product,
            transport: transport,
            devIdx: devIdx,
            bufferSize: maxIn,
            owner: self
        )
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult == kIOReturnSuccess {
            tracked.isOpen = true
            let ctx = Unmanaged.passUnretained(tracked).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(
                device,
                tracked.buffer,
                tracked.bufferSize,
                { ctx, _, _, _, _, report, reportLength in
                    guard let ctx else { return }
                    let td = Unmanaged<TrackedDevice>.fromOpaque(ctx).takeUnretainedValue()
                    td.owner?.handleInputReport(td, report: report, length: reportLength)
                },
                ctx
            )
            queryReprogFeature(td: tracked)
        } else if openResult == kIOReturnNotPermitted {
            tracked.permissionDenied = true
        }

        lock.lock()
        devices[device] = tracked
        lock.unlock()
        onDevicesChanged()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        lock.lock()
        let removed = devices.removeValue(forKey: device)
        lock.unlock()

        if let td = removed, td.isOpen {
            IOHIDDeviceRegisterInputReportCallback(device, td.buffer, td.bufferSize, nil, nil)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if removed != nil {
            onDevicesChanged()
        }
    }

    private func closeAllDevicesOnRunLoop() {
        lock.lock()
        let all = Array(devices.values)
        devices.removeAll()
        lock.unlock()

        for td in all where td.isOpen {
            if td.reprogIdx != 0 {
                let cids = td.specialCIDs.isEmpty ? [UInt16(0x00C4)] : td.specialCIDs
                for cid in cids {
                    sendSetCidReporting(td: td, cid: cid, divert: false)
                }
            }
            IOHIDDeviceRegisterInputReportCallback(td.device, td.buffer, td.bufferSize, nil, nil)
            IOHIDDeviceClose(td.device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    private func applyDivertToAll() {
        lock.lock()
        let all = Array(devices.values)
        let defCIDs = defaultDivertCIDs
        let perDev = perDeviceDivertCIDs
        lock.unlock()

        for td in all where td.isOpen && td.reprogIdx != 0 {
            applyDivert(to: td, defaultCIDs: defCIDs, perDeviceCIDs: perDev)
        }
    }

    private func applyDivert(
        to td: TrackedDevice,
        defaultCIDs: Set<UInt16>,
        perDeviceCIDs: [String: Set<UInt16>]
    ) {
        sendSetCidReporting(td: td, cid: 0x0052, divert: false)
        sendSetCidReporting(td: td, cid: 0x0053, divert: false)
        sendSetCidReporting(td: td, cid: 0x0056, divert: false)

        let target = targetDivertCIDs(for: td.product, defaultCIDs: defaultCIDs, perDeviceCIDs: perDeviceCIDs)
        let candidateCIDs = td.specialCIDs.isEmpty ? [UInt16(0x00C4)] : td.specialCIDs
        for cid in candidateCIDs {
            sendSetCidReporting(td: td, cid: cid, divert: target.contains(cid))
        }
        // Also divert any explicitly requested CID even if not yet listed
        for cid in target where !candidateCIDs.contains(cid) {
            sendSetCidReporting(td: td, cid: cid, divert: true)
        }
    }

    private func queryReprogFeature(td: TrackedDevice) {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = td.devIdx
        packet[2] = 0x00 // IRoot
        packet[3] = 0x0F // getFeature | swID 0x0F
        packet[4] = 0x1B // 0x1B04
        packet[5] = 0x04
        _ = packet.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return kIOReturnError }
            return IOHIDDeviceSetReport(td.device, kIOHIDReportTypeOutput, 0x11, base, 20)
        }
    }

    private func sendGetCount(td: TrackedDevice) {
        guard td.reprogIdx != 0 else { return }
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = td.devIdx
        packet[2] = td.reprogIdx
        packet[3] = 0x0F // getCount (func 0) | swID 0x0F
        _ = packet.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return kIOReturnError }
            return IOHIDDeviceSetReport(td.device, kIOHIDReportTypeOutput, 0x11, base, 20)
        }
    }

    private func sendGetCidInfo(td: TrackedDevice, index: Int) {
        guard td.reprogIdx != 0, index >= 0 && index < 256 else { return }
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = td.devIdx
        packet[2] = td.reprogIdx
        packet[3] = 0x1F // getCidInfo (func 1) | swID 0x0F
        packet[4] = UInt8(index)
        _ = packet.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return kIOReturnError }
            return IOHIDDeviceSetReport(td.device, kIOHIDReportTypeOutput, 0x11, base, 20)
        }
    }

    private func sendSetCidReporting(td: TrackedDevice, cid: UInt16, divert: Bool) {
        guard td.reprogIdx != 0 else { return }
        let flags: UInt8 = divert ? 0x03 : 0x02 // 0x03 = divert | dvalid, 0x02 = dvalid only
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = td.devIdx
        packet[2] = td.reprogIdx
        packet[3] = 0x3F // setCidReporting (func 3) | swID 0x0F
        packet[4] = UInt8((cid >> 8) & 0xFF)
        packet[5] = UInt8(cid & 0xFF)
        packet[6] = flags
        _ = packet.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return kIOReturnError }
            return IOHIDDeviceSetReport(td.device, kIOHIDReportTypeOutput, 0x11, base, 20)
        }
    }

    private func handleInputReport(_ td: TrackedDevice, report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        guard length >= 20, report[0] == 0x11 else { return }

        // IRoot getFeature(0x1B04) response
        if report[2] == 0x00 && (report[3] & 0x0F) == 0x0F {
            let featureIdx = report[4]
            if featureIdx != 0 {
                lock.lock()
                td.reprogIdx = featureIdx
                td.cidCount = 0
                td.nextCidIndex = 0
                td.enumDone = false
                td.specialCIDs = []
                lock.unlock()
                // Restore standard OS mouse button events for Middle (0x0052), Back (0x0053),
                // and Forward (0x0056) in case Logi Options+ left them diverted in mouse RAM.
                sendSetCidReporting(td: td, cid: 0x0052, divert: false)
                sendSetCidReporting(td: td, cid: 0x0053, divert: false)
                sendSetCidReporting(td: td, cid: 0x0056, divert: false)
                sendGetCount(td: td)
            }
            return
        }

        let reprogIdx = td.reprogIdx
        guard reprogIdx != 0, report[2] == reprogIdx else { return }

        // 0x1B04 getCount response (func 0, swID 0x0F)
        if report[3] == 0x0F {
            let count = min(Int(report[4]), 32)
            lock.lock()
            td.cidCount = count
            td.nextCidIndex = 0
            td.specialCIDs = []
            td.enumDone = (count == 0)
            let defCIDs = defaultDivertCIDs
            let perDev = perDeviceDivertCIDs
            lock.unlock()
            if count > 0 {
                sendGetCidInfo(td: td, index: 0)
            } else {
                applyDivert(to: td, defaultCIDs: defCIDs, perDeviceCIDs: perDev)
                onDevicesChanged()
            }
            return
        }

        // 0x1B04 getCidInfo response (func 1, swID 0x0F)
        if report[3] == 0x1F {
            let cid = (UInt16(report[4]) << 8) | UInt16(report[5])
            let flags1 = report[8]
            let isDivertable = (flags1 & 0x20) != 0
            let isVirtual = (flags1 & 0x80) != 0

            lock.lock()
            if cid != 0 && isDivertable && !isVirtual && !Self.ignoredButtonCIDs.contains(cid) && !td.specialCIDs.contains(cid) {
                td.specialCIDs.append(cid)
            }
            td.nextCidIndex += 1
            let nextIdx = td.nextCidIndex
            let total = td.cidCount
            if nextIdx >= total {
                td.enumDone = true
            }
            let defCIDs = defaultDivertCIDs
            let perDev = perDeviceDivertCIDs
            lock.unlock()

            if nextIdx < total {
                sendGetCidInfo(td: td, index: nextIdx)
            } else {
                applyDivert(to: td, defaultCIDs: defCIDs, perDeviceCIDs: perDev)
                onDevicesChanged()
            }
            return
        }

        // Diverted button notification from 0x1B04 (event 0, swID 0x00)
        if report[3] == 0x00 {
            var nowPressed = Set<UInt16>()
            var i = 4
            while i + 1 <= 11 {
                let cid = (UInt16(report[i]) << 8) | UInt16(report[i + 1])
                if cid == 0 { break }
                nowPressed.insert(cid)
                i += 2
            }

            let newlyPressed = nowPressed.subtracting(td.pressedCIDs)
            td.pressedCIDs = nowPressed
            for cid in newlyPressed {
                onButtonPressed(td.product, cid)
            }
        }
    }
}

// MARK: - EventTap Fast Path Precompiled Types

internal struct CompiledHotkey: Equatable {
    let keyCode: CGKeyCode
    let baseFlags: CGEventFlags
    let wantFlags: CGEventFlags
    let hasShift: Bool

    static func compile(key: String, cmd: Bool, opt: Bool, ctrl: Bool, shift: Bool) -> CompiledHotkey? {
        guard !key.isEmpty, let code = MacGestureService.virtualKeyCode(for: key) else { return nil }
        var base: CGEventFlags = []
        if cmd { base.insert(.maskCommand) }
        if opt { base.insert(.maskAlternate) }
        if ctrl { base.insert(.maskControl) }
        var want = base
        if shift { want.insert(.maskShift) }
        return CompiledHotkey(keyCode: code, baseFlags: base, wantFlags: want, hasShift: shift)
    }

    func matches(keyCode: CGKeyCode, maskedFlags: CGEventFlags) -> Bool {
        self.keyCode == keyCode && self.wantFlags == maskedFlags
    }
}

internal struct ResolvedMouseConfig: Equatable {
    let reverseScroll: Bool
    let scrollSpeed: Double
    let smoothScroll: Bool
    let buttonsEnabled: Bool
    let interceptButtons: Set<Int64>
}

internal struct FrontmostAppCache: Equatable {
    var pid: pid_t = 0
    var bundleID: String = ""
    var isExcluded: Bool = false
}

internal struct PrecompiledGestureConfig {
    let switcherHotkey: CompiledHotkey?
    let keyboardBacklightHotkey: CompiledHotkey?
    let screenCleanHotkey: CompiledHotkey?
    let keyboardLockHotkey: CompiledHotkey?
    let excludedBundleIDs: Set<String>
    let mouseConfigsByProduct: [String: ResolvedMouseConfig]
    let defaultMouseConfig: ResolvedMouseConfig

    static let empty = PrecompiledGestureConfig(
        switcherHotkey: nil,
        keyboardBacklightHotkey: nil,
        screenCleanHotkey: nil,
        keyboardLockHotkey: nil,
        excludedBundleIDs: [],
        mouseConfigsByProduct: [:],
        defaultMouseConfig: ResolvedMouseConfig(
            reverseScroll: false,
            scrollSpeed: 1.0,
            smoothScroll: false,
            buttonsEnabled: false,
            interceptButtons: []
        )
    )

    static func compile(from cfg: NativeConfig) -> PrecompiledGestureConfig {
        var defaultBtns = Set(cfg.defaultInterceptButtons.map { Int64($0) })
        if defaultBtns.isEmpty {
            if cfg.interceptMiddle { defaultBtns.insert(2) }
            if cfg.interceptBack { defaultBtns.insert(3) }
            if cfg.interceptForward { defaultBtns.insert(4) }
        }
        let defaultMouse = ResolvedMouseConfig(
            reverseScroll: cfg.reverseScroll,
            scrollSpeed: cfg.scrollSpeed,
            smoothScroll: cfg.smoothScroll,
            buttonsEnabled: cfg.buttonsEnabled,
            interceptButtons: defaultBtns
        )
        var byProduct: [String: ResolvedMouseConfig] = [:]
        byProduct.reserveCapacity(cfg.mouseProfiles.count)
        for p in cfg.mouseProfiles {
            let key = p.product.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if key.isEmpty { continue }
            byProduct[key] = ResolvedMouseConfig(
                reverseScroll: p.reverseScroll,
                scrollSpeed: p.scrollSpeed,
                smoothScroll: p.smoothScroll,
                buttonsEnabled: p.buttonsEnabled,
                interceptButtons: Set(p.interceptButtons.map { Int64($0) })
            )
        }
        return PrecompiledGestureConfig(
            switcherHotkey: CompiledHotkey.compile(
                key: cfg.switcherHotkeyKey,
                cmd: cfg.switcherHotkeyCmd,
                opt: cfg.switcherHotkeyOpt,
                ctrl: cfg.switcherHotkeyCtrl,
                shift: cfg.switcherHotkeyShift
            ),
            keyboardBacklightHotkey: CompiledHotkey.compile(
                key: cfg.keyboardBacklightHotkeyKey,
                cmd: cfg.keyboardBacklightHotkeyCmd,
                opt: cfg.keyboardBacklightHotkeyOpt,
                ctrl: cfg.keyboardBacklightHotkeyCtrl,
                shift: cfg.keyboardBacklightHotkeyShift
            ),
            screenCleanHotkey: CompiledHotkey.compile(
                key: cfg.screenCleanHotkeyKey,
                cmd: cfg.screenCleanHotkeyCmd,
                opt: cfg.screenCleanHotkeyOpt,
                ctrl: cfg.screenCleanHotkeyCtrl,
                shift: cfg.screenCleanHotkeyShift
            ),
            keyboardLockHotkey: CompiledHotkey.compile(
                key: cfg.keyboardLockHotkeyKey,
                cmd: cfg.keyboardLockHotkeyCmd,
                opt: cfg.keyboardLockHotkeyOpt,
                ctrl: cfg.keyboardLockHotkeyCtrl,
                shift: cfg.keyboardLockHotkeyShift
            ),
            excludedBundleIDs: Set(cfg.excludedBundleIDs),
            mouseConfigsByProduct: byProduct,
            defaultMouseConfig: defaultMouse
        )
    }
}
