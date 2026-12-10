import AppKit
import Foundation

@MainActor
final class ControlCenterController: NSObject {
    private var panel: NSPanel?
    private var clickMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var lastClosedAt: CFAbsoluteTime = 0

    private var currentState = ControlCenterState(
        bleEnabled: false,
        bleDeviceName: "",
        blerssi: 0,
        bleSignalMode: "Idle",
        bleProximityState: "idle",
        bleBluetoothState: "unknown",
        inputLocked: false,
        inputSourceName: "",
        inputSourceID: "",
        inputSources: [],
        gestureEnabled: true,
        updateAvailable: false,
        updateVersion: "",
        appVersion: "",
        keepAwakeActive: false,
        keepAwakeMode: "both",
        keepAwakeDurationMin: 0,
        keepAwakeRemainingSec: 0
    )

    var onAction: ((String, String) -> Void)?

    // UI references for live updates
    private var bleIconBg: NSView?
    private var bleIconView: NSImageView?
    private var bleSwitch: NSSwitch?
    private var bleSubtitleLabel: NSTextField?
    private var bleBadgeLabel: NSTextField?
    private var inputTile: TileButton?
    private var gestureTile: TileButton?
    private var keepAwakeTile: TileButton?
    private var updateBadgeView: NSView?
    private var updateLabel: NSTextField?

    func toggle(trayX: Double, trayY: Double, trayW: Double, trayH: Double) {
        if let p = panel, p.isVisible {
            hide()
            return
        }
        if CFAbsoluteTimeGetCurrent() - lastClosedAt < 0.25 {
            return
        }
        show(trayX: trayX, trayY: trayY, trayW: trayW, trayH: trayH)
    }

    func update(state: ControlCenterState) {
        currentState = state
        refreshUI()
    }

    func hide() {
        removeMonitors()
        if let p = panel, p.isVisible {
            lastClosedAt = CFAbsoluteTimeGetCurrent()
            p.orderOut(nil)
        }
    }

    private func show(trayX: Double, trayY: Double, trayW: Double, trayH: Double) {
        if panel == nil {
            buildPanel()
        }
        refreshUI()
        guard let panel else { return }

        let panelSize = panel.frame.size
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main

        var originX: CGFloat = 0
        var originY: CGFloat = 0

        if let screen = targetScreen {
            let visible = screen.visibleFrame
            if trayW > 0 {
                originX = CGFloat(trayX + trayW / 2.0) - panelSize.width / 2.0
            } else {
                originX = NSEvent.mouseLocation.x - panelSize.width / 2.0
            }
            originX = max(visible.minX + 8, min(originX, visible.maxX - panelSize.width - 8))
            originY = visible.maxY - panelSize.height - 6
        }

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: false)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    private func buildPanel() {
        let width: CGFloat = 320
        let contentWidth: CGFloat = 296

        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: 280))
        effect.autoresizingMask = [.width, .height]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: effect.topAnchor, constant: 12),
            root.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            root.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
        ])

        // 1. BLE Card
        let bleCard = makeCardView()
        let bleStack = NSStackView()
        bleStack.orientation = .vertical
        bleStack.alignment = .leading
        bleStack.spacing = 10
        bleStack.translatesAutoresizingMaskIntoConstraints = false
        bleCard.addSubview(bleStack)
        NSLayoutConstraint.activate([
            bleStack.topAnchor.constraint(equalTo: bleCard.topAnchor, constant: 10),
            bleStack.leadingAnchor.constraint(equalTo: bleCard.leadingAnchor, constant: 10),
            bleStack.trailingAnchor.constraint(equalTo: bleCard.trailingAnchor, constant: -10),
            bleStack.bottomAnchor.constraint(equalTo: bleCard.bottomAnchor, constant: -10),
        ])

        let bleHeader = NSStackView()
        bleHeader.orientation = .horizontal
        bleHeader.alignment = .centerY
        bleHeader.spacing = 10

        let (iconBg, iconView) = makeCircleIconView(symbolName: "lock.shield.fill")
        bleIconBg = iconBg
        bleIconView = iconView

        let bleTextStack = NSStackView()
        bleTextStack.orientation = .vertical
        bleTextStack.alignment = .leading
        bleTextStack.spacing = 2

        let bleTitleRow = NSStackView()
        bleTitleRow.orientation = .horizontal
        bleTitleRow.alignment = .firstBaseline
        bleTitleRow.spacing = 6

        let bleTitle = NSTextField(labelWithString: "蓝牙自动解锁")
        bleTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        bleTitle.textColor = .labelColor

        let badge = NSTextField(labelWithString: "")
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badge.textColor = .secondaryLabelColor
        bleBadgeLabel = badge

        bleTitleRow.addArrangedSubview(bleTitle)
        bleTitleRow.addArrangedSubview(badge)

        let bleSub = NSTextField(labelWithString: "未开启")
        bleSub.font = .systemFont(ofSize: 11)
        bleSub.textColor = .secondaryLabelColor
        bleSub.lineBreakMode = .byTruncatingTail
        bleSubtitleLabel = bleSub

        bleTextStack.addArrangedSubview(bleTitleRow)
        bleTextStack.addArrangedSubview(bleSub)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let sw = NSSwitch()
        sw.controlSize = .small
        sw.target = self
        sw.action = #selector(onBLEToggled(_:))
        bleSwitch = sw

        bleHeader.addArrangedSubview(iconBg)
        bleHeader.addArrangedSubview(bleTextStack)
        bleHeader.addArrangedSubview(spacer)
        bleHeader.addArrangedSubview(sw)

        bleStack.addArrangedSubview(bleHeader)
        bleHeader.widthAnchor.constraint(equalTo: bleStack.widthAnchor).isActive = true
        bleCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        // 2. Quick Tiles (2 columns)
        let tilesRow = NSStackView()
        tilesRow.orientation = .horizontal
        tilesRow.spacing = 8
        tilesRow.distribution = .fillEqually

        let inputTileView = TileButton(
            title: "锁定输入法",
            subtitle: "未锁定",
            symbolName: "keyboard.fill",
            hasDropdown: true
        )
        inputTileView.onTap = { [weak self] in
            self?.emit("cc_toggle_input_lock")
        }
        inputTileView.onDropdownTap = { [weak self, weak inputTileView] in
            guard let self, let anchor = inputTileView else { return }
            self.showInputSourceMenu(anchor: anchor)
        }
        inputTile = inputTileView

        let gestureTileView = TileButton(
            title: "右键手势",
            subtitle: "已开启",
            symbolName: "hand.draw.fill",
            hasDropdown: false
        )
        gestureTileView.onTap = { [weak self] in
            self?.emit("cc_toggle_gesture")
        }
        gestureTile = gestureTileView

        tilesRow.addArrangedSubview(inputTileView)
        tilesRow.addArrangedSubview(gestureTileView)
        tilesRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        inputTileView.heightAnchor.constraint(equalToConstant: 58).isActive = true
        gestureTileView.heightAnchor.constraint(equalToConstant: 58).isActive = true

        // 2.5 Keep Awake full-width tile
        let keepAwakeTileView = TileButton(
            title: "保持常亮",
            subtitle: "已关闭 · 点击开启",
            symbolName: "cup.and.saucer.fill",
            hasDropdown: true,
            activeColor: .systemOrange
        )
        keepAwakeTileView.onTap = { [weak self] in
            self?.emit("cc_keep_awake_toggle")
        }
        keepAwakeTileView.onDropdownTap = { [weak self, weak keepAwakeTileView] in
            guard let self, let anchor = keepAwakeTileView else { return }
            self.showKeepAwakeMenu(anchor: anchor)
        }
        keepAwakeTile = keepAwakeTileView
        keepAwakeTileView.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        keepAwakeTileView.heightAnchor.constraint(equalToConstant: 54).isActive = true

        // 3. Footer card
        let footerCard = makeCardView()
        let footerStack = NSStackView()
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 2
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerCard.addSubview(footerStack)
        NSLayoutConstraint.activate([
            footerStack.topAnchor.constraint(equalTo: footerCard.topAnchor, constant: 6),
            footerStack.leadingAnchor.constraint(equalTo: footerCard.leadingAnchor, constant: 6),
            footerStack.trailingAnchor.constraint(equalTo: footerCard.trailingAnchor, constant: -6),
            footerStack.bottomAnchor.constraint(equalTo: footerCard.bottomAnchor, constant: -6),
        ])

        let settingsRow = HoverRowButton(
            title: "设置…",
            symbolName: "gearshape",
            defaultAlpha: 0.0,
            hoverAlpha: 0.10,
            target: self,
            action: #selector(onSettingsClicked)
        )
        settingsRow.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let (updateRow, uLabel, uBadge) = makeUpdateFooterRow(action: #selector(onCheckUpdateClicked))
        updateLabel = uLabel
        updateBadgeView = uBadge

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let quitRow = HoverRowButton(
            title: "退出 Tack",
            symbolName: "power",
            defaultAlpha: 0.0,
            hoverAlpha: 0.10,
            target: self,
            action: #selector(onQuitClicked)
        )
        quitRow.heightAnchor.constraint(equalToConstant: 30).isActive = true

        footerStack.addArrangedSubview(settingsRow)
        footerStack.addArrangedSubview(updateRow)
        footerStack.addArrangedSubview(divider)
        footerStack.addArrangedSubview(quitRow)
        settingsRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        updateRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        quitRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        footerCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        root.addArrangedSubview(bleCard)
        root.addArrangedSubview(tilesRow)
        root.addArrangedSubview(keepAwakeTileView)
        root.addArrangedSubview(footerCard)

        p.contentView = effect
        effect.layoutSubtreeIfNeeded()
        let fittingHeight = ceil(root.fittingSize.height) + 24
        let finalSize = NSSize(width: width, height: max(180, fittingHeight))
        effect.frame = NSRect(origin: .zero, size: finalSize)
        p.setContentSize(finalSize)
        panel = p
    }

    private func refreshUI() {
        let s = currentState
        bleSwitch?.state = s.bleEnabled ? .on : .off

        if s.bleEnabled {
            bleIconBg?.layer?.backgroundColor = NSColor.systemBlue.cgColor
            bleIconView?.contentTintColor = .white
        } else {
            bleIconBg?.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            bleIconView?.contentTintColor = .secondaryLabelColor
        }

        if !s.bleEnabled {
            bleSubtitleLabel?.stringValue = s.bleDeviceName.isEmpty ? "未开启 · 点击开关启用" : "已暂停 · \(s.bleDeviceName)"
            bleBadgeLabel?.stringValue = ""
        } else if s.bleBluetoothState == "poweredOff" {
            bleSubtitleLabel?.stringValue = "系统蓝牙未开启"
            bleBadgeLabel?.stringValue = ""
        } else if s.bleBluetoothState == "unauthorized" {
            bleSubtitleLabel?.stringValue = "缺少蓝牙权限"
            bleBadgeLabel?.stringValue = ""
        } else if s.bleDeviceName.isEmpty {
            bleSubtitleLabel?.stringValue = "未绑定设备 · 请在设置中选择"
            bleBadgeLabel?.stringValue = ""
        } else {
            let stateText: String
            switch s.bleProximityState {
            case "near": stateText = "在附近"
            case "far": stateText = "距离较远"
            case "away": stateText = "信号丢失"
            default: stateText = "监测中"
            }
            bleSubtitleLabel?.stringValue = "\(s.bleDeviceName) · \(stateText)"
            bleBadgeLabel?.stringValue = s.blerssi != 0 ? "\(s.blerssi) dBm" : ""
        }

        inputTile?.setActive(s.inputLocked, subtitle: s.inputSourceName.isEmpty ? (s.inputLocked ? "已锁定" : "未锁定") : s.inputSourceName)
        gestureTile?.setActive(s.gestureEnabled, subtitle: s.gestureEnabled ? "已开启" : "已关闭")

        let modeText: String
        switch s.keepAwakeMode {
        case "system": modeText = "仅保持任务"
        case "display": modeText = "仅保持屏幕"
        default: modeText = "屏幕与任务"
        }
        if s.keepAwakeActive {
            let durText: String
            if s.keepAwakeDurationMin <= 0 {
                durText = "不限时"
            } else {
                let rem = max(1, (s.keepAwakeRemainingSec + 59) / 60)
                if rem >= 60 {
                    let h = rem / 60
                    let m = rem % 60
                    durText = m > 0 ? "剩余 \(h)h \(m)m" : "剩余 \(h)h"
                } else {
                    durText = "剩余 \(rem)m"
                }
            }
            keepAwakeTile?.setActive(true, subtitle: "\(modeText) · \(durText)")
        } else {
            let preset = s.keepAwakeDurationMin <= 0 ? "不限时" : "\(s.keepAwakeDurationMin / 60)h"
            keepAwakeTile?.setActive(false, subtitle: "已关闭 · \(modeText) (\(preset))")
        }

        if s.updateAvailable {
            updateLabel?.stringValue = s.updateVersion.isEmpty ? "发现新版本…" : "更新到 \(s.updateVersion)…"
            updateBadgeView?.isHidden = false
        } else {
            updateLabel?.stringValue = s.appVersion.isEmpty ? "检查更新…" : "检查更新 (\(s.appVersion))…"
            updateBadgeView?.isHidden = true
        }
    }

    private func showInputSourceMenu(anchor: NSView) {
        let menu = NSMenu()
        if currentState.inputSources.isEmpty {
            let empty = NSMenuItem(title: "未检测到输入法", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for src in currentState.inputSources {
                let item = NSMenuItem(title: src.name, action: #selector(onInputSourcePicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = src.id
                item.state = src.id == currentState.inputSourceID ? .on : .off
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
    }

    private func showKeepAwakeMenu(anchor: NSView) {
        let menu = NSMenu()
        let durations: [(String, Int)] = [
            ("1 小时", 60),
            ("2 小时", 120),
            ("4 小时", 240),
            ("8 小时", 480),
            ("12 小时", 720),
            ("不限时 (∞)", 0),
        ]
        for (title, mins) in durations {
            let item = NSMenuItem(title: title, action: #selector(onKeepAwakeDurationPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mins
            item.state = currentState.keepAwakeDurationMin == mins ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let modes: [(String, String)] = [
            ("屏幕与任务", "both"),
            ("仅保持任务", "system"),
            ("仅保持屏幕", "display"),
        ]
        let curMode = currentState.keepAwakeMode.isEmpty ? "both" : currentState.keepAwakeMode
        for (title, m) in modes {
            let item = NSMenuItem(title: title, action: #selector(onKeepAwakeModePicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m
            item.state = curMode == m ? .on : .off
            menu.addItem(item)
        }
        if currentState.keepAwakeActive {
            menu.addItem(.separator())
            let stop = NSMenuItem(title: "停止常亮", action: #selector(onKeepAwakeStopClicked), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
    }

    @objc private func onKeepAwakeDurationPicked(_ sender: NSMenuItem) {
        guard let mins = sender.representedObject as? Int else { return }
        emit("cc_keep_awake_duration", extra: "\(mins)")
    }

    @objc private func onKeepAwakeModePicked(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        emit("cc_keep_awake_mode", extra: mode)
    }

    @objc private func onKeepAwakeStopClicked() {
        emit("cc_keep_awake_toggle")
    }

    @objc private func onBLEToggled(_ sender: NSSwitch) {
        emit("cc_ble_toggle", extra: sender.state == .on ? "1" : "0")
    }

    @objc private func onInputSourcePicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        emit("cc_select_input_source", extra: id)
    }

    @objc private func onSettingsClicked() {
        hide()
        emit("cc_open_settings")
    }

    @objc private func onCheckUpdateClicked() {
        hide()
        emit("cc_check_update")
    }

    @objc private func onQuitClicked() {
        hide()
        emit("cc_quit")
    }

    private func emit(_ kind: String, extra: String = "") {
        onAction?(kind, extra)
    }

    private func installMonitors() {
        removeMonitors()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let p = self.panel, p.isVisible else { return }
                if !NSMouseInRect(NSEvent.mouseLocation, p.frame, false) {
                    self.hide()
                }
            }
        }
        if let p = panel {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: p,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.hide()
                }
            }
        }
    }

    private func removeMonitors() {
        if let m = clickMonitor {
            NSEvent.removeMonitor(m)
            clickMonitor = nil
        }
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
    }

    // MARK: - View builders

    private func makeCardView() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        v.layer?.cornerRadius = 12
        v.layer?.borderWidth = 1
        v.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        return v
    }

    private func makeCircleIconView(symbolName: String) -> (NSView, NSImageView) {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        box.layer?.cornerRadius = 14
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 28).isActive = true
        box.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let img = NSImageView()
        img.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        img.contentTintColor = .secondaryLabelColor
        img.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(img)
        NSLayoutConstraint.activate([
            img.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            img.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return (box, img)
    }

    private func makeUpdateFooterRow(action: Selector) -> (NSButton, NSTextField, NSView) {
        let btn = HoverRowButton(
            title: "检查更新…",
            symbolName: "arrow.triangle.2.circlepath",
            defaultAlpha: 0.0,
            hoverAlpha: 0.10,
            target: self,
            action: action
        )
        btn.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.systemBlue.cgColor
        badge.layer?.cornerRadius = 4
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -10),
            badge.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 8),
            badge.heightAnchor.constraint(equalToConstant: 8),
        ])
        return (btn, btn.labelField, badge)
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class HoverRowButton: NSButton {
    let labelField = NSTextField(labelWithString: "")
    private let defaultAlpha: CGFloat
    private let hoverAlpha: CGFloat
    private var tracking: NSTrackingArea?

    init(
        title: String,
        symbolName: String,
        defaultAlpha: CGFloat,
        hoverAlpha: CGFloat,
        target: AnyObject?,
        action: Selector
    ) {
        self.defaultAlpha = defaultAlpha
        self.hoverAlpha = hoverAlpha
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.isBordered = false
        self.title = ""
        self.wantsLayer = true
        self.layer?.cornerRadius = 8
        self.layer?.backgroundColor = NSColor.white.withAlphaComponent(defaultAlpha).cgColor

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        labelField.stringValue = title
        labelField.font = .systemFont(ofSize: 12.5, weight: .medium)
        labelField.textColor = .labelColor
        labelField.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(labelField)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),
            labelField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
            labelField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hoverAlpha).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(defaultAlpha).cgColor
    }
}

private final class TileButton: NSView {
    var onTap: (() -> Void)?
    var onDropdownTap: (() -> Void)?

    private let iconBg = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let chevronBtn = NSButton()
    private let activeColor: NSColor
    private var tracking: NSTrackingArea?

    init(title: String, subtitle: String, symbolName: String, hasDropdown: Bool, activeColor: NSColor = .systemBlue) {
        self.activeColor = activeColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor

        iconBg.wantsLayer = true
        iconBg.layer?.cornerRadius = 14
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        subLabel.stringValue = subtitle
        subLabel.font = .systemFont(ofSize: 10.5)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleLabel, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconBg)
        addSubview(textStack)

        NSLayoutConstraint.activate([
            iconBg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconBg.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 28),
            iconBg.heightAnchor.constraint(equalToConstant: 28),
            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 8),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        if hasDropdown {
            chevronBtn.isBordered = false
            chevronBtn.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
            chevronBtn.contentTintColor = .secondaryLabelColor
            chevronBtn.target = self
            chevronBtn.action = #selector(onChevronClicked)
            chevronBtn.translatesAutoresizingMaskIntoConstraints = false
            addSubview(chevronBtn)
            NSLayoutConstraint.activate([
                chevronBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                chevronBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
                chevronBtn.widthAnchor.constraint(equalToConstant: 20),
                chevronBtn.heightAnchor.constraint(equalToConstant: 20),
                textStack.trailingAnchor.constraint(lessThanOrEqualTo: chevronBtn.leadingAnchor, constant: -4),
            ])
        } else {
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10).isActive = true
        }
    }

    required init?(coder: NSCoder) { nil }

    func setActive(_ active: Bool, subtitle: String) {
        subLabel.stringValue = subtitle
        if active {
            iconBg.layer?.backgroundColor = activeColor.cgColor
            iconView.contentTintColor = .white
        } else {
            iconBg.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
            iconView.contentTintColor = .secondaryLabelColor
        }
    }

    @objc private func onChevronClicked() {
        onDropdownTap?()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.11).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
    }
}
