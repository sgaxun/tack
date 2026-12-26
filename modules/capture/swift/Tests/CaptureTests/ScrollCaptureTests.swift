import XCTest
import CoreGraphics
@testable import Capture

final class ScrollCaptureTests: XCTestCase {
    private func frame(_ start: Int, height: Int = 180, header: Int = 0, footer: Int = 0,
                       sparse: Bool = false) -> CGImage {
        let width = 96
        var data = Data()
        for y in 0..<height {
            let row = y < header ? y + 20000 : (y >= height - footer ? height - y + 40000 : start + y)
            var seed = UInt32(row + 1) &* 2654435761
            for _ in 0..<width {
                seed = seed &* 1664525 &+ 1013904223
                let value = sparse && row % 24 > 6 ? UInt32.max : seed
                data.append(UInt8(truncatingIfNeeded: value >> 24))
                data.append(UInt8(truncatingIfNeeded: value >> 16))
                data.append(UInt8(truncatingIfNeeded: value >> 8))
                data.append(255)
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: data as CFData)!, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)!
    }

    func testFixedEdgesVariableStepsAndBottom() throws {
        var stitcher = ScrollStitcher()
        func page(_ y: Int) -> CGImage { frame(y, header: 27, footer: 19) }
        XCTAssertEqual(stitcher.append(page(0)), .first)
        XCTAssertEqual(stitcher.append(page(47)), .advanced(47))
        XCTAssertEqual(stitcher.append(page(47)), .duplicate)
        XCTAssertEqual(stitcher.append(page(128)), .advanced(81))
        XCTAssertEqual(stitcher.append(page(129)), .advanced(1))
        for _ in 0..<5 { XCTAssertEqual(stitcher.append(page(129)), .duplicate) }
        XCTAssertNotNil(stitcher.preview())
        let result = try XCTUnwrap(stitcher.image())
        XCTAssertEqual(result.height, 309)
        let expected = frame(0, height: 309, header: 27, footer: 19)
        XCTAssertEqual(result.dataProvider!.data! as Data, expected.dataProvider!.data! as Data)
    }

    func testSparseRowsAndUnrelatedFrames() throws {
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.append(frame(0, sparse: true)), .first)
        XCTAssertEqual(stitcher.append(frame(61, sparse: true)), .advanced(61))
        XCTAssertEqual(stitcher.append(frame(0, sparse: true)), .unmatched)
        XCTAssertEqual(stitcher.append(frame(900)), .unmatched)
        XCTAssertEqual(stitcher.append(frame(61, sparse: true)), .duplicate)
        let image = try XCTUnwrap(stitcher.image())
        XCTAssertEqual(image.dataProvider!.data! as Data, frame(0, height: 241, sparse: true).dataProvider!.data! as Data)
    }

    func testLimitsPreserveLastFrame() {
        var stitcher = ScrollStitcher(pixelLimit: 96 * 200)
        XCTAssertNil(stitcher.image())
        XCTAssertEqual(stitcher.append(frame(0)), .first)
        XCTAssertEqual(stitcher.append(frame(50)), .limit)
        XCTAssertEqual(stitcher.append(frame(0, height: 179)), .limit)
        XCTAssertEqual(stitcher.height, 180)
    }

    func testOnlyAutomaticStopsOnConsecutiveDuplicates() {
        var progress = ScrollProgress()
        XCTAssertEqual(progress.update(.first, automatic: true), .refresh)
        for _ in 0..<3 { XCTAssertEqual(progress.update(.duplicate, automatic: true), .idle) }
        XCTAssertEqual(progress.update(.advanced(1), automatic: true), .refresh)
        for _ in 0..<3 { XCTAssertEqual(progress.update(.duplicate, automatic: true), .idle) }
        XCTAssertEqual(progress.update(.duplicate, automatic: true), .bottom)
        XCTAssertTrue(progress.moved)
        var manual = ScrollProgress()
        for _ in 0..<10 { XCTAssertEqual(manual.update(.duplicate, automatic: false), .idle) }
    }

    func testManualRecoveryAfterLostOverlap() {
        var progress = ScrollProgress()
        XCTAssertEqual(progress.update(.first, automatic: false), .refresh)
        for _ in 0..<12 { XCTAssertEqual(progress.update(.unmatched, automatic: false), .retry) }
        XCTAssertEqual(progress.update(.advanced(20), automatic: false), .refresh)
        XCTAssertEqual(progress.missed, 0)
        XCTAssertTrue(progress.moved)
    }

    func testSparseChatWithOnlyThreeDistinctRowsInOverlap() throws {
        let source = frame(0, height: 1050)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 96, height: 1050, bitsPerComponent: 8,
            bytesPerRow: 384, space: source.colorSpace!, bitmapInfo: source.bitmapInfo.rawValue))
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: 96, height: 1050))
        ctx.setFillColor(gray: 0.06, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 450, width: 96, height: 72))
        ctx.fill(CGRect(x: 0, y: 525, width: 96, height: 75))
        let page = try XCTUnwrap(ctx.makeImage())
        var stitcher = ScrollStitcher()
        for y in [0, 450] {
            let crop = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: y, width: 96, height: 600)))
            XCTAssertEqual(stitcher.append(crop), y == 0 ? .first : .advanced(y))
        }
        let result = try XCTUnwrap(stitcher.image())
        XCTAssertEqual(result.dataProvider!.data! as Data, page.dataProvider!.data! as Data)
    }

    func testMatchingRetriesAreBoundedAndResetOnRecovery() {
        var progress = ScrollProgress()
        for _ in 0..<4 { XCTAssertEqual(progress.update(.unmatched, automatic: true), .retry) }
        XCTAssertEqual(progress.update(.advanced(5), automatic: true), .refresh)
        for _ in 0..<4 { XCTAssertEqual(progress.update(.unmatched, automatic: true), .retry) }
        XCTAssertEqual(progress.update(.unmatched, automatic: true), .pauseAutomatic)
        XCTAssertEqual(progress.update(.unmatched, automatic: false), .retry)
        XCTAssertEqual(progress.update(.advanced(5), automatic: false), .refresh)
    }

    func testDirectionalStitchingAndThumbnail() throws {
        for direction in ScrollDirection.allCases {
            let first = try XCTUnwrap(direction.rotate(frame(0), inverse: true))
            let next = try XCTUnwrap(direction.rotate(frame(55), inverse: true))
            let expected = try XCTUnwrap(direction.rotate(frame(0, height: 235), inverse: true))
            var stitcher = ScrollStitcher(direction: direction)
            XCTAssertEqual(stitcher.append(first), .first)
            XCTAssertEqual(stitcher.append(next), .advanced(55))
            XCTAssertEqual(stitcher.append(next), .duplicate)
            for output in [stitcher.image(), stitcher.preview()] {
                let result = try XCTUnwrap(output)
                XCTAssertEqual(result.width, direction.horizontal ? 235 : 96)
                XCTAssertEqual(result.height, direction.horizontal ? 96 : 235)
                XCTAssertEqual(result.dataProvider!.data! as Data, expected.dataProvider!.data! as Data)
            }
        }
    }

    func testWheelAxesAndActionContract() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        XCTAssertEqual(ScrollDirection.up.wheel(in: rect).vertical, 32)
        XCTAssertEqual(ScrollDirection.down.wheel(in: rect).vertical, -32)
        XCTAssertEqual(ScrollDirection.right.wheel(in: rect).horizontal, -64)
        XCTAssertEqual(ScrollDirection.left.wheel(in: rect).horizontal, 64)
        for action in ["edit", "pin", "finish", "save", "copy"] {
            XCTAssertEqual(ScrollAction(rawValue: action)?.needsImage, true)
        }
        XCTAssertFalse(ScrollAction.back.needsImage)
        XCTAssertFalse(ScrollAction.cancel.needsImage)
    }

    @MainActor
    func testReplacementCancellationAndInvalidRect() async {
        let capture = ScrollCapture()
        var replies = [Int]()
        let done = expectation(description: "Invalid region completes")
        capture.start(rect: .zero, automatic: true) { XCTAssertNil($0); XCTAssertEqual($1, "cancel"); replies.append(1) }
        capture.start(rect: .zero, automatic: false) { XCTAssertNil($0); XCTAssertEqual($1, "cancel"); replies.append(2) }
        capture.cancel()
        capture.cancel()
        capture.start(rect: .zero, automatic: false) {
            XCTAssertNil($0); XCTAssertEqual($1, "cancel")
            replies.append(3)
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
        capture.cancel()
        XCTAssertEqual(replies, [1, 2, 3])
    }

    func testThirtyFrameStitchingAndPreviewTiming() throws {
        let frameCount = 30
        let frameHeight = 200
        let step = 80
        let totalHeight = frameHeight + (frameCount - 1) * step

        for direction in ScrollDirection.allCases {
            var stitcher = ScrollStitcher(direction: direction)
            let start = CFAbsoluteTimeGetCurrent()
            for i in 0..<frameCount {
                let raw = frame(i * step, height: frameHeight)
                let input = try XCTUnwrap(direction.rotate(raw, inverse: true))
                let res = stitcher.append(input)
                if i == 0 {
                    XCTAssertEqual(res, .first)
                } else {
                    XCTAssertEqual(res, .advanced(step))
                }
                let thumb = try XCTUnwrap(stitcher.preview())
                if direction.horizontal {
                    XCTAssertLessThanOrEqual(thumb.width, 960)
                    XCTAssertLessThanOrEqual(thumb.height, 360)
                } else {
                    XCTAssertLessThanOrEqual(thumb.width, 360)
                    XCTAssertLessThanOrEqual(thumb.height, 960)
                }
            }
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            XCTAssertEqual(stitcher.height, totalHeight)
            XCTAssertLessThan(elapsedMs, 5000.0)

            let finalImg = try XCTUnwrap(stitcher.image())
            XCTAssertEqual(finalImg.width, direction.horizontal ? totalHeight : 96)
            XCTAssertEqual(finalImg.height, direction.horizontal ? 96 : totalHeight)
            let expected = try XCTUnwrap(direction.rotate(frame(0, height: totalHeight), inverse: true))
            XCTAssertEqual(finalImg.dataProvider!.data! as Data, expected.dataProvider!.data! as Data)
        }
    }
}
