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

    func testAXFallbackToOnscreenCGWindows() {
        let onA = WindowSwitcherController.CGWinInfo(
            id: 101, frame: CGRect(x: 100, y: 100, width: 1000, height: 700), name: "DataGrip", isOnscreen: true
        )
        let off1 = WindowSwitcherController.CGWinInfo(
            id: 102, frame: CGRect(x: 200, y: 200, width: 400, height: 300), name: "", isOnscreen: false
        )
        let off2 = WindowSwitcherController.CGWinInfo(
            id: 103, frame: CGRect(x: 300, y: 300, width: 400, height: 300), name: "", isOnscreen: false
        )

        // AX fails + 1 onscreen on A + 2 offscreen ghosts -> keeps only onscreen CGWindow
        let failWithOnscreen = WindowSwitcherController.fallbackOnscreenWindows(
            axSucceeded: false, axCount: 0, cgList: [onA, off1, off2]
        )
        XCTAssertEqual(failWithOnscreen?.map(\.id), [101])

        // AX fails + only offscreen ghosts -> nil (preserve existing cache, do not clobber with [])
        let failWithoutOnscreen = WindowSwitcherController.fallbackOnscreenWindows(
            axSucceeded: false, axCount: 0, cgList: [off1, off2]
        )
        XCTAssertNil(failWithoutOnscreen)

        // AX succeeds with 0 windows + 1 onscreen CGWindow -> falls back to onscreen CGWindow
        let emptyAXWithOnscreen = WindowSwitcherController.fallbackOnscreenWindows(
            axSucceeded: true, axCount: 0, cgList: [onA, off1]
        )
        XCTAssertEqual(emptyAXWithOnscreen?.map(\.id), [101])

        // AX succeeds with 0 windows + 0 onscreen CGWindows -> genuinely 0-window app ([])
        let emptyAXNoOnscreen = WindowSwitcherController.fallbackOnscreenWindows(
            axSucceeded: true, axCount: 0, cgList: [off1]
        )
        XCTAssertEqual(emptyAXNoOnscreen?.count, 0)

        // AX succeeds with >= 1 windows -> no fallback needed
        let normalAX = WindowSwitcherController.fallbackOnscreenWindows(
            axSucceeded: true, axCount: 1, cgList: [onA]
        )
        XCTAssertNil(normalAX)
    }

    func testInactiveSpaceDisplayAttribution() {
        let screenUUIDs: [String?] = ["UUID-A", "UUID-B"]
        // Space 3 is an inactive fullscreen/desktop Space on Display A; Space 6 is an inactive Space on Display B.
        // Space 1 (active on A) and Space 2 (active on B) are NOT in inactiveSpaceDisplayUUID.
        let inactiveMap: [Int: String] = [
            3: "UUID-A",
            6: "UUID-B",
            9: "Main",
        ]

        // 1. Truly 0-window or active-Space-ghost app (spaces=[] or spaces=[1]) -> empty set -> shown on both A & B
        let ghostDisplays = WindowSwitcherController.inactiveSpaceDisplayIndices(
            offscreenWindows: [
                (id: 1, frame: CGRect(x: 100, y: 100, width: 600, height: 400)),
                (id: 2, frame: CGRect(x: 100, y: 100, width: 600, height: 400)),
            ],
            inactiveSpaceDisplayUUID: inactiveMap,
            screenUUIDs: screenUUIDs,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        ) { wid in wid == 1 ? [] : [1] }
        XCTAssertEqual(ghostDisplays, [])
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 0, inactiveSpaceDisplays: ghostDisplays))
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 1, inactiveSpaceDisplays: ghostDisplays))

        // 2. DataGrip fullscreened on Display A and switched away (Space 3 -> UUID-A) -> shown on A, hidden on B
        let fullOnA = WindowSwitcherController.inactiveSpaceDisplayIndices(
            offscreenWindows: [(id: 10, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))],
            inactiveSpaceDisplayUUID: inactiveMap,
            screenUUIDs: screenUUIDs,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        ) { _ in [3] }
        XCTAssertEqual(fullOnA, [0])
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 0, inactiveSpaceDisplays: fullOnA))
        XCTAssertFalse(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 1, inactiveSpaceDisplays: fullOnA))

        // 3. Separate Spaces OFF ("Main") falls back to window frame overlap (x=1600 -> Display B)
        let mainFallback = WindowSwitcherController.inactiveSpaceDisplayIndices(
            offscreenWindows: [(id: 20, frame: CGRect(x: 1600, y: 100, width: 800, height: 600))],
            inactiveSpaceDisplayUUID: inactiveMap,
            screenUUIDs: screenUUIDs,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        ) { _ in [9] }
        XCTAssertEqual(mainFallback, [1])
        XCTAssertFalse(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 0, inactiveSpaceDisplays: mainFallback))
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 1, inactiveSpaceDisplays: mainFallback))

        // 4. Inactive Space windows on both Display A and Display B -> shown on both
        let bothDisplays = WindowSwitcherController.inactiveSpaceDisplayIndices(
            offscreenWindows: [
                (id: 30, frame: CGRect(x: 100, y: 100, width: 800, height: 600)),
                (id: 31, frame: CGRect(x: 1600, y: 100, width: 800, height: 600)),
            ],
            inactiveSpaceDisplayUUID: inactiveMap,
            screenUUIDs: screenUUIDs,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        ) { wid in wid == 30 ? [3] : [6] }
        XCTAssertEqual(bothDisplays, [0, 1])
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 0, inactiveSpaceDisplays: bothDisplays))
        XCTAssertTrue(WindowSwitcherController.shouldShowAppWithNoActiveWindows(targetScreenIndex: 1, inactiveSpaceDisplays: bothDisplays))
    }

    func testDiffDockBadges() {
        let old: [String: String] = [
            "com.apple.mail": "3",
            "com.tinyspeck.slackmacgap": "12",
            "com.tencent.xinWeChat": "1",
        ]
        let new: [String: String] = [
            "com.apple.mail": "3",           // unchanged -> omitted
            "com.tinyspeck.slackmacgap": "15", // changed -> "15"
            "com.apple.MobileSMS": "2",      // added -> "2"
            // WeChat cleared -> nil
        ]
        let diff = WindowSwitcherController.diffDockBadges(old: old, new: new)
        XCTAssertEqual(diff.count, 3)
        XCTAssertNil(diff.index(forKey: "com.apple.mail"))
        XCTAssertEqual(diff["com.tinyspeck.slackmacgap"] ?? nil, "15")
        XCTAssertEqual(diff["com.apple.MobileSMS"] ?? nil, "2")
        let clearedIdx = diff.index(forKey: "com.tencent.xinWeChat")
        XCTAssertNotNil(clearedIdx)
        XCTAssertNil(diff["com.tencent.xinWeChat"] ?? "unexpected")
    }

    func testBundleIDURLCacheHitsAndThreadSafety() {
        let lock = NSLock()
        var resolveCount = 0
        let cache = WindowSwitcherController.BundleIDURLCache { url in
            lock.lock()
            resolveCount += 1
            lock.unlock()
            if url.lastPathComponent == "Safari.app" {
                return "com.apple.Safari"
            }
            if url.lastPathComponent == "Empty.app" {
                return ""
            }
            return nil
        }

        let safariA = URL(fileURLWithPath: "/Applications/Safari.app")
        let safariB = URL(fileURLWithPath: "/Applications/Safari.app/")
        let empty = URL(fileURLWithPath: "/Applications/Empty.app")
        let missing = URL(fileURLWithPath: "/Applications/Missing.app")

        XCTAssertEqual(cache.bundleID(for: safariA), "com.apple.Safari")
        XCTAssertEqual(cache.bundleID(for: safariB), "com.apple.Safari")
        XCTAssertNil(cache.bundleID(for: empty))
        XCTAssertNil(cache.bundleID(for: empty))
        XCTAssertNil(cache.bundleID(for: missing))
        XCTAssertNil(cache.bundleID(for: missing))

        lock.lock()
        XCTAssertEqual(resolveCount, 3)
        lock.unlock()

        DispatchQueue.concurrentPerform(iterations: 64) { i in
            let url = URL(fileURLWithPath: "/Applications/App\(i % 4).app")
            _ = cache.bundleID(for: url)
        }
    }

    func testResolvedSelectionIndex() {
        let ids = ["com.a", "com.b", "com.c"]
        // Preserves bundleID even when index shifts
        XCTAssertEqual(
            WindowSwitcherController.resolvedSelectionIndex(
                previousBundleID: "com.b",
                previousIndex: 0,
                newBundleIDs: ids,
                fallbackToFirst: false
            ),
            1
        )
        // Grid mode: disappeared app clears selection
        XCTAssertNil(
            WindowSwitcherController.resolvedSelectionIndex(
                previousBundleID: "com.gone",
                previousIndex: 1,
                newBundleIDs: ids,
                fallbackToFirst: false
            )
        )
        // Compact MRU mode: disappeared app clamps to valid index
        XCTAssertEqual(
            WindowSwitcherController.resolvedSelectionIndex(
                previousBundleID: "com.gone",
                previousIndex: 5,
                newBundleIDs: ids,
                fallbackToFirst: true
            ),
            2
        )
        // Empty list always returns nil
        XCTAssertNil(
            WindowSwitcherController.resolvedSelectionIndex(
                previousBundleID: "com.a",
                previousIndex: 0,
                newBundleIDs: [],
                fallbackToFirst: true
            )
        )
    }

    func testShouldHandleAppTermination() {
        let selfID = "com.example.Tack"
        XCTAssertFalse(
            WindowSwitcherController.shouldHandleAppTermination(
                activationPolicy: .regular,
                bundleID: selfID,
                selfBundleID: selfID,
                hasCachedWindows: true,
                mruBundleIDs: [selfID],
                currentEntryBundleIDs: [selfID]
            )
        )
        XCTAssertTrue(
            WindowSwitcherController.shouldHandleAppTermination(
                activationPolicy: .regular,
                bundleID: "com.apple.Safari",
                selfBundleID: selfID,
                hasCachedWindows: false,
                mruBundleIDs: [],
                currentEntryBundleIDs: []
            )
        )
        XCTAssertTrue(
            WindowSwitcherController.shouldHandleAppTermination(
                activationPolicy: .prohibited,
                bundleID: "com.apple.Safari",
                selfBundleID: selfID,
                hasCachedWindows: true,
                mruBundleIDs: [],
                currentEntryBundleIDs: []
            )
        )
        XCTAssertTrue(
            WindowSwitcherController.shouldHandleAppTermination(
                activationPolicy: .prohibited,
                bundleID: "com.apple.Notes",
                selfBundleID: selfID,
                hasCachedWindows: false,
                mruBundleIDs: ["com.apple.Notes"],
                currentEntryBundleIDs: []
            )
        )
        XCTAssertFalse(
            WindowSwitcherController.shouldHandleAppTermination(
                activationPolicy: .accessory,
                bundleID: "com.apple.helper",
                selfBundleID: selfID,
                hasCachedWindows: false,
                mruBundleIDs: [],
                currentEntryBundleIDs: []
            )
        )
    }

    func testOtherSpaceCGWindowsFiltersGhostsAndDuplicates() {
        let usedWin = WindowSwitcherController.CGWinInfo(
            id: 100, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), name: "Used", isOnscreen: false, alpha: 1.0
        )
        let onscreenWin = WindowSwitcherController.CGWinInfo(
            id: 101, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), name: "Onscreen", isOnscreen: true, alpha: 1.0
        )
        let invisibleWin = WindowSwitcherController.CGWinInfo(
            id: 102, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), name: "AlphaZero", isOnscreen: false, alpha: 0.0
        )
        let noSpaceGhost = WindowSwitcherController.CGWinInfo(
            id: 103, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), name: "NoSpace", isOnscreen: false, alpha: 1.0
        )
        let activeSpaceGhost = WindowSwitcherController.CGWinInfo(
            id: 104, frame: CGRect(x: 0, y: 0, width: 1200, height: 800), name: "ActiveSpaceGhost", isOnscreen: false, alpha: 1.0
        )
        let otherDesktopWin = WindowSwitcherController.CGWinInfo(
            id: 105, frame: CGRect(x: 100, y: 100, width: 1200, height: 800), name: "OtherDesktop", isOnscreen: false, alpha: 1.0
        )
        let fullscreenWin = WindowSwitcherController.CGWinInfo(
            id: 106, frame: CGRect(x: -1800, y: 310, width: 1800, height: 1130), name: "", isOnscreen: false, alpha: 1.0
        )

        let inactiveMap: [Int: String] = [
            3: "UUID-A",
            55: "UUID-B",
        ]
        let fullscreenIDs: Set<Int> = [55]
        let spacesMap: [CGWindowID: [Int]] = [
            100: [3],
            101: [3],
            102: [3],
            103: [],
            104: [1],
            105: [3],
            106: [55],
        ]

        let result = WindowSwitcherController.otherSpaceCGWindows(
            from: [usedWin, onscreenWin, invisibleWin, noSpaceGhost, activeSpaceGhost, otherDesktopWin, fullscreenWin],
            excluding: [100],
            inactiveSpaceDisplayUUID: inactiveMap,
            fullscreenSpaceIDs: fullscreenIDs
        ) { wid in
            spacesMap[wid] ?? []
        }

        XCTAssertEqual(result, [
            WindowSwitcherController.OtherSpaceCGWindow(cg: otherDesktopWin, displayUUID: "UUID-A", isFullscreen: false),
            WindowSwitcherController.OtherSpaceCGWindow(cg: fullscreenWin, displayUUID: "UUID-B", isFullscreen: true),
        ])
    }

    func testOtherSpaceWindowTitlePriority() {
        XCTAssertEqual(
            WindowSwitcherController.otherSpaceWindowTitle(
                cgName: "  Live Title  ",
                cachedTitle: "Cached Title",
                isFullscreen: true,
                index: 1
            ),
            "Live Title"
        )
        XCTAssertEqual(
            WindowSwitcherController.otherSpaceWindowTitle(
                cgName: "   ",
                cachedTitle: "  Cached Title  ",
                isFullscreen: false,
                index: 2
            ),
            "Cached Title"
        )
        XCTAssertEqual(
            WindowSwitcherController.otherSpaceWindowTitle(
                cgName: "",
                cachedTitle: nil,
                isFullscreen: true,
                index: 1
            ),
            "全屏窗口 1"
        )
        XCTAssertEqual(
            WindowSwitcherController.otherSpaceWindowTitle(
                cgName: "",
                cachedTitle: "",
                isFullscreen: false,
                index: 3
            ),
            "窗口 3"
        )
    }

    func testFilterIncludesOtherSpaceWindowWithDisplayOverride() {
        let onA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            isCocoa: false,
            minimized: false,
            isOnscreen: true
        )
        // Negative offscreen coordinates (-1800, 310), attributed to Display A via overrideScreenIndex = 0
        let fullscreenOtherSpaceOnA = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: -1800, y: 310, width: 1800, height: 1130),
            isCocoa: false,
            minimized: false,
            isOnscreen: false,
            isOnOtherSpace: true,
            overrideScreenIndex: 0
        )
        // Plain offscreen ghost window should still be excluded
        let ghost = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: 200, y: 200, width: 640, height: 480),
            isCocoa: false,
            minimized: false,
            isOnscreen: false
        )

        let resA = WindowSwitcherController.filterWindows(
            [onA, fullscreenOtherSpaceOnA, ghost],
            appIsHidden: false,
            targetScreenIndex: 0,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        )
        XCTAssertEqual(resA, .init(keptIndices: [0, 1], totalCount: 2, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: resA.keptIndices.count, totalCount: resA.totalCount), "2")

        // When attributed to Display B (overrideScreenIndex = 1), Display A shows 1/2
        let fullscreenOtherSpaceOnB = WindowSwitcherController.ScreenFilterWindow(
            frame: CGRect(x: -1800, y: 310, width: 1800, height: 1130),
            isCocoa: false,
            minimized: false,
            isOnscreen: false,
            isOnOtherSpace: true,
            overrideScreenIndex: 1
        )
        let resSplitA = WindowSwitcherController.filterWindows(
            [onA, fullscreenOtherSpaceOnB, ghost],
            appIsHidden: false,
            targetScreenIndex: 0,
            screenFramesCocoa: screens,
            primaryTop: primaryTop
        )
        XCTAssertEqual(resSplitA, .init(keptIndices: [0], totalCount: 2, showApp: true))
        XCTAssertEqual(WindowSwitcherController.windowBadgeText(visibleCount: resSplitA.keptIndices.count, totalCount: resSplitA.totalCount), "1/2")
    }

    func testMissingThumbnailIDsPreservesOrderAndDeduplicates() {
        let missing = WindowSwitcherController.missingThumbnailIDs(
            requested: [10, 20, 30, 20, 40],
            captured: [20, 99]
        )
        XCTAssertEqual(missing, [10, 30, 40])
    }

    func testDownscaleThumbnailPreservesAspectAndSkipsSmallImages() {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        func makeImage(width: Int, height: Int) -> CGImage {
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return ctx.makeImage()!
        }

        let small = makeImage(width: 200, height: 120)
        let keptSmall = WindowSwitcherController.downscaleThumbnail(small, maxWidth: 336, maxHeight: 192)
        XCTAssertEqual(keptSmall?.width, 200)
        XCTAssertEqual(keptSmall?.height, 120)

        let large = makeImage(width: 1920, height: 1080)
        let scaled = WindowSwitcherController.downscaleThumbnail(large, maxWidth: 336, maxHeight: 192)
        XCTAssertNotNil(scaled)
        XCTAssertEqual(scaled?.width, 336)
        XCTAssertEqual(scaled?.height, 189)
    }
}
