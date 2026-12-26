import CoreGraphics
import Foundation
import XCTest
@testable import Gesture

final class EventTapFastPathTests: XCTestCase {
    private func makeConfig(
        excludedBundleIDs: [String] = [],
        mouseProfiles: [MouseProfileNative] = [],
        switcherKey: String = "Tab",
        switcherCmd: Bool = true,
        backlightKey: String = "F5",
        cleanKey: String = "C",
        cleanCmd: Bool = true,
        cleanShift: Bool = true,
        lockKey: String = "L",
        lockCmd: Bool = true,
        lockOpt: Bool = true
    ) -> NativeConfig {
        NativeConfig(
            gesturesEnabled: true,
            layoutIsland: false,
            layoutEdges: false,
            dockMinimize: false,
            layoutShake: false,
            dockPreview: false,
            missionControlPro: false,
            layoutGap: 0,
            layoutExcluded: [],
            threshold: 12.0,
            idleCancelMs: 1000,
            showTrail: true,
            showHUD: true,
            trailColor: "#38BDF8",
            trailWidth: 3.0,
            excludedBundleIDs: excludedBundleIDs,
            buttonsEnabled: true,
            interceptMiddle: true,
            interceptBack: true,
            interceptForward: true,
            divertLogiModeShift: false,
            reverseScroll: false,
            scrollSpeed: 1.0,
            smoothScroll: false,
            defaultInterceptButtons: [],
            defaultDivertLogiCIDs: [],
            mouseProfiles: mouseProfiles,
            switcherHotkeyKey: switcherKey,
            switcherHotkeyCmd: switcherCmd,
            switcherHotkeyOpt: false,
            switcherHotkeyCtrl: false,
            switcherHotkeyShift: false,
            switcherShortcutMode: "grid",
            switcherFilterCurrentScreen: false,
            keyboardBacklightHotkeyKey: backlightKey,
            keyboardBacklightHotkeyCmd: false,
            keyboardBacklightHotkeyOpt: false,
            keyboardBacklightHotkeyCtrl: false,
            keyboardBacklightHotkeyShift: false,
            screenCleanHotkeyKey: cleanKey,
            screenCleanHotkeyCmd: cleanCmd,
            screenCleanHotkeyOpt: false,
            screenCleanHotkeyCtrl: false,
            screenCleanHotkeyShift: cleanShift,
            keyboardLockHotkeyKey: lockKey,
            keyboardLockHotkeyCmd: lockCmd,
            keyboardLockHotkeyOpt: lockOpt,
            keyboardLockHotkeyCtrl: false,
            keyboardLockHotkeyShift: false,
            pinnedApps: [],
            runningAppOrder: []
        )
    }

    func testPrecompiledHotkeysMatchExpectedKeyCodesAndFlags() {
        let cfg = makeConfig()
        let compiled = PrecompiledGestureConfig.compile(from: cfg)

        let tabCode = MacGestureService.virtualKeyCode(for: "Tab")!
        let f5Code = MacGestureService.virtualKeyCode(for: "F5")!
        let cCode = MacGestureService.virtualKeyCode(for: "C")!
        let lCode = MacGestureService.virtualKeyCode(for: "L")!

        XCTAssertTrue(compiled.switcherHotkey?.matches(keyCode: tabCode, maskedFlags: [.maskCommand]) == true)
        XCTAssertFalse(compiled.switcherHotkey?.matches(keyCode: tabCode, maskedFlags: [.maskShift]) == true)

        XCTAssertTrue(compiled.keyboardBacklightHotkey?.matches(keyCode: f5Code, maskedFlags: []) == true)
        XCTAssertTrue(compiled.screenCleanHotkey?.matches(keyCode: cCode, maskedFlags: [.maskCommand, .maskShift]) == true)
        XCTAssertTrue(compiled.keyboardLockHotkey?.matches(keyCode: lCode, maskedFlags: [.maskCommand, .maskAlternate]) == true)
    }

    func testFrontmostAppCacheAndExclusionSet() {
        let service = MacGestureService()
        service.setFrontmostAppForTesting(pid: 4242, bundleID: "com.apple.Terminal")
        XCTAssertEqual(service.currentFrontmostAppCache.pid, 4242)
        XCTAssertEqual(service.currentFrontmostAppCache.bundleID, "com.apple.Terminal")
        XCTAssertFalse(service.currentFrontmostAppCache.isExcluded)

        let cfg = makeConfig(excludedBundleIDs: ["com.apple.Terminal", "com.microsoft.VSCode"])
        service.setConfig(cfg: cfg)
        XCTAssertTrue(service.currentPrecompiledConfig.excludedBundleIDs.contains("com.apple.Terminal"))
        XCTAssertTrue(service.currentFrontmostAppCache.isExcluded)

        service.setFrontmostAppForTesting(pid: 5000, bundleID: "com.apple.Safari")
        XCTAssertFalse(service.currentFrontmostAppCache.isExcluded)
    }

    func testPrecompiledMouseConfigLookupAndCleanLockFastFlag() {
        let profile = MouseProfileNative(
            product: "MX Master 3S",
            reverseScroll: true,
            scrollSpeed: 2.5,
            smoothScroll: true,
            buttonsEnabled: true,
            interceptButtons: [3, 4],
            divertLogiCIDs: []
        )
        let cfg = makeConfig(mouseProfiles: [profile])
        let service = MacGestureService()
        service.setConfig(cfg: cfg)

        let compiled = service.currentPrecompiledConfig
        let matched = service.resolveMouseConfig(for: "  mx master 3s ", compiled: compiled)
        XCTAssertTrue(matched.reverseScroll)
        XCTAssertEqual(matched.scrollSpeed, 2.5)
        XCTAssertTrue(matched.smoothScroll)
        XCTAssertEqual(matched.interceptButtons, Set([3, 4]))

        let fallback = service.resolveMouseConfig(for: "Other Mouse", compiled: compiled)
        XCTAssertFalse(fallback.reverseScroll)
        XCTAssertEqual(fallback.scrollSpeed, 1.0)
        XCTAssertEqual(fallback.interceptButtons, Set([2, 3, 4]))

        let cleanLock = CleanLockController()
        XCTAssertFalse(cleanLock.isKeyboardLockActiveFast)
    }

    func testMouseDeviceTrackerFastPathFlags() {
        let tracker = MouseDeviceTracker {}
        XCTAssertFalse(tracker.multiMouseActive)
        XCTAssertEqual(tracker.resolveActiveMouseProduct(), "")

        tracker.setConnectedProductsForTesting(["MX Master 3S"])
        XCTAssertFalse(tracker.multiMouseActive)
        XCTAssertEqual(tracker.resolveActiveMouseProduct(), "MX Master 3S")

        tracker.setConnectedProductsForTesting(["MX Master 3S", "Logitech G Pro"])
        XCTAssertTrue(tracker.multiMouseActive)
        XCTAssertFalse(tracker.resolveActiveMouseProduct().isEmpty)

        tracker.setConnectedProductsForTesting([])
        XCTAssertFalse(tracker.multiMouseActive)
        XCTAssertEqual(tracker.resolveActiveMouseProduct(), "")
    }

    func testFastPath100kLookupsTiming() {
        let profile = MouseProfileNative(
            product: "MX Master 3S",
            reverseScroll: true,
            scrollSpeed: 2.0,
            smoothScroll: true,
            buttonsEnabled: true,
            interceptButtons: [3, 4],
            divertLogiCIDs: []
        )
        let cfg = makeConfig(
            excludedBundleIDs: ["com.apple.Terminal", "com.microsoft.VSCode", "com.apple.dt.Xcode"],
            mouseProfiles: [profile]
        )
        let service = MacGestureService()
        service.setConfig(cfg: cfg)
        let compiled = service.currentPrecompiledConfig
        let tabCode = MacGestureService.virtualKeyCode(for: "Tab")!
        let tracker = MouseDeviceTracker {}
        tracker.setConnectedProductsForTesting(["MX Master 3S"])

        var hits = 0
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<100_000 {
            let keyCode: CGKeyCode = (i & 1 == 0) ? tabCode : 0
            if compiled.switcherHotkey?.matches(keyCode: keyCode, maskedFlags: [.maskCommand]) == true {
                hits += 1
            }
            if compiled.excludedBundleIDs.contains("com.apple.Safari") {
                hits += 1
            }
            let prod = tracker.resolveActiveMouseProduct()
            let resolved = service.resolveMouseConfig(for: prod, compiled: compiled)
            if resolved.reverseScroll {
                hits += 1
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        print("EventTapFastPath 100k lookups elapsedMs=\(String(format: "%.2f", elapsedMs)) hits=\(hits)")
        XCTAssertEqual(hits, 150_000)
        XCTAssertLessThan(elapsedMs, 2000.0)
    }
}
