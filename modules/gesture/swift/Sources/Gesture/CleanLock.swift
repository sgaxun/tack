import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum CleanLockError: LocalizedError {
    case accessibilityRequired
    case failedToCreateEventTap

    var errorDescription: String? {
        switch self {
        case .accessibilityRequired:
            return "需要辅助功能权限才能启用屏幕清洁或锁定键盘。"
        case .failedToCreateEventTap:
            return "无法创建全局事件拦截（CGEventTap），请确认已授予辅助功能权限。"
        }
    }
}

final class CleanLockController: @unchecked Sendable {
    enum Mode {
        case none
        case screenClean
        case keyboardLock
    }

    private let lock = NSLock()
    private var mode: Mode = .none
    private(set) var isKeyboardLockActiveFast: Bool = false
    private var exitKeyCode: CGKeyCode?
    private var exitFlags: CGEventFlags = []
    private var exitShortcutLabel: String = ""

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    // Main-thread UI state
    private var overlayWindows: [NSWindow] = []
    private var lockPanel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var fadeWorkItem: DispatchWorkItem?
    private var escHoldWorkItem: DispatchWorkItem?
    private var cursorDisassociated = false
    private var savedCursorLocation: CGPoint?

    var onStatusChange: (() -> Void)?

    deinit {
        stop()
    }

    func getStatus() -> CleanLockStatus {
        lock.lock()
        let m = mode
        lock.unlock()
        return CleanLockStatus(
            screenCleanActive: m == .screenClean,
            keyboardLockActive: m == .keyboardLock
        )
    }

    func setScreenClean(
        active: Bool,
        hotkeyKeyCode: CGKeyCode?,
        hotkeyFlags: CGEventFlags,
        hotkeyLabel: String
    ) throws {
        if active {
            try start(
                targetMode: .screenClean,
                hotkeyKeyCode: hotkeyKeyCode,
                hotkeyFlags: hotkeyFlags,
                hotkeyLabel: hotkeyLabel
            )
        } else {
            lock.lock()
            let isScreenClean = (mode == .screenClean)
            lock.unlock()
            if isScreenClean {
                stop()
            }
        }
    }

    func setKeyboardLock(
        active: Bool,
        hotkeyKeyCode: CGKeyCode?,
        hotkeyFlags: CGEventFlags,
        hotkeyLabel: String
    ) throws {
        if active {
            try start(
                targetMode: .keyboardLock,
                hotkeyKeyCode: hotkeyKeyCode,
                hotkeyFlags: hotkeyFlags,
                hotkeyLabel: hotkeyLabel
            )
        } else {
            lock.lock()
            let isKeyboardLock = (mode == .keyboardLock)
            lock.unlock()
            if isKeyboardLock {
                stop()
            }
        }
    }

    private func start(
        targetMode: Mode,
        hotkeyKeyCode: CGKeyCode?,
        hotkeyFlags: CGEventFlags,
        hotkeyLabel: String
    ) throws {
        guard AXIsProcessTrusted() else {
            throw CleanLockError.accessibilityRequired
        }

        stop()

        let keyboardMask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            CGEventMask(1 << 14) // NX_SYSDEFINED (media, brightness, volume keys)

        let mouseMask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue)

        let mask: CGEventMask = (targetMode == .screenClean) ? (keyboardMask | mouseMask) : keyboardMask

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
                let ctrl = Unmanaged<CleanLockController>.fromOpaque(refcon).takeUnretainedValue()
                return ctrl.handleEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            throw CleanLockError.failedToCreateEventTap
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        lock.lock()
        self.mode = targetMode
        self.isKeyboardLockActiveFast = (targetMode == .keyboardLock)
        self.exitKeyCode = hotkeyKeyCode
        self.exitFlags = hotkeyFlags
        self.exitShortcutLabel = hotkeyLabel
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
        thread.name = "tack.cleanlock.eventtap"
        thread.qualityOfService = .userInteractive

        lock.lock()
        self.tapThread = thread
        lock.unlock()

        thread.start()
        ready.wait()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let curMode = self.mode
            let label = self.exitShortcutLabel
            self.lock.unlock()
            guard curMode == targetMode else { return }
            switch curMode {
            case .screenClean:
                self.showScreenCleanOverlay(hotkeyLabel: label)
            case .keyboardLock:
                self.showKeyboardLockPill(hotkeyLabel: label)
            case .none:
                break
            }
        }

        onStatusChange?()
    }

    func stop() {
        lock.lock()
        let prevMode = mode
        let tap = eventTap
        let source = runLoopSource
        let rl = tapRunLoop
        mode = .none
        isKeyboardLockActiveFast = false
        exitKeyCode = nil
        exitFlags = []
        exitShortcutLabel = ""
        eventTap = nil
        runLoopSource = nil
        tapRunLoop = nil
        tapThread = nil
        let escWork = escHoldWorkItem
        escHoldWorkItem = nil
        lock.unlock()

        escWork?.cancel()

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

        let tearDownUI = { [weak self] in
            guard let self else { return }
            self.fadeWorkItem?.cancel()
            self.fadeWorkItem = nil

            if let obs = self.screenObserver {
                NotificationCenter.default.removeObserver(obs)
                self.screenObserver = nil
            }

            if !self.overlayWindows.isEmpty {
                NSCursor.arrow.set()
            }

            for w in self.overlayWindows {
                w.orderOut(nil)
                w.close()
            }
            self.overlayWindows.removeAll()

            if let p = self.lockPanel {
                p.orderOut(nil)
                p.close()
                self.lockPanel = nil
            }

            if self.cursorDisassociated {
                if let pos = self.savedCursorLocation {
                    _ = CGWarpMouseCursorPosition(pos)
                }
                _ = CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
                NSCursor.arrow.set()
                self.savedCursorLocation = nil
                self.cursorDisassociated = false
            }
        }

        if Thread.isMainThread {
            tearDownUI()
        } else {
            DispatchQueue.main.async(execute: tearDownUI)
        }

        if prevMode != .none {
            onStatusChange?()
        }
    }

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

        lock.lock()
        let curMode = mode
        let wantKey = exitKeyCode
        let wantFlags = exitFlags
        lock.unlock()

        if curMode == .none {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let masked = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])

            // Built-in failsafe: Ctrl + Opt + Esc
            if keyCode == CGKeyCode(kVK_Escape) && masked == [.maskControl, .maskAlternate] {
                DispatchQueue.main.async { [weak self] in
                    self?.stop()
                }
                return nil
            }

            // Configured hotkey
            if let wantKey, keyCode == wantKey && masked == wantFlags {
                DispatchQueue.main.async { [weak self] in
                    self?.stop()
                }
                return nil
            }

            // Long-press Esc (1.5s) to exit
            if keyCode == CGKeyCode(kVK_Escape) && masked.isEmpty {
                let item = DispatchWorkItem { [weak self] in
                    self?.stop()
                }
                lock.lock()
                escHoldWorkItem?.cancel()
                escHoldWorkItem = item
                lock.unlock()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
                return nil
            }
        } else if type == .keyUp {
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if keyCode == CGKeyCode(kVK_Escape) {
                lock.lock()
                let item = escHoldWorkItem
                escHoldWorkItem = nil
                lock.unlock()
                item?.cancel()
            }
        }

        // Swallow intercepted events while active
        return nil
    }

    // MARK: - Screen Clean Overlay

    private func showScreenCleanOverlay(hotkeyLabel: String) {
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                let isSC = (self.mode == .screenClean)
                let label = self.exitShortcutLabel
                self.lock.unlock()
                if isSC {
                    self.rebuildScreenCleanWindows(hotkeyLabel: label)
                }
            }
        }

        rebuildScreenCleanWindows(hotkeyLabel: hotkeyLabel)

        if !cursorDisassociated {
            savedCursorLocation = CGEvent(source: nil)?.location
            _ = CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
            cursorDisassociated = true
        }
    }

    private func rebuildScreenCleanWindows(hotkeyLabel: String) {
        fadeWorkItem?.cancel()
        fadeWorkItem = nil

        for w in overlayWindows {
            w.orderOut(nil)
            w.close()
        }
        overlayWindows.removeAll()

        let screens = NSScreen.screens
        let primaryScreen = NSScreen.main ?? screens.first
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)

        var hintStackRef: NSStackView?

        for screen in screens {
            let win = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.setFrame(screen.frame, display: false)
            win.isReleasedWhenClosed = false
            win.backgroundColor = .black
            win.isOpaque = true
            win.hasShadow = false
            win.level = level
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            win.ignoresMouseEvents = false

            let container = BlankCursorView(frame: NSRect(origin: .zero, size: screen.frame.size))

            if screen == primaryScreen {
                let stack = NSStackView()
                stack.orientation = .vertical
                stack.alignment = .centerX
                stack.spacing = 10
                stack.translatesAutoresizingMaskIntoConstraints = false
                stack.alphaValue = 0.72

                let iconView = NSImageView()
                if let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) {
                    let cfg = NSImage.SymbolConfiguration(pointSize: 34, weight: .light)
                    iconView.image = img.withSymbolConfiguration(cfg)
                }
                iconView.contentTintColor = NSColor.white.withAlphaComponent(0.85)

                let titleLabel = NSTextField(labelWithString: "屏幕清洁模式")
                titleLabel.font = .systemFont(ofSize: 18, weight: .medium)
                titleLabel.textColor = NSColor.white.withAlphaComponent(0.9)

                let hintText = hotkeyLabel.isEmpty
                    ? "按住 Esc 键 1.5 秒退出"
                    : "按 \(hotkeyLabel) 或按住 Esc 键 1.5 秒退出"
                let subLabel = NSTextField(labelWithString: hintText)
                subLabel.font = .systemFont(ofSize: 13, weight: .regular)
                subLabel.textColor = NSColor.white.withAlphaComponent(0.75)

                let subLabel2 = NSTextField(labelWithString: "也可按 Control + Option + Esc 立即退出")
                subLabel2.font = .systemFont(ofSize: 11.5, weight: .regular)
                subLabel2.textColor = NSColor.white.withAlphaComponent(0.48)

                stack.addArrangedSubview(iconView)
                stack.addArrangedSubview(titleLabel)
                stack.addArrangedSubview(subLabel)
                stack.addArrangedSubview(subLabel2)

                container.addSubview(stack)
                NSLayoutConstraint.activate([
                    stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                    stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                ])

                hintStackRef = stack
            }

            win.contentView = container
            win.orderFrontRegardless()
            win.invalidateCursorRects(for: container)
            BlankCursorView.blankCursor.set()
            overlayWindows.append(win)
        }

        if let hintStack = hintStackRef {
            let item = DispatchWorkItem { [weak hintStack] in
                guard let hintStack else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.6
                    hintStack.animator().alphaValue = 0.16
                }
            }
            fadeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
        }
    }

    // MARK: - Keyboard Lock Floating Pill

    private func showKeyboardLockPill(hotkeyLabel: String) {
        if let p = lockPanel {
            p.orderOut(nil)
            p.close()
            lockPanel = nil
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 290, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        if let img = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            icon.image = img.withSymbolConfiguration(cfg)
        }
        icon.contentTintColor = .systemPurple

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let title = NSTextField(labelWithString: "键盘已锁定")
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = .labelColor

        let shortcutText = hotkeyLabel.isEmpty
            ? "按住 Esc 1.5 秒 / Control + Option + Esc"
            : "\(hotkeyLabel) / 按住 Esc 1.5 秒"
        let sub = NSTextField(labelWithString: shortcutText)
        sub.font = .systemFont(ofSize: 10.5)
        sub.textColor = .secondaryLabelColor

        textStack.addArrangedSubview(title)
        textStack.addArrangedSubview(sub)

        let unlockBtn = NSButton(title: "解锁", target: self, action: #selector(onUnlockClicked))
        unlockBtn.bezelStyle = .rounded
        unlockBtn.controlSize = .small
        unlockBtn.font = .systemFont(ofSize: 11.5, weight: .medium)

        row.addArrangedSubview(icon)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(unlockBtn)

        effect.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: effect.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
        ])

        panel.contentView = effect
        effect.layoutSubtreeIfNeeded()
        let size = NSSize(width: max(220, ceil(row.fittingSize.width) + 26), height: 46)
        effect.frame = NSRect(origin: .zero, size: size)
        panel.setContentSize(size)

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            let x = visible.midX - size.width / 2.0
            let y = visible.maxY - size.height - 16
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.orderFrontRegardless()
        lockPanel = panel
    }

    @objc private func onUnlockClicked() {
        stop()
    }
}

private final class BlankCursorView: NSView {
    static let blankCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: Self.blankCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        Self.blankCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        Self.blankCursor.set()
    }
}
