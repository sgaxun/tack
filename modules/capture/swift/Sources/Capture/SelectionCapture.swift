import AppKit
import ScreenCaptureKit

struct SelectionDisplay {
    let frame: CGRect
    let image: CGImage

    var scale: CGFloat { CGFloat(image.width) / frame.width }

    func pixel(at local: CGPoint) -> CGPoint {
        CGPoint(x: min(CGFloat(image.width - 1), max(0, floor(local.x * scale))),
                y: min(CGFloat(image.height - 1), max(0, floor((frame.height - local.y) * scale))))
    }

    func hsb(at pixel: CGPoint) -> String {
        guard let sample = image.cropping(to: CGRect(origin: pixel, size: CGSize(width: 1, height: 1))),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self)
        else { return "—" }
        ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let color = withExtendedLifetime(ctx) {
            NSColor(srgbRed: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255,
                    blue: CGFloat(bytes[2]) / 255, alpha: 1)
        }
        return String(format: "%.0f°, %.0f%%, %.0f%%", color.hueComponent * 360,
                      color.saturationComponent * 100, color.brightnessComponent * 100)
    }

    static func crop(_ rect: CGRect, from displays: [Self]) -> CGImage? {
        let visible = displays.filter { !$0.frame.intersection(rect).isEmpty }
        guard let scale = visible.map(\.scale).max() else { return nil }
        if let display = visible.first, display.frame.contains(rect) {
            return display.image.cropping(to: SelectionGeometry.pixels(rect, in: display.frame, image: display.image))
        }

        // Keep the highest backing scale when dragging between unlike displays.
        guard let context = CGContext(data: nil, width: Int((rect.width * scale).rounded()),
                                      height: Int((rect.height * scale).rounded()), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        for display in visible { context.draw(display.image, in: display.frame) }
        return context.makeImage()
    }
}

struct SelectionTarget {
    let frame: CGRect
    // A transient panel disappears when the selection overlay takes focus.
    let window: SCWindow?

    @MainActor
    static func controlCenter(in windows: [NSWindow]) -> SelectionTarget? {
        guard let panel = windows.first(where: {
            $0.identifier?.rawValue == "dev.sgaxun.tack.controlCenter" && $0.isVisible
        }) else { return nil }
        return SelectionTarget(frame: panel.frame, window: nil)
    }
}

enum SelectionCapture {
    private enum Failure: Error { case missingDisplay }

    @MainActor
    static func freeze(cursor: Bool, excluding shelfIDs: Set<CGWindowID> = []) async throws -> ([SelectionDisplay], [SelectionTarget]) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw Failure.missingDisplay }
        let excluded = content.windows.filter { shelfIDs.contains($0.windowID) }
        var windows: [CGWindowID: SCWindow] = [:]
        for window in content.windows where window.windowLayer == 0 && window.isOnScreen && !shelfIDs.contains(window.windowID) {
            windows[window.windowID] = window
        }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        var targets = list.compactMap { entry -> SelectionTarget? in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let window = windows[id],
                  window.frame.width > 1, window.frame.height > 1 else { return nil }
            return SelectionTarget(frame: SelectionGeometry.appKit(window.frame, primaryTop: primary.frame.maxY),
                                   window: window)
        }
        if let panel = SelectionTarget.controlCenter(in: NSApp.windows) {
            targets.insert(panel, at: 0)
        }
        let displays = try await withThrowingTaskGroup(of: SelectionDisplay.self) { group in
            for screen in screens {
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      let display = content.displays.first(where: { $0.displayID == id }) else {
                    throw Failure.missingDisplay
                }
                let frame = screen.frame
                group.addTask {
                    let filter = SCContentFilter(display: display, excludingWindows: excluded)
                    let image = try await capture(filter, cursor: cursor)
                    return SelectionDisplay(frame: frame, image: image)
                }
            }
            var result = [SelectionDisplay]()
            for try await display in group { result.append(display) }
            return result
        }
        return (displays, targets)
    }

    static func window(_ window: SCWindow, cursor: Bool) async throws -> CGImage {
        try await capture(SCContentFilter(desktopIndependentWindow: window), cursor: cursor)
    }

    private static func capture(_ filter: SCContentFilter, cursor: Bool) async throws -> CGImage {
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.captureResolution = .best
        config.showsCursor = cursor
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
