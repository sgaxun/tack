import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit

// The switcher stays non-activating. Decide ownership on key-down, before
// delivery to the frontmost app, and keep it through the paired release.
struct SwitcherKeys {
    enum Decision: Equatable {
        case pass, consume, navigate
    }

    private var captured = Set<CGKeyCode>()
    private var repeating = Set<CGKeyCode>()
    private static let digits: [CGKeyCode: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9
    ]

    static func digit(_ code: CGKeyCode) -> Int? { digits[code] }

    mutating func captureShortcut(_ code: CGKeyCode) {
        captured.insert(code)
        repeating.remove(code)
    }

    mutating func panelClosed() {
        // Releases still belong to us, but repeats must not enter a new session.
        repeating.removeAll()
    }

    mutating func route(_ code: CGKeyCode, up: Bool, repeated: Bool, flags: CGEventFlags,
                        visible: Bool, compact: Bool) -> Decision {
        if up {
            repeating.remove(code)
            return captured.remove(code) != nil ? .consume : .pass
        }
        let direction = (123...126).contains(code)
        let canRepeat = direction || code == 48
        let modifiers = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        let valid = visible && (modifiers.isEmpty || (code == 48 && modifiers == .maskShift)) &&
            (canRepeat || code == 53 || code == 36 || code == 76 || (!compact && Self.digit(code) != nil))
        if repeated {
            guard captured.contains(code) else { return .pass }
            return valid && repeating.contains(code) ? .navigate : .consume
        }
        captured.remove(code)
        repeating.remove(code)
        guard valid else { return .pass }
        captured.insert(code)
        if canRepeat { repeating.insert(code) }
        return .navigate
    }
}

final class WindowSwitcherController: @unchecked Sendable {
    private struct WindowEntry {
        let title: String
        let axElement: AXUIElement?
        let nsWindow: NSWindow?
        let minimized: Bool
        let frame: CGRect
        let cgWindowID: CGWindowID?
        let isOnscreen: Bool
        let isOnOtherSpace: Bool
        let spaceDisplayUUID: String?

        init(
            title: String,
            axElement: AXUIElement?,
            nsWindow: NSWindow?,
            minimized: Bool,
            frame: CGRect,
            cgWindowID: CGWindowID?,
            isOnscreen: Bool = true,
            isOnOtherSpace: Bool = false,
            spaceDisplayUUID: String? = nil
        ) {
            self.title = title
            self.axElement = axElement
            self.nsWindow = nsWindow
            self.minimized = minimized
            self.frame = frame
            self.cgWindowID = cgWindowID
            self.isOnscreen = isOnscreen
            self.isOnOtherSpace = isOnOtherSpace
            self.spaceDisplayUUID = spaceDisplayUUID
        }
    }

    private struct AppEntry {
        let bundleID: String
        let name: String
        let icon: NSImage
        let isPinned: Bool
        let isRunning: Bool
        let runningApp: NSRunningApplication?
        let windows: [WindowEntry]
        let totalWindowCount: Int
        let shortcutIndex: Int?

        init(
            bundleID: String,
            name: String,
            icon: NSImage,
            isPinned: Bool,
            isRunning: Bool,
            runningApp: NSRunningApplication?,
            windows: [WindowEntry],
            totalWindowCount: Int? = nil,
            shortcutIndex: Int?
        ) {
            self.bundleID = bundleID
            self.name = name
            self.icon = icon
            self.isPinned = isPinned
            self.isRunning = isRunning
            self.runningApp = runningApp
            self.windows = windows
            self.totalWindowCount = totalWindowCount ?? windows.count
            self.shortcutIndex = shortcutIndex
        }

        var isSplitAcrossDisplays: Bool {
            totalWindowCount >= 2 && windows.count < totalWindowCount
        }

        var shouldShowWindowPreview: Bool {
            !windows.isEmpty && totalWindowCount >= 2
        }

        var windowBadgeText: String? {
            WindowSwitcherController.windowBadgeText(visibleCount: windows.count, totalCount: totalWindowCount)
        }
    }

    private struct SendableWindowBox: @unchecked Sendable {
        let windows: [WindowEntry]
    }

    @MainActor private var panel: NSPanel?
    @MainActor private var subPanel: NSPanel?
    @MainActor private var dockMonitor: Any?
    @MainActor private var dockTask: Task<Void, Never>?
    @MainActor private var dockAnchor: CGRect?
    @MainActor private var dockExcluded = Set<String>()
    @MainActor private var pinnedApps: [AppInfo] = []
    @MainActor private var runningAppOrder: [String] = []
    @MainActor private var currentEntries: [AppEntry] = []
    @MainActor private var onPinAction: ((String, String, String) -> Void)?

    private let frameLock = NSLock()
    private var visibleFrameCocoa: NSRect?
    private var visibleSubFrameCocoa: NSRect?
    private var cachedPrimaryHeight: CGFloat = 900

    private var keys = SwitcherKeys()
    private var compactKeys = false
    private var keySession: UInt64 = 0
    @MainActor private var localKeyMonitor: Any?
    @MainActor private var globalClickMonitor: Any?
    @MainActor private var localClickMonitor: Any?

    @MainActor
    private protocol SwitcherItemView: NSView {
        var entry: AppEntry { get }
        var bundleID: String { get }
        func setHovered(_ hovered: Bool)
        func setUnreadBadge(_ text: String?)
        func updateEntry(_ newEntry: AppEntry)
    }

    @MainActor private weak var selectedCardView: (any SwitcherItemView)?
    @MainActor private var hoveredBundleID: String?
    @MainActor private var subPanelHideWork: DispatchWorkItem?
    @MainActor private var subPanelGen: UInt64 = 0
    @MainActor private var subPanelThumbnailTask: Task<Void, Never>?

    @MainActor private var pinnedCardViews: [SwitcherCardView] = []
    @MainActor private var runningCardViews: [SwitcherCardView] = []
    @MainActor private var pinnedGridColumns: Int = 5
    @MainActor private var pinnedGridStartY: CGFloat = 20
    @MainActor private var runningGridStartY: CGFloat = 20
    @MainActor private var draggingIsPinned: Bool = true
    @MainActor private var draggingOriginalIndex: Int?
    @MainActor private var draggingTargetIndex: Int?

    @MainActor private var iconCache: [String: NSImage] = [:]
    @MainActor private var windowCacheByPID: [pid_t: [WindowEntry]] = [:]
    @MainActor private var windowSelection: Task<Void, Never>?
    @MainActor private var badgeCacheByBundle: [String: String] = [:]
    @MainActor private var cardViewsByBundle: [String: SwitcherCardView] = [:]
    @MainActor private var badgeViewsByBundle: [String: any SwitcherItemView] = [:]
    @MainActor private var orderedCardViews: [any SwitcherItemView] = []
    @MainActor private var activeGridColumns: Int = 5
    @MainActor private var axRefreshGen: UInt64 = 0
    @MainActor private var badgePollTask: Task<Void, Never>?
    @MainActor private var liveRefreshWork: DispatchWorkItem?
    @MainActor private var pendingLiveRefreshAfterDrag = false

    private var appActivateObserver: NSObjectProtocol?
    private var appLaunchObserver: NSObjectProtocol?
    private var appTerminateObserver: NSObjectProtocol?
    private var screenParamObserver: NSObjectProtocol?
    @MainActor private var cachedScreenFrames: [CGRect] = []
    @MainActor private var cachedPrimaryFrame: CGRect = .zero
    @MainActor private var filterByCurrentScreen = false
    @MainActor private var activeScreenFramesCocoa: [CGRect] = []
    @MainActor private var activePrimaryTop: CGFloat = 900
    @MainActor private var activeTargetScreenIndex: Int?
    @MainActor private var activeTargetVisibleFrame: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
    @MainActor private var activeSpaceSnapshot: DisplaySpaceLookup.Snapshot?
    @MainActor private var mruBundleIDs: [String] = []
    @MainActor private var isHoldSession = false
    @MainActor private var isCompactMRUMode = false
    @MainActor private var holdPinnedByMouse = false
    @MainActor private var pendingHoldShowWork: DispatchWorkItem?
    @MainActor private var keyboardSubPanelWork: DispatchWorkItem?
    @MainActor private var panelShownAt: CFAbsoluteTime = 0

    private let cardWidth: CGFloat = 172
    private let cardHeight: CGFloat = 58
    private let cardGap: CGFloat = 10
    private let outerPad: CGFloat = 18

    struct MRUCandidate: Equatable {
        let bundleID: String
        let isRegular: Bool
        let isTerminated: Bool
    }

    static func selectPreviousBundleID(
        mru: [String],
        running: [MRUCandidate],
        frontBundleID: String?,
        selfBundleID: String?
    ) -> String? {
        let regular = Set(
            running
                .filter { $0.isRegular && !$0.isTerminated && !$0.bundleID.isEmpty && $0.bundleID != selfBundleID }
                .map(\.bundleID)
        )
        for bid in mru where bid != frontBundleID && regular.contains(bid) {
            return bid
        }
        for candidate in running where candidate.isRegular && !candidate.isTerminated {
            if !candidate.bundleID.isEmpty && candidate.bundleID != frontBundleID && candidate.bundleID != selfBundleID {
                return candidate.bundleID
            }
        }
        return nil
    }

    init() {
        let selfID = Bundle.main.bundleIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           let frontID = front.bundleIdentifier,
           !frontID.isEmpty,
           frontID != selfID {
            MainActor.assumeIsolated {
                mruBundleIDs = [frontID]
            }
        }
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  !bid.isEmpty,
                  bid != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {
                self.recordActivatedBundle(bid)
            }
        }
        appLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  !bid.isEmpty,
                  bid != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {
                if self.panel?.isVisible == true {
                    self.scheduleLiveRefresh()
                }
            }
        }
        appTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let bid = app.bundleIdentifier
            let policy = app.activationPolicy
            let selfID = Bundle.main.bundleIdentifier
            MainActor.assumeIsolated {
                let hasCachedWindows = self.windowCacheByPID[pid] != nil
                let entryBundleIDs = Set(self.currentEntries.map(\.bundleID))
                guard Self.shouldHandleAppTermination(
                    activationPolicy: policy,
                    bundleID: bid,
                    selfBundleID: selfID,
                    hasCachedWindows: hasCachedWindows,
                    mruBundleIDs: self.mruBundleIDs,
                    currentEntryBundleIDs: entryBundleIDs
                ) else { return }
                self.windowCacheByPID.removeValue(forKey: pid)
                if let bid, !bid.isEmpty {
                    self.mruBundleIDs.removeAll { $0 == bid }
                    self.badgeCacheByBundle.removeValue(forKey: bid)
                    if self.subPanel?.isVisible == true, self.hoveredBundleID == bid {
                        self.hideSubPanelImmediately()
                    }
                }
                if self.panel?.isVisible == true {
                    self.scheduleLiveRefresh()
                }
            }
        }
    }

    deinit {
        if let dockMonitor { NSEvent.removeMonitor(dockMonitor) }
        dockTask?.cancel()
        badgePollTask?.cancel()
        badgePollTask = nil
        liveRefreshWork?.cancel()
        liveRefreshWork = nil
        if let obs = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = appLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = appTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = screenParamObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    @MainActor
    private func recordActivatedBundle(_ bundleID: String) {
        mruBundleIDs.removeAll { $0 == bundleID }
        mruBundleIDs.insert(bundleID, at: 0)
        if mruBundleIDs.count > 20 {
            mruBundleIDs.removeLast(mruBundleIDs.count - 20)
        }
    }

    @MainActor
    private func previousActiveApp() -> NSRunningApplication? {
        let running = NSWorkspace.shared.runningApplications
        let candidates = running.map {
            MRUCandidate(
                bundleID: $0.bundleIdentifier ?? "",
                isRegular: $0.activationPolicy == .regular,
                isTerminated: $0.isTerminated
            )
        }
        guard let bid = Self.selectPreviousBundleID(
            mru: mruBundleIDs,
            running: candidates,
            frontBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            selfBundleID: Bundle.main.bundleIdentifier
        ) else { return nil }
        return running.first {
            $0.bundleIdentifier == bid && !$0.isTerminated && $0.activationPolicy == .regular
        }
    }

    @MainActor
    func beginOrStepHoldSession(
        pinnedApps: [AppInfo],
        runningAppOrder: [String],
        backward: Bool,
        holdModifiers: CGEventFlags = [],
        onAutoCommit: (() -> Void)? = nil,
        onPinAction: @escaping (String, String, String) -> Void
    ) {
        self.pinnedApps = pinnedApps
        self.runningAppOrder = runningAppOrder
        self.onPinAction = onPinAction

        if !isHoldSession && !(panel?.isVisible ?? false) {
            isHoldSession = true
            holdPinnedByMouse = false
            pendingHoldShowWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isHoldSession else { return }
                self.pendingHoldShowWork = nil
                if !holdModifiers.isEmpty && !CGEventSource.flagsState(.combinedSessionState).contains(holdModifiers) {
                    onAutoCommit?()
                    self.commitHoldSessionOnModifierRelease()
                    return
                }
                self.showCompactMRU(initialBackward: backward)
            }
            pendingHoldShowWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        } else if let work = pendingHoldShowWork {
            work.cancel()
            pendingHoldShowWork = nil
            showCompactMRU(initialBackward: false)
            stepSelection(backward: backward)
        } else if panel?.isVisible == true {
            stepSelection(backward: backward)
        }
    }

    @MainActor
    func stepHoldSelection(backward: Bool) {
        guard panel?.isVisible == true else { return }
        stepSelection(backward: backward)
    }

    @MainActor
    func commitHoldSessionOnModifierRelease() {
        guard isHoldSession else { return }
        if holdPinnedByMouse {
            isHoldSession = false
            return
        }
        if let work = pendingHoldShowWork {
            work.cancel()
            pendingHoldShowWork = nil
            isHoldSession = false
            if let app = previousActiveApp() {
                if app.isHidden {
                    app.unhide()
                }
                let activated = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                if !activated || !app.isActive,
                   let url = app.bundleURL ?? app.bundleIdentifier.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                }
            }
            return
        }
        isHoldSession = false
        if panel?.isVisible == true {
            if let entry = selectedCardView?.entry ?? currentEntries.first {
                activateApp(entry)
            } else {
                hide()
            }
        }
    }

    @MainActor
    func toggle(pinnedApps: [AppInfo], runningAppOrder: [String], onPinAction: @escaping (String, String, String) -> Void) {
        self.pinnedApps = pinnedApps
        self.runningAppOrder = runningAppOrder
        self.onPinAction = onPinAction
        if let panel, panel.isVisible {
            hide()
            return
        }
        isCompactMRUMode = false
        isHoldSession = false
        holdPinnedByMouse = false
        show()
    }

    @MainActor
    func toggleCompact(pinnedApps: [AppInfo], runningAppOrder: [String], onPinAction: @escaping (String, String, String) -> Void) {
        self.pinnedApps = pinnedApps
        self.runningAppOrder = runningAppOrder
        self.onPinAction = onPinAction
        if let panel, panel.isVisible {
            hide()
            return
        }
        isHoldSession = false
        holdPinnedByMouse = false
        showCompactMRU(initialBackward: false)
    }

    @MainActor
    func updatePinnedApps(_ pinnedApps: [AppInfo], runningAppOrder: [String]) {
        self.pinnedApps = pinnedApps
        self.runningAppOrder = runningAppOrder
        if let panel, panel.isVisible {
            rebuildContent(keepingFrameOrigin: true)
        }
    }

    @MainActor
    func hide() {
        windowSelection?.cancel()
        dockTask?.cancel()
        badgePollTask?.cancel()
        badgePollTask = nil
        liveRefreshWork?.cancel()
        liveRefreshWork = nil
        pendingLiveRefreshAfterDrag = false
        dockAnchor = nil
        pendingHoldShowWork?.cancel()
        pendingHoldShowWork = nil
        keyboardSubPanelWork?.cancel()
        keyboardSubPanelWork = nil
        isHoldSession = false
        isCompactMRUMode = false
        holdPinnedByMouse = false
        subPanelHideWork?.cancel()
        subPanelHideWork = nil
        subPanelThumbnailTask?.cancel()
        subPanelThumbnailTask = nil
        subPanelGen &+= 1
        frameLock.lock()
        visibleFrameCocoa = nil
        keySession &+= 1
        keys.panelClosed()
        visibleSubFrameCocoa = nil
        frameLock.unlock()
        removeMonitors()
        Self.clearImages(in: subPanel?.contentView)
        subPanel?.orderOut(nil)
        subPanel?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        subPanel?.contentView = nil
        subPanel?.close()
        subPanel = nil
        panel?.orderOut(nil)
        panel?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel?.contentView = nil
        panel?.close()
        panel = nil
        currentEntries = []
        selectedCardView = nil
        hoveredBundleID = nil
        pinnedCardViews = []
        runningCardViews = []
        draggingOriginalIndex = nil
        draggingTargetIndex = nil
        axRefreshGen &+= 1
        cardViewsByBundle = [:]
        badgeViewsByBundle = [:]
        orderedCardViews = []
    }

    var isVisible: Bool {
        frameLock.lock()
        let v = (visibleFrameCocoa != nil)
        frameLock.unlock()
        return v
    }

    func captureShortcut(_ code: CGKeyCode) {
        frameLock.withLock { keys.captureShortcut(code) }
    }

    func resetKeys() {
        frameLock.withLock { keys = SwitcherKeys() }
    }

    func interceptKey(_ type: CGEventType, event: CGEvent) -> Bool {
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags
        let (decision, session) = frameLock.withLock {
            (keys.route(code, up: type == .keyUp, repeated: repeated, flags: flags,
                        visible: visibleFrameCocoa != nil, compact: compactKeys), keySession)
        }
        if decision == .navigate {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.frameLock.withLock({ self.keySession == session }) else { return }
                _ = self.handleKeyEvent(code, backward: flags.contains(.maskShift))
            }
        }
        return decision != .pass
    }

    func containsCGPoint(_ cgPoint: CGPoint) -> Bool {
        frameLock.lock()
        let frame = visibleFrameCocoa
        let subFrame = visibleSubFrameCocoa
        let pHeight = cachedPrimaryHeight
        frameLock.unlock()
        let cocoaPt = NSPoint(x: cgPoint.x, y: pHeight - cgPoint.y)
        if let frame, NSPointInRect(cocoaPt, frame) {
            return true
        }
        if let subFrame, NSPointInRect(cocoaPt, subFrame) {
            return true
        }
        return false
    }

    @MainActor
    private func showCompactMRU(initialBackward: Bool) {
        windowSelection?.cancel()
        liveRefreshWork?.cancel()
        liveRefreshWork = nil
        pendingLiveRefreshAfterDrag = false
        panelShownAt = CFAbsoluteTimeGetCurrent()
        ensurePanel()
        rebuildCompactMRUContent()
        if orderedCardViews.count >= 2 {
            let idx = initialBackward ? (orderedCardViews.count - 1) : 1
            selectCardByKeyboard(at: idx)
        } else if !orderedCardViews.isEmpty {
            selectCardByKeyboard(at: 0)
        }
        installMonitors()
        if let frame = panel?.frame {
            let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            frameLock.lock()
            visibleFrameCocoa = frame
            cachedPrimaryHeight = pHeight
            frameLock.unlock()
        }
        panel?.orderFrontRegardless()
        startBadgePolling()
    }

    @MainActor
    private func show() {
        windowSelection?.cancel()
        liveRefreshWork?.cancel()
        liveRefreshWork = nil
        pendingLiveRefreshAfterDrag = false
        panelShownAt = CFAbsoluteTimeGetCurrent()
        isCompactMRUMode = false
        ensurePanel()
        rebuildContent(keepingFrameOrigin: false)
        installMonitors()
        if let frame = panel?.frame {
            let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            frameLock.lock()
            visibleFrameCocoa = frame
            cachedPrimaryHeight = pHeight
            frameLock.unlock()
        }
        panel?.orderFrontRegardless()
        startBadgePolling()
    }

    @MainActor
    private func ensurePanel() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 320),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isReleasedWhenClosed = false
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.animationBehavior = .utilityWindow
            panel = p
        }
        if subPanel == nil {
            let sp = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            sp.isReleasedWhenClosed = false
            sp.isFloatingPanel = true
            sp.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            sp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            sp.backgroundColor = .clear
            sp.isOpaque = false
            sp.hasShadow = true
            sp.hidesOnDeactivate = false
            sp.animationBehavior = .none
            subPanel = sp
        }
    }

    @MainActor
    private func slotFrame(index: Int, startY: CGFloat) -> NSRect {
        let row = index / pinnedGridColumns
        let col = index % pinnedGridColumns
        return NSRect(
            x: CGFloat(col) * (cardWidth + cardGap),
            y: startY + CGFloat(row) * (cardHeight + cardGap),
            width: cardWidth,
            height: cardHeight
        )
    }

    @MainActor
    private var isScreenFilterActive: Bool {
        filterByCurrentScreen && activeScreenFramesCocoa.count > 1 && activeTargetScreenIndex != nil
    }

    @MainActor
    func configureScreenFilter(enabled: Bool) {
        guard filterByCurrentScreen != enabled else { return }
        filterByCurrentScreen = enabled
        guard let panel, panel.isVisible else { return }
        if isCompactMRUMode {
            rebuildCompactMRUContent(refreshAX: false)
        } else {
            rebuildContent(keepingFrameOrigin: true, refreshAX: false)
        }
    }

    @MainActor
    private func lockTargetScreen(useExistingIfAvailable: Bool) {
        if useExistingIfAvailable && !activeScreenFramesCocoa.isEmpty && activeTargetScreenIndex != nil {
            return
        }
        let screens = NSScreen.screens
        let frames = screens.map(\.frame)
        activeScreenFramesCocoa = frames
        activePrimaryTop = screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let mouseLoc = NSEvent.mouseLocation
        let screen = screens.first { NSPointInRect(mouseLoc, $0.frame) } ?? NSScreen.main ?? screens.first
        activeTargetScreenIndex = screen.flatMap { s in frames.firstIndex(of: s.frame) }
        activeTargetVisibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        activeSpaceSnapshot = DisplaySpaceLookup.snapshot(for: screens)
    }

    @MainActor
    private func scheduleLiveRefresh() {
        guard panel?.isVisible == true else { return }
        liveRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.liveRefreshWork = nil
            self.performLiveRefresh()
        }
        liveRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    @MainActor
    private func performLiveRefresh() {
        guard let panel, panel.isVisible else { return }
        if !isCompactMRUMode && draggingOriginalIndex != nil {
            pendingLiveRefreshAfterDrag = true
            return
        }
        pendingLiveRefreshAfterDrag = false
        if isCompactMRUMode {
            rebuildCompactMRUContent(refreshAX: true, keepingScreenLock: true)
        } else {
            rebuildContent(keepingFrameOrigin: true, refreshAX: true)
        }
    }

    @MainActor
    private func rebuildContent(keepingFrameOrigin: Bool, refreshAX: Bool = true) {
        guard let panel else { return }
        let prevSelectedBundleID = selectedCardView?.bundleID
        let prevSelectedIndex = selectedCardView.flatMap { sel in orderedCardViews.firstIndex(where: { $0 === sel }) }
        hideSubPanelImmediately()
        pinnedCardViews = []
        runningCardViews = []
        draggingOriginalIndex = nil
        draggingTargetIndex = nil
        pendingLiveRefreshAfterDrag = false
        selectedCardView = nil
        if refreshAX {
            axRefreshGen &+= 1
        }
        let refreshGen = axRefreshGen
        cardViewsByBundle = [:]
        badgeViewsByBundle = [:]
        orderedCardViews = []
        lockTargetScreen(useExistingIfAvailable: keepingFrameOrigin)
        let visible = activeTargetVisibleFrame
        let (entries, externalTargets) = collectFastEntries(allowNewOnscreenCG: refreshAX)
        currentEntries = entries

        let pinned = entries.filter { $0.isPinned }
        let others = entries.filter { !$0.isPinned }

        let cols = visible.width >= 980 ? 5 : 4
        activeGridColumns = cols

        let gridWidth = CGFloat(cols) * cardWidth + CGFloat(cols - 1) * cardGap
        let totalWidth = gridWidth + outerPad * 2

        let pinnedRows = pinned.isEmpty ? 0 : (pinned.count + cols - 1) / cols
        let otherRows = others.isEmpty ? 0 : (others.count + cols - 1) / cols

        var bodyHeight: CGFloat = outerPad * 2 + 28 + 16
        if pinnedRows > 0 {
            bodyHeight += 20 + CGFloat(pinnedRows) * cardHeight + CGFloat(max(0, pinnedRows - 1)) * cardGap + 12
        }
        if otherRows > 0 {
            bodyHeight += 20 + CGFloat(otherRows) * cardHeight + CGFloat(max(0, otherRows - 1)) * cardGap + 4
        }
        if pinnedRows == 0 && otherRows == 0 {
            bodyHeight += 60
        }

        let maxHeight = min(bodyHeight, visible.height - 80)
        let totalHeight = max(180, maxHeight)

        let origin: NSPoint
        if keepingFrameOrigin {
            origin = NSPoint(
                x: panel.frame.origin.x,
                y: panel.frame.maxY - totalHeight
            )
        } else {
            origin = NSPoint(
                x: visible.midX - totalWidth * 0.5,
                y: visible.minY + (visible.height - totalHeight) * 0.62
            )
        }
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: totalWidth, height: totalHeight), display: false)
        if keepingFrameOrigin {
            let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            frameLock.lock()
            visibleFrameCocoa = panel.frame
            cachedPrimaryHeight = pHeight
            frameLock.unlock()
        }

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: totalWidth, height: totalHeight))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = SwitcherTheme.panelBorder

        let root = NSView(frame: effect.bounds)
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)

        // Header
        let headerY = totalHeight - outerPad - 22
        let titleLabel = NSTextField(labelWithString: "应用与窗口切换")
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(x: outerPad, y: headerY, width: 200, height: 20)
        root.addSubview(titleLabel)

        let hintLabel = NSTextField(labelWithString: "悬停多窗口 · 拖动排序 · 方向键/1–9 选择 · Esc 关闭")
        hintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .right
        hintLabel.frame = NSRect(x: totalWidth - outerPad - 400, y: headerY + 1, width: 400, height: 18)
        root.addSubview(hintLabel)

        // Scrollable grid area
        let scrollY = outerPad
        let scrollTop = headerY - 8
        let scrollHeight = max(60, scrollTop - scrollY)

        let scroll = NSScrollView(frame: NSRect(x: outerPad, y: scrollY, width: gridWidth, height: scrollHeight))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        var rawDocHeight: CGFloat = 0
        if pinnedRows > 0 {
            rawDocHeight += 20 + CGFloat(pinnedRows) * cardHeight + CGFloat(max(0, pinnedRows - 1)) * cardGap + 12
        }
        if otherRows > 0 {
            rawDocHeight += 20 + CGFloat(otherRows) * cardHeight + CGFloat(max(0, otherRows - 1)) * cardGap + 4
        }
        scroll.hasVerticalScroller = (rawDocHeight > scrollHeight + 1)
        let docHeight = max(rawDocHeight, scrollHeight)

        let docView = FlippedView(frame: NSRect(x: 0, y: 0, width: gridWidth, height: docHeight))
        var cursorY: CGFloat = 0

        if !pinned.isEmpty {
            let sec = sectionLabel("固定应用", frame: NSRect(x: 0, y: cursorY, width: gridWidth, height: 16))
            docView.addSubview(sec)
            cursorY += 20
            pinnedGridColumns = cols
            pinnedGridStartY = cursorY
            cursorY = layoutGrid(entries: pinned, columns: cols, in: docView, startY: cursorY) + 12
        }

        if !others.isEmpty {
            let sec = sectionLabel("运行中的应用", frame: NSRect(x: 0, y: cursorY, width: gridWidth, height: 16))
            docView.addSubview(sec)
            cursorY += 20
            pinnedGridColumns = cols
            runningGridStartY = cursorY
            _ = layoutGrid(entries: others, columns: cols, in: docView, startY: cursorY)
        }

        if pinned.isEmpty && others.isEmpty {
            let emptyText = isScreenFilterActive ? "当前显示器暂无运行中的应用" : "暂无运行中的应用"
            let empty = NSTextField(labelWithString: emptyText)
            empty.font = NSFont.systemFont(ofSize: 13)
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.frame = NSRect(x: 0, y: (docHeight - 20) * 0.5, width: gridWidth, height: 20)
            docView.addSubview(empty)
        }

        scroll.documentView = docView
        root.addSubview(scroll)
        panel.contentView = effect

        if let prevSelectedBundleID,
           let resolvedIdx = Self.resolvedSelectionIndex(
               previousBundleID: prevSelectedBundleID,
               previousIndex: prevSelectedIndex,
               newBundleIDs: orderedCardViews.map(\.bundleID),
               fallbackToFirst: false
           ) {
            selectCardByKeyboard(at: resolvedIdx)
        }

        if refreshAX {
            refreshWindowsAsync(targets: externalTargets, expectedGen: refreshGen)
            refreshDockBadgesAsync(expectedGen: refreshGen)
        }
    }

    @MainActor
    private func collectMRUEntries(allowNewOnscreenCG: Bool) -> ([AppEntry], [(bundleID: String, pid: pid_t, cgList: [CGWinInfo])]) {
        let selfID = Bundle.main.bundleIdentifier
        var runningByBundle: [String: NSRunningApplication] = [:]
        var activePIDs = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            activePIDs.insert(app.processIdentifier)
            guard let bid = app.bundleIdentifier, !bid.isEmpty, bid != selfID else { continue }
            if runningByBundle[bid] == nil {
                runningByBundle[bid] = app
            }
        }
        windowCacheByPID = windowCacheByPID.filter { activePIDs.contains($0.key) }

        let selfWins = Self.selfWindowEntries()
        let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if let selfID, !selfID.isEmpty, (!selfWins.isEmpty || frontID == selfID) {
            runningByBundle[selfID] = NSRunningApplication.current
        }

        let cgWindowsByPID = Self.collectCGWindowsByPID()
        var orderedBundles: [String] = []
        var seen = Set<String>()
        if !frontID.isEmpty, runningByBundle[frontID] != nil, seen.insert(frontID).inserted {
            orderedBundles.append(frontID)
        }
        for bid in mruBundleIDs where runningByBundle[bid] != nil {
            if seen.insert(bid).inserted {
                orderedBundles.append(bid)
            }
        }
        let remaining = runningByBundle.keys
            .filter { !seen.contains($0) }
            .sorted { lhs, rhs in
                let ln = runningByBundle[lhs]?.localizedName ?? lhs
                let rn = runningByBundle[rhs]?.localizedName ?? rhs
                let cmp = ln.localizedCaseInsensitiveCompare(rn)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs < rhs
            }
        orderedBundles.append(contentsOf: remaining)

        var entries: [AppEntry] = []
        var externalTargets: [(bundleID: String, pid: pid_t, cgList: [CGWinInfo])] = []
        for bid in orderedBundles {
            guard let runApp = runningByBundle[bid] else { continue }
            let name = runApp.localizedName ?? bid
            let icon = iconForApp(bundleID: bid, runningApp: runApp)
            let windows: [WindowEntry]
            let cgList: [CGWinInfo]
            if bid == selfID {
                windows = selfWins
                cgList = []
            } else {
                let pid = runApp.processIdentifier
                cgList = cgWindowsByPID[pid] ?? []
                windows = mergeExternalWindows(pid: pid, cgList: cgList, allowNewOnscreenCG: allowNewOnscreenCG)
                externalTargets.append((bundleID: bid, pid: pid, cgList: cgList))
            }
            let filteredWindows: [WindowEntry]
            let totalCount: Int
            if isScreenFilterActive, let targetIdx = activeTargetScreenIndex {
                let res = Self.filterWindowEntries(
                    windows,
                    appIsHidden: runApp.isHidden,
                    targetScreenIndex: targetIdx,
                    screenFramesCocoa: activeScreenFramesCocoa,
                    primaryTop: activePrimaryTop,
                    screenUUIDs: activeSpaceSnapshot?.screenUUIDs ?? []
                )
                if !res.showApp { continue }
                if res.totalCount == 0 && !shouldShowWhenEmpty(cgList: cgList, targetScreenIndex: targetIdx) {
                    continue
                }
                filteredWindows = res.kept
                totalCount = res.totalCount
            } else {
                filteredWindows = windows
                totalCount = windows.count
            }
            entries.append(AppEntry(
                bundleID: bid,
                name: name,
                icon: icon,
                isPinned: false,
                isRunning: true,
                runningApp: runApp,
                windows: filteredWindows,
                totalWindowCount: totalCount,
                shortcutIndex: nil
            ))
        }
        return (entries, externalTargets)
    }

    @MainActor
    private func rebuildCompactMRUContent(refreshAX: Bool = true, keepingScreenLock: Bool = false) {
        guard let panel else { return }
        let prevSelectedBundleID = selectedCardView?.bundleID
        let prevSelectedIndex = selectedCardView.flatMap { sel in orderedCardViews.firstIndex(where: { $0 === sel }) }
        hideSubPanelImmediately()
        isCompactMRUMode = true
        pinnedCardViews = []
        runningCardViews = []
        draggingOriginalIndex = nil
        draggingTargetIndex = nil
        pendingLiveRefreshAfterDrag = false
        if refreshAX {
            axRefreshGen &+= 1
        }
        let refreshGen = axRefreshGen
        cardViewsByBundle = [:]
        badgeViewsByBundle = [:]
        orderedCardViews = []
        selectedCardView = nil

        lockTargetScreen(useExistingIfAvailable: !refreshAX || keepingScreenLock)
        let visible = activeTargetVisibleFrame
        let (entries, externalTargets) = collectMRUEntries(allowNewOnscreenCG: refreshAX)
        currentEntries = entries

        let tileW: CGFloat = 86
        let tileH: CGFloat = 92
        let tileGap: CGFloat = 8
        let pad: CGFloat = 16
        let footerH: CGFloat = 18

        let count = max(1, entries.count)
        let rawRowW = CGFloat(count) * tileW + CGFloat(max(0, count - 1)) * tileGap
        let maxStripW = max(248, visible.width - 80 - pad * 2)
        let stripW = min(rawRowW, maxStripW)
        let totalW = max(280, stripW + pad * 2)
        let totalH = pad + tileH + 8 + footerH + 10

        let origin = NSPoint(
            x: visible.midX - totalW * 0.5,
            y: visible.minY + (visible.height - totalH) * 0.54
        )
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: totalW, height: totalH), display: false)

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = SwitcherTheme.panelBorder

        let root = NSView(frame: effect.bounds)
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)

        let scrollW = totalW - pad * 2
        let scroll = NSScrollView(frame: NSRect(x: pad, y: 10 + footerH + 8, width: scrollW, height: tileH))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = (rawRowW > scrollW + 1)
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let docW = max(rawRowW, scrollW)
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: docW, height: tileH))
        let startX = entries.isEmpty ? 0 : max(0, (docW - rawRowW) * 0.5)

        if entries.isEmpty {
            let emptyText = isScreenFilterActive ? "当前显示器暂无运行中的应用" : "暂无运行中的应用"
            let empty = NSTextField(labelWithString: emptyText)
            empty.font = NSFont.systemFont(ofSize: 13)
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.frame = NSRect(x: 0, y: (tileH - 20) * 0.5, width: docW, height: 20)
            docView.addSubview(empty)
        } else {
            for (idx, entry) in entries.enumerated() {
                let x = startX + CGFloat(idx) * (tileW + tileGap)
                let tile = CompactMRUTileView(
                    frame: NSRect(x: x, y: 0, width: tileW, height: tileH),
                    entry: entry,
                    onHover: { [weak self] item in
                        guard let self else { return }
                        if CFAbsoluteTimeGetCurrent() - self.panelShownAt <= 0.20 { return }
                        self.keyboardSubPanelWork?.cancel()
                        self.keyboardSubPanelWork = nil
                        self.subPanelHideWork?.cancel()
                        self.subPanelHideWork = nil
                        self.selectedCardView?.setHovered(false)
                        item.setHovered(true)
                        self.selectedCardView = item
                        let liveEntry = item.entry
                        if liveEntry.shouldShowWindowPreview {
                            if self.isHoldSession {
                                self.holdPinnedByMouse = true
                            }
                            self.showSubPanel(for: liveEntry, anchorCard: item)
                        } else {
                            self.hideSubPanelImmediately()
                        }
                    },
                    onHoverExit: { [weak self] _ in
                        self?.scheduleSubPanelHide()
                    },
                    onActivate: { [weak self] item in
                        self?.activateApp(item.entry)
                    }
                )
                if let cachedBadge = badgeCacheByBundle[entry.bundleID], !cachedBadge.isEmpty {
                    tile.setUnreadBadge(cachedBadge)
                }
                orderedCardViews.append(tile)
                badgeViewsByBundle[entry.bundleID] = tile
                docView.addSubview(tile)
            }
        }

        scroll.documentView = docView
        root.addSubview(scroll)

        let footer = NSTextField(labelWithString: "Tab / ⇧Tab 切换 · 悬停多窗口 · 松开即切 · Esc 取消")
        footer.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footer.textColor = .secondaryLabelColor
        footer.alignment = .center
        footer.frame = NSRect(x: pad, y: 10, width: scrollW, height: footerH)
        root.addSubview(footer)

        panel.contentView = effect
        let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        frameLock.lock()
        visibleFrameCocoa = panel.frame
        cachedPrimaryHeight = pHeight
        frameLock.unlock()

        if !orderedCardViews.isEmpty, (prevSelectedBundleID != nil || !refreshAX) {
            if let resolvedIdx = Self.resolvedSelectionIndex(
                previousBundleID: prevSelectedBundleID,
                previousIndex: prevSelectedIndex,
                newBundleIDs: orderedCardViews.map(\.bundleID),
                fallbackToFirst: true
            ) {
                selectCardByKeyboard(at: resolvedIdx)
            }
        }
        if !refreshAX {
            return
        }
        refreshWindowsAsync(targets: externalTargets, expectedGen: refreshGen)
        refreshDockBadgesAsync(expectedGen: refreshGen)
    }

    private func sectionLabel(_ text: String, frame: NSRect) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        lbl.textColor = .secondaryLabelColor
        lbl.frame = frame
        return lbl
    }

    @MainActor
    private func layoutGrid(entries: [AppEntry], columns: Int, in container: NSView, startY: CGFloat) -> CGFloat {
        for (idx, entry) in entries.enumerated() {
            let row = idx / columns
            let col = idx % columns
            let x = CGFloat(col) * (cardWidth + cardGap)
            let y = startY + CGFloat(row) * (cardHeight + cardGap)
            let card = SwitcherCardView(
                frame: NSRect(x: x, y: y, width: cardWidth, height: cardHeight),
                entry: entry,
                onHover: { [weak self] cardView in
                    guard let self, self.draggingOriginalIndex == nil else { return }
                    self.subPanelHideWork?.cancel()
                    self.subPanelHideWork = nil
                    self.selectedCardView?.setHovered(false)
                    cardView.setHovered(true)
                    self.selectedCardView = cardView
                    let liveEntry = cardView.entry
                    if liveEntry.shouldShowWindowPreview {
                        self.showSubPanel(for: liveEntry, anchorCard: cardView)
                    } else {
                        self.hideSubPanelImmediately()
                    }
                },
                onHoverExit: { [weak self] cardView in
                    guard let self, self.draggingOriginalIndex == nil else { return }
                    if self.hoveredBundleID != cardView.bundleID {
                        cardView.setHovered(false)
                        if self.selectedCardView === cardView {
                            self.selectedCardView = nil
                        }
                    }
                    self.scheduleSubPanelHide()
                },
                onActivate: { [weak self] cardView in
                    self?.activateApp(cardView.entry)
                },
                onPinAction: { [weak self] kind in
                    self?.onPinAction?(kind, entry.bundleID, entry.name)
                },
                onHideApp: { [weak self] in
                    entry.runningApp?.hide()
                    self?.hide()
                },
                onQuitApp: { [weak self] in
                    guard let self else { return }
                    if entry.bundleID == Bundle.main.bundleIdentifier {
                        self.hideSubPanelImmediately()
                        for w in Self.selfNormalWindows() {
                            w.close()
                        }
                        self.rebuildContent(keepingFrameOrigin: true)
                        if let panel = self.panel {
                            self.frameLock.lock()
                            self.visibleFrameCocoa = panel.frame
                            self.frameLock.unlock()
                        }
                        return
                    }
                    if entry.bundleID != "com.apple.finder" {
                        entry.runningApp?.terminate()
                    }
                    self.hideSubPanelImmediately()
                    for delay in [0.25, 0.75] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            Task { @MainActor [weak self] in
                                guard let self, let panel = self.panel, panel.isVisible else { return }
                                self.rebuildContent(keepingFrameOrigin: true)
                                self.frameLock.lock()
                                self.visibleFrameCocoa = panel.frame
                                self.frameLock.unlock()
                            }
                        }
                    }
                },
                onDragBegin: { [weak self] card in
                    guard let self else { return }
                    let list = entry.isPinned ? self.pinnedCardViews : self.runningCardViews
                    guard list.count >= 2,
                          let origIdx = list.firstIndex(where: { $0 === card }) else { return }
                    self.hideSubPanelImmediately()
                    self.draggingIsPinned = entry.isPinned
                    self.draggingOriginalIndex = origIdx
                    self.draggingTargetIndex = origIdx
                    card.superview?.addSubview(card, positioned: .above, relativeTo: nil)
                    card.setDraggingStyle(true)
                },
                onDragMove: { [weak self] card in
                    guard let self, self.draggingOriginalIndex != nil else { return }
                    let list = self.draggingIsPinned ? self.pinnedCardViews : self.runningCardViews
                    guard list.count >= 2 else { return }
                    let sectionStartY = self.draggingIsPinned ? self.pinnedGridStartY : self.runningGridStartY
                    let cx = card.frame.midX
                    let cy = card.frame.midY
                    let col = max(0, min(self.pinnedGridColumns - 1, Int(floor((cx + self.cardGap * 0.5) / (self.cardWidth + self.cardGap)))))
                    let row = max(0, Int(floor((cy - sectionStartY + self.cardGap * 0.5) / (self.cardHeight + self.cardGap))))
                    let targetIdx = max(0, min(list.count - 1, row * self.pinnedGridColumns + col))
                    if targetIdx != self.draggingTargetIndex {
                        self.draggingTargetIndex = targetIdx
                        let others = list.filter { $0 !== card }
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.14
                            ctx.allowsImplicitAnimation = true
                            for (i, other) in others.enumerated() {
                                let slot = i >= targetIdx ? i + 1 : i
                                other.animator().frame = self.slotFrame(index: slot, startY: sectionStartY)
                            }
                        }
                    }
                },
                onDragEnd: { [weak self] card in
                    guard let self else { return }
                    card.setDraggingStyle(false)
                    let isPinned = self.draggingIsPinned
                    let sectionStartY = isPinned ? self.pinnedGridStartY : self.runningGridStartY
                    let orig = self.draggingOriginalIndex
                    let target = self.draggingTargetIndex
                    self.draggingOriginalIndex = nil
                    self.draggingTargetIndex = nil
                    let hadPendingLiveRefresh = self.pendingLiveRefreshAfterDrag
                    self.pendingLiveRefreshAfterDrag = false
                    if let orig, let target, orig != target {
                        if isPinned {
                            if let appIdx = self.pinnedApps.firstIndex(where: { $0.bundleID == card.bundleID }) {
                                let moved = self.pinnedApps.remove(at: appIdx)
                                self.pinnedApps.insert(moved, at: min(target, self.pinnedApps.count))
                            }
                            self.onPinAction?("switcher_pin_move", card.bundleID, "\(target)")
                        } else {
                            var visibleOrder = self.runningCardViews.map { $0.bundleID }
                            if orig < visibleOrder.count {
                                let movedID = visibleOrder.remove(at: orig)
                                visibleOrder.insert(movedID, at: min(target, visibleOrder.count))
                            }
                            let visibleSet = Set(visibleOrder)
                            let merged = visibleOrder + self.runningAppOrder.filter { !visibleSet.contains($0) }
                            self.runningAppOrder = merged
                            self.onPinAction?("switcher_running_order", "", merged.joined(separator: ","))
                        }
                        self.rebuildContent(keepingFrameOrigin: true)
                    } else if let orig {
                        if hadPendingLiveRefresh {
                            self.performLiveRefresh()
                        } else {
                            NSAnimationContext.runAnimationGroup { ctx in
                                ctx.duration = 0.14
                                ctx.allowsImplicitAnimation = true
                                card.animator().frame = self.slotFrame(index: orig, startY: sectionStartY)
                            }
                        }
                    } else if hadPendingLiveRefresh {
                        self.performLiveRefresh()
                    }
                }
            )
            if entry.isPinned {
                pinnedCardViews.append(card)
            } else {
                runningCardViews.append(card)
            }
            if let cachedBadge = badgeCacheByBundle[entry.bundleID], !cachedBadge.isEmpty {
                card.setUnreadBadge(cachedBadge)
            }
            orderedCardViews.append(card)
            cardViewsByBundle[entry.bundleID] = card
            badgeViewsByBundle[entry.bundleID] = card
            container.addSubview(card)
        }
        let rows = (entries.count + columns - 1) / columns
        return startY + CGFloat(rows) * cardHeight + CGFloat(max(0, rows - 1)) * cardGap
    }

    @MainActor
    private func refreshCachedScreens() {
        let screens = NSScreen.screens
        cachedPrimaryFrame = screens.first?.frame ?? .zero
        cachedScreenFrames = screens.map(\.frame)
    }

    @MainActor
    func configureDockPreview(enabled: Bool, excluded: Set<String>) {
        guard enabled != (dockMonitor != nil) || dockExcluded != excluded else { return }
        dockTask?.cancel()
        if dockAnchor != nil { hideSubPanelImmediately() }
        dockExcluded = excluded
        if let dockMonitor { NSEvent.removeMonitor(dockMonitor) }
        dockMonitor = nil
        if let screenParamObserver {
            NotificationCenter.default.removeObserver(screenParamObserver)
            self.screenParamObserver = nil
        }
        guard enabled else { return }
        refreshCachedScreens()
        screenParamObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshCachedScreens()
            }
        }
        dockMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown
        ]) { [weak self] event in
            self?.dockHover(event)
        }
    }

    @MainActor private func dockHover(_ event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        if event.type == .mouseMoved && dockAnchor == nil && dockTask == nil {
            if cachedScreenFrames.isEmpty { refreshCachedScreens() }
            guard let frame = cachedScreenFrames.first(where: { $0.contains(mouse) }),
                  min(mouse.x - frame.minX, frame.maxX - mouse.x, mouse.y - frame.minY) <= 220 else {
                return
            }
        }
        dockTask?.cancel()
        guard panel?.isVisible != true else { return }
        if cachedScreenFrames.isEmpty { refreshCachedScreens() }
        let primary = cachedPrimaryFrame
        guard event.type == .mouseMoved, NSEvent.pressedMouseButtons == 0,
              !primary.isEmpty,
              let frame = cachedScreenFrames.first(where: { $0.contains(mouse) }) else {
            if dockAnchor != nil { hideSubPanelImmediately() }
            return
        }
        if let dockAnchor {
            if dockAnchor.contains(mouse) || subPanel?.frame.contains(mouse) == true {
                subPanelHideWork?.cancel()
                subPanelHideWork = nil
                return
            }
            if subPanelHideWork == nil { scheduleSubPanelHide() }
        }
        guard min(mouse.x - frame.minX, frame.maxX - mouse.x, mouse.y - frame.minY) <= 220 else { return }
        let point = CGPoint(x: mouse.x, y: primary.maxY - mouse.y)
        let width = primary.width
        let exclusions = dockExcluded
        dockTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { () -> (pid_t, CGRect, SendableWindowBox)? in
                guard AXIsProcessTrusted(), let icon = DockTarget.icon(at: point),
                      let id = Bundle(url: icon.url)?.bundleIdentifier, !exclusions.contains(id) else { return nil }
                let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
                    $0.bundleURL?.standardizedFileURL.path == icon.url.standardizedFileURL.path
                }
                guard apps.count == 1, let app = apps.first, app.processIdentifier != getpid() else { return nil }
                let pid = app.processIdentifier
                let list = Self.collectCGWindowsByPID()[pid] ?? []
                let spaceSnapshot = DisplaySpaceLookup.inactiveSpaceSnapshot()
                guard let wins = Self.axWindows(for: pid, cgList: list, primaryWidth: width, spaceSnapshot: spaceSnapshot), !wins.isEmpty else { return nil }
                return (pid, icon.frame, SendableWindowBox(windows: wins))
            }.value
            guard !Task.isCancelled, let self, self.panel?.isVisible != true,
                  let (pid, rect, box) = result, let app = NSRunningApplication(processIdentifier: pid),
                  let id = app.bundleIdentifier, !exclusions.contains(id) else { return }
            let anchor = LayoutGeometry.flip(rect, primaryTop: primary.maxY)
            guard anchor.contains(NSEvent.mouseLocation) else { return }
            self.ensurePanel()
            self.hideSubPanelImmediately()
            self.dockAnchor = anchor
            let entry = AppEntry(bundleID: id, name: app.localizedName ?? id,
                                 icon: self.iconForApp(bundleID: id, runningApp: app),
                                 isPinned: false, isRunning: true, runningApp: app,
                                 windows: box.windows, shortcutIndex: nil)
            self.showSubPanel(for: entry, anchorCard: nil)
        }
    }

    @MainActor
    private func scheduleSubPanelHide() {
        subPanelHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.hideSubPanelImmediately()
            }
        }
        subPanelHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    @MainActor
    private func hideSubPanelImmediately() {
        dockAnchor = nil
        subPanelHideWork?.cancel()
        subPanelHideWork = nil
        subPanelThumbnailTask?.cancel()
        subPanelThumbnailTask = nil
        let wasVisible = (hoveredBundleID != nil)
        hoveredBundleID = nil
        subPanelGen &+= 1
        frameLock.lock()
        visibleSubFrameCocoa = nil
        frameLock.unlock()
        Self.clearImages(in: subPanel?.contentView)
        subPanel?.orderOut(nil)
        subPanel?.contentView?.subviews.forEach { $0.removeFromSuperview() }
        subPanel?.contentView = nil
        subPanel?.close()
        subPanel = nil
        if wasVisible, let sel = selectedCardView {
            let mouseLoc = NSEvent.mouseLocation
            let insideSel: Bool
            if let panel {
                let ptInWin = panel.convertPoint(fromScreen: mouseLoc)
                let ptInSel = sel.convert(ptInWin, from: nil)
                insideSel = sel.bounds.contains(ptInSel)
            } else {
                insideSel = false
            }
            if !insideSel {
                sel.setHovered(false)
                selectedCardView = nil
            }
        }
    }

    @MainActor
    private func showSubPanel(for entry: AppEntry, anchorCard: NSView?) {
        guard panel != nil || dockAnchor != nil else { return }
        if subPanel == nil || panel == nil { ensurePanel() }
        guard let panel, let subPanel else { return }
        if hoveredBundleID == entry.bundleID && subPanel.isVisible {
            return
        }
        hoveredBundleID = entry.bundleID
        subPanelGen &+= 1
        let gen = subPanelGen

        let cardScreenRect = anchorCard.map { panel.convertToScreen($0.convert($0.bounds, to: nil)) } ?? dockAnchor ?? .zero
        let screen = NSScreen.screens.first { $0.frame.intersects(cardScreenRect) } ?? panel.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let hasScreenPerm = CGPreflightScreenCaptureAccess()
        let maxThumbsPerRow = 3
        let thumbW: CGFloat = 176
        let thumbH: CGFloat = 126
        let pad: CGFloat = 12
        let gap: CGFloat = 10

        let winCount = entry.windows.count
        let titleCount = dockAnchor == nil ? min(winCount, 6) : winCount
        let popW: CGFloat
        let popH: CGFloat
        if hasScreenPerm {
            let cols = min(winCount, maxThumbsPerRow)
            let rows = (winCount + maxThumbsPerRow - 1) / maxThumbsPerRow
            popW = pad * 2 + CGFloat(cols) * thumbW + CGFloat(max(0, cols - 1)) * gap
            popH = pad * 2 + 20 + CGFloat(rows) * thumbH + CGFloat(max(0, rows - 1)) * gap
        } else {
            popW = 264
            let rowsH = CGFloat(titleCount) * 32 + CGFloat(max(0, titleCount - 1)) * 4
            popH = pad * 2 + 20 + rowsH + 34 // includes Screen Recording prompt footer
        }

        // Flush below the card (0pt gap so moving cursor down never touches another card),
        // or flush above if not enough room below.
        var popX = cardScreenRect.origin.x
        if popX + popW > visible.maxX - 8 {
            popX = visible.maxX - 8 - popW
        }
        if popX < visible.minX + 8 {
            popX = visible.minX + 8
        }
        var popY = cardScreenRect.origin.y - popH
        if popY < visible.minY + 8 {
            popY = cardScreenRect.maxY
        }

        var popFrame = NSRect(x: popX, y: popY, width: popW, height: popH)
        if let dockAnchor, let screen {
            popFrame.size.height = min(popH, visible.height * 0.78)
            popFrame = DockTarget.previewFrame(icon: dockAnchor, screen: screen.frame, visible: visible, size: popFrame.size)
        }
        subPanel.setFrame(popFrame, display: false)
        frameLock.lock()
        visibleSubFrameCocoa = popFrame
        frameLock.unlock()

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: popW, height: popH))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = SwitcherTheme.subPanelBorder

        let hoverWrap = SubPanelContainerView(frame: effect.bounds) { [weak self] inside in
            if inside {
                self?.subPanelHideWork?.cancel()
                self?.subPanelHideWork = nil
            } else {
                self?.scheduleSubPanelHide()
            }
        }
        effect.addSubview(hoverWrap)

        let header = NSTextField(labelWithString: "\(entry.name)（\(winCount) 个窗口）")
        header.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        header.textColor = .labelColor
        header.frame = NSRect(x: pad, y: popH - pad - 16, width: popW - pad * 2, height: 16)
        hoverWrap.addSubview(header)

        if hasScreenPerm {
            var thumbViews: [(CGWindowID, NSImageView)] = []
            let startY = popH - pad - 20 - thumbH
            for (idx, win) in entry.windows.enumerated() {
                let row = idx / maxThumbsPerRow
                let col = idx % maxThumbsPerRow
                let x = pad + CGFloat(col) * (thumbW + gap)
                let y = startY - CGFloat(row) * (thumbH + gap)
                let card = WindowThumbCard(
                    frame: NSRect(x: x, y: y, width: thumbW, height: thumbH),
                    title: win.title,
                    minimized: win.minimized,
                    onClick: { [weak self] in
                        self?.activateWindow(entry: entry, window: win)
                    },
                    onClose: { [weak self] in
                        self?.closeWindow(entry: entry, window: win)
                    }
                )
                hoverWrap.addSubview(card)
                if let wid = win.cgWindowID {
                    thumbViews.append((wid, card.imageView))
                }
            }
            if !thumbViews.isEmpty {
                loadThumbnails(for: thumbViews, expectedGen: gen)
            }
        } else {
            var y = popH - pad - 20 - 30
            for win in entry.windows.prefix(titleCount) {
                let rowBtn = WindowRowButton(
                    frame: NSRect(x: pad, y: y, width: popW - pad * 2, height: 30),
                    title: win.title,
                    minimized: win.minimized,
                    onClick: { [weak self] in
                        self?.activateWindow(entry: entry, window: win)
                    },
                    onClose: { [weak self] in
                        self?.closeWindow(entry: entry, window: win)
                    }
                )
                hoverWrap.addSubview(rowBtn)
                y -= 34
            }
            let permBtn = ActionLinkButton(
                frame: NSRect(x: pad, y: pad, width: popW - pad * 2, height: 24),
                title: "开启「屏幕录制」可显示窗口缩略图预览"
            ) { [weak self] in
                self?.hide()
                _ = CGRequestScreenCaptureAccess()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            hoverWrap.addSubview(permBtn)
        }

        if popH > popFrame.height {
            let scroll = NSScrollView(frame: CGRect(origin: .zero, size: popFrame.size))
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = effect
            scroll.contentView.scroll(to: CGPoint(x: 0, y: popH - popFrame.height))
            subPanel.contentView = scroll
        } else {
            subPanel.contentView = effect
        }
        subPanel.orderFrontRegardless()
    }

    @MainActor
    private static func clearImages(in view: NSView?) {
        guard let view else { return }
        if let imageView = view as? NSImageView {
            imageView.image = nil
        }
        for sub in view.subviews {
            clearImages(in: sub)
        }
    }

    static func missingThumbnailIDs(requested: [CGWindowID], captured: Set<CGWindowID>) -> [CGWindowID] {
        var seen = Set<CGWindowID>()
        var missing: [CGWindowID] = []
        for wid in requested where !captured.contains(wid) && seen.insert(wid).inserted {
            missing.append(wid)
        }
        return missing
    }

    static func downscaleThumbnail(_ image: CGImage, maxWidth: Int, maxHeight: Int) -> CGImage? {
        guard maxWidth > 0, maxHeight > 0 else { return nil }
        if image.width <= maxWidth && image.height <= maxHeight {
            return image
        }
        let scale = min(Double(maxWidth) / Double(image.width), Double(maxHeight) / Double(image.height))
        let targetW = max(1, Int((Double(image.width) * scale).rounded()))
        let targetH = max(1, Int((Double(image.height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }

    @MainActor
    private func loadThumbnails(for items: [(CGWindowID, NSImageView)], expectedGen: UInt64) {
        subPanelThumbnailTask?.cancel()
        let wantedIDs = Set(items.map { $0.0 })
        subPanelThumbnailTask = Task { [weak self] in
            var capturedIDs = Set<CGWindowID>()
            if let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) {
                let scWindows = content.windows.filter { wantedIDs.contains($0.windowID) }
                for scWin in scWindows {
                    guard !Task.isCancelled, let self else { return }
                    let stillValid = await MainActor.run { self.subPanelGen == expectedGen }
                    guard stillValid else { return }
                    let wid = scWin.windowID
                    let filter = SCContentFilter(desktopIndependentWindow: scWin)
                    let cfg = SCStreamConfiguration()
                    cfg.width = 336
                    cfg.height = 192
                    cfg.showsCursor = false
                    guard let cgImg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
                        continue
                    }
                    guard !Task.isCancelled else { return }
                    capturedIDs.insert(wid)
                    let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                    await MainActor.run { [weak self] in
                        guard let self, self.subPanelGen == expectedGen else { return }
                        if let target = items.first(where: { $0.0 == wid })?.1 {
                            target.image = nsImg
                        }
                    }
                }
            }

            let missing = Self.missingThumbnailIDs(requested: items.map(\.0), captured: capturedIDs)
            for wid in missing {
                guard !Task.isCancelled, let self else { return }
                let stillValid = await MainActor.run { self.subPanelGen == expectedGen }
                guard stillValid else { return }
                guard let cgImg = OffscreenWindowCapture.capture(windowID: wid, maxWidth: 336, maxHeight: 192) else {
                    continue
                }
                guard !Task.isCancelled else { return }
                let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                await MainActor.run { [weak self] in
                    guard let self, self.subPanelGen == expectedGen else { return }
                    if let target = items.first(where: { $0.0 == wid })?.1 {
                        target.image = nsImg
                    }
                }
            }
        }
    }

    @MainActor
    private func activateApp(_ entry: AppEntry) {
        if entry.isSplitAcrossDisplays, let first = entry.windows.first {
            activateWindow(entry: entry, window: first)
            return
        }
        hide()
        if entry.bundleID == Bundle.main.bundleIdentifier {
            if let win = Self.selfNormalWindows().first {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                onPinAction?("switcher_open_settings", entry.bundleID, "")
            }
            return
        }
        if let app = entry.runningApp {
            if app.isHidden {
                app.unhide()
            }
            if !entry.windows.isEmpty && entry.windows.allSatisfy({ $0.minimized }),
               let firstWin = entry.windows[0].axElement {
                AXUIElementSetAttributeValue(firstWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(firstWin, kAXRaiseAction as CFString)
            }
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            if entry.windows.isEmpty || !app.isActive {
                if let url = app.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                }
            }
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        }
    }

    @MainActor
    private func activateWindow(entry: AppEntry, window: WindowEntry) {
        hide()
        if let nsWin = window.nsWindow {
            if nsWin.isMiniaturized {
                nsWin.deminiaturize(nil)
            }
            nsWin.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let app = entry.runningApp, !app.isTerminated else { return }
        let pid = app.processIdentifier
        let id = window.cgWindowID
        windowSelection = Task { @MainActor in
            let started = ProcessInfo.processInfo.systemUptime
            var target = window.axElement
            // Some apps expose an AX window but no WindowServer number. Keep
            // that element if it is still valid, never substitute a sibling.
            if let cached = target {
                var role: CFTypeRef?
                if AXUIElementCopyAttributeValue(cached, kAXRoleAttribute as CFString, &role) == .invalidUIElement {
                    target = nil
                } else if let id, let actual = AXWindowNumber.read(cached), actual != id {
                    target = nil
                }
            }
            if let id, target == nil {
                // A preview can be clicked before the asynchronous AX refresh finishes.
                let result = await Task.detached(priority: .userInitiated) {
                    Self.resolveWindow(pid: pid, id: id)
                }.value
                target = result?.element
            }
            guard !Task.isCancelled, !app.isTerminated, (target != nil || id != nil), !Self.superseded(started) else { return }
            if let target {
                AXUIElementSetMessagingTimeout(target, 0.05)
                if window.minimized {
                    AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
            }
            if app.isHidden { app.unhide() }
            let focusedSingle = id.map { SingleWindowActivator.focus(pid: pid, windowID: $0) } ?? false
            if !focusedSingle {
                let activated = app.activate(options: .activateIgnoringOtherApps)
                if !activated || !app.isActive,
                   let url = app.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
                }
            }
            let owner = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(owner, 0.05)
            // Activation can restore the previous main window after the first raise.
            for delay in [0, 75, 150] {
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
                    guard !Task.isCancelled, !app.isTerminated, !Self.superseded(started) else { return }
                    guard app.isActive else { continue }
                    if let id, Self.frontWindowID(pid: pid) == id { continue }
                    if target == nil, let id {
                        target = await Task.detached(priority: .userInitiated) {
                            Self.resolveWindow(pid: pid, id: id)?.element
                        }.value
                    }
                }
                guard let resolved = target else { continue }
                AXUIElementSetAttributeValue(resolved, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(owner, kAXFocusedWindowAttribute as CFString, resolved)
                AXUIElementPerformAction(resolved, kAXRaiseAction as CFString)
            }
        }
    }

    private struct ResolvedWindow: @unchecked Sendable {
        let element: AXUIElement
    }

    private static func resolveWindow(pid: pid_t, id: CGWindowID) -> ResolvedWindow? {
        let owner = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(owner, 0.08)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(owner, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement],
              let target = windows.first(where: { AXWindowNumber.read($0) == id }) else { return nil }
        return ResolvedWindow(element: target)
    }

    private static func superseded(_ started: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        return elapsed > 0.6 || [CGEventType.leftMouseDown, .rightMouseDown, .keyDown].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < elapsed
        }
    }

    private static func frontWindowID(pid: pid_t) -> CGWindowID? {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]]
        let first = rows?.first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
        return first?[kCGWindowNumber as String] as? CGWindowID
    }

    @MainActor
    private func closeWindow(entry: AppEntry, window: WindowEntry) {
        if let nsWin = window.nsWindow {
            nsWin.performClose(nil)
        } else if let axWin = window.axElement {
            var closeVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(axWin, kAXCloseButtonAttribute as CFString, &closeVal) == .success,
               let closeBtn = closeVal, CFGetTypeID(closeBtn) == AXUIElementGetTypeID() {
                AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString)
            }
        }
        if let pid = entry.runningApp?.processIdentifier {
            windowCacheByPID.removeValue(forKey: pid)
        }
        hideSubPanelImmediately()
        for delay in [0.2, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let panel = self.panel, panel.isVisible else { return }
                    self.rebuildContent(keepingFrameOrigin: true)
                    self.frameLock.lock()
                    self.visibleFrameCocoa = panel.frame
                    self.frameLock.unlock()
                }
            }
        }
    }

    @MainActor
    private static func selfNormalWindows() -> [NSWindow] {
        NSApp.windows.filter { win in
            !(win is NSPanel)
                && win.level == .normal
                && (win.isVisible || win.isMiniaturized)
                && win.frame.width >= 160
                && win.frame.height >= 100
        }
    }

    @MainActor
    private static func selfWindowEntries() -> [WindowEntry] {
        selfNormalWindows().map { win in
            let title = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let wid: CGWindowID? = win.windowNumber > 0 ? CGWindowID(win.windowNumber) : nil
            return WindowEntry(
                title: title.isEmpty ? "Tack" : title,
                axElement: nil,
                nsWindow: win,
                minimized: win.isMiniaturized,
                frame: win.frame,
                cgWindowID: wid,
                isOnscreen: win.isOnActiveSpace && !win.isMiniaturized && win.isVisible
            )
        }
    }

    @MainActor
    private func mergeExternalWindows(pid: pid_t, cgList: [CGWinInfo], allowNewOnscreenCG: Bool) -> [WindowEntry] {
        if let cached = windowCacheByPID[pid] {
            var byID: [CGWindowID: CGWinInfo] = [:]
            byID.reserveCapacity(cgList.count)
            for cg in cgList { byID[cg.id] = cg }

            var merged: [WindowEntry] = []
            var seenIDs = Set<CGWindowID>()
            merged.reserveCapacity(max(cached.count, cgList.count))
            for entry in cached {
                if let wid = entry.cgWindowID {
                    guard let live = byID[wid] else {
                        // Window was closed or no longer exists in WindowServer.
                        continue
                    }
                    seenIDs.insert(wid)
                    let stillOtherSpace = !live.isOnscreen && entry.isOnOtherSpace
                    merged.append(WindowEntry(
                        title: entry.title,
                        axElement: entry.axElement,
                        nsWindow: nil,
                        minimized: entry.minimized,
                        frame: live.frame,
                        cgWindowID: wid,
                        isOnscreen: live.isOnscreen,
                        isOnOtherSpace: stillOtherSpace,
                        spaceDisplayUUID: stillOtherSpace ? entry.spaceDisplayUUID : nil
                    ))
                } else {
                    merged.append(entry)
                }
            }
            if allowNewOnscreenCG {
                for (idx, cg) in cgList.enumerated() where cg.isOnscreen && !seenIDs.contains(cg.id) {
                    let title = cg.name.isEmpty ? "窗口 \(idx + 1)" : cg.name
                    merged.append(WindowEntry(
                        title: title,
                        axElement: nil,
                        nsWindow: nil,
                        minimized: false,
                        frame: cg.frame,
                        cgWindowID: cg.id,
                        isOnscreen: cg.isOnscreen
                    ))
                }
            }
            return merged
        }
        return Self.onscreenCGWindowEntries(from: cgList)
    }

    private static func onscreenCGWindowEntries(from cgList: [CGWinInfo]) -> [WindowEntry] {
        cgList.filter(\.isOnscreen).enumerated().map { idx, cg in
            let title = cg.name.isEmpty ? "窗口 \(idx + 1)" : cg.name
            return WindowEntry(
                title: title,
                axElement: nil,
                nsWindow: nil,
                minimized: false,
                frame: cg.frame,
                cgWindowID: cg.id,
                isOnscreen: true
            )
        }
    }

    static func fallbackOnscreenWindows(axSucceeded: Bool, axCount: Int, cgList: [CGWinInfo]) -> [CGWinInfo]? {
        if axSucceeded && axCount > 0 {
            return nil
        }
        let onscreen = cgList.filter(\.isOnscreen)
        if !onscreen.isEmpty {
            return onscreen
        }
        return axSucceeded ? [] : nil
    }

    static func inactiveSpaceDisplayIndices(
        offscreenWindows: [(id: CGWindowID, frame: CGRect)],
        inactiveSpaceDisplayUUID: [Int: String],
        screenUUIDs: [String?],
        screenFramesCocoa: [CGRect],
        primaryTop: CGFloat,
        spacesForWindow: (CGWindowID) -> [Int]
    ) -> Set<Int> {
        var indices = Set<Int>()
        for (id, frame) in offscreenWindows {
            for sid in spacesForWindow(id) {
                guard let dispUUID = inactiveSpaceDisplayUUID[sid] else { continue }
                if dispUUID != "Main",
                   let idx = screenUUIDs.firstIndex(where: { $0?.caseInsensitiveCompare(dispUUID) == .orderedSame }) {
                    indices.insert(idx)
                } else {
                    let cocoa = LayoutGeometry.flip(frame, primaryTop: primaryTop)
                    if cocoa.width > 0 && cocoa.height > 0,
                       let idx = LayoutGeometry.screenIndex(for: cocoa, in: screenFramesCocoa) {
                        indices.insert(idx)
                    }
                }
            }
        }
        return indices
    }

    static func shouldShowAppWithNoActiveWindows(targetScreenIndex: Int, inactiveSpaceDisplays: Set<Int>) -> Bool {
        if inactiveSpaceDisplays.isEmpty {
            return true
        }
        return inactiveSpaceDisplays.contains(targetScreenIndex)
    }

    @MainActor
    private func shouldShowWhenEmpty(cgList: [CGWinInfo], targetScreenIndex: Int) -> Bool {
        guard let snap = activeSpaceSnapshot else { return true }
        let offscreen = cgList.filter { !$0.isOnscreen }.map { ($0.id, $0.frame) }
        guard !offscreen.isEmpty else { return true }
        let indices = Self.inactiveSpaceDisplayIndices(
            offscreenWindows: offscreen,
            inactiveSpaceDisplayUUID: snap.inactiveSpaceDisplayUUID,
            screenUUIDs: snap.screenUUIDs,
            screenFramesCocoa: activeScreenFramesCocoa,
            primaryTop: activePrimaryTop,
            spacesForWindow: DisplaySpaceLookup.spaces(for:)
        )
        return Self.shouldShowAppWithNoActiveWindows(targetScreenIndex: targetScreenIndex, inactiveSpaceDisplays: indices)
    }

    struct ScreenFilterWindow: Equatable {
        let frame: CGRect
        let isCocoa: Bool
        let minimized: Bool
        let isOnscreen: Bool
        let isOnOtherSpace: Bool
        let overrideScreenIndex: Int?

        init(
            frame: CGRect,
            isCocoa: Bool,
            minimized: Bool,
            isOnscreen: Bool,
            isOnOtherSpace: Bool = false,
            overrideScreenIndex: Int? = nil
        ) {
            self.frame = frame
            self.isCocoa = isCocoa
            self.minimized = minimized
            self.isOnscreen = isOnscreen
            self.isOnOtherSpace = isOnOtherSpace
            self.overrideScreenIndex = overrideScreenIndex
        }
    }

    struct ScreenFilterResult: Equatable {
        let keptIndices: [Int]
        let totalCount: Int
        let showApp: Bool
    }

    static func windowBadgeText(visibleCount: Int, totalCount: Int) -> String? {
        if totalCount >= 2 && visibleCount < totalCount {
            return "\(visibleCount)/\(totalCount)"
        }
        if visibleCount >= 2 {
            return "\(visibleCount)"
        }
        return nil
    }

    static func filterWindows(
        _ windows: [ScreenFilterWindow],
        appIsHidden: Bool,
        targetScreenIndex: Int,
        screenFramesCocoa: [CGRect],
        primaryTop: CGFloat
    ) -> ScreenFilterResult {
        if windows.isEmpty {
            return ScreenFilterResult(keptIndices: [], totalCount: 0, showApp: true)
        }
        var kept: [Int] = []
        var eligibleCount = 0
        kept.reserveCapacity(windows.count)
        for (i, w) in windows.enumerated() {
            guard w.isOnscreen || w.minimized || appIsHidden || w.isOnOtherSpace else { continue }
            eligibleCount += 1
            if let overrideIdx = w.overrideScreenIndex {
                if overrideIdx == targetScreenIndex {
                    kept.append(i)
                }
                continue
            }
            let cocoa = w.isCocoa ? w.frame : LayoutGeometry.flip(w.frame, primaryTop: primaryTop)
            if cocoa.width > 0 && cocoa.height > 0,
               let idx = LayoutGeometry.screenIndex(for: cocoa, in: screenFramesCocoa) {
                if idx == targetScreenIndex {
                    kept.append(i)
                }
            } else {
                // Unknown display fallback: keep visible on all displays.
                kept.append(i)
            }
        }
        return ScreenFilterResult(keptIndices: kept, totalCount: eligibleCount, showApp: !kept.isEmpty)
    }

    private static func filterWindowEntries(
        _ windows: [WindowEntry],
        appIsHidden: Bool,
        targetScreenIndex: Int,
        screenFramesCocoa: [CGRect],
        primaryTop: CGFloat,
        screenUUIDs: [String?] = []
    ) -> (kept: [WindowEntry], totalCount: Int, showApp: Bool) {
        let mapped = windows.map { w -> ScreenFilterWindow in
            var overrideIdx: Int?
            if let uuid = w.spaceDisplayUUID, uuid != "Main" {
                overrideIdx = screenUUIDs.firstIndex(where: { $0?.caseInsensitiveCompare(uuid) == .orderedSame })
            }
            return ScreenFilterWindow(
                frame: w.frame,
                isCocoa: w.nsWindow != nil,
                minimized: w.minimized,
                isOnscreen: w.isOnscreen,
                isOnOtherSpace: w.isOnOtherSpace,
                overrideScreenIndex: overrideIdx
            )
        }
        let res = filterWindows(
            mapped,
            appIsHidden: appIsHidden,
            targetScreenIndex: targetScreenIndex,
            screenFramesCocoa: screenFramesCocoa,
            primaryTop: primaryTop
        )
        return (res.keptIndices.map { windows[$0] }, res.totalCount, res.showApp)
    }

    @MainActor
    private func collectFastEntries(allowNewOnscreenCG: Bool) -> ([AppEntry], [(bundleID: String, pid: pid_t, cgList: [CGWinInfo])]) {
        let selfID = Bundle.main.bundleIdentifier
        var runningByBundle: [String: NSRunningApplication] = [:]
        var activePIDs = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            activePIDs.insert(app.processIdentifier)
            guard let bid = app.bundleIdentifier, !bid.isEmpty, bid != selfID else { continue }
            if runningByBundle[bid] == nil {
                runningByBundle[bid] = app
            }
        }
        windowCacheByPID = windowCacheByPID.filter { activePIDs.contains($0.key) }

        let selfWins = Self.selfWindowEntries()
        if let selfID, !selfID.isEmpty, !selfWins.isEmpty {
            runningByBundle[selfID] = NSRunningApplication.current
        }

        let cgWindowsByPID = Self.collectCGWindowsByPID()
        var result: [AppEntry] = []
        var externalTargets: [(bundleID: String, pid: pid_t, cgList: [CGWinInfo])] = []
        var pinnedSet = Set<String>()

        for (idx, p) in pinnedApps.enumerated() {
            guard !p.bundleID.isEmpty, pinnedSet.insert(p.bundleID).inserted else { continue }
            let isSelf = (p.bundleID == selfID)
            let runApp = isSelf ? NSRunningApplication.current : runningByBundle[p.bundleID]
            let name = runApp?.localizedName ?? (p.name.isEmpty ? p.bundleID : p.name)
            let icon = iconForApp(bundleID: p.bundleID, runningApp: runApp)
            let windows: [WindowEntry]
            if isSelf {
                windows = selfWins
            } else if let runApp {
                let pid = runApp.processIdentifier
                let cgList = cgWindowsByPID[pid] ?? []
                windows = mergeExternalWindows(pid: pid, cgList: cgList, allowNewOnscreenCG: allowNewOnscreenCG)
                externalTargets.append((bundleID: p.bundleID, pid: pid, cgList: cgList))
            } else {
                windows = []
            }
            result.append(AppEntry(
                bundleID: p.bundleID,
                name: name,
                icon: icon,
                isPinned: true,
                isRunning: isSelf || runApp != nil,
                runningApp: runApp,
                windows: windows,
                totalWindowCount: windows.count,
                shortcutIndex: idx < 9 ? idx + 1 : nil
            ))
        }

        var orderRank: [String: Int] = [:]
        for (idx, bid) in runningAppOrder.enumerated() where orderRank[bid] == nil {
            orderRank[bid] = idx
        }
        let others = runningByBundle
            .filter { !pinnedSet.contains($0.key) }
            .sorted { lhs, rhs in
                let lr = orderRank[lhs.key]
                let rr = orderRank[rhs.key]
                if let lr, let rr {
                    return lr < rr
                }
                if lr != nil { return true }
                if rr != nil { return false }
                let ln = lhs.value.localizedName ?? lhs.key
                let rn = rhs.value.localizedName ?? rhs.key
                let cmp = ln.localizedCaseInsensitiveCompare(rn)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.key < rhs.key
            }

        let assignNumbersToOthers = result.isEmpty
        var shortcutIdx = 0
        for (bid, runApp) in others {
            let name = runApp.localizedName ?? bid
            let icon = iconForApp(bundleID: bid, runningApp: runApp)
            let windows: [WindowEntry]
            let cgList: [CGWinInfo]
            if bid == selfID {
                windows = selfWins
                cgList = []
            } else {
                let pid = runApp.processIdentifier
                cgList = cgWindowsByPID[pid] ?? []
                windows = mergeExternalWindows(pid: pid, cgList: cgList, allowNewOnscreenCG: allowNewOnscreenCG)
                externalTargets.append((bundleID: bid, pid: pid, cgList: cgList))
            }
            let filteredWindows: [WindowEntry]
            let totalCount: Int
            if isScreenFilterActive, let targetIdx = activeTargetScreenIndex {
                let res = Self.filterWindowEntries(
                    windows,
                    appIsHidden: runApp.isHidden,
                    targetScreenIndex: targetIdx,
                    screenFramesCocoa: activeScreenFramesCocoa,
                    primaryTop: activePrimaryTop,
                    screenUUIDs: activeSpaceSnapshot?.screenUUIDs ?? []
                )
                if !res.showApp { continue }
                if res.totalCount == 0 && !shouldShowWhenEmpty(cgList: cgList, targetScreenIndex: targetIdx) {
                    continue
                }
                filteredWindows = res.kept
                totalCount = res.totalCount
            } else {
                filteredWindows = windows
                totalCount = windows.count
            }
            let assignedShortcut = (assignNumbersToOthers && shortcutIdx < 9) ? shortcutIdx + 1 : nil
            shortcutIdx += 1
            result.append(AppEntry(
                bundleID: bid,
                name: name,
                icon: icon,
                isPinned: false,
                isRunning: true,
                runningApp: runApp,
                windows: filteredWindows,
                totalWindowCount: totalCount,
                shortcutIndex: assignedShortcut
            ))
        }

        return (result, externalTargets)
    }

    @MainActor
    private func refreshWindowsAsync(targets: [(bundleID: String, pid: pid_t, cgList: [CGWinInfo])], expectedGen: UInt64) {
        guard !targets.isEmpty else { return }
        let primaryW = NSScreen.screens.first?.frame.width ?? 1440
        let spaceSnapshot = activeSpaceSnapshot
        var cachedTitlesByPID: [pid_t: [CGWindowID: String]] = [:]
        for t in targets {
            if let cached = windowCacheByPID[t.pid] {
                var titleMap: [CGWindowID: String] = [:]
                for w in cached {
                    if let wid = w.cgWindowID, !w.title.isEmpty {
                        titleMap[wid] = w.title
                    }
                }
                if !titleMap.isEmpty {
                    cachedTitlesByPID[t.pid] = titleMap
                }
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            var needsRelayout = false
            await withTaskGroup(of: (String, pid_t, SendableWindowBox?, [CGWinInfo]).self) { group in
                for t in targets {
                    let cachedTitles = cachedTitlesByPID[t.pid] ?? [:]
                    group.addTask {
                        let wins = Self.axWindows(
                            for: t.pid,
                            cgList: t.cgList,
                            primaryWidth: primaryW,
                            spaceSnapshot: spaceSnapshot,
                            cachedTitles: cachedTitles
                        )
                        return (t.bundleID, t.pid, wins.map { SendableWindowBox(windows: $0) }, t.cgList)
                    }
                }
                for await (bid, pid, box, cgList) in group {
                    let relayoutThis = await MainActor.run { [weak self] () -> Bool in
                        guard let self, self.axRefreshGen == expectedGen, self.panel?.isVisible == true else { return false }
                        guard let box else { return false }
                        self.windowCacheByPID[pid] = box.windows
                        let existingIdx = self.currentEntries.firstIndex(where: { $0.bundleID == bid })
                        let isPinnedInGrid = !self.isCompactMRUMode && (existingIdx.map { self.currentEntries[$0].isPinned } ?? false)
                        if self.isScreenFilterActive && !isPinnedInGrid, let targetIdx = self.activeTargetScreenIndex {
                            let appIsHidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
                            let res = Self.filterWindowEntries(
                                box.windows,
                                appIsHidden: appIsHidden,
                                targetScreenIndex: targetIdx,
                                screenFramesCocoa: self.activeScreenFramesCocoa,
                                primaryTop: self.activePrimaryTop,
                                screenUUIDs: self.activeSpaceSnapshot?.screenUUIDs ?? []
                            )
                            let effectiveShow = res.showApp && (res.totalCount > 0 || self.shouldShowWhenEmpty(cgList: cgList, targetScreenIndex: targetIdx))
                            let wasVisible = (existingIdx != nil)
                            if wasVisible != effectiveShow {
                                return true
                            }
                            if let idx = existingIdx {
                                let old = self.currentEntries[idx]
                                let updated = AppEntry(
                                    bundleID: old.bundleID,
                                    name: old.name,
                                    icon: old.icon,
                                    isPinned: old.isPinned,
                                    isRunning: old.isRunning,
                                    runningApp: old.runningApp,
                                    windows: res.kept,
                                    totalWindowCount: res.totalCount,
                                    shortcutIndex: old.shortcutIndex
                                )
                                self.currentEntries[idx] = updated
                                self.badgeViewsByBundle[bid]?.updateEntry(updated)
                                if self.isCompactMRUMode,
                                   let sel = self.selectedCardView,
                                   sel.bundleID == bid,
                                   updated.shouldShowWindowPreview,
                                   self.subPanel?.isVisible != true {
                                    self.showSubPanel(for: updated, anchorCard: sel)
                                }
                            }
                            return false
                        }
                        if let idx = existingIdx {
                            let old = self.currentEntries[idx]
                            let updated = AppEntry(
                                bundleID: old.bundleID,
                                name: old.name,
                                icon: old.icon,
                                isPinned: old.isPinned,
                                isRunning: old.isRunning,
                                runningApp: old.runningApp,
                                windows: box.windows,
                                totalWindowCount: box.windows.count,
                                shortcutIndex: old.shortcutIndex
                            )
                            self.currentEntries[idx] = updated
                            self.badgeViewsByBundle[bid]?.updateEntry(updated)
                            if self.isCompactMRUMode,
                               let sel = self.selectedCardView,
                               sel.bundleID == bid,
                               updated.shouldShowWindowPreview,
                               self.subPanel?.isVisible != true {
                                self.showSubPanel(for: updated, anchorCard: sel)
                            }
                        }
                        return false
                    }
                    if relayoutThis {
                        needsRelayout = true
                    }
                }
            }
            if needsRelayout {
                await MainActor.run { [weak self] in
                    guard let self, self.axRefreshGen == expectedGen, self.panel?.isVisible == true else { return }
                    if self.isCompactMRUMode {
                        self.rebuildCompactMRUContent(refreshAX: false)
                    } else {
                        self.rebuildContent(keepingFrameOrigin: true, refreshAX: false)
                    }
                }
            }
        }
    }

    final class BundleIDURLCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: String] = [:]
        private let resolver: (URL) -> String?

        init(resolver: @escaping (URL) -> String? = { Bundle(url: $0)?.bundleIdentifier }) {
            self.resolver = resolver
        }

        func bundleID(for url: URL) -> String? {
            let normalizedURL = url.standardizedFileURL
            let key = normalizedURL.path
            lock.lock()
            if let cached = cache[key] {
                lock.unlock()
                return cached.isEmpty ? nil : cached
            }
            lock.unlock()

            let resolved = resolver(normalizedURL) ?? ""
            lock.lock()
            cache[key] = resolved
            lock.unlock()
            return resolved.isEmpty ? nil : resolved
        }
    }

    private static let dockBundleIDCache = BundleIDURLCache()

    static func diffDockBadges(old: [String: String], new: [String: String]) -> [String: String?] {
        var updates: [String: String?] = [:]
        for (bid, newVal) in new where old[bid] != newVal {
            updates[bid] = newVal
        }
        for bid in old.keys where new[bid] == nil {
            updates.updateValue(nil, forKey: bid)
        }
        return updates
    }

    static func shouldHandleAppTermination(
        activationPolicy: NSApplication.ActivationPolicy,
        bundleID: String?,
        selfBundleID: String?,
        hasCachedWindows: Bool,
        mruBundleIDs: [String],
        currentEntryBundleIDs: Set<String>
    ) -> Bool {
        if let bundleID, !bundleID.isEmpty, bundleID == selfBundleID {
            return false
        }
        if activationPolicy == .regular || hasCachedWindows {
            return true
        }
        if let bundleID, !bundleID.isEmpty {
            return mruBundleIDs.contains(bundleID) || currentEntryBundleIDs.contains(bundleID)
        }
        return false
    }

    static func resolvedSelectionIndex(
        previousBundleID: String?,
        previousIndex: Int?,
        newBundleIDs: [String],
        fallbackToFirst: Bool
    ) -> Int? {
        guard !newBundleIDs.isEmpty else { return nil }
        if let prev = previousBundleID, let idx = newBundleIDs.firstIndex(of: prev) {
            return idx
        }
        guard fallbackToFirst else { return nil }
        return min(previousIndex ?? 0, newBundleIDs.count - 1)
    }

    @MainActor
    private func applyDockBadges(_ newBadges: [String: String]) {
        let updates = Self.diffDockBadges(old: badgeCacheByBundle, new: newBadges)
        badgeCacheByBundle = newBadges
        for (bid, badge) in updates {
            badgeViewsByBundle[bid]?.setUnreadBadge(badge)
        }
    }

    @MainActor
    private func startBadgePolling() {
        badgePollTask?.cancel()
        badgePollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.panel?.isVisible == true else {
                    break
                }
                guard let dockPID = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" })?.processIdentifier else {
                    continue
                }
                let badges = await Task.detached(priority: .utility) {
                    Self.collectDockBadges(dockPID: dockPID)
                }.value
                guard !Task.isCancelled,
                      self.panel?.isVisible == true,
                      let badges else {
                    continue
                }
                self.applyDockBadges(badges)
            }
        }
    }

    @MainActor
    private func refreshDockBadgesAsync(expectedGen: UInt64) {
        guard let dockPID = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" })?.processIdentifier else {
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let badges = Self.collectDockBadges(dockPID: dockPID)
            await MainActor.run { [weak self] in
                guard let self, self.axRefreshGen == expectedGen, self.panel?.isVisible == true, let badges else { return }
                self.applyDockBadges(badges)
            }
        }
    }

    private static func collectDockBadges(dockPID: pid_t) -> [String: String]? {
        let dockEl = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(dockEl, 0.5)
        var childrenVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(dockEl, kAXChildrenAttribute as CFString, &childrenVal) == .success,
              let children = childrenVal as? [AXUIElement] else {
            return nil
        }
        var result: [String: String] = [:]
        var readAnyList = false
        for child in children {
            var roleVal: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleVal) == .success,
                  (roleVal as? String) == (kAXListRole as String) else {
                continue
            }
            var itemsVal: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &itemsVal) == .success,
                  let items = itemsVal as? [AXUIElement] else {
                continue
            }
            readAnyList = true
            for item in items {
                var statusVal: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &statusVal) == .success,
                      let rawLabel = statusVal as? String else {
                    continue
                }
                let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty else { continue }
                var urlVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXURLAttribute as CFString, &urlVal) == .success,
                   let appURL = urlVal as? URL,
                   let bundleID = dockBundleIDCache.bundleID(for: appURL) {
                    result[bundleID] = label
                }
            }
        }
        return readAnyList ? result : nil
    }

    struct CGWinInfo: Sendable, Equatable {
        let id: CGWindowID
        let frame: CGRect
        let name: String
        let isOnscreen: Bool
        let alpha: Double

        init(id: CGWindowID, frame: CGRect, name: String, isOnscreen: Bool = true, alpha: Double = 1.0) {
            self.id = id
            self.frame = frame
            self.name = name
            self.isOnscreen = isOnscreen
            self.alpha = alpha
        }
    }

    struct OtherSpaceCGWindow: Equatable {
        let cg: CGWinInfo
        let displayUUID: String?
        let isFullscreen: Bool
    }

    static func otherSpaceCGWindows(
        from cgList: [CGWinInfo],
        excluding usedIDs: Set<CGWindowID>,
        inactiveSpaceDisplayUUID: [Int: String],
        fullscreenSpaceIDs: Set<Int> = [],
        spacesForWindow: (CGWindowID) -> [Int]
    ) -> [OtherSpaceCGWindow] {
        guard !inactiveSpaceDisplayUUID.isEmpty else { return [] }
        var out: [OtherSpaceCGWindow] = []
        for cg in cgList {
            if usedIDs.contains(cg.id) || cg.isOnscreen || cg.alpha <= 0.01 { continue }
            let spaces = spacesForWindow(cg.id)
            guard let sid = spaces.first(where: { inactiveSpaceDisplayUUID[$0] != nil }) else { continue }
            out.append(OtherSpaceCGWindow(
                cg: cg,
                displayUUID: inactiveSpaceDisplayUUID[sid],
                isFullscreen: fullscreenSpaceIDs.contains(sid)
            ))
        }
        return out
    }

    static func otherSpaceWindowTitle(
        cgName: String,
        cachedTitle: String?,
        isFullscreen: Bool,
        index: Int
    ) -> String {
        let trimmedCG = cgName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCG.isEmpty { return trimmedCG }
        if let cached = cachedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !cached.isEmpty {
            return cached
        }
        return isFullscreen ? "全屏窗口 \(index)" : "窗口 \(index)"
    }

    static func previewMatch(id: CGWindowID?, frame: CGRect, candidates: [CGWinInfo]) -> CGWinInfo? {
        if let id { return candidates.first { $0.id == id } }
        // Without a window number overlapping frames are ambiguous.
        let matches = candidates.filter {
            abs($0.frame.minX - frame.minX) + abs($0.frame.minY - frame.minY)
                + abs($0.frame.width - frame.width) + abs($0.frame.height - frame.height) < 8
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func collectCGWindowsByPID() -> [pid_t: [CGWinInfo]] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var map: [pid_t: [CGWinInfo]] = [:]
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            guard let num = w[kCGWindowNumber as String] as? UInt32 else { continue }
            guard let bDict = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bDict as CFDictionary) else { continue }
            if rect.width < 160 || rect.height < 100 { continue }
            let name = (w[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isOnscreen = (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            if isOnscreen && alpha <= 0.01 { continue }
            map[pid, default: []].append(CGWinInfo(id: CGWindowID(num), frame: rect, name: name, isOnscreen: isOnscreen, alpha: alpha))
        }
        return map
    }

    @MainActor
    private func iconForApp(bundleID: String, runningApp: NSRunningApplication?) -> NSImage {
        if let cached = iconCache[bundleID] {
            return cached
        }
        let resolved: NSImage
        if bundleID == Bundle.main.bundleIdentifier, let appIcon = NSApp.applicationIconImage {
            resolved = appIcon
        } else if let icon = runningApp?.icon {
            resolved = icon
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            resolved = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            resolved = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        if iconCache.count >= 64 {
            let active = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            iconCache = iconCache.filter { active.contains($0.key) }
            if iconCache.count >= 64 {
                iconCache.removeAll(keepingCapacity: true)
            }
        }
        iconCache[bundleID] = resolved
        return resolved
    }

    private static func axWindows(
        for pid: pid_t,
        cgList: [CGWinInfo],
        primaryWidth: CGFloat,
        spaceSnapshot: DisplaySpaceLookup.Snapshot? = nil,
        cachedTitles: [CGWindowID: String] = [:]
    ) -> [WindowEntry]? {
        func buildOtherSpaceEntries(excluding usedIDs: Set<CGWindowID>) -> [WindowEntry] {
            guard let snap = spaceSnapshot, !snap.inactiveSpaceDisplayUUID.isEmpty else { return [] }
            let items = otherSpaceCGWindows(
                from: cgList,
                excluding: usedIDs,
                inactiveSpaceDisplayUUID: snap.inactiveSpaceDisplayUUID,
                fullscreenSpaceIDs: snap.fullscreenSpaceIDs,
                spacesForWindow: DisplaySpaceLookup.spaces(for:)
            )
            return items.enumerated().map { idx, item in
                let title = otherSpaceWindowTitle(
                    cgName: item.cg.name,
                    cachedTitle: cachedTitles[item.cg.id],
                    isFullscreen: item.isFullscreen,
                    index: idx + 1
                )
                return WindowEntry(
                    title: title,
                    axElement: nil,
                    nsWindow: nil,
                    minimized: false,
                    frame: item.cg.frame,
                    cgWindowID: item.cg.id,
                    isOnscreen: false,
                    isOnOtherSpace: true,
                    spaceDisplayUUID: item.displayUUID
                )
            }
        }

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else {
            let onscreen = onscreenCGWindowEntries(from: cgList)
            let onscreenIDs = Set(onscreen.compactMap(\.cgWindowID))
            let combined = onscreen + buildOtherSpaceEntries(excluding: onscreenIDs)
            return combined.isEmpty ? nil : combined
        }

        var usedCGIDs = Set<CGWindowID>()
        var out: [WindowEntry] = []
        var untitledIdx = 0
        let primaryW = primaryWidth

        for win in list {
            AXUIElementSetMessagingTimeout(win, 0.1)
            var roleVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleVal) == .success,
               let role = roleVal as? String, role != (kAXWindowRole as String) {
                continue
            }
            var subroleVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleVal) == .success,
               let subrole = subroleVal as? String,
               subrole != (kAXStandardWindowSubrole as String) && subrole != (kAXDialogSubrole as String) {
                continue
            }

            var minVal: CFTypeRef?
            var minimized = false
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minVal) == .success,
               let b = minVal as? Bool {
                minimized = b
            }

            var pos = CGPoint.zero
            var sz = CGSize.zero
            var posVal: CFTypeRef?
            var sizeVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posVal) == .success,
               let pAX = posVal {
                AXValueGetValue(pAX as! AXValue, .cgPoint, &pos)
            }
            if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeVal) == .success,
               let sAX = sizeVal {
                AXValueGetValue(sAX as! AXValue, .cgSize, &sz)
            }
            var frame = CGRect(origin: pos, size: sz)
            let number = AXWindowNumber.read(win)
            if (sz.width < 160 || sz.height < 100),
               let number,
               let cgByNumber = cgList.first(where: { $0.id == number }) {
                frame = cgByNumber.frame
            }
            if !minimized && (frame.width < 160 || frame.height < 100) {
                continue
            }

            if let number {
                usedCGIDs.insert(number)
            }
            let matchedCG = previewMatch(id: number, frame: frame, candidates: cgList)
            if let matchedCG, !usedCGIDs.insert(matchedCG.id).inserted && number != matchedCG.id { continue }

            var titleVal: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleVal)
            var title = (titleVal as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if title.isEmpty, let cgName = matchedCG?.name, !cgName.isEmpty {
                title = cgName
            }
            if title.isEmpty {
                var docVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docVal) == .success,
                   let docStr = docVal as? String, !docStr.isEmpty {
                    title = URL(fileURLWithPath: docStr).lastPathComponent
                }
            }
            // Child labels and accessibility descriptions may be hidden error states.
            if title.isEmpty {
                if !minimized && matchedCG == nil {
                    var closeVal: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXCloseButtonAttribute as CFString, &closeVal) != .success || closeVal == nil {
                        continue
                    }
                }
                untitledIdx += 1
                let midX = frame.midX
                let posLabel: String
                if midX < primaryW * 0.38 {
                    posLabel = "左侧"
                } else if midX > primaryW * 0.62 {
                    posLabel = "右侧"
                } else {
                    posLabel = "居中"
                }
                if sz.width > 0 && sz.height > 0 {
                    title = "窗口 \(untitledIdx) · \(posLabel) \(Int(sz.width))×\(Int(sz.height))"
                } else {
                    title = "窗口 \(untitledIdx)"
                }
            }

            out.append(WindowEntry(
                title: title,
                axElement: win,
                nsWindow: nil,
                minimized: minimized,
                frame: frame,
                cgWindowID: number ?? matchedCG?.id,
                isOnscreen: matchedCG?.isOnscreen ?? !minimized
            ))
        }
        let otherSpaceEntries = buildOtherSpaceEntries(excluding: usedCGIDs)
        if !otherSpaceEntries.isEmpty {
            out.append(contentsOf: otherSpaceEntries)
        }
        if out.isEmpty {
            let fallback = onscreenCGWindowEntries(from: cgList)
            if !fallback.isEmpty {
                return fallback
            }
        }
        return out
    }

    @MainActor
    private func installMonitors() {
        removeMonitors()
        frameLock.withLock { compactKeys = isCompactMRUMode }
        // Fallback for the settings preview when the shared tap is stopped.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            let mods = ev.modifierFlags.intersection([.command, .control, .option, .shift])
            if (mods.isEmpty || (ev.keyCode == 48 && mods == .shift)),
               self?.handleKeyEvent(ev.keyCode, backward: mods.contains(.shift)) == true {
                return nil
            }
            return ev
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let loc = NSEvent.mouseLocation
                let inMain = NSPointInRect(loc, panel.frame)
                let inSub = (self.subPanel?.isVisible == true) && NSPointInRect(loc, self.subPanel!.frame)
                if !inMain && !inSub {
                    self.hide()
                }
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] ev in
            guard let self, let panel = self.panel, panel.isVisible else { return ev }
            let loc = NSEvent.mouseLocation
            let inMain = NSPointInRect(loc, panel.frame)
            let inSub = (self.subPanel?.isVisible == true) && NSPointInRect(loc, self.subPanel!.frame)
            if !inMain && !inSub {
                self.hide()
            }
            return ev
        }
    }

    @MainActor
    private func removeMonitors() {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
    }

    @MainActor
    @discardableResult
    private func stepSelection(backward: Bool) -> Bool {
        guard !orderedCardViews.isEmpty else { return false }
        let cur = selectedCardView.flatMap { sel in orderedCardViews.firstIndex(where: { $0 === sel }) }
        let next: Int
        if let cur {
            next = (cur + (backward ? -1 : 1) + orderedCardViews.count) % orderedCardViews.count
        } else {
            next = backward ? orderedCardViews.count - 1 : 0
        }
        selectCardByKeyboard(at: next)
        return true
    }

    @MainActor
    private func handleKeyEvent(_ code: CGKeyCode, backward: Bool) -> Bool {
        guard let panel, panel.isVisible else { return false }
        switch code {
        case 53: // Esc
            hide()
            return true
        case 36, 76: // Return / Keypad Enter
            if let entry = selectedCardView?.entry ?? currentEntries.first {
                activateApp(entry)
                return true
            }
            return false
        case 48: // Tab
            return stepSelection(backward: backward)
        case 123, 124, 125, 126: // Left, Right, Down, Up
            if isCompactMRUMode {
                switch code {
                case 123: // Left
                    return stepSelection(backward: true)
                case 124: // Right
                    return stepSelection(backward: false)
                default:
                    return true
                }
            }
            guard !orderedCardViews.isEmpty else { return false }
            let cur = selectedCardView.flatMap { sel in orderedCardViews.firstIndex(where: { $0 === sel }) }
            let next: Int
            if let cur {
                switch code {
                case 123: // Left
                    next = max(0, cur - 1)
                case 124: // Right
                    next = min(orderedCardViews.count - 1, cur + 1)
                case 125: // Down
                    next = min(orderedCardViews.count - 1, cur + activeGridColumns)
                default: // 126 Up
                    next = max(0, cur - activeGridColumns)
                }
            } else {
                next = 0
            }
            selectCardByKeyboard(at: next)
            return true
        default:
            break
        }
        if !isCompactMRUMode,
           let num = SwitcherKeys.digit(code) {
            if let entry = currentEntries.first(where: { $0.shortcutIndex == num }) {
                activateApp(entry)
                return true
            }
        }
        return false
    }

    @MainActor
    private func selectCardByKeyboard(at index: Int) {
        guard index >= 0 && index < orderedCardViews.count else { return }
        let card = orderedCardViews[index]
        keyboardSubPanelWork?.cancel()
        keyboardSubPanelWork = nil
        subPanelHideWork?.cancel()
        subPanelHideWork = nil
        selectedCardView?.setHovered(false)
        card.setHovered(true)
        selectedCardView = card
        card.scrollToVisible(card.bounds)
        hideSubPanelImmediately()
        if isCompactMRUMode && card.entry.shouldShowWindowPreview {
            let work = DispatchWorkItem { [weak self, weak card] in
                guard let self, let card,
                      self.panel?.isVisible == true,
                      self.isCompactMRUMode,
                      self.selectedCardView === card else { return }
                let liveEntry = card.entry
                if liveEntry.shouldShowWindowPreview {
                    self.showSubPanel(for: liveEntry, anchorCard: card)
                }
            }
            keyboardSubPanelWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class SubPanelContainerView: NSView {
        private let onHoverChange: (Bool) -> Void
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, onHoverChange: @escaping (Bool) -> Void) {
            self.onHoverChange = onHoverChange
            super.init(frame: frame)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { onHoverChange(true) }
        override func mouseExited(with event: NSEvent) { onHoverChange(false) }
    }

    private final class CompactMRUTileView: NSView, SwitcherItemView {
        private(set) var entry: AppEntry
        var bundleID: String { entry.bundleID }
        private let onHover: (CompactMRUTileView) -> Void
        private let onHoverExit: (CompactMRUTileView) -> Void
        private let onActivate: (CompactMRUTileView) -> Void
        private var trackingArea: NSTrackingArea?
        private weak var nameLabel: NSTextField?
        private var unreadBadgeView: NSView?
        private var countBadgeView: NSTextField?

        init(
            frame: NSRect,
            entry: AppEntry,
            onHover: @escaping (CompactMRUTileView) -> Void,
            onHoverExit: @escaping (CompactMRUTileView) -> Void,
            onActivate: @escaping (CompactMRUTileView) -> Void
        ) {
            self.entry = entry
            self.onHover = onHover
            self.onHoverExit = onHoverExit
            self.onActivate = onActivate
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 12
            layer?.borderWidth = 1.0

            let iconSize: CGFloat = 48
            let iconX = (frame.width - iconSize) * 0.5
            let iconY = frame.height - 10 - iconSize
            let iconView = NSImageView(frame: NSRect(x: iconX, y: iconY, width: iconSize, height: iconSize))
            iconView.image = entry.icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            addSubview(iconView)

            let countBadge = NSTextField(labelWithString: "")
            countBadge.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            countBadge.textColor = .white
            countBadge.alignment = .center
            countBadge.wantsLayer = true
            countBadge.layer?.cornerRadius = 7
            countBadge.layer?.backgroundColor = SwitcherTheme.countBadgeBg
            countBadge.frame = NSRect(x: 6, y: frame.height - 20, width: 18, height: 14)
            addSubview(countBadge)
            self.countBadgeView = countBadge

            let unreadBadge = NSView(frame: NSRect(x: iconX + iconSize - 12, y: iconY + iconSize - 14, width: 16, height: 16))
            unreadBadge.wantsLayer = true
            unreadBadge.layer?.backgroundColor = NSColor.systemRed.cgColor
            unreadBadge.layer?.cornerRadius = 8
            unreadBadge.layer?.borderWidth = 1
            unreadBadge.layer?.borderColor = SwitcherTheme.unreadRingBorder
            unreadBadge.isHidden = true
            let unreadLabel = NSTextField(labelWithString: "")
            unreadLabel.tag = 901
            unreadLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            unreadLabel.textColor = .white
            unreadLabel.alignment = .center
            unreadLabel.frame = NSRect(x: 0, y: 1.5, width: 16, height: 13)
            unreadBadge.addSubview(unreadLabel)
            addSubview(unreadBadge)
            self.unreadBadgeView = unreadBadge

            let nameLabel = NSTextField(labelWithString: entry.name)
            nameLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            nameLabel.textColor = .labelColor
            nameLabel.alignment = .center
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.frame = NSRect(x: 5, y: 8, width: frame.width - 10, height: 16)
            addSubview(nameLabel)
            self.nameLabel = nameLabel

            refreshCountBadge()
            setHovered(false)
        }

        required init?(coder: NSCoder) { nil }

        private func refreshCountBadge() {
            guard let countBadgeView else { return }
            if let text = entry.windowBadgeText {
                countBadgeView.stringValue = text
                let w = max(18, ceil(countBadgeView.intrinsicContentSize.width) + 8)
                countBadgeView.frame = NSRect(x: 6, y: bounds.height - 20, width: w, height: 14)
                countBadgeView.isHidden = false
            } else {
                countBadgeView.isHidden = true
            }
        }

        func updateEntry(_ newEntry: AppEntry) {
            self.entry = newEntry
            refreshCountBadge()
        }

        func setHovered(_ hovered: Bool) {
            layer?.backgroundColor = SwitcherTheme.cardFill(running: true, selected: hovered, dragged: false)
            layer?.borderColor = SwitcherTheme.cardBorder(pinned: false, selected: hovered, dragged: false)
            nameLabel?.font = NSFont.systemFont(ofSize: 11.5, weight: hovered ? .semibold : .medium)
        }

        func setUnreadBadge(_ text: String?) {
            guard let badge = unreadBadgeView else { return }
            let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if clean.isEmpty {
                badge.isHidden = true
                return
            }
            let display = clean.count > 4 ? "99+" : clean
            if let lbl = badge.viewWithTag(901) as? NSTextField {
                lbl.stringValue = display
                let w = max(16, ceil(lbl.intrinsicContentSize.width) + 7)
                let iconSize: CGFloat = 48
                let iconX = (bounds.width - iconSize) * 0.5
                let iconY = bounds.height - 10 - iconSize
                badge.frame = NSRect(x: iconX + iconSize - w * 0.65, y: iconY + iconSize - 14, width: w, height: 16)
                lbl.frame = NSRect(x: 0, y: 1.5, width: w, height: 13)
            }
            badge.isHidden = false
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover(self)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverExit(self)
        }

        override func mouseUp(with event: NSEvent) {
            if event.buttonNumber == 0 {
                let loc = convert(event.locationInWindow, from: nil)
                if bounds.contains(loc) {
                    onActivate(self)
                }
            }
        }
    }

    private final class SwitcherCardView: NSView, SwitcherItemView {
        private(set) var entry: AppEntry
        private let onHover: (SwitcherCardView) -> Void
        private let onHoverExit: (SwitcherCardView) -> Void
        private let onActivate: (SwitcherCardView) -> Void
        private let onPinAction: (String) -> Void
        private let onHideApp: () -> Void
        private let onQuitApp: () -> Void
        private let onDragBegin: ((SwitcherCardView) -> Void)?
        private let onDragMove: ((SwitcherCardView) -> Void)?
        private let onDragEnd: ((SwitcherCardView) -> Void)?

        var bundleID: String { entry.bundleID }

        private var trackingArea: NSTrackingArea?
        private weak var subLabel: NSTextField?
        private weak var staticBadge: NSView?
        private weak var hoverControls: NSView?
        private var unreadBadgeView: NSView?
        private var isCardHovered = false
        private var dragStartPointInSuper: NSPoint?
        private var dragStartOrigin: NSPoint = .zero
        private var isDragging = false

        init(
            frame: NSRect,
            entry: AppEntry,
            onHover: @escaping (SwitcherCardView) -> Void,
            onHoverExit: @escaping (SwitcherCardView) -> Void,
            onActivate: @escaping (SwitcherCardView) -> Void,
            onPinAction: @escaping (String) -> Void,
            onHideApp: @escaping () -> Void,
            onQuitApp: @escaping () -> Void,
            onDragBegin: ((SwitcherCardView) -> Void)? = nil,
            onDragMove: ((SwitcherCardView) -> Void)? = nil,
            onDragEnd: ((SwitcherCardView) -> Void)? = nil
        ) {
            self.entry = entry
            self.onHover = onHover
            self.onHoverExit = onHoverExit
            self.onActivate = onActivate
            self.onPinAction = onPinAction
            self.onHideApp = onHideApp
            self.onQuitApp = onQuitApp
            self.onDragBegin = onDragBegin
            self.onDragMove = onDragMove
            self.onDragEnd = onDragEnd
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.borderWidth = 1.0
            setHovered(false)

            let iconView = NSImageView(frame: NSRect(x: 10, y: (frame.height - 32) * 0.5, width: 32, height: 32))
            iconView.image = entry.icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.alphaValue = entry.isRunning ? 1.0 : 0.45
            addSubview(iconView)

            let unreadBadge = NSView(frame: NSRect(x: 28, y: (frame.height - 32) * 0.5 + 21, width: 16, height: 16))
            unreadBadge.wantsLayer = true
            unreadBadge.layer?.backgroundColor = NSColor.systemRed.cgColor
            unreadBadge.layer?.cornerRadius = 8
            unreadBadge.layer?.borderWidth = 1
            unreadBadge.layer?.borderColor = SwitcherTheme.unreadRingBorder
            unreadBadge.isHidden = true
            let unreadLabel = NSTextField(labelWithString: "")
            unreadLabel.tag = 901
            unreadLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            unreadLabel.textColor = .white
            unreadLabel.alignment = .center
            unreadLabel.frame = NSRect(x: 0, y: 1.5, width: 16, height: 13)
            unreadBadge.addSubview(unreadLabel)
            addSubview(unreadBadge)
            self.unreadBadgeView = unreadBadge

            let titleX: CGFloat = 50
            let titleW = frame.width - titleX - 28
            let nameLabel = NSTextField(labelWithString: entry.name)
            nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            nameLabel.textColor = entry.isRunning ? .labelColor : .secondaryLabelColor
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.frame = NSRect(x: titleX, y: frame.height - 25, width: titleW, height: 17)
            addSubview(nameLabel)

            let subLabel = NSTextField(labelWithString: Self.subtitleText(for: entry))
            subLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            subLabel.textColor = entry.isRunning ? .secondaryLabelColor : .tertiaryLabelColor
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.frame = NSRect(x: titleX, y: 10, width: frame.width - titleX - 10, height: 14)
            addSubview(subLabel)
            self.subLabel = subLabel

            if let badge = Self.makeStaticBadge(for: entry, cardWidth: frame.width, cardHeight: frame.height) {
                addSubview(badge)
                staticBadge = badge
            }

            let canQuit = entry.isRunning
                && entry.bundleID != "com.apple.finder"
                && (entry.bundleID != Bundle.main.bundleIdentifier || !entry.windows.isEmpty)
            let quitColor = NSColor(srgbRed: 0.88, green: 0.26, blue: 0.24, alpha: 0.85)
            let gap: CGFloat = 3
            var buttons: [NSButton] = []

            if entry.isPinned {
                buttons.append(makeMiniButton(title: "解", symbolName: "pin.slash", frame: NSRect(x: 0, y: 0, width: 18, height: 17), toolTip: "取消固定", action: #selector(doTogglePin)))
            } else {
                buttons.append(makeMiniButton(title: "固", symbolName: "pin", frame: NSRect(x: 0, y: 0, width: 18, height: 17), toolTip: "固定到顶部", action: #selector(doTogglePin)))
            }
            if canQuit {
                buttons.append(makeMiniButton(title: "×", frame: NSRect(x: 0, y: 0, width: 18, height: 17), bgColor: quitColor, toolTip: "退出应用", action: #selector(doQuitApp)))
            }

            var curX: CGFloat = 0
            for (i, btn) in buttons.enumerated() {
                var f = btn.frame
                f.origin.x = curX
                btn.frame = f
                curX += f.width + (i + 1 < buttons.count ? gap : 0)
            }
            let totalW = curX
            let controls = NSView(frame: NSRect(x: frame.width - totalW - 6, y: frame.height - 23, width: totalW, height: 17))
            for btn in buttons {
                controls.addSubview(btn)
            }
            controls.isHidden = true
            addSubview(controls)
            hoverControls = controls
        }

        private func makeMiniButton(
            title: String,
            symbolName: String? = nil,
            frame: NSRect,
            bgColor: NSColor? = nil,
            toolTip: String? = nil,
            action: Selector
        ) -> NSButton {
            let btn = NSButton(frame: frame)
            if let symbolName,
               let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
                btn.image = img.withSymbolConfiguration(cfg)
                btn.imagePosition = .imageOnly
                btn.title = ""
            } else {
                btn.title = title
            }
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            btn.contentTintColor = .white
            btn.toolTip = toolTip
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.layer?.backgroundColor = (bgColor ?? SwitcherTheme.actionBtnBg).cgColor
            btn.target = self
            btn.action = action
            return btn
        }

        required init?(coder: NSCoder) { nil }

        private static func subtitleText(for entry: AppEntry) -> String {
            if !entry.isRunning {
                return "未运行 · 点击启动"
            } else if let firstWin = entry.windows.first {
                return firstWin.title
            } else if entry.bundleID == Bundle.main.bundleIdentifier {
                return "点击打开设置"
            } else {
                return "运行中"
            }
        }

        private static func makeStaticBadge(for entry: AppEntry, cardWidth: CGFloat, cardHeight: CGFloat) -> NSView? {
            if let text = entry.windowBadgeText {
                let badge = NSTextField(labelWithString: text)
                badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
                badge.textColor = .white
                badge.alignment = .center
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 7
                badge.layer?.backgroundColor = SwitcherTheme.countBadgeBg
                let w = max(18, ceil(badge.intrinsicContentSize.width) + 10)
                badge.frame = NSRect(x: cardWidth - 8 - w, y: cardHeight - 22, width: w, height: 14)
                return badge
            } else if let num = entry.shortcutIndex {
                let badge = NSTextField(labelWithString: "\(num)")
                badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                badge.textColor = .secondaryLabelColor
                badge.alignment = .right
                badge.frame = NSRect(x: cardWidth - 24, y: cardHeight - 22, width: 16, height: 14)
                return badge
            }
            return nil
        }

        func updateEntry(_ newEntry: AppEntry) {
            self.entry = newEntry
            subLabel?.stringValue = Self.subtitleText(for: newEntry)
            staticBadge?.removeFromSuperview()
            staticBadge = nil
            if let badge = Self.makeStaticBadge(for: newEntry, cardWidth: bounds.width, cardHeight: bounds.height) {
                badge.isHidden = isCardHovered
                addSubview(badge)
                staticBadge = badge
            }
        }

        func setUnreadBadge(_ text: String?) {
            guard let badge = unreadBadgeView else { return }
            let clean = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if clean.isEmpty {
                badge.isHidden = true
                return
            }
            let display = clean.count > 4 ? "99+" : clean
            if let lbl = badge.viewWithTag(901) as? NSTextField {
                lbl.stringValue = display
                let w = max(16, ceil(lbl.intrinsicContentSize.width) + 7)
                let iconY = (bounds.height - 32) * 0.5
                badge.frame = NSRect(x: 10 + 32 - w * 0.65, y: iconY + 21, width: w, height: 16)
                lbl.frame = NSRect(x: 0, y: 1.5, width: w, height: 13)
            }
            badge.isHidden = false
        }

        func setHovered(_ hovered: Bool) {
            isCardHovered = hovered
            hoverControls?.isHidden = !hovered
            staticBadge?.isHidden = hovered
            layer?.backgroundColor = SwitcherTheme.cardFill(running: entry.isRunning, selected: hovered, dragged: false)
            layer?.borderColor = SwitcherTheme.cardBorder(pinned: entry.isPinned, selected: hovered, dragged: false)
        }

        func setDraggingStyle(_ dragging: Bool) {
            if dragging {
                hoverControls?.isHidden = true
                layer?.backgroundColor = SwitcherTheme.cardFill(running: entry.isRunning, selected: true, dragged: true)
                layer?.borderColor = SwitcherTheme.cardBorder(pinned: entry.isPinned, selected: true, dragged: true)
                layer?.borderWidth = 1.5
            } else {
                layer?.borderWidth = 1.0
                setHovered(false)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover(self)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverExit(self)
        }

        override func mouseDown(with event: NSEvent) {
            guard event.buttonNumber == 0 else {
                super.mouseDown(with: event)
                return
            }
            let loc = convert(event.locationInWindow, from: nil)
            if let controls = hoverControls, !controls.isHidden, controls.frame.contains(loc) {
                super.mouseDown(with: event)
                return
            }
            dragStartPointInSuper = superview?.convert(event.locationInWindow, from: nil)
            dragStartOrigin = frame.origin
            isDragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard onDragBegin != nil, let start = dragStartPointInSuper, let sv = superview else { return }
            let cur = sv.convert(event.locationInWindow, from: nil)
            let dx = cur.x - start.x
            let dy = cur.y - start.y
            if !isDragging {
                guard hypot(dx, dy) >= 6 else { return }
                isDragging = true
                onDragBegin?(self)
            }
            frame.origin = NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy)
            onDragMove?(self)
        }

        override func mouseUp(with event: NSEvent) {
            if event.buttonNumber == 0 {
                if isDragging {
                    isDragging = false
                    dragStartPointInSuper = nil
                    onDragEnd?(self)
                    return
                }
                dragStartPointInSuper = nil
                let loc = convert(event.locationInWindow, from: nil)
                if let controls = hoverControls, !controls.isHidden, controls.frame.contains(loc) {
                    return
                }
                if bounds.contains(loc) {
                    onActivate(self)
                }
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            let menu = NSMenu()
            if entry.isPinned {
                let unpin = NSMenuItem(title: "取消固定", action: #selector(doTogglePin), keyEquivalent: "")
                unpin.target = self
                menu.addItem(unpin)
            } else {
                let pin = NSMenuItem(title: "固定到顶部", action: #selector(doTogglePin), keyEquivalent: "")
                pin.target = self
                menu.addItem(pin)
            }

            if entry.isRunning {
                menu.addItem(.separator())
                let hideItem = NSMenuItem(title: "隐藏应用", action: #selector(doHideApp), keyEquivalent: "")
                hideItem.target = self
                menu.addItem(hideItem)

                if entry.bundleID != "com.apple.finder" {
                    let quitItem = NSMenuItem(title: "退出应用", action: #selector(doQuitApp), keyEquivalent: "")
                    quitItem.target = self
                    menu.addItem(quitItem)
                }
            }

            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func doTogglePin() { onPinAction("switcher_pin_toggle") }
        @objc private func doHideApp() { onHideApp() }
        @objc private func doQuitApp() { onQuitApp() }
    }

    private final class WindowThumbCard: NSView {
        let imageView: NSImageView
        private let onClick: () -> Void
        private let onClose: () -> Void
        private let closeBadge = NSView()
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, title: String, minimized: Bool, onClick: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onClick = onClick
            self.onClose = onClose
            self.imageView = NSImageView(frame: NSRect(x: 6, y: 26, width: frame.width - 12, height: frame.height - 32))
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.backgroundColor = SwitcherTheme.subCardFill
            layer?.borderWidth = 1.0
            layer?.borderColor = SwitcherTheme.subCardBorder

            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = 5
            imageView.layer?.masksToBounds = true
            imageView.layer?.backgroundColor = SwitcherTheme.thumbPlaceholderBg
            addSubview(imageView)

            let display = minimized ? "⎯ \(title)" : title
            let lbl = NSTextField(labelWithString: display)
            lbl.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            lbl.textColor = minimized ? .secondaryLabelColor : .labelColor
            lbl.lineBreakMode = .byTruncatingTail
            lbl.frame = NSRect(x: 8, y: 6, width: frame.width - 16, height: 16)
            addSubview(lbl)

            closeBadge.frame = NSRect(x: frame.width - 24, y: frame.height - 24, width: 18, height: 18)
            closeBadge.wantsLayer = true
            closeBadge.layer?.cornerRadius = 5
            closeBadge.layer?.backgroundColor = NSColor(srgbRed: 0.90, green: 0.25, blue: 0.25, alpha: 0.92).cgColor
            closeBadge.isHidden = true
            let xLbl = NSTextField(labelWithString: "×")
            xLbl.font = NSFont.systemFont(ofSize: 12, weight: .bold)
            xLbl.textColor = .white
            xLbl.alignment = .center
            xLbl.frame = NSRect(x: 0, y: 1, width: 18, height: 16)
            closeBadge.addSubview(xLbl)
            addSubview(closeBadge)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            layer?.backgroundColor = SwitcherTheme.subCardHoverFill
            layer?.borderColor = SwitcherTheme.subCardHoverBorder
            closeBadge.isHidden = false
        }

        override func mouseExited(with event: NSEvent) {
            layer?.backgroundColor = SwitcherTheme.subCardFill
            layer?.borderColor = SwitcherTheme.subCardBorder
            closeBadge.isHidden = true
        }

        override func mouseUp(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if !closeBadge.isHidden && closeBadge.frame.contains(pt) {
                onClose()
                return
            }
            if bounds.contains(pt) {
                onClick()
            }
        }
    }

    private final class WindowRowButton: NSView {
        private let onClick: () -> Void
        private let onClose: () -> Void
        private let closeBadge = NSView()
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, title: String, minimized: Bool, onClick: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onClick = onClick
            self.onClose = onClose
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.backgroundColor = SwitcherTheme.subCardFill
            layer?.borderWidth = 1.0
            layer?.borderColor = SwitcherTheme.subCardBorder

            let display = minimized ? "⎯ \(title)" : title
            let lbl = NSTextField(labelWithString: display)
            lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            lbl.textColor = minimized ? .secondaryLabelColor : .labelColor
            lbl.lineBreakMode = .byTruncatingTail
            lbl.frame = NSRect(x: 10, y: 6, width: frame.width - 36, height: 18)
            addSubview(lbl)

            closeBadge.frame = NSRect(x: frame.width - 24, y: 6, width: 18, height: 18)
            closeBadge.wantsLayer = true
            closeBadge.layer?.cornerRadius = 5
            closeBadge.layer?.backgroundColor = NSColor(srgbRed: 0.90, green: 0.25, blue: 0.25, alpha: 0.92).cgColor
            closeBadge.isHidden = true
            let xLbl = NSTextField(labelWithString: "×")
            xLbl.font = NSFont.systemFont(ofSize: 12, weight: .bold)
            xLbl.textColor = .white
            xLbl.alignment = .center
            xLbl.frame = NSRect(x: 0, y: 1, width: 18, height: 16)
            closeBadge.addSubview(xLbl)
            addSubview(closeBadge)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            layer?.backgroundColor = SwitcherTheme.subCardHoverFill
            layer?.borderColor = SwitcherTheme.subCardHoverBorder
            closeBadge.isHidden = false
        }

        override func mouseExited(with event: NSEvent) {
            layer?.backgroundColor = SwitcherTheme.subCardFill
            layer?.borderColor = SwitcherTheme.subCardBorder
            closeBadge.isHidden = true
        }

        override func mouseUp(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if !closeBadge.isHidden && closeBadge.frame.contains(pt) {
                onClose()
                return
            }
            if bounds.contains(pt) {
                onClick()
            }
        }
    }

    private final class ActionLinkButton: NSView {
        private let onClick: () -> Void

        init(frame: NSRect, title: String, onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.backgroundColor = SwitcherTheme.warningBg

            let lbl = NSTextField(labelWithString: title)
            lbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            lbl.textColor = SwitcherTheme.warningText
            lbl.alignment = .center
            lbl.frame = NSRect(x: 6, y: 4, width: frame.width - 12, height: 16)
            addSubview(lbl)
        }

        required init?(coder: NSCoder) { nil }

        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick()
            }
        }
    }
}

@MainActor
private enum SingleWindowActivator {
    private struct CPSProcessSerialNumber {
        var highLongOfPSN: UInt32 = 0
        var lowLongOfPSN: UInt32 = 0
    }

    private typealias GetProcessForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus
    private typealias SLPSSetFrontProcessWithOptionsFn = @convention(c) (UnsafeMutableRawPointer, CGWindowID, UInt32) -> CGError
    private typealias SLPSPostEventRecordToFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt8>) -> CGError

    private static let appServicesHandle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    private static let skyLightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static let getProcessForPID: GetProcessForPIDFn? = appServicesHandle
        .flatMap { dlsym($0, "GetProcessForPID") }
        .map { unsafeBitCast($0, to: GetProcessForPIDFn.self) }
    private static let setFrontProcessWithOptions: SLPSSetFrontProcessWithOptionsFn? = skyLightHandle
        .flatMap { dlsym($0, "_SLPSSetFrontProcessWithOptions") }
        .map { unsafeBitCast($0, to: SLPSSetFrontProcessWithOptionsFn.self) }
    private static let postEventRecordTo: SLPSPostEventRecordToFn? = skyLightHandle
        .flatMap { dlsym($0, "SLPSPostEventRecordTo") }
        .map { unsafeBitCast($0, to: SLPSPostEventRecordToFn.self) }

    /// Activates the owning process while bringing only `windowID` forward.
    static func focus(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getProcessForPID, let setFrontProcessWithOptions else { return false }
        var psn = CPSProcessSerialNumber()
        guard getProcessForPID(pid, &psn) == noErr else { return false }
        let kCPSUserGenerated: UInt32 = 0x200
        guard setFrontProcessWithOptions(&psn, windowID, kCPSUserGenerated) == .success else { return false }
        if let postEventRecordTo {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x3a] = 0x10
            var wid = windowID
            memcpy(&bytes[0x3c], &wid, MemoryLayout<UInt32>.size)
            memset(&bytes[0x20], 0xff, 0x10)
            bytes[0x08] = 0x01
            _ = postEventRecordTo(&psn, &bytes)
            bytes[0x08] = 0x02
            _ = postEventRecordTo(&psn, &bytes)
        }
        return true
    }
}

@MainActor
private enum SwitcherTheme {
    static var isDark: Bool {
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }

    static var panelBorder: CGColor {
        isDark ? NSColor(white: 1.0, alpha: 0.16).cgColor : NSColor(white: 0.0, alpha: 0.14).cgColor
    }

    static var accent: NSColor {
        isDark ? NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0) : NSColor.controlAccentColor
    }

    static var subPanelBorder: CGColor {
        accent.withAlphaComponent(isDark ? 0.45 : 0.40).cgColor
    }

    static func cardFill(running: Bool, selected: Bool, dragged: Bool) -> CGColor {
        if dragged {
            return isDark ? NSColor(white: 1.0, alpha: 0.24).cgColor : accent.withAlphaComponent(0.20).cgColor
        }
        if selected {
            return isDark ? NSColor(white: 1.0, alpha: 0.16).cgColor : accent.withAlphaComponent(0.13).cgColor
        }
        if isDark {
            return NSColor(white: 1.0, alpha: running ? 0.07 : 0.03).cgColor
        }
        return NSColor(white: 1.0, alpha: running ? 0.76 : 0.46).cgColor
    }

    static func cardBorder(pinned: Bool, selected: Bool, dragged: Bool) -> CGColor {
        if dragged {
            return accent.withAlphaComponent(0.95).cgColor
        }
        if selected {
            return accent.withAlphaComponent(0.78).cgColor
        }
        if isDark {
            return NSColor(white: 1.0, alpha: pinned ? 0.16 : 0.08).cgColor
        }
        return NSColor(white: 0.0, alpha: pinned ? 0.13 : 0.08).cgColor
    }

    static var subCardFill: CGColor {
        isDark ? NSColor(white: 1.0, alpha: 0.08).cgColor : NSColor(white: 1.0, alpha: 0.78).cgColor
    }

    static var subCardBorder: CGColor {
        isDark ? NSColor(white: 1.0, alpha: 0.14).cgColor : NSColor(white: 0.0, alpha: 0.10).cgColor
    }

    static var subCardHoverFill: CGColor {
        accent.withAlphaComponent(isDark ? 0.26 : 0.15).cgColor
    }

    static var subCardHoverBorder: CGColor {
        accent.withAlphaComponent(0.85).cgColor
    }

    static var thumbPlaceholderBg: CGColor {
        isDark ? NSColor(white: 0.0, alpha: 0.25).cgColor : NSColor(white: 0.0, alpha: 0.07).cgColor
    }

    static var unreadRingBorder: CGColor {
        isDark ? NSColor(white: 0.1, alpha: 0.85).cgColor : NSColor(white: 1.0, alpha: 0.92).cgColor
    }

    static var actionBtnBg: NSColor {
        isDark ? NSColor(white: 0.12, alpha: 0.72) : NSColor(white: 0.22, alpha: 0.78)
    }

    static var countBadgeBg: CGColor {
        accent.withAlphaComponent(isDark ? 0.85 : 0.92).cgColor
    }

    static var warningBg: CGColor {
        NSColor.systemOrange.withAlphaComponent(isDark ? 0.22 : 0.16).cgColor
    }

    static var warningText: NSColor {
        isDark ? NSColor(srgbRed: 0.99, green: 0.82, blue: 0.40, alpha: 1.0) : NSColor(srgbRed: 0.68, green: 0.36, blue: 0.0, alpha: 1.0)
    }
}

private enum DisplaySpaceLookup {
    struct Snapshot: Sendable {
        let inactiveSpaceDisplayUUID: [Int: String]
        let fullscreenSpaceIDs: Set<Int>
        let screenUUIDs: [String?]
    }

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let skyLightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let mainConn: MainConnFn? = skyLightHandle
        .flatMap { dlsym($0, "SLSMainConnectionID") }
        .map { unsafeBitCast($0, to: MainConnFn.self) }
    private static let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn? = skyLightHandle
        .flatMap { dlsym($0, "SLSCopyManagedDisplaySpaces") }
        .map { unsafeBitCast($0, to: CopyManagedDisplaySpacesFn.self) }
    private static let copySpacesForWindows: CopySpacesForWindowsFn? = skyLightHandle
        .flatMap { dlsym($0, "SLSCopySpacesForWindows") }
        .map { unsafeBitCast($0, to: CopySpacesForWindowsFn.self) }

    static func inactiveSpaceSnapshot() -> Snapshot? {
        guard let mainConn, let copyManagedDisplaySpaces else { return nil }
        let cid = mainConn()
        guard let displays = copyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        var inactiveSpaceDisplayUUID: [Int: String] = [:]
        var fullscreenSpaceIDs = Set<Int>()
        for d in displays {
            guard let uuid = d["Display Identifier"] as? String else { continue }
            let currentID = (d["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
            let spaces = d["Spaces"] as? [[String: Any]] ?? []
            for sp in spaces {
                guard let sid = sp["ManagedSpaceID"] as? Int, sid != currentID else { continue }
                inactiveSpaceDisplayUUID[sid] = uuid
                if (sp["type"] as? Int) == 4 {
                    fullscreenSpaceIDs.insert(sid)
                }
            }
        }
        guard !inactiveSpaceDisplayUUID.isEmpty else { return nil }
        return Snapshot(
            inactiveSpaceDisplayUUID: inactiveSpaceDisplayUUID,
            fullscreenSpaceIDs: fullscreenSpaceIDs,
            screenUUIDs: []
        )
    }

    static func snapshot(for screens: [NSScreen]) -> Snapshot? {
        guard let base = inactiveSpaceSnapshot() else { return nil }
        let screenUUIDs: [String?] = screens.map { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let cfUUID = CGDisplayCreateUUIDFromDisplayID(num)?.takeRetainedValue(),
                  let str = CFUUIDCreateString(nil, cfUUID) as String? else {
                return nil
            }
            return str
        }
        return Snapshot(
            inactiveSpaceDisplayUUID: base.inactiveSpaceDisplayUUID,
            fullscreenSpaceIDs: base.fullscreenSpaceIDs,
            screenUUIDs: screenUUIDs
        )
    }

    static func spaces(for windowID: CGWindowID) -> [Int] {
        guard let mainConn, let copySpacesForWindows else { return [] }
        let cid = mainConn()
        let arr = [NSNumber(value: windowID)] as CFArray
        return (copySpacesForWindows(cid, 0x7, arr)?.takeRetainedValue() as? [Int]) ?? []
    }
}

private enum OffscreenWindowCapture {
    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias HWCaptureWindowListFn = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, Int32, UInt32) -> Unmanaged<CFArray>?

    private static let skyLightHandle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let mainConn: MainConnFn? = skyLightHandle
        .flatMap { dlsym($0, "SLSMainConnectionID") }
        .map { unsafeBitCast($0, to: MainConnFn.self) }
    private static let hwCaptureWindowList: HWCaptureWindowListFn? = skyLightHandle
        .flatMap { dlsym($0, "SLSHWCaptureWindowList") }
        .map { unsafeBitCast($0, to: HWCaptureWindowListFn.self) }

    static func capture(windowID: CGWindowID, maxWidth: Int = 336, maxHeight: Int = 192) -> CGImage? {
        guard let mainConn, let hwCaptureWindowList else { return nil }
        let cid = mainConn()
        var wid = windowID
        // kCGSWindowCaptureIgnoreGlobalClipShape | kCGSWindowCaptureNominalResolution
        let options: UInt32 = (1 << 11) | (1 << 9)
        guard let images = hwCaptureWindowList(cid, &wid, 1, options)?.takeRetainedValue() as? [CGImage],
              let raw = images.first(where: { $0.width > 1 && $0.height > 1 }) else {
            return nil
        }
        return WindowSwitcherController.downscaleThumbnail(raw, maxWidth: maxWidth, maxHeight: maxHeight)
    }
}
