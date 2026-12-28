import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import Capture

final class OCRTests: XCTestCase {
    func testCJKWrapJoinsWithoutSpaces() {
        let lines = [
            OCRLine(text: "这是一段很长的中文测试文本用于", minX: 0.1, minY: 0.80, width: 0.8, height: 0.05),
            OCRLine(text: "验证自动换行合并是否不会插入多余", minX: 0.1, minY: 0.74, width: 0.8, height: 0.05),
            OCRLine(text: "的空格。", minX: 0.1, minY: 0.68, width: 0.2, height: 0.05)
        ]

        XCTAssertEqual(
            OCRParagraphProcessor.format(lines),
            "这是一段很长的中文测试文本用于验证自动换行合并是否不会插入多余的空格。"
        )
        XCTAssertEqual(
            OCRParagraphProcessor.raw(lines),
            "这是一段很长的中文测试文本用于\n验证自动换行合并是否不会插入多余\n的空格。"
        )
    }

    func testEnglishWrapAndSoftHyphenRemoval() {
        let lines = [
            OCRLine(text: "This paragraph contains important infor-", minX: 0.1, minY: 0.80, width: 0.8, height: 0.05),
            OCRLine(text: "mation that wraps across multiple", minX: 0.1, minY: 0.74, width: 0.78, height: 0.05),
            OCRLine(text: "lines cleanly.", minX: 0.1, minY: 0.68, width: 0.3, height: 0.05)
        ]

        XCTAssertEqual(
            OCRParagraphProcessor.format(lines),
            "This paragraph contains important information that wraps across multiple lines cleanly."
        )
    }

    func testMixedCJKAndEnglishJoining() {
        let lines = [
            OCRLine(text: "使用 Tack 进行", minX: 0.1, minY: 0.80, width: 0.7, height: 0.05),
            OCRLine(text: "OCR 识别非常快速，", minX: 0.1, minY: 0.74, width: 0.72, height: 0.05),
            OCRLine(text: "支持中英混排。", minX: 0.1, minY: 0.68, width: 0.5, height: 0.05)
        ]

        XCTAssertEqual(
            OCRParagraphProcessor.format(lines),
            "使用 Tack 进行 OCR 识别非常快速，支持中英混排。"
        )
    }

    func testBulletAndNumberedListsPreserveBreaks() {
        let lines = [
            OCRLine(text: "Key features:", minX: 0.1, minY: 0.85, width: 0.3, height: 0.04),
            OCRLine(text: "- Fast startup", minX: 0.1, minY: 0.79, width: 0.3, height: 0.04),
            OCRLine(text: "• Low memory", minX: 0.1, minY: 0.73, width: 0.3, height: 0.04),
            OCRLine(text: "* Accurate OCR", minX: 0.1, minY: 0.67, width: 0.3, height: 0.04),
            OCRLine(text: "1. First item", minX: 0.1, minY: 0.61, width: 0.3, height: 0.04),
            OCRLine(text: "2、第二项", minX: 0.1, minY: 0.55, width: 0.3, height: 0.04)
        ]

        XCTAssertEqual(
            OCRParagraphProcessor.format(lines),
            "Key features:\n\n- Fast startup\n\n• Low memory\n\n* Accurate OCR\n\n1. First item\n\n2、第二项"
        )
    }

    func testParagraphBreakOnVerticalGapAndIndentation() {
        let lines = [
            OCRLine(text: "First paragraph line one", minX: 0.1, minY: 0.80, width: 0.8, height: 0.04),
            OCRLine(text: "continues here.", minX: 0.1, minY: 0.75, width: 0.3, height: 0.04),
            // Vertical gap = 0.75 - 0.68 = 0.07 > 0.55 * 0.04 (0.022)
            OCRLine(text: "Second paragraph after gap.", minX: 0.1, minY: 0.64, width: 0.6, height: 0.04),
            // Indentation shift = |0.20 - 0.10| = 0.10 > 1.2 * 0.04 (0.048)
            OCRLine(text: "Indented third paragraph.", minX: 0.20, minY: 0.59, width: 0.55, height: 0.04)
        ]

        XCTAssertEqual(
            OCRParagraphProcessor.format(lines),
            "First paragraph line one continues here.\n\nSecond paragraph after gap.\n\nIndented third paragraph."
        )
    }

    func testSameLineHorizontalOrdering() {
        let lines = [
            OCRLine(text: "World", minX: 0.45, minY: 0.802, width: 0.2, height: 0.04),
            OCRLine(text: "Bottom", minX: 0.10, minY: 0.60, width: 0.2, height: 0.04),
            OCRLine(text: "Hello", minX: 0.10, minY: 0.800, width: 0.2, height: 0.04)
        ]

        let sorted = OCRParagraphProcessor.sortReadingOrder(lines)
        XCTAssertEqual(sorted.map(\.text), ["Hello", "World", "Bottom"])
        XCTAssertEqual(OCRParagraphProcessor.format(lines), "Hello World\n\nBottom")
    }

    func testWorkerFramingAndJSONRoundtrip() throws {
        let pipe = Pipe()
        let response = OCRWorkerResponse(
            lines: [
                OCRLine(text: "Hello", minX: 0.1, minY: 0.8, width: 0.2, height: 0.05),
                OCRLine(text: "Tack", minX: 0.35, minY: 0.8, width: 0.2, height: 0.05)
            ],
            error: nil
        )
        let encoded = try JSONEncoder().encode(response)
        XCTAssertTrue(OCRWorkerFraming.writeFrame(encoded, to: pipe.fileHandleForWriting.fileDescriptor))
        try pipe.fileHandleForWriting.close()

        let read = OCRWorkerFraming.readFrame(from: pipe.fileHandleForReading.fileDescriptor, timeoutMs: 2_000)
        guard case .frame(let data) = read else {
            return XCTFail("Expected frame, got \(read)")
        }
        let decoded = try JSONDecoder().decode(OCRWorkerResponse.self, from: data)
        XCTAssertEqual(decoded, response)

        // Next read after close should return .eof
        let eofRead = OCRWorkerFraming.readFrame(from: pipe.fileHandleForReading.fileDescriptor, timeoutMs: 2_000)
        XCTAssertEqual(eofRead, .eof)
    }

    func testRecognizeStructuredOnSyntheticTextImage() throws {
        let image = try renderTextImage(
            text: "Tack OCR Engine 2026\nSmart Paragraph Test",
            size: CGSize(width: 640, height: 240),
            fontSize: 32
        )

        let result = try OCR.recognizeStructured(image)
        XCTAssertFalse(result.isEmpty)
        XCTAssertFalse(result.lines.isEmpty)
        XCTAssertTrue(result.rawText.contains("Tack"), "Expected 'Tack' in rawText: \(result.rawText)")
        XCTAssertTrue(result.paragraphText.contains("2026"), "Expected '2026' in paragraphText: \(result.paragraphText)")

        let legacy = try OCR.recognize(image)
        XCTAssertEqual(legacy, [result.paragraphText])
    }

    func testRecognizeStructuredSmallCropUpscalePath() throws {
        // Height < 80 triggers the 2x CoreGraphics upscale path before Vision.
        let smallImage = try renderTextImage(
            text: "Hello Tack",
            size: CGSize(width: 220, height: 60),
            fontSize: 22
        )
        let result = try OCR.recognizeStructured(smallImage)
        XCTAssertFalse(result.isEmpty)
        XCTAssertTrue(result.paragraphText.contains("Hello"), "Expected 'Hello' in \(result.paragraphText)")
    }

    func testSHMFramingAndZeroCopyRoundtrip() throws {
        let source = try renderTextImage(
            text: "SHM Zero Copy",
            size: CGSize(width: 320, height: 120),
            fontSize: 28
        )

        let writer = OCRSharedMemoryWriter()
        let reader = OCRSharedMemoryReader()
        defer {
            reader.unmap()
            writer.close()
        }

        let shm = try XCTUnwrap(OCRWorkerProtocol.drawBGRA(source, into: writer))
        XCTAssertEqual(shm.width, 320)
        XCTAssertEqual(shm.height, 120)
        XCTAssertGreaterThanOrEqual(shm.bytesPerRow, 320 * 4)
        XCTAssertEqual(shm.dataLen, shm.bytesPerRow * 120)

        let header = OCRWorkerRequestHeader(
            mode: .shmBGRA,
            width: UInt32(shm.width),
            height: UInt32(shm.height),
            bytesPerRow: UInt32(shm.bytesPerRow),
            shmName: shm.name,
            dataLen: UInt32(shm.dataLen)
        )
        let encoded = try XCTUnwrap(header.encode())

        let pipe = Pipe()
        XCTAssertTrue(OCRWorkerFraming.writeFrame(encoded, to: pipe.fileHandleForWriting.fileDescriptor))
        try pipe.fileHandleForWriting.close()

        guard case .frame(let frameData) = OCRWorkerFraming.readFrame(from: pipe.fileHandleForReading.fileDescriptor, timeoutMs: 2_000) else {
            return XCTFail("Expected SHM frame")
        }

        let decodedHeader = try XCTUnwrap(OCRWorkerRequestHeader.decode(from: frameData))
        XCTAssertEqual(decodedHeader.header, header)

        let reconstructed = try XCTUnwrap(OCRWorkerProtocol.decodeImage(from: frameData, shmReader: reader))
        XCTAssertEqual(reconstructed.width, 320)
        XCTAssertEqual(reconstructed.height, 120)

        let ocr = try OCR.recognizeInProcess(reconstructed)
        XCTAssertTrue(ocr.paragraphText.contains("SHM"), "Expected 'SHM' in \(ocr.paragraphText)")

        // Verify PNG fallback framing also decodes cleanly.
        let pngData = try XCTUnwrap(OCRWorkerProtocol.encodePNG(source))
        let pngHeader = OCRWorkerRequestHeader(
            mode: .pngFallback,
            width: UInt32(source.width),
            height: UInt32(source.height),
            bytesPerRow: 0,
            shmName: "",
            dataLen: UInt32(pngData.count)
        )
        let pngFrame = try XCTUnwrap(pngHeader.encode(pngPayload: pngData))
        let decodedPNG = try XCTUnwrap(OCRWorkerProtocol.decodeImage(from: pngFrame, shmReader: reader))
        XCTAssertEqual(decodedPNG.width, 320)
        XCTAssertEqual(decodedPNG.height, 120)
    }

    func testOCRLRUCacheHitAndBypassCache() throws {
        OCRWorkerClient.shared.cache.clear()
        defer { OCRWorkerClient.shared.cache.clear() }

        let image = try renderTextImage(
            text: "Cache Test 42",
            size: CGSize(width: 360, height: 120),
            fontSize: 28
        )

        let first = try OCR.recognizeStructured(image)
        XCTAssertEqual(OCRWorkerClient.shared.cache.count, 1)
        XCTAssertEqual(OCRWorkerClient.shared.cache.hitCount, 0)

        let second = try OCR.recognizeStructured(image)
        XCTAssertEqual(second, first)
        XCTAssertEqual(OCRWorkerClient.shared.cache.hitCount, 1)

        let bypassed = try OCR.recognizeStructured(image, bypassCache: true)
        XCTAssertEqual(bypassed, first)
        XCTAssertEqual(OCRWorkerClient.shared.cache.hitCount, 1)

        // Verify 32-entry LRU eviction.
        let lru = OCRLRUCache(capacity: 32)
        for i in 0..<35 {
            let key = OCRLRUCache.Key(width: 100, height: 100, contentHash: UInt64(i))
            lru.put(key, value: first)
        }
        XCTAssertEqual(lru.count, 32)
        XCTAssertNil(lru.get(OCRLRUCache.Key(width: 100, height: 100, contentHash: 0)))
        XCTAssertNotNil(lru.get(OCRLRUCache.Key(width: 100, height: 100, contentHash: 34)))
    }

    func testMultiLanguageOCRConfigurationAndRecognition() throws {
        XCTAssertEqual(
            OCR.supportedRecognitionLanguages,
            ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "ru-RU"]
        )

        let image = try renderTextImage(
            text: "Tack こんにちは Bonjour",
            size: CGSize(width: 640, height: 140),
            fontSize: 30
        )
        let result = try OCR.recognizeStructured(image, bypassCache: true)
        XCTAssertFalse(result.isEmpty)
        XCTAssertTrue(result.paragraphText.contains("Tack"), "Expected 'Tack' in \(result.paragraphText)")
    }

    func testZeroRegexJoinLinesTrimming() {
        XCTAssertEqual(
            OCRParagraphProcessor.joinLines("Hello   \t\n", "  \t  World"),
            "Hello World"
        )
        XCTAssertEqual(
            OCRParagraphProcessor.joinLines("   ", "  OnlyRight "),
            "OnlyRight "
        )
        XCTAssertEqual(
            OCRParagraphProcessor.joinLines("OnlyLeft  ", "   \n"),
            "OnlyLeft"
        )
        XCTAssertEqual(
            OCRParagraphProcessor.joinLines("中文行尾  ", "  继续拼接"),
            "中文行尾继续拼接"
        )
        XCTAssertEqual(
            OCRParagraphProcessor.joinLines("inter-\t", " national"),
            "international"
        )
    }

    func testTwoColumnSorting() {
        // Left column: x in [0.05, 0.40], Right column: x in [0.55, 0.90] (gutter = 0.15 >= 0.06)
        let lines = [
            OCRLine(text: "Right 1", minX: 0.55, minY: 0.80, width: 0.35, height: 0.05),
            OCRLine(text: "Left 1", minX: 0.05, minY: 0.80, width: 0.35, height: 0.05),
            OCRLine(text: "Right 2", minX: 0.55, minY: 0.70, width: 0.35, height: 0.05),
            OCRLine(text: "Left 2", minX: 0.05, minY: 0.70, width: 0.35, height: 0.05),
            OCRLine(text: "Left 3", minX: 0.05, minY: 0.60, width: 0.35, height: 0.05)
        ]

        let sorted = OCRParagraphProcessor.sortReadingOrder(lines)
        XCTAssertEqual(sorted.map(\.text), ["Left 1", "Left 2", "Left 3", "Right 1", "Right 2"])
    }

    func testCodeBlockIndentationPreservedWithoutDoubleBlankLines() {
        let lines = [
            OCRLine(text: "func greet(name: String) {", minX: 0.10, minY: 0.80, width: 0.50, height: 0.04),
            OCRLine(text: "    let msg = \"Hi \" + name", minX: 0.18, minY: 0.75, width: 0.45, height: 0.04),
            OCRLine(text: "    return msg", minX: 0.18, minY: 0.70, width: 0.30, height: 0.04),
            OCRLine(text: "}", minX: 0.10, minY: 0.65, width: 0.05, height: 0.04)
        ]

        let formatted = OCRParagraphProcessor.format(lines)
        XCTAssertEqual(
            formatted,
            "func greet(name: String) {\n    let msg = \"Hi \" + name\n    return msg\n}"
        )
        XCTAssertFalse(formatted.contains("\n\n"))
    }

    private func renderTextImage(text: String, size: CGSize, fontSize: CGFloat) throws -> CGImage {
        let w = Int(size.width)
        let h = Int(size.height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        (text as NSString).draw(
            in: CGRect(x: 16, y: 8, width: size.width - 32, height: size.height - 16),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()

        return try XCTUnwrap(ctx.makeImage())
    }
}
