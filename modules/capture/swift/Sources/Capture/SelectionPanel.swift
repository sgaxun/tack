import AppKit

@MainActor
final class SelectionPanel: NSPanel {
    let surface = SelectionSurface()
    private var rightStart: CGPoint?
    private var rightDrag = false
    private var activeToolCursor: NSCursor?

    // The nonactivating panel may receive movement before it becomes key.
    // Resolve the actual hit after AppKit has processed its cursor rectangles.
    func updateToolCursor(at point: CGPoint) {
        let previousCursor = activeToolCursor
        let hit = surface.hitTest(point)
        if let canvas = hit as? AnnotationCanvas, canvas.tool != nil, let cursor = canvas.toolCursor {
            activeToolCursor = cursor
            cursor.set()
        } else if let previous = activeToolCursor {
            activeToolCursor = nil
            if NSCursor.current === previous {
                if hit is NSTextView { NSCursor.iBeam.set() }
                else { NSCursor.arrow.set() }
            }
        }
        if activeToolCursor !== previousCursor, activeToolCursor != nil {
            // The toolbar may restore the arrow after the canvas receives entry.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, self.surface.session != nil else { return }
                self.updateToolCursor(at: self.mouseLocationOutsideOfEventStream)
            }
        }
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: CGRect, session: SelectionSession) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        surface.session = session
        surface.frame = CGRect(origin: .zero, size: frame.size)
        contentView = surface
        setFrame(frame, display: false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func prepareFirstFrame() {
        surface.layoutSubtreeIfNeeded()
        display()
    }

    override func sendEvent(_ event: NSEvent) {
        guard let session = surface.session else { super.sendEvent(event); return }
        if let palette = surface.subviews.last as? AnnotationPalette {
            switch event.type {
            case .keyDown:
                if event.keyCode == 53 { palette.removeFromSuperview() }
                else { super.sendEvent(event) }
                return
            case .leftMouseDown, .rightMouseDown:
                if !palette.frame.contains(surface.convert(event.locationInWindow, from: nil)) {
                    palette.removeFromSuperview()
                    return
                }
            case .scrollWheel: return
            default: break
            }
        }
        switch event.type {
        case .keyDown:
            if session.key(event, typing: firstResponder is NSTextView) { return }
        case .keyUp:
            if event.keyCode == 49 { session.releaseSpace() }
        case .scrollWheel:
            if session.scrollRadius(event) { return }
        case .rightMouseDown:
            session.cancelPendingRightClick()
            rightStart = convertPoint(toScreen: event.locationInWindow)
            rightDrag = false
            return
        case .rightMouseDragged:
            guard let rightStart else { return }
            let point = convertPoint(toScreen: event.locationInWindow)
            if !rightDrag && hypot(point.x - rightStart.x, point.y - rightStart.y) >= 3 {
                rightDrag = session.beginRightDrag(rightStart)
            }
            if rightDrag { session.dragged(point) }
            return
        case .rightMouseUp:
            guard rightStart != nil else { return }
            rightStart = nil
            if rightDrag {
                rightDrag = false
                session.up(convertPoint(toScreen: event.locationInWindow))
            } else {
                session.rightClick(event.clickCount)
            }
            return
        case .mouseMoved:
            session.moved(convertPoint(toScreen: event.locationInWindow))
        case .leftMouseDown:
            makeKey()
            if event.clickCount == 2, surface.hitTest(event.locationInWindow) is NSClipView,
               session.doubleClickInEditor(event.locationInWindow) { return }
            if event.clickCount == 2,
               let textView = surface.hitTest(event.locationInWindow) as? NSTextView,
               let canvas = textView.superview as? AnnotationCanvas,
               canvas.doubleClickEmptyEditor(textView) { return }
            if session.space {
                session.down(convertPoint(toScreen: event.locationInWindow), clicks: 1)
                return
            }
        case .leftMouseDragged where session.tracking:
            session.dragged(convertPoint(toScreen: event.locationInWindow))
            return
        case .leftMouseUp where session.tracking:
            session.up(convertPoint(toScreen: event.locationInWindow))
            return
        default: break
        }
        super.sendEvent(event)
        switch event.type {
        case .mouseMoved, .cursorUpdate, .mouseEntered, .mouseExited, .leftMouseUp:
            updateToolCursor(at: event.locationInWindow)
        default: break
        }
    }
}

@MainActor
final class SelectionSurface: NSView {
    weak var session: SelectionSession?
    var display: SelectionDisplay?
    var pointer = CGPoint.zero

    // In a steady window selection, only the old and new aiming aids change.
    func movePointer(to point: CGPoint) {
        let old = pointer
        pointer = point
        guard old != point else { return }
        for p in [old, point] where bounds.contains(p) {
            if crosshair {
                setNeedsDisplay(CGRect(x: p.x - 1, y: 0, width: 2, height: bounds.height))
                setNeedsDisplay(CGRect(x: 0, y: p.y - 1, width: bounds.width, height: 2))
            }
            if magnifier {
                setNeedsDisplay(SelectionGeometry.loupe(at: p, in: bounds).insetBy(dx: -24, dy: -24))
            }
            if hint && (old.y < 80 || point.y < 80 || !bounds.contains(old) || !bounds.contains(point)) {
                setNeedsDisplay(CGRect(x: 0, y: 0, width: bounds.width, height: 80))
                setNeedsDisplay(CGRect(x: 0, y: bounds.maxY - 100, width: bounds.width, height: 100))
            }
        }
    }
    var area = CGRect.zero { didSet { handles.frame = area.insetBy(dx: -6, dy: -6) } }
    var aiming = false
    var measuring = false
    private let handles = SelectionHandles()
    var adjustable = false {
        didSet {
            if adjustable {
                addSubview(handles, positioned: .above, relativeTo: nil)
                handles.needsDisplay = true
            } else {
                handles.removeFromSuperview()
            }
        }
    }
    var crosshair = false
    var magnifier = false
    var hint = false
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let item = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(item)
        tracking = item
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        session?.down(window.convertPoint(toScreen: event.locationInWindow), clicks: event.clickCount)
    }

    func position(_ toolbar: NSView, below rect: CGRect) {
        var size = toolbar.fittingSize
        let safe = window.flatMap { panel in panel.screen.map { panel.convertFromScreen($0.visibleFrame) } } ?? bounds
        size.width = min(size.width, safe.width - 12)
        toolbar.frame = SelectionGeometry.toolbar(size, below: rect, in: safe, live: display != nil)
        toolbar.needsLayout = true
        toolbar.layoutSubtreeIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        guard let display else {
            NSColor(white: 0.22, alpha: 1).setFill()
            bounds.fill()
            return
        }
        ctx.draw(display.image, in: bounds)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.44))
        ctx.addRect(bounds)
        if !area.isEmpty { ctx.addRect(area) }
        ctx.drawPath(using: .eoFill)
        if !area.isEmpty {
            ctx.setStrokeColor(NSColor(calibratedRed: 0.64, green: 0.92, blue: 0.24, alpha: 1).cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(area.insetBy(dx: -1, dy: -1))
        }
        guard aiming, bounds.contains(pointer) else { return }
        if crosshair {
            ctx.setStrokeColor(NSColor(srgbRed: 0.64, green: 0.92, blue: 0.24, alpha: 0.9).cgColor)
            ctx.setLineWidth(1 / display.scale)
            ctx.move(to: CGPoint(x: pointer.x, y: 0))
            ctx.addLine(to: CGPoint(x: pointer.x, y: bounds.height))
            ctx.move(to: CGPoint(x: 0, y: pointer.y))
            ctx.addLine(to: CGPoint(x: bounds.width, y: pointer.y))
            ctx.strokePath()
        }
        if magnifier {
            let card = SelectionGeometry.loupe(at: pointer, in: bounds)
            let box = CGRect(x: card.minX, y: card.minY + 36, width: card.width, height: card.width)
            let path = CGPath(roundedRect: card, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10)
            ctx.setFillColor(CGColor(gray: 0.12, alpha: 0.96))
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.saveGState()
            ctx.clip(to: box)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(box)
            ctx.translateBy(x: box.midX, y: box.midY)
            ctx.scaleBy(x: 7 * display.scale, y: 7 * display.scale)
            let pixel = display.pixel(at: pointer)
            ctx.translateBy(x: -(pixel.x + 0.5) / display.scale,
                            y: -(CGFloat(display.image.height) - pixel.y - 0.5) / display.scale)
            ctx.interpolationQuality = .none
            ctx.draw(display.image, in: bounds)
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor(srgbRed: 0.50, green: 0.78, blue: 0.16, alpha: 1).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeLineSegments(between: [
                CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.midX - 3.5, y: box.midY),
                CGPoint(x: box.midX + 3.5, y: box.midY), CGPoint(x: box.maxX, y: box.midY),
                CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.midY - 3.5),
                CGPoint(x: box.midX, y: box.midY + 3.5), CGPoint(x: box.midX, y: box.maxY)
            ])
            ctx.stroke(CGRect(x: box.midX - 3.5, y: box.midY - 3.5, width: 7, height: 7))
            let reading = measuring
                ? "W: \(Int((area.width * display.scale).rounded())), H: \(Int((area.height * display.scale).rounded()))"
                : "X: \(Int(pixel.x)), Y: \(Int(pixel.y))"
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let text = reading + "\n" + display.hsb(at: pixel)
            (text as NSString).draw(in: CGRect(x: card.minX, y: card.minY + 3, width: card.width, height: 30),
                                    withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                                                     .foregroundColor: NSColor.white, .paragraphStyle: style])
            ctx.restoreGState()
        }
        if hint {
            let size = area.isEmpty ? "" : "\(Int(area.width * display.scale)) × \(Int(area.height * display.scale)) px    "
            let label = (size + "拖动框选    单击截取窗口    F 全屏    ↩ 保存并拷贝全屏    Esc 取消") as NSString
            let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white]
            let width = label.size(withAttributes: style).width
            let y: CGFloat = pointer.y < 80 && pointer.x < width + 52 ? bounds.height - 76 : 32
            NSColor(white: 0.08, alpha: 0.88).setFill()
            NSBezierPath(roundedRect: CGRect(x: 20, y: y - 7,
                                             width: width + 24, height: 30), xRadius: 8, yRadius: 8).fill()
            label.draw(at: CGPoint(x: 32, y: y), withAttributes: style)
        }
    }
}

// The canvas covers the interior of the selection. Draw handles above it
// without intercepting clicks intended for the toolbar or annotations.
private final class SelectionHandles: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(calibratedRed: 0.64, green: 0.92, blue: 0.24, alpha: 1).cgColor)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2)
        for handle in SelectionGeometry.handles {
            let p = SelectionGeometry.point(handle, in: bounds.insetBy(dx: 6, dy: 6))
            ctx.addEllipse(in: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
            ctx.drawPath(using: .fillStroke)
        }
    }
}
