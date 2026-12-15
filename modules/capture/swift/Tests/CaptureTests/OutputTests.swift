import AppKit
import XCTest
import CoreImage
import ImageIO
@testable import Capture

final class OutputTests: XCTestCase {
    func testQRTextFormats() {
        let s = "Tack Test 2026"
        XCTAssertEqual(QRText.formats.indices.map { QRText.format(s, as: $0) },
                       [s, "tackTest2026", "tack_test_2026", "TackTest2026", "TACK_TEST_2026", "tack-test-2026"])
        XCTAssertEqual(QRText.format("https://example.org/Ab?x=1", as: 0), "https://example.org/Ab?x=1")
        XCTAssertEqual(QRText.format("中文 testCase", as: 2), "中文_test_case")
    }

    @MainActor func testQRPanelAutoCopyIsOptInAndSingleOnly() throws {
        _ = NSApplication.shared
        let image = try fixture()
        let board = NSPasteboard.withUniqueName()
        let suite = "Tack.QRTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let result = QRResults(board: board, defaults: defaults)
        defer {
            result.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        board.setString("before", forType: .string)
        result.show(["Tack Test"], image: image) { _ in }
        XCTAssertEqual(board.string(forType: .string), "before")
        defaults.set(true, forKey: "capture.qr.autoCopy")
        result.show(["one", "two"], image: image) { _ in }
        XCTAssertEqual(board.string(forType: .string), "before")
        result.show(["Tack Test"], image: image) { _ in }
        XCTAssertEqual(board.string(forType: .string), "Tack Test")
        result.hide()
        XCTAssertFalse(result.isVisible)
    }

    private func fixture() throws -> CGImage {
        let values = ["https://example.org/tack", "Tack 测试"]
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        var image = CIImage(color: .white).cropped(to: bounds)
        for (i, value) in values.enumerated() {
            let qr = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator",
                parameters: ["inputMessage": Data(value.utf8)])?.outputImage)
            let scale = floor(300 / qr.extent.width)
            image = qr.transformed(by: CGAffineTransform(translationX: CGFloat(i * 400 + 50), y: 50)
                .scaledBy(x: scale, y: scale)).composited(over: image)
        }
        return try XCTUnwrap(CIContext().createCGImage(image, from: bounds))
    }

    @MainActor func testPrivateClipboardRoundTrip() throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("not an image", forType: .string)
        XCTAssertNil(ImageExporter.clipboardImage(from: board))
        let input = try fixture()
        XCTAssertTrue(ImageExporter.copy(input, to: board))
        let result = try XCTUnwrap(ImageExporter.clipboardImage(from: board))
        XCTAssertEqual(result.width, input.width)
        XCTAssertEqual(result.height, input.height)
        XCTAssertEqual(Set(try QRCode.decode(result)), ["https://example.org/tack", "Tack 测试"])
    }

    func testMultipleQR() throws {
        let image = try fixture()
        XCTAssertEqual(Set(try QRCode.decode(image)), ["https://example.org/tack", "Tack 测试"])
        XCTAssertNil(QRCode.webURL("file:///private/tmp/foo"))
        XCTAssertNil(QRCode.webURL("javascript:alert(1)"))
        XCTAssertNil(QRCode.webURL("https://example.org@other.example"))
        XCTAssertNotNil(QRCode.webURL("https://example.org/tack"))
    }

    func testSaveRoundTripAndCollision() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = ImageExporter.bordered(try fixture())
        let date = Date()
        var config = Options(directory: dir.path, format: "png", prefix: "测试", shelfMode: "off",
                             shelfDisplay: "", shelfCorner: "topRight", quality: 95, scale: 100, opacity: 100, duration: 60,
                             capacity: 5, border: true, sound: false, doubleLeftAction: "copy", singleRightAction: "none",
                             doubleRightAction: "cancel", crosshair: true, magnifier: true,
                             cursor: false, hint: true, shadow: false, pinBorder: true, pinShadow: false,
                             rounded: false, doubleClose: true, restore: false, reverse: false, hover: false,
                             removeOnDrop: false)
        for format in ["png", "jpeg"] {
            config.format = format
            let first = try ImageExporter.save(image, options: config, date: date)
            let next = try ImageExporter.save(image, options: config, date: date)
            XCTAssertNotEqual(first, next)
            let chosen = dir.appendingPathComponent("自定义").appendingPathExtension(format)
            XCTAssertEqual(try ImageExporter.save(image, options: config, to: chosen), chosen)
            XCTAssertEqual(try Data(contentsOf: chosen), try Data(contentsOf: first))
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(first as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public." + format)
            let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(output.width, 800)
            XCTAssertEqual(output.height, 400)
            XCTAssertEqual(try QRCode.decode(output).count, 2)
        }
    }
}
