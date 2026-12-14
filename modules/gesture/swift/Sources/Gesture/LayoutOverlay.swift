import AppKit
import QuartzCore

@MainActor
final class LayoutOverlay {
    private let palette = LayoutPalette(frame: .zero)
    private var islandPanel: LayoutPanel?
    private var targetPanel: LayoutPanel?

    private func ensureIslandPanel() -> LayoutPanel {
        if let islandPanel { return islandPanel }
        let p = LayoutPanel(view: palette, level: .popUpMenu, shadow: true)
        islandPanel = p
        return p
    }

    private func ensureTargetPanel() -> LayoutPanel {
        if let targetPanel { return targetPanel }
        let p = LayoutPanel(view: LayoutTarget(frame: .zero), level: .floating)
        targetPanel = p
        return p
    }

    private func dismissIslandPanel() {
        guard let p = islandPanel else { return }
        p.dismiss()
        p.contentView = nil
        p.close()
        islandPanel = nil
    }

    private func dismissTargetPanel() {
        guard let p = targetPanel else { return }
        p.dismiss()
        p.contentView = nil
        p.close()
        targetPanel = nil
    }

    func choose(point: NSPoint, screen: NSScreen, island: Bool, edges: Bool, show: Bool = true) -> String? {
        let frame = screen.frame
        guard point.x >= frame.minX, point.x <= frame.maxX,
              point.y >= frame.minY, point.y <= frame.maxY else {
            hide()
            return nil
        }

        if island {
            let safe = screen.safeAreaInsets
            let area = screen.visibleFrame.intersection(NSRect(
                x: frame.minX + safe.left, y: frame.minY + safe.bottom,
                width: frame.width - safe.left - safe.right,
                height: frame.height - safe.top - safe.bottom
            ))
            let size = palette.fittingSize
            let scale = min(1, (area.width - 16) / size.width, (area.height - 24) / size.height)
            if scale > 0 {
                let width = floor(size.width * scale)
                let height = floor(size.height * scale)
                let rect = NSRect(x: floor(area.midX - width / 2), y: area.maxY - height - 12,
                                  width: width, height: height)
                if show { ensureIslandPanel().show(at: rect) }
                let local = NSPoint(x: (point.x - rect.minX) * size.width / width,
                                    y: (rect.maxY - point.y) * size.height / height)
                if let action = palette.highlight(at: local) { return action }
            } else {
                dismissIslandPanel()
            }
        } else {
            dismissIslandPanel()
        }
        return edges ? LayoutGeometry.edge(at: point, in: frame) : nil
    }

    func preview(_ rect: NSRect?) {
        guard let rect, !rect.isEmpty, !rect.isInfinite, !rect.isNull else {
            dismissTargetPanel()
            return
        }
        ensureTargetPanel().show(at: rect)
    }

    func hide() {
        dismissIslandPanel()
        dismissTargetPanel()
    }
}

extension LayoutGeometry {
    static func edge(at point: NSPoint, in frame: NSRect) -> String? {
        let x = point.x - frame.minX
        let y = point.y - frame.minY
        let dx = min(x, frame.width - x)
        let dy = min(y, frame.height - y)
        guard (0...10).contains(min(dx, dy)) else { return nil }
        let left = x < frame.width / 2
        let top = y >= frame.height / 2
        if dx <= 64 && dy <= 64 {
            return top ? (left ? "top_left" : "top_right") : (left ? "bottom_left" : "bottom_right")
        }
        if dx <= 10 { return left ? "left" : "right" }
        return top ? "maximize" : "bottom"
    }

}

private final class LayoutPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(view: NSView, level: NSWindow.Level, shadow: Bool = false) {
        super.init(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        self.level = level
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = shadow
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view.wantsLayer = true
        contentView = view
    }

    func show(at rect: NSRect) {
        if frame != rect { setFrame(rect, display: true) }
        guard !isVisible else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            contentView?.layer?.add(fade, forKey: "reveal")
        }
        orderFrontRegardless()
    }

    func dismiss() {
        guard isVisible else { return }
        contentView?.layer?.removeAnimation(forKey: "reveal")
        orderOut(nil)
    }
}

private final class LayoutTarget: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 14, yRadius: 14)
        let tint = NSColor.controlAccentColor
        tint.withAlphaComponent(highContrast ? 0.28 : 0.16).setFill()
        outline.fill()
        NSColor.windowBackgroundColor.withAlphaComponent(0.8).setStroke()
        outline.lineWidth = 4
        outline.stroke()
        tint.setStroke()
        outline.lineWidth = highContrast ? 3 : 2
        outline.stroke()
    }
}

private final class LayoutPalette: NSView {
    // Each miniature is also its hit map. Rows run from the top down.
    private struct Tile {
        let rect: NSRect
        let action: String
        let symbol: String?
    }

    private var tiles: [Tile] = []
    private let ink = LayoutInk(frame: .zero)
    private var selected: String?
    private var naturalSize = NSSize.zero
    override var fittingSize: NSSize { naturalSize }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        var x: CGFloat = 12
        func group(_ width: CGFloat, _ columns: Int, _ actions: [String], symbol: String? = nil) {
            let w = width / CGFloat(columns)
            let h = 44 / CGFloat(actions.count / columns)
            for (index, action) in actions.enumerated() {
                let box = NSRect(x: x + CGFloat(index % columns) * w,
                                 y: 10 + CGFloat(index / columns) * h, width: w, height: h)
                tiles.append(Tile(rect: box, action: action, symbol: symbol))
            }
            x += width + 8
        }
        group(42, 1, ["maximize"], symbol: "arrow.up.left.and.arrow.down.right")
        group(42, 1, ["center"], symbol: "scope")
        group(56, 2, ["left", "right"])
        group(52, 1, ["top", "bottom"])
        group(56, 2, ["top_left", "top_right", "bottom_left", "bottom_right"])
        group(72, 3, ["third_left", "third_center", "third_right"])
        group(48, 1, ["two_left"])
        group(48, 1, ["two_right"])
        group(42, 1, ["restore"], symbol: "arrow.uturn.backward")
        naturalSize = NSSize(width: x + 4, height: 64)
        setFrameSize(naturalSize)
        let glass = NSVisualEffectView(frame: bounds)
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.autoresizingMask = [.width, .height]
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        addSubview(glass)
        // Draw the controls above the material, sharing the same coordinate space.
        ink.frame = bounds
        ink.autoresizingMask = [.width, .height]
        addSubview(ink)
    }

    required init?(coder: NSCoder) { nil }

    func highlight(at point: NSPoint) -> String? {
        let action = tiles.first { $0.rect.contains(point) }?.action
        if selected != action {
            selected = action
            ink.needsDisplay = true
        }
        return action
    }

    private final class LayoutInk: NSView {
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let palette = superview as? LayoutPalette else { return }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let scale = NSAffineTransform()
            scale.scaleX(by: bounds.width / palette.naturalSize.width,
                         yBy: bounds.height / palette.naturalSize.height)
            scale.concat()
            palette.paint()
        }
    }

    private func paint() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let label = NSColor.labelColor
        let accent = NSColor.controlAccentColor
        let rim = NSRect(origin: .zero, size: naturalSize).insetBy(dx: 0.5, dy: 0.5)
        label.withAlphaComponent(contrast ? 0.6 : 0.16).setStroke()
        NSBezierPath(roundedRect: rim, xRadius: 18, yRadius: 18).stroke()
        for tile in tiles {
            let active = selected == tile.action
            let rect = tile.rect.insetBy(dx: 1.5, dy: 1.5)
            let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
            let wide = tile.action == "two_left" || tile.action == "two_right"
            label.withAlphaComponent(0.09).setFill()
            path.fill()
            if wide {
                let x = tile.action == "two_left" ? rect.minX : rect.minX + rect.width / 3
                let portion = NSRect(x: x, y: rect.minY, width: rect.width * 2 / 3, height: rect.height)
                (active ? accent : label.withAlphaComponent(0.38)).setFill()
                NSBezierPath(roundedRect: portion, xRadius: 5, yRadius: 5).fill()
            } else if active {
                accent.setFill()
                path.fill()
            }
            (active ? accent : label.withAlphaComponent(contrast ? 0.65 : 0.24)).setStroke()
            path.lineWidth = active ? 2 : 1
            path.stroke()
            if let symbol = tile.symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
                    .applying(.init(paletteColors: [active ? .white : label]))
                guard let icon = image.withSymbolConfiguration(config) else { continue }
                let box = NSRect(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2,
                                 width: icon.size.width, height: icon.size.height)
                icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }
}
