import AppKit

// Kept only by live pins and shelf items. Export, drag, clipboard and restored
// pins always use the flattened image, never the original under a mosaic.
struct AnnotationDocument {
    let original: CGImage
    let size: CGSize
    let marks: [AnnotationMark]
    let shadow: Bool
    var radius: CGFloat = 0
}

@MainActor
final class AnnotationCanvas: NSView, NSTextViewDelegate {
    var onAction: ((String) -> Void)?
    lazy var toolbar = AnnotationToolbar(canvas: self)
    var styleTool: AnnotationTool? { selected.map { marks[$0].tool } ?? tool }
    private(set) var tool: AnnotationTool? {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    private(set) var marks: [AnnotationMark] = []
    private(set) var color = NSColor.systemRed
    private var strokeWidth: CGFloat = 4
    private var typeWidths: [AnnotationTool: CGFloat] = [:]
    private(set) var width: CGFloat {
        get {
            guard let target = styleTool, target == .text || target == .number else { return strokeWidth }
            return typeWidths[target] ?? 2 // 12 + 3 × 2 = 18 pt
        }
        set {
            if let target = styleTool, target == .text || target == .number { typeWidths[target] = newValue }
            else { strokeWidth = newValue }
        }
    }
    private var defaultsByTool: [AnnotationTool: MarkOptions] = [:]
    var options: MarkOptions {
        if let selected { return marks[selected].options }
        return tool.flatMap { defaultsByTool[$0] } ?? MarkOptions()
    }
    private(set) var image: CGImage?
    private var pixelated: CGImage?
    private var logicalSize = CGSize.zero
    private var selected: Int?
    private var editor: NSTextView?
    private var creatingCounter = false
    private var freshCounter: Int?
    private var editorAnchor = CGPoint.zero
    private var editingImage: Bool?
    private var past: [[AnnotationMark]] = []
    private var future: [[AnnotationMark]] = []
    private enum Operation { case create, move, resize(Int), erase }
    private var drag: (operation: Operation, start: CGPoint, before: [AnnotationMark])?

    var isDrawing: Bool { tool != nil || drag != nil || editor != nil }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    // NSCursor measures the hotspot from the top left. The lower left edge
    // of the eraser is the point that touches the annotation.
    private static let eraserCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            let outline = NSBezierPath()
            outline.move(to: NSPoint(x: 2, y: 15))
            outline.line(to: NSPoint(x: 15, y: 2))
            outline.line(to: NSPoint(x: 22, y: 9))
            outline.line(to: NSPoint(x: 9, y: 22))
            outline.close()
            outline.lineJoinStyle = .round
            NSColor.white.setFill()
            outline.fill()
            NSColor.white.setStroke()
            outline.lineWidth = 3.5
            outline.stroke()
            let sleeve = NSBezierPath()
            sleeve.move(to: NSPoint(x: 8, y: 9))
            sleeve.line(to: NSPoint(x: 15, y: 2))
            sleeve.line(to: NSPoint(x: 22, y: 9))
            sleeve.line(to: NSPoint(x: 15, y: 16))
            sleeve.close()
            NSColor(srgbRed: 0.98, green: 0.53, blue: 0.60, alpha: 1).setFill()
            sleeve.fill()
            NSColor.black.setStroke()
            outline.lineWidth = 1.5
            outline.move(to: NSPoint(x: 8, y: 9))
            outline.line(to: NSPoint(x: 15, y: 16))
            outline.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 5.5, y: 18.5))
    }()

    // Keep the drawing point visible, with a tool badge just below it.
    private static func drawingCursor(_ symbol: String) -> NSCursor {
        guard let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.black])) else { return .crosshair }
        let image = NSImage(size: NSSize(width: 31, height: 31), flipped: false) { _ in
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: 1, y: 23))
            cross.line(to: CGPoint(x: 15, y: 23))
            cross.move(to: CGPoint(x: 8, y: 16))
            cross.line(to: CGPoint(x: 8, y: 30))
            NSColor.white.setStroke()
            cross.lineWidth = 3
            cross.stroke()
            NSColor.black.setStroke()
            cross.lineWidth = 1.5
            cross.stroke()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: 11, y: 0, width: 20, height: 20)).fill()
            icon.draw(in: CGRect(x: 14, y: 3, width: 14, height: 14))
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 8, y: 8))
    }

    private static func nibCursor(marker: Bool) -> NSCursor {
        let image = NSImage(size: NSSize(width: 26, height: 26), flipped: true) { _ in
            func polygon(_ points: [(CGFloat, CGFloat)]) -> NSBezierPath {
                let path = NSBezierPath()
                for (index, p) in points.enumerated() {
                    let point = CGPoint(x: p.0, y: p.1)
                    if index == 0 { path.move(to: point) } else { path.line(to: point) }
                }
                path.close()
                path.lineJoinStyle = .round
                return path
            }
            let body = polygon(marker
                ? [(2,23),(2,20),(6,16),(6,13),(17,2),(24,9),(13,20),(10,20),(7,23)]
                : [(2,24),(5,16),(19,2),(24,7),(10,21)])
            NSColor.white.setStroke()
            body.lineWidth = 3.5
            body.stroke()
            NSColor.white.setFill()
            body.fill()
            let ink = marker ? NSColor(srgbRed: 1, green: 0.86, blue: 0.13, alpha: 1)
                             : NSColor(srgbRed: 0.19, green: 0.35, blue: 0.86, alpha: 1)
            ink.setFill()
            polygon(marker ? [(8,11),(17,2),(24,9),(15,18)] : [(5,16),(17,4),(22,9),(10,21)]).fill()
            if marker { polygon([(2,23),(2,20),(6,16),(10,20),(7,23)]).fill() }
            else { NSColor.black.setFill(); polygon([(2,24),(4,19),(7,22)]).fill() }
            NSColor.black.setStroke()
            body.lineWidth = 1.35
            body.move(to: marker ? CGPoint(x: 6, y: 16) : CGPoint(x: 5, y: 16))
            body.line(to: marker ? CGPoint(x: 10, y: 20) : CGPoint(x: 10, y: 21))
            body.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: marker ? CGPoint(x: 4.5, y: 23) : CGPoint(x: 2, y: 24))
    }

    private static let penCursor = nibCursor(marker: false)
    private static let markerCursor = nibCursor(marker: true)
    private static let counterCursor = drawingCursor("1.circle")
    private static let mosaicCursor = drawingCursor("square.grid.3x3.fill")

    var toolCursor: NSCursor? {
        switch tool {
        case .eraser: return Self.eraserCursor
        case .text: return .iBeam
        case .pen: return Self.penCursor
        case .marker: return Self.markerCursor
        case .number: return Self.counterCursor
        case .mosaic: return Self.mosaicCursor
        case .rectangle, .ellipse, .line, .arrow: return .crosshair
        case nil: return editingImage == false ? .openHand : nil
        }
    }

    private var toolTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let toolTracking { removeTrackingArea(toolTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways,
            .cursorUpdate, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(tracking)
        toolTracking = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        (window as? SelectionPanel)?.updateToolCursor(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        (window as? SelectionPanel)?.updateToolCursor(at: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard let panel = window as? SelectionPanel, tool != nil else {
            super.cursorUpdate(with: event)
            return
        }
        panel.updateToolCursor(at: event.locationInWindow)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // Active tools use cursorUpdate. A second AppKit cursor rectangle can
        // pop its cursor after the toolbar's exit event has been delivered.
        if window is SelectionPanel, tool != nil { return }
        guard let toolCursor else { return }
        let area = tool != nil ? visibleRect : bounds.insetBy(dx: 6, dy: 6)
        addCursorRect(area, cursor: toolCursor)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    /// SelectionSession calls this before measuring the toolbar for imported images.
    func setEditingImage(_ value: Bool) {
        editingImage = value
        toolbar.setEditingImage(value)
    }

    func load(_ image: CGImage) {
        endEditing(cancel: true)
        drag = nil
        selected = nil
        freshCounter = nil
        tool = nil
        marks.removeAll()
        past.removeAll()
        future.removeAll()
        replaceImage(image)
    }

    func document(shadow: Bool, radius: CGFloat = 0) -> AnnotationDocument? {
        endEditing()
        guard let image, !marks.isEmpty || radius > 0 else { return nil }
        return AnnotationDocument(original: image, size: logicalSize, marks: marks, shadow: shadow, radius: radius)
    }

    func restore(_ document: AnnotationDocument) {
        load(document.original)
        let factor = bounds.width / document.size.width
        marks = document.marks.map { mark in
            var copy = mark
            copy.points = mark.points.map { CGPoint(x: $0.x * factor, y: $0.y * factor) }
            copy.width *= factor
            copy.options.corner *= factor
            return copy
        }
        refresh()
    }

    /// Re-cropping keeps the annotation geometry in points relative to the canvas origin.
    func replaceImage(_ image: CGImage) {
        endEditing()
        complete()
        self.image = image
        logicalSize = bounds.isEmpty ? CGSize(width: image.width, height: image.height) : bounds.size
        pixelated = nil
        toolbar.setEditingImage(editingImage ?? (enclosingScrollView != nil))
        toolbar.configureSelection(size: CGSize(width: image.width, height: image.height),
                                   window: false, shadow: false, radius: 0)
        refresh()
    }

    private func refresh() {
        needsDisplay = true
        toolbar.refresh()
    }

    private func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    // All geometry stays in the original view's points, including on Retina displays.
    private func paint(_ context: CGContext, size: CGSize, preview: Bool) {
        guard let image else { return }
        let area = CGRect(origin: .zero, size: logicalSize)
        if pixelated == nil && marks.contains(where: { $0.tool == .mosaic }),
           let small = bitmap(max(1, Int(area.width / 12)), max(1, Int(area.height / 12))) {
            small.interpolationQuality = .high
            small.draw(image, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
            pixelated = small.makeImage()
        }
        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        defer {
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }
        context.scaleBy(x: size.width / area.width, y: size.height / area.height)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if !preview { context.setBlendMode(.copy) }
        context.draw(image, in: area)
        if !preview { context.setBlendMode(.normal) }
        for (i, mark) in marks.enumerated() {
            if preview && editor != nil && selected == i && mark.tool == .text { continue }
            var visible = mark
            if !preview || (editor != nil && selected == i) { visible.note = "" }
            visible.draw(in: context, mosaic: pixelated, bounds: area)
        }
        guard preview, editor == nil, let selected else { return }
        let mark = marks[selected]
        guard !mark.tool.freehand else { return }
        context.setLineWidth(1)
        if mark.handles.isEmpty {
            context.setStrokeColor(NSColor.systemGreen.cgColor)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.stroke(mark.rect.insetBy(dx: -3, dy: -3))
            return
        }
        context.setStrokeColor(NSColor.white.cgColor)
        context.setFillColor(NSColor.systemGreen.cgColor)
        for p in mark.handles {
            context.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            context.drawPath(using: .fillStroke)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext { paint(context, size: bounds.size, preview: true) }
    }

    func rendered() -> CGImage? {
        endEditing()
        guard let image else { return nil }
        guard !marks.isEmpty else { return image }
        let notes = marks.filter { $0.tool == .number && $0.options.notes && !$0.note.isEmpty }
        let scale = CGFloat(image.width) / logicalSize.width
        let column: CGFloat = notes.isEmpty ? 0 : 260
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black
        ]
        let rows = notes.map { mark -> (AnnotationMark, CGFloat) in
            let height = (mark.note as NSString).boundingRect(
                with: CGSize(width: column - 64, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes).height
            return (mark, max(28, ceil(height)))
        }
        let height = rows.reduce(CGFloat(12)) { $0 + $1.1 + 12 }
        let h = rows.isEmpty ? image.height : max(image.height, Int(ceil(height * scale)))
        guard let context = bitmap(image.width + Int(ceil(column * scale)), h) else { return nil }
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(h - image.height))
        context.clip(to: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        paint(context, size: CGSize(width: image.width, height: image.height), preview: false)
        context.restoreGState()
        if !rows.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            context.translateBy(x: CGFloat(image.width), y: CGFloat(h))
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: column, height: CGFloat(h) / scale))
            var y: CGFloat = 12
            for (mark, rowHeight) in rows {
                var badge = mark
                badge.note = ""
                badge.options.pointed = false
                badge.points = [CGPoint(x: 26, y: y + 14)]
                badge.width = 1
                badge.draw(in: context, mosaic: nil, bounds: .zero)
                (mark.note as NSString).draw(with: CGRect(x: 50, y: y + 4, width: column - 64, height: rowHeight),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
                y += rowHeight + 12
            }
        }
        return context.makeImage()
    }

    private func logical(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * logicalSize.width / max(1, bounds.width),
                y: point.y * logicalSize.height / max(1, bounds.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit !== self || isDrawing { return hit }
        let p = logical(convert(point, from: superview))
        if let selected, marks[selected].handle(at: p) != nil { return self }
        return marks.contains { $0.contains(p) } ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        begin(logical(convert(event.locationInWindow, from: nil)), clicks: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        update(logical(convert(event.locationInWindow, from: nil)), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        mouseDragged(with: event)
        complete()
    }

    func begin(_ point: CGPoint, clicks: Int = 1) {
        let previousFreshCounter = freshCounter
        freshCounter = nil
        if clicks == 2, creatingCounter, let i = selected, i == previousFreshCounter,
           editor?.string.isEmpty == true, marks[i].contains(point) {
            endEditing(cancel: true)
            performAction("doubleClick")
            return
        }
        endEditing()
        window?.makeFirstResponder(self)
        defer { refresh() }
        let hit = marks.lastIndex { mark in
            var target = mark
            if tool == .number && clicks == 1 { target.note = "" }
            return target.contains(point)
        }
        if tool == .eraser {
            selected = nil
            if clicks == 2 && hit == nil {
                performAction("doubleClick")
                return
            }
            drag = (.erase, point, marks)
            if let hit { marks.remove(at: hit) }
            return
        }
        if let selected, let handle = marks[selected].handle(at: point) {
            if clicks == 2 {
                performAction("doubleClick")
                return
            }
            drag = (.resize(handle), point, marks)
            return
        }
        selected = hit
        if let hit {
            if clicks == 2, hit == previousFreshCounter, marks[hit].tool == .number {
                marks = past.popLast() ?? marks
                selected = nil
                performAction("doubleClick")
                return
            }
            color = marks[hit].color
            width = marks[hit].width
            if clicks >= 2 && marks[hit].tool == .text { edit(point: marks[hit].points[0]) }
            else if clicks >= 2 && marks[hit].tool == .number && marks[hit].options.notes {
                edit(point: marks[hit].points[0])
            }
            else if clicks == 2 { performAction("doubleClick") }
            else { drag = (.move, point, marks) }
            return
        }
        if clicks == 2 { performAction("doubleClick"); return }
        guard let tool else { return }
        if tool == .text { edit(point: point); return }
        var mark = AnnotationMark(tool: tool, points: [point, point], color: color, width: width)
        mark.options = options
        if tool == .number {
            creatingCounter = mark.options.notes
            if !creatingCounter { record(marks) }
            freshCounter = marks.count
        } else {
            drag = (.create, point, marks)
        }
        selected = marks.count
        marks.append(mark)
        if tool == .number {
            renumber()
            if creatingCounter { edit(point: point) }
        }
    }

    func doubleClickEmptyEditor(_ view: NSTextView) -> Bool {
        guard view === editor, selected == nil, view.string.isEmpty else { return false }
        endEditing(cancel: true)
        performAction("doubleClick")
        return true
    }

    func update(_ point: CGPoint, shift: Bool = false) {
        guard let drag else { return }
        needsDisplay = true
        if case .erase = drag.operation {
            if let i = marks.lastIndex(where: { $0.contains(point) }) { marks.remove(at: i) }
            return
        }
        guard let i = selected else { return }
        let dx = point.x - drag.start.x, dy = point.y - drag.start.y
        switch drag.operation {
        case .move:
            marks[i].points = drag.before[i].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        case .resize(let index):
            let old = drag.before[i]
            if old.tool.hasEndpoints { marks[i].points[index] = point }
            else if index < 4 { marks[i].points = [old.handles[(index + 2) % 4], point] }
            else {
                let r = old.rect
                let opposite = old.handles[4 + (index - 4 + 2) % 4]
                if index.isMultiple(of: 2) {
                    marks[i].points = [CGPoint(x: r.minX, y: opposite.y), CGPoint(x: r.maxX, y: point.y)]
                } else {
                    marks[i].points = [CGPoint(x: opposite.x, y: r.minY), CGPoint(x: point.x, y: r.maxY)]
                }
            }
        case .create:
            if marks[i].tool.freehand {
                if marks[i].points.last != point { marks[i].points.append(point) }
            } else if shift && marks[i].tool.hasEndpoints {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
                marks[i].points[1] = CGPoint(x: drag.start.x + hypot(dx, dy) * cos(angle),
                                             y: drag.start.y + hypot(dx, dy) * sin(angle))
            } else if shift {
                let side = max(abs(dx), abs(dy))
                marks[i].points[1] = CGPoint(x: drag.start.x + (dx < 0 ? -side : side),
                                             y: drag.start.y + (dy < 0 ? -side : side))
            } else { marks[i].points[1] = point }
        case .erase: break
        }
    }

    func complete() {
        guard let drag else { return }
        self.drag = nil
        defer { refresh() }
        if let i = selected {
            let mark = marks[i]
            if i < drag.before.count && mark.points == drag.before[i].points { return }
            if mark.tool != .number && mark.tool != .text {
                let r = mark.rect
                if (mark.tool.hasEndpoints || mark.tool.freehand ? max(r.width, r.height) : min(r.width, r.height)) < 1 {
                    marks = drag.before
                    selected = nil
                    return
                }
            }
        } else if marks.count == drag.before.count { return }
        if case .erase = drag.operation { renumber() }
        record(drag.before)
    }

    private func record(_ before: [AnnotationMark]) {
        past.append(before)
        if past.count > 100 { past.removeFirst() }
        future.removeAll()
    }

    func choose(_ value: AnnotationTool?) {
        endEditing()
        complete()
        selected = nil
        freshCounter = nil
        tool = tool == value ? nil : value
        window?.makeFirstResponder(self)
        refresh()
        if let panel = window as? SelectionPanel {
            panel.updateToolCursor(at: panel.mouseLocationOutsideOfEventStream)
        }
    }

    // Wheel modifiers follow the order of the sliders in the tool's options row.
    func adjustSlider(_ step: CGFloat, modifiers: NSEvent.ModifierFlags) {
        guard let tool = styleTool, !modifiers.contains(.option) else { return }
        let second = modifiers.contains(.command)
        var settings = options
        if tool == .rectangle && second == (settings.fill == .outline) {
            settings.corner = min(32, max(0, settings.corner + step))
            configure(settings)
        } else if tool == .arrow && second {
            settings.opacity = min(1, max(0, settings.opacity + step / 30))
            configure(settings)
        } else if !second && (!(tool == .rectangle || tool == .ellipse) || settings.fill == .outline) {
            style(width: min(12, max(1, width + step / 2)))
        }
    }

    func configure(_ options: MarkOptions) {
        endEditing()
        complete()
        freshCounter = nil
        guard let target = styleTool else { return }
        defaultsByTool[target] = options
        if let selected, marks[selected].options != options {
            record(marks)
            marks[selected].options = options
            if target == .number { renumber() }
        }
        refresh()
    }

    private func renumber() {
        var counts: [Int: Int] = [:]
        for i in marks.indices where marks[i].tool == .number {
            let options = marks[i].options
            let start = max(options.letters ? 1 : 0, options.start)
            let key = options.letters ? -start : start
            let value = min(start, Int.max - marks.count) + counts[key, default: 0]
            counts[key, default: 0] += 1
            // AnnotationMark converts the ordinal to A…Z, AA… when drawing.
            marks[i].text = String(value)
        }
    }

    func style(color newColor: NSColor? = nil, width newWidth: CGFloat? = nil) {
        endEditing()
        complete()
        freshCounter = nil
        color = newColor ?? color
        width = newWidth ?? width
        if let i = selected {
            record(marks)
            marks[i].color = color
            marks[i].width = width
        }
        refresh()
    }

    func performAction(_ action: String) {
        endEditing()
        complete()
        freshCounter = nil
        defer { refresh() }
        switch action {
        case "undo":
            guard let previous = past.popLast() else { return }
            future.append(marks)
            marks = previous
        case "redo":
            guard let next = future.popLast() else { return }
            past.append(marks)
            marks = next
        case "delete":
            guard let selected else { return }
            record(marks)
            marks.remove(at: selected)
            renumber()
        case "clear":
            guard !marks.isEmpty else { return }
            record(marks)
            marks.removeAll()
        default: onAction?(action); return
        }
        selected = nil
    }

    private func edit(point: CGPoint) {
        let mark = selected.map { marks[$0] } ?? AnnotationMark(tool: .text, points: [point], color: color, width: width)
        let field = NSTextView()
        field.isRichText = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.insertionPointColor = color
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = false
        field.textContainer?.containerSize = CGSize(width: 100000, height: 100000)
        field.font = mark.font
        field.textColor = color
        field.string = mark.text
        if mark.tool == .number {
            field.string = mark.note
            field.font = .systemFont(ofSize: 14)
            field.textColor = .labelColor
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            field.insertionPointColor = .labelColor
            field.textContainerInset = CGSize(width: 8, height: 6)
            field.textContainer?.widthTracksTextView = true
            field.wantsLayer = true
            field.layer?.cornerRadius = 7
            field.layer?.borderWidth = 1
            field.layer?.borderColor = NSColor.separatorColor.cgColor
            field.setAccessibilityLabel("计数器备注")
        } else {
            field.wantsLayer = true
            field.layer?.borderWidth = 1
            field.layer?.borderColor = NSColor.systemGreen.cgColor
            field.textContainerInset = CGSize(width: 4, height: 4)
        }
        field.delegate = self
        editor = field
        editorAnchor = point
        addSubview(field)
        resizeEditor()
        window?.makeFirstResponder(field)
        field.selectAll(nil)
    }

    private func resizeEditor() {
        guard let field = editor else { return }
        if let selected, marks[selected].tool == .number {
            var counter = marks[selected]
            counter.note = ""
            let badge = counter.rect
            let width = min(224, bounds.width)
            let right = badge.maxX + 8
            let x = right + width <= bounds.width ? right : max(0, badge.minX - width - 8)
            let textHeight = (field.string as NSString).boundingRect(
                with: CGSize(width: max(1, width - 16), height: 160),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: field.font!]).height
            let height = min(bounds.height, max(32, ceil(textHeight) + 14))
            let y = max(0, min(bounds.height - height, badge.midY - height / 2))
            field.frame = CGRect(x: x, y: y, width: width, height: height)
            return
        }
        let size = ((field.string + " ") as NSString).boundingRect(
            with: CGSize(width: 100000, height: 100000), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: field.font!]).size
        let inset = field.textContainerInset
        field.frame = CGRect(x: editorAnchor.x, y: editorAnchor.y - ceil(size.height) - 2,
                             width: max(50, ceil(size.width) + 12), height: ceil(size.height) + 2)
            .insetBy(dx: -inset.width, dy: -inset.height)
    }

    func textDidChange(_ notification: Notification) { resizeEditor() }
    func textDidEndEditing(_ notification: Notification) { endEditing() }

    private func endEditing(cancel: Bool = false) {
        freshCounter = nil
        guard let field = editor else { return }
        editor = nil
        field.delegate = nil
        field.removeFromSuperview()
        defer { refresh() }
        if let i = selected, marks[i].tool == .number {
            // A new badge and its note form a single undo step.
            if creatingCounter {
                creatingCounter = false
                if cancel {
                    marks.remove(at: i)
                    selected = nil
                    return
                }
                record(Array(marks.dropLast()))
            } else {
                guard !cancel, field.string != marks[i].note else { return }
                record(marks)
            }
            marks[i].note = field.string
            return
        }
        guard !cancel else { return }
        let value = field.string
        if let i = selected {
            guard value != marks[i].text else { return }
            record(marks)
            if value.isEmpty { marks.remove(at: i); selected = nil }
            else { marks[i].text = value }
        } else if !value.isEmpty {
            record(marks)
            var mark = AnnotationMark(tool: .text, points: [editorAnchor],
                                      color: color, width: width, text: value)
            mark.options = options
            selected = marks.count
            marks.append(mark)
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if historyCommand(event) != nil { return handleKey(event) }
        return super.performKeyEquivalent(with: event)
    }

    private func historyCommand(_ event: NSEvent) -> String? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option]) == .command else { return nil }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Some input methods supply no Latin character for the physical Z key.
        if key == "z" || (event.keyCode == 6 && (key.isEmpty || !key.canBeConverted(to: .ascii))) {
            return event.modifierFlags.contains(.shift) ? "redo" : "undo"
        }
        return key == "y" ? "redo" : nil
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if let action = historyCommand(event) {
            if let editor {
                if action == "redo" { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
            } else {
                performAction(action)
            }
            return true
        }
        let command = event.modifierFlags.contains(.command)
        if let editor {
            if command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "v": editor.pasteAsPlainText(nil)
                case "x": editor.cut(nil)
                case "s": performAction("save")
                default: return false
                }
                return true
            }
            if (123...126).contains(event.keyCode) || [51, 117].contains(event.keyCode) {
                editor.keyDown(with: event)
                return true
            }
            if [36, 76].contains(event.keyCode) && event.modifierFlags.contains(.shift) {
                editor.insertNewline(nil)
                return true
            }
            guard event.keyCode == 53 || ([36, 76].contains(event.keyCode) && !event.modifierFlags.contains(.shift)) else { return false }
            endEditing(cancel: event.keyCode == 53)
            window?.makeFirstResponder(self)
            return true
        }
        if event.keyCode == 53 {
            if let drag { marks = drag.before; self.drag = nil; selected = nil; refresh() }
            else if selected != nil || tool != nil { choose(nil) }
            else { performAction("cancel") }
            return true
        }
        if command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": performAction("copy")
            case "s": performAction("save")
            default: return false
            }
            return true
        }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let key = event.charactersIgnoringModifiers?.lowercased(),
           let next = AnnotationTool.allCases.first(where: { $0.shortcut == key }) {
            if !event.isARepeat && drag == nil { choose(next) }
            return true
        }
        switch event.keyCode {
        case 36, 76: performAction("finish")
        case 51, 117:
            guard selected != nil else { return false }
            performAction("delete")
        case 123...126:
            guard let i = selected, drag == nil else { return false }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta = [CGPoint(x: -step, y: 0), CGPoint(x: step, y: 0),
                         CGPoint(x: 0, y: -step), CGPoint(x: 0, y: step)][Int(event.keyCode) - 123]
            record(marks)
            marks[i].points = marks[i].points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
            refresh()
        default: return false
        }
        return true
    }
}
