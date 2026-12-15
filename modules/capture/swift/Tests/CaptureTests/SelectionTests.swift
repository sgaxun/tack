import AppKit
import XCTest
@testable import Capture

final class SelectionTests: XCTestCase {
    @MainActor func testControlCenterUsesFrozenFrameOnlyWhileVisible() throws {
        final class TestPanel: NSPanel {
            var shown = false
            override var isVisible: Bool { shown }
        }
        _ = NSApplication.shared
        let panel = TestPanel(contentRect: CGRect(x: 0, y: 0, width: 320, height: 480),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.shown = true
        XCTAssertNil(SelectionTarget.controlCenter(in: [panel]))
        panel.identifier = NSUserInterfaceItemIdentifier("dev.sgaxun.tack.controlCenter")
        let target = try XCTUnwrap(SelectionTarget.controlCenter(in: [panel]))
        panel.shown = false
        XCTAssertNil(SelectionTarget.controlCenter(in: [panel]))
        XCTAssertEqual(target.frame, panel.frame)
        XCTAssertNil(target.window)
    }

    func testLiveToolbarAlignsWithSelectionAndClampsToScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let size = CGSize(width: 610, height: 84)
        for x in [12, 720, 1080] {
            let rect = CGRect(x: x, y: 200, width: 180, height: 160)
            let bar = SelectionGeometry.toolbar(size, below: rect, in: screen, live: true)
            XCTAssertEqual(bar.minX, max(6, rect.maxX - size.width))
            XCTAssertEqual(bar.maxY, rect.minY - 7)
            XCTAssertTrue(screen.contains(bar))
        }
    }

    func testLoupeReadsRetinaPixelAndStaysOnScreen() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 3, y: 0, width: 1, height: 1))
        let display = SelectionDisplay(frame: CGRect(x: -2, y: 0, width: 2, height: 2),
                                       image: try XCTUnwrap(ctx.makeImage()))
        let pixel = display.pixel(at: CGPoint(x: 1.9, y: 0))
        XCTAssertEqual(pixel, CGPoint(x: 3, y: 3))
        XCTAssertEqual(display.hsb(at: pixel), "120°, 100%, 100%")
        let frame = CGRect(x: 0, y: 0, width: 720, height: 460)
        for corner in SelectionGeometry.handles {
            let point = SelectionGeometry.point(corner, in: frame)
            let card = SelectionGeometry.loupe(at: point, in: frame)
            XCTAssertTrue(frame.contains(card))
            XCTAssertFalse(card.contains(point))
        }
    }

    func testNarrowSelectionAnchorsToolbarAtLeftEdge() {
        let rect = CGRect(x: 640, y: 450, width: 120, height: 120)
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let toolbar = SelectionGeometry.toolbar(CGSize(width: 650, height: 40), below: rect, in: screen)
        XCTAssertEqual(toolbar.minX, rect.minX)
        XCTAssertLessThan(toolbar.maxY, rect.minY)
    }

    @MainActor func testPreparedOutputRejectsStaleImagesAndEffects() async throws {
        let cache = SelectionOutputCache()
        let source = image(200, 120)
        let original = SelectionOutput(image: source, radius: 0, shadowScale: nil, border: true)
        cache.prepare(original)
        let rounded = SelectionOutput(image: source, radius: 16, shadowScale: nil, border: true)
        cache.prepare(rounded)
        var ready = false
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(5))
            let first = try XCTUnwrap(cache.result(for: rounded))
            if first === cache.result(for: rounded) {
                ready = true
                XCTAssertEqual(NSBitmapImageRep(cgImage: first).colorAt(x: 0, y: 0)?.alphaComponent, 0)
                break
            }
        }
        XCTAssertTrue(ready)
        let square = try XCTUnwrap(cache.result(for: original))
        XCTAssertEqual(NSBitmapImageRep(cgImage: square).colorAt(x: 0, y: 0)?.alphaComponent, 1)
        let shaded = SelectionOutput(image: source, radius: 16, shadowScale: 2, border: true)
        XCTAssertEqual(cache.result(for: shaded)?.width, 328)
        let changed = SelectionOutput(image: image(200, 120, white: 0), radius: 16, shadowScale: nil, border: true)
        let black = try XCTUnwrap(cache.result(for: changed))
        XCTAssertEqual(NSBitmapImageRep(cgImage: black).colorAt(x: 100, y: 60)?.redComponent, 0)
        let canvas = AnnotationCanvas(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        canvas.load(source)
        canvas.choose(.line)
        canvas.style(color: .black, width: 5)
        canvas.begin(CGPoint(x: 10, y: 60))
        canvas.update(CGPoint(x: 190, y: 60))
        canvas.complete()
        let marked = SelectionOutput(image: try XCTUnwrap(canvas.rendered()), radius: 16, shadowScale: nil, border: true)
        let result = try XCTUnwrap(cache.result(for: marked))
        XCTAssertEqual(NSBitmapImageRep(cgImage: result).colorAt(x: 100, y: 60)?.redComponent, 0)
        cache.clear()
        let plain = SelectionOutput(image: source, radius: 0, shadowScale: nil, border: false)
        XCTAssertTrue(cache.result(for: plain) === source)
    }

    func testBorderPreservesRoundedCornersWithoutMarks() throws {
        let rounded = try XCTUnwrap(SelectionGeometry.rounded(image(160, 100), radius: 20))
        let bordered = NSBitmapImageRep(cgImage: ImageExporter.bordered(rounded, radius: 20))
        XCTAssertEqual(bordered.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        XCTAssertEqual(bordered.colorAt(x: 0, y: 5)?.alphaComponent, 0)
        XCTAssertEqual(bordered.colorAt(x: 80, y: 0)?.alphaComponent, 1)
    }

    func testRoundedSelectionAndWindowBounds() throws {
        let original = image(160, 100)
        let rounded = try XCTUnwrap(SelectionGeometry.rounded(original, radius: 20))
        let bitmap = NSBitmapImageRep(cgImage: rounded)
        XCTAssertEqual(bitmap.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        XCTAssertEqual(bitmap.colorAt(x: 80, y: 50)?.alphaComponent, 1)
        let frame = CGRect(x: -50, y: 40, width: 80, height: 50)
        let window = SelectionDisplay(frame: frame, image: original)
        let area = SelectionGeometry.resize(frame, handle: CGPoint(x: 0, y: 1), dx: 20, dy: 50, in: frame)
        let cropped = try XCTUnwrap(SelectionDisplay.crop(area, from: [window]))
        XCTAssertEqual(cropped.width, 120)
        XCTAssertEqual(cropped.height, 100)
        XCTAssertEqual(SelectionGeometry.move(area, dx: 100, dy: -100, in: frame), area)
    }

    private func image(_ width: Int, _ height: Int, white: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: white, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    @MainActor func testOverlayPreparesHighlightedFirstFrameWhileHidden() throws {
        _ = NSApplication.shared
        let session = SelectionSession()
        let frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        let panel = SelectionPanel(frame: frame, session: session)
        defer { panel.close() }
        XCTAssertEqual(panel.animationBehavior, .none)
        panel.surface.display = SelectionDisplay(frame: frame, image: image(400, 240))
        panel.surface.area = frame.insetBy(dx: 40, dy: 30)
        panel.prepareFirstFrame()
        XCTAssertFalse(panel.isVisible)
        let bitmap = try XCTUnwrap(panel.surface.bitmapImageRepForCachingDisplay(in: frame))
        panel.surface.cacheDisplay(in: frame, to: bitmap)
        let center = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        let edge = try XCTUnwrap(bitmap.colorAt(x: 10, y: 10))
        XCTAssertGreaterThan(center.redComponent, edge.redComponent + 0.2)
    }

    func testGlobalWindowAndRetinaCrop() {
        let frame = SelectionGeometry.appKit(CGRect(x: -80, y: -50, width: 80, height: 50), primaryTop: 900)
        XCTAssertEqual(frame, CGRect(x: -80, y: 900, width: 80, height: 50))
        let area = CGRect(x: -60, y: 910, width: 15, height: 12)
        let result = SelectionGeometry.pixels(area, in: frame, image: image(160, 100))
        XCTAssertEqual(result, CGRect(x: 40, y: 56, width: 30, height: 24))
    }

    func testMixedDisplays() throws {
        let left = SelectionDisplay(frame: CGRect(x: -80, y: 0, width: 80, height: 50), image: image(80, 50, white: 0))
        let right = SelectionDisplay(frame: CGRect(x: 0, y: 0, width: 80, height: 50), image: image(160, 100))
        let rect = CGRect(x: -15, y: 10, width: 25, height: 10)
        let result = try XCTUnwrap(SelectionDisplay.crop(rect, from: [left, right]))
        XCTAssertEqual(result.width, 50)
        XCTAssertEqual(result.height, 20)
        let bitmap = NSBitmapImageRep(cgImage: result)
        XCTAssertLessThan(try XCTUnwrap(bitmap.colorAt(x: 29, y: 5)).redComponent, 0.01)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 30, y: 5)).redComponent, 0.99)
        XCTAssertNil(SelectionDisplay.crop(rect.offsetBy(dx: 100, dy: 0), from: [left, right]))
    }

    func testResizeAndMove() {
        let bounds = CGRect(x: -100, y: -100, width: 200, height: 200)
        let rect = CGRect(x: -20, y: -10, width: 40, height: 20)
        XCTAssertEqual(SelectionGeometry.move(rect, dx: -300, dy: 300, in: bounds),
                       CGRect(x: -100, y: 80, width: 40, height: 20))
        for handle in SelectionGeometry.handles {
            let result = SelectionGeometry.resize(rect, handle: handle, dx: -200, dy: 200, in: bounds)
            XCTAssertTrue(bounds.contains(result))
            XCTAssertFalse(result.isEmpty)
            let anchor = CGPoint(x: 1 - handle.x, y: 1 - handle.y)
            XCTAssertEqual(SelectionGeometry.point(anchor, in: result), SelectionGeometry.point(anchor, in: rect))
        }
    }

    func testToolbarAndShadow() throws {
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: 780, height: 40)
        for y in [0, 200, 700] {
            let rect = CGRect(x: 0, y: y, width: 50, height: 100)
            let frame = SelectionGeometry.toolbar(size, below: rect, in: screen)
            XCTAssertTrue(screen.contains(frame))
            XCTAssertFalse(frame.intersects(rect))
        }
        let shadow = try XCTUnwrap(SelectionGeometry.shadow(image(100, 80), scale: 2))
        XCTAssertEqual(shadow.width, 228)
        XCTAssertEqual(shadow.height, 208)
    }

    @MainActor func testMouseActions() async throws {
        _ = NSApplication.shared
        var actions = [String]()
        let session = SelectionSession()
        session.onAction = { action, _, _, _ in actions.append(action) }

        session.doubleLeftAction = "cancel"
        session.action("doubleClick")
        XCTAssertEqual(actions, ["cancel"])

        actions.removeAll()
        session.doubleLeftAction = "none"
        session.action("doubleClick")
        XCTAssertTrue(actions.isEmpty)

        actions.removeAll()
        session.singleRightAction = "cancel"
        session.doubleRightAction = "none"
        session.rightClick(1)
        XCTAssertEqual(actions, ["cancel"])

        actions.removeAll()
        session.singleRightAction = "none"
        session.doubleRightAction = "cancel"
        session.rightClick(1)
        XCTAssertTrue(actions.isEmpty)
        session.rightClick(2)
        XCTAssertEqual(actions, ["cancel"])

        actions.removeAll()
        session.singleRightAction = "cancel"
        session.doubleRightAction = "cancel"
        session.rightClick(1)
        session.cancelPendingRightClick()
        session.rightClick(2)
        XCTAssertEqual(actions, ["cancel"])
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(actions, ["cancel"])
    }
}
