import AppKit

@MainActor
final class PinPanel: NSPanel {
    var state: PinState
    let image: CGImage
    fileprivate private(set) var displayedImage: CGImage
    var annotations: AnnotationDocument?
    fileprivate weak var manager: PinManager?
    private var pendingSave: Timer?
    private let canvas = PinCanvas()

    init(state: PinState, image: CGImage, manager: PinManager) {
        self.state = state
        self.image = image
        displayedImage = state.orientation?.render(image) ?? image
        self.manager = manager
        super.init(contentRect: state.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = canvas
        canvas.wantsLayer = true
        canvas.layer?.masksToBounds = true
        canvas.layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        makeFirstResponder(canvas)
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    private static let colors: [(String, NSColor)] = [
        ("白色", .white), ("黑色", .black), ("红色", .systemRed), ("绿色", .systemGreen),
        ("蓝色", .systemBlue), ("黄色", .systemYellow), ("橘色", .systemOrange), ("紫色", .systemPurple)
    ]

    func style(border: Bool, rounded: Bool) {
        let color = Self.colors.first { $0.0 == state.borderColor }?.1 ?? .white
        canvas.layer?.borderColor = color.cgColor
        canvas.layer?.borderWidth = border ? CGFloat(state.borderPixels == 2 ? 2 : 1) / backingScaleFactor : 0
        canvas.layer?.cornerRadius = rounded ? 8 : 0
        invalidateShadow()
    }

    func applyState() {
        if frame != state.frame { setFrame(state.frame, display: true) }
        level = state.floating ? .floating : .normal
        alphaValue = state.opacity
        ignoresMouseEvents = state.passthrough
        if state.passthrough && isKeyWindow { resignKey() }
    }

    func scheduleSave() {
        cancelSave()
        pendingSave = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.manager?.save(self)
            }
        }
    }

    func cancelSave() {
        pendingSave?.invalidate()
        pendingSave = nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.modifierFlags.intersection([.command, .control, .option]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(),
           let action = ["c": "copy", "s": "save", "e": "edit", "w": "close",
                         "0": "reset", "+": "in", "=": "in", "-": "out"][key] {
            run(action)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { run("close") }
    override func performClose(_ sender: Any?) { run("close") }

    fileprivate func run(_ action: String) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        switch action {
        case "copy", "save", "edit", "qr":
            manager?.onAction?(action, displayedImage, displayedImage === image ? annotations : nil)
            return
        case "close": manager?.dismiss(self); return
        case "all": manager?.dismissAll(); return
        case "hide": manager?.toggle(); return
        case "hideOne": manager?.hide(self); return
        case "snap": state.snap = !(state.snap ?? false)
        case "lock": state.locked.toggle()
        case "pass": state.passthrough.toggle()
        case "float": state.floating.toggle()
        case "shadow": state.shadow = !hasShadow
        case "none": state.border = false
        case "1px", "2px":
            state.border = true
            state.borderPixels = action == "2px" ? 2 : 1
        case "rounded": state.rounded = (canvas.layer?.cornerRadius ?? 0) == 0
        case "thumbnail", "original":
            state.toggleSize(thumbnail: action == "thumbnail")
        case "left", "right", "horizontal", "vertical":
            guard !state.locked else { return }
            var orientation = state.orientation ?? PinOrientation()
            if action == "left" || action == "right" {
                orientation.rotate(clockwise: action == "right")
            } else {
                orientation.flip(vertical: action == "vertical")
            }
            guard let result = orientation.render(image) else { NSSound.beep(); return }
            displayedImage = result
            state.orient(orientation)
            canvas.needsDisplay = true
        case "defaults":
            state.shadow = nil
            state.border = nil
            state.borderPixels = nil
            state.borderColor = nil
            state.rounded = nil
        case "in", "out", "reset":
            guard !state.locked else { return }
            let value = action == "reset" ? 1 : state.scale * (action == "in" ? 1.2 : 1 / 1.2)
            state.zoom(to: value, around: center)
        case let color where Self.colors.contains(where: { $0.0 == color }):
            state.border = true
            state.borderColor = color
        case let size where size.hasPrefix("size:"):
            guard !state.locked, let percent = Int(size.dropFirst(5)) else { return }
            state.zoom(to: CGFloat(percent) / 100, around: center)
        default:
            guard let percent = Int(action), (10...100).contains(percent) else { return }
            state.opacity = CGFloat(percent) / 100
        }
        manager?.style(self)
        manager?.changed(self)
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let action = item.representedObject as? String { run(action) }
    }

    fileprivate func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ action: String, _ key: String = "", checked: Bool = false,
                  enabled: Bool = true, in parent: NSMenu? = nil) {
            let entry = (parent ?? menu).addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: key)
            entry.target = self
            entry.representedObject = action
            if action == "thumbnail" || action == "original" { entry.keyEquivalentModifierMask = [] }
            entry.state = checked ? .on : .off
            entry.isEnabled = enabled
        }
        func submenu(_ title: String) -> NSMenu {
            let child = NSMenu()
            child.autoenablesItems = false
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = child
            return child
        }
        item("隐藏当前", "hideOne")
        item("隐藏全部", "hide")
        menu.addItem(.separator())
        item("窗口圆角", "rounded", checked: (canvas.layer?.cornerRadius ?? 0) > 0)
        item("窗口阴影", "shadow", checked: hasShadow)
        let colors = submenu("边框颜色")
        let hasBorder = (canvas.layer?.borderWidth ?? 0) > 0
        item("无", "none", checked: !hasBorder, in: colors)
        for (title, color) in Self.colors {
            item(title, title, checked: hasBorder && (state.borderColor ?? "白色") == title, in: colors)
            colors.items.last?.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }
        let widths = submenu("边框宽度")
        for px in [1, 2] {
            item("\(px)px", "\(px)px", checked: (state.borderPixels ?? 1) == px, in: widths)
        }
        item("自动吸附", "snap", checked: state.snap == true)
        menu.addItem(.separator())
        item("识别二维码", "qr")
        item("识别文字 (OCR)", "ocr")
        item("标注", "edit", "e")
        item("拷贝", "copy", "c")
        item("保存", "save", "s")
        menu.addItem(.separator())
        item("切换缩略图", "thumbnail", "s", checked: state.isThumbnail, enabled: !state.locked)
        item("切换原始大小", "original", "z", checked: state.scale == 1, enabled: !state.locked)
        let opacity = submenu("不透明度")
        let sizes = submenu("尺寸")
        for percent in [20, 50, 80, 100] {
            item("\(percent)%", String(percent), checked: Int((state.opacity * 100).rounded()) == percent, in: opacity)
            item("\(percent)%", "size:\(percent)", checked: Int((state.scale * 100).rounded()) == percent,
                 enabled: !state.locked, in: sizes)
        }
        let transform = submenu("旋转与翻转")
        item("向右旋转", "right", enabled: !state.locked, in: transform)
        item("向左旋转", "left", enabled: !state.locked, in: transform)
        item("水平翻转", "horizontal", enabled: !state.locked, in: transform)
        item("垂直翻转", "vertical", enabled: !state.locked, in: transform)
        menu.addItem(.separator())
        item("置顶", "float", checked: state.floating)
        item("跟随贴图外观设置", "defaults")
        item("锁定位置和大小", "lock", checked: state.locked)
        item("鼠标穿透（按住 ⌥ 点击恢复）", "pass", checked: state.passthrough)
        menu.addItem(.separator())
        item("关闭贴图", "close", "w")
        item("关闭全部贴图", "all")
        return menu
    }
}

private final class PinCanvas: NSView {
    private var pin: PinPanel? { window as? PinPanel }
    private var dragOffset: CGPoint?
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contentsGravity = .resize
        layer?.contents = pin?.displayedImage
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { pin?.contextMenu() }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased(), key == "s" || key == "z" else {
            super.keyDown(with: event)
            return
        }
        if !event.isARepeat { pin?.run(key == "s" ? "thumbnail" : "original") }
    }

    override func mouseDown(with event: NSEvent) {
        dragOffset = nil
        guard let pin else { return }
        if pin.state.passthrough {
            pin.run("pass")
            return
        }
        if event.modifierFlags.contains(.control) {
            NSMenu.popUpContextMenu(pin.contextMenu(), with: event, for: self)
            return
        }
        pin.makeKeyAndOrderFront(nil)
        if event.clickCount == 2 && pin.manager?.doubleClose == true {
            pin.run("close")
        } else if !pin.state.locked {
            dragOffset = event.locationInWindow
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pin, let offset = dragOffset, !pin.state.locked else { return }
        let point = pin.convertPoint(toScreen: event.locationInWindow)
        pin.state.origin = CGPoint(x: point.x - offset.x, y: point.y - offset.y)
        pin.manager?.snap(pin)
        pin.setFrameOrigin(pin.state.origin)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pin, dragOffset != nil else { return }
        dragOffset = nil
        pin.manager?.changed(pin)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let pin, event.momentumPhase.isEmpty else { return }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        let amount = min(0.5, max(-0.5, delta * (event.hasPreciseScrollingDeltas ? 0.005 : 0.08)))
        pin.state.scroll(amount: amount, command: event.modifierFlags.contains(.command),
                         swapped: pin.manager?.reverse == true,
                         anchor: pin.convertPoint(toScreen: event.locationInWindow))
        pin.manager?.changed(pin)
    }

    override func magnify(with event: NSEvent) {
        guard let pin, !pin.state.locked else { return }
        pin.state.zoom(to: pin.state.scale * (1 + event.magnification),
                       around: pin.convertPoint(toScreen: event.locationInWindow))
        pin.manager?.changed(pin)
    }
}
