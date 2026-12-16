import CoreGraphics
import XCTest
@testable import Gesture

final class GestureCursorTests: XCTestCase {
    func testConvertGestureEventToMouseMoved() throws {
        let point = CGPoint(x: 345.5, y: 678.25)
        for mouseType: CGEventType in [.rightMouseDragged, .rightMouseUp] {
            let event = try XCTUnwrap(CGEvent(
                mouseEventSource: nil,
                mouseType: mouseType,
                mouseCursorPosition: point,
                mouseButton: .right
            ))
            event.setIntegerValueField(.mouseEventButtonNumber, value: 1)
            event.setIntegerValueField(.mouseEventClickState, value: 2)

            convertGestureEventToMouseMoved(event)

            XCTAssertEqual(event.type, .mouseMoved)
            XCTAssertEqual(event.location.x, point.x, accuracy: 0.001)
            XCTAssertEqual(event.location.y, point.y, accuracy: 0.001)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventButtonNumber), 0)
            XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 0)
        }
    }

    func testResolveGestureWheelDelta() {
        XCTAssertEqual(resolveGestureWheelDelta(10, isContinuous: false, reverseScroll: true), -10)
        XCTAssertEqual(resolveGestureWheelDelta(-10, isContinuous: false, reverseScroll: true), 10)
        XCTAssertEqual(resolveGestureWheelDelta(10, isContinuous: false, reverseScroll: false), 10)
        XCTAssertEqual(resolveGestureWheelDelta(10, isContinuous: true, reverseScroll: true), 10)
    }

    func testShouldBypassRightGesture() {
        XCTAssertTrue(shouldBypassRightGesture(flags: [.maskAlternate]))
        XCTAssertTrue(shouldBypassRightGesture(flags: [.maskAlternate, .maskShift]))
        XCTAssertFalse(shouldBypassRightGesture(flags: []))
        XCTAssertFalse(shouldBypassRightGesture(flags: [.maskCommand, .maskControl]))
    }
}
