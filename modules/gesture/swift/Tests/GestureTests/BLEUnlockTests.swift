import Foundation
import XCTest
@testable import Gesture

final class BLEUnlockTests: XCTestCase {
    func testAnyPresentLocksWhenOnePresentDeviceLeavesAndBlocksStationaryUnlock() {
        var tracker = BLEMultiDeviceTracker()
        let phone = "dev-phone"
        let watch = "dev-watch"
        let now = Date()

        // Both phone and watch are near while unlocked.
        tracker.recordSample(id: phone, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)
        tracker.recordSample(id: watch, rssi: -58, lockRSSI: -80, unlockRSSI: -60, isLocked: false)

        // Watch walks away (rssi <= -80) while phone stays on desk (-55).
        let signals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-55, now, "Active"),
            watch: (-85, now, "Active"),
        ]
        XCTAssertTrue(tracker.shouldLock(
            mode: "any_present",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: signals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))

        // Lock happens: phone on desk must be marked stationary and cannot immediately unlock.
        tracker.markLocked(targetIDs: [phone, watch], signals: signals, now: now, lockRSSI: -80, unlockRSSI: -60, timeoutSec: 10)
        XCTAssertFalse(tracker.canUnlock(deviceID: phone, rssi: -55, unlockRSSI: -60))

        // When watch comes back near (-55 >= -60), it unlocks immediately.
        XCTAssertTrue(tracker.canUnlock(deviceID: watch, rssi: -55, unlockRSSI: -60))
    }

    func testAnyPresentDoesNotLockForDeviceNeverSeenInSession() {
        var tracker = BLEMultiDeviceTracker()
        let phone = "dev-phone"
        let watch = "dev-watch" // left at home, never seen near in this session
        let now = Date()

        tracker.recordSample(id: phone, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)
        let signals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-55, now, "Active"),
        ]
        XCTAssertFalse(tracker.shouldLock(
            mode: "any_present",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: signals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))
    }

    func testPrimaryOnlyAndAllAwayModes() {
        var tracker = BLEMultiDeviceTracker()
        let phone = "dev-phone"
        let watch = "dev-watch"
        let now = Date()

        tracker.recordSample(id: phone, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)
        tracker.recordSample(id: watch, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)

        let watchAwaySignals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-55, now, "Active"),
            watch: (-85, now, "Active"),
        ]
        XCTAssertFalse(tracker.shouldLock(
            mode: "primary_only",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: watchAwaySignals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))
        XCTAssertFalse(tracker.shouldLock(
            mode: "all_away",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: watchAwaySignals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))

        let allAwaySignals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-85, now, "Active"),
            watch: (-85, now, "Active"),
        ]
        XCTAssertTrue(tracker.shouldLock(
            mode: "primary_only",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: allAwaySignals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))
        XCTAssertTrue(tracker.shouldLock(
            mode: "all_away",
            primaryID: phone,
            targetIDs: [phone, watch],
            signals: allAwaySignals,
            now: now,
            lockRSSI: -80,
            timeoutSec: 10
        ))
    }

    func testBothDevicesWalkAwayAndStationaryClearOnDisconnect() {
        var tracker = BLEMultiDeviceTracker()
        let phone = "dev-phone"
        let watch = "dev-watch"
        let now = Date()

        tracker.recordSample(id: phone, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)
        tracker.recordSample(id: watch, rssi: -55, lockRSSI: -80, unlockRSSI: -60, isLocked: false)

        // User walks away carrying both: watch hits -85 first while phone is already attenuating at -75 (< unlockRSSI -60).
        let walkingAwaySignals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-75, now, "Active"),
            watch: (-85, now, "Active"),
        ]
        tracker.markLocked(targetIDs: [phone, watch], signals: walkingAwaySignals, now: now, lockRSSI: -80, unlockRSSI: -60, timeoutSec: 10)
        // Phone (-75 < -60) must NOT be marked stationary, so walking back with phone unlocks cleanly.
        XCTAssertTrue(tracker.canUnlock(deviceID: phone, rssi: -55, unlockRSSI: -60))

        // If phone was on desk (-55) at lock time, disconnecting or timing out clears stationary block.
        let deskSignals: [String: (rssi: Int, at: Date, mode: String)] = [
            phone: (-55, now, "Active"),
            watch: (-85, now, "Active"),
        ]
        tracker.markLocked(targetIDs: [phone, watch], signals: deskSignals, now: now, lockRSSI: -80, unlockRSSI: -60, timeoutSec: 10)
        XCTAssertFalse(tracker.canUnlock(deviceID: phone, rssi: -55, unlockRSSI: -60))
        tracker.clearStationary(id: phone)
        XCTAssertTrue(tracker.canUnlock(deviceID: phone, rssi: -55, unlockRSSI: -60))
    }

    func testShouldDismissScreenSaverOnlyWhenEnabledAndRunning() {
        var queried = false
        XCTAssertFalse(BLEUnlockController.shouldDismissScreenSaver(
            useScreensaverToLock: false,
            isScreenSaverRunning: {
                queried = true
                return true
            }
        ))
        XCTAssertFalse(queried)

        XCTAssertFalse(BLEUnlockController.shouldDismissScreenSaver(
            useScreensaverToLock: true,
            isScreenSaverRunning: { false }
        ))

        XCTAssertTrue(BLEUnlockController.shouldDismissScreenSaver(
            useScreensaverToLock: true,
            isScreenSaverRunning: { true }
        ))
    }

    func testScanCacheIgnoresNonTargetsWhenNotScanningAndCapsAt64WhenScanning() {
        var cache = BLEScanCache<Int>()
        let targetID = UUID()
        let targets: Set<UUID> = [targetID]

        // 10,000 random non-target discoveries while not scanning -> 0 entries inserted.
        for i in 0..<10_000 {
            let randomID = UUID()
            let inserted = cache.recordDiscovery(
                id: randomID,
                peripheral: i,
                name: "Random-\(i)",
                rssi: -70,
                selectedDeviceID: targetID.uuidString,
                scanning: false,
                targetUUIDs: targets
            )
            XCTAssertFalse(inserted)
        }
        XCTAssertTrue(cache.peripherals.isEmpty)
        XCTAssertTrue(cache.devices.isEmpty)

        // Target discovery while not scanning is still recorded.
        let targetInserted = cache.recordDiscovery(
            id: targetID,
            peripheral: 999_999,
            name: "MyPhone",
            rssi: -55,
            selectedDeviceID: targetID.uuidString,
            scanning: false,
            targetUUIDs: targets
        )
        XCTAssertTrue(targetInserted)
        XCTAssertEqual(cache.peripherals.count, 1)
        XCTAssertEqual(cache.devices.count, 1)

        // 10,000 random non-target discoveries while scanning -> bounded <= 64, target preserved.
        for i in 0..<10_000 {
            let randomID = UUID()
            let inserted = cache.recordDiscovery(
                id: randomID,
                peripheral: i,
                name: "Random-\(i)",
                rssi: -90 + (i % 40),
                selectedDeviceID: targetID.uuidString,
                scanning: true,
                targetUUIDs: targets
            )
            XCTAssertTrue(inserted)
            XCTAssertLessThanOrEqual(cache.peripherals.count, BLEScanCache<Int>.maxEntries)
            XCTAssertLessThanOrEqual(cache.devices.count, BLEScanCache<Int>.maxEntries)
        }
        XCTAssertEqual(cache.peripherals.count, 64)
        XCTAssertEqual(cache.devices.count, 64)
        XCTAssertNotNil(cache.peripherals[targetID])
        XCTAssertNotNil(cache.devices[targetID])

        // stopScan() prunes all non-target entries.
        cache.pruneNonTargets(targetUUIDs: targets)
        XCTAssertEqual(cache.peripherals.count, 1)
        XCTAssertEqual(cache.devices.count, 1)
        XCTAssertNotNil(cache.peripherals[targetID])
    }

    func testScreenLockCacheUpdatesOnLockAndUnlock() {
        let controller = BLEUnlockController()
        controller.handleScreenLocked()
        XCTAssertTrue(controller.isScreenLockedCached)

        controller.handleScreenUnlocked()
        XCTAssertFalse(controller.isScreenLockedCached)

        controller.handleScreenLocked()
        XCTAssertTrue(controller.isScreenLockedCached)
    }

    func testAdaptiveRSSIPollIntervalCadence() {
        // Unlocked, no signal yet -> 1.0s
        XCTAssertEqual(
            BLEUnlockController.desiredRSSIPollInterval(
                screenLocked: false,
                hasSignal: false,
                rssi: 0,
                lockRSSI: -80,
                inSafeWiFiZone: false
            ),
            1.0
        )

        // Unlocked, strong signal (rssi > lockRSSI + 15) -> 3.0s
        XCTAssertEqual(
            BLEUnlockController.desiredRSSIPollInterval(
                screenLocked: false,
                hasSignal: true,
                rssi: -60,
                lockRSSI: -80,
                inSafeWiFiZone: false
            ),
            3.0
        )

        // Unlocked, weak signal (rssi <= lockRSSI + 15) -> 1.0s
        XCTAssertEqual(
            BLEUnlockController.desiredRSSIPollInterval(
                screenLocked: false,
                hasSignal: true,
                rssi: -65,
                lockRSSI: -80,
                inSafeWiFiZone: false
            ),
            1.0
        )

        // Unlocked, weak signal but in safe Wi-Fi zone -> 3.0s
        XCTAssertEqual(
            BLEUnlockController.desiredRSSIPollInterval(
                screenLocked: false,
                hasSignal: true,
                rssi: -75,
                lockRSSI: -80,
                inSafeWiFiZone: true
            ),
            3.0
        )

        // Screen locked -> immediately 1.0s even with strong signal or safe Wi-Fi
        XCTAssertEqual(
            BLEUnlockController.desiredRSSIPollInterval(
                screenLocked: true,
                hasSignal: true,
                rssi: -50,
                lockRSSI: -80,
                inSafeWiFiZone: true
            ),
            1.0
        )
    }
}
