import AppKit
import XCTest
@testable import Gesture

final class SwitcherKeysTests: XCTestCase {
    private var keys = SwitcherKeys()

    private func route(_ code: CGKeyCode, up: Bool = false, repeated: Bool = false,
                       flags: CGEventFlags = [], visible: Bool = true, compact: Bool = false) -> SwitcherKeys.Decision {
        keys.route(code, up: up, repeated: repeated, flags: flags, visible: visible, compact: compact)
    }

    func testTabIsExclusiveUntilRelease() {
        for compact in [false, true] {
            XCTAssertEqual(route(48, visible: false, compact: compact), .pass)
            XCTAssertEqual(route(48, up: true, compact: compact), .pass)
            XCTAssertEqual(route(48, flags: .maskShift, compact: compact), .navigate)
            XCTAssertEqual(route(48, repeated: true, compact: compact), .navigate)
            XCTAssertEqual(route(48, repeated: true, visible: false, compact: compact), .consume)
            XCTAssertEqual(route(48, up: true, visible: false, compact: compact), .consume)
            XCTAssertEqual(route(48, visible: false, compact: compact), .pass)
        }
    }

    func testEnterEscapeAndNumbersDoNotRepeatIntoNewApp() {
        for code: CGKeyCode in [36, 76, 53, 18, 25, 83, 92] {
            XCTAssertEqual(route(code), .navigate)
            XCTAssertEqual(route(code, repeated: true), .consume)
            XCTAssertEqual(route(code, repeated: true, visible: false), .consume)
            XCTAssertEqual(route(code, up: true, visible: false), .consume)
            XCTAssertEqual(route(code, visible: false), .pass)
        }
        XCTAssertEqual(route(18, compact: true), .pass)
        XCTAssertEqual(route(29), .pass)
        XCTAssertEqual(SwitcherKeys.digit(22), 6)
        XCTAssertEqual(SwitcherKeys.digit(91), 8)
    }

    func testDirectionRepeatAndUnrelatedKeys() {
        for code: CGKeyCode in [123, 124, 125, 126] {
            XCTAssertEqual(route(code, flags: [.maskSecondaryFn, .maskNumericPad]), .navigate)
            XCTAssertEqual(route(code, repeated: true), .navigate)
            XCTAssertEqual(route(code, up: true), .consume)
        }
        XCTAssertEqual(route(0), .pass)
        XCTAssertEqual(route(36, flags: .maskCommand), .pass)
        XCTAssertEqual(route(18, flags: .maskControl), .pass)
        XCTAssertEqual(route(48, flags: .maskAlternate), .pass)
        XCTAssertEqual(route(48, repeated: true), .pass)
    }

    func testReopeningDoesNotInheritRepeats() {
        XCTAssertEqual(route(48), .navigate)
        keys.panelClosed()
        XCTAssertEqual(route(48, repeated: true), .consume)
        XCTAssertEqual(route(48, up: true), .consume)
        XCTAssertEqual(route(48), .navigate)
        XCTAssertEqual(route(48, repeated: true), .navigate)
    }

    func testHotkeyGoesToExistingShortcutHandlerOnce() {
        XCTAssertEqual(route(48, flags: .maskCommand), .pass)
        keys.captureShortcut(48)
        XCTAssertEqual(route(48, repeated: true, flags: .maskCommand), .consume)
        XCTAssertEqual(route(48, up: true), .consume)
        XCTAssertEqual(route(48), .navigate)
    }

    func testSelectPreviousBundleIDSkipsAccessoryTerminatedAndSelf() {
        let running: [WindowSwitcherController.MRUCandidate] = [
            .init(bundleID: "com.apple.Spotlight", isRegular: false, isTerminated: false),
            .init(bundleID: "dev.sgaxun.tack", isRegular: true, isTerminated: false),
            .init(bundleID: "com.apple.Terminal", isRegular: true, isTerminated: true),
            .init(bundleID: "com.apple.Safari", isRegular: true, isTerminated: false),
            .init(bundleID: "com.apple.Finder", isRegular: true, isTerminated: false)
        ]
        let picked = WindowSwitcherController.selectPreviousBundleID(
            mru: ["com.apple.Spotlight", "dev.sgaxun.tack", "com.apple.Terminal", "com.apple.Safari", "com.apple.Finder"],
            running: running,
            frontBundleID: "com.apple.Safari",
            selfBundleID: "dev.sgaxun.tack"
        )
        XCTAssertEqual(picked, "com.apple.Finder")

        let fallback = WindowSwitcherController.selectPreviousBundleID(
            mru: ["com.apple.Safari", "com.apple.Spotlight"],
            running: running,
            frontBundleID: "com.apple.Safari",
            selfBundleID: "dev.sgaxun.tack"
        )
        XCTAssertEqual(fallback, "com.apple.Finder")
    }
}
