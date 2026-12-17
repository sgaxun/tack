import AppKit

@MainActor
private final class ToolHint: NSView {
    private let name = NSTextField(labelWithString: "")
    private let key = NSTextField(labelWithString: "")
    private weak var owner: NSButton?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5
        for label in [name, key] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.alignment = .center
            addSubview(label)
        }
        key.wantsLayer = true
        key.layer?.cornerRadius = 4
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            key.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
        }
    }

    func hide(for button: NSButton? = nil) {
        guard button == nil || owner === button else { return }
        owner = nil
        removeFromSuperview()
    }

    func show(_ button: NSButton, title: String, shortcut: String?) {
        guard let bar = button.superview, let host = bar.superview, !button.isHiddenOrHasHiddenAncestor else { return }
        owner = button
        name.stringValue = title
        name.sizeToFit()
        name.setFrameOrigin(NSPoint(x: 10, y: floor((30 - name.frame.height) / 2)))
        key.isHidden = shortcut == nil
        key.stringValue = shortcut ?? ""
        key.frame = NSRect(x: name.frame.maxX + 6, y: 5, width: max(20, key.fittingSize.width + 8), height: 20)
        let width = ceil((key.isHidden ? name.frame.maxX : key.frame.maxX) + 10)
        let safe = host.window.flatMap { w in
            w.screen.map { host.convert(w.convertFromScreen($0.visibleFrame), from: nil) }
        }?.intersection(host.bounds) ?? host.bounds
        let x = button.convert(button.bounds, to: host).midX - width / 2
        let above = bar.frame.maxY + 3
        let y = above + 30 <= safe.maxY ? above : bar.frame.minY - 33
        frame = NSRect(x: max(safe.minX, min(floor(x), safe.maxX - width)),
                       y: max(safe.minY, y), width: width, height: 30)
        if superview !== host { host.addSubview(self, positioned: .above, relativeTo: bar) }
        updateColors()
    }
}

@MainActor
private final class AnnotationButton: NSButton {
    var hint: ToolHint?
    var toolName = ""
    var shortcut: String?
    var menuTitle: String { toolName + (shortcut.map { "  " + $0 } ?? "") }
    private var tracking: NSTrackingArea?
    private var hovering = false
    var active = false { didSet { updateFill() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        hovering = window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        updateFill()
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateFill()
        hint?.show(self, title: toolName, shortcut: shortcut)
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateFill()
        hint?.hide(for: self)
    }
    override func mouseDown(with event: NSEvent) {
        hint?.hide(for: self)
        super.mouseDown(with: event)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateFill() }

    private func updateFill() {
        layer?.backgroundColor = active ? NSColor.systemGreen.withAlphaComponent(0.28).cgColor :
            hovering ? NSColor.labelColor.withAlphaComponent(0.15).cgColor : nil
    }
}

private final class RadiusSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        NSColor.labelColor.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.midY - 2.5,
                                         width: rect.width, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
    }

    override func drawKnob(_ rect: NSRect) {
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.midX - 8, y: rect.midY - 8, width: 16, height: 16)).fill()
    }
}

@MainActor
final class AnnotationToolbar: NSView {
    private let hint = ToolHint()

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        hint.hide()
        super.viewWillMove(toSuperview: newSuperview)
    }
    private weak var canvas: AnnotationCanvas?
    private var editingImage = false
    private var tools: [AnnotationButton] = []
    private var actions: [AnnotationButton] = []
    private let swatch = AnnotationButton()
    private let fillStyle = NSSegmentedControl()
    private let dashStyle = NSSegmentedControl()
    private let corner = NSSlider()
    private let arrowStyle = NSSegmentedControl()
    private let border = NSButton(checkboxWithTitle: "边框", target: nil, action: nil)
    private let route = NSSegmentedControl()
    private let numbering = NSSegmentedControl()
    private let badge = NSSegmentedControl()
    private let notes = AnnotationButton()
    private let start = NSStepper()
    private let startValue = NSTextField(labelWithString: "")
    private let opacity = NSSlider()
    private let percent = NSTextField(labelWithString: "")
    private let main = NSVisualEffectView()
    private let secondary = NSVisualEffectView()
    private let dimensions = NSVisualEffectView()
    private let shadowGroup = NSVisualEffectView()
    private let corners = NSVisualEffectView()
    private let cornerIcon = NSImageView()
    private let separator = NSBox()
    private let radius = NSSlider()
    private let thickness = NSSlider()
    private let sizeButton = AnnotationButton()
    private let shadowButton = AnnotationButton()
    private let value = NSTextField(labelWithString: "")
    private let grip = ToolbarGrip()
    private var anchor: CGPoint?
    private var windowSelection = false
    private var firstVisible = 0
    private var wheelDelta: CGFloat = 0
    private let cell: CGFloat = 36
    init(canvas: AnnotationCanvas) {
        self.canvas = canvas
        super.init(frame: .zero)
        for background in [main, secondary, dimensions, shadowGroup, corners] {
            background.material = .hudWindow
            background.blendingMode = .withinWindow
            background.state = .active
            background.wantsLayer = true
            background.layer?.cornerRadius = background === main || background === secondary ? 9 : 6
            background.layer?.cornerCurve = .continuous
            background.layer?.masksToBounds = true
            background.layer?.borderWidth = 0.5
            background.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
            addSubview(background)
        }
        separator.boxType = .separator
        addSubview(separator)
        for tool in AnnotationTool.allCases {
            let button = makeButton(tool.button.0, tool.button.1, shortcut: tool.shortcut?.uppercased())
            button.tag = tools.count
            button.action = #selector(choose(_:))
            tools.append(button)
        }
        for (key, title, symbol, shortcut) in [
            ("scroll", "滚动截图", "arrow.down.square", nil), ("qr", "识别二维码", "qrcode", nil),
            ("ocr", "识别文字", "text.viewfinder", nil),
            ("more", "更多", "ellipsis", nil), ("pin", "钉至桌面", "pin", "P"),
            ("cancel", "取消", "xmark", "Esc"), ("finish", "完成", "checkmark", "↩")
        ] {
            let button = makeButton(title, symbol, shortcut: shortcut)
            if key == "scroll" { button.image = ScrollPreview.axisIcon(horizontal: false) }
            button.identifier = NSUserInterfaceItemIdentifier(key)
            button.action = #selector(performButton(_:))
            if key == "cancel" { button.contentTintColor = .systemRed }
            if key == "scroll" || key == "qr" || key == "ocr" { tools.append(button) }
            else { actions.append(button) }
        }
        grip.setAccessibilityLabel("拖动工具条")
        grip.toolTip = "拖动工具条"
        addSubview(grip)

        prepare(sizeButton, "截图尺寸", "rectangle.on.rectangle", in: dimensions)
        prepare(shadowButton, "切换窗口阴影", "square.on.square", in: shadowGroup)
        cornerIcon.image = NSImage(systemSymbolName: "rectangle.dashed", accessibilityDescription: "圆角")
        cornerIcon.contentTintColor = .labelColor
        corners.addSubview(cornerIcon)
        sizeButton.action = #selector(sizeMenu)
        shadowButton.action = #selector(toggleShadow)
        for button in [sizeButton, shadowButton] {
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.imagePosition = .imageLeading
        }
        radius.cell = RadiusSliderCell()
        for slider in [radius, thickness] {
            slider.controlSize = .small
            slider.minValue = slider === radius ? 0 : 1
            slider.maxValue = slider === radius ? 100 : 12
            slider.isContinuous = slider === radius
            slider.target = self
            slider.action = #selector(slide(_:))
            slider.toolTip = slider === radius ? "圆角" : "粗细和字号"
            slider.setAccessibilityLabel(slider.toolTip)
            (slider === radius ? corners : secondary).addSubview(slider)
        }
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        value.alignment = .center
        secondary.addSubview(value)
        prepare(swatch, "颜色", "circle.fill", in: secondary)
        swatch.action = #selector(pickColor(_:))
        configureSegments(fillStyle, ["描边", "半透明填充", "实心填充"], ["rectangle", "rectangle.lefthalf.filled", "rectangle.fill"])
        configureSegments(dashStyle, ["实线", "虚线"], ["minus", "ellipsis"])
        corner.controlSize = .small
        corner.minValue = 0
        corner.maxValue = 32
        corner.isContinuous = false
        corner.target = self
        corner.action = #selector(changeOptions(_:))
        corner.toolTip = "矩形圆角"
        corner.setAccessibilityLabel(corner.toolTip)
        secondary.addSubview(corner)
        prepare(notes, "备注", "note.text", in: secondary)
        notes.action = #selector(changeOptions(_:))
        configureSegments(arrowStyle, ["渐细箭头", "细箭头", "粗箭头"], ["location.north.fill", "arrow.up.right", "arrowshape.up.fill"])
        border.target = self
        border.action = #selector(changeOptions(_:))
        border.controlSize = .small
        secondary.addSubview(border)
        configureSegments(route, ["直线", "曲线", "折线"], ["line.diagonal", "point.topleft.down.to.point.bottomright.curvepath", "arrow.turn.up.right"])
        configureSegments(numbering, ["数字", "字母"], ["1.circle", "a.circle"])
        configureSegments(badge, ["圆形", "指向"], ["circle.fill", "mappin.circle.fill"])
        start.minValue = 0
        start.maxValue = 999
        start.valueWraps = false
        start.toolTip = "起始数字"
        opacity.minValue = 0
        opacity.maxValue = 100
        opacity.toolTip = "不透明度"
        for control in [start, opacity] as [NSControl] {
            control.controlSize = .small
            control.isContinuous = false
            control.target = self
            control.action = #selector(changeOptions(_:))
            control.setAccessibilityLabel(control.toolTip)
            secondary.addSubview(control)
        }
        for label in [percent, startValue] {
            label.font = value.font
            label.alignment = .center
            secondary.addSubview(label)
        }
        setFrameSize(fittingSize)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func configureSegments(_ control: NSSegmentedControl, _ names: [String], _ symbols: [String]) {
        control.segmentCount = names.count
        control.trackingMode = .selectOne
        control.segmentStyle = .texturedRounded
        control.controlSize = .small
        for (index, title) in names.enumerated() {
            if let image = NSImage(systemSymbolName: symbols[index], accessibilityDescription: title) {
                control.setImage(image, forSegment: index)
            } else {
                control.setLabel(title, forSegment: index)
            }
            control.setToolTip(title, forSegment: index)
        }
        control.target = self
        control.action = #selector(changeOptions(_:))
        secondary.addSubview(control)
    }

    private func makeButton(_ title: String, _ symbol: String, shortcut: String?) -> AnnotationButton {
        let button = AnnotationButton()
        button.toolName = title
        button.shortcut = shortcut
        button.hint = hint
        prepare(button, button.menuTitle, symbol, in: self)
        return button
    }

    private func prepare(_ button: AnnotationButton, _ title: String, _ symbol: String, in parent: NSView) {
        button.target = self
        button.title = ""
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: parent === self ? 14 : 11, weight: .bold))
        button.contentTintColor = .labelColor
        button.imagePosition = .imageOnly
        if button.hint == nil { button.toolTip = title }
        button.setAccessibilityLabel(title)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 5
        button.focusRingType = .none
        parent.addSubview(button)
    }

    func setEditingImage(_ value: Bool) {
        guard editingImage != value else { return }
        editingImage = value
        firstVisible = 0
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func configureSelection(size: CGSize, window: Bool, shadow: Bool, radius: CGFloat) {
        windowSelection = window
        sizeButton.title = "  \(Int(size.width.rounded())) × \(Int(size.height.rounded()))  ›"
        shadowButton.title = shadow && window ? "  阴影  ›" : "  无阴影  ›"
        self.radius.maxValue = max(1, min(size.width, size.height) / 2)
        self.radius.doubleValue = radius
        refresh()
    }

    private var available: [AnnotationButton] {
        tools.filter { !editingImage || $0.identifier?.rawValue != "scroll" }
    }

    override var fittingSize: NSSize { NSSize(width: CGFloat(available.count + actions.count) * cell + 24, height: 82) }
    override var intrinsicContentSize: NSSize { fittingSize }

    override func layout() {
        super.layout()
        main.frame = CGRect(x: 0, y: 44, width: bounds.width, height: 38)
        let visible = available
        let count = max(0, min(visible.count, Int((bounds.width - 24) / cell) - actions.count))
        firstVisible = min(firstVisible, visible.count - count)
        for button in tools { button.isHidden = true }
        for (index, button) in visible.dropFirst(firstVisible).prefix(count).enumerated() {
            button.isHidden = false
            button.frame = CGRect(x: 6 + CGFloat(index) * cell, y: 49, width: cell - 4, height: 28)
        }
        let step = min(cell, max(0, bounds.width - 24) / CGFloat(actions.count))
        let start = bounds.width - 20 - step * CGFloat(actions.count)
        separator.isHidden = count == 0
        separator.frame = CGRect(x: start, y: 50, width: 1, height: 26)
        for (i, button) in actions.enumerated() {
            button.frame = CGRect(x: start + CGFloat(i) * step, y: 49, width: step, height: 28)
        }
        grip.frame = CGRect(x: bounds.width - 19, y: 53, width: 15, height: 20)
        layoutSecondary()
    }

    private func layoutSelection(visible: Bool) {
        var x: CGFloat = 0
        func group(_ background: NSView, _ control: NSView, width: CGFloat, enabled: Bool = true) {
            let hidden = !visible || !enabled || x + width > bounds.width
            background.isHidden = hidden
            control.isHidden = hidden
            guard !hidden else { return }
            background.frame = CGRect(x: x, y: 14, width: width, height: 26)
            control.frame = background.bounds.insetBy(dx: 3, dy: 1)
            x += width + 4
        }
        group(dimensions, sizeButton, width: max(146, ceil(sizeButton.fittingSize.width) + 12))
        group(shadowGroup, shadowButton, width: max(72, ceil(shadowButton.fittingSize.width) + 12),
              enabled: windowSelection)
        group(corners, radius, width: min(106, max(74, bounds.width - x)))
        if !corners.isHidden {
            cornerIcon.frame = CGRect(x: 5, y: 4, width: 17, height: 18)
            radius.frame = CGRect(x: 24, y: 2, width: corners.bounds.width - 30, height: 22)
        }
    }

    private func layoutSecondary() {
        let tool = canvas?.styleTool
        let styling = tool != nil && tool != .eraser && tool != .mosaic
        var x: CGFloat = 4
        func place(_ control: NSView, _ width: CGFloat, shown: Bool = true) {
            control.isHidden = !shown || x + width + 4 > bounds.width
            if !control.isHidden {
                let height = control is NSTextField ? control.fittingSize.height : 24
                control.frame = CGRect(x: x, y: floor((40 - height) / 2), width: width, height: height)
                x += width + (bounds.width >= 470 ? 8 : 0)
            }
        }
        layoutSelection(visible: !styling)
        secondary.isHidden = !styling
        let compact = bounds.width < 406
        place(swatch, compact ? 26 : 34, shown: styling)
        let shape = tool == .rectangle || tool == .ellipse
        let outline = !shape || canvas?.options.fill == .outline
        place(fillStyle, compact ? 73 : 104, shown: shape)
        place(dashStyle, compact ? 52 : 70, shown: (shape && outline) || tool == .line)
        place(arrowStyle, compact ? 72 : 104, shown: tool == .arrow)
        place(route, compact ? 72 : 104, shown: tool == .arrow && canvas?.options.tapered == false)
        place(border, 54, shown: tool == .arrow)
        place(numbering, compact ? 50 : 64, shown: tool == .number)
        place(badge, compact ? 50 : 64, shown: tool == .number)
        place(notes, 26, shown: tool == .number)
        place(startValue, compact ? 24 : 34, shown: tool == .number)
        place(start, 18, shown: tool == .number)
        place(value, 40, shown: styling && !compact && !shape && tool != .line && tool != .arrow)
        place(thickness, compact ? 50 : 82, shown: styling && outline)
        place(corner, compact ? 50 : 82, shown: tool == .rectangle)
        let adjustingOpacity = tool == .arrow && canvas?.options.opacity != 1
        place(percent, 42, shown: adjustingOpacity && !compact)
        place(opacity, compact ? 50 : 80, shown: adjustingOpacity)
        secondary.frame = CGRect(x: 0, y: 0, width: min(bounds.width, x + 4), height: 40)
    }

    func refresh() {
        guard let canvas else { return }
        for (tool, button) in zip(AnnotationTool.allCases, tools) {
            button.active = canvas.tool == tool
            button.contentTintColor = button.active ? .systemGreen : .labelColor
        }
        swatch.contentTintColor = canvas.color
        let options = canvas.options
        fillStyle.selectedSegment = options.fill.rawValue
        dashStyle.selectedSegment = options.dashed ? 1 : 0
        corner.doubleValue = options.corner
        arrowStyle.selectedSegment = options.tapered ? 0 : options.thick ? 2 : 1
        border.state = options.border ? .on : .off
        route.selectedSegment = options.path
        numbering.selectedSegment = options.letters ? 1 : 0
        badge.selectedSegment = options.pointed ? 1 : 0
        notes.active = options.notes
        notes.contentTintColor = options.notes ? .systemGreen : .labelColor
        notes.setAccessibilityValue(options.notes)
        start.minValue = options.letters ? 1 : 0
        start.integerValue = options.start
        startValue.stringValue = "\(start.integerValue)"
        opacity.doubleValue = options.opacity * 100
        percent.stringValue = "\(opacity.integerValue)%"
        thickness.toolTip = canvas.styleTool == .number ? "大小" : canvas.styleTool == .arrow ? "宽度" : "粗细和字号"
        thickness.setAccessibilityLabel(thickness.toolTip)
        thickness.doubleValue = canvas.width
        switch canvas.styleTool {
        case .text, .number: value.stringValue = "\(Int(12 + 3 * canvas.width)) pt"
        case nil, .mosaic, .eraser: value.stringValue = "◜ \(radius.integerValue)"
        default: value.stringValue = "\(Int(canvas.width)) pt"
        }
        needsLayout = true
    }

    override func scrollWheel(with event: NSEvent) {
        let limit = available.filter(\.isHidden).count
        guard limit > 0 else { return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        wheelDelta -= event.hasPreciseScrollingDeltas ? delta / cell : delta
        let steps = Int(wheelDelta)
        wheelDelta -= CGFloat(steps)
        firstVisible = max(0, min(limit, firstVisible + steps))
        hint.hide()
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        if grip.frame.contains(p) { return self }
        guard [main, secondary, dimensions, shadowGroup, corners].contains(where: {
            !$0.isHidden && $0.frame.contains(p)
        }) else { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(grip.frame, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if grip.frame.contains(p) { anchor = p }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor, let superview else { return }
        let p = superview.convert(event.locationInWindow, from: nil)
        let safe = window.flatMap { w in w.screen.map { superview.convert(w.convertFromScreen($0.visibleFrame), from: nil) } }
            ?? superview.bounds
        setFrameOrigin(CGPoint(x: max(safe.minX, min(safe.maxX - frame.width, p.x - anchor.x)),
                               y: max(safe.minY, min(safe.maxY - frame.height, p.y - anchor.y))))
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

    @objc private func choose(_ sender: NSButton) { canvas?.choose(AnnotationTool.allCases[sender.tag]) }
    @objc private func pickColor(_ sender: NSButton) {
        guard let canvas else { return }
        AnnotationPalette.show(at: sender, color: canvas.color) { [weak canvas] in canvas?.style(color: $0) }
    }

    @objc private func changeOptions(_ sender: NSControl) {
        guard let canvas else { return }
        var options = canvas.options
        if sender === fillStyle { options.fill = MarkOptions.Fill(rawValue: fillStyle.selectedSegment) ?? .outline }
        if sender === dashStyle { options.dashed = dashStyle.selectedSegment == 1 }
        if sender === corner { options.corner = corner.doubleValue.rounded() }
        if sender === arrowStyle {
            options.thick = arrowStyle.selectedSegment == 2
            options.tapered = arrowStyle.selectedSegment == 0
        }
        if sender === border { options.border = border.state == .on }
        if sender === route { options.path = route.selectedSegment }
        if sender === opacity { options.opacity = opacity.doubleValue.rounded() / 100 }
        if sender === numbering {
            options.letters = numbering.selectedSegment == 1
            if options.letters { options.start = max(1, options.start) }
        }
        if sender === badge { options.pointed = badge.selectedSegment == 1 }
        if sender === notes { options.notes.toggle() }
        if sender === start { options.start = start.integerValue }
        canvas.configure(options)
    }
    @objc private func toggleShadow() { canvas?.performAction("shadow") }
    @objc private func slide(_ sender: NSSlider) {
        sender.doubleValue = sender.doubleValue.rounded()
        if sender === radius {
            value.stringValue = "◜ \(sender.integerValue)"
            canvas?.onAction?("radius:\(sender.integerValue)")
        } else { canvas?.style(width: sender.doubleValue) }
    }

    @objc private func sizeMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "复制尺寸", action: #selector(copySize), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: .zero, in: sizeButton)
    }

    @objc private func copySize() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sizeButton.title.trimmingCharacters(in: CharacterSet(charactersIn: " ›")), forType: .string)
    }

    @objc private func performButton(_ sender: NSButton) {
        guard let action = sender.identifier?.rawValue else { return }
        guard action == "more" else { canvas?.performAction(action); return }
        let menu = NSMenu()
        for button in available where button.isHidden {
            let entry = menu.addItem(withTitle: button.menuTitle, action: #selector(pickTool(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = tools.firstIndex(of: button)!
            entry.image = button.image
            entry.state = button.active ? .on : .off
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for (key, title) in [("select", "选择和移动"), ("undo", "撤销  ⌘Z"), ("redo", "重做  ⇧⌘Z"),
                             ("clear", "清空标注"), ("autoScroll", "自动滚动截图"),
                             ("copyKeep", "拷贝并保留"), ("copy", "拷贝并关闭"),
                             ("save", "保存"), ("saveAs", "保存至…")] {
            if editingImage && key == "autoScroll" { continue }
            if key == "copyKeep" || key == "save" { menu.addItem(.separator()) }
            let shortcut = key == "save" ? "s" : key == "copy" ? "c" : ""
            let entry = menu.addItem(withTitle: title, action: #selector(menuAction(_:)), keyEquivalent: shortcut)
            entry.identifier = NSUserInterfaceItemIdentifier(key)
            entry.target = self
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func pickTool(_ sender: NSMenuItem) { tools[sender.tag].performClick(nil) }
    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let key = sender.identifier?.rawValue else { return }
        if key == "select" { canvas?.choose(nil) }
        else { canvas?.performAction(key) }
    }
}
