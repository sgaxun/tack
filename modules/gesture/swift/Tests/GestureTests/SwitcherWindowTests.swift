import AppKit
import XCTest
@testable import Gesture

final class SwitcherWindowTests: XCTestCase {
    func testOverlappingWindowsAreMatchedByNumber() {
        let frame = CGRect(x: 30, y: 50, width: 840, height: 540)
        let first = WindowSwitcherController.CGWinInfo(id: 10, frame: frame, name: "")
        let second = WindowSwitcherController.CGWinInfo(id: 20, frame: frame, name: "")
        let candidates = [first, second]
        let match = WindowSwitcherController.previewMatch
        XCTAssertEqual(match(20, frame, candidates)?.id, 20)
        XCTAssertEqual(match(20, frame.offsetBy(dx: 90, dy: 80), candidates)?.id, 20)
        XCTAssertNil(match(30, frame, candidates))
        XCTAssertNil(match(nil, frame, candidates))
        XCTAssertEqual(match(nil, frame, [second])?.id, 20)
    }

    private let screens = [
        CGRect(x: 0, y: 0, width: 1440, height: 900),      // Display A (primary, Cocoa)
        CGRect(x: 1440, y: 0, width: 1920, height: 1080),  // Display B (right of A, Cocoa)
    ]
    private let primaryTop: CGFloat = 900

    func testFilterZeroWindowsAlwaysVisible() {
        let resA = WindowSwitcherController.filterWindows(
            [], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resA, .init(keptIndices: [], totalCount: 0, showApp: true))

        let resB = WindowSwitcherController.filterWindows(
            [], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resB, .init(keptIndices: [], totalCount: 0, showApp: true))
    }

    func testFilterSplitAcrossDisplaysAndBadgeText() {
        let winA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 100, y: 100, width: 600, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )
        let winB = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 1600, y: 100, width: 600, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )
        let resA = WindowSwitcherController.filterWindows(
            [winA, winB], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resA, .init(keptIndices: [0], totalCount: 2, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: resA.keptIndices.count, totalCount: resA.totalCount), "1/2")

        let resB = WindowSwitcherController.filterWindows(
            [winA, winB], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resB, .init(keptIndices: [1], totalCount: 2, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: resB.keptIndices.count, totalCount: resB.totalCount), "1/2")
    }

    func testFilterTwoOnAOneOnBAndTwoOnAOnly() {
        let winA1 = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 50, y: 50, width: 500, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )
        let winA2 = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 300, y: 120, width: 500, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )
        let winB = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 1550, y: 100, width: 500, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )

        let resA = WindowSwitcherController.filterWindows(
            [winA1, winA2, winB], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resA, .init(keptIndices: [0, 1], totalCount: 3, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: 2, totalCount: 3), "2/3")

        let resB = WindowSwitcherController.filterWindows(
            [winA1, winA2, winB], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resB, .init(keptIndices: [2], totalCount: 3, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: 1, totalCount: 3), "1/3")

        let resAOnlyOnA = WindowSwitcherController.filterWindows(
            [winA1, winA2], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resAOnlyOnA, .init(keptIndices: [0, 1], totalCount: 2, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: 2, totalCount: 2), "2")

        let resAOnlyOnB = WindowSwitcherController.filterWindows(
            [winA1, winA2], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resAOnlyOnB, .init(keptIndices: [], totalCount: 2, showApp: false))
    }

    func testFilterCrossDisplaySpanningAndCocoaFlip() {
        // 700px wide starting at x=1200 -> 240px on A, 460px on B -> belongs to B.
        let spanning = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 1200, y: 100, width: 700, height: 400), isCocoa: false, minimized: false, isOnscreen: true
        )
        // Cocoa window on display B
        let cocoaB = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 1500, y: 200, width: 600, height: 400), isCocoa: true, minimized: false, isOnscreen: true
        )
        let resA = WindowSwitcherController.filterWindows(
            [spanning, cocoaB], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resA, .init(keptIndices: [], totalCount: 2, showApp: false))

        let resB = WindowSwitcherController.filterWindows(
            [spanning, cocoaB], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(resB, .init(keptIndices: [0, 1], totalCount: 2, showApp: true))
    }

    func testFilterOtherSpaceMinimizedHiddenAndZeroFrame() {
        let otherSpaceOnA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 100, y: 100, width: 600, height: 400), isCocoa: false, minimized: false, isOnscreen: false
        )
        let minimizedOnB = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 1500, y: 100, width: 600, height: 400), isCocoa: false, minimized: true, isOnscreen: false
        )
        let hiddenOnA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 100, y: 100, width: 600, height: 400), isCocoa: false, minimized: false, isOnscreen: false
        )
        let zeroFrameMinimized = WindowSwitcherController.ScreenFilterWindow(
            frame: .zero, isCocoa: false, minimized: true, isOnscreen: false
        )

        // Other-Space window excluded
        let otherRes = WindowSwitcherController.filterWindows(
            [otherSpaceOnA], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(otherRes, .init(keptIndices: [], totalCount: 0, showApp: false))

        // Minimized window kept on original display (B) only
        let minA = WindowSwitcherController.filterWindows(
            [minimizedOnB], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(minA.showApp, false)
        let minB = WindowSwitcherController.filterWindows(
            [minimizedOnB], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(minB, .init(keptIndices: [0], totalCount: 1, showApp: true))

        // Hidden app window kept on original display (A) only
        let hidA = WindowSwitcherController.filterWindows(
            [hiddenOnA], appIsHidden: true, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(hidA, .init(keptIndices: [0], totalCount: 1, showApp: true))
        let hidB = WindowSwitcherController.filterWindows(
            [hiddenOnA], appIsHidden: true, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(hidB.showApp, false)

        // Zero-frame minimized fallback visible on all displays
        let zeroA = WindowSwitcherController.filterWindows(
            [zeroFrameMinimized], appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(zeroA, .init(keptIndices: [0], totalCount: 1, showApp: true))
        let zeroB = WindowSwitcherController.filterWindows(
            [zeroFrameMinimized], appIsHidden: false, targetScreenIndex: 1, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(zeroB, .init(keptIndices: [0], totalCount: 1, showApp: true))
    }

    func testFilterExcludesOffscreenGhostWindowsFromTotalCount() {
        let onscreenA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 400, y: 150, width: 1200, height: 900), isCocoa: false, minimized: false, isOnscreen: true
        )
        let ghosts = (0..<6).map { _ in
            WindowSwitcherController.ScreenFilterWindow(
                frame: CGRect(x: 960, y: 467, width: 640, height: 508), isCocoa: false, minimized: false, isOnscreen: false
            )
        }
        let res = WindowSwitcherController.filterWindows(
            [onscreenA] + ghosts, appIsHidden: false, targetScreenIndex: 0, screenFramesCocoa: screens, primaryTop: primaryTop
        )
        XCTAssertEqual(res, .init(keptIndices: [0], totalCount: 1, showApp: true))
        XCTAssertNil(WindowSwitcherController.windowBadgeText(visibleCount: res.keptIndices.count, totalCount: res.totalCount))
    }
}
