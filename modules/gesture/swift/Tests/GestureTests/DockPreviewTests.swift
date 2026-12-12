import AppKit
import XCTest
@testable import Gesture

final class DockPreviewTests: XCTestCase {
    func testPlacementOnSecondaryDisplay() {
        let screen = CGRect(x: -1440, y: -90, width: 1440, height: 900)
        let area = screen.insetBy(dx: 60, dy: 60)
        func preview(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            let rect = DockTarget.previewFrame(icon: CGRect(x: x, y: y, width: 50, height: 50),
                screen: screen, visible: area, size: CGSize(width: 560, height: 180))
            XCTAssertTrue(area.contains(rect))
            return rect
        }
        XCTAssertEqual(preview(-800, -90).minY, area.minY)
        XCTAssertEqual(preview(-1440, 360).minX, area.minX)
        XCTAssertEqual(preview(-50, 360).maxX, area.maxX)
        XCTAssertEqual(preview(-130, -90).maxX, area.maxX)
    }
}
