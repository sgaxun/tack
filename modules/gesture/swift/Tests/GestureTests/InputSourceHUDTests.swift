import AppKit
import XCTest
@testable import Gesture

final class InputSourceHUDTests: XCTestCase {
    func testFormatTextCursor() {
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "豆包", fullName: "豆包输入法", position: "cursor"), "豆包")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: " ABC ", fullName: "ABC", position: "cursor"), "ABC")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "", fullName: "简体拼音", position: "cursor"), "简体拼音")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "", fullName: "", position: "cursor"), "")
    }

    func testFormatTextBottom() {
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "豆包", fullName: "豆包输入法", position: "bottom"), "豆包输入法")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "ABC", fullName: "ABC", position: "bottom"), "ABC")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "", fullName: "简体拼音", position: "bottom"), "简体拼音")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "微信", fullName: "", position: "bottom"), "微信")
        XCTAssertEqual(InputSourceHUDController.formatText(shortLabel: "", fullName: "", position: "bottom"), "")
    }

    func testComputeOriginBottomCentered() {
        let visible = NSRect(x: 0, y: 24, width: 1440, height: 876)
        let size = NSSize(width: 120, height: 38)
        let origin = InputSourceHUDController.computeOrigin(
            panelSize: size,
            position: "bottom",
            anchorPoint: NSPoint(x: 100, y: 500),
            visibleFrame: visible
        )
        XCTAssertEqual(origin.x, 660)
        XCTAssertEqual(origin.y, 112)
    }

    func testComputeOriginCursorOffsetAndEdgeFlip() {
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let size = NSSize(width: 40, height: 28)

        let normal = InputSourceHUDController.computeOrigin(
            panelSize: size,
            position: "cursor",
            anchorPoint: NSPoint(x: 400, y: 500),
            visibleFrame: visible
        )
        XCTAssertEqual(normal.x, 414)
        XCTAssertEqual(normal.y, 462)

        let bottomRight = InputSourceHUDController.computeOrigin(
            panelSize: size,
            position: "cursor",
            anchorPoint: NSPoint(x: 980, y: 20),
            visibleFrame: visible
        )
        XCTAssertEqual(bottomRight.x, 926)
        XCTAssertEqual(bottomRight.y, 38)
        XCTAssertGreaterThanOrEqual(bottomRight.x, visible.minX + 10)
        XCTAssertLessThanOrEqual(bottomRight.x + size.width, visible.maxX - 10)
        XCTAssertGreaterThanOrEqual(bottomRight.y, visible.minY + 10)
        XCTAssertLessThanOrEqual(bottomRight.y + size.height, visible.maxY - 10)
    }
}
