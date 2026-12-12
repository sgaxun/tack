import XCTest
import AppKit
@testable import Gesture

final class LayoutTests: XCTestCase {
    @MainActor func testLocalWindowRestoresOriginalFrameAfterMultipleLayouts() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let area = screen.visibleFrame
        let window = NSWindow(contentRect: area.insetBy(dx: area.width / 4, dy: area.height / 4),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        let original = window.frame
        let layout = WindowLayout()
        layout.performLocal("maximize", on: window)
        XCTAssertEqual(window.frame, area)
        layout.performLocal("left", on: window)
        XCTAssertEqual(window.frame.width, area.width / 2, accuracy: 1)
        layout.performLocal("restore", on: window)
        XCTAssertEqual(window.frame, original)
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(tackDocumentWindow(window))
    }

    func testOnlySameWindowTranslationTriggersLayout() {
        func snapshot(_ x: CGFloat, _ width: CGFloat = 800, _ id: CGWindowID = 3) -> LayoutSnapshot {
            LayoutSnapshot(id: id, pid: 42, bundle: "test", frame: CGRect(x: x, y: 0, width: width, height: 500))
        }
        let initial = snapshot(20)
        XCTAssertFalse(initial.moved(to: snapshot(20)))
        XCTAssertFalse(initial.moved(to: snapshot(21)))
        XCTAssertFalse(initial.moved(to: snapshot(50, 770)))
        XCTAssertFalse(initial.moved(to: snapshot(200, 800, 4)))
        XCTAssertTrue(initial.moved(to: snapshot(200)))
        XCTAssertTrue(initial.matches(snapshot(21).frame))
        XCTAssertFalse(initial.matches(snapshot(200).frame))
        var quick = WindowLayout.Drag([snapshot(10, 800, 9), initial])
        XCTAssertFalse(quick.hasDragged)
        XCTAssertTrue(quick.sample(at: 10) { $0.id == 9 ? $0 : snapshot(200) })
        XCTAssertEqual(quick.selected?.id, initial.id)
        XCTAssertTrue(quick.moving)
        XCTAssertTrue(quick.hasDragged)
        var slow = WindowLayout.Drag([initial])
        XCTAssertTrue(slow.sample(at: 10) { _ in initial })
        XCTAssertFalse(slow.moving)
        XCTAssertTrue(slow.hasDragged)
        XCTAssertTrue(slow.sample(at: 10.01) { _ in XCTFail("redundant server query"); return nil })
        XCTAssertTrue(slow.sample(at: 10.05) { _ in snapshot(70) })
        XCTAssertTrue(slow.moving)
        var resize = WindowLayout.Drag([initial])
        XCTAssertFalse(resize.sample(at: 10) { _ in snapshot(10, 810) })
    }

    @MainActor
    func testDropWithoutPreviousPreview() throws {
        guard let screen = NSScreen.screens.first, screen.visibleFrame.width > 600 else {
            throw XCTSkip("No suitable test display")
        }
        let overlay = LayoutOverlay()
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        for (offset, action) in [(-240, "maximize"), (-190, "center"), (-147, "left"),
                                 (-119, "right"), (240, "restore")] {
            let point = NSPoint(x: floor(screen.visibleFrame.midX) + CGFloat(offset), y: floor(top) - 44)
            XCTAssertEqual(overlay.choose(point: point, screen: screen, island: true, edges: false, show: false), action)
            XCTAssertNil(overlay.choose(point: point, screen: screen, island: false, edges: true, show: false))
        }
    }

    let area = CGRect(x: -1920, y: 113, width: 1919, height: 1041)
    func tile(_ action: String, gap: CGFloat = 7) -> CGRect {
        LayoutGeometry.tile(action, in: area, size: CGSize(width: 834, height: 588), gap: gap)!
    }

    func testGapAndSharedBoundaries() {
        for gap: CGFloat in [0, 7, 32] {
            let all = area.insetBy(dx: gap, dy: gap)
            XCTAssertEqual(tile("maximize", gap: gap), all)
            for row in [["left", "right"], ["third_left", "third_center", "third_right"],
                        ["two_left", "third_right"], ["third_left", "two_right"]] {
                let cells = row.map { tile($0, gap: gap) }
                XCTAssertEqual(cells.first!.minX, all.minX)
                XCTAssertEqual(cells.last!.maxX, all.maxX)
                for (a, b) in zip(cells, cells.dropFirst()) { XCTAssertEqual(b.minX - a.maxX, gap) }
            }
            for suffix in ["", "_left", "_right"] {
                let top = tile("top" + suffix, gap: gap), bottom = tile("bottom" + suffix, gap: gap)
                XCTAssertEqual(top.minY - bottom.maxY, gap)
                XCTAssertEqual(top.maxY, all.maxY)
                XCTAssertEqual(bottom.minY, all.minY)
                XCTAssertEqual(top.minX, bottom.minX)
                XCTAssertEqual(top.width, bottom.width)
            }
        }
    }

    func testMultiScreen() {
        let other = CGRect(x: 0, y: -800, width: 1280, height: 800)
        let frame = tile("center")
        XCTAssertEqual(frame.midX, area.midX, accuracy: 0.5)
        XCTAssertEqual(frame.midY, area.midY, accuracy: 0.5)
        XCTAssertEqual(LayoutGeometry.screenIndex(for: frame, in: [other, area]), 1)
        let ax = LayoutGeometry.flip(frame, primaryTop: 900)
        XCTAssertEqual(LayoutGeometry.flip(ax, primaryTop: 900), frame)
        XCTAssertEqual(LayoutGeometry.transfer(area, from: area, to: other), other)
        let moved = LayoutGeometry.transfer(frame, from: area, to: other)
        XCTAssertTrue(other.contains(moved))
        XCTAssertEqual(moved.midX, other.midX, accuracy: 1)
        XCTAssertEqual(LayoutGeometry.fit(area, inside: other), other)
    }

    func testEdgesOnOffsetDisplay() {
        let x = area.minX, y = area.minY, w = area.maxX, h = area.maxY
        func edge(_ x: CGFloat, _ y: CGFloat) -> String? {
            LayoutGeometry.edge(at: CGPoint(x: x, y: y), in: area)
        }
        XCTAssertEqual(edge(x, area.midY), "left")
        XCTAssertEqual(edge(w, area.midY), "right")
        XCTAssertEqual(edge(area.midX, h), "maximize")
        XCTAssertEqual(edge(area.midX, y), "bottom")
        XCTAssertEqual(edge(x + 2, h - 45), "top_left")
        XCTAssertEqual(edge(w - 2, h - 2), "top_right")
        XCTAssertEqual(edge(x, y), "bottom_left")
        XCTAssertEqual(edge(w, y), "bottom_right")
        XCTAssertNil(edge(x - 1, y))
        XCTAssertNil(edge(x + 20, y + 20))
    }
}
