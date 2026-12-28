import CoreGraphics
import Vision

struct OCRLine: Codable, Equatable, Sendable {
    let text: String
    let minX: Double
    let minY: Double
    let width: Double
    let height: Double

    var maxX: Double { minX + width }
    var maxY: Double { minY + height }
    var midY: Double { minY + height * 0.5 }
}

struct OCRRecognitionResult: Equatable, Sendable {
    let lines: [OCRLine]
    let rawText: String
    let paragraphText: String
    var isEmpty: Bool { lines.isEmpty }
}

enum OCR {
    static let supportedRecognitionLanguages = [
        "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "ru-RU"
    ]

    static func recognize(_ image: CGImage) throws -> [String] {
        let res = try recognizeStructured(image)
        return res.isEmpty ? [] : [res.paragraphText]
    }

    static func recognizeStructured(_ image: CGImage, bypassCache: Bool = false) throws -> OCRRecognitionResult {
        try OCRWorkerClient.shared.recognize(image, bypassCache: bypassCache)
    }

    static func recognizeInProcess(_ image: CGImage) throws -> OCRRecognitionResult {
        let targetImage = upscaleIfNeeded(image)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = supportedRecognitionLanguages
        // Keep false: enabling language auto-detection causes a ~28s cold stall on macOS.
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: targetImage).perform([request])

        let lines: [OCRLine] = (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            let box = observation.boundingBox
            return OCRLine(
                text: text,
                minX: Double(box.minX),
                minY: Double(box.minY),
                width: Double(box.width),
                height: Double(box.height)
            )
        }
        return buildResult(from: lines)
    }

    static func buildResult(from lines: [OCRLine]) -> OCRRecognitionResult {
        let sorted = OCRParagraphProcessor.sortReadingOrder(lines)
        guard !sorted.isEmpty else {
            return OCRRecognitionResult(lines: [], rawText: "", paragraphText: "")
        }
        return OCRRecognitionResult(
            lines: sorted,
            rawText: OCRParagraphProcessor.raw(sorted),
            paragraphText: OCRParagraphProcessor.format(sorted)
        )
    }

    private static func upscaleIfNeeded(_ image: CGImage) -> CGImage {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return image }
        guard max(w, h) < 240 || min(w, h) < 80 else { return image }

        let targetW = w * 2
        let targetH = h * 2
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? image
    }
}
