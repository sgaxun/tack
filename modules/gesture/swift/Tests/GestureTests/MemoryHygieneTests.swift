import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Gesture

final class MemoryHygieneTests: XCTestCase {
    func testSubsampledWallpaperThumbnailProducesValid320x200PNGFromLargeImage() throws {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tack-wallpaper-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        // Create a large synthetic 3840x2160 (4K) image on disk.
        let srcW = 3840
        let srcH = 2160
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: srcW,
            height: srcH,
            bitsPerComponent: 8,
            bytesPerRow: srcW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate synthetic CGContext")
            return
        }
        ctx.setFillColor(CGColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: srcW, height: srcH))
        guard let cgImg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(tmpURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            XCTFail("Failed to create PNG destination")
            return
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let pngData = DisplayManager.renderSubsampledWallpaperPNG(from: tmpURL, targetWidth: 320, targetHeight: 200)
        XCTAssertFalse(pngData.isEmpty)

        guard let outSource = CGImageSourceCreateWithData(pngData as CFData, nil),
              let outCG = CGImageSourceCreateImageAtIndex(outSource, 0, nil) else {
            XCTFail("Output data is not a valid PNG image")
            return
        }
        XCTAssertEqual(outCG.width, 320)
        XCTAssertEqual(outCG.height, 200)
    }
}
