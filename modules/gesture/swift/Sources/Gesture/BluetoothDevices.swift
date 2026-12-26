import AppKit
import CoreAudio
import CoreBluetooth
import Foundation
import IOBluetooth
import IOKit
import IOKit.ps
import QuartzCore

@MainActor
final class BluetoothHUDController {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var showGen: UInt64 = 0

    private var badgeContainer: NSView?
    private var iconView: NSImageView?
    private var pillContainer: NSView?
    private var pillEffect: NSVisualEffectView?
    private var nameLabel: NSTextField?
    private var subtitleLabel: NSTextField?

    private let panelWidth: CGFloat = 320
    private let panelHeight: CGFloat = 118
    private let badgeSize: CGFloat = 42
    private let pillHeight: CGFloat = 48

    func show(
        name: String,
        kind: String,
        batteryPercent: Int,
        isCharging: Bool,
        subtitle: String,
        isWarning: Bool,
        isDisconnected: Bool = false
    ) {
        hideWork?.cancel()
        hideWork = nil
        showGen &+= 1
        let gen = showGen

        ensurePanel()
        guard let panel, let badgeContainer, let pillContainer, let pillEffect, let nameLabel, let subtitleLabel else { return }

        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let green = NSColor(srgbRed: 0.188, green: 0.820, blue: 0.345, alpha: 1.0)
        let orange = NSColor(srgbRed: 1.0, green: 0.624, blue: 0.039, alpha: 1.0)
        let red = NSColor(srgbRed: 1.0, green: 0.271, blue: 0.227, alpha: 1.0)
        let slate = NSColor(white: isDark ? 0.38 : 0.50, alpha: 0.96)

        let symName = Self.symbolName(for: kind)
        let cfg = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        iconView?.image = NSImage(systemSymbolName: symName, accessibilityDescription: name)?.withSymbolConfiguration(cfg)
        iconView?.contentTintColor = .white

        let statusText: String
        let statusColor: NSColor
        let targetBadgeColor: NSColor

        if isWarning {
            statusText = batteryPercent >= 0 ? "电量偏低 · \(batteryPercent)%" : subtitle
            statusColor = batteryPercent <= 15 ? red : orange
            targetBadgeColor = statusColor
        } else if isDisconnected {
            statusText = subtitle.isEmpty ? "已断开连接" : subtitle
            statusColor = .secondaryLabelColor
            targetBadgeColor = slate
        } else if batteryPercent >= 0 {
            let clamped = max(0, min(100, batteryPercent))
            let chargeSuffix = isCharging ? " ⚡" : ""
            statusText = "已连接 · \(clamped)%\(chargeSuffix)"
            if clamped <= 15 && !isCharging {
                statusColor = red
                targetBadgeColor = red
            } else if clamped <= 25 && !isCharging {
                statusColor = orange
                targetBadgeColor = orange
            } else {
                statusColor = green
                targetBadgeColor = green
            }
        } else {
            statusText = subtitle.isEmpty ? "已连接" : subtitle
            statusColor = green
            targetBadgeColor = green
        }

        nameLabel.stringValue = name
        subtitleLabel.stringValue = statusText
        subtitleLabel.textColor = isDisconnected ? green : statusColor

        let nameW = ceil((name as NSString).size(withAttributes: [.font: nameLabel.font ?? NSFont.systemFont(ofSize: 13, weight: .semibold)]).width)
        let subW = ceil((statusText as NSString).size(withAttributes: [.font: subtitleLabel.font ?? NSFont.systemFont(ofSize: 11.5, weight: .medium)]).width)
        let pillW = max(168, min(288, max(nameW, subW) + 42))
        let pillX = (panelWidth - pillW) * 0.5
        pillContainer.frame = NSRect(x: pillX, y: 12, width: pillW, height: pillHeight)
        pillEffect.frame = pillContainer.bounds
        pillEffect.layer?.borderColor = (isWarning
            ? statusColor.withAlphaComponent(0.55)
            : (isDark ? NSColor(white: 1.0, alpha: 0.16) : NSColor(white: 0.0, alpha: 0.12))).cgColor
        nameLabel.frame = NSRect(x: 16, y: 24, width: pillW - 32, height: 17)
        subtitleLabel.frame = NSRect(x: 16, y: 7, width: pillW - 32, height: 15)

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSPointInRect(mouseLoc, $0.frame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = visible.midX - panelWidth * 0.5
            let y = visible.maxY - panelHeight - 8
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        badgeContainer.layer?.removeAllAnimations()
        pillContainer.layer?.removeAllAnimations()
        badgeContainer.layer?.backgroundColor = (isDisconnected ? green : targetBadgeColor).cgColor
        badgeContainer.layer?.transform = CATransform3DIdentity
        pillContainer.layer?.transform = CATransform3DIdentity
        badgeContainer.layer?.opacity = 1
        pillContainer.layer?.opacity = 1
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        // Spring entrance: badge drops & pops first, capsule follows 40ms later
        let now = CACurrentMediaTime()
        animateSpringIn(
            layer: badgeContainer.layer,
            size: badgeContainer.bounds.size,
            fromScale: 0.55,
            fromDY: 14,
            beginTime: now
        )
        animateSpringIn(
            layer: pillContainer.layer,
            size: pillContainer.bounds.size,
            fromScale: 0.84,
            fromDY: 12,
            beginTime: now + 0.04
        )

        // For disconnect, smoothly transition badge green -> slate and subtitle green -> muted
        if isDisconnected {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
                guard let self, self.showGen == gen else { return }
                let colorAnim = CABasicAnimation(keyPath: "backgroundColor")
                colorAnim.fromValue = green.cgColor
                colorAnim.toValue = targetBadgeColor.cgColor
                colorAnim.duration = 0.45
                colorAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.badgeContainer?.layer?.backgroundColor = targetBadgeColor.cgColor
                self.badgeContainer?.layer?.add(colorAnim, forKey: "disconnectColor")
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.45
                    self.subtitleLabel?.animator().textColor = .secondaryLabelColor
                }
            }
        }

        let holdDuration: TimeInterval = isDisconnected ? 2.1 : 2.5
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.showGen == gen, let panel = self.panel else { return }
            self.animateOut(layer: self.badgeContainer?.layer, size: self.badgeContainer?.bounds.size ?? .zero)
            self.animateOut(layer: self.pillContainer?.layer, size: self.pillContainer?.bounds.size ?? .zero)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor [weak self] in
                    guard let self, self.showGen == gen else { return }
                    self.panel?.orderOut(nil)
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: work)
    }

    private func centeredTransform(scale: CGFloat, size: CGSize, dy: CGFloat) -> CATransform3D {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy + dy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    private func animateSpringIn(layer: CALayer?, size: CGSize, fromScale: CGFloat, fromDY: CGFloat, beginTime: CFTimeInterval) {
        guard let layer else { return }
        let startT = centeredTransform(scale: fromScale, size: size, dy: fromDY)

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = startT
        spring.toValue = CATransform3DIdentity
        spring.damping = 14.5
        spring.stiffness = 260
        spring.mass = 0.9
        spring.initialVelocity = 0.4
        spring.duration = spring.settlingDuration
        spring.beginTime = beginTime
        spring.fillMode = .backwards

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.beginTime = beginTime
        fade.fillMode = .backwards

        layer.add(spring, forKey: "springIn")
        layer.add(fade, forKey: "fadeIn")
    }

    private func animateOut(layer: CALayer?, size: CGSize) {
        guard let layer else { return }
        let endT = centeredTransform(scale: 0.90, size: size, dy: 10)
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = CATransform3DIdentity
        anim.toValue = endT
        anim.duration = 0.22
        anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        layer.add(anim, forKey: "slideOut")
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        root.wantsLayer = true

        // Frosted-glass capsule pill
        let pillWrap = NSView(frame: NSRect(x: (panelWidth - 180) * 0.5, y: 12, width: 180, height: pillHeight))
        pillWrap.wantsLayer = true
        pillWrap.layer?.cornerRadius = pillHeight * 0.5
        pillWrap.layer?.shadowColor = NSColor.black.cgColor
        pillWrap.layer?.shadowOpacity = 0.26
        pillWrap.layer?.shadowRadius = 12
        pillWrap.layer?.shadowOffset = NSSize(width: 0, height: -4)

        let effect = NSVisualEffectView(frame: pillWrap.bounds)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = pillHeight * 0.5
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        pillWrap.addSubview(effect)
        pillEffect = effect

        let nl = NSTextField(labelWithString: "")
        nl.font = .systemFont(ofSize: 13, weight: .semibold)
        nl.textColor = .labelColor
        nl.alignment = .center
        nl.lineBreakMode = .byTruncatingTail
        effect.addSubview(nl)
        nameLabel = nl

        let sl = NSTextField(labelWithString: "")
        sl.font = .systemFont(ofSize: 11.5, weight: .medium)
        sl.alignment = .center
        sl.lineBreakMode = .byTruncatingTail
        effect.addSubview(sl)
        subtitleLabel = sl

        root.addSubview(pillWrap)
        pillContainer = pillWrap

        // Floating circular icon badge above the capsule
        let badgeX = (panelWidth - badgeSize) * 0.5
        let badgeY = 12 + pillHeight + 7
        let badge = NSView(frame: NSRect(x: badgeX, y: badgeY, width: badgeSize, height: badgeSize))
        badge.wantsLayer = true
        badge.layer?.cornerRadius = badgeSize * 0.5
        badge.layer?.shadowColor = NSColor.black.cgColor
        badge.layer?.shadowOpacity = 0.28
        badge.layer?.shadowRadius = 8
        badge.layer?.shadowOffset = NSSize(width: 0, height: -3)

        let iv = NSImageView(frame: NSRect(x: (badgeSize - 24) * 0.5, y: (badgeSize - 24) * 0.5, width: 24, height: 24))
        iv.imageScaling = .scaleProportionallyUpOrDown
        badge.addSubview(iv)
        iconView = iv

        root.addSubview(badge)
        badgeContainer = badge

        p.contentView = root
        panel = p
    }

    static func symbolName(for kind: String) -> String {
        switch kind {
        case "mac":
            return "laptopcomputer"
        case "airpods":
            return "airpodspro"
        case "headphones":
            return "headphones"
        case "keyboard":
            return "keyboard"
        case "mouse":
            return "computermouse"
        case "trackpad":
            return "rectangle.and.hand.point.up.left"
        case "speaker":
            return "hifispeaker"
        default:
            return "dot.radiowaves.left.and.right"
        }
    }
}

struct AccessoryPowerInfo: Equatable {
    var percent: Int = -1
    var left: Int = -1
    var right: Int = -1
    var casePercent: Int = -1
    var isCharging: Bool = false
}

final class BluetoothDevicesController: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    var onDevicesChanged: (@Sendable () -> Void)?

    private let lock = NSLock()
    private var settings = BluetoothDeviceSettings(
        showConnectHUD: true,
        lowBatteryAlertEnabled: true,
        lowBatteryThreshold: 15,
        hiddenDeviceIDs: []
    )
    private let bootTime = CFAbsoluteTimeGetCurrent()
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]
    private var notifiedLowBatteryIDs = Set<String>()
    private var lastHUDShownAt: [String: CFAbsoluteTime] = [:]
    private var lastDisconnectHUDShownAt: [String: CFAbsoluteTime] = [:]
    private var lastGATTKickAt: CFAbsoluteTime = 0
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var lastPowerNotifyAt: CFAbsoluteTime = 0

    private static let cacheTTL: CFAbsoluteTime = 5.0

    private let cbQueue = DispatchQueue(label: "dev.sgaxun.tack.bt.cb", qos: .utility)
    private let actionQueue = DispatchQueue(label: "dev.sgaxun.tack.bt.action", qos: .userInitiated)
    private let pollQueue = DispatchQueue(label: "dev.sgaxun.tack.bt.poll", qos: .utility)
    private var centralManager: CBCentralManager?
    private var activePeripherals: [UUID: CBPeripheral] = [:]
    private var gattBatteryByName: [String: Int] = [:]
    private var gattBatteryByUUID: [String: Int] = [:]
    private var pollTimer: DispatchSourceTimer?

    private var cachedDevices: [BluetoothDeviceBattery] = []
    private var hasCachedDevices = false
    private var lastRefreshAt: CFAbsoluteTime = 0
    private var refreshInFlight = false
    private var pendingForceRefresh = false

    private let deviceFetcherOverride: (() -> [BluetoothDeviceBattery])?
    private let cacheTTL: CFAbsoluteTime
    private let nowProvider: () -> CFAbsoluteTime

    @MainActor
    private lazy var hud = BluetoothHUDController()

    override convenience init() {
        self.init(
            startMonitoring: true,
            cacheTTL: Self.cacheTTL,
            nowProvider: { CFAbsoluteTimeGetCurrent() },
            deviceFetcher: nil
        )
    }

    init(
        startMonitoring: Bool,
        cacheTTL: CFAbsoluteTime = 5.0,
        nowProvider: @escaping () -> CFAbsoluteTime = { CFAbsoluteTimeGetCurrent() },
        deviceFetcher: (() -> [BluetoothDeviceBattery])? = nil
    ) {
        self.cacheTTL = cacheTTL
        self.nowProvider = nowProvider
        self.deviceFetcherOverride = deviceFetcher
        super.init()
        guard startMonitoring else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.connectNotification = IOBluetoothDevice.register(
                forConnectNotifications: self,
                selector: #selector(self.onBTDeviceConnected(_:device:))
            )
            if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
                for dev in paired where dev.isConnected() {
                    self.registerDisconnectNotification(for: dev)
                }
            }
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            if let src = IOPSNotificationCreateRunLoopSource({ rawCtx in
                guard let rawCtx else { return }
                let ctrl = Unmanaged<BluetoothDevicesController>.fromOpaque(rawCtx).takeUnretainedValue()
                ctrl.handlePowerSourceNotification()
            }, ctx)?.takeRetainedValue() {
                self.powerSourceRunLoopSource = src
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            }
        }
        cbQueue.async { [weak self] in
            guard let self else { return }
            self.centralManager = CBCentralManager(
                delegate: self,
                queue: self.cbQueue,
                options: [CBCentralManagerOptionShowPowerAlertKey: false]
            )
        }
        startPollTimer()
        refreshDevicesAsync(force: true)
    }

    deinit {
        pollTimer?.cancel()
        connectNotification?.unregister()
        for (_, note) in disconnectNotifications {
            note.unregister()
        }
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
    }

    func setSettings(_ cfg: BluetoothDeviceSettings) {
        lock.lock()
        settings = cfg
        lock.unlock()
    }

    static func devicesDiffer(_ lhs: [BluetoothDeviceBattery], _ rhs: [BluetoothDeviceBattery]) -> Bool {
        lhs != rhs
    }

    func getDevices() -> [BluetoothDeviceBattery] {
        let now = nowProvider()
        lock.lock()
        let snapshot = cachedDevices
        let needsRefresh = !hasCachedDevices || (now - lastRefreshAt) >= cacheTTL
        lock.unlock()
        if needsRefresh {
            refreshDevicesAsync()
        }
        return snapshot
    }

    func refreshDevicesAsync(force: Bool = false) {
        let now = nowProvider()
        lock.lock()
        if refreshInFlight {
            if force {
                pendingForceRefresh = true
            }
            lock.unlock()
            return
        }
        if !force && hasCachedDevices && (now - lastRefreshAt) < cacheTTL {
            lock.unlock()
            return
        }
        refreshInFlight = true
        lock.unlock()

        pollQueue.async { [weak self] in
            self?.runRefreshLoopOnPollQueue()
        }
    }

    private func runRefreshLoopOnPollQueue() {
        while true {
            _ = performRefreshOnPollQueue()
            lock.lock()
            if pendingForceRefresh {
                pendingForceRefresh = false
                lock.unlock()
                continue
            }
            refreshInFlight = false
            lock.unlock()
            return
        }
    }

    @discardableResult
    private func performRefreshOnPollQueue() -> [BluetoothDeviceBattery] {
        let fresh = deviceFetcherOverride?() ?? fetchDevicesUncached()
        let now = nowProvider()

        lock.lock()
        let changed = Self.devicesDiffer(cachedDevices, fresh)
        cachedDevices = fresh
        hasCachedDevices = true
        lastRefreshAt = now
        let notify = changed ? onDevicesChanged : nil
        lock.unlock()

        notify?()
        return fresh
    }

    private func fetchDevicesUncached() -> [BluetoothDeviceBattery] {
        var list: [BluetoothDeviceBattery] = []

        let audioInfo = Self.coreAudioOutputDevices()
        let iopsBatteries = Self.accessoryPowerSourceMap()
        let hidBatteries = Self.hidBatteryMap()
        lock.lock()
        let gattByName = gattBatteryByName
        let gattByUUID = gattBatteryByUUID
        lock.unlock()

        if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
            var seenIDs = Set<String>()
            var btList: [BluetoothDeviceBattery] = []
            for dev in paired {
                let rawAddr = dev.addressString ?? ""
                let id = Self.normalizeAddress(rawAddr)
                if id.isEmpty || !seenIDs.insert(id).inserted { continue }

                let name = (dev.nameOrAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = name.isEmpty ? id : name
                if Self.isContinuityHostDevice(name: displayName, device: dev) {
                    continue
                }
                let connected = dev.isConnected()
                let kind = Self.classifyKind(name: displayName, device: dev)

                var batt = -1
                var left = -1
                var right = -1
                var casePct = -1
                var isCharging = false
                let normName = Self.normalizeDeviceName(displayName)

                if connected {
                    // 1. Live IOKit accessory power sources (same source as macOS Batteries widget / pmset -g accps)
                    if let iops = iopsBatteries[id] ?? iopsBatteries[normName] {
                        if iops.percent >= 0 { batt = iops.percent }
                        if iops.left >= 0 { left = iops.left }
                        if iops.right >= 0 { right = iops.right }
                        if iops.casePercent >= 0 { casePct = iops.casePercent }
                        isCharging = iops.isCharging
                    }
                    // 2. IORegistry HID battery
                    if batt < 0, let hidVal = hidBatteries[id] ?? hidBatteries[normName] {
                        batt = hidVal
                    }
                    // 3. CoreBluetooth GATT Battery Service (180F / 2A19)
                    if batt < 0 {
                        if let gattVal = gattByUUID[id] ?? gattByName[normName] {
                            batt = gattVal
                        } else if let fuzzy = gattByName.first(where: { normName.contains($0.key) || $0.key.contains(normName) })?.value {
                            batt = fuzzy
                        }
                    }
                    // 4. IOBluetoothDevice KVC fallback (only fill missing fields; cached in-process)
                    if batt < 0 {
                        if let s = Self.safeBatteryInt(dev, selector: "batteryPercentSingle"), s > 0 && s <= 100 {
                            batt = s
                        }
                        if let c = Self.safeBatteryInt(dev, selector: "batteryPercentCombined"), c > 0 && c <= 100 {
                            batt = c
                        }
                    }
                    if left < 0, let l = Self.safeBatteryInt(dev, selector: "batteryPercentLeft"), l > 0 && l <= 100 {
                        left = l
                    }
                    if right < 0, let r = Self.safeBatteryInt(dev, selector: "batteryPercentRight"), r > 0 && r <= 100 {
                        right = r
                    }
                    if casePct < 0, let cs = Self.safeBatteryInt(dev, selector: "batteryPercentCase"), cs > 0 && cs <= 100 {
                        casePct = cs
                    }
                    if batt < 0 {
                        let validEar = [left, right].filter { $0 > 0 }
                        if !validEar.isEmpty {
                            batt = validEar.min() ?? -1
                        }
                    }
                }

                let matchedAudio = audioInfo.outputs.first { out in
                    let oname = Self.normalizeDeviceName(out.name)
                    return oname == normName || oname.contains(normName) || normName.contains(oname)
                }
                let isAudio = (matchedAudio != nil) || (kind == "airpods" || kind == "headphones" || kind == "speaker")
                let isCurrentOutput = matchedAudio.map { $0.id == audioInfo.defaultOutputID } ?? false

                btList.append(BluetoothDeviceBattery(
                    id: id,
                    name: displayName,
                    kind: kind,
                    connected: connected,
                    batteryPercent: batt,
                    batteryLeft: left,
                    batteryRight: right,
                    batteryCase: casePct,
                    isCharging: isCharging,
                    onACPower: false,
                    isAudioDevice: isAudio,
                    isCurrentAudioOutput: isCurrentOutput
                ))
            }

            btList.sort { lhs, rhs in
                if lhs.connected != rhs.connected {
                    return lhs.connected && !rhs.connected
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            if btList.contains(where: { $0.connected && $0.batteryPercent < 0 }) {
                let now = CFAbsoluteTimeGetCurrent()
                lock.lock()
                let shouldKick = (now - lastGATTKickAt) > 15.0
                if shouldKick {
                    lastGATTKickAt = now
                }
                lock.unlock()
                if shouldKick {
                    refreshGATTBatteries()
                }
            }
            list.append(contentsOf: btList)
        }
        return list
    }

    func connectDevice(id: String) {
        let target = Self.normalizeAddress(id)
        actionQueue.async { [weak self] in
            guard let self else { return }
            if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
               let dev = paired.first(where: { Self.normalizeAddress($0.addressString ?? "") == target }) {
                _ = dev.openConnection()
            }
            self.refreshGATTBatteries()
            self.refreshDevicesAsync(force: true)
        }
    }

    func disconnectDevice(id: String) {
        let target = Self.normalizeAddress(id)
        actionQueue.async { [weak self] in
            guard let self else { return }
            if let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
               let dev = paired.first(where: { Self.normalizeAddress($0.addressString ?? "") == target }) {
                _ = dev.closeConnection()
            }
            self.refreshDevicesAsync(force: true)
        }
    }

    func setAudioOutput(id: String) {
        let target = Self.normalizeAddress(id)
        let devices = getDevices()
        guard let dev = devices.first(where: { $0.id == target }) else { return }
        let lowerName = dev.name.lowercased()
        let audioInfo = Self.coreAudioOutputDevices()
        guard let match = audioInfo.outputs.first(where: { out in
            let oname = out.name.lowercased()
            return oname == lowerName || oname.contains(lowerName) || lowerName.contains(oname)
        }) else { return }

        var deviceID = match.id
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &deviceID)
        refreshDevicesAsync(force: true)
    }

    func previewHUD() {
        Task { @MainActor [weak self] in
            self?.hud.show(
                name: "AirPods Pro",
                kind: "airpods",
                batteryPercent: 81,
                isCharging: false,
                subtitle: "已连接",
                isWarning: false
            )
        }
    }

    @objc private func onBTDeviceConnected(_ note: IOBluetoothUserNotification?, device: IOBluetoothDevice?) {
        guard let device else { return }
        let id = Self.normalizeAddress(device.addressString ?? "")
        let name = (device.nameOrAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? id : name
        if Self.isContinuityHostDevice(name: displayName, device: device) {
            return
        }
        registerDisconnectNotification(for: device)

        refreshGATTBatteries()
        refreshDevicesAsync(force: true)

        let now = CFAbsoluteTimeGetCurrent()
        guard now - bootTime > 3.0 else { return }
        lock.lock()
        let showHUD = settings.showConnectHUD
        let hidden = Set(settings.hiddenDeviceIDs)
        let prevShown = lastHUDShownAt[id] ?? 0
        let inCooldown = (now - prevShown) < 60.0
        if showHUD && !hidden.contains(id) && !inCooldown {
            lastHUDShownAt[id] = now
        }
        lock.unlock()
        guard showHUD, !hidden.contains(id), !inCooldown else { return }

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.65) { [weak self] in
            guard let self else { return }
            let list = self.getDevices()
            let item = list.first(where: { $0.id == id })
            let kind = item?.kind ?? Self.classifyKind(name: displayName, device: device)
            let batt = item?.batteryPercent ?? -1
            let isCharging = item?.isCharging ?? false
            Task { @MainActor [weak self] in
                self?.hud.show(
                    name: item?.name ?? displayName,
                    kind: kind,
                    batteryPercent: batt,
                    isCharging: isCharging,
                    subtitle: "已连接",
                    isWarning: false
                )
            }
            self.refreshDevicesAsync(force: true)
        }
    }

    @objc private func onBTDeviceDisconnected(_ note: IOBluetoothUserNotification?, device: IOBluetoothDevice?) {
        guard let device else {
            refreshDevicesAsync(force: true)
            return
        }
        let id = Self.normalizeAddress(device.addressString ?? "")
        let name = (device.nameOrAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? id : name

        lock.lock()
        notifiedLowBatteryIDs.remove(id)
        disconnectNotifications.removeValue(forKey: id)?.unregister()
        lock.unlock()
        refreshDevicesAsync(force: true)

        guard !Self.isContinuityHostDevice(name: displayName, device: device) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - bootTime > 3.0 else { return }

        lock.lock()
        let showHUD = settings.showConnectHUD
        let hidden = Set(settings.hiddenDeviceIDs)
        let prevShown = lastDisconnectHUDShownAt[id] ?? 0
        let inCooldown = (now - prevShown) < 15.0
        if showHUD && !hidden.contains(id) && !inCooldown {
            lastDisconnectHUDShownAt[id] = now
        }
        lock.unlock()
        guard showHUD, !hidden.contains(id), !inCooldown else { return }

        let kind = Self.classifyKind(name: displayName, device: device)
        Task { @MainActor [weak self] in
            self?.hud.show(
                name: displayName,
                kind: kind,
                batteryPercent: -1,
                isCharging: false,
                subtitle: "已断开连接",
                isWarning: false,
                isDisconnected: true
            )
        }
    }

    private func registerDisconnectNotification(for device: IOBluetoothDevice) {
        let id = Self.normalizeAddress(device.addressString ?? "")
        guard !id.isEmpty else { return }
        lock.lock()
        let exists = disconnectNotifications[id] != nil
        lock.unlock()
        if exists { return }
        if let note = device.register(forDisconnectNotification: self, selector: #selector(onBTDeviceDisconnected(_:device:))) {
            lock.lock()
            disconnectNotifications[id] = note
            lock.unlock()
        }
    }

    private func startPollTimer() {
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 15.0, repeating: 60.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.refreshGATTBatteries()
            self.checkLowBatteries()
        }
        timer.resume()
        pollTimer = timer
    }

    private func checkLowBatteries() {
        lock.lock()
        let enabled = settings.lowBatteryAlertEnabled
        let threshold = settings.lowBatteryThreshold
        let hidden = Set(settings.hiddenDeviceIDs)
        lock.unlock()
        guard enabled else { return }

        let list = performRefreshOnPollQueue()
        for dev in list {
            if hidden.contains(dev.id) || !dev.connected || dev.isCharging || dev.batteryPercent < 0 {
                continue
            }
            if dev.batteryPercent <= threshold {
                lock.lock()
                let already = notifiedLowBatteryIDs.contains(dev.id)
                if !already {
                    notifiedLowBatteryIDs.insert(dev.id)
                }
                lock.unlock()
                if !already {
                    Task { @MainActor [weak self] in
                        self?.hud.show(
                            name: dev.name,
                            kind: dev.kind,
                            batteryPercent: dev.batteryPercent,
                            isCharging: false,
                            subtitle: "电量偏低 · 请及时充电",
                            isWarning: true
                        )
                    }
                    break
                }
            } else if dev.batteryPercent > threshold + 5 {
                lock.lock()
                notifiedLowBatteryIDs.remove(dev.id)
                lock.unlock()
            }
        }
    }

    private func refreshGATTBatteries() {
        cbQueue.async { [weak self] in
            guard let self, let cm = self.centralManager, cm.state == .poweredOn else { return }
            let svcUUID = CBUUID(string: "180F")
            let connected = cm.retrieveConnectedPeripherals(withServices: [svcUUID])
            for p in connected {
                self.activePeripherals[p.identifier] = p
                p.delegate = self
                if p.state == .connected {
                    p.discoverServices([svcUUID])
                } else {
                    cm.connect(p, options: nil)
                }
            }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            refreshGATTBatteries()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([CBUUID(string: "180F")])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else { return }
        let battChar = CBUUID(string: "2A19")
        for svc in services where svc.uuid == CBUUID(string: "180F") {
            peripheral.discoverCharacteristics([battChar], for: svc)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars where ch.uuid == CBUUID(string: "2A19") {
            if let cached = ch.value {
                recordGATTBattery(for: peripheral, data: cached)
            }
            if ch.properties.contains(.notify) && !ch.isNotifying {
                peripheral.setNotifyValue(true, for: ch)
            }
            if ch.properties.contains(.read) {
                peripheral.readValue(for: ch)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == CBUUID(string: "2A19") else { return }
        recordGATTBattery(for: peripheral, data: characteristic.value)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == CBUUID(string: "2A19") else { return }
        recordGATTBattery(for: peripheral, data: characteristic.value)
    }

    private func handlePowerSourceNotification() {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldNotify = (now - lastPowerNotifyAt) >= 1.0
        if shouldNotify {
            lastPowerNotifyAt = now
        }
        lock.unlock()
        guard shouldNotify else { return }
        refreshDevicesAsync(force: true)
    }

    private func recordGATTBattery(for peripheral: CBPeripheral, data: Data?) {
        guard let first = data?.first else { return }
        let pct = max(0, min(100, Int(first)))
        let pName = Self.normalizeDeviceName(peripheral.name ?? "")
        let pUUID = peripheral.identifier.uuidString.uppercased()
        lock.lock()
        if !pName.isEmpty {
            gattBatteryByName[pName] = pct
        }
        gattBatteryByUUID[pUUID] = pct
        lock.unlock()
        refreshDevicesAsync(force: true)
    }

    static func normalizeDeviceName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    private static let copyPowerSourcesByType: (@convention(c) (Int32) -> Unmanaged<CFTypeRef>?)? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let sym = dlsym(handle, "IOPSCopyPowerSourcesByType") else {
            return nil
        }
        return unsafeBitCast(sym, to: (@convention(c) (Int32) -> Unmanaged<CFTypeRef>?).self)
    }()

    private static func accessoryPowerSourceMap() -> [String: AccessoryPowerInfo] {
        guard let fn = copyPowerSourcesByType,
              let info = fn(4)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return [:]
        }
        var descriptions: [[String: Any]] = []
        descriptions.reserveCapacity(list.count)
        for ps in list {
            if let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] {
                descriptions.append(desc)
            }
        }
        return parseAccessoryPowerSources(descriptions)
    }

    static func parseAccessoryPowerSources(_ descriptions: [[String: Any]]) -> [String: AccessoryPowerInfo] {
        struct GroupBucket {
            var info = AccessoryPowerInfo()
            var primaryNames: [String] = []
            var caseNames: [String] = []
            var macIDs: [String] = []
        }

        func percentFrom(_ dict: [String: Any]) -> Int {
            guard let cur = (dict["Current Capacity"] as? NSNumber)?.intValue, cur >= 0 else { return -1 }
            let maxCap = (dict["Max Capacity"] as? NSNumber)?.intValue ?? 100
            guard maxCap > 0 else { return -1 }
            return max(0, min(100, Int((Double(cur) * 100.0 / Double(maxCap)).rounded())))
        }

        func isMACAddress(_ raw: String) -> Bool {
            let norm = normalizeAddress(raw)
            let parts = norm.split(separator: ":")
            guard parts.count == 6 else { return false }
            return parts.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isHexDigit) }
        }

        var groups: [String: GroupBucket] = [:]
        var groupOrder: [String] = []

        for desc in descriptions {
            let transport = (desc["Transport Type"] as? String ?? "").lowercased()
            guard transport.contains("bluetooth") else { continue }
            if let present = desc["Is Present"] as? NSNumber, !present.boolValue { continue }

            let rawName = desc["Name"] as? String ?? ""
            let normName = normalizeDeviceName(rawName)
            let accID = (desc["Accessory Identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let groupID = (desc["Group Identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bucketKey = !groupID.isEmpty ? "group:\(groupID)" : (!normName.isEmpty ? "name:\(normName)" : "acc:\(accID)")
            guard bucketKey != "acc:" else { continue }

            if groups[bucketKey] == nil {
                groups[bucketKey] = GroupBucket()
                groupOrder.append(bucketKey)
            }
            var bucket = groups[bucketKey]!

            let part = (desc["Part Identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let pct = percentFrom(desc)
            let charging = (desc["Is Charging"] as? NSNumber)?.boolValue ?? false

            switch part {
            case "case":
                if pct >= 0 { bucket.info.casePercent = pct }
                if !normName.isEmpty { bucket.caseNames.append(normName) }
            case "left":
                if pct >= 0 { bucket.info.left = pct }
                if charging { bucket.info.isCharging = true }
                if !normName.isEmpty { bucket.primaryNames.append(normName) }
            case "right":
                if pct >= 0 { bucket.info.right = pct }
                if charging { bucket.info.isCharging = true }
                if !normName.isEmpty { bucket.primaryNames.append(normName) }
            default:
                if pct >= 0 { bucket.info.percent = pct }
                if charging { bucket.info.isCharging = true }
                if !normName.isEmpty { bucket.primaryNames.append(normName) }
            }

            if let combinedParts = desc["Combined Parts"] as? [[String: Any]] {
                for sub in combinedParts {
                    let subPart = (sub["Part Identifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let subPct = percentFrom(sub)
                    let subCharging = (sub["Is Charging"] as? NSNumber)?.boolValue ?? false
                    switch subPart {
                    case "left":
                        if subPct >= 0 { bucket.info.left = subPct }
                        if subCharging { bucket.info.isCharging = true }
                    case "right":
                        if subPct >= 0 { bucket.info.right = subPct }
                        if subCharging { bucket.info.isCharging = true }
                    case "case":
                        if subPct >= 0 { bucket.info.casePercent = subPct }
                    default:
                        break
                    }
                }
            }

            if isMACAddress(accID) {
                bucket.macIDs.append(normalizeAddress(accID))
            }

            groups[bucketKey] = bucket
        }

        var result: [String: AccessoryPowerInfo] = [:]
        for key in groupOrder {
            guard var bucket = groups[key] else { continue }
            if bucket.info.percent < 0 {
                let validEar = [bucket.info.left, bucket.info.right].filter { $0 > 0 }
                if let minEar = validEar.min() {
                    bucket.info.percent = minEar
                }
            }
            if bucket.info.percent < 0 && bucket.info.left < 0 && bucket.info.right < 0 && bucket.info.casePercent < 0 {
                continue
            }
            let names = bucket.primaryNames.isEmpty ? bucket.caseNames : bucket.primaryNames
            for n in names where !n.isEmpty {
                result[n] = bucket.info
            }
            for mac in bucket.macIDs {
                result[mac] = bucket.info
            }
        }
        return result
    }

    private static func normalizeAddress(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: ":")
            .uppercased()
    }

    private static func safeBatteryInt(_ dev: IOBluetoothDevice, selector name: String) -> Int? {
        let sel = NSSelectorFromString(name)
        guard dev.responds(to: sel),
              let num = dev.value(forKey: name) as? NSNumber else {
            return nil
        }
        return num.intValue
    }

    private static func isContinuityHostDevice(name: String, device: IOBluetoothDevice) -> Bool {
        let major = device.deviceClassMajor
        if major == UInt32(kBluetoothDeviceClassMajorComputer) || major == UInt32(kBluetoothDeviceClassMajorPhone) {
            return true
        }
        let compact = name.lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
        let keywords = ["iphone", "ipad", "applewatch", "macbook", "macmini", "imac", "macstudio", "macpro"]
        return keywords.contains { compact.contains($0) }
    }

    private static func classifyKind(name: String, device: IOBluetoothDevice) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("trackpad") { return "trackpad" }
        if lower.contains("keyboard") || lower.contains("hhkb") || lower.contains("keychron") || lower.contains("nuphy") || lower.contains("k380") {
            return "keyboard"
        }
        if lower.contains("mouse") || lower.contains("anywhere") || lower.contains("master") || lower.contains("viper") || lower.contains("deathadder") {
            return "mouse"
        }
        if lower.contains("shokz") || lower.contains("openfit") || lower.contains("headphone") || lower.contains("buds") || lower.contains("beats") || lower.contains("sony wh") || lower.contains("sony wf") || lower.contains("bose") {
            return "headphones"
        }
        if lower.contains("speaker") || lower.contains("homepod") || lower.contains("soundlink") {
            return "speaker"
        }

        let major = device.deviceClassMajor
        let minor = device.deviceClassMinor
        if major == UInt32(kBluetoothDeviceClassMajorPeripheral) {
            let sub = minor & 0x3C
            if sub == 0x10 { return "keyboard" }
            if sub == 0x20 { return "mouse" }
            if sub == 0x24 { return "trackpad" }
        }
        if major == UInt32(kBluetoothDeviceClassMajorAudio) {
            if minor == UInt32(kBluetoothDeviceClassMinorAudioHeadphones) || minor == UInt32(kBluetoothDeviceClassMinorAudioHandsFree) || minor == 0x01 {
                return "headphones"
            }
            if minor == UInt32(kBluetoothDeviceClassMinorAudioLoudspeaker) || minor == 0x07 {
                return "speaker"
            }
            return "headphones"
        }
        return "bluetooth"
    }

    private static func localMacBattery() -> BluetoothDeviceBattery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            let type = desc[kIOPSTypeKey as String] as? String ?? ""
            if type != (kIOPSInternalBatteryType as String) { continue }
            let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
            let pct = max(0, min(100, Int((Double(cur) * 100.0 / Double(maxCap)).rounded())))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let powerSource = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
            let onAC = (powerSource == (kIOPSACPowerValue as String))
            let hostName = Host.current().localizedName ?? "Mac"
            return BluetoothDeviceBattery(
                id: "__mac_local__",
                name: hostName,
                kind: "mac",
                connected: true,
                batteryPercent: pct,
                batteryLeft: -1,
                batteryRight: -1,
                batteryCase: -1,
                isCharging: isCharging,
                onACPower: onAC,
                isAudioDevice: false,
                isCurrentAudioOutput: false
            )
        }
        return nil
    }

    private static func hidBatteryMap() -> [String: Int] {
        var result: [String: Int] = [:]
        for className in ["AppleDeviceManagementHIDEventService", "IOBluetoothHIDDriver"] {
            guard let matching = IOServiceMatching(className) else { continue }
            var iter: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iter) }
            while case let svc = IOIteratorNext(iter), svc != 0 {
                defer { IOObjectRelease(svc) }
                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let props = propsRef?.takeRetainedValue() as? [String: Any] else { continue }
                guard let pct = props["BatteryPercent"] as? Int, pct >= 0 && pct <= 100 else { continue }
                if let addr = props["DeviceAddress"] as? String {
                    result[normalizeAddress(addr)] = pct
                }
                if let prod = props["Product"] as? String {
                    let clean = normalizeDeviceName(prod)
                    if !clean.isEmpty {
                        result[clean] = pct
                    }
                }
            }
        }
        return result
    }

    private static func coreAudioOutputDevices() -> (defaultOutputID: AudioDeviceID, outputs: [(id: AudioDeviceID, name: String)]) {
        var defaultID = AudioDeviceID(0)
        var defSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defAddr, 0, nil, &defSize, &defaultID)

        var devsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devsAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return (defaultID, [])
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devsAddr, 0, nil, &dataSize, &ids) == noErr else {
            return (defaultID, [])
        }

        var outputs: [(id: AudioDeviceID, name: String)] = []
        for devID in ids {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(devID, &streamAddr, 0, nil, &streamSize) != noErr || streamSize == 0 {
                continue
            }
            var nameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var nameRef: CFString?
            var nameSize = UInt32(MemoryLayout<CFString?>.size)
            if AudioObjectGetPropertyData(devID, &nameAddr, 0, nil, &nameSize, &nameRef) == noErr,
               let cfName = nameRef {
                outputs.append((devID, cfName as String))
            }
        }
        return (defaultID, outputs)
    }
}
