import AppKit
import Carbon
import CoreBluetooth
import Foundation
import IOKit.pwr_mgt
import Security

final class BLEUnlockController: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let bleQueue = DispatchQueue(label: "dev.sgaxun.tack.ble", qos: .utility)

    private var centralManager: CBCentralManager?
    private var config = BLEConfig(
        enabled: false,
        deviceID: "",
        deviceName: "",
        lockRSSI: -80,
        unlockRSSI: -60,
        minRSSI: -90,
        lockDelaySeconds: 5,
        noSignalTimeoutSeconds: 10,
        wakeOnProximity: true,
        wakeWithoutUnlock: false,
        pauseMediaOnLock: true,
        useScreensaverToLock: false,
        turnOffDisplayOnLock: false,
        passiveMode: false
    )

    private var bluetoothState: CBManagerState = .unknown
    private var scanning = false
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var scannedDevices: [UUID: BLEDeviceInfo] = [:]
    private var activePeripheral: CBPeripheral?
    private var rssiTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var lockDelayWorkItem: DispatchWorkItem?

    private var lastRSSI: Int = 0
    private var lastSignalAt: Date?
    private var lastSignalMode: String = "Idle"
    private var proximityState: String = "idle"
    private var lastUnlockAttemptAt: Date = .distantPast
    private var pausedMediaByUs = false
    private var displaySleep = false
    private var cachedHasPassword: Bool?
    private var armedForAutoLock = false
    private var lastScreenUnlockAt: Date = .distantPast
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var wakeTimer: DispatchSourceTimer?

    var onStatusChange: (@Sendable () -> Void)?

    private static let postUnlockGraceSeconds: TimeInterval = 15.0

    private static let keychainService = "dev.sgaxun.tack.ble-unlock"
    private static let keychainAccount = "login-password"
    private static let deviceInfoServiceUUID = CBUUID(string: "180A")
    private static let manufacturerCharUUID = CBUUID(string: "2A29")
    private static let modelCharUUID = CBUUID(string: "2A24")

    override init() {
        super.init()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenWake()
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenSleep()
        }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenUnlocked()
        }
    }

    deinit {
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = unlockObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
        }
        stopWakeTimer()
        stopAllTimers()
    }

    func setConfig(_ cfg: BLEConfig) {
        var shouldStartBLE = false
        var shouldStopBLE = false
        var deviceChanged = false

        lock.lock()
        let prev = config
        config = cfg
        deviceChanged = prev.deviceID != cfg.deviceID || prev.passiveMode != cfg.passiveMode
        if cfg.enabled {
            shouldStartBLE = true
        } else if prev.enabled && !scanning {
            shouldStopBLE = true
        }
        if !cfg.enabled {
            proximityState = "idle"
            lastSignalMode = "Idle"
            armedForAutoLock = false
            lastSignalAt = nil
        } else if !prev.enabled || deviceChanged {
            armedForAutoLock = false
            lastSignalAt = nil
            lastScreenUnlockAt = Date()
        }
        lock.unlock()

        if deviceChanged || (!prev.enabled && cfg.enabled) {
            cancelLockDelay()
        }
        if deviceChanged {
            disconnectActivePeripheral()
        }
        if shouldStartBLE {
            ensureCentralManager()
            bleQueue.async { [weak self] in
                self?.reconcileMonitoring()
            }
        } else if shouldStopBLE {
            disconnectActivePeripheral()
            cancelLockDelay()
            bleQueue.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let isScanning = self.scanning
                self.lock.unlock()
                if !isScanning {
                    self.centralManager?.stopScan()
                }
            }
        }
        notifyStatusChanged()
    }

    func startScan() {
        ensureCentralManager()
        lock.lock()
        scanning = true
        lock.unlock()
        bleQueue.async { [weak self] in
            self?.beginScanningIfPoweredOn()
        }
        notifyStatusChanged()
    }

    func stopScan() {
        lock.lock()
        scanning = false
        let enabled = config.enabled
        let passive = config.passiveMode
        lock.unlock()
        bleQueue.async { [weak self] in
            guard let self else { return }
            if !enabled || !passive {
                self.centralManager?.stopScan()
            }
        }
        notifyStatusChanged()
    }

    func getScannedDevices() -> [BLEDeviceInfo] {
        lock.lock()
        let selectedID = config.deviceID
        var list = scannedDevices.values.map { dev in
            BLEDeviceInfo(
                id: dev.id,
                name: dev.name,
                rssi: dev.rssi,
                manufacturer: dev.manufacturer,
                model: dev.model,
                isSelected: dev.id == selectedID
            )
        }
        lock.unlock()

        list.sort { lhs, rhs in
            if lhs.isSelected != rhs.isSelected {
                return lhs.isSelected
            }
            if lhs.rssi != rhs.rssi {
                return lhs.rssi > rhs.rssi
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return list
    }

    func getStatus() -> BLEStatus {
        lock.lock()
        let cfg = config
        let btState = bluetoothState
        let rssi = lastRSSI
        let mode = lastSignalMode
        let prox = proximityState
        let isScanning = scanning
        let updated = Int64(lastSignalAt?.timeIntervalSince1970 ?? 0)
        lock.unlock()

        return BLEStatus(
            bluetoothState: Self.stateString(btState),
            enabled: cfg.enabled,
            deviceID: cfg.deviceID,
            deviceName: cfg.deviceName,
            rssi: rssi,
            signalMode: mode,
            proximityState: prox,
            scanning: isScanning,
            hasPassword: hasPassword(),
            lastUpdatedUnix: updated
        )
    }

    func setPassword(_ password: String) throws {
        guard let data = password.data(using: .utf8) else {
            throw NSError(domain: "BLEUnlock", code: -1, userInfo: [NSLocalizedDescriptionKey: "密码编码失败"])
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "保存密码到钥匙串失败 (\(status))"])
        }
        lock.lock()
        cachedHasPassword = true
        lock.unlock()
        notifyStatusChanged()
    }

    func clearPassword() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        lock.lock()
        cachedHasPassword = false
        lock.unlock()
        notifyStatusChanged()
    }

    func hasPassword() -> Bool {
        lock.lock()
        let cached = cachedHasPassword
        lock.unlock()
        if let cached {
            return cached
        }
        let exists = fetchPassword() != nil
        lock.lock()
        cachedHasPassword = exists
        lock.unlock()
        return exists
    }

    func lockScreenNow() {
        lock.lock()
        let cfg = config
        lock.unlock()
        performLock(cfg: cfg)
    }

    // MARK: - CoreBluetooth lifecycle

    private func ensureCentralManager() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            if self.centralManager == nil {
                self.centralManager = CBCentralManager(
                    delegate: self,
                    queue: self.bleQueue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: true]
                )
            }
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        lock.lock()
        bluetoothState = central.state
        lock.unlock()

        if central.state == .poweredOn {
            reconcileMonitoring()
        } else {
            stopAllTimers()
            cancelLockDelay()
            lock.lock()
            lastSignalMode = "Idle"
            proximityState = "idle"
            lock.unlock()
        }
        notifyStatusChanged()
    }

    private func reconcileMonitoring() {
        guard let central = centralManager, central.state == .poweredOn else { return }

        lock.lock()
        let cfg = config
        let isScanning = scanning
        lock.unlock()

        if isScanning {
            beginScanningIfPoweredOn()
        }

        guard cfg.enabled, !cfg.deviceID.isEmpty, let targetUUID = UUID(uuidString: cfg.deviceID) else {
            stopAllTimers()
            disconnectActivePeripheral()
            return
        }

        startWatchdogTimer()

        if cfg.passiveMode {
            disconnectActivePeripheral()
            beginScanningIfPoweredOn()
            return
        }

        if let active = activePeripheral, active.identifier == targetUUID {
            if active.state == .connected {
                startRSSITimer()
                return
            }
            if active.state == .connecting {
                return
            }
        }

        let known = central.retrievePeripherals(withIdentifiers: [targetUUID])
        if let peripheral = known.first ?? discoveredPeripherals[targetUUID] {
            connectPeripheral(peripheral)
        } else {
            // Passive scan until we discover the target UUID so we can connect.
            beginScanningIfPoweredOn()
        }
    }

    private func beginScanningIfPoweredOn() {
        guard let central = centralManager, central.state == .poweredOn else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func connectPeripheral(_ peripheral: CBPeripheral) {
        guard let central = centralManager, central.state == .poweredOn else { return }
        peripheral.delegate = self
        activePeripheral = peripheral
        central.connect(peripheral, options: nil)
    }

    private func disconnectActivePeripheral() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.rssiTimer?.cancel()
            self.rssiTimer = nil
            if let p = self.activePeripheral {
                self.centralManager?.cancelPeripheralConnection(p)
            }
            self.activePeripheral = nil
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue
        if rssiVal == 127 || rssiVal > 0 {
            return
        }

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let resolvedName = resolveDeviceName(peripheral: peripheral, advName: advName)

        lock.lock()
        discoveredPeripherals[peripheral.identifier] = peripheral
        let existing = scannedDevices[peripheral.identifier]
        let cfg = config
        let isScanning = scanning
        scannedDevices[peripheral.identifier] = BLEDeviceInfo(
            id: peripheral.identifier.uuidString,
            name: resolvedName != "未知蓝牙设备" ? resolvedName : (existing?.name ?? resolvedName),
            rssi: rssiVal,
            manufacturer: existing?.manufacturer ?? "",
            model: existing?.model ?? "",
            isSelected: peripheral.identifier.uuidString == cfg.deviceID
        )
        lock.unlock()

        if cfg.enabled && peripheral.identifier.uuidString == cfg.deviceID {
            if cfg.passiveMode {
                handleRSSISample(rssiVal, mode: "Passive")
            } else if activePeripheral?.state != .connected && activePeripheral?.state != .connecting {
                connectPeripheral(peripheral)
                handleRSSISample(rssiVal, mode: "Passive")
            }
        }

        if isScanning {
            notifyStatusChanged()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([Self.deviceInfoServiceUUID])
        startRSSITimer()
        peripheral.readRSSI()
        lock.lock()
        if !scanning && !config.passiveMode {
            central.stopScan()
        }
        lock.unlock()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        // Fallback to passive scan when active connection fails.
        lock.lock()
        let shouldPassive = config.enabled && peripheral.identifier.uuidString == config.deviceID
        lock.unlock()
        if shouldPassive {
            beginScanningIfPoweredOn()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        rssiTimer?.cancel()
        rssiTimer = nil
        lock.lock()
        let enabled = config.enabled
        let isTarget = peripheral.identifier.uuidString == config.deviceID
        let passive = config.passiveMode
        lock.unlock()
        if enabled && isTarget && !passive {
            central.connect(peripheral, options: nil)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else { return }
        for service in services where service.uuid == Self.deviceInfoServiceUUID {
            peripheral.discoverCharacteristics([Self.manufacturerCharUUID, Self.modelCharUUID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars where ch.uuid == Self.manufacturerCharUUID || ch.uuid == Self.modelCharUUID {
            peripheral.readValue(for: ch)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value,
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return
        }
        lock.lock()
        if let existing = scannedDevices[peripheral.identifier] {
            let mfg = characteristic.uuid == Self.manufacturerCharUUID ? text : existing.manufacturer
            let mdl = characteristic.uuid == Self.modelCharUUID ? text : existing.model
            scannedDevices[peripheral.identifier] = BLEDeviceInfo(
                id: existing.id,
                name: existing.name,
                rssi: existing.rssi,
                manufacturer: mfg,
                model: mdl,
                isSelected: existing.isSelected
            )
        }
        lock.unlock()
        notifyStatusChanged()
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let rssiVal = RSSI.intValue
        if rssiVal == 127 || rssiVal > 0 {
            return
        }
        handleRSSISample(rssiVal, mode: "Active")
    }

    // MARK: - Proximity state machine

    private func startRSSITimer() {
        rssiTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self, let p = self.activePeripheral, p.state == .connected else { return }
            p.readRSSI()
        }
        timer.resume()
        rssiTimer = timer
    }

    private func startWatchdogTimer() {
        if watchdogTimer != nil { return }
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            self?.checkSignalTimeout()
        }
        timer.resume()
        watchdogTimer = timer
    }

    private func stopAllTimers() {
        rssiTimer?.cancel()
        rssiTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    private func handleRSSISample(_ rssi: Int, mode: String) {
        lock.lock()
        let cfg = config
        if rssi < cfg.minRSSI {
            lock.unlock()
            return
        }
        lastRSSI = rssi
        lastSignalAt = Date()
        lastSignalMode = mode
        if let existing = scannedDevices[UUID(uuidString: cfg.deviceID) ?? UUID()] {
            scannedDevices[UUID(uuidString: cfg.deviceID) ?? UUID()] = BLEDeviceInfo(
                id: existing.id,
                name: existing.name,
                rssi: rssi,
                manufacturer: existing.manufacturer,
                model: existing.model,
                isSelected: true
            )
        }
        lock.unlock()

        guard cfg.enabled else {
            notifyStatusChanged()
            return
        }

        let locked = Self.isScreenLocked()
        if locked {
            cancelLockDelay()
            if rssi >= cfg.unlockRSSI {
                lock.lock()
                proximityState = "near"
                let elapsed = Date().timeIntervalSince(lastUnlockAttemptAt)
                if elapsed >= 2.5 {
                    lastUnlockAttemptAt = Date()
                    lock.unlock()
                    performUnlock(cfg: cfg)
                } else {
                    lock.unlock()
                }
            } else {
                lock.lock()
                proximityState = rssi <= cfg.lockRSSI ? "far" : "near"
                lock.unlock()
            }
        } else {
            if rssi <= cfg.lockRSSI {
                lock.lock()
                proximityState = "far"
                let armed = armedForAutoLock
                let unlockedAt = lastScreenUnlockAt
                lock.unlock()
                if armed && Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds {
                    scheduleLockDelay(seconds: cfg.lockDelaySeconds, cfg: cfg)
                }
            } else {
                lock.lock()
                proximityState = "near"
                armedForAutoLock = true
                lock.unlock()
                cancelLockDelay()
            }
        }
        notifyStatusChanged()
    }

    private func checkSignalTimeout() {
        lock.lock()
        let cfg = config
        let lastAt = lastSignalAt
        let armed = armedForAutoLock
        let unlockedAt = lastScreenUnlockAt
        lock.unlock()

        guard cfg.enabled, !cfg.deviceID.isEmpty else { return }
        guard armed else { return }
        guard Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds else { return }
        guard !Self.isScreenLocked() else { return }
        guard let lastAt else { return }

        if Date().timeIntervalSince(lastAt) >= TimeInterval(cfg.noSignalTimeoutSeconds) {
            lock.lock()
            proximityState = "away"
            lastSignalMode = "Timeout"
            armedForAutoLock = false
            lastSignalAt = nil
            lock.unlock()
            performLock(cfg: cfg)
            notifyStatusChanged()
        }
    }

    private func scheduleLockDelay(seconds: Int, cfg: BLEConfig) {
        lock.lock()
        if lockDelayWorkItem != nil {
            lock.unlock()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.lockDelayWorkItem = nil
            let currentCfg = self.config
            let currentRSSI = self.lastRSSI
            let armed = self.armedForAutoLock
            let unlockedAt = self.lastScreenUnlockAt
            self.lock.unlock()
            guard currentCfg.enabled, armed,
                  Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds,
                  !Self.isScreenLocked() else { return }
            if currentRSSI <= currentCfg.lockRSSI {
                self.performLock(cfg: currentCfg)
            }
        }
        lockDelayWorkItem = item
        lock.unlock()
        bleQueue.asyncAfter(deadline: .now() + .seconds(max(1, seconds)), execute: item)
    }

    private func cancelLockDelay() {
        lock.lock()
        lockDelayWorkItem?.cancel()
        lockDelayWorkItem = nil
        lock.unlock()
    }

    private func handleScreenSleep() {
        lock.lock()
        displaySleep = true
        lock.unlock()
    }

    private func handleScreenUnlocked() {
        cancelLockDelay()
        lock.lock()
        lastScreenUnlockAt = Date()
        armedForAutoLock = false
        lastSignalAt = nil
        let cfg = config
        lock.unlock()

        if cfg.enabled {
            bleQueue.async { [weak self] in
                self?.reconcileMonitoring()
            }
        }
        notifyStatusChanged()
    }

    private func handleScreenWake() {
        stopWakeTimer()
        lock.lock()
        displaySleep = false
        let cfg = config
        let isNear = proximityState == "near"
        lock.unlock()

        if cfg.enabled {
            bleQueue.async { [weak self] in
                self?.reconcileMonitoring()
            }
            if isNear && Self.isScreenLocked() {
                tryUnlockScreen(cfg: cfg)
            }
        }
    }

    private func stopWakeTimer() {
        lock.lock()
        wakeTimer?.cancel()
        wakeTimer = nil
        lock.unlock()
    }

    private func startWakeRetryTimer() {
        lock.lock()
        if wakeTimer != nil {
            lock.unlock()
            return
        }
        var attempts = 0
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            attempts += 1
            if attempts > 10 || CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
                self.stopWakeTimer()
                return
            }
            Self.wakeDisplay()
        }
        wakeTimer = timer
        lock.unlock()
        timer.resume()
    }

    // MARK: - Lock / Unlock / Media / Wake

    private func performLock(cfg: BLEConfig) {
        if Self.isScreenLocked() { return }
        cancelLockDelay()
        lock.lock()
        armedForAutoLock = false
        lastSignalAt = nil
        lock.unlock()

        if cfg.pauseMediaOnLock {
            pauseNowPlayingIfNeeded()
        }

        DispatchQueue.main.async {
            if cfg.useScreensaverToLock {
                let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                Self.lockScreenImmediate()
            }

            if cfg.turnOffDisplayOnLock {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let task = Process()
                    task.launchPath = "/usr/bin/pmset"
                    task.arguments = ["displaysleepnow"]
                    try? task.run()
                }
            }
        }
    }

    private func performUnlock(cfg: BLEConfig) {
        lock.lock()
        let isAsleep = displaySleep || (CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        lock.unlock()

        if isAsleep && cfg.wakeOnProximity {
            Self.wakeDisplay()
            startWakeRetryTimer()
            return
        }
        tryUnlockScreen(cfg: cfg)
    }

    private func tryUnlockScreen(cfg: BLEConfig) {
        if cfg.useScreensaverToLock {
            let src = CGEventSource(stateID: .hidSystemState)
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: false)?.post(tap: .cghidEventTap)
        }

        guard !cfg.wakeWithoutUnlock else { return }
        guard let password = fetchPassword(), !password.isEmpty else { return }

        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard Self.isScreenLocked() else { return }
            Self.typePasswordAndReturn(password)
            if let self, self.pausedMediaByUs {
                self.pausedMediaByUs = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    Self.sendMediaRemoteCommand(0) // MRMediaRemoteCommandPlay
                }
            }
        }
    }

    private func pauseNowPlayingIfNeeded() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY),
              let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else {
            return
        }
        typealias IsPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
        let fn = unsafeBitCast(sym, to: IsPlayingFn.self)
        fn(DispatchQueue.main) { [weak self] isPlaying in
            if isPlaying {
                self?.pausedMediaByUs = true
                Self.sendMediaRemoteCommand(1) // MRMediaRemoteCommandPause
            }
        }
    }

    private static func sendMediaRemoteCommand(_ command: UInt32) {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        guard let handle = dlopen(path, RTLD_LAZY),
              let sym = dlsym(handle, "MRMediaRemoteSendCommand") else {
            return
        }
        typealias SendCmdFn = @convention(c) (UInt32, UnsafeRawPointer?) -> Bool
        let fn = unsafeBitCast(sym, to: SendCmdFn.self)
        _ = fn(command, nil)
    }

    private static func lockScreenImmediate() {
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
            down.flags = [.maskControl, .maskCommand]
            up.flags = [.maskControl, .maskCommand]
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func wakeDisplay() {
        var assertionID: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity(
            "Tack BLE proximity wake" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        )
    }

    private static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
            return locked
        }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? Int {
            return lockedNum == 1
        }
        return false
    }

    private static func typePasswordAndReturn(_ password: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        // Send 20 UTF-16 code units per keyboard event (CGEvent unicode limit, matching BLEUnlock).
        let perEvent = 20
        let utf16 = Array(password.utf16)
        var offset = 0
        while offset < utf16.count {
            let len = min(perEvent, utf16.count - offset)
            let buffer = UnsafeMutablePointer<UniChar>.allocate(capacity: len)
            for i in 0..<len {
                buffer[i] = utf16[offset + i]
            }
            if let press = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: true) {
                press.keyboardSetUnicodeString(stringLength: len, unicodeString: buffer)
                press.post(tap: .cghidEventTap)
            }
            CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: false)?.post(tap: .cghidEventTap)
            buffer.deallocate()
            offset += len
        }
        // Return key
        CGEvent(keyboardEventSource: src, virtualKey: 52, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: src, virtualKey: 52, keyDown: false)?.post(tap: .cghidEventTap)
    }

    private func fetchPassword() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func resolveDeviceName(peripheral: CBPeripheral, advName: String?) -> String {
        if let name = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let adv = advName?.trimmingCharacters(in: .whitespacesAndNewlines), !adv.isEmpty {
            return adv
        }
        return "未知蓝牙设备"
    }

    private static func stateString(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "poweredOn"
        case .poweredOff: return "poweredOff"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        default: return "unknown"
        }
    }

    private func notifyStatusChanged() {
        onStatusChange?()
    }
}
