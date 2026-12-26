import XCTest
@testable import Gesture

final class BluetoothDevicesTests: XCTestCase {
    func testNormalizeDeviceNameCollapsesWhitespaceAndNBSP() {
        XCTAssertEqual(
            BluetoothDevicesController.normalizeDeviceName("  OpenFit\u{00A0} by   Shokz  "),
            "openfit by shokz"
        )
        XCTAssertEqual(
            BluetoothDevicesController.normalizeDeviceName("HHKB\tBLE"),
            "hhkb ble"
        )
    }

    func testParseAccessoryPowerSourcesClassicHeadsetAndBLEDevices() {
        let descriptions: [[String: Any]] = [
            // Internal battery should be ignored
            [
                "Name": "InternalBattery-0",
                "Transport Type": "Internal",
                "Type": "InternalBattery",
                "Current Capacity": 80,
                "Max Capacity": 100,
                "Is Present": 1,
            ],
            // Classic BT headset with Part Identifier = Single
            [
                "Name": "OpenFit by Shokz",
                "Transport Type": "Bluetooth",
                "Part Identifier": "Single",
                "Current Capacity": 60,
                "Max Capacity": 100,
                "Is Charging": 0,
                "Is Present": 1,
            ],
            // BLE HID mouse omitting "Is Present"
            [
                "Name": "MX Anywhere 3S",
                "Transport Type": "Bluetooth LE",
                "Current Capacity": 60,
                "Max Capacity": 100,
            ],
            // BLE HID keyboard omitting "Is Present"
            [
                "Name": "HHKB BLE",
                "Transport Type": "Bluetooth LE",
                "Current Capacity": 50,
                "Max Capacity": 100,
            ],
            // Disconnected / absent entry should be ignored
            [
                "Name": "Ghost Device",
                "Transport Type": "Bluetooth",
                "Current Capacity": 99,
                "Max Capacity": 100,
                "Is Present": 0,
            ],
        ]

        let parsed = BluetoothDevicesController.parseAccessoryPowerSources(descriptions)

        XCTAssertEqual(
            parsed["openfit by shokz"],
            AccessoryPowerInfo(percent: 60, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertEqual(
            parsed["mx anywhere 3s"],
            AccessoryPowerInfo(percent: 60, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertEqual(
            parsed["hhkb ble"],
            AccessoryPowerInfo(percent: 50, left: -1, right: -1, casePercent: -1, isCharging: false)
        )
        XCTAssertNil(parsed["internalbattery-0"])
        XCTAssertNil(parsed["ghost device"])
    }

    func testParseAccessoryPowerSourcesAirPodsGroupAndCombinedParts() {
        let groupID = "AD014CA0-7720-423E-8931-CEED85CCE953"
        let descriptions: [[String: Any]] = [
            [
                "Name": "AirPods Pro充电盒",
                "Transport Type": "Bluetooth LE",
                "Group Identifier": groupID,
                "Part Identifier": "Case",
                "Current Capacity": 95,
                "Max Capacity": 100,
                "Is Charging": 1,
                "Is Present": 1,
            ],
            [
                "Name": "AirPods Pro",
                "Transport Type": "Bluetooth LE",
                "Group Identifier": groupID,
                "Part Identifier": "Combined",
                "Current Capacity": 88,
                "Max Capacity": 100,
                "Is Charging": 1,
                "Is Present": 1,
                "Combined Parts": [
                    [
                        "Part Identifier": "Left",
                        "Current Capacity": 88,
                        "Max Capacity": 100,
                        "Is Charging": 1,
                    ],
                    [
                        "Part Identifier": "Right",
                        "Current Capacity": 92,
                        "Max Capacity": 100,
                        "Is Charging": 0,
                    ],
                ],
            ],
        ]

        let parsed = BluetoothDevicesController.parseAccessoryPowerSources(descriptions)

        XCTAssertEqual(
            parsed["airpods pro"],
            AccessoryPowerInfo(percent: 88, left: 88, right: 92, casePercent: 95, isCharging: true)
        )
        XCTAssertNil(parsed["airpods pro充电盒"])
    }

    private func makeDevice(
        id: String = "AA:BB:CC:DD:EE:FF",
        name: String = "AirPods Pro",
        connected: Bool = true,
        batteryPercent: Int = 80,
        isCurrentAudioOutput: Bool = false
    ) -> BluetoothDeviceBattery {
        BluetoothDeviceBattery(
            id: id,
            name: name,
            kind: "airpods",
            connected: connected,
            batteryPercent: batteryPercent,
            batteryLeft: batteryPercent,
            batteryRight: batteryPercent,
            batteryCase: 90,
            isCharging: false,
            onACPower: false,
            isAudioDevice: true,
            isCurrentAudioOutput: isCurrentAudioOutput
        )
    }

    func testDevicesDifferDetectsFieldChangesAndIgnoresIdenticalSnapshots() {
        let a = [makeDevice(batteryPercent: 80)]
        let b = [makeDevice(batteryPercent: 80)]
        let c = [makeDevice(batteryPercent: 79)]
        let d = [makeDevice(connected: false)]
        let e = [makeDevice(isCurrentAudioOutput: true)]

        XCTAssertFalse(BluetoothDevicesController.devicesDiffer(a, b))
        XCTAssertTrue(BluetoothDevicesController.devicesDiffer(a, c))
        XCTAssertTrue(BluetoothDevicesController.devicesDiffer(a, d))
        XCTAssertTrue(BluetoothDevicesController.devicesDiffer(a, e))
        XCTAssertTrue(BluetoothDevicesController.devicesDiffer(a, []))
    }

    func testGetDevicesReturnsCachedSnapshotWithoutBlockingAndSkipsUnchangedNotification() {
        let stateLock = NSLock()
        var now: CFAbsoluteTime = 100.0
        var nextSnapshot: [BluetoothDeviceBattery] = [makeDevice(batteryPercent: 85)]
        var fetchCount = 0
        var fetchedOffMainThread = true

        let initialExp = expectation(description: "initial async refresh")
        var notifyCount = 0
        var updatedExp: XCTestExpectation?

        let controller = BluetoothDevicesController(
            startMonitoring: false,
            cacheTTL: 5.0,
            nowProvider: {
                stateLock.lock()
                defer { stateLock.unlock() }
                return now
            },
            deviceFetcher: {
                stateLock.lock()
                fetchCount += 1
                if Thread.isMainThread {
                    fetchedOffMainThread = false
                }
                let result = nextSnapshot
                stateLock.unlock()
                return result
            }
        )

        controller.onDevicesChanged = {
            stateLock.lock()
            notifyCount += 1
            let count = notifyCount
            let exp = updatedExp
            stateLock.unlock()
            if count == 1 {
                initialExp.fulfill()
            } else {
                exp?.fulfill()
            }
        }

        // Cold cache: returns immediately without synchronous fetch on caller thread.
        let cold = controller.getDevices()
        XCTAssertTrue(cold.isEmpty)

        wait(for: [initialExp], timeout: 2.0)

        stateLock.lock()
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(notifyCount, 1)
        XCTAssertTrue(fetchedOffMainThread)
        stateLock.unlock()

        // Warm cache within TTL: returns cached devices without triggering another fetch.
        XCTAssertEqual(controller.getDevices(), [makeDevice(batteryPercent: 85)])
        Thread.sleep(forTimeInterval: 0.05)
        stateLock.lock()
        XCTAssertEqual(fetchCount, 1)
        stateLock.unlock()

        // Forced refresh with identical snapshot must NOT fire onDevicesChanged.
        controller.refreshDevicesAsync(force: true)
        Thread.sleep(forTimeInterval: 0.08)
        stateLock.lock()
        XCTAssertEqual(fetchCount, 2)
        XCTAssertEqual(notifyCount, 1)
        stateLock.unlock()

        // Expired TTL: getDevices() returns previous snapshot immediately and refreshes in background.
        let secondExp = expectation(description: "ttl refresh with changed battery")
        stateLock.lock()
        now = 106.0
        nextSnapshot = [makeDevice(batteryPercent: 82)]
        updatedExp = secondExp
        stateLock.unlock()

        let staleImmediate = controller.getDevices()
        XCTAssertEqual(staleImmediate, [makeDevice(batteryPercent: 85)])

        wait(for: [secondExp], timeout: 2.0)
        XCTAssertEqual(controller.getDevices(), [makeDevice(batteryPercent: 82)])
        stateLock.lock()
        XCTAssertEqual(fetchCount, 3)
        XCTAssertEqual(notifyCount, 2)
        stateLock.unlock()
    }

    func testConcurrentRefreshDevicesAsyncCoalescesInFlightScans() {
        let stateLock = NSLock()
        var fetchCount = 0
        let firstFetchStarted = DispatchSemaphore(value: 0)
        let releaseFetch = DispatchSemaphore(value: 0)
        let doneExp = expectation(description: "coalesced refresh finished")

        let controller = BluetoothDevicesController(
            startMonitoring: false,
            cacheTTL: 5.0,
            deviceFetcher: {
                stateLock.lock()
                fetchCount += 1
                let idx = fetchCount
                stateLock.unlock()
                if idx == 1 {
                    firstFetchStarted.signal()
                    releaseFetch.wait()
                }
                return [BluetoothDeviceBattery(
                    id: "11:22:33:44:55:66",
                    name: "HHKB BLE",
                    kind: "keyboard",
                    connected: true,
                    batteryPercent: 70,
                    batteryLeft: -1,
                    batteryRight: -1,
                    batteryCase: -1,
                    isCharging: false,
                    onACPower: false,
                    isAudioDevice: false,
                    isCurrentAudioOutput: false
                )]
            }
        )

        controller.onDevicesChanged = {
            doneExp.fulfill()
        }

        controller.refreshDevicesAsync(force: true)
        XCTAssertEqual(firstFetchStarted.wait(timeout: .now() + 2.0), .success)

        // Multiple non-forced refreshes while in flight coalesce into the active scan.
        controller.refreshDevicesAsync()
        controller.refreshDevicesAsync()
        controller.refreshDevicesAsync()

        releaseFetch.signal()
        wait(for: [doneExp], timeout: 2.0)

        stateLock.lock()
        XCTAssertEqual(fetchCount, 1)
        stateLock.unlock()
    }
}
