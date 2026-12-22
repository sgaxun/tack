import AppKit

// The full-width cord never receives input. Card clips follow the same parabola.
final class ShelfCord: NSView {
    static let pitch: CGFloat = 134
    static let height: CGFloat = 32
    static let panelHeight: CGFloat = 146
    static func drop(_ distance: CGFloat, width: CGFloat) -> CGFloat {
        let t = 2 * distance / max(1, width)
        return 3 + 24 * max(0, 1 - t * t)
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, y = bounds.maxY - Self.drop(w / 2, width: w)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: y))
        path.curve(to: NSPoint(x: w, y: y), controlPoint1: NSPoint(x: w / 3, y: y - 32),
                   controlPoint2: NSPoint(x: 2 * w / 3, y: y - 32))
        NSColor.black.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 2
        path.stroke()
        NSColor.white.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

@MainActor
final class ShelfView: NSView, NSDraggingSource {
    static let previewSize = CGSize(width: 200, height: 125)
    static let miniSize = CGSize(width: 40, height: 125)
    static let miniRadius: CGFloat = 25
    private var miniTint: NSImage?

    // Keep only a few color samples from the screenshot for the frosted handle.
    private static func tint(from image: CGImage) -> NSImage? {
        guard let context = CGContext(data: nil, width: 4, height: 12, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 12))
        return context.makeImage().map { NSImage(cgImage: $0, size: .zero) }
    }
    static let previewGap: CGFloat = 16
    static let previewPitch = previewSize.height + previewGap
    private var stack = false
    private var top = true
    private var hoveredIndex: Int?
    private let minimize = NSButton()
    private static let actions = [
        ("copy", "复制", "doc.on.doc"), ("save", "保存", "square.and.arrow.down"),
        ("pin", "置顶", "pin"), ("edit", "编辑", "pencil"), ("qr", "识别二维码", "qrcode"),
        ("ocr", "识别文字", "text.viewfinder"),
        ("all", "全选", "checkmark.circle"), ("remove", "移除所选", "trash"),
        ("hide", "隐藏拖放架", "xmark")
    ]
    private weak var manager: ShelfManager?
    private var compact = false
    private var single = false
    private var hanging = false
    var cordWidth: CGFloat = 1440
    var cordCenter: CGFloat = 0
    private var cards: Bool { hanging && !compact && manager?.store.items.isEmpty == false }
    private var shortBar: Bool { cards && bounds.width < 250 }
    private let more = NSButton()
    private var left = false
    private static let accent = NSColor.controlAccentColor
    private var offset: CGFloat = 0
    private var pressed: (point: NSPoint, id: UUID?, flags: NSEvent.ModifierFlags)?
    private var drag: (files: ShelfFiles, ids: Set<UUID>)?
    private var tracking: NSTrackingArea?
    private var preview: NSPopover?
    var previewVisible: Bool { preview?.isShown == true }

    init(manager: ShelfManager) {
        self.manager = manager
        super.init(frame: .zero)
        wantsLayer = true
        for (index, action) in Self.actions.enumerated() {
            let icon = NSImage(systemSymbolName: action.2, accessibilityDescription: action.1) ?? NSImage()
            let button = NSButton(image: icon, target: self, action: #selector(clicked(_:)))
            button.isBordered = false
            button.contentTintColor = .white
            button.image = icon.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            button.bezelStyle = .accessoryBarAction
            button.showsBorderOnlyWhileMouseInside = true
            button.tag = index
            button.toolTip = action.1
            button.setAccessibilityLabel(action.1)
            addSubview(button)
        }
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多")
        more.title = ""
        more.toolTip = "更多"
        more.isBordered = false
        more.contentTintColor = .white
        more.target = self
        more.action = #selector(showMenu)
        more.isHidden = true
        minimize.title = ""
        minimize.image = NSImage(systemSymbolName: "minus", accessibilityDescription: "切换到迷你模式")
        minimize.toolTip = "切换到迷你模式"
        minimize.setAccessibilityLabel("切换到迷你模式")
        minimize.isBordered = false
        minimize.contentTintColor = .white
        minimize.wantsLayer = true
        minimize.layer?.cornerRadius = 11
        minimize.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.84).cgColor
        minimize.layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        minimize.layer?.borderWidth = 0.5
        minimize.target = self
        minimize.action = #selector(collapseStack)
        minimize.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        if stack { hover(at: convert(event.locationInWindow, from: nil)) } else { showTools(true) }
        manager?.pointer(true)
    }
    override func mouseMoved(with event: NSEvent) {
        if stack { hover(at: convert(event.locationInWindow, from: nil)) }
    }
    @objc private func collapseStack() { manager?.minimize() }

    private func hover(at point: CGPoint) {
        let index = manager?.store.items.indices.first { rect($0).contains(point) }
        guard index != hoveredIndex else { return }
        hoveredIndex = index
        layoutTools()
        for case let button as NSButton in subviews { button.isHidden = index == nil }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { showTools(false); manager?.pointer(false) }

    func showTools(_ hovered: Bool) {
        if stack {
            if hovered, let window {
                hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
                return
            }
            hoveredIndex = nil
        }
        for case let button as NSButton in subviews {
            if stack { button.isHidden = hoveredIndex == nil; continue }
            let visible = button === more ? shortBar : (!shortBar || [0, 2, 3].contains(button.tag))
            button.isHidden = !visible || compact || ((single || cards) && !hovered)
        }
        needsDisplay = true
    }

    private var maxOffset: CGFloat {
        let count = CGFloat(manager?.store.items.count ?? 0)
        if stack { return max(0, count * Self.previewPitch - Self.previewGap - bounds.height) }
        return max(0, (cards ? count * ShelfCord.pitch : count * 120 + 16) - bounds.width)
    }

    private var toolbar: NSRect {
        if stack {
            let card = rect(hoveredIndex ?? 0)
            return NSRect(x: 6, y: card.minY + 6, width: bounds.width - 12, height: 32)
        }
        let width = min(240, bounds.width - (shortBar ? 24 : 16))
        return NSRect(x: (bounds.width - width) / 2, y: cards ? 14 : 7, width: width, height: 32)
    }

    func render(compact: Bool, resetScroll: Bool, hanging: Bool = false, left: Bool = false,
                single: Bool = false, stack: Bool = false, top: Bool = true) {
        if self.stack != stack && !compact { offset = 0 }
        self.stack = stack
        self.top = top
        hoveredIndex = nil
        if stack { addSubview(minimize) } else { minimize.removeFromSuperview() }
        self.single = single
        self.left = left
        self.compact = compact
        self.hanging = hanging
        miniTint = compact && !hanging ? manager?.store.current.flatMap(Self.tint(from:)) : nil
        if shortBar { addSubview(more) } else { more.removeFromSuperview() }
        if resetScroll || !compact { offset = resetScroll ? 0 : min(offset, maxOffset) }
        toolTip = compact ? "点击展开拖放架" : "按住 ⌘ 多选，按住 ⇧ 连选，滚动查看更多截图"
        layoutTools()
        showTools(false)
    }

    private func layoutTools() {
        let step = max(0, (toolbar.width - 8) / CGFloat(shortBar ? 4 : Self.actions.count))
        let start = toolbar.minX + 4
        for case let button as NSButton in subviews {
            if button === minimize {
                button.frame = NSRect(x: bounds.maxX - 30, y: rect(hoveredIndex ?? 0).maxY - 30, width: 22, height: 22)
                continue
            }
            let index = shortBar ? (button === more ? 3 : [0, 2, 3].firstIndex(of: button.tag) ?? 0) : button.tag
            button.isEnabled = button.tag == Self.actions.count - 1 || manager?.store.current != nil
            button.frame = NSRect(x: start + CGFloat(index) * step, y: toolbar.minY + 2, width: step, height: 28)
        }
    }

    private func rect(_ index: Int) -> NSRect {
        if stack {
            let distance = CGFloat(index) * Self.previewPitch - offset
            let height = Self.previewSize.height
            return NSRect(x: 0, y: top ? bounds.maxY - distance - height : distance, width: bounds.width, height: height)
        }
        if cards {
            let x = (CGFloat(index) + 0.5) * ShelfCord.pitch - offset
            let y = bounds.maxY - ShelfCord.drop(x - cordCenter, width: cordWidth)
            return NSRect(x: x - 59, y: y - 112, width: 118, height: 98)
        }
        if single { return bounds }
        let count = manager?.store.items.count ?? 0
        let start = max(8, bounds.midX - CGFloat(count) * 60)
        return NSRect(x: start + CGFloat(index) * 120 + 4 - offset, y: 46, width: 112, height: 80)
    }

    private func item(at point: NSPoint) -> ShelfItems.Item? {
        guard let store = manager?.store else { return nil }
        if compact { return store.items.first { $0.id == store.focus } }
        guard let index = store.items.indices.first(where: { rect($0).contains(point) }) else { return nil }
        return store.items[index]
    }

    private func drawMini(count: Int) {
        let radius = Self.miniRadius
        let extended = NSRect(x: left ? -radius : 0, y: 0, width: bounds.width + radius, height: bounds.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: extended, xRadius: radius, yRadius: radius).addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        miniTint?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 0.72)
        NSGradient(colors: [NSColor(white: 1, alpha: 0.36), NSColor(white: 1, alpha: 0.17),
                            NSColor(white: 1, alpha: 0.17), NSColor(white: 1, alpha: 0.36)])?
            .draw(in: bounds, angle: 90)
        let ink = NSColor(white: 0.04, alpha: 0.86)
        let dx: CGFloat = left ? -2.75 : 2.75
        let arrow = NSBezierPath()
        arrow.move(to: CGPoint(x: bounds.midX + dx, y: bounds.midY + 13.5))
        arrow.line(to: CGPoint(x: bounds.midX - dx, y: bounds.midY))
        arrow.line(to: CGPoint(x: bounds.midX + dx, y: bounds.midY - 13.5))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 4.5
        ink.setStroke()
        arrow.stroke()
        let label = String(count) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold), .foregroundColor: ink
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: CGPoint(x: round(bounds.midX - size.width / 2), y: round(18 - size.height / 2)),
                   withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let store = manager?.store else { return }
        if compact {
            if !hanging { drawMini(count: store.items.count); return }
            let symbol = NSImage(systemSymbolName: "chevron.down",
                                 accessibilityDescription: "展开拖放架")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .bold)
                    .applying(.init(paletteColors: [.labelColor])))
            if let symbol {
                let size = symbol.size
                symbol.draw(at: NSPoint(x: round(bounds.midX - size.width/2), y: round(bounds.midY - size.height/2)),
                            from: .zero, operation: .sourceOver, fraction: 1)
            }
            return
        }
        let label: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor
        ]
        if store.items.isEmpty {
            ("暂无截图" as NSString).draw(at: NSPoint(x: bounds.midX - 26, y: 50), withAttributes: label)
        } else if stack {
            drawStack(store, in: dirtyRect)
        } else if cards {
            drawCards(store, in: dirtyRect)
        } else if single, let item = store.items.first {
            let image = NSImage(cgImage: item.thumbnail, size: .zero)
            let factor = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let w = image.size.width * factor, h = image.size.height * factor
            image.draw(in: NSRect(x: bounds.midX - w/2, y: bounds.midY - h/2, width: w, height: h))
        } else {
            drawThumbnails(store, in: dirtyRect)
        }
        guard subviews.contains(where: { !$0.isHidden && $0 is NSButton }) else { return }
        let bar = NSBezierPath(roundedRect: toolbar, xRadius: 16, yRadius: 16)
        NSColor(white: 0.09, alpha: single ? 0.91 : 0.8).setFill()
        bar.fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        bar.lineWidth = 0.5
        bar.stroke()
    }

    private func drawStack(_ store: ShelfItems, in dirtyRect: NSRect) {
        for (index, item) in store.items.enumerated() {
            let frame = rect(index)
            guard frame.intersects(dirtyRect) else { continue }
            let shape = NSBezierPath(roundedRect: frame, xRadius: 25, yRadius: 25)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSColor(white: 0.23, alpha: 1).setFill()
            shape.fill()
            NSColor(white: 0.43, alpha: 1).setFill()
            for row in 0..<16 {
                for column in stride(from: row % 2, to: 25, by: 2) {
                    NSRect(x: CGFloat(column * 8), y: frame.minY + CGFloat(row * 8), width: 8, height: 8).fill()
                }
            }
            let image = NSImage(cgImage: item.thumbnail, size: .zero)
            let scale = min(frame.width / image.size.width, frame.height / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: NSRect(x: frame.midX - w/2, y: frame.midY - h/2, width: w, height: h))
            if store.selection.count > 1 && store.selection.contains(item.id) {
                Self.accent.setStroke()
                shape.lineWidth = 4
                shape.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawCards(_ store: ShelfItems, in dirtyRect: NSRect) {
        for (index, item) in store.items.enumerated() {
            let frame = rect(index)
            guard frame.insetBy(dx: -3, dy: -18).intersects(dirtyRect) else { continue }
            let shape = NSBezierPath(roundedRect: frame, xRadius: 21, yRadius: 21)
            let image = NSImage(cgImage: item.thumbnail, size: .zero)
            let scale = max(frame.width / image.size.width, frame.height / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSColor.windowBackgroundColor.setFill()
            shape.fill()
            image.draw(in: NSRect(x: frame.midX - w / 2, y: frame.maxY - h, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            let selected = !single && store.selection.contains(item.id)
            (selected ? Self.accent : NSColor.white.withAlphaComponent(0.15)).setStroke()
            shape.lineWidth = selected ? 1.5 : 0.5
            shape.stroke()

            let clip = NSRect(x: frame.midX - 4, y: frame.maxY - 8, width: 8, height: 24)
            let pin = NSBezierPath(roundedRect: clip, xRadius: 2, yRadius: 2)
            NSColor.black.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: clip.offsetBy(dx: 0, dy: -1.5), xRadius: 2, yRadius: 2).fill()
            NSGradient(colors: [NSColor(white: 0.56, alpha: 1), .white,
                                NSColor(white: 0.82, alpha: 1), .gray])?.draw(in: pin, angle: 0)
        }
    }

    private func drawThumbnails(_ store: ShelfItems, in dirtyRect: NSRect) {
        for (index, item) in store.items.enumerated() {
            let frame = rect(index)
            guard frame.intersects(dirtyRect) else { continue }
            let path = NSBezierPath(roundedRect: frame, xRadius: 9, yRadius: 9)
            NSColor.black.withAlphaComponent(0.23).setFill()
            path.fill()
            let image = NSImage(cgImage: item.thumbnail, size: .zero)
            let scale = min(frame.width / image.size.width, frame.height / image.size.height)
            let w = scale * image.size.width, h = scale * image.size.height
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            image.draw(in: NSRect(x: frame.midX - w/2, y: frame.midY - h/2, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            if store.selection.contains(item.id) {
                Self.accent.setStroke()
                let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -2, dy: -2), xRadius: 11, yRadius: 11)
                ring.lineWidth = store.focus == item.id ? 2 : 1
                ring.stroke()
                let badge = NSRect(x: frame.maxX - 21, y: frame.maxY - 21, width: 16, height: 16)
                Self.accent.setFill()
                NSBezierPath(ovalIn: badge).fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: badge.minX + 4, y: badge.midY))
                tick.line(to: NSPoint(x: badge.minX + 7, y: badge.midY - 3))
                tick.line(to: NSPoint(x: badge.minX + 12, y: badge.midY + 3))
                tick.lineWidth = 1.6
                tick.lineCapStyle = .round
                NSColor.white.setStroke()
                tick.stroke()
            }
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        if stack, let hoveredIndex, let manager, manager.store.items.indices.contains(hoveredIndex) {
            let id = manager.store.items[hoveredIndex].id
            if !manager.store.selection.contains(id) || [0, 1, 2, 3, 4].contains(sender.tag) {
                manager.select(id, flags: [])
            }
        }
        manager?.perform(Self.actions[sender.tag].0)
    }

    func closePreview() {
        preview?.close()
        preview = nil
    }

    static func previewEdge(hanging: Bool, left: Bool) -> NSRectEdge {
        if hanging { return .minY }
        return left ? .maxX : .minX
    }

    static func previewContentSize(for imageSize: CGSize, in visibleSize: CGSize,
                                   shelfSize: CGSize, hanging: Bool) -> CGSize {
        let availW = hanging ? visibleSize.width - 48 : visibleSize.width - shelfSize.width - 48
        let availH = hanging ? visibleSize.height - shelfSize.height - 48 : visibleSize.height - 48
        let maxW = min(960, max(320, availW))
        let maxH = min(720, max(240, availH))
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: 40, height: 40)
        }
        let scale = min(1, maxW / imageSize.width, maxH / imageSize.height)
        return CGSize(width: max(40, (imageSize.width * scale).rounded()),
                      height: max(40, (imageSize.height * scale).rounded()))
    }

    private func showPreview(_ item: ShelfItems.Item, at index: Int) {
        closePreview()
        let image = NSImage(cgImage: item.fullImage(), size: .zero)
        let visibleSize = window?.screen?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = Self.previewContentSize(for: image.size, in: visibleSize,
                                             shelfSize: bounds.size, hanging: hanging)
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleProportionallyDown
        imageView.frame = NSRect(origin: .zero, size: size)
        let controller = NSViewController()
        controller.view = imageView
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = size
        popover.show(relativeTo: rect(index), of: self,
                     preferredEdge: Self.previewEdge(hanging: hanging, left: left))
        preview = popover
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let manager, let id = item(at: point)?.id else { return nil }
        if !manager.store.selection.contains(id) { manager.select(id, flags: []) }
        return actionMenu()
    }

    @objc private func showMenu() {
        actionMenu().popUp(positioning: nil, at: .zero, in: more)
    }

    private func actionMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, action) in Self.actions.enumerated() {
            let option = menu.addItem(withTitle: action.1, action: #selector(choose(_:)), keyEquivalent: "")
            option.target = self
            option.tag = index
        }
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        manager?.perform(Self.actions[sender.tag].0)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !compact else { return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX : event.scrollingDeltaY
        offset = min(maxOffset, max(0, offset - delta * (stack && !top ? -1 : 1) * (event.hasPreciseScrollingDeltas ? 1 : 24)))
        if stack {
            showTools(false)
            hover(at: convert(event.locationInWindow, from: nil))
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        closePreview()
        let point = convert(event.locationInWindow, from: nil)
        let id = item(at: point)?.id
        let flags = event.modifierFlags.intersection([.command, .shift])
        pressed = (point, id, flags)
        guard let id, !compact, let manager else { return }
        // Apply modifier-clicks on release so a drag from an already selected
        // item preserves the selection even while Command is held.
        if flags.isEmpty && !manager.store.selection.contains(id) {
            manager.select(id, flags: [])
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed else { return }
        if compact { manager?.expand() }
        else if let id = pressed.id, let manager,
                let index = manager.store.items.firstIndex(where: { $0.id == id }) {
            manager.select(id, flags: pressed.flags)
            guard pressed.flags.isEmpty else { return }
            if event.clickCount == 2 { manager.perform("edit") }
            else { showPreview(manager.store.items[index], at: index) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, let id = pressed.id, let manager, drag == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - pressed.point.x, point.y - pressed.point.y) >= 4 else { return }
        self.pressed = nil
        if !manager.store.selection.contains(id) { manager.select(id, flags: pressed.flags) }
        let selected = manager.store.selected
        guard !selected.isEmpty else { return }
        do {
            let files = try ShelfFiles(images: selected.map { $0.fullImage() })
            let items = zip(files.writers, selected).map { url, item in
                let writer = NSDraggingItem(pasteboardWriter: url)
                let image = NSImage(cgImage: item.thumbnail, size: .zero)
                let factor = min(96 / image.size.width, 72 / image.size.height)
                let size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
                writer.setDraggingFrame(NSRect(x: point.x - size.width/2, y: point.y - size.height/2,
                                               width: size.width, height: size.height), contents: image)
                return writer
            }
            drag = (files, Set(selected.map(\.id)))
            manager.beginDrag()
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.draggingFormation = .stack
        } catch {
            NSSound.beep()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let drag else { return }
        self.drag = nil
        let accepted = !operation.isEmpty
        drag.files.finish(accepted: accepted)
        manager?.endDrag(ids: drag.ids, accepted: accepted)
    }
}
