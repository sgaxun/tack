import CoreGraphics
import XCTest
@testable import Gesture

final class MouseWheelTests: XCTestCase {
    func testCaptureKeepsPreferencesAndSuppressesRightDragGestures() {
        XCTAssertTrue(usesMouseWheelPreferences(captureActive: true, tracking: false))
        XCTAssertTrue(usesMouseWheelPreferences(captureActive: true, tracking: true))
        XCTAssertTrue(usesMouseWheelPreferences(captureActive: false, tracking: false))
        XCTAssertFalse(usesMouseWheelPreferences(captureActive: false, tracking: true))
    }

    private func wheel() throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                          wheel1: 2, wheel2: 3, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 20)
        return event
    }

    func testMouseDirectionAndSpeed() throws {
        let event = try wheel()
        let fixed = event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1)
        applyMouseWheelPreferences(event, reverse: true, speed: 1)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -2)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -20)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1), -fixed)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis2), 3)
        applyMouseWheelPreferences(event, reverse: false, speed: 1.5)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -3)
    }

    func testContinuousAndAutomaticScrollAreUnchanged() throws {
        for (field, value): (CGEventField, Int64) in [(.scrollWheelEventIsContinuous, 1),
                                                      (.eventSourceUserData, 0x5441434B)] {
            let event = try wheel()
            event.setIntegerValueField(field, value: value)
            applyMouseWheelPreferences(event, reverse: true, speed: 2)
            XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), 2)
            XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 20)
        }
    }

    func testSmoothScrollStateAccumulatesDecaysAndResetsOnReverse() {
        var state = SmoothScrollState()
        state.enqueue(dx: 0, dy: 40)
        var totalY: Int32 = 0
        var active = true
        var ticks = 0
        while active && ticks < 200 {
            let res = state.step()
            totalY += res.dy
            active = res.active
            ticks += 1
        }
        XCTAssertFalse(active)
        XCTAssertEqual(totalY, 40)

        state.enqueue(dx: 0, dy: 100)
        _ = state.step()
        XCTAssertGreaterThan(state.remainingY, 0)
        state.enqueue(dx: 0, dy: -20)
        XCTAssertEqual(state.remainingY, -20)
    }

    func testComputeSmoothWheelPixelsWithReverseAndShift() {
        let normal = computeSmoothWheelPixels(
            deltaAxis1: 3, pointDeltaAxis1: 30, deltaAxis2: 0, pointDeltaAxis2: 0,
            reverse: true, speed: 1.5, shiftPressed: false
        )
        XCTAssertEqual(normal.dx, 0)
        XCTAssertEqual(normal.dy, -45)

        let shifted = computeSmoothWheelPixels(
            deltaAxis1: 2, pointDeltaAxis1: 20, deltaAxis2: 0, pointDeltaAxis2: 0,
            reverse: false, speed: 1.0, shiftPressed: true
        )
        XCTAssertEqual(shifted.dx, 20)
        XCTAssertEqual(shifted.dy, 0)
    }
}
