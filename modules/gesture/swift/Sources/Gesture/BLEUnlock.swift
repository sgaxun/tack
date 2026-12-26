import AppKit
import Carbon
import CoreBluetooth
import CoreLocation
import CoreWLAN
import Foundation
import IOKit.pwr_mgt
import Security

internal struct BLEMultiDeviceTracker {
    private(set) var seenNearInSession: Set<String> = []
    private(set) var stationaryAtLock: Set<String> = []

    mutating func resetSession() {
        seenNearInSession.removeAll()
        stationaryAtLock.removeAll()
    }

    mutating func clearStationary(id: String) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !key.isEmpty {
            stationaryAtLock.remove(key)
        }
    }

    mutating func pruneTimedOutStationary(
        signals: [String: (rssi: Int, at: Date, mode: String)],
        now: Date,
        timeoutSec: Int
    ) {
        let window = TimeInterval(max(1, timeoutSec))
        stationaryAtLock = stationaryAtLock.filter { key in
            guard let sig = signals[key] else { return false }
            return now.timeIntervalSince(sig.at) < window
        }
    }

    mutating func recordSample(id: String, rssi: Int, lockRSSI: Int, unlockRSSI: Int, isLocked: Bool) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        if !isLocked {
            if rssi > lockRSSI {
                seenNearInSession.insert(key)
            }
        } else {
            if rssi <= lockRSSI || rssi < unlockRSSI - 8 {
                stationaryAtLock.remove(key)
            }
        }
    }

    func canUnlock(deviceID: String, rssi: Int, unlockRSSI: Int) -> Bool {
        let key = deviceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, rssi >= unlockRSSI else { return false }
        return !stationaryAtLock.contains(key)
    }

    func isAwayOrFar(
        id: String,
        signals: [String: (rssi: Int, at: Date, mode: String)],
        now: Date,
        lockRSSI: Int,
        timeoutSec: Int
    ) -> Bool {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let sig = signals[key] else { return true }
        let window = TimeInterval(max(1, timeoutSec))
        if now.timeIntervalSince(sig.at) >= window {
            return true
        }
        return sig.rssi <= lockRSSI
    }

    func shouldLock(
        mode: String,
        primaryID: String,
        targetIDs: [String],
        signals: [String: (rssi: Int, at: Date, mode: String)],
        now: Date,
        lockRSSI: Int,
        timeoutSec: Int
    ) -> Bool {
        let targets = targetIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        guard !targets.isEmpty else { return false }

        switch mode {
        case "primary_only":
            let pKey = primaryID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !pKey.isEmpty {
                return isAwayOrFar(id: pKey, signals: signals, now: now, lockRSSI: lockRSSI, timeoutSec: timeoutSec)
            }
            return targets.allSatisfy { isAwayOrFar(id: $0, signals: signals, now: now, lockRSSI: lockRSSI, timeoutSec: timeoutSec) }
        case "all_away":
            return targets.allSatisfy { isAwayOrFar(id: $0, signals: signals, now: now, lockRSSI: lockRSSI, timeoutSec: timeoutSec) }
        default: // "any_present"
            let monitored = targets.filter { seenNearInSession.contains($0) }
            let activeSet = monitored.isEmpty ? targets : monitored
            return activeSet.contains { isAwayOrFar(id: $0, signals: signals, now: now, lockRSSI: lockRSSI, timeoutSec: timeoutSec) }
        }
    }

    mutating func markLocked(
        targetIDs: [String],
        signals: [String: (rssi: Int, at: Date, mode: String)],
        now: Date,
        lockRSSI: Int,
        unlockRSSI: Int,
        timeoutSec: Int
    ) {
        stationaryAtLock.removeAll()
        let targets = targetIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        guard targets.count > 1 else { return }
        let window = TimeInterval(max(1, timeoutSec))
        for key in targets {
            guard let sig = signals[key], now.timeIntervalSince(sig.at) < window else { continue }
            // Only mark devices genuinely sitting near/on the desk (>= unlockRSSI) as stationary.
            if sig.rssi >= unlockRSSI {
                stationaryAtLock.insert(key)
            }
        }
        if stationaryAtLock.count >= targets.count {
            stationaryAtLock.removeAll()
        }
    }
}

internal struct BLEScanCache<Peripheral> {
    static var maxEntries: Int { 64 }
    private(set) var peripherals: [UUID: Peripheral] = [:]
    private(set) var devices: [UUID: BLEDeviceInfo] = [:]
    private var seenSeq: [UUID: UInt64] = [:]
    private var nextSeq: UInt64 = 0

    @discardableResult
    mutating func recordDiscovery(
        id: UUID,
        peripheral: Peripheral,
        name: String,
        rssi: Int,
        selectedDeviceID: String,
        scanning: Bool,
        targetUUIDs: Set<UUID>
    ) -> Bool {
        let isTarget = targetUUIDs.contains(id)
        if !scanning && !isTarget {
            return false
        }
        if devices[id] == nil && devices.count >= Self.maxEntries {
            evictOneNonTarget(targetUUIDs: targetUUIDs)
        }
        nextSeq &+= 1
        seenSeq[id] = nextSeq
        peripherals[id] = peripheral
        let existing = devices[id]
        devices[id] = BLEDeviceInfo(
            id: id.uuidString,
            name: name != "未知蓝牙设备" ? name : (existing?.name ?? name),
            rssi: rssi,
            manufacturer: existing?.manufacturer ?? "",
            model: existing?.model ?? "",
            isSelected: id.uuidString == selectedDeviceID
        )
        return true
    }

    mutating func updateRSSI(id: UUID, rssi: Int) {
        guard let existing = devices[id] else { return }
        devices[id] = BLEDeviceInfo(
            id: existing.id,
            name: existing.name,
            rssi: rssi,
            manufacturer: existing.manufacturer,
            model: existing.model,
            isSelected: existing.isSelected
        )
    }

    mutating func updateMetadata(id: UUID, manufacturer: String?, model: String?) {
        guard let existing = devices[id] else { return }
        devices[id] = BLEDeviceInfo(
            id: existing.id,
            name: existing.name,
            rssi: existing.rssi,
            manufacturer: manufacturer ?? existing.manufacturer,
            model: model ?? existing.model,
            isSelected: existing.isSelected
        )
    }

    mutating func pruneNonTargets(targetUUIDs: Set<UUID>) {
        peripherals = peripherals.filter { targetUUIDs.contains($0.key) }
        devices = devices.filter { targetUUIDs.contains($0.key) }
        seenSeq = seenSeq.filter { targetUUIDs.contains($0.key) }
    }

    private mutating func evictOneNonTarget(targetUUIDs: Set<UUID>) {
        var victim: UUID?
        var victimRSSI = Int.max
        var victimSeq = UInt64.max
        for (id, info) in devices where !targetUUIDs.contains(id) {
            let seq = seenSeq[id] ?? 0
            if victim == nil || info.rssi < victimRSSI || (info.rssi == victimRSSI && seq < victimSeq) {
                victim = id
                victimRSSI = info.rssi
                victimSeq = seq
            }
        }
        if let victim {
            peripherals.removeValue(forKey: victim)
            devices.removeValue(forKey: victim)
            seenSeq.removeValue(forKey: victim)
        }
    }
}

final class BLEUnlockController: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, CLLocationManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let bleQueue = DispatchQueue(label: "dev.sgaxun.tack.ble", qos: .utility)

    private var centralManager: CBCentralManager?
    private var locationManager: CLLocationManager?
    private var config = BLEConfig(
        enabled: false,
        deviceID: "",
        deviceName: "",
        extraDeviceIDs: [],
        extraDeviceNames: [],
        multiDeviceLockMode: "any_present",
        safeWiFiSSIDs: [],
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
    private var targetUUIDs: Set<UUID> = []
    private var scanCache = BLEScanCache<CBPeripheral>()
    private var activePeripheral: CBPeripheral?
    private var activePeripherals: [UUID: CBPeripheral] = [:]
    private var deviceSignals: [String: (rssi: Int, at: Date, mode: String)] = [:]
    private var multiTracker = BLEMultiDeviceTracker()
    private var cachedWiFiSSID: String = ""
    private var cachedWiFiAt: Date = .distantPast
    private var rssiTimer: DispatchSourceTimer?
    private var currentRSSIInterval: TimeInterval = 1.0
    private var watchdogTimer: DispatchSourceTimer?
    private var lockDelayWorkItem: DispatchWorkItem?

    private var lastRSSI: Int = 0
    private var lastSignalAt: Date?
    private var lastSignalMode: String = "Idle"
    private var proximityState: String = "idle"
    private var lastUnlockAttemptAt: Date = .distantPast
    private var pausedMediaByUs = false
    private var displaySleep = false
    private var cachedScreenLocked = false
    private var cachedHasPassword: Bool?
    private var armedForAutoLock = false
    private var lastScreenUnlockAt: Date = .distantPast
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var lockObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var wakeTimer: DispatchSourceTimer?

    var onStatusChange: (@Sendable () -> Void)?

    private static let postUnlockGraceSeconds: TimeInterval = 15.0

    private static let loginFrameworkPath = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
    private static let keychainService = "dev.sgaxun.tack.ble-unlock"
    private static let keychainAccount = "login-password"
    private static let deviceInfoServiceUUID = CBUUID(string: "180A")
    private static let manufacturerCharUUID = CBUUID(string: "2A29")
    private static let modelCharUUID = CBUUID(string: "2A24")

    override init() {
        cachedScreenLocked = Self.isScreenLocked()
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
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenLocked()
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
        if let obs = lockObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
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
        targetUUIDs = Self.computeTargetUUIDs(cfg: cfg)
        deviceChanged = prev.deviceID != cfg.deviceID ||
            prev.extraDeviceIDs != cfg.extraDeviceIDs ||
            prev.multiDeviceLockMode != cfg.multiDeviceLockMode ||
            prev.passiveMode != cfg.passiveMode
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
            deviceSignals.removeAll()
            multiTracker.resetSession()
        } else if !prev.enabled || deviceChanged {
            armedForAutoLock = false
            lastSignalAt = nil
            deviceSignals.removeAll()
            multiTracker.resetSession()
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
        scanCache.pruneNonTargets(targetUUIDs: targetUUIDs)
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

    var isScanning: Bool {
        lock.lock()
        let s = scanning
        lock.unlock()
        return s
    }

    var statusSummaryKey: String {
        lock.lock()
        let key = "\(config.enabled)|\(config.deviceID)|\(bluetoothState.rawValue)|\(proximityState)|\(lastSignalMode)|\(cachedScreenLocked)|\(cachedHasPassword ?? false)"
        lock.unlock()
        return key
    }

    internal var isScreenLockedCached: Bool {
        lock.lock()
        let locked = cachedScreenLocked
        lock.unlock()
        return locked
    }

    func getScannedDevices() -> [BLEDeviceInfo] {
        lock.lock()
        let selectedID = config.deviceID
        var list = scanCache.devices.values.map { dev in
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
        performLock(cfg: cfg, manual: true)
    }

    func locationAuthStatus() -> String {
        let status: CLAuthorizationStatus
        if let mgr = locationManager {
            status = mgr.authorizationStatus
        } else {
            status = CLLocationManager().authorizationStatus
        }
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            return "authorized"
        case .denied:
            return "denied"
        case .restricted:
            return "restricted"
        default:
            return "not_determined"
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        lock.lock()
        cachedWiFiAt = .distantPast
        lock.unlock()
        notifyStatusChanged()
    }

    func currentWiFiSSID(forceRefresh: Bool = false) -> String {
        lock.lock()
        if !forceRefresh && Date().timeIntervalSince(cachedWiFiAt) < 15 {
            let ssid = cachedWiFiSSID
            lock.unlock()
            return ssid
        }
        lock.unlock()

        var resolved = ""
        if let iface = CWWiFiClient.shared().interface(), let ssid = iface.ssid(), !ssid.isEmpty, ssid != "<redacted>" {
            resolved = ssid
        }
        if resolved.isEmpty {
            resolved = Self.readSSIDViaNetworksetup()
        }

        lock.lock()
        cachedWiFiSSID = resolved
        cachedWiFiAt = Date()
        lock.unlock()
        return resolved
    }

    private func isInSafeWiFiZone(cfg: BLEConfig) -> Bool {
        guard !cfg.safeWiFiSSIDs.isEmpty else { return false }
        let current = currentWiFiSSID().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return false }
        return cfg.safeWiFiSSIDs.contains { $0.caseInsensitiveCompare(current) == .orderedSame }
    }

    private static func readSSIDViaNetworksetup() -> String {
        let portsTask = Process()
        portsTask.launchPath = "/usr/sbin/networksetup"
        portsTask.arguments = ["-listallhardwareports"]
        let portsPipe = Pipe()
        portsTask.standardOutput = portsPipe
        portsTask.standardError = FileHandle.nullDevice
        guard (try? portsTask.run()) != nil else { return "" }
        let portsData = portsPipe.fileHandleForReading.readDataToEndOfFile()
        portsTask.waitUntilExit()
        guard let portsOut = String(data: portsData, encoding: .utf8) else { return "" }

        var wifiDev = ""
        let lines = portsOut.components(separatedBy: .newlines)
        var inWiFi = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Hardware Port:") {
                inWiFi = trimmed.localizedCaseInsensitiveContains("Wi-Fi") || trimmed.localizedCaseInsensitiveContains("AirPort")
            } else if inWiFi && trimmed.hasPrefix("Device:") {
                wifiDev = trimmed.replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard !wifiDev.isEmpty else { return "" }

        let ssidTask = Process()
        ssidTask.launchPath = "/usr/sbin/networksetup"
        ssidTask.arguments = ["-getairportnetwork", wifiDev]
        let ssidPipe = Pipe()
        ssidTask.standardOutput = ssidPipe
        ssidTask.standardError = FileHandle.nullDevice
        guard (try? ssidTask.run()) != nil else { return "" }
        let ssidData = ssidPipe.fileHandleForReading.readDataToEndOfFile()
        ssidTask.waitUntilExit()
        guard let ssidOut = String(data: ssidData, encoding: .utf8) else { return "" }
        if let range = ssidOut.range(of: "Current Wi-Fi Network: ") {
            let name = String(ssidOut[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name != "<redacted>" {
                return name
            }
        }
        return ""
    }

    private static func computeTargetUUIDs(cfg: BLEConfig) -> Set<UUID> {
        var set = Set<UUID>()
        for raw in [cfg.deviceID] + cfg.extraDeviceIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let uuid = UUID(uuidString: trimmed) {
                set.insert(uuid)
            }
        }
        return set
    }

    private func targetDeviceIDs(cfg: BLEConfig) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for raw in [cfg.deviceID] + cfg.extraDeviceIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            if !trimmed.isEmpty && !seen.contains(key) {
                seen.insert(key)
                ids.append(trimmed)
            }
        }
        return ids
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

        let targetIDs = targetDeviceIDs(cfg: cfg)
        let targetUUIDs = targetIDs.compactMap { UUID(uuidString: $0) }
        guard cfg.enabled, !targetUUIDs.isEmpty else {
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

        var missingUUIDs: [UUID] = []
        for uuid in targetUUIDs {
            if let existing = activePeripherals[uuid] {
                if existing.state == .connected {
                    startRSSITimer()
                    continue
                }
                if existing.state == .connecting {
                    continue
                }
            }
            let known = central.retrievePeripherals(withIdentifiers: [uuid])
            lock.lock()
            let cachedPeripheral = scanCache.peripherals[uuid]
            lock.unlock()
            if let peripheral = known.first ?? cachedPeripheral {
                connectPeripheral(peripheral)
            } else {
                missingUUIDs.append(uuid)
            }
        }
        if !missingUUIDs.isEmpty {
            // Passive scan until we discover remaining target UUIDs so we can connect.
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
        activePeripherals[peripheral.identifier] = peripheral
        central.connect(peripheral, options: nil)
    }

    private func disconnectActivePeripheral() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.rssiTimer?.cancel()
            self.rssiTimer = nil
            var seen = Set<UUID>()
            if let p = self.activePeripheral {
                seen.insert(p.identifier)
                self.centralManager?.cancelPeripheralConnection(p)
            }
            for (id, p) in self.activePeripherals where !seen.contains(id) {
                self.centralManager?.cancelPeripheralConnection(p)
            }
            self.activePeripheral = nil
            self.activePeripherals.removeAll()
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

        lock.lock()
        let isScanning = scanning
        let isTarget = targetUUIDs.contains(peripheral.identifier)
        if !isScanning && !isTarget {
            lock.unlock()
            return
        }
        let cfg = config
        let targetsSnapshot = targetUUIDs
        lock.unlock()

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let resolvedName = resolveDeviceName(peripheral: peripheral, advName: advName)

        lock.lock()
        _ = scanCache.recordDiscovery(
            id: peripheral.identifier,
            peripheral: peripheral,
            name: resolvedName,
            rssi: rssiVal,
            selectedDeviceID: cfg.deviceID,
            scanning: scanning,
            targetUUIDs: targetsSnapshot
        )
        lock.unlock()

        if cfg.enabled && isTarget {
            if cfg.passiveMode {
                handleRSSISample(rssiVal, deviceID: peripheral.identifier.uuidString, mode: "Passive")
            } else {
                let state = activePeripherals[peripheral.identifier]?.state
                if state != .connected && state != .connecting {
                    connectPeripheral(peripheral)
                }
                handleRSSISample(rssiVal, deviceID: peripheral.identifier.uuidString, mode: "Passive")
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
        let targets = targetDeviceIDs(cfg: config).compactMap { UUID(uuidString: $0) }
        let allConnected = !targets.isEmpty && targets.allSatisfy { activePeripherals[$0]?.state == .connected }
        if !scanning && !config.passiveMode && allConnected {
            central.stopScan()
        }
        lock.unlock()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        // Fallback to passive scan when active connection fails.
        lock.lock()
        let isTarget = targetDeviceIDs(cfg: config).contains {
            $0.caseInsensitiveCompare(peripheral.identifier.uuidString) == .orderedSame
        }
        let shouldPassive = config.enabled && isTarget
        lock.unlock()
        if shouldPassive {
            beginScanningIfPoweredOn()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        lock.lock()
        multiTracker.clearStationary(id: peripheral.identifier.uuidString)
        let anyConnected = activePeripherals.values.contains { $0.identifier != peripheral.identifier && $0.state == .connected }
        let enabled = config.enabled
        let isTarget = targetDeviceIDs(cfg: config).contains {
            $0.caseInsensitiveCompare(peripheral.identifier.uuidString) == .orderedSame
        }
        let passive = config.passiveMode
        lock.unlock()
        if !anyConnected {
            rssiTimer?.cancel()
            rssiTimer = nil
        }
        if enabled && isTarget {
            if !passive {
                central.connect(peripheral, options: nil)
            }
            beginScanningIfPoweredOn()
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
        scanCache.updateMetadata(
            id: peripheral.identifier,
            manufacturer: characteristic.uuid == Self.manufacturerCharUUID ? text : nil,
            model: characteristic.uuid == Self.modelCharUUID ? text : nil
        )
        lock.unlock()
        notifyStatusChanged()
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        let rssiVal = RSSI.intValue
        if rssiVal == 127 || rssiVal > 0 {
            return
        }
        handleRSSISample(rssiVal, deviceID: peripheral.identifier.uuidString, mode: "Active")
    }

    // MARK: - Proximity state machine

    internal static func desiredRSSIPollInterval(
        screenLocked: Bool,
        hasSignal: Bool,
        rssi: Int,
        lockRSSI: Int,
        inSafeWiFiZone: Bool
    ) -> TimeInterval {
        if screenLocked || !hasSignal {
            return 1.0
        }
        if inSafeWiFiZone || rssi > lockRSSI + 15 {
            return 3.0
        }
        return 1.0
    }

    private func computeDesiredRSSIInterval() -> TimeInterval {
        lock.lock()
        let cfg = config
        let locked = cachedScreenLocked
        let hasSignal = lastSignalAt != nil
        let rssi = lastRSSI
        lock.unlock()
        let safeWiFi = !locked && !cfg.safeWiFiSSIDs.isEmpty && isInSafeWiFiZone(cfg: cfg)
        return Self.desiredRSSIPollInterval(
            screenLocked: locked,
            hasSignal: hasSignal,
            rssi: rssi,
            lockRSSI: cfg.lockRSSI,
            inSafeWiFiZone: safeWiFi
        )
    }

    private func startRSSITimer() {
        let desired = computeDesiredRSSIInterval()
        if let timer = rssiTimer {
            if currentRSSIInterval != desired {
                currentRSSIInterval = desired
                timer.schedule(deadline: .now() + desired, repeating: desired)
            }
            return
        }
        currentRSSIInterval = desired
        let timer = DispatchSource.makeTimerSource(queue: bleQueue)
        timer.schedule(deadline: .now() + desired, repeating: desired)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            for p in self.activePeripherals.values where p.state == .connected {
                p.readRSSI()
            }
        }
        timer.resume()
        rssiTimer = timer
    }

    private func updateRSSITimerCadence() {
        guard let timer = rssiTimer else { return }
        let desired = computeDesiredRSSIInterval()
        if currentRSSIInterval != desired {
            currentRSSIInterval = desired
            timer.schedule(deadline: .now() + desired, repeating: desired)
        }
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

    private func handleRSSISample(_ rawRSSI: Int, deviceID: String, mode: String) {
        lock.lock()
        let cfg = config
        if rawRSSI < cfg.minRSSI {
            lock.unlock()
            return
        }
        let now = Date()
        let key = deviceID.lowercased()
        deviceSignals[key] = (rssi: rawRSSI, at: now, mode: mode)

        if let uuid = UUID(uuidString: deviceID) {
            scanCache.updateRSSI(id: uuid, rssi: rawRSSI)
        }

        // Compute best RSSI across all configured beacons within the signal timeout window.
        let targets = Set(targetDeviceIDs(cfg: cfg).map { $0.lowercased() })
        let window = TimeInterval(max(1, cfg.noSignalTimeoutSeconds))
        var bestRSSI = rawRSSI
        var bestMode = mode
        var hasBest = false
        for (id, sig) in deviceSignals where targets.contains(id) && now.timeIntervalSince(sig.at) <= window {
            if !hasBest || sig.rssi > bestRSSI {
                bestRSSI = sig.rssi
                bestMode = sig.mode
                hasBest = true
            }
        }
        let rssi = bestRSSI
        lastRSSI = rssi
        lastSignalAt = now
        lastSignalMode = bestMode
        lock.unlock()

        guard cfg.enabled else {
            notifyStatusChanged()
            return
        }

        lock.lock()
        let locked = cachedScreenLocked
        multiTracker.recordSample(id: key, rssi: rawRSSI, lockRSSI: cfg.lockRSSI, unlockRSSI: cfg.unlockRSSI, isLocked: locked)
        let shouldUnlockFromDevice = locked && multiTracker.canUnlock(deviceID: key, rssi: rawRSSI, unlockRSSI: cfg.unlockRSSI)
        let targetsList = targetDeviceIDs(cfg: cfg)
        let shouldTriggerLock = !locked && multiTracker.shouldLock(
            mode: cfg.multiDeviceLockMode,
            primaryID: cfg.deviceID,
            targetIDs: targetsList,
            signals: deviceSignals,
            now: now,
            lockRSSI: cfg.lockRSSI,
            timeoutSec: cfg.noSignalTimeoutSeconds
        )
        lock.unlock()

        if locked {
            cancelLockDelay()
            if shouldUnlockFromDevice {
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
            if shouldTriggerLock {
                if isInSafeWiFiZone(cfg: cfg) {
                    lock.lock()
                    proximityState = "safe_wifi"
                    lock.unlock()
                    cancelLockDelay()
                } else {
                    lock.lock()
                    proximityState = "far"
                    let armed = armedForAutoLock
                    let unlockedAt = lastScreenUnlockAt
                    lock.unlock()
                    if armed && Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds {
                        scheduleLockDelay(seconds: cfg.lockDelaySeconds, cfg: cfg)
                    }
                }
            } else {
                lock.lock()
                proximityState = "near"
                armedForAutoLock = true
                lock.unlock()
                cancelLockDelay()
            }
        }
        updateRSSITimerCadence()
        notifyStatusChanged()
    }

    private func checkSignalTimeout() {
        lock.lock()
        let cfg = config
        let lastAt = lastSignalAt
        let armed = armedForAutoLock
        let unlockedAt = lastScreenUnlockAt
        let targetsList = targetDeviceIDs(cfg: cfg)
        let now = Date()
        let isLocked = cachedScreenLocked
        let shouldLockNow = multiTracker.shouldLock(
            mode: cfg.multiDeviceLockMode,
            primaryID: cfg.deviceID,
            targetIDs: targetsList,
            signals: deviceSignals,
            now: now,
            lockRSSI: cfg.lockRSSI,
            timeoutSec: cfg.noSignalTimeoutSeconds
        )
        lock.unlock()

        guard cfg.enabled, !targetsList.isEmpty else { return }
        if isLocked {
            lock.lock()
            multiTracker.pruneTimedOutStationary(signals: deviceSignals, now: now, timeoutSec: cfg.noSignalTimeoutSeconds)
            lock.unlock()
            return
        }
        guard armed else { return }
        guard Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds else { return }
        guard lastAt != nil else { return }

        if shouldLockNow {
            if isInSafeWiFiZone(cfg: cfg) {
                lock.lock()
                proximityState = "safe_wifi"
                lock.unlock()
                notifyStatusChanged()
                return
            }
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
            let armed = self.armedForAutoLock
            let unlockedAt = self.lastScreenUnlockAt
            let targetsList = self.targetDeviceIDs(cfg: currentCfg)
            let shouldLockNow = self.multiTracker.shouldLock(
                mode: currentCfg.multiDeviceLockMode,
                primaryID: currentCfg.deviceID,
                targetIDs: targetsList,
                signals: self.deviceSignals,
                now: Date(),
                lockRSSI: currentCfg.lockRSSI,
                timeoutSec: currentCfg.noSignalTimeoutSeconds
            )
            self.lock.unlock()
            guard currentCfg.enabled, armed,
                  Date().timeIntervalSince(unlockedAt) >= Self.postUnlockGraceSeconds,
                  !Self.isScreenLocked() else { return }
            if shouldLockNow {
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
        let actualLocked = Self.isScreenLocked()
        lock.lock()
        displaySleep = true
        cachedScreenLocked = actualLocked
        lock.unlock()
    }

    internal func handleScreenLocked() {
        lock.lock()
        cachedScreenLocked = true
        let enabled = config.enabled
        lock.unlock()
        if enabled {
            bleQueue.async { [weak self] in
                self?.updateRSSITimerCadence()
            }
        }
        notifyStatusChanged()
    }

    internal func handleScreenUnlocked() {
        cancelLockDelay()
        lock.lock()
        cachedScreenLocked = false
        lastScreenUnlockAt = Date()
        armedForAutoLock = false
        lastSignalAt = nil
        multiTracker.resetSession()
        let cfg = config
        lock.unlock()

        if cfg.enabled {
            bleQueue.async { [weak self] in
                self?.reconcileMonitoring()
                self?.updateRSSITimerCadence()
            }
        }
        notifyStatusChanged()
    }

    private func handleScreenWake() {
        stopWakeTimer()
        let actualLocked = Self.isScreenLocked()
        lock.lock()
        displaySleep = false
        cachedScreenLocked = actualLocked
        let cfg = config
        let isNear = proximityState == "near"
        lock.unlock()

        if cfg.enabled {
            bleQueue.async { [weak self] in
                self?.reconcileMonitoring()
            }
            if isNear && actualLocked {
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

    private func performLock(cfg: BLEConfig, manual: Bool = false) {
        let actualLocked = Self.isScreenLocked()
        lock.lock()
        cachedScreenLocked = actualLocked
        lock.unlock()
        if actualLocked { return }
        if !manual && isInSafeWiFiZone(cfg: cfg) {
            lock.lock()
            proximityState = "safe_wifi"
            lock.unlock()
            cancelLockDelay()
            notifyStatusChanged()
            return
        }
        cancelLockDelay()
        lock.lock()
        if !manual {
            let targetsList = targetDeviceIDs(cfg: cfg)
            multiTracker.markLocked(
                targetIDs: targetsList,
                signals: deviceSignals,
                now: Date(),
                lockRSSI: cfg.lockRSSI,
                unlockRSSI: cfg.unlockRSSI,
                timeoutSec: cfg.noSignalTimeoutSeconds
            )
        }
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
        if Self.shouldDismissScreenSaver(
            useScreensaverToLock: cfg.useScreensaverToLock,
            isScreenSaverRunning: Self.isScreenSaverRunning
        ) {
            let src = CGEventSource(stateID: .hidSystemState)
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: src, virtualKey: 0x35, keyDown: false)?.post(tap: .cghidEventTap)
        }

        guard !cfg.wakeWithoutUnlock else { return }
        guard let password = fetchPassword(), !password.isEmpty else { return }

        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.5) { [weak self] in
            let actualLocked = Self.isScreenLocked()
            if let self {
                self.lock.lock()
                self.cachedScreenLocked = actualLocked
                self.lock.unlock()
            }
            guard actualLocked else { return }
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

    internal static func shouldDismissScreenSaver(
        useScreensaverToLock: Bool,
        isScreenSaverRunning: () -> Bool
    ) -> Bool {
        useScreensaverToLock && isScreenSaverRunning()
    }

    internal static func isScreenSaverRunning() -> Bool {
        if let handle = dlopen(loginFrameworkPath, RTLD_LAZY),
           let sym = dlsym(handle, "SACScreenSaverIsRunning") {
            let fn = unsafeBitCast(sym, to: (@convention(c) () -> Bool).self)
            return fn()
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine")
            .contains { !$0.isTerminated }
    }

    private static func lockScreenImmediate() {
        if let handle = dlopen(loginFrameworkPath, RTLD_LAZY),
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
