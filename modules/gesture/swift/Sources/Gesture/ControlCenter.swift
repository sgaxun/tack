import AppKit
import Foundation

@MainActor
final class ControlCenterController: NSObject {
    private var panel: NSPanel?
    private var clickMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var lastClosedAt: CFAbsoluteTime = 0

    private(set) var currentState = ControlCenterState(
        bleEnabled: false,
        bleDeviceName: "",
        blerssi: 0,
        bleSignalMode: "Idle",
        bleProximityState: "idle",
        bleBluetoothState: "unknown",
        inputLocked: false,
        inputMode: "off",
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
        keepAwakeRemainingSec: 0,
        displays: [],
        darkMode: false,
        nightShift: false,
        trueTone: false,
        autoBrightness: false,
        keyboardBacklightOff: false,
        syncExternalBrightness: false,
        displayPresets: [],
        showBluetoothDevices: false,
        bluetoothDevices: [],
        screenCleanActive: false,
        keyboardLockActive: false,
        batteryPresent: false,
        batteryControlEnabled: false,
        batteryHelperInstalled: false,
        batteryPercent: 0,
        batteryChargeLimit: 80,
        batteryIsCharging: false,
        batteryExternalConnected: false,
        batteryTopUp: false,
        batteryCalibrationPhase: "idle",
        batteryWatts: 0,
        batterySystemWatts: 0,
        batteryHealthPercent: 0,
        batteryCycleCount: 0,
        batteryTemperatureC: 0,
        batteryCalibrationDue: false,
        batteryDaysSinceCalibration: -1,
        sectionOrder: [],
        hiddenSections: []
    )

    var onAction: ((String, String) -> Void)?
    var onVisibilityChange: (@Sendable (Bool) -> Void)?
    var isVisible: Bool { panel?.isVisible == true }
    private nonisolated let visibleLock = NSLock()
    private nonisolated(unsafe) var isVisibleState = false

    nonisolated var isVisibleThreadSafe: Bool {
        visibleLock.lock()
        let visible = isVisibleState
        visibleLock.unlock()
        return visible
    }

    private func setVisibleState(_ visible: Bool) {
        visibleLock.lock()
        let changed = isVisibleState != visible
        isVisibleState = visible
        visibleLock.unlock()
        if changed {
            onVisibilityChange?(visible)
        }
    }

    // UI references for live updates
    private var rootStack: NSStackView?
    private var controls: NSStackView?
    private var monitor: SystemMonitorView?
    var readSensors: (@Sendable () -> MonitorSensors)?
    private var pageSelector: NSSegmentedControl?
    private var monitorEnabled = false
    let monitoring = MonitorSession()

    func setMonitorEnabled(_ enabled: Bool) {
        guard monitorEnabled != enabled else { return }
        monitorEnabled = enabled
        if enabled {
            monitoring.start(view: nil, readSensors: readSensors)
        } else {
            monitoring.stop(clearCache: true)
            if let selector = pageSelector, monitor != nil {
                selector.selectedSegment = 0
                changePage(selector)
            }
        }
        pageSelector?.isHidden = !enabled
        resizePanelToFit()
    }
    private var sectionViews: [String: NSView] = [:]
    private var footerCardView: NSView?
    private var lastSectionLayoutKey: String = ""

    private var effectView: NSVisualEffectView?
    private var displaysStack: NSStackView?
    private var lastDisplaysStructureKey: String = ""
    private var brightnessSliders: [UInt32: NSSlider] = [:]
    private var volumeSliders: [UInt32: NSSlider] = [:]
    private var darkModeToggle: CircleToggleButton?
    private var nightShiftToggle: CircleToggleButton?
    private var trueToneToggle: CircleToggleButton?
    private var autoBrightnessToggle: CircleToggleButton?
    private var kbBacklightToggle: CircleToggleButton?
    private var presetButton: NSButton?
    private var expandedDisplayIDs = Set<UInt32>()

    private var btDevicesCard: NSView?
    private var btDevicesStack: NSStackView?
    private var btDevicesExpanded: Bool = true
    private var btDisconnectedExpanded: Bool = false
    private var lastBTDevicesKey: String = ""
    private var connectingDeviceIDs = Set<String>()

    private var batteryCard: NSView?
    private var batteryIconBg: NSView?
    private var batteryIconView: NSImageView?
    private var batteryTitleLabel: NSTextField?
    private var batteryBadgeLabel: NSTextField?
    private var batterySubtitleLabel: NSTextField?
    private var batteryActionButton: NSButton?

    private var bleIconBg: NSView?
    private var bleIconView: NSImageView?
    private var bleSwitch: NSSwitch?
    private var bleSubtitleLabel: NSTextField?
    private var bleBadgeLabel: NSTextField?
    private var inputTile: TileButton?
    private var gestureTile: TileButton?
    private var keepAwakeTile: TileButton?
    private var screenCleanTile: TileButton?
    private var keyboardLockTile: TileButton?
    private var updateBadgeView: NSView?
    private var updateLabel: NSTextField?

    func selectPage(_ page: String) -> Bool {
        guard page == "control" || page == "monitor" else { return false }
        let showMonitor = page == "monitor" && monitorEnabled
        guard showMonitor != (monitor != nil) else { return false }
        if panel == nil { buildPanel() }
        guard let selector = pageSelector else { return false }
        selector.selectedSegment = showMonitor ? 1 : 0
        changePage(selector)
        return true
    }

    func toggle(trayX: Double, trayY: Double, trayW: Double, trayH: Double, page: String) {
        let changed = selectPage(page)
        if let p = panel, p.isVisible {
            if !changed { hide() }
            return
        }
        if !changed && CFAbsoluteTimeGetCurrent() - lastClosedAt < 0.25 {
            return
        }
        show(trayX: trayX, trayY: trayY, trayW: trayW, trayH: trayH)
    }

    func update(state: ControlCenterState) {
        currentState = state
        refreshUI()
    }

    func hide() {
        monitoring.stop()
        removeMonitors()
        setVisibleState(false)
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
        setVisibleState(true)
        if let monitor { monitoring.start(view: monitor, readSensors: readSensors) }
        NSApp.activate(ignoringOtherApps: false)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    @discardableResult
    func buildPanel() -> NSPanel {
        let width: CGFloat = 320
        let contentWidth: CGFloat = 296

        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // SelectionCapture recognizes this floating panel in the frozen desktop.
        p.identifier = NSUserInterfaceItemIdentifier("dev.sgaxun.tack.controlCenter")
        p.level = .popUpMenu
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        let effect = CCEffectView(frame: NSRect(x: 0, y: 0, width: width, height: 280))
        effect.autoresizingMask = [.width, .height]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = CCTheme.panelBorder
        effect.onAppearanceChanged = { [weak self] in
            guard let self else { return }
            if !self.currentState.bleEnabled {
                self.bleIconBg?.layer?.backgroundColor = CCTheme.iconInactiveBg
            }
            self.presetButton?.layer?.backgroundColor = CCTheme.iconInactiveBg
        }

        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(container)
        rootStack = container
        let selector = NSSegmentedControl(labels: ["控制中心", "系统监控"], trackingMode: .selectOne,
                                          target: self, action: #selector(changePage(_:)))
        selector.selectedSegment = 0
        selector.segmentDistribution = .fillEqually
        selector.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        container.addArrangedSubview(selector)
        pageSelector = selector
        selector.isHidden = !monitorEnabled

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        container.addArrangedSubview(root)
        controls = root
        effectView = effect

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: effect.topAnchor, constant: 12),
            container.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            container.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
        ])

        // 0. Displays Card
        let displaysCard = makeCardView()
        let dStack = NSStackView()
        dStack.orientation = .vertical
        dStack.alignment = .leading
        dStack.spacing = 8
        dStack.translatesAutoresizingMaskIntoConstraints = false
        displaysCard.addSubview(dStack)
        NSLayoutConstraint.activate([
            dStack.topAnchor.constraint(equalTo: displaysCard.topAnchor, constant: 10),
            dStack.leadingAnchor.constraint(equalTo: displaysCard.leadingAnchor, constant: 10),
            dStack.trailingAnchor.constraint(equalTo: displaysCard.trailingAnchor, constant: -10),
            dStack.bottomAnchor.constraint(equalTo: displaysCard.bottomAnchor, constant: -10),
        ])
        displaysCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        displaysStack = dStack

        // 0.5 Bluetooth Devices & Battery Card
        let btCard = makeCardView()
        let btStack = NSStackView()
        btStack.orientation = .vertical
        btStack.alignment = .leading
        btStack.spacing = 4
        btStack.translatesAutoresizingMaskIntoConstraints = false
        btCard.addSubview(btStack)
        NSLayoutConstraint.activate([
            btStack.topAnchor.constraint(equalTo: btCard.topAnchor, constant: 8),
            btStack.leadingAnchor.constraint(equalTo: btCard.leadingAnchor, constant: 10),
            btStack.trailingAnchor.constraint(equalTo: btCard.trailingAnchor, constant: -10),
            btStack.bottomAnchor.constraint(equalTo: btCard.bottomAnchor, constant: -8),
        ])
        btCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        btDevicesCard = btCard
        btDevicesStack = btStack

        // 0.8 Battery Charge Control Card
        let batCard = makeCardView()
        let batHeader = NSStackView()
        batHeader.orientation = .horizontal
        batHeader.alignment = .centerY
        batHeader.spacing = 10
        batHeader.translatesAutoresizingMaskIntoConstraints = false
        batCard.addSubview(batHeader)
        NSLayoutConstraint.activate([
            batHeader.topAnchor.constraint(equalTo: batCard.topAnchor, constant: 10),
            batHeader.leadingAnchor.constraint(equalTo: batCard.leadingAnchor, constant: 10),
            batHeader.trailingAnchor.constraint(equalTo: batCard.trailingAnchor, constant: -10),
            batHeader.bottomAnchor.constraint(equalTo: batCard.bottomAnchor, constant: -10),
        ])

        let (batIconBg, batIconView) = makeCircleIconView(symbolName: "battery.75percent")
        batteryIconBg = batIconBg
        batteryIconView = batIconView

        let batTextStack = NSStackView()
        batTextStack.orientation = .vertical
        batTextStack.alignment = .leading
        batTextStack.spacing = 2

        let batTitleRow = NSStackView()
        batTitleRow.orientation = .horizontal
        batTitleRow.alignment = .firstBaseline
        batTitleRow.spacing = 6

        let batTitle = NSTextField(labelWithString: "电池 80%")
        batTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        batTitle.textColor = .labelColor
        batteryTitleLabel = batTitle

        let batBadge = NSTextField(labelWithString: "")
        batBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        batBadge.textColor = .secondaryLabelColor
        batteryBadgeLabel = batBadge

        batTitleRow.addArrangedSubview(batTitle)
        batTitleRow.addArrangedSubview(batBadge)

        let batSub = NSTextField(labelWithString: "")
        batSub.font = .systemFont(ofSize: 11)
        batSub.textColor = .secondaryLabelColor
        batSub.lineBreakMode = .byTruncatingTail
        batterySubtitleLabel = batSub

        batTextStack.addArrangedSubview(batTitleRow)
        batTextStack.addArrangedSubview(batSub)

        let batSpacer = NSView()
        batSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let batBtn = NSButton(title: "充满", target: self, action: #selector(onBatteryActionClicked))
        batBtn.bezelStyle = .rounded
        batBtn.controlSize = .small
        batBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
        batteryActionButton = batBtn

        batHeader.addArrangedSubview(batIconBg)
        batHeader.addArrangedSubview(batTextStack)
        batHeader.addArrangedSubview(batSpacer)
        batHeader.addArrangedSubview(batBtn)
        batCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        batteryCard = batCard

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

        // 2.6 Clean & Lock Quick Tiles (2 columns)
        let cleanLockRow = NSStackView()
        cleanLockRow.orientation = .horizontal
        cleanLockRow.spacing = 8
        cleanLockRow.distribution = .fillEqually

        let screenCleanTileView = TileButton(
            title: "屏幕清洁",
            subtitle: "点击开启",
            symbolName: "sparkles",
            hasDropdown: false,
            activeColor: .systemIndigo
        )
        screenCleanTileView.onTap = { [weak self] in
            self?.emit("cc_toggle_screen_clean")
        }
        screenCleanTile = screenCleanTileView

        let keyboardLockTileView = TileButton(
            title: "锁定键盘",
            subtitle: "点击锁定",
            symbolName: "lock.fill",
            hasDropdown: false,
            activeColor: .systemPurple
        )
        keyboardLockTileView.onTap = { [weak self] in
            self?.emit("cc_toggle_keyboard_lock")
        }
        keyboardLockTile = keyboardLockTileView

        cleanLockRow.addArrangedSubview(screenCleanTileView)
        cleanLockRow.addArrangedSubview(keyboardLockTileView)
        cleanLockRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        screenCleanTileView.heightAnchor.constraint(equalToConstant: 54).isActive = true
        keyboardLockTileView.heightAnchor.constraint(equalToConstant: 54).isActive = true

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

        let divider = CCThemedDividerView()

        let quitRow = HoverRowButton(
            title: "退出 Tack",
            symbolName: "power",
            defaultAlpha: 0.0,
            hoverAlpha: 0.10,
            target: self,
            action: #selector(onQuitClicked)
        )
        quitRow.heightAnchor.constraint(equalToConstant: 30).isActive = true

        let captureRow = HoverRowButton(
            title: "开始截图…", symbolName: "camera.viewfinder",
            defaultAlpha: 0, hoverAlpha: 0.10, target: self, action: #selector(onCaptureClicked)
        )
        footerStack.addArrangedSubview(captureRow)
        captureRow.heightAnchor.constraint(equalToConstant: 30).isActive = true
        captureRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        footerStack.addArrangedSubview(settingsRow)
        footerStack.addArrangedSubview(updateRow)
        footerStack.addArrangedSubview(divider)
        footerStack.addArrangedSubview(quitRow)
        settingsRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        updateRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        quitRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        footerCard.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        root.addArrangedSubview(displaysCard)
        root.addArrangedSubview(btCard)
        root.addArrangedSubview(batCard)
        root.addArrangedSubview(bleCard)
        root.addArrangedSubview(tilesRow)
        root.addArrangedSubview(keepAwakeTileView)
        root.addArrangedSubview(cleanLockRow)
        root.addArrangedSubview(footerCard)

        sectionViews = [
            "displays": displaysCard,
            "bluetooth": btCard,
            "battery": batCard,
            "ble": bleCard,
            "tiles": tilesRow,
            "keepAwake": keepAwakeTileView,
            "cleanLock": cleanLockRow,
        ]
        footerCardView = footerCard

        p.contentView = effect
        effect.layoutSubtreeIfNeeded()
        let fittingHeight = ceil(container.fittingSize.height) + 24
        let finalSize = NSSize(width: width, height: max(180, fittingHeight))
        effect.frame = NSRect(origin: .zero, size: finalSize)
        p.setContentSize(finalSize)
        panel = p
        return p
    }

    @objc private func changePage(_ sender: NSSegmentedControl) {
        guard let container = rootStack, let controls else { return }
        if sender.selectedSegment == 1 {
            guard monitorEnabled, monitor == nil else { return }
            controls.removeFromSuperview()
            let view = SystemMonitorView(frame: .zero)
            container.addArrangedSubview(view)
            monitor = view
            view.updateBattery(currentState)
            if isVisible { monitoring.start(view: view, readSensors: readSensors) }
        } else {
            guard let monitor else { return }
            monitoring.stop()
            monitor.removeFromSuperview()
            self.monitor = nil
            container.addArrangedSubview(controls)
            refreshUI()
        }
        resizePanelToFit()
    }

    private func refreshUI() {
        let s = currentState
        if let monitor {
            if monitor.updateBattery(s) { resizePanelToFit() }
            return
        }
        refreshDisplaysCard(state: s)
        refreshBluetoothDevicesCard(state: s)
        refreshBatteryCard(state: s)
        applySectionLayout(state: s)
        bleSwitch?.state = s.bleEnabled ? .on : .off

        if s.bleEnabled {
            bleIconBg?.layer?.backgroundColor = NSColor.systemBlue.cgColor
            bleIconView?.contentTintColor = .white
        } else {
            bleIconBg?.layer?.backgroundColor = CCTheme.iconInactiveBg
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
            case "safe_wifi": stateText = "安全 Wi-Fi"
            default: stateText = "监测中"
            }
            bleSubtitleLabel?.stringValue = "\(s.bleDeviceName) · \(stateText)"
            bleBadgeLabel?.stringValue = s.blerssi != 0 ? "\(s.blerssi) dBm" : ""
        }

        let inputMode = Self.effectiveInputMode(s)
        switch inputMode {
        case "lock":
            inputTile?.setActive(true, title: "锁定输入法", subtitle: s.inputSourceName.isEmpty ? "已锁定" : s.inputSourceName)
        case "per_app":
            inputTile?.setActive(true, title: "分应用规则", subtitle: s.inputSourceName.isEmpty ? "已开启" : "当前：\(s.inputSourceName)")
        default:
            inputTile?.setActive(false, title: "输入法", subtitle: s.inputSourceName.isEmpty ? "已关闭" : "已关闭 · \(s.inputSourceName)")
        }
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

        screenCleanTile?.setActive(s.screenCleanActive, subtitle: s.screenCleanActive ? "清洁中" : "点击开启")
        keyboardLockTile?.setActive(s.keyboardLockActive, subtitle: s.keyboardLockActive ? "已锁定" : "点击锁定")

        if s.updateAvailable {
            updateLabel?.stringValue = s.updateVersion.isEmpty ? "发现新版本…" : "更新到 \(s.updateVersion)…"
            updateBadgeView?.isHidden = false
        } else {
            updateLabel?.stringValue = s.appVersion.isEmpty ? "检查更新…" : "检查更新 (\(s.appVersion))…"
            updateBadgeView?.isHidden = true
        }
    }

    private func applySectionLayout(state s: ControlCenterState) {
        guard let root = controls else { return }
        let order = s.sectionOrder.isEmpty ? ["displays", "bluetooth", "battery", "ble", "tiles", "keepAwake", "cleanLock"] : s.sectionOrder
        let hidden = Set(s.hiddenSections)
        let key = order.joined(separator: ",") + "|" + hidden.sorted().joined(separator: ",")
        guard key != lastSectionLayoutKey else { return }
        lastSectionLayoutKey = key

        var targetViews: [NSView] = []
        for id in order {
            if let v = sectionViews[id] {
                targetViews.append(v)
            }
        }
        for (id, v) in sectionViews where !order.contains(id) {
            targetViews.append(v)
        }
        if let footer = footerCardView {
            targetViews.append(footer)
        }

        for v in root.arrangedSubviews {
            root.removeArrangedSubview(v)
        }
        for v in targetViews {
            root.addArrangedSubview(v)
        }

        for id in ["ble", "tiles", "keepAwake", "cleanLock"] {
            sectionViews[id]?.isHidden = hidden.contains(id)
        }
        resizePanelToFit()
    }

    private func refreshBatteryCard(state s: ControlCenterState) {
        guard let card = batteryCard else { return }
        let shouldShow = s.batteryPresent && (s.batteryControlEnabled || s.batteryHelperInstalled) && !s.hiddenSections.contains("battery")
        if card.isHidden != !shouldShow {
            card.isHidden = !shouldShow
            resizePanelToFit()
        }
        guard shouldShow else { return }

        let calActive = !s.batteryCalibrationPhase.isEmpty && s.batteryCalibrationPhase != "idle"
        batteryTitleLabel?.stringValue = "电池 \(s.batteryPercent)%"

        var symbol = "battery.75percent"
        var iconBgColor = CCTheme.iconInactiveBg
        var iconTint: NSColor = .secondaryLabelColor
        var badge = ""

        if calActive {
            symbol = "slider.horizontal.3"
            iconBgColor = NSColor.systemOrange.cgColor
            iconTint = .white
            badge = "校准中"
            batteryActionButton?.title = "停止校准"
            batteryActionButton?.isHidden = false
        } else if s.batteryTopUp {
            symbol = "bolt.fill"
            iconBgColor = NSColor.systemBlue.cgColor
            iconTint = .white
            badge = "充满中"
            batteryActionButton?.title = "恢复限充"
            batteryActionButton?.isHidden = false
        } else if s.batteryControlEnabled {
            symbol = s.batteryIsCharging ? "bolt.fill" : "pause.fill"
            iconBgColor = NSColor.systemGreen.cgColor
            iconTint = .white
            badge = "限充 \(s.batteryChargeLimit)%"
            batteryActionButton?.title = "充满"
            batteryActionButton?.isHidden = !s.batteryExternalConnected || s.batteryPercent >= 100
        } else {
            if s.batteryIsCharging {
                symbol = "bolt.fill"
                iconBgColor = NSColor.systemGreen.cgColor
                iconTint = .white
                badge = "充电中"
            }
            batteryActionButton?.isHidden = true
        }

        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            batteryIconView?.image = img.withSymbolConfiguration(cfg)
        }
        batteryIconBg?.layer?.backgroundColor = iconBgColor
        batteryIconView?.contentTintColor = iconTint
        batteryBadgeLabel?.stringValue = badge

        if calActive {
            let phaseText: String
            switch s.batteryCalibrationPhase {
            case "charge_full_1": phaseText = "第 1/4 步：充至 100%"
            case "discharge_low": phaseText = "第 2/4 步：放电至低电量"
            case "charge_full_2": phaseText = "第 3/4 步：再次充至 100%"
            case "hold_full": phaseText = "第 3/4 步：满电静置校准中"
            case "discharge_limit": phaseText = "第 4/4 步：放回上限 \(s.batteryChargeLimit)%"
            default: phaseText = "校准中"
            }
            batterySubtitleLabel?.stringValue = phaseText
        } else {
            var parts: [String] = []
            if s.batterySystemWatts > 0 {
                parts.append(String(format: "%.1fW", s.batterySystemWatts))
            }
            if s.batteryHealthPercent > 0 {
                parts.append("健康 \(s.batteryHealthPercent)%")
            }
            if s.batteryTemperatureC > 0 {
                parts.append(String(format: "%.1f°C", s.batteryTemperatureC))
            }
            if s.batteryCalibrationDue {
                parts.append("建议校准")
            }
            batterySubtitleLabel?.stringValue = parts.isEmpty ? "已就绪" : parts.joined(separator: " · ")
        }
    }

    @objc private func onBatteryActionClicked() {
        let calActive = !currentState.batteryCalibrationPhase.isEmpty && currentState.batteryCalibrationPhase != "idle"
        emit(calActive ? "cc_battery_calibration_stop" : "cc_battery_topup_toggle")
    }

    private func refreshBluetoothDevicesCard(state s: ControlCenterState) {
        guard let card = btDevicesCard, let stack = btDevicesStack else { return }
        let shouldShow = s.showBluetoothDevices && !s.bluetoothDevices.isEmpty && !s.hiddenSections.contains("bluetooth")
        if card.isHidden != !shouldShow {
            card.isHidden = !shouldShow
            resizePanelToFit()
        }
        guard shouldShow else { return }

        for dev in s.bluetoothDevices where dev.connected {
            connectingDeviceIDs.remove(dev.id)
        }

        let devKey = s.bluetoothDevices.map { d in
            let conn = connectingDeviceIDs.contains(d.id) ? 1 : 0
            return "\(d.id):\(d.name):\(d.kind):\(d.connected ? 1 : 0):\(d.batteryPercent):\(d.isCharging ? 1 : 0):\(d.onACPower ? 1 : 0):\(d.isAudioDevice ? 1 : 0):\(d.isCurrentAudioOutput ? 1 : 0):\(conn)"
        }.joined(separator: "|") + "#exp:\(btDevicesExpanded ? 1 : 0)#disExp:\(btDisconnectedExpanded ? 1 : 0)"

        guard devKey != lastBTDevicesKey else { return }
        lastBTDevicesKey = devKey

        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }

        let header = BluetoothDevicesHeaderButton(
            title: "设备与电量",
            expanded: btDevicesExpanded
        ) { [weak self] in
            guard let self else { return }
            self.btDevicesExpanded.toggle()
            self.refreshBluetoothDevicesCard(state: self.currentState)
        }
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if btDevicesExpanded {
            let connectedDevices = s.bluetoothDevices.filter { $0.connected }
            let disconnectedDevices = s.bluetoothDevices.filter { !$0.connected }

            let makeRow: (BluetoothDeviceBattery) -> BluetoothDeviceRowView = { dev in
                let isConnecting = self.connectingDeviceIDs.contains(dev.id)
                return BluetoothDeviceRowView(
                    device: dev,
                    isConnecting: isConnecting,
                    onPrimaryTap: { [weak self] in
                        guard let self else { return }
                        if !dev.connected {
                            self.connectingDeviceIDs.insert(dev.id)
                            self.refreshBluetoothDevicesCard(state: self.currentState)
                            self.emit("cc_bt_connect", extra: dev.id)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
                                guard let self else { return }
                                if self.connectingDeviceIDs.remove(dev.id) != nil {
                                    self.refreshBluetoothDevicesCard(state: self.currentState)
                                }
                            }
                        } else if dev.isAudioDevice && !dev.isCurrentAudioOutput {
                            self.emit("cc_bt_audio_output", extra: dev.id)
                        }
                    },
                    onConnect: { [weak self] in
                        guard let self else { return }
                        self.connectingDeviceIDs.insert(dev.id)
                        self.refreshBluetoothDevicesCard(state: self.currentState)
                        self.emit("cc_bt_connect", extra: dev.id)
                    },
                    onDisconnect: { [weak self] in
                        self?.emit("cc_bt_disconnect", extra: dev.id)
                    },
                    onSetAudioOutput: { [weak self] in
                        self?.emit("cc_bt_audio_output", extra: dev.id)
                    }
                )
            }

            for dev in connectedDevices {
                let row = makeRow(dev)
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

            if !disconnectedDevices.isEmpty {
                let disHeader = BluetoothDevicesHeaderButton(
                    title: "未连接设备（\(disconnectedDevices.count)）",
                    expanded: btDisconnectedExpanded,
                    isSecondary: true
                ) { [weak self] in
                    guard let self else { return }
                    self.btDisconnectedExpanded.toggle()
                    self.refreshBluetoothDevicesCard(state: self.currentState)
                }
                stack.addArrangedSubview(disHeader)
                disHeader.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

                if btDisconnectedExpanded {
                    for dev in disconnectedDevices {
                        let row = makeRow(dev)
                        stack.addArrangedSubview(row)
                        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                    }
                }
            }
        }
        resizePanelToFit()
    }

    private func refreshDisplaysCard(state s: ControlCenterState) {
        let shouldShow = !s.hiddenSections.contains("displays")
        if let dCard = sectionViews["displays"], dCard.isHidden != !shouldShow {
            dCard.isHidden = !shouldShow
            resizePanelToFit()
        }
        guard shouldShow else { return }
        guard let stack = displaysStack else { return }
        let enabledDisplays = s.displays.filter { $0.enabled }
        let disabledDisplays = s.displays.filter { !$0.enabled }
        let hasPresets = !s.displayPresets.isEmpty
        let expKey = expandedDisplayIDs.sorted().map(String.init).joined(separator: ",")
        let disKey = disabledDisplays.map { "\($0.displayID):\($0.name)" }.joined(separator: "|")
        let structureKey = enabledDisplays.map { "\($0.displayID):\($0.isMain):\($0.supportsVolume):\($0.width)x\($0.height)@\($0.refreshHz)" }.joined(separator: "|") + "#exp:\(expKey)#dis:\(disKey)#presets:\(hasPresets)#syncExt:\(s.syncExternalBrightness ? 1 : 0)"

        if structureKey != lastDisplaysStructureKey {
            lastDisplaysStructureKey = structureKey
            brightnessSliders.removeAll()
            volumeSliders.removeAll()
            darkModeToggle = nil
            nightShiftToggle = nil
            trueToneToggle = nil
            autoBrightnessToggle = nil
            kbBacklightToggle = nil
            presetButton = nil

            for v in stack.arrangedSubviews {
                stack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }

            if enabledDisplays.isEmpty {
                let emptyLabel = NSTextField(labelWithString: "未检测到已启用显示器")
                emptyLabel.font = .systemFont(ofSize: 11.5)
                emptyLabel.textColor = .secondaryLabelColor
                stack.addArrangedSubview(emptyLabel)
            } else {
                for d in enabledDisplays {
                    let itemStack = NSStackView()
                    itemStack.orientation = .vertical
                    itemStack.alignment = .leading
                    itemStack.spacing = 4

                    let hzStr = d.refreshHz > 0 ? "\(Int(round(d.refreshHz)))Hz" : ""
                    let specText = hzStr.isEmpty ? "\(d.width)×\(d.height)" : "\(d.width)×\(d.height) · \(hzStr)"
                    let isExpanded = expandedDisplayIDs.contains(d.displayID)
                    let header = DisplayHeaderButton(
                        name: d.name.isEmpty ? "显示器 \(d.displayID)" : d.name,
                        specText: specText,
                        isMain: d.isMain,
                        expanded: isExpanded
                    ) { [weak self] in
                        guard let self else { return }
                        if self.expandedDisplayIDs.contains(d.displayID) {
                            self.expandedDisplayIDs.remove(d.displayID)
                        } else {
                            self.expandedDisplayIDs.insert(d.displayID)
                        }
                        self.refreshDisplaysCard(state: self.currentState)
                    }

                    itemStack.addArrangedSubview(header)
                    header.widthAnchor.constraint(equalTo: itemStack.widthAnchor).isActive = true

                    let bSlider = TaggedSlider(value: d.brightness, minValue: 0.0, maxValue: 1.0, target: self, action: #selector(onDisplayBrightnessChanged(_:)))
                    bSlider.displayID = d.displayID
                    bSlider.controlSize = .small
                    bSlider.isContinuous = true
                    brightnessSliders[d.displayID] = bSlider
                    let bRow = makeSliderRow(symbolName: "sun.max.fill", slider: bSlider)
                    itemStack.addArrangedSubview(bRow)
                    bRow.widthAnchor.constraint(equalTo: itemStack.widthAnchor).isActive = true

                    if isExpanded {
                        let detailBox = makeExpandedDisplayBox(for: d, canDisconnect: enabledDisplays.count >= 2)
                        itemStack.addArrangedSubview(detailBox)
                        detailBox.widthAnchor.constraint(equalTo: itemStack.widthAnchor).isActive = true
                    }

                    stack.addArrangedSubview(itemStack)
                    itemStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }

                for d in disabledDisplays {
                    let disRow = makeDisconnectedDisplayRow(for: d)
                    stack.addArrangedSubview(disRow)
                    disRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                }
            }

            let div2 = makeDivider()
            stack.addArrangedSubview(div2)
            div2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let toggleRow = NSStackView()
            toggleRow.orientation = .horizontal
            toggleRow.alignment = .centerY
            toggleRow.distribution = .fillEqually
            toggleRow.spacing = 4

            let dmBtn = CircleToggleButton(title: "深色模式", symbolName: "moon.fill", activeColor: .systemIndigo)
            dmBtn.onTap = { [weak self] in self?.emit("cc_toggle_dark_mode") }
            darkModeToggle = dmBtn

            let nsBtn = CircleToggleButton(title: "夜览", symbolName: "sun.horizon.fill", activeColor: .systemOrange)
            nsBtn.onTap = { [weak self] in self?.emit("cc_toggle_night_shift") }
            nightShiftToggle = nsBtn

            let ttBtn = CircleToggleButton(title: "原彩显示", symbolName: "circle.lefthalf.filled", activeColor: .systemBlue)
            ttBtn.onTap = { [weak self] in self?.emit("cc_toggle_true_tone") }
            trueToneToggle = ttBtn

            let abBtn = CircleToggleButton(title: "自动亮度", symbolName: "sun.max.fill", activeColor: .systemGreen)
            abBtn.onTap = { [weak self] in self?.emit("cc_toggle_auto_brightness") }
            autoBrightnessToggle = abBtn

            let kbBtn = CircleToggleButton(title: "键盘背光", symbolName: "light.max", activeColor: .systemTeal)
            kbBtn.onTap = { [weak self] in self?.emit("cc_toggle_keyboard_backlight") }
            kbBacklightToggle = kbBtn

            toggleRow.addArrangedSubview(dmBtn)
            toggleRow.addArrangedSubview(nsBtn)
            toggleRow.addArrangedSubview(ttBtn)
            toggleRow.addArrangedSubview(abBtn)
            toggleRow.addArrangedSubview(kbBtn)

            stack.addArrangedSubview(toggleRow)
            toggleRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            if hasPresets {
                let presetRow = NSStackView()
                presetRow.orientation = .horizontal
                presetRow.alignment = .centerY
                let rowSpacer = NSView()
                rowSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
                presetRow.addArrangedSubview(rowSpacer)

                let pBtn = NSButton(title: "场景预设 ▾", target: self, action: #selector(onPresetsClicked(_:)))
                pBtn.isBordered = false
                pBtn.font = .systemFont(ofSize: 11, weight: .medium)
                pBtn.contentTintColor = .labelColor
                pBtn.wantsLayer = true
                pBtn.layer?.backgroundColor = CCTheme.iconInactiveBg
                pBtn.layer?.cornerRadius = 10
                pBtn.translatesAutoresizingMaskIntoConstraints = false
                pBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true
                pBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
                presetButton = pBtn
                presetRow.addArrangedSubview(pBtn)

                stack.addArrangedSubview(presetRow)
                presetRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }

            resizePanelToFit()
        }

        let isMouseDragging = (NSEvent.pressedMouseButtons & 1) != 0
        if !isMouseDragging {
            for d in enabledDisplays {
                if let bSlider = brightnessSliders[d.displayID], abs(bSlider.doubleValue - d.brightness) > 0.005 {
                    bSlider.doubleValue = d.brightness
                }
                if let vSlider = volumeSliders[d.displayID], abs(vSlider.doubleValue - d.volume) > 0.005 {
                    vSlider.doubleValue = d.volume
                }
            }
        }
        darkModeToggle?.setActive(s.darkMode)
        nightShiftToggle?.setActive(s.nightShift)
        trueToneToggle?.setActive(s.trueTone)
        autoBrightnessToggle?.setActive(s.autoBrightness)
        kbBacklightToggle?.setActive(!s.keyboardBacklightOff)
    }

    private func resizePanelToFit() {
        guard let p = panel, let effect = effectView, let root = rootStack else { return }
        effect.layoutSubtreeIfNeeded()
        let fittingHeight = ceil(root.fittingSize.height) + 24
        let finalSize = NSSize(width: 320, height: max(180, fittingHeight))
        if p.frame.size != finalSize {
            let oldMaxY = p.frame.maxY
            effect.frame = NSRect(origin: .zero, size: finalSize)
            p.setContentSize(finalSize)
            if p.isVisible {
                p.setFrameTopLeftPoint(NSPoint(x: p.frame.origin.x, y: oldMaxY))
            }
        }
    }

    private func makeSliderRow(symbolName: String, slider: NSSlider) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        row.addArrangedSubview(icon)
        row.addArrangedSubview(slider)
        return row
    }

    private func makePillBadge(text: String) -> NSView {
        let box = CCThemedBadgeView()
        box.layer?.cornerRadius = 4
        box.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 9.5, weight: .semibold)
        lbl.textColor = .systemBlue
        lbl.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
            lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
            lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
        ])
        return box
    }

    private func makeDivider() -> NSView {
        CCThemedDividerView()
    }

    private func makeExpandedDisplayBox(for d: DisplayInfo, canDisconnect: Bool) -> NSView {
        let box = CCThemedDrawerView()

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 2
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
        ])

        if d.supportsVolume {
            let vSlider = TaggedSlider(value: d.volume, minValue: 0.0, maxValue: 1.0, target: self, action: #selector(onDisplayVolumeChanged(_:)))
            vSlider.displayID = d.displayID
            vSlider.controlSize = .small
            vSlider.isContinuous = true
            volumeSliders[d.displayID] = vSlider

            let vWrap = NSView()
            let vRow = makeSliderRow(symbolName: "speaker.wave.2.fill", slider: vSlider)
            vRow.translatesAutoresizingMaskIntoConstraints = false
            vWrap.addSubview(vRow)
            NSLayoutConstraint.activate([
                vRow.topAnchor.constraint(equalTo: vWrap.topAnchor, constant: 2),
                vRow.bottomAnchor.constraint(equalTo: vWrap.bottomAnchor, constant: -2),
                vRow.leadingAnchor.constraint(equalTo: vWrap.leadingAnchor, constant: 6),
                vRow.trailingAnchor.constraint(equalTo: vWrap.trailingAnchor, constant: -6),
            ])
            inner.addArrangedSubview(vWrap)
            vWrap.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        let resText = d.hiDPI ? "\(d.width)×\(d.height) HiDPI" : "\(d.width)×\(d.height)"
        let resRow = makeDisplayOptionRow(
            title: "分辨率",
            valueText: resText,
            symbolName: "rectangle.on.rectangle",
            hasChevron: true
        ) { [weak self] anchor in
            self?.showResolutionMenu(for: d, anchor: anchor)
        }
        inner.addArrangedSubview(resRow)
        resRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let hzText = d.refreshHz > 0 ? "\(Int(round(d.refreshHz)))Hz" : "60Hz"
        let hzRow = makeDisplayOptionRow(
            title: "刷新率",
            valueText: hzText,
            symbolName: "waveform.path",
            hasChevron: true
        ) { [weak self] anchor in
            self?.showRefreshRateMenu(for: d, anchor: anchor)
        }
        inner.addArrangedSubview(hzRow)
        hzRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        if !d.isBuiltIn {
            let syncRow = makeDisplayOptionRow(
                title: "跟随内建屏亮度",
                valueText: currentState.syncExternalBrightness ? "已开启" : "已关闭",
                symbolName: "sun.max.fill",
                hasChevron: false
            ) { [weak self] _ in
                self?.emit("cc_toggle_sync_external_brightness")
            }
            inner.addArrangedSubview(syncRow)
            syncRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        if d.isMain {
            let mainRow = makeDisplayOptionRow(
                title: "当前主显示器",
                valueText: "",
                symbolName: "star.fill",
                hasChevron: false,
                tint: .systemBlue
            ) { _ in }
            inner.addArrangedSubview(mainRow)
            mainRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        } else {
            let mainRow = makeDisplayOptionRow(
                title: "设为主显示器",
                valueText: "",
                symbolName: "star",
                hasChevron: false
            ) { [weak self] _ in
                self?.emit("cc_display_set_main", extra: "\(d.displayID)")
            }
            inner.addArrangedSubview(mainRow)
            mainRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        if canDisconnect {
            let disRow = makeDisplayOptionRow(
                title: "断开显示器",
                valueText: "",
                symbolName: "rectangle.slash",
                hasChevron: false
            ) { [weak self] _ in
                self?.emit("cc_display_set_enabled", extra: "\(d.displayID):0")
            }
            inner.addArrangedSubview(disRow)
            disRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        return box
    }

    private func makeDisconnectedDisplayRow(for d: DisplayInfo) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6

        let lbl = NSTextField(labelWithString: "\(d.name.isEmpty ? "显示器" : d.name)（已断开）")
        lbl.font = .systemFont(ofSize: 11)
        lbl.textColor = .secondaryLabelColor
        lbl.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let btn = NSButton(title: "重新连接", target: self, action: #selector(onReconnectDisplayClicked(_:)))
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.tag = Int(d.displayID)

        row.addArrangedSubview(lbl)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(btn)
        return row
    }

    private func makeDisplayOptionRow(
        title: String,
        valueText: String,
        symbolName: String,
        hasChevron: Bool,
        tint: NSColor = .secondaryLabelColor,
        onTap: @escaping (NSView) -> Void
    ) -> NSView {
        let row = DisplayOptionRowView(title: title, valueText: valueText, symbolName: symbolName, hasChevron: hasChevron, tint: tint, onTap: onTap)
        row.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return row
    }

    private func showResolutionMenu(for d: DisplayInfo, anchor: NSView) {
        let menu = NSMenu()
        var seen = Set<String>()
        var choices: [DisplayModeInfo] = []
        for m in d.modes {
            let key = "\(m.width)x\(m.height):\(m.hiDPI)"
            if seen.insert(key).inserted {
                // Prefer current refresh rate or highest refresh rate for each resolution
                let matching = d.modes.filter { $0.width == m.width && $0.height == m.height && $0.hiDPI == m.hiDPI }
                let best = matching.first(where: { abs($0.refreshHz - d.refreshHz) < 0.5 })
                    ?? matching.max(by: { $0.refreshHz < $1.refreshHz })
                    ?? m
                choices.append(best)
            }
        }
        choices.sort { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            return lhs.hiDPI && !rhs.hiDPI
        }
        for m in choices.prefix(16) {
            let label = m.hiDPI ? "\(m.width) × \(m.height) (HiDPI)" : "\(m.width) × \(m.height)"
            let item = NSMenuItem(title: label, action: #selector(onDisplayModeMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = "\(d.displayID):\(m.modeIndex)"
            if m.width == d.width && m.height == d.height && m.hiDPI == d.hiDPI {
                item.state = .on
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
    }

    private func showRefreshRateMenu(for d: DisplayInfo, anchor: NSView) {
        let menu = NSMenu()
        let matching = d.modes
            .filter { $0.width == d.width && $0.height == d.height && $0.hiDPI == d.hiDPI }
            .sorted { $0.refreshHz > $1.refreshHz }
        var seenHz = Set<Int>()
        for m in matching {
            let hzInt = Int(round(m.refreshHz))
            if !seenHz.insert(hzInt).inserted { continue }
            let item = NSMenuItem(title: "\(hzInt) Hz", action: #selector(onDisplayModeMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = "\(d.displayID):\(m.modeIndex)"
            if abs(m.refreshHz - d.refreshHz) < 0.5 {
                item.state = .on
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
    }

    @objc private func onDisplayModeMenuPicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? String else { return }
        emit("cc_display_mode", extra: payload)
    }

    @objc private func onReconnectDisplayClicked(_ sender: NSButton) {
        emit("cc_display_set_enabled", extra: "\(sender.tag):1")
    }

    @objc private func onDisplayBrightnessChanged(_ sender: TaggedSlider) {
        emit("cc_display_brightness", extra: "\(sender.displayID):\(sender.doubleValue)")
    }

    @objc private func onDisplayVolumeChanged(_ sender: TaggedSlider) {
        emit("cc_display_volume", extra: "\(sender.displayID):\(sender.doubleValue)")
    }

    @objc private func onPresetsClicked(_ sender: NSButton) {
        let menu = NSMenu()
        for preset in currentState.displayPresets {
            let item = NSMenuItem(title: preset.name, action: #selector(onDisplayPresetPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func onDisplayPresetPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        emit("cc_apply_preset", extra: id)
    }

    private static func effectiveInputMode(_ s: ControlCenterState) -> String {
        switch s.inputMode {
        case "lock", "per_app", "off": return s.inputMode
        default: return s.inputLocked ? "lock" : "off"
        }
    }

    private func showInputSourceMenu(anchor: NSView) {
        let menu = NSMenu()
        let menuWidth: CGFloat = 220

        let modeItem = NSMenuItem()
        modeItem.view = InputModeSelectorMenuItemView(
            activeMode: Self.effectiveInputMode(currentState),
            width: menuWidth,
            onSelect: { [weak self] mode in
                self?.emit("cc_input_mode", extra: mode)
            }
        )
        menu.addItem(modeItem)

        menu.addItem(.separator())

        let headerItem = NSMenuItem()
        headerItem.isEnabled = false
        headerItem.view = InputMenuSectionHeaderView(title: "切换当前输入法", width: menuWidth)
        menu.addItem(headerItem)

        if currentState.inputSources.isEmpty {
            let empty = NSMenuItem(title: "未检测到输入法", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for src in currentState.inputSources {
                let item = NSMenuItem()
                let rowView = InputSourceMenuItemView(
                    name: src.name,
                    isSelected: src.id == currentState.inputSourceID,
                    width: menuWidth,
                    onSelect: { [weak self] in
                        self?.emit("cc_select_input_source", extra: src.id)
                    },
                    onOpenSettings: { [weak self] in
                        self?.openInputSourceSettings(path: src.settingsAppPath)
                    }
                )
                item.view = rowView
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

    private func openInputSourceSettings(path: String) {
        hide()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        if !path.isEmpty {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: cfg, completionHandler: nil)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url, configuration: cfg, completionHandler: nil)
        }
    }

    @objc private func onCaptureClicked() {
        hide()
        emit("cc_capture")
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
        CCThemedCardView()
    }

    private func makeCircleIconView(symbolName: String) -> (NSView, NSImageView) {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = CCTheme.iconInactiveBg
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
        self.layer?.backgroundColor = defaultAlpha > 0 ? CCTheme.hoverBtnDefaultBg : NSColor.clear.cgColor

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
        layer?.backgroundColor = CCTheme.hoverBtnHoverBg
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = defaultAlpha > 0 ? CCTheme.hoverBtnDefaultBg : NSColor.clear.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = defaultAlpha > 0 ? CCTheme.hoverBtnDefaultBg : NSColor.clear.cgColor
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
    private let hasDropdown: Bool
    private var isActive = false
    private var pressedInside = false
    private var tracking: NSTrackingArea?

    init(title: String, subtitle: String, symbolName: String, hasDropdown: Bool, activeColor: NSColor = .systemBlue) {
        self.activeColor = activeColor
        self.hasDropdown = hasDropdown
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = CCTheme.cardFill
        layer?.borderWidth = 1
        layer?.borderColor = CCTheme.cardBorder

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

    func setActive(_ active: Bool, title: String? = nil, subtitle: String) {
        isActive = active
        if let title { titleLabel.stringValue = title }
        subLabel.stringValue = subtitle
        if active {
            iconBg.layer?.backgroundColor = activeColor.cgColor
            iconView.contentTintColor = .white
        } else {
            iconBg.layer?.backgroundColor = CCTheme.iconInactiveBg
            iconView.contentTintColor = .secondaryLabelColor
        }
    }

    @objc private func onChevronClicked() {
        onDropdownTap?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if hasDropdown && chevronBtn.frame.insetBy(dx: -6, dy: -6).contains(pt) {
            pressedInside = false
            return
        }
        pressedInside = bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressedInside
        pressedInside = false
        guard wasPressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if hasDropdown && chevronBtn.frame.insetBy(dx: -6, dy: -6).contains(pt) {
            return
        }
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
        layer?.backgroundColor = CCTheme.cardHoverFill
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = CCTheme.cardFill
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = CCTheme.cardFill
        layer?.borderColor = CCTheme.cardBorder
        if !isActive {
            iconBg.layer?.backgroundColor = CCTheme.iconInactiveBg
        }
    }
}

private final class TaggedSlider: NSSlider {
    var displayID: UInt32 = 0
}

private final class CircleToggleButton: NSView {
    var onTap: (() -> Void)?

    private let circleBg = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let activeColor: NSColor
    private var isActive = false
    private var pressedInside = false

    init(title: String, symbolName: String, activeColor: NSColor) {
        self.activeColor = activeColor
        super.init(frame: .zero)

        circleBg.wantsLayer = true
        circleBg.layer?.cornerRadius = 14
        circleBg.layer?.backgroundColor = CCTheme.iconInactiveBg
        circleBg.translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        circleBg.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.alignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(circleBg)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            circleBg.topAnchor.constraint(equalTo: topAnchor),
            circleBg.centerXAnchor.constraint(equalTo: centerXAnchor),
            circleBg.widthAnchor.constraint(equalToConstant: 28),
            circleBg.heightAnchor.constraint(equalToConstant: 28),
            iconView.centerXAnchor.constraint(equalTo: circleBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: circleBg.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
            titleLabel.topAnchor.constraint(equalTo: circleBg.bottomAnchor, constant: 3),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            circleBg.layer?.backgroundColor = activeColor.cgColor
            iconView.contentTintColor = .white
            titleLabel.textColor = .labelColor
        } else {
            circleBg.layer?.backgroundColor = CCTheme.iconInactiveBg
            iconView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .secondaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !isActive {
            circleBg.layer?.backgroundColor = CCTheme.iconInactiveBg
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        pressedInside = bounds.contains(pt)
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressedInside
        pressedInside = false
        guard wasPressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }
}

private final class DisplayHeaderButton: NSView {
    private let onTap: () -> Void
    private var tracking: NSTrackingArea?

    init(name: String, specText: String, isMain: Bool, expanded: Bool, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        row.addArrangedSubview(nameLabel)

        if isMain {
            let box = CCThemedBadgeView()
            box.layer?.cornerRadius = 4
            box.translatesAutoresizingMaskIntoConstraints = false
            let lbl = NSTextField(labelWithString: "主")
            lbl.font = .systemFont(ofSize: 9.5, weight: .semibold)
            lbl.textColor = .systemBlue
            lbl.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 1),
                lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1),
                lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
                lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            ])
            row.addArrangedSubview(box)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        let specLabel = NSTextField(labelWithString: specText)
        specLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        specLabel.textColor = .secondaryLabelColor
        specLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.addArrangedSubview(specLabel)

        let chev = NSImageView()
        chev.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        chev.contentTintColor = .secondaryLabelColor
        chev.translatesAutoresizingMaskIntoConstraints = false
        chev.widthAnchor.constraint(equalToConstant: 10).isActive = true
        chev.heightAnchor.constraint(equalToConstant: 10).isActive = true
        row.addArrangedSubview(chev)

        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = CCTheme.menuHoverBg
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap()
        }
    }
}

private final class DisplayOptionRowView: NSView {
    private let onTap: (NSView) -> Void
    private var tracking: NSTrackingArea?

    init(
        title: String,
        valueText: String,
        symbolName: String,
        hasChevron: Bool,
        tint: NSColor,
        onTap: @escaping (NSView) -> Void
    ) {
        self.onTap = onTap
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        icon.contentTintColor = tint
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLbl.textColor = .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let valueLbl = NSTextField(labelWithString: valueText)
        valueLbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLbl.textColor = .secondaryLabelColor
        valueLbl.translatesAutoresizingMaskIntoConstraints = false

        addSubview(icon)
        addSubview(titleLbl)
        addSubview(valueLbl)

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
            titleLbl.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            titleLbl.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        if hasChevron {
            let chev = NSImageView()
            chev.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            chev.contentTintColor = .secondaryLabelColor
            chev.translatesAutoresizingMaskIntoConstraints = false
            addSubview(chev)
            NSLayoutConstraint.activate([
                chev.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                chev.centerYAnchor.constraint(equalTo: centerYAnchor),
                chev.widthAnchor.constraint(equalToConstant: 9),
                chev.heightAnchor.constraint(equalToConstant: 9),
                valueLbl.trailingAnchor.constraint(equalTo: chev.leadingAnchor, constant: -4),
                valueLbl.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                valueLbl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                valueLbl.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = CCTheme.menuHoverBg
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap(self)
        }
    }
}

@MainActor
private enum CCTheme {
    static var isDark: Bool {
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua
    }

    static var panelBorder: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.14).cgColor : NSColor.black.withAlphaComponent(0.12).cgColor
    }

    static var cardFill: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.06).cgColor : NSColor.white.withAlphaComponent(0.68).cgColor
    }

    static var cardHoverFill: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.11).cgColor : NSColor.white.withAlphaComponent(0.88).cgColor
    }

    static var cardBorder: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.08).cgColor : NSColor.black.withAlphaComponent(0.09).cgColor
    }

    static var drawerFill: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.04).cgColor : NSColor.black.withAlphaComponent(0.035).cgColor
    }

    static var drawerBorder: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.06).cgColor : NSColor.black.withAlphaComponent(0.07).cgColor
    }

    static var divider: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.08).cgColor : NSColor.black.withAlphaComponent(0.08).cgColor
    }

    static var iconInactiveBg: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.12).cgColor : NSColor.black.withAlphaComponent(0.08).cgColor
    }

    static var menuHoverBg: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.08).cgColor : NSColor.black.withAlphaComponent(0.06).cgColor
    }

    static var badgeBlueBg: CGColor {
        NSColor.systemBlue.withAlphaComponent(isDark ? 0.24 : 0.14).cgColor
    }

    static var hoverBtnDefaultBg: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.06).cgColor : NSColor.black.withAlphaComponent(0.05).cgColor
    }

    static var hoverBtnHoverBg: CGColor {
        isDark ? NSColor.white.withAlphaComponent(0.14).cgColor : NSColor.black.withAlphaComponent(0.10).cgColor
    }
}

private final class CCEffectView: NSVisualEffectView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = CCTheme.panelBorder
        onAppearanceChanged?()
    }
}

final class CCThemedCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        layer?.backgroundColor = CCTheme.cardFill
        layer?.borderColor = CCTheme.cardBorder
    }
}

private final class CCThemedDrawerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        layer?.backgroundColor = CCTheme.drawerFill
        layer?.borderColor = CCTheme.drawerBorder
    }
}

private final class CCThemedDividerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        heightAnchor.constraint(equalToConstant: 1).isActive = true
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        layer?.backgroundColor = CCTheme.divider
    }
}

private final class CCThemedBadgeView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        layer?.backgroundColor = CCTheme.badgeBlueBg
    }
}

private final class InputModeSelectorMenuItemView: NSView {
    private let options: [(title: String, mode: String)] = [
        ("关闭", "off"),
        ("全局锁定", "lock"),
        ("分应用", "per_app"),
    ]
    private var activeMode: String
    private let onSelect: (String) -> Void
    private let trackView = NSView()
    private var buttons: [NSButton] = []

    init(activeMode: String, width: CGFloat, onSelect: @escaping (String) -> Void) {
        self.activeMode = activeMode
        self.onSelect = onSelect
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))

        let padX: CGFloat = 8
        let trackH: CGFloat = 26
        trackView.frame = NSRect(x: padX, y: 4, width: width - padX * 2, height: trackH)
        trackView.wantsLayer = true
        trackView.layer?.cornerRadius = 7
        trackView.layer?.borderWidth = 1
        addSubview(trackView)

        let inset: CGFloat = 2
        let gap: CGFloat = 2
        let innerW = trackView.bounds.width - inset * 2
        let segW = (innerW - gap * CGFloat(options.count - 1)) / CGFloat(options.count)

        for (idx, opt) in options.enumerated() {
            let btn = NSButton(frame: NSRect(
                x: inset + CGFloat(idx) * (segW + gap),
                y: inset,
                width: segW,
                height: trackH - inset * 2
            ))
            btn.isBordered = false
            btn.title = opt.title
            btn.tag = idx
            btn.target = self
            btn.action = #selector(onSegmentClicked(_:))
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.setButtonType(.momentaryChange)
            trackView.addSubview(btn)
            buttons.append(btn)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        trackView.layer?.backgroundColor = isDark
            ? NSColor.white.withAlphaComponent(0.06).cgColor
            : NSColor.black.withAlphaComponent(0.05).cgColor
        trackView.layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.09).cgColor
            : NSColor.black.withAlphaComponent(0.08).cgColor

        for (idx, btn) in buttons.enumerated() {
            let selected = options[idx].mode == activeMode
            btn.layer?.backgroundColor = selected ? NSColor.systemBlue.cgColor : NSColor.clear.cgColor
            let color: NSColor = selected ? .white : .secondaryLabelColor
            let font: NSFont = .systemFont(ofSize: 11.5, weight: selected ? .semibold : .medium)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            btn.attributedTitle = NSAttributedString(
                string: options[idx].title,
                attributes: [
                    .font: font,
                    .foregroundColor: color,
                    .paragraphStyle: pStyle,
                ]
            )
        }
    }

    @objc private func onSegmentClicked(_ sender: NSButton) {
        guard sender.tag >= 0 && sender.tag < options.count else { return }
        let mode = options[sender.tag].mode
        activeMode = mode
        applyTheme()
        enclosingMenuItem?.menu?.cancelTracking()
        onSelect(mode)
    }
}

private final class InputMenuSectionHeaderView: NSView {
    init(title: String, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 18))
        let lbl = NSTextField(labelWithString: title)
        lbl.font = .systemFont(ofSize: 10.5, weight: .medium)
        lbl.textColor = .secondaryLabelColor
        lbl.frame = NSRect(x: 12, y: 2, width: width - 24, height: 14)
        addSubview(lbl)
    }

    required init?(coder: NSCoder) { nil }
}

private final class InputSourceMenuItemView: NSView {
    private let onSelect: () -> Void
    private let onOpenSettings: () -> Void
    private let hoverBg = NSView()
    private let gearBtn = NSButton()
    private var tracking: NSTrackingArea?

    init(name: String, isSelected: Bool, width: CGFloat = 220, onSelect: @escaping () -> Void, onOpenSettings: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onOpenSettings = onOpenSettings
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 26))

        hoverBg.frame = NSRect(x: 5, y: 1, width: width - 10, height: 24)
        hoverBg.wantsLayer = true
        hoverBg.layer?.cornerRadius = 5
        hoverBg.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hoverBg)

        let check = NSTextField(labelWithString: isSelected ? "✓" : "")
        check.font = .systemFont(ofSize: 12, weight: .semibold)
        check.textColor = .labelColor
        check.alignment = .center
        check.frame = NSRect(x: 8, y: 5, width: 14, height: 16)
        addSubview(check)

        let titleLbl = NSTextField(labelWithString: name)
        titleLbl.font = .systemFont(ofSize: 13, weight: .regular)
        titleLbl.textColor = .labelColor
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.frame = NSRect(x: 24, y: 5, width: width - 60, height: 16)
        addSubview(titleLbl)

        gearBtn.frame = NSRect(x: width - 32, y: 2, width: 22, height: 22)
        gearBtn.isBordered = false
        gearBtn.bezelStyle = .inline
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)
        gearBtn.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "打开设置")?.withSymbolConfiguration(cfg)
        gearBtn.contentTintColor = .secondaryLabelColor
        gearBtn.toolTip = "打开设置"
        gearBtn.target = self
        gearBtn.action = #selector(onGearClicked)
        addSubview(gearBtn)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoverBg.layer?.backgroundColor = CCTheme.menuHoverBg
    }

    override func mouseExited(with event: NSEvent) {
        hoverBg.layer?.backgroundColor = NSColor.clear.cgColor
    }

    @objc private func onGearClicked() {
        enclosingMenuItem?.menu?.cancelTracking()
        onOpenSettings()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if gearBtn.frame.contains(pt) {
            onGearClicked()
            return
        }
        if bounds.contains(pt) {
            enclosingMenuItem?.menu?.cancelTracking()
            onSelect()
        }
    }
}

@MainActor
private final class BluetoothDevicesHeaderButton: NSView {
    private let onToggle: () -> Void

    init(title: String, expanded: Bool, isSecondary: Bool = false, onToggle: @escaping () -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: isSecondary ? 20 : 22).isActive = true

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: isSecondary ? 11 : 12, weight: isSecondary ? .medium : .semibold)
        titleLbl.textColor = isSecondary ? .secondaryLabelColor : .labelColor
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let chev = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: isSecondary ? 9 : 10, weight: .semibold)
        chev.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        chev.contentTintColor = .secondaryLabelColor
        chev.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLbl)
        addSubview(chev)
        NSLayoutConstraint.activate([
            titleLbl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleLbl.centerYAnchor.constraint(equalTo: centerYAnchor),
            chev.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            chev.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onToggle()
        }
    }
}

@MainActor
private final class BatteryCapsuleView: NSView {
    private let percent: Int
    private let isCharging: Bool
    private let onACPower: Bool

    init(percent: Int, isCharging: Bool, onACPower: Bool) {
        self.percent = max(0, min(100, percent))
        self.isCharging = isCharging
        self.onACPower = onACPower
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 12))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 12).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let bodyRect = NSRect(x: 0.5, y: 0.5, width: 22, height: 11)
        let capRect = NSRect(x: 23.2, y: 3.5, width: 2, height: 5)
        let isLow = percent <= 15 && !isCharging && !onACPower
        let strokeColor: NSColor = isLow ? .systemRed : NSColor.secondaryLabelColor.withAlphaComponent(0.65)
        let fillColor: NSColor
        if isCharging || onACPower {
            fillColor = .systemGreen
        } else if percent <= 15 {
            fillColor = .systemRed
        } else if percent <= 25 {
            fillColor = .systemOrange
        } else {
            fillColor = .systemGreen
        }

        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 2.5, yRadius: 2.5)
        strokeColor.setStroke()
        bodyPath.lineWidth = 1.0
        bodyPath.stroke()

        let capPath = NSBezierPath(roundedRect: capRect, xRadius: 1.0, yRadius: 1.0)
        strokeColor.setFill()
        capPath.fill()

        let innerMaxW: CGFloat = 18.0
        let fillW = max(2.0, innerMaxW * CGFloat(percent) / 100.0)
        let fillRect = NSRect(x: 2.5, y: 2.5, width: fillW, height: 7)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.5, yRadius: 1.5)
        fillColor.setFill()
        fillPath.fill()
    }
}

@MainActor
private final class BluetoothDeviceRowView: NSView {
    private let device: BluetoothDeviceBattery
    private let onPrimaryTap: () -> Void
    private let onConnect: () -> Void
    private let onDisconnect: () -> Void
    private let onSetAudioOutput: () -> Void
    private var tracking: NSTrackingArea?

    init(
        device: BluetoothDeviceBattery,
        isConnecting: Bool,
        onPrimaryTap: @escaping () -> Void,
        onConnect: @escaping () -> Void,
        onDisconnect: @escaping () -> Void,
        onSetAudioOutput: @escaping () -> Void
    ) {
        self.device = device
        self.onPrimaryTap = onPrimaryTap
        self.onConnect = onConnect
        self.onDisconnect = onDisconnect
        self.onSetAudioOutput = onSetAudioOutput
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 6

        let icon = NSImageView()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        icon.image = NSImage(systemSymbolName: BluetoothHUDController.symbolName(for: device.kind), accessibilityDescription: device.name)?.withSymbolConfiguration(cfg)
        icon.contentTintColor = device.connected ? .labelColor : .tertiaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let nameLbl = NSTextField(labelWithString: device.name)
        nameLbl.font = .systemFont(ofSize: 12, weight: .medium)
        nameLbl.textColor = device.connected ? .labelColor : .secondaryLabelColor
        nameLbl.lineBreakMode = .byTruncatingTail
        nameLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(icon)
        row.addArrangedSubview(nameLbl)

        if device.connected && device.isAudioDevice && device.isCurrentAudioOutput {
            let spk = NSImageView()
            let sCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            spk.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "当前音频输出")?.withSymbolConfiguration(sCfg)
            spk.contentTintColor = .systemBlue
            spk.toolTip = "当前音频输出"
            row.addArrangedSubview(spk)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)

        if device.connected {
            if device.batteryPercent >= 0 {
                let pctLbl = NSTextField(labelWithString: "\(device.batteryPercent)%")
                pctLbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                let isLow = device.batteryPercent <= 15 && !device.isCharging && !device.onACPower
                pctLbl.textColor = isLow ? .systemRed : .secondaryLabelColor
                row.addArrangedSubview(pctLbl)

                if device.isCharging || device.onACPower {
                    let bolt = NSImageView()
                    let bCfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
                    bolt.image = NSImage(systemSymbolName: device.isCharging ? "bolt.fill" : "powerplug.fill", accessibilityDescription: nil)?.withSymbolConfiguration(bCfg)
                    bolt.contentTintColor = .systemGreen
                    row.addArrangedSubview(bolt)
                }

                let cap = BatteryCapsuleView(percent: device.batteryPercent, isCharging: device.isCharging, onACPower: device.onACPower)
                row.addArrangedSubview(cap)
            } else {
                let connLbl = NSTextField(labelWithString: "已连接")
                connLbl.font = .systemFont(ofSize: 11)
                connLbl.textColor = .secondaryLabelColor
                row.addArrangedSubview(connLbl)
            }
        } else {
            let pill = NSView()
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 9
            pill.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
            pill.translatesAutoresizingMaskIntoConstraints = false
            let pillLbl = NSTextField(labelWithString: isConnecting ? "连接中…" : "点击连接")
            pillLbl.font = .systemFont(ofSize: 10.5, weight: .medium)
            pillLbl.textColor = .controlAccentColor
            pillLbl.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(pillLbl)
            NSLayoutConstraint.activate([
                pillLbl.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
                pillLbl.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
                pillLbl.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 7),
                pillLbl.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -7),
            ])
            row.addArrangedSubview(pill)
        }

        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = CCTheme.menuHoverBg
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onPrimaryTap()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard device.id != "__mac_local__" else {
            super.rightMouseDown(with: event)
            return
        }
        let menu = NSMenu()
        if device.connected {
            if device.isAudioDevice && !device.isCurrentAudioOutput {
                let audioItem = NSMenuItem(title: "设为音频输出", action: #selector(doAudioOutput), keyEquivalent: "")
                audioItem.target = self
                menu.addItem(audioItem)
            }
            let discItem = NSMenuItem(title: "断开连接", action: #selector(doDisconnect), keyEquivalent: "")
            discItem.target = self
            menu.addItem(discItem)
        } else {
            let connItem = NSMenuItem(title: "连接设备", action: #selector(doConnect), keyEquivalent: "")
            connItem.target = self
            menu.addItem(connItem)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func doConnect() { onConnect() }
    @objc private func doDisconnect() { onDisconnect() }
    @objc private func doAudioOutput() { onSetAudioOutput() }
}
