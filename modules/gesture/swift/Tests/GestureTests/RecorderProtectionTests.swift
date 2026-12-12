import AppKit
import XCTest
@testable import Gesture

final class RecorderProtectionTests: XCTestCase {
    func testOnlyNewStrokesOnPadBypassRecognition() {
        var protection = RecorderProtection()
        XCTAssertFalse(protection.bypass(.rightMouseDown, local: true, tracking: false))
        protection.overPad = true
        XCTAssertTrue(protection.bypass(.rightMouseDown, local: true, tracking: false))
        XCTAssertFalse(protection.bypass(.rightMouseDown, local: false, tracking: false))
        for event in [CGEventType.rightMouseDragged, .rightMouseUp, .scrollWheel, .keyDown] {
            XCTAssertFalse(protection.bypass(event, local: true, tracking: true))
        }
    }

    func testShortcutCaptureIsLocalAndTemporary() {
        var protection = RecorderProtection()
        for event in [CGEventType.keyDown, .keyUp] {
            protection.shortcut = true
            XCTAssertTrue(protection.bypass(event, local: true, tracking: false))
            XCTAssertFalse(protection.bypass(event, local: false, tracking: false))
            XCTAssertFalse(protection.bypass(.rightMouseDown, local: true, tracking: false))
            protection.shortcut = false
            XCTAssertFalse(protection.bypass(event, local: true, tracking: false))
        }
    }
}
