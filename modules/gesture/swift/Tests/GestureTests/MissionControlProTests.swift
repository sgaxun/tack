import XCTest
import AppKit
@testable import Gesture

final class MissionControlProTests: XCTestCase {
    private let point = CGPoint(x: 50, y: 50)
    private func tile(_ id: CGWindowID?, _ title: String, x: CGFloat = 0) -> MissionTile {
        MissionTile(frame: CGRect(x: x, y: 0, width: 100, height: 100),
                    number: id, bundle: "org.example", title: title)
    }

    func testUniqueHover() {
        let a = tile(1, "A")
        XCTAssertEqual(MissionTile.hovered([a, tile(2, "A", x: 120)], at: point), a)
        XCTAssertNil(MissionTile.hovered([a, tile(2, "B")], at: point))
        XCTAssertNil(MissionTile.hovered([a, tile(1, "B", x: 120)], at: point))
        XCTAssertNil(MissionTile.hovered([tile(0, "B")], at: point))
        XCTAssertNil(MissionTile.hovered([tile(1, "B", x: 120)], at: point))
        XCTAssertNil(MissionTile.hovered([], at: point))
    }

    func testLegacyRequiresUniqueExactTitle() {
        let a = tile(nil, "A")
        XCTAssertNil(MissionTile.hovered([a, tile(nil, "A", x: 120)], at: point))
        XCTAssertNil(MissionTile.hovered([tile(nil, " ")], at: point))
        XCTAssertEqual(MissionTile.hovered([a], at: point), a)
        XCTAssertFalse(a.accepts(id: 3, owner: "org.example", name: "AA", excluded: []))
        XCTAssertFalse(a.accepts(id: 3, owner: "org.example", name: nil, excluded: []))
        XCTAssertTrue(a.accepts(id: 3, owner: "org.example", name: "A", excluded: []))
    }

    func testOwnerAndExclusions() {
        let a = tile(3, "A")
        XCTAssertFalse(a.accepts(id: 3, owner: "org.other", name: "A", excluded: []))
        XCTAssertFalse(a.accepts(id: 3, owner: "org.example", name: "A", excluded: ["org.example"]))
        XCTAssertFalse(a.accepts(id: 4, owner: "org.example", name: "A", excluded: []))
        XCTAssertTrue(a.accepts(id: 3, owner: "org.example", name: nil, excluded: []))
    }

    func testKeyPairs() {
        var keys = MissionKeys()
        for code: Int64 in [12, 13] {
            let down = keys.consume(code: code, up: false, repeated: false, flags: .maskCommand) { true }
            XCTAssertTrue(down.eat)
            XCTAssertTrue(down.perform)
            let again = keys.consume(code: code, up: false, repeated: true, flags: []) { false }
            XCTAssertTrue(again.eat)
            XCTAssertFalse(again.perform)
            let up = keys.consume(code: code, up: true, repeated: false, flags: []) { false }
            XCTAssertTrue(up.eat)
            XCTAssertFalse(up.perform)
            XCTAssertFalse(keys.consume(code: code, up: false, repeated: false, flags: .maskCommand) { false }.eat)
            XCTAssertFalse(keys.consume(code: code, up: true, repeated: false, flags: []) { true }.eat)
        }
    }

    func testModifiers() {
        var keys = MissionKeys()
        for flag: CGEventFlags in [.maskAlternate, .maskShift, .maskControl, .maskSecondaryFn] {
            XCTAssertFalse(keys.consume(code: 13, up: false, repeated: false, flags: [.maskCommand, flag]) { true }.eat)
        }
        XCTAssertFalse(keys.consume(code: 14, up: false, repeated: false, flags: .maskCommand) { true }.eat)
        XCTAssertFalse(keys.consume(code: 13, up: false, repeated: false, flags: []) { true }.eat)
    }
}
