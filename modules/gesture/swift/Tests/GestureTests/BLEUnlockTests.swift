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
}
