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
}
