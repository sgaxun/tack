import Accelerate
import CoreGraphics
import Foundation

enum ScrollDirection: String, CaseIterable {
    case down = "向下", up = "向上", right = "向右", left = "向左"

    var horizontal: Bool { self == .right || self == .left }
    var symbol: String {
        switch self {
        case .down: return "arrow.down"
        case .up: return "arrow.up"
        case .right: return "arrow.right"
        case .left: return "arrow.left"
        }
    }

    func wheel(in rect: CGRect) -> (vertical: Int32, horizontal: Int32) {
        let distance = Int32(min(360, (horizontal ? rect.width : rect.height) * 0.32))
        switch self {
        case .down: return (-distance, 0)
        case .up: return (distance, 0)
        case .right: return (0, -distance)
        case .left: return (0, distance)
        }
    }

    var vImageInverseRotation: UInt8 {
        switch self {
        case .down: return UInt8(kRotate0DegreesClockwise)
        case .up: return UInt8(kRotate180DegreesClockwise)
        case .right: return UInt8(kRotate270DegreesClockwise)
        case .left: return UInt8(kRotate90DegreesClockwise)
        }
    }

    // Normalize the advancing edge to the bottom. Undo this for both preview and export.
    func rotate(_ image: CGImage, inverse: Bool) -> CGImage? {
        guard self != .down else { return image }
        let w = horizontal ? image.height : image.width
        let h = horizontal ? image.width : image.height
        guard let ctx = scrollBitmap(w, h) else { return nil }
        ctx.interpolationQuality = .none
        if self == .up {
            ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
            ctx.scaleBy(x: -1, y: -1)
        } else if (self == .right) != inverse {
            ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(h)))
        } else {
            ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(w), ty: 0))
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}

// All offsets are physical pixels, counted down from the normalized top edge.
struct ScrollStitcher {
    enum Step: Equatable {
        case first, duplicate, unmatched, limit, advanced(Int)
    }

    private let pixelLimit: Int
    private let direction: ScrollDirection
    private var pixels = Data()
    private var previous: ScrollRows?
    private var width = 0
    private(set) var height = 0
    private var scratchFrame: CGContext?
    private var scratchFrameSize = (w: 0, h: 0)
    private var scratchRows: CGContext?

    init(pixelLimit: Int = 64_000_000, direction: ScrollDirection = .down) {
        self.pixelLimit = pixelLimit
        self.direction = direction
    }

    private mutating func ensureScratchFrame(width w: Int, height h: Int) -> CGContext? {
        if let ctx = scratchFrame, scratchFrameSize.w == w, scratchFrameSize.h == h {
            return ctx
        }
        guard let ctx = scrollBitmap(w, h) else { return nil }
        ctx.setBlendMode(.copy)
        scratchFrame = ctx
        scratchFrameSize = (w, h)
        return ctx
    }

    mutating func append(_ input: CGImage) -> Step {
        guard input.width <= pixelLimit / input.height,
              let image = direction.rotate(input, inverse: false) else { return .limit }
        let w = image.width, h = image.height
        guard w >= 16, h >= 32, h <= 65535, w <= pixelLimit / h,
              previous == nil || (width == w && previous?.height == h),
              let rows = ScrollRows(image, scratch: &scratchRows) else { return .limit }

        var offset = 0, seam = 0
        if let previous {
            switch rows.match(previous) {
            case .same: return .duplicate
            case .missing: return .unmatched
            case let .shift(d, join):
                offset = d
                seam = join
            }
        }
        let newHeight = previous == nil ? h : height + offset
        guard newHeight <= min(65535, pixelLimit / w),
              let frame = ensureScratchFrame(width: w, height: h), let data = frame.data else { return .limit }
        frame.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Replace the entire tail after the seam, including the previous sticky footer.
        let stride = w * 4
        pixels.count = newHeight * stride
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            bytes.baseAddress!.advanced(by: (newHeight - h + seam) * stride)
                .copyMemory(from: data.advanced(by: seam * stride), byteCount: (h - seam) * stride)
        }
        width = w
        height = newHeight
        previous = rows
        return offset == 0 ? .first : .advanced(offset)
    }

    func image() -> CGImage? {
        guard height > 0 else { return nil }
        let outData: Data
        let outW: Int
        let outH: Int
        if direction == .down {
            outData = pixels
            outW = width
            outH = height
        } else {
            outW = direction.horizontal ? height : width
            outH = direction.horizontal ? width : height
            var rotated = Data(count: outW * outH * 4)
            let rotConst = direction.vImageInverseRotation
            let status = pixels.withUnsafeBytes { srcBytes in
                rotated.withUnsafeMutableBytes { dstBytes in
                    var src = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: srcBytes.baseAddress),
                        height: UInt(height),
                        width: UInt(width),
                        rowBytes: width * 4
                    )
                    var dst = vImage_Buffer(
                        data: dstBytes.baseAddress,
                        height: UInt(outH),
                        width: UInt(outW),
                        rowBytes: outW * 4
                    )
                    var bg: [UInt8] = [0, 0, 0, 0]
                    return vImageRotate90_ARGB8888(&src, &dst, rotConst, &bg, vImage_Flags(kvImageNoFlags))
                }
            }
            guard status == kvImageNoError else { return nil }
            outData = rotated
        }
        guard let provider = CGDataProvider(data: outData as CFData) else { return nil }
        return CGImage(
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: outW * 4,
            space: scrollColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    func preview() -> CGImage? {
        guard height > 0 else { return nil }
        let ratio = min(1, 360 / Double(width), 960 / Double(height))
        let w = max(1, Int(Double(width) * ratio)), h = max(1, Int(Double(height) * ratio))
        guard let ctx = scrollBitmap(w, h), let output = ctx.data else { return nil }

        // For tall captures, stride-sample up to 2*h rows so preview stays O(1) instead of
        // scanning up to 256 MB of full-resolution pixels on every scroll tick.
        let status: vImage_Error
        if height > h * 2 {
            let sampleRows = h * 2
            let rowBytes = width * 4
            var sampled = Data(count: sampleRows * rowBytes)
            status = pixels.withUnsafeBytes { srcBytes in
                sampled.withUnsafeMutableBytes { dstBytes in
                    guard let srcBase = srcBytes.baseAddress,
                          let dstBase = dstBytes.baseAddress else { return kvImageNullPointerArgument }
                    for y in 0..<sampleRows {
                        let srcRow = (y * height) / sampleRows
                        dstBase.advanced(by: y * rowBytes)
                            .copyMemory(from: srcBase.advanced(by: srcRow * rowBytes), byteCount: rowBytes)
                    }
                    var source = vImage_Buffer(
                        data: dstBase,
                        height: UInt(sampleRows),
                        width: UInt(width),
                        rowBytes: rowBytes
                    )
                    var target = vImage_Buffer(data: output, height: UInt(h), width: UInt(w), rowBytes: w * 4)
                    return vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags))
                }
            }
        } else {
            status = pixels.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress),
                                           height: UInt(height), width: UInt(width), rowBytes: width * 4)
                var target = vImage_Buffer(data: output, height: UInt(h), width: UInt(w), rowBytes: w * 4)
                return vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags))
            }
        }
        guard status == kvImageNoError, let image = ctx.makeImage() else { return nil }
        return direction.rotate(image, inverse: true)
    }
}

private let scrollColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private func scrollBitmap(_ w: Int, _ h: Int) -> CGContext? {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: scrollColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

private struct ScrollRows {
    enum Match {
        case same, missing, shift(Int, Int)
    }

    let height: Int
    private let samples: [UInt8]
    private static let columns = 64

    init?(_ image: CGImage, scratch: inout CGContext?) {
        height = image.height
        let ctx: CGContext
        if let existing = scratch, existing.width == Self.columns, existing.height == height {
            ctx = existing
        } else {
            guard let created = scrollBitmap(Self.columns, height) else { return nil }
            created.interpolationQuality = .low
            created.setBlendMode(.copy)
            scratch = created
            ctx = created
        }
        guard let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: height))
        samples = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                            count: Self.columns * height * 4))
    }

    func match(_ old: ScrollRows) -> Match {
        // Ignore the scrollbar and side borders. Compare RGB, retaining full vertical resolution.
        samples.withUnsafeBufferPointer { a in
            old.samples.withUnsafeBufferPointer { b in
                func equal(_ y: Int, _ other: Int) -> Bool {
                    let i = y * Self.columns * 4, j = other * Self.columns * 4
                    if memcmp(a.baseAddress! + i + 8, b.baseAddress! + j + 8, Self.columns * 4 - 16) == 0 {
                        return true
                    }
                    var errors = 0
                    for k in 8..<(Self.columns * 4 - 8) {
                        if abs(Int(a[i+k]) - Int(b[j+k])) > 10 {
                            errors += 1
                            if errors > 3 { return false }
                        }
                    }
                    return true
                }

                let changed = (0..<height).filter { !equal($0, $0) }
                guard changed.count >= max(3, height / 200) else { return .same }
                let top = changed[0], end = changed.last! + 1
                let span = end - top
                let overlap = max(12, span / 6)
                guard span > overlap else { return .missing }

                // Vote with distinctive scanlines before sampling. A chat page may have
                // only a few lines of text between large stretches of identical background.
                func uniqueRows(_ bytes: UnsafeBufferPointer<UInt8>) -> [Int: Int] {
                    var positions = [Int: Int]()
                    for y in top..<end {
                        let start = bytes.baseAddress! + y * Self.columns * 4 + 8
                        var hash = Hasher()
                        hash.combine(bytes: UnsafeRawBufferPointer(start: start, count: Self.columns * 4 - 16))
                        let key = hash.finalize()
                        positions[key] = positions[key] == nil ? y : -1
                    }
                    return positions
                }
                let current = uniqueRows(a), prior = uniqueRows(b)
                var votes = [Int: Int]()
                for (key, y) in current where y >= 0 {
                    guard let other = prior[key], other > y, other - y <= span - overlap,
                          equal(y, other) else { continue }
                    votes[other - y, default: 0] += 1
                }
                if let winner = votes.max(by: { $0.value < $1.value }), winner.value >= 3,
                   !votes.contains(where: { $0.key != winner.key && $0.value * 2 >= winner.value }) {
                    let d = winner.key
                    let middle = top + (span - d) / 2
                    let range = top..<(end - d)
                    let matches = range.filter { equal($0, $0 + d) }
                    let requiredPercent = winner.value < 6 ? 97 : 80
                    if matches.count * 100 >= range.count * requiredPercent,
                       let seam = matches.min(by: { abs($0 - middle) < abs($1 - middle) }) {
                        return .shift(d, seam)
                    }
                }

                // Score changed rows in both directions so that a blank line matching
                // many other blank lines cannot alone establish displacement.
                let anchors = stride(from: 0, to: changed.count, by: max(1, (changed.count + 95) / 96))
                    .map { changed[$0] }
                var best = 0, shift = 0, runnerUp = 0
                for d in 1...(span - overlap) {
                    var hits = 0, count = 0
                    for y in anchors {
                        if y + d < end {
                            count += 1
                            if equal(y, y + d) { hits += 1 }
                        }
                        if y - d >= top {
                            count += 1
                            if equal(y - d, y) { hits += 1 }
                        }
                    }
                    guard hits >= max(6, anchors.count / 5), hits * 100 >= count * 82 else { continue }
                    let score = hits - 3 * (count - hits)
                    if score > best {
                        runnerUp = best
                        best = score
                        shift = d
                    } else { runnerUp = max(runnerUp, score) }
                }
                guard best > 0, best != runnerUp else { return .missing }
                let middle = top + (span - shift) / 2
                for delta in 0...((span - shift) / 4) {
                    for y in [middle + delta, middle - delta] where equal(y, y + shift) {
                        return .shift(shift, y)
                    }
                }
                return .missing
            }
        }
    }
}
