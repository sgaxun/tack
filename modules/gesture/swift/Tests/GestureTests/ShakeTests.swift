import XCTest
@testable import Gesture

final class ShakeTests: XCTestCase {
    func testDelayedHideDespiteFalseReturn() {
        final class App: ShakeApplication {
            var isTerminated = false
            var isHidden = false
            var restores = 0
            func hide() -> Bool { false }
            func unhide() -> Bool { restores += 1; return false }
        }
        let delayed = App(), alreadyHidden = App(), refused = App(), quit = App()
        alreadyHidden.isHidden = true
        var session = ShakeSession()
        for app in [delayed, alreadyHidden, refused, quit] { session.hide(app) }
        delayed.isHidden = true
        quit.isTerminated = true
        session.reconcile()
        XCTAssertEqual(session.targets.count, 1)
        session.restore()
        XCTAssertEqual(delayed.restores, 1)
        XCTAssertEqual(alreadyHidden.restores + refused.restores + quit.restores, 0)
        delayed.isHidden = false
        session.reconcile()
        XCTAssertTrue(session.targets.isEmpty)
    }

    private func detects(_ xs: [CGFloat], interval: Double = 0.105, dy: CGFloat = 0) -> Bool {
        var motion = ShakeMotion()
        for (i, x) in xs.enumerated() {
            if motion.push(CGPoint(x: x, y: CGFloat(i) * dy), at: Double(i) * interval) { return true }
        }
        return false
    }

    func testHorizontalShakes() {
        XCTAssertTrue(detects([0, 80, -15, 70, 0], dy: 4))
        XCTAssertTrue(detects([-900, -970, -900, -980, -915]))
        XCTAssertTrue(detects([0, 55, 80, 71, 29, -10, 100, 0]))
    }

    func testShakeAgainWithoutReleasingTitleBar() {
        var motion = ShakeMotion()
        var triggers = [Int]()
        for (i, x) in [0, 80, 0, 80, 0, 80, 0, 80, 0, 80, 0, 80, 0].enumerated() {
            let time = Double(i) * 0.09 + (i >= 8 ? 0.4 : 0)
            if motion.push(CGPoint(x: x, y: 20), at: time) { triggers.append(i) }
        }
        XCTAssertEqual(triggers, [4, 12])
    }

    func testNormalDragsAreIgnored() {
        XCTAssertFalse(detects([0, 100, 99, 102, 70, 115, 200]))
        XCTAssertFalse(detects([0, 100, 0, 100]))
        XCTAssertFalse(detects([0, 75, 0, 75, 0], interval: 0.35))
        XCTAssertFalse(detects([0, 75, 0, 75, 0], interval: 0.26))
        XCTAssertFalse(detects([0, 75, 0, 75, 0], dy: 70))
    }
}
