import AppKit

enum TextPanelMode: Equatable {
    case ocr
    case translate
}

struct TextPanelResultSection: Identifiable, Equatable {
    let id: String
    let title: String
    var body: String
    var isStreaming: Bool
    var isError: Bool
    var strategy: String = "normal"
    var collapsed: Bool = false
    var idle: Bool = false
}

private enum PanelTheme {
    static let skyBlue = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0) // #38BDF8
    static let primaryFill = NSColor(srgbRed: 0.055, green: 0.647, blue: 0.914, alpha: 1.0) // #0EA5E9
    static let primaryHover = NSColor(srgbRed: 0.02, green: 0.56, blue: 0.83, alpha: 1.0)
}

private final class UnifiedTextPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var isTranslateMode: Bool = false
    var onCancel: (() -> Void)?
    var onCopySelectionOrAll: (() -> Void)?
    var onCopyAll: (() -> Void)?
    var onSubmitTranslate: (() -> Void)?
    var onAdjustFontSize: ((CGFloat) -> Void)?
    var onResetFontSize: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performClose(_ sender: Any?) {
        onCancel?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            if event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
                cancelOperation(nil)
                return
            }
            if isTranslateMode,
               (event.keyCode == 36 || event.keyCode == 76),
               firstResponder is NSTextView,
               (firstResponder as? NSTextView)?.hasMarkedText() != true {
                if flags == .command || (!flags.contains(.shift) && !flags.contains(.control) && !flags.contains(.option)) {
                    onSubmitTranslate?()
                    return
                }
            } else if flags == .command, (event.keyCode == 36 || event.keyCode == 76) {
                onSubmitTranslate?()
                return
            }
            if flags == .command, key == "w" {
                cancelOperation(nil)
                return
            }
            if flags == [.command, .shift], key == "c" {
                onCopyAll?()
                return
            }
            if flags == .command, key == "c" {
                onCopySelectionOrAll?()
                return
            }
            if isTranslateMode, (flags == .command || flags == [.command, .shift]) {
                if key == "=" || key == "+" {
                    onAdjustFontSize?(1)
                    return
                }
                if key == "-" {
                    onAdjustFontSize?(-1)
                    return
                }
                if key == "0" {
                    onResetFontSize?()
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

private final class TranslateInputTextView: NSTextView {
    var onMarkedTextChange: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarkedTextChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        onMarkedTextChange?()
    }
}

private final class PanelSurfaceView: NSVisualEffectView {
    var translateCharcoalMode: Bool = false { didSet { refreshBorder() } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBorder()
    }

    override func layout() {
        super.layout()
        refreshBorder()
    }

    private func refreshBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if translateCharcoalMode {
                state = .inactive
                layer?.backgroundColor = isDark
                    ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 0.98).cgColor
                    : NSColor.windowBackgroundColor.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            } else {
                state = .active
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            }
        }
    }
}

private class HairlineBoxView: NSView {
    var fillColorProvider: () -> NSColor = { .clear }
    var borderColorProvider: () -> NSColor = { NSColor.separatorColor.withAlphaComponent(0.6) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    override func layout() {
        super.layout()
        refreshColors()
    }

    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColorProvider().cgColor
            let border = borderColorProvider()
            if border.alphaComponent <= 0.001 {
                layer?.borderWidth = 0
                layer?.borderColor = nil
            } else {
                layer?.borderWidth = 1
                layer?.borderColor = border.cgColor
            }
        }
    }
}

private final class PanelIconButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { refreshAppearance() } }
    var isActiveState = false { didSet { refreshAppearance() } }
    var useIconOnlyActive = false { didSet { refreshAppearance() } }
    var activeTint: NSColor = PanelTheme.skyBlue { didSet { refreshAppearance() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        focusRingType = .none
        title = ""
        imagePosition = .imageOnly
        layer?.cornerRadius = 6
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isActiveState {
                contentTintColor = activeTint
                if useIconOnlyActive {
                    layer?.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
                } else {
                    layer?.backgroundColor = activeTint.withAlphaComponent(isHovered ? 0.22 : 0.14).cgColor
                }
            } else {
                contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
                layer?.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
            }
        }
    }
}

private final class PanelPillButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { refreshAppearance() } }
    var isActiveToggle = false { didSet { refreshAppearance() } }
    var isBorderlessLinkStyle = false { didSet { refreshAppearance() } }

    var symbolName: String?
    var symbolPointSize: CGFloat = 10.5
    var symbolWeight: NSFont.Weight = .medium
    var trailingSymbol = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        focusRingType = .none
        font = .systemFont(ofSize: 12, weight: .medium)
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 18, height: 26)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func configure(title: String, symbol: String?, trailing: Bool = false, symbolSize: CGFloat = 10.5, weight: NSFont.Weight = .medium) {
        self.symbolName = symbol
        self.trailingSymbol = trailing
        self.symbolPointSize = symbolSize
        self.symbolWeight = weight
        self.title = title
        if let symbol {
            let cfg = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: weight)
            self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(cfg)
            self.imagePosition = trailing ? .imageTrailing : .imageLeading
            self.imageHugsTitle = true
        } else {
            self.image = nil
            self.imagePosition = .noImage
        }
        refreshAppearance()
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let textColor: NSColor
            if isActiveToggle {
                textColor = PanelTheme.skyBlue
                layer?.backgroundColor = PanelTheme.skyBlue.withAlphaComponent(isHovered ? 0.22 : 0.16).cgColor
                layer?.borderWidth = 1
                layer?.borderColor = PanelTheme.skyBlue.withAlphaComponent(0.32).cgColor
            } else if isBorderlessLinkStyle {
                textColor = isHovered ? .labelColor : .secondaryLabelColor
                layer?.backgroundColor = isHovered ? NSColor.labelColor.withAlphaComponent(0.06).cgColor : NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            } else {
                textColor = isHovered ? .labelColor : .secondaryLabelColor
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isHovered ? 0.12 : 0.07).cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            }
            contentTintColor = textColor
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: textColor
                ]
            )
        }
    }
}

private final class PrimarySplitCopyView: NSView {
    let copyButton = NSButton()
    let formatButton = NSButton()
    private let divider = NSView()
    private var copyTrack: NSTrackingArea?
    private var formatTrack: NSTrackingArea?
    private var hoverLeft = false { didSet { refreshColors() } }
    private var hoverRight = false { didSet { refreshColors() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true

        copyButton.title = "拷贝"
        copyButton.isBordered = false
        copyButton.wantsLayer = true
        copyButton.font = .systemFont(ofSize: 12, weight: .semibold)
        copyButton.attributedTitle = NSAttributedString(
            string: "拷贝",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
        )
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        divider.wantsLayer = true
        divider.translatesAutoresizingMaskIntoConstraints = false

        let chevronCfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        formatButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "拷贝格式")?.withSymbolConfiguration(chevronCfg)
        formatButton.imageScaling = .scaleProportionallyDown
        formatButton.contentTintColor = .white
        formatButton.isBordered = false
        formatButton.wantsLayer = true
        formatButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(copyButton)
        addSubview(divider)
        addSubview(formatButton)

        NSLayoutConstraint.activate([
            copyButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            copyButton.topAnchor.constraint(equalTo: topAnchor),
            copyButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            copyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),

            divider.leadingAnchor.constraint(equalTo: copyButton.trailingAnchor),
            divider.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            divider.widthAnchor.constraint(equalToConstant: 1),

            formatButton.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            formatButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            formatButton.topAnchor.constraint(equalTo: topAnchor),
            formatButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            formatButton.widthAnchor.constraint(equalToConstant: 22)
        ])
        refreshColors()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let copyTrack { removeTrackingArea(copyTrack) }
        if let formatTrack { removeTrackingArea(formatTrack) }
        let leftArea = NSTrackingArea(
            rect: copyButton.frame,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: ["side": "left"]
        )
        let rightArea = NSTrackingArea(
            rect: formatButton.frame,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: ["side": "right"]
        )
        addTrackingArea(leftArea)
        addTrackingArea(rightArea)
        copyTrack = leftArea
        formatTrack = rightArea
    }

    override func mouseEntered(with event: NSEvent) {
        if (event.trackingArea?.userInfo?["side"] as? String) == "right" {
            hoverRight = true
        } else {
            hoverLeft = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if (event.trackingArea?.userInfo?["side"] as? String) == "right" {
            hoverRight = false
        } else {
            hoverLeft = false
        }
    }

    private func refreshColors() {
        layer?.backgroundColor = PanelTheme.primaryFill.cgColor
        copyButton.layer?.backgroundColor = (hoverLeft ? PanelTheme.primaryHover : PanelTheme.primaryFill).cgColor
        formatButton.layer?.backgroundColor = (hoverRight ? PanelTheme.primaryHover : PanelTheme.primaryFill).cgColor
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
    }
}

private final class ClickableImageView: NSImageView {
    var onCopyImage: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            onCopyImage?()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "拷贝原图", action: #selector(copyImageMenuAction), keyEquivalent: "")
        item.target = self
        return menu
    }

    @objc private func copyImageMenuAction() {
        onCopyImage?()
    }
}

private final class DropdownItemButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { refreshAppearance() } }
    private let onSelect: () -> Void
    private let checkView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(title: String, checked: Bool, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(frame: .zero)
        wantsLayer = true
        isBordered = false
        self.title = ""
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true

        checkView.translatesAutoresizingMaskIntoConstraints = false
        if checked {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
            checkView.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已选中")?.withSymbolConfiguration(cfg)
        }
        checkView.contentTintColor = .labelColor

        label.stringValue = title
        label.font = .systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(checkView)
        addSubview(label)
        NSLayoutConstraint.activate([
            checkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            checkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.widthAnchor.constraint(equalToConstant: 14),
            checkView.heightAnchor.constraint(equalToConstant: 14),

            label.leadingAnchor.constraint(equalTo: checkView.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        target = self
        action = #selector(clicked)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func clicked() {
        onSelect()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isHovered {
                layer?.backgroundColor = PanelTheme.primaryFill.cgColor
                label.textColor = .white
                checkView.contentTintColor = .white
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                label.textColor = .labelColor
                checkView.contentTintColor = .labelColor
            }
        }
    }
}

@MainActor
private final class PanelDropdownMenu {
    enum Entry {
        case item(title: String, checked: Bool = false, action: () -> Void)
        case header(String)
        case separator
    }

    private let panel: NSPanel
    private let surface = PanelSurfaceView()
    private let stack = NSStackView()
    private weak var currentAnchor: NSView?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        surface.material = .menu
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.masksToBounds = true
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -6)
        ])
    }

    deinit {
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
    }

    var isVisible: Bool { panel.isVisible }

    func containsWindow(_ win: NSWindow?) -> Bool {
        guard let win else { return false }
        return win === panel
    }

    func toggle(entries: [Entry], anchor: NSView) {
        if panel.isVisible, currentAnchor === anchor {
            dismiss()
            return
        }
        show(entries: entries, anchor: anchor)
    }

    func show(entries: [Entry], anchor: NSView) {
        dismiss()
        currentAnchor = anchor

        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        var maxTextWidth: CGFloat = 140
        let font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        for entry in entries {
            switch entry {
            case .item(let title, let checked, let action):
                let w = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 42
                maxTextWidth = max(maxTextWidth, w)
                let btn = DropdownItemButton(title: title, checked: checked) { [weak self] in
                    self?.dismiss()
                    action()
                }
                stack.addArrangedSubview(btn)
                btn.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            case .header(let title):
                let lbl = NSTextField(labelWithString: title)
                lbl.font = .systemFont(ofSize: 11, weight: .semibold)
                lbl.textColor = .secondaryLabelColor
                lbl.translatesAutoresizingMaskIntoConstraints = false
                let wrap = NSView()
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(lbl)
                NSLayoutConstraint.activate([
                    lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 24),
                    lbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
                    lbl.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 4),
                    lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -2)
                ])
                stack.addArrangedSubview(wrap)
                wrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            case .separator:
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                let wrap = NSView()
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 6),
                    sep.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -6),
                    sep.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 3),
                    sep.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -3)
                ])
                stack.addArrangedSubview(wrap)
                wrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }

        let contentWidth = min(280, max(170, maxTextWidth + 12))
        stack.layoutSubtreeIfNeeded()
        let fitting = stack.fittingSize
        let size = NSSize(width: contentWidth, height: fitting.height + 12)
        panel.setContentSize(size)

        if let anchorWin = anchor.window {
            let anchorInWin = anchor.convert(anchor.bounds, to: nil)
            let anchorScreen = anchorWin.convertToScreen(anchorInWin)
            let screen = anchorWin.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorScreen) }) ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            var x = anchorScreen.minX
            if x + size.width > visible.maxX - 8 {
                x = anchorScreen.maxX - size.width
            }
            x = min(max(x, visible.minX + 8), max(visible.minX + 8, visible.maxX - size.width - 8))

            var topY = anchorScreen.minY - 4
            if topY - size.height < visible.minY + 8 {
                topY = min(visible.maxY - 8, anchorScreen.maxY + 4 + size.height)
            }
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: topY))
        }

        panel.orderFrontRegardless()
        installMonitors()
    }

    func dismiss() {
        removeMonitors()
        currentAnchor = nil
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func installMonitors() {
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.window === self.panel {
                return event
            }
            if let anchor = self.currentAnchor, let anchorWin = anchor.window, event.window === anchorWin {
                let pt = anchor.convert(event.locationInWindow, from: nil)
                if anchor.bounds.contains(pt) {
                    return event
                }
            }
            self.dismiss()
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismiss()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let m = localMouseMonitor {
            NSEvent.removeMonitor(m)
            localMouseMonitor = nil
        }
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }
}

private enum ServiceBadgeStyle {
    static func resolve(for id: String) -> (symbol: String, color: NSColor) {
        let lower = id.lowercased()
        if lower.contains("apple") {
            return ("globe", .systemBlue)
        } else if lower.contains("chatgpt") || lower.contains("openai") {
            return ("sparkles", NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1.0))
        } else if lower.contains("deepseek") {
            return ("waveform", .systemIndigo)
        } else if lower.contains("deepl") {
            return ("arrow.left.arrow.right", NSColor(srgbRed: 0.06, green: 0.24, blue: 0.42, alpha: 1.0))
        } else {
            return ("text.bubble", NSColor.secondaryLabelColor.withAlphaComponent(0.6))
        }
    }
}

private final class HeaderHoverView: NSView {
    private var tracking: NSTrackingArea?
    var onHoverChanged: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

@MainActor
private final class AccentActionButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        imagePosition = .imageLeading
        imageHugsTitle = true
        contentTintColor = .white
        setButtonType(.momentaryPushIn)
        updateLayerColors()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 22, height: 28)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    func updateLayerColors() {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }
}

private final class SectionCardView: HairlineBoxView {
    private let headerView = HeaderHoverView()
    private let badgeView = NSView()
    private let badgeIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let streamingLabel = NSTextField(labelWithString: "…")
    private let headerRightStack = NSStackView()
    private let strategyButton = PanelIconButton()
    private let retryButton = PanelIconButton()
    private let chevronView = NSImageView()
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let downloadButton = AccentActionButton()
    private let footerStack = NSStackView()
    private let speakButton = PanelIconButton()
    private let copyButton = PanelIconButton()
    private let camelButton = PanelIconButton()
    private let snakeButton = PanelIconButton()

    private var footerBottomConstraint: NSLayoutConstraint?
    private var downloadBottomConstraint: NSLayoutConstraint?
    private var bodyBottomConstraint: NSLayoutConstraint?
    private var headerBottomConstraint: NSLayoutConstraint?

    private let sectionID: String
    private var currentBody: String = ""
    private var currentTitle: String = ""
    private var currentFontSize: CGFloat = 0
    private var currentStrategy: String = "normal"
    private var currentIdle: Bool = false
    private var currentIsError: Bool = false
    private var currentIsStreaming: Bool = false
    private var shouldShowDownloadButton: Bool = false
    private(set) var isCollapsed: Bool = true
    private var userToggledCollapse: Bool = false

    var isDownloadButtonVisible: Bool { !downloadButton.isHidden }

    var onSpeak: ((String) -> Void)?
    var onCopy: ((String) -> Void)?
    var onTriggerService: ((String) -> Void)?
    var onDownloadLanguagePack: ((String) -> Void)?
    var onSetStrategy: ((String, String) -> Void)?
    var onSetCollapsed: ((String, Bool) -> Void)?
    var onToggleCollapse: (() -> Void)?

    init(
        section: TextPanelResultSection,
        fontSize: CGFloat,
        onSpeak: @escaping (String) -> Void,
        onCopy: @escaping (String) -> Void,
        onTriggerService: @escaping (String) -> Void,
        onDownloadLanguagePack: @escaping (String) -> Void,
        onSetStrategy: @escaping (String, String) -> Void,
        onSetCollapsed: @escaping (String, Bool) -> Void,
        onToggleCollapse: @escaping () -> Void
    ) {
        self.sectionID = section.id
        self.onSpeak = onSpeak
        self.onCopy = onCopy
        self.onTriggerService = onTriggerService
        self.onDownloadLanguagePack = onDownloadLanguagePack
        self.onSetStrategy = onSetStrategy
        self.onSetCollapsed = onSetCollapsed
        self.onToggleCollapse = onToggleCollapse
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        translatesAutoresizingMaskIntoConstraints = false

        headerView.translatesAutoresizingMaskIntoConstraints = false
        let click = NSClickGestureRecognizer(target: self, action: #selector(headerClicked))
        headerView.addGestureRecognizer(click)
        headerView.onHoverChanged = { [weak self] hovered in
            self?.strategyButton.alphaValue = hovered ? 1 : 0
        }

        badgeView.wantsLayer = true
        badgeView.layer?.cornerRadius = 5
        badgeView.translatesAutoresizingMaskIntoConstraints = false

        badgeIcon.translatesAutoresizingMaskIntoConstraints = false
        badgeIcon.contentTintColor = .white
        badgeView.addSubview(badgeIcon)

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        streamingLabel.font = .systemFont(ofSize: 12, weight: .medium)
        streamingLabel.textColor = .secondaryLabelColor
        streamingLabel.translatesAutoresizingMaskIntoConstraints = false

        configureActionButton(strategyButton, symbol: "slider.horizontal.3", title: "服务策略", action: #selector(strategyClicked(_:)))
        strategyButton.alphaValue = 0
        configureActionButton(retryButton, symbol: "arrow.clockwise", title: "重试", action: #selector(retryClicked))
        retryButton.isHidden = true

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.contentTintColor = .tertiaryLabelColor

        headerRightStack.orientation = .horizontal
        headerRightStack.spacing = 4
        headerRightStack.alignment = .centerY
        headerRightStack.translatesAutoresizingMaskIntoConstraints = false
        headerRightStack.addArrangedSubview(strategyButton)
        headerRightStack.addArrangedSubview(retryButton)
        headerRightStack.addArrangedSubview(chevronView)

        headerView.addSubview(badgeView)
        headerView.addSubview(titleLabel)
        headerView.addSubview(streamingLabel)
        headerView.addSubview(headerRightStack)

        bodyLabel.font = .systemFont(ofSize: fontSize)
        bodyLabel.isSelectable = true
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false

        let downloadCfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        downloadButton.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "下载离线语言包")?.withSymbolConfiguration(downloadCfg)
        downloadButton.attributedTitle = NSAttributedString(
            string: "下载离线语言包",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white
            ]
        )
        downloadButton.setAccessibilityLabel("下载离线语言包")
        downloadButton.target = self
        downloadButton.action = #selector(downloadLanguagePackClicked)
        downloadButton.translatesAutoresizingMaskIntoConstraints = false
        downloadButton.isHidden = true

        configureActionButton(speakButton, symbol: "speaker.wave.2", title: "朗读译文", action: #selector(speakClicked))
        configureActionButton(copyButton, symbol: "doc.on.doc", title: "复制译文", action: #selector(copyClicked))
        configureBadgedCopyButton(camelButton, letter: "C", title: "复制为 camelCase", action: #selector(camelClicked))
        configureBadgedCopyButton(snakeButton, letter: "S", title: "复制为 snake_case", action: #selector(snakeClicked))

        footerStack.orientation = .horizontal
        footerStack.spacing = 4
        footerStack.alignment = .centerY
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [speakButton, copyButton, camelButton, snakeButton] {
            footerStack.addArrangedSubview(view)
        }

        addSubview(headerView)
        addSubview(bodyLabel)
        addSubview(downloadButton)
        addSubview(footerStack)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 36),

            badgeView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
            badgeView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 20),
            badgeView.heightAnchor.constraint(equalToConstant: 20),

            badgeIcon.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            badgeIcon.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),
            badgeIcon.widthAnchor.constraint(equalToConstant: 12),
            badgeIcon.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            streamingLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            streamingLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            streamingLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerRightStack.leadingAnchor, constant: -6),

            chevronView.widthAnchor.constraint(equalToConstant: 12),
            chevronView.heightAnchor.constraint(equalToConstant: 12),

            headerRightStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            headerRightStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            bodyLabel.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 2),
            bodyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bodyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            downloadButton.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 8),
            downloadButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            downloadButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            downloadButton.heightAnchor.constraint(equalToConstant: 28),

            footerStack.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 6),
            footerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            footerStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            footerStack.heightAnchor.constraint(equalToConstant: 22)
        ])

        headerBottomConstraint = headerView.bottomAnchor.constraint(equalTo: bottomAnchor)
        footerBottomConstraint = footerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        downloadBottomConstraint = downloadButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)
        bodyBottomConstraint = bodyLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)

        configureBadge(for: section.id)
        update(section, fontSize: fontSize)
    }

    required init?(coder: NSCoder) { nil }

    private func configureActionButton(_ button: PanelIconButton, symbol: String, title: String, action: Selector) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(cfg)
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private func configureBadgedCopyButton(_ button: PanelIconButton, letter: String, title: String, action: Selector) {
        button.imagePosition = .imageOnly
        button.image = Self.makeCopyBadgedIcon(letter: letter)
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    private static func makeCopyBadgedIcon(letter: String) -> NSImage {
        let size = NSSize(width: 15, height: 15)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()

            // Back offset sheet (top-left L-shape matching doc.on.doc)
            let back = NSBezierPath()
            back.lineWidth = 1.25
            back.lineCapStyle = .round
            back.lineJoinStyle = .round
            back.move(to: NSPoint(x: 2.3, y: 4.5))
            back.line(to: NSPoint(x: 2.3, y: 11.7))
            back.curve(
                to: NSPoint(x: 3.9, y: 13.3),
                controlPoint1: NSPoint(x: 2.3, y: 12.6),
                controlPoint2: NSPoint(x: 3.0, y: 13.3)
            )
            back.line(to: NSPoint(x: 9.8, y: 13.3))
            back.stroke()

            // Front rounded sheet
            let frontRect = NSRect(x: 4.6, y: 1.7, width: 8.2, height: 9.6)
            let front = NSBezierPath(roundedRect: frontRect, xRadius: 1.7, yRadius: 1.7)
            front.lineWidth = 1.25
            front.lineCapStyle = .round
            front.lineJoinStyle = .round
            front.stroke()

            // Centered letter inside front sheet
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 7.0, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
            let str = letter as NSString
            let textSize = str.size(withAttributes: attrs)
            let textOrigin = NSPoint(
                x: frontRect.midX - textSize.width / 2,
                y: frontRect.midY - textSize.height / 2 + 0.2
            )
            str.draw(at: textOrigin, withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        return img
    }

    private func configureBadge(for id: String) {
        let style = ServiceBadgeStyle.resolve(for: id)
        badgeView.layer?.backgroundColor = style.color.cgColor
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        badgeIcon.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }

    func setFontSize(_ fontSize: CGFloat) {
        bodyLabel.font = .systemFont(ofSize: fontSize)
    }

    func update(_ section: TextPanelResultSection, fontSize: CGFloat) {
        let normalizedStrategy = section.strategy.isEmpty ? "normal" : section.strategy
        let isIdle = section.idle || (section.body.isEmpty && !section.isStreaming && !section.isError)
        let effectiveCollapsed = userToggledCollapse ? isCollapsed : (section.collapsed || isIdle)

        if section.isStreaming && currentIsStreaming &&
            section.isError == currentIsError &&
            effectiveCollapsed == isCollapsed &&
            isIdle == currentIdle &&
            normalizedStrategy == currentStrategy &&
            section.title == currentTitle &&
            fontSize == currentFontSize &&
            section.body.isEmpty == currentBody.isEmpty {
            if section.body != currentBody {
                currentBody = section.body
                bodyLabel.stringValue = section.body
            }
            return
        }

        currentBody = section.body
        currentTitle = section.title
        currentFontSize = fontSize
        currentStrategy = normalizedStrategy
        currentIdle = isIdle
        let isError = section.isError
        currentIsError = isError
        currentIsStreaming = section.isStreaming
        fillColorProvider = {
            if isError {
                return NSColor.systemRed.withAlphaComponent(0.10)
            }
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(0.065) : NSColor.black.withAlphaComponent(0.045)
        }
        borderColorProvider = {
            isError ? NSColor.systemRed.withAlphaComponent(0.22) : .clear
        }

        titleLabel.stringValue = section.title
        titleLabel.textColor = isError ? .systemRed : .labelColor
        bodyLabel.stringValue = section.body
        bodyLabel.textColor = isError ? .systemRed : .labelColor
        bodyLabel.font = .systemFont(ofSize: fontSize)

        let hasBody = !section.body.isEmpty
        let readySuccess = hasBody && !isError && !section.isStreaming
        let isIdentifier = readySuccess && TextPanel.isShortEnglishIdentifierCandidate(section.body)

        retryButton.isHidden = !isError
        camelButton.isHidden = !isIdentifier
        snakeButton.isHidden = !isIdentifier
        speakButton.isHidden = !hasBody || isError
        copyButton.isHidden = !hasBody

        shouldShowDownloadButton = sectionID == "apple" && isError && !section.isStreaming && section.body.contains("离线语言包尚未下载")
        if !userToggledCollapse {
            isCollapsed = effectiveCollapsed
        }
        applyCollapseState(isStreaming: section.isStreaming)
        downloadButton.updateLayerColors()
        refreshColors()
    }

    private func applyCollapseState(isStreaming: Bool = false) {
        bodyLabel.isHidden = isCollapsed
        let showFooter = !isCollapsed && !currentBody.isEmpty && !currentIsError
        let showDownload = !isCollapsed && shouldShowDownloadButton
        footerStack.isHidden = !showFooter
        downloadButton.isHidden = !showDownload
        streamingLabel.isHidden = !isStreaming
        streamingLabel.stringValue = isCollapsed ? "•••••" : "…"

        headerBottomConstraint?.isActive = false
        footerBottomConstraint?.isActive = false
        downloadBottomConstraint?.isActive = false
        bodyBottomConstraint?.isActive = false

        if isCollapsed {
            headerBottomConstraint?.isActive = true
        } else if showFooter {
            footerBottomConstraint?.isActive = true
        } else if showDownload {
            downloadBottomConstraint?.isActive = true
        } else {
            bodyBottomConstraint?.isActive = true
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        let symbol = isCollapsed ? "chevron.left" : "chevron.down"
        chevronView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }

    @objc private func downloadLanguagePackClicked() {
        onDownloadLanguagePack?(sectionID)
    }

    @objc private func headerClicked() {
        userToggledCollapse = true
        isCollapsed.toggle()
        applyCollapseState()
        if !isCollapsed && currentIdle {
            onTriggerService?(sectionID)
        } else if currentStrategy == "remember_collapse" {
            onSetCollapsed?(sectionID, isCollapsed)
        }
        onToggleCollapse?()
    }

    @objc private func strategyClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let options: [(title: String, strategy: String)] = [
            ("普通模式（每次都翻译）", "normal"),
            ("记住折叠状态（折叠后不会自动翻译，点击展开触发翻译并消耗用量）", "remember_collapse"),
            ("总是折叠（不会自动翻译，点击展开触发一次翻译并消耗用量）", "always_collapse"),
            ("隐藏并钉到语言切换栏（不会自动翻译，点击图标触发一次翻译并消耗用量）", "pin_to_bar")
        ]
        for opt in options {
            let item = NSMenuItem(title: opt.title, action: #selector(strategyMenuSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = opt.strategy
            item.state = (currentStrategy == opt.strategy) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let disableItem = NSMenuItem(title: "彻底关闭", action: #selector(strategyMenuSelected(_:)), keyEquivalent: "")
        disableItem.target = self
        disableItem.representedObject = "disabled"
        disableItem.state = (currentStrategy == "disabled") ? .on : .off
        menu.addItem(disableItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func strategyMenuSelected(_ sender: NSMenuItem) {
        guard let strategy = sender.representedObject as? String else { return }
        currentStrategy = strategy
        onSetStrategy?(sectionID, strategy)
    }

    @objc private func retryClicked() {
        onTriggerService?(sectionID)
    }

    @objc private func camelClicked() {
        guard !currentBody.isEmpty else { return }
        onCopy?(TextPanel.toCamelCase(currentBody))
    }

    @objc private func snakeClicked() {
        guard !currentBody.isEmpty else { return }
        onCopy?(TextPanel.toSnakeCase(currentBody))
    }

    @objc private func speakClicked() {
        guard !currentBody.isEmpty else { return }
        onSpeak?(currentBody)
    }

    @objc private func copyClicked() {
        guard !currentBody.isEmpty else { return }
        onCopy?(currentBody)
    }
}

@MainActor
final class TextPanel: NSObject, NSTextViewDelegate {
    static let autoCopyKey = "tack.capture.qr.autoCopy"
    static let formatKey = "tack.capture.qr.format"
    static let showImageKey = "tack.capture.ocr.showImage"
    static let smartParagraphKey = "tack.capture.ocr.smartParagraph"
    static let targetLangKey = "tack.capture.translate.targetLang"

    static let sourceLanguages: [(code: String, name: String)] = [
        ("auto", "自动检测"),
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("es", "Español"),
        ("ru", "Русский")
    ]

    static let targetLanguages: [(code: String, name: String)] = [
        ("auto", "自动选择"),
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("es", "Español"),
        ("ru", "Русский")
    ]

    private let panel = UnifiedTextPanel(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 240),
        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    private let heading = NSTextField(labelWithString: "文字识别")
    private let ocrBadgeView = HairlineBoxView()
    private let ocrBadgeLabel = NSTextField(labelWithString: "OCR")
    private let titleGroup = NSStackView()
    private let translatePinButton = PanelIconButton()
    private let starButton = PanelIconButton()
    private let historyButton = PanelIconButton()
    private let screenshotTranslateButton = PanelIconButton()
    private let imageToggleButton = PanelIconButton()
    private let pinButton = PanelIconButton()
    private let settingsButton = PanelIconButton()
    private let closeButton = PanelIconButton()

    private let headerBar = NSView()
    private let languageBar = HairlineBoxView()
    private let sourceLangButton = PanelPillButton()
    private let swapLangButton = PanelIconButton()
    private let targetLangButton = PanelPillButton()
    private let pinnedBarStack = NSStackView()

    private let sourceSplitStack = NSStackView()
    private let imageContainer = HairlineBoxView()
    private let preview = ClickableImageView()
    private let textContainer = HairlineBoxView()
    private let scroll = NSScrollView()
    private let textView = TranslateInputTextView()
    private let inputPlaceholderLabel = NSTextField(labelWithString: "输入要翻译的文本，按 Enter 翻译…")
    private let inputInlineBar = NSView()
    private let inputSpeakButton = PanelIconButton()
    private let inputCopyButton = PanelIconButton()
    private let inlineProcessButton = PanelIconButton()
    private let inlineOCRPill = HairlineBoxView()
    private let inlineOCRPillLabel = NSTextField(labelWithString: "OCR")
    private let inputClearButton = PanelIconButton()
    private let detectedLangPill = HairlineBoxView()
    private let detectedLangLabel = NSTextField(labelWithString: "")
    private let inlineStatusLabel = NSTextField(labelWithString: "")
    private let inlineMetaLabel = NSTextField(labelWithString: "0 字 · 0 行")
    private let inlineTranslateButton = PanelPillButton()
    private let loadingOverlay = NSView()
    private let loadingSpinner = NSProgressIndicator()
    private let loadingLabel = NSTextField(labelWithString: "正在识别文字…")

    private let toolbar = NSView()
    private let statsLabel = NSTextField(labelWithString: "0 字 · 0 行")
    private let statusLabel = NSTextField(labelWithString: "")
    private let linkButton = PanelPillButton()
    private let smartParagraphButton = PanelPillButton()
    private let processButton = PanelPillButton()
    private let translateButton = PanelPillButton()
    private let rescanButton = PanelIconButton()
    private let copySplitView = PrimarySplitCopyView()

    private let resultSlotContainer = NSView()
    private let resultDivider = NSBox()
    private let resultStack = NSStackView()

    private var scrollBottomToContainer: NSLayoutConstraint?
    private var scrollBottomToInlineBar: NSLayoutConstraint?
    private var sourceBottomToContent: NSLayoutConstraint?
    private var sourceBottomToToolbar: NSLayoutConstraint?
    private var sourceBottomToLangBar: NSLayoutConstraint?
    private var langBarBottomToContent: NSLayoutConstraint?
    private var langBarBottomToResult: NSLayoutConstraint?
    private var toolbarBottomToContent: NSLayoutConstraint?
    private var toolbarBottomToResult: NSLayoutConstraint?

    private let board: NSPasteboard
    private let defaults: UserDefaults
    private let historyStore: TextHistoryStore

    private(set) var mode: TextPanelMode = .ocr
    private(set) var showImage: Bool
    private(set) var smartParagraph: Bool
    private(set) var isLoading: Bool = false
    private(set) var isPinned: Bool = false
    private(set) var resultSections: [TextPanelResultSection] = []
    private(set) var currentSessionID: String = ""
    private(set) var currentHistoryID: String = ""
    private(set) var currentSourceLang: String = "auto"
    private(set) var currentTargetLang: String = "auto"
    private(set) var isStarred: Bool = false
    private(set) var detectedLang: String = ""
    private(set) var fontSize: CGFloat = 13.5

    private var selectionWindowLocation: String = "cursor"
    private var inputWindowLocation: String = "center"
    private var pinStaysInSpace: Bool = false
    private var lastTranslateOrigin: NSPoint?
    private var isInputTranslateSession: Bool = false
    private var lastShownAt: Date = .distantPast

    var onTranslateEvent: ((TranslateEvent) -> Void)?

    private var sectionCardMap: [String: SectionCardView] = [:]
    private var lastPinnedIDs: [String] = []
    private var lastAppliedContentSize: NSSize?
    private var image: CGImage?
    private var lastResult: OCRRecognitionResult?
    private var retry: ((CGImage) -> Void)?
    private var clearStatus: Task<Void, Never>?
    private let dropdown = PanelDropdownMenu()
    private nonisolated(unsafe) var localMouseMonitor: Any?
    private nonisolated(unsafe) var globalMouseMonitor: Any?
    private nonisolated(unsafe) var windowObservers: [NSObjectProtocol] = []

    var isVisible: Bool { panel.isVisible }
    var activeWindow: NSWindow? { panel.isVisible ? panel : nil }
    var currentText: String { textView.string }
    var statsText: String { statsLabel.stringValue }
    var statusText: String { statusLabel.stringValue }
    var hasImageReference: Bool { image != nil || preview.image != nil }
    var isResultSlotVisible: Bool { !resultSlotContainer.isHidden }
    func isDownloadButtonVisible(forServiceID serviceID: String) -> Bool {
        sectionCardMap[serviceID]?.isDownloadButtonVisible ?? false
    }
    var panelFrame: NSRect { panel.frame }
    var isInputPlaceholderVisible: Bool { !inputPlaceholderLabel.isHidden }
    var inputTextView: NSTextView { textView }

    init(
        board: NSPasteboard = .general,
        defaults: UserDefaults = .standard,
        historyStore: TextHistoryStore = .shared
    ) {
        self.board = board
        self.defaults = defaults
        self.historyStore = historyStore
        self.showImage = defaults.bool(forKey: Self.showImageKey)
        self.smartParagraph = defaults.object(forKey: Self.smartParagraphKey) as? Bool ?? true
        self.currentTargetLang = defaults.string(forKey: Self.targetLangKey) ?? "auto"
        super.init()
        configurePanel()
        configureLayout()
        applyImagePaneVisibility(resizePanel: false)
        applySmartParagraphAppearance()
        applyLanguageTitles()
        applyModeVisibility()
        applyResultSectionsVisibility()
    }

    deinit {
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        for obs in windowObservers { NotificationCenter.default.removeObserver(obs) }
    }

    private func configurePanel() {
        panel.title = "文字识别 (OCR)"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.minSize = NSSize(width: 420, height: 210)

        panel.onCancel = { [weak self] in self?.hide() }
        panel.onCopyAll = { [weak self] in self?.copyFullText() }
        panel.onCopySelectionOrAll = { [weak self] in self?.copySelectionOrAll() }
        panel.onSubmitTranslate = { [weak self] in self?.submitTranslateFromKeyboard() }
        panel.onAdjustFontSize = { [weak self] delta in self?.adjustFontSize(delta: delta) }
        panel.onResetFontSize = { [weak self] in self?.resetFontSize() }

        let visualEffect = PanelSurfaceView(frame: panel.contentRect(forFrameRect: panel.frame))
        visualEffect.material = .menu
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 12
        visualEffect.layer?.masksToBounds = true
        visualEffect.autoresizingMask = [.width, .height]
        panel.contentView = visualEffect
    }

    private func configureLayout() {
        guard let content = panel.contentView else { return }

        // 1. Header Bar
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(headerBar)

        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor
        heading.translatesAutoresizingMaskIntoConstraints = false

        ocrBadgeView.wantsLayer = true
        ocrBadgeView.layer?.cornerRadius = 4
        ocrBadgeView.fillColorProvider = { NSColor.labelColor.withAlphaComponent(0.08) }
        ocrBadgeView.borderColorProvider = { .clear }
        ocrBadgeView.translatesAutoresizingMaskIntoConstraints = false

        ocrBadgeLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        ocrBadgeLabel.textColor = .secondaryLabelColor
        ocrBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        ocrBadgeView.addSubview(ocrBadgeLabel)

        NSLayoutConstraint.activate([
            ocrBadgeLabel.leadingAnchor.constraint(equalTo: ocrBadgeView.leadingAnchor, constant: 5),
            ocrBadgeLabel.trailingAnchor.constraint(equalTo: ocrBadgeView.trailingAnchor, constant: -5),
            ocrBadgeLabel.topAnchor.constraint(equalTo: ocrBadgeView.topAnchor, constant: 2),
            ocrBadgeLabel.bottomAnchor.constraint(equalTo: ocrBadgeView.bottomAnchor, constant: -2)
        ])

        titleGroup.addArrangedSubview(heading)
        titleGroup.addArrangedSubview(ocrBadgeView)
        titleGroup.orientation = .horizontal
        titleGroup.spacing = 6
        titleGroup.alignment = .centerY
        titleGroup.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(titleGroup)

        configureIconButton(translatePinButton, symbol: "pin", title: "固定窗口", action: #selector(togglePinAction(_:)))
        translatePinButton.useIconOnlyActive = true
        translatePinButton.activeTint = .controlAccentColor
        headerBar.addSubview(translatePinButton)

        configureIconButton(starButton, symbol: "star", title: "收藏", action: #selector(toggleStarAction))
        starButton.useIconOnlyActive = true
        starButton.activeTint = .systemOrange
        configureIconButton(historyButton, symbol: "clock.arrow.circlepath", title: "历史记录", action: #selector(historyAction(_:)))
        configureIconButton(screenshotTranslateButton, symbol: "viewfinder", title: "截图翻译", action: #selector(screenshotTranslateAction))
        configureIconButton(imageToggleButton, symbol: "photo", title: "显示/隐藏原图", action: #selector(toggleImageAction))
        configureIconButton(pinButton, symbol: "pin", title: "固定窗口", action: #selector(togglePinAction(_:)))
        configureIconButton(settingsButton, symbol: "gearshape", title: "设置", action: #selector(settingsAction(_:)))
        configureIconButton(closeButton, symbol: "xmark", title: "关闭", action: #selector(closeAction))

        let headerButtons = NSStackView(views: [imageToggleButton, rescanButton, starButton, historyButton, screenshotTranslateButton, settingsButton, closeButton])
        headerButtons.orientation = .horizontal
        headerButtons.spacing = 4
        headerButtons.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerButtons)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            headerBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            headerBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            headerBar.heightAnchor.constraint(equalToConstant: 28),
            titleGroup.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            titleGroup.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            translatePinButton.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            translatePinButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            headerButtons.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            headerButtons.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleGroup.trailingAnchor.constraint(lessThanOrEqualTo: headerButtons.leadingAnchor, constant: -8)
        ])

        // 2. Source Area (Side-by-side image + editable text)
        sourceSplitStack.orientation = .horizontal
        sourceSplitStack.alignment = .top
        sourceSplitStack.spacing = 12
        sourceSplitStack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sourceSplitStack)

        // Image pane
        imageContainer.wantsLayer = true
        imageContainer.layer?.cornerRadius = 10
        imageContainer.fillColorProvider = {
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(0.065) : NSColor.black.withAlphaComponent(0.045)
        }
        imageContainer.borderColorProvider = { .clear }
        imageContainer.translatesAutoresizingMaskIntoConstraints = false

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.imageAlignment = .alignCenter
        preview.setAccessibilityLabel("识别原图")
        preview.toolTip = "点击或右键拷贝原图"
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.onCopyImage = { [weak self] in self?.copyOriginalImage() }
        imageContainer.addSubview(preview)

        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: imageContainer.topAnchor, constant: 8),
            preview.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor, constant: -8),
            preview.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor, constant: -8),
            imageContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            imageContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 280)
        ])

        // Text pane
        textContainer.wantsLayer = true
        textContainer.layer?.cornerRadius = 10
        textContainer.fillColorProvider = { NSColor.textBackgroundColor.withAlphaComponent(0.55) }
        textContainer.borderColorProvider = { NSColor.separatorColor.withAlphaComponent(0.6) }
        textContainer.translatesAutoresizingMaskIntoConstraints = false

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4

        textView.drawsBackground = false
        textView.isEditable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.font = .systemFont(ofSize: 13.5, weight: .regular)
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
        textView.delegate = self
        textView.onMarkedTextChange = { [weak self] in
            self?.updateInputPlaceholderVisibility()
        }
        scroll.documentView = textView
        textContainer.addSubview(scroll)

        inputPlaceholderLabel.font = .systemFont(ofSize: fontSize, weight: .regular)
        inputPlaceholderLabel.textColor = .placeholderTextColor
        inputPlaceholderLabel.isHidden = true
        inputPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        textContainer.addSubview(inputPlaceholderLabel)

        // Compact inline bar inside bottom of input card (unified .ocr & .translate)
        inputInlineBar.translatesAutoresizingMaskIntoConstraints = false
        textContainer.addSubview(inputInlineBar)

        configureIconButton(inputSpeakButton, symbol: "speaker.wave.2", title: "朗读原文", action: #selector(speakSourceTextAction), pointSize: 12)
        configureIconButton(inputCopyButton, symbol: "doc.on.doc", title: "拷贝原文", action: #selector(copySourceTextAction), pointSize: 12)
        configureIconButton(inlineProcessButton, symbol: "line.3.horizontal.decrease", title: "文本处理", action: #selector(processAction(_:)), pointSize: 12)
        configureIconButton(inputClearButton, symbol: "xmark.circle", title: "清空文本", action: #selector(clearSourceTextAction), pointSize: 12)
        inputSpeakButton.isHidden = true
        inputCopyButton.isHidden = true
        inputClearButton.isHidden = true

        inlineOCRPill.wantsLayer = true
        inlineOCRPill.layer?.cornerRadius = 10
        inlineOCRPill.fillColorProvider = { NSColor.labelColor.withAlphaComponent(0.06) }
        inlineOCRPill.borderColorProvider = { .clear }
        inlineOCRPill.translatesAutoresizingMaskIntoConstraints = false

        inlineOCRPillLabel.font = .systemFont(ofSize: 11, weight: .medium)
        inlineOCRPillLabel.textColor = .systemBlue
        inlineOCRPillLabel.translatesAutoresizingMaskIntoConstraints = false
        inlineOCRPill.addSubview(inlineOCRPillLabel)

        NSLayoutConstraint.activate([
            inlineOCRPillLabel.leadingAnchor.constraint(equalTo: inlineOCRPill.leadingAnchor, constant: 7),
            inlineOCRPillLabel.trailingAnchor.constraint(equalTo: inlineOCRPill.trailingAnchor, constant: -7),
            inlineOCRPillLabel.topAnchor.constraint(equalTo: inlineOCRPill.topAnchor, constant: 2),
            inlineOCRPillLabel.bottomAnchor.constraint(equalTo: inlineOCRPill.bottomAnchor, constant: -2)
        ])

        detectedLangPill.wantsLayer = true
        detectedLangPill.layer?.cornerRadius = 10
        detectedLangPill.fillColorProvider = { NSColor.labelColor.withAlphaComponent(0.06) }
        detectedLangPill.borderColorProvider = { .clear }
        detectedLangPill.isHidden = true
        detectedLangPill.translatesAutoresizingMaskIntoConstraints = false

        detectedLangLabel.font = .systemFont(ofSize: 11, weight: .medium)
        detectedLangLabel.textColor = .secondaryLabelColor
        detectedLangLabel.translatesAutoresizingMaskIntoConstraints = false
        detectedLangPill.addSubview(detectedLangLabel)

        NSLayoutConstraint.activate([
            detectedLangLabel.leadingAnchor.constraint(equalTo: detectedLangPill.leadingAnchor, constant: 6),
            detectedLangLabel.trailingAnchor.constraint(equalTo: detectedLangPill.trailingAnchor, constant: -6),
            detectedLangLabel.topAnchor.constraint(equalTo: detectedLangPill.topAnchor, constant: 2),
            detectedLangLabel.bottomAnchor.constraint(equalTo: detectedLangPill.bottomAnchor, constant: -2)
        ])

        let inlineStack = NSStackView(views: [
            inputSpeakButton,
            inputCopyButton,
            inlineProcessButton,
            inlineOCRPill,
            inputClearButton,
            detectedLangPill
        ])
        inlineStack.orientation = .horizontal
        inlineStack.spacing = 4
        inlineStack.alignment = .centerY
        inlineStack.translatesAutoresizingMaskIntoConstraints = false
        inputInlineBar.addSubview(inlineStack)

        inlineStatusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        inlineStatusLabel.textColor = .systemGreen
        inlineStatusLabel.isHidden = true
        inlineStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        inlineMetaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        inlineMetaLabel.textColor = .secondaryLabelColor
        inlineMetaLabel.translatesAutoresizingMaskIntoConstraints = false

        inlineTranslateButton.configure(title: "翻译", symbol: "character.book.closed", trailing: false, symbolSize: 10.5, weight: .medium)
        inlineTranslateButton.target = self
        inlineTranslateButton.action = #selector(translateButtonAction)
        inlineTranslateButton.toolTip = "原地翻译当前文本 (⌘↩)"

        let inlineRightStack = NSStackView(views: [inlineStatusLabel, inlineMetaLabel, inlineTranslateButton])
        inlineRightStack.orientation = .horizontal
        inlineRightStack.spacing = 6
        inlineRightStack.alignment = .centerY
        inlineRightStack.translatesAutoresizingMaskIntoConstraints = false
        inputInlineBar.addSubview(inlineRightStack)

        NSLayoutConstraint.activate([
            inputPlaceholderLabel.topAnchor.constraint(equalTo: textContainer.topAnchor, constant: 10),
            inputPlaceholderLabel.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor, constant: 15),
            inputPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textContainer.trailingAnchor, constant: -15),

            inputInlineBar.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor, constant: 8),
            inputInlineBar.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor, constant: -8),
            inputInlineBar.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor, constant: -6),
            inputInlineBar.heightAnchor.constraint(equalToConstant: 26),
            inlineStack.leadingAnchor.constraint(equalTo: inputInlineBar.leadingAnchor),
            inlineStack.centerYAnchor.constraint(equalTo: inputInlineBar.centerYAnchor),
            inlineRightStack.trailingAnchor.constraint(equalTo: inputInlineBar.trailingAnchor),
            inlineRightStack.centerYAnchor.constraint(equalTo: inputInlineBar.centerYAnchor),
            inlineStack.trailingAnchor.constraint(lessThanOrEqualTo: inlineRightStack.leadingAnchor, constant: -6)
        ])

        // Loading overlay
        loadingOverlay.wantsLayer = true
        loadingOverlay.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.75).cgColor
        loadingOverlay.layer?.cornerRadius = 10
        loadingOverlay.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.isHidden = true

        loadingSpinner.style = .spinning
        loadingSpinner.controlSize = .small
        loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        loadingLabel.font = .systemFont(ofSize: 13, weight: .medium)
        loadingLabel.textColor = .secondaryLabelColor
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false

        let loadingStack = NSStackView(views: [loadingSpinner, loadingLabel])
        loadingStack.orientation = .horizontal
        loadingStack.spacing = 8
        loadingStack.alignment = .centerY
        loadingStack.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.addSubview(loadingStack)
        textContainer.addSubview(loadingOverlay)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: textContainer.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),

            loadingOverlay.topAnchor.constraint(equalTo: textContainer.topAnchor),
            loadingOverlay.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            loadingOverlay.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),
            loadingOverlay.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor),
            loadingStack.centerXAnchor.constraint(equalTo: loadingOverlay.centerXAnchor),
            loadingStack.centerYAnchor.constraint(equalTo: loadingOverlay.centerYAnchor)
        ])

        scrollBottomToContainer = scroll.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor)
        scrollBottomToInlineBar = scroll.bottomAnchor.constraint(equalTo: inputInlineBar.topAnchor, constant: -2)
        scrollBottomToContainer?.isActive = true

        sourceSplitStack.addArrangedSubview(imageContainer)
        sourceSplitStack.addArrangedSubview(textContainer)

        NSLayoutConstraint.activate([
            imageContainer.heightAnchor.constraint(equalTo: sourceSplitStack.heightAnchor),
            textContainer.heightAnchor.constraint(equalTo: sourceSplitStack.heightAnchor),
            textContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 96)
        ])

        // 3. Source Toolbar (.ocr mode)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(toolbar)

        statsLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        statusLabel.textColor = .systemGreen
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        linkButton.configure(title: "打开链接", symbol: "arrow.up.right", trailing: true, symbolSize: 9.5, weight: .semibold)
        linkButton.target = self
        linkButton.action = #selector(openLinkAction)
        linkButton.isHidden = true

        let leftToolbar = NSStackView(views: [statsLabel, statusLabel, linkButton])
        leftToolbar.orientation = .horizontal
        leftToolbar.spacing = 8
        leftToolbar.alignment = .centerY
        leftToolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(leftToolbar)

        smartParagraphButton.configure(title: "智能分段", symbol: "text.alignleft", trailing: false, symbolSize: 10.5, weight: .medium)
        smartParagraphButton.target = self
        smartParagraphButton.action = #selector(toggleSmartParagraphAction)
        smartParagraphButton.toolTip = "切换智能分段与原始行"

        processButton.configure(title: "文本处理", symbol: "chevron.down", trailing: true, symbolSize: 9, weight: .semibold)
        processButton.target = self
        processButton.action = #selector(processAction(_:))

        translateButton.configure(title: "翻译", symbol: "character.book.closed", trailing: false, symbolSize: 10.5, weight: .medium)
        translateButton.target = self
        translateButton.action = #selector(translateButtonAction)
        translateButton.toolTip = "翻译当前文本 (⌘↩)"

        configureIconButton(rescanButton, symbol: "arrow.clockwise", title: "重新识别", action: #selector(rescanAction), pointSize: 12)

        copySplitView.copyButton.target = self
        copySplitView.copyButton.action = #selector(copyFullText)
        copySplitView.formatButton.target = self
        copySplitView.formatButton.action = #selector(formatsAction(_:))

        let rightToolbar = NSStackView(views: [smartParagraphButton, processButton, translateButton, rescanButton, copySplitView])
        rightToolbar.orientation = .horizontal
        rightToolbar.spacing = 6
        rightToolbar.alignment = .centerY
        rightToolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(rightToolbar)

        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            toolbar.heightAnchor.constraint(equalToConstant: 28),
            leftToolbar.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            leftToolbar.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            rightToolbar.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            rightToolbar.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            leftToolbar.trailingAnchor.constraint(lessThanOrEqualTo: rightToolbar.leadingAnchor, constant: -8)
        ])

        // 3b. Full-width rounded Language Bar (.translate mode, between input card and result cards)
        languageBar.wantsLayer = true
        languageBar.layer?.cornerRadius = 10
        languageBar.fillColorProvider = {
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(0.065) : NSColor.black.withAlphaComponent(0.045)
        }
        languageBar.borderColorProvider = { .clear }
        languageBar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(languageBar)

        sourceLangButton.isBorderlessLinkStyle = true
        sourceLangButton.configure(title: "自动检测", symbol: "chevron.down", trailing: true, symbolSize: 8.5, weight: .semibold)
        sourceLangButton.target = self
        sourceLangButton.action = #selector(sourceLangAction(_:))

        configureIconButton(swapLangButton, symbol: "arrow.left.arrow.right", title: "交换语言", action: #selector(swapLanguagesAction), pointSize: 11)

        targetLangButton.isBorderlessLinkStyle = true
        targetLangButton.configure(title: "自动选择", symbol: "chevron.down", trailing: true, symbolSize: 8.5, weight: .semibold)
        targetLangButton.target = self
        targetLangButton.action = #selector(targetLangAction(_:))

        pinnedBarStack.orientation = .horizontal
        pinnedBarStack.spacing = 4
        pinnedBarStack.alignment = .centerY
        pinnedBarStack.isHidden = true
        pinnedBarStack.translatesAutoresizingMaskIntoConstraints = false

        let leftLangZone = NSView()
        leftLangZone.translatesAutoresizingMaskIntoConstraints = false
        let rightLangZone = NSView()
        rightLangZone.translatesAutoresizingMaskIntoConstraints = false
        languageBar.addSubview(leftLangZone)
        languageBar.addSubview(swapLangButton)
        languageBar.addSubview(rightLangZone)
        languageBar.addSubview(pinnedBarStack)
        leftLangZone.addSubview(sourceLangButton)
        rightLangZone.addSubview(targetLangButton)

        NSLayoutConstraint.activate([
            languageBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            languageBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            languageBar.heightAnchor.constraint(equalToConstant: 34),

            swapLangButton.centerXAnchor.constraint(equalTo: languageBar.centerXAnchor),
            swapLangButton.centerYAnchor.constraint(equalTo: languageBar.centerYAnchor),

            leftLangZone.leadingAnchor.constraint(equalTo: languageBar.leadingAnchor, constant: 6),
            leftLangZone.trailingAnchor.constraint(equalTo: swapLangButton.leadingAnchor, constant: -6),
            leftLangZone.topAnchor.constraint(equalTo: languageBar.topAnchor),
            leftLangZone.bottomAnchor.constraint(equalTo: languageBar.bottomAnchor),

            pinnedBarStack.trailingAnchor.constraint(equalTo: languageBar.trailingAnchor, constant: -6),
            pinnedBarStack.centerYAnchor.constraint(equalTo: languageBar.centerYAnchor),

            rightLangZone.leadingAnchor.constraint(equalTo: swapLangButton.trailingAnchor, constant: 6),
            rightLangZone.trailingAnchor.constraint(equalTo: pinnedBarStack.leadingAnchor, constant: -4),
            rightLangZone.topAnchor.constraint(equalTo: languageBar.topAnchor),
            rightLangZone.bottomAnchor.constraint(equalTo: languageBar.bottomAnchor),

            sourceLangButton.centerXAnchor.constraint(equalTo: leftLangZone.centerXAnchor),
            sourceLangButton.centerYAnchor.constraint(equalTo: leftLangZone.centerYAnchor),

            targetLangButton.centerXAnchor.constraint(equalTo: rightLangZone.centerXAnchor),
            targetLangButton.centerYAnchor.constraint(equalTo: rightLangZone.centerYAnchor)
        ])

        // 4. Reserved Extension Slot (Translation cards)
        resultSlotContainer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(resultSlotContainer)

        resultDivider.boxType = .separator
        resultDivider.translatesAutoresizingMaskIntoConstraints = false
        resultSlotContainer.addSubview(resultDivider)

        resultStack.orientation = .vertical
        resultStack.alignment = .leading
        resultStack.spacing = 8
        resultStack.translatesAutoresizingMaskIntoConstraints = false
        resultSlotContainer.addSubview(resultStack)

        NSLayoutConstraint.activate([
            resultDivider.topAnchor.constraint(equalTo: resultSlotContainer.topAnchor),
            resultDivider.leadingAnchor.constraint(equalTo: resultSlotContainer.leadingAnchor),
            resultDivider.trailingAnchor.constraint(equalTo: resultSlotContainer.trailingAnchor),

            resultStack.topAnchor.constraint(equalTo: resultDivider.bottomAnchor, constant: 8),
            resultStack.leadingAnchor.constraint(equalTo: resultSlotContainer.leadingAnchor),
            resultStack.trailingAnchor.constraint(equalTo: resultSlotContainer.trailingAnchor),
            resultStack.bottomAnchor.constraint(equalTo: resultSlotContainer.bottomAnchor),

            resultSlotContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            resultSlotContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            resultSlotContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            sourceSplitStack.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 8),
            sourceSplitStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            sourceSplitStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14)
        ])

        sourceBottomToContent = sourceSplitStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        sourceBottomToToolbar = sourceSplitStack.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -10)
        sourceBottomToLangBar = sourceSplitStack.bottomAnchor.constraint(equalTo: languageBar.topAnchor, constant: -8)
        sourceBottomToContent?.isActive = true

        langBarBottomToContent = languageBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        langBarBottomToResult = languageBar.bottomAnchor.constraint(equalTo: resultSlotContainer.topAnchor, constant: -8)

        toolbarBottomToContent = toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        toolbarBottomToResult = toolbar.bottomAnchor.constraint(equalTo: resultSlotContainer.topAnchor, constant: -10)
        toolbarBottomToContent?.isActive = true
    }

    private func configureIconButton(
        _ button: PanelIconButton,
        symbol: String,
        title: String,
        action: Selector,
        pointSize: CGFloat = 12.5
    ) {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(cfg)
        button.setAccessibilityLabel(title)
        button.toolTip = title
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 26)
        ])
    }

    // MARK: - Public API

    func setMode(_ newMode: TextPanelMode) {
        mode = newMode
        let isOCR = newMode == .ocr
        panel.isTranslateMode = !isOCR
        panel.title = isOCR ? "文字识别 (OCR)" : "翻译"
        heading.stringValue = isOCR ? "文字识别" : "翻译"
        ocrBadgeView.isHidden = !isOCR
        applyModeVisibility()
        applyResultSectionsVisibility()
    }

    func setCurrentHistoryID(_ id: String) {
        currentHistoryID = id
    }

    func configureTranslatePanel(_ prefs: TranslatePanelPrefs) {
        if !prefs.selectionWindowLocation.isEmpty {
            selectionWindowLocation = prefs.selectionWindowLocation
        }
        if !prefs.inputWindowLocation.isEmpty {
            inputWindowLocation = prefs.inputWindowLocation
        }
        pinStaysInSpace = prefs.pinStaysInSpace
        if prefs.fontSize >= 11 && prefs.fontSize <= 20 {
            fontSize = CGFloat(prefs.fontSize)
            applyFontSize()
        }
        if isPinned {
            panel.collectionBehavior = pinStaysInSpace ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary]
        }
    }

    func setTranslateMeta(
        sessionID: String,
        detectedLang: String,
        resolvedTarget: String,
        historyID: String,
        starred: Bool
    ) {
        guard sessionID.isEmpty || sessionID == currentSessionID else { return }
        if !historyID.isEmpty {
            currentHistoryID = historyID
        }
        self.detectedLang = detectedLang
        self.isStarred = starred
        applyStarAppearance()
        applyDetectedLangPill()
        if !resolvedTarget.isEmpty && currentTargetLang == "auto" {
            // Keep popup showing "自动选择" while meta is updated
        }
    }

    private func presentPanelWithoutActivatingApp() {
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func showLoading(image: CGImage, anchorRect: CGRect? = nil, retry: @escaping (CGImage) -> Void) {
        dropdown.dismiss()
        currentSessionID = ""
        currentHistoryID = ""
        self.image = image
        self.retry = retry
        self.lastResult = nil
        preview.image = NSImage(cgImage: image, size: .zero)
        textView.string = ""
        textView.textColor = .labelColor
        statusLabel.stringValue = ""
        clearStatus?.cancel()
        setMode(.ocr)
        setResultSections([])
        updateStatsAndLink()

        isLoading = true
        loadingOverlay.isHidden = false
        loadingSpinner.startAnimation(nil)

        positionPanel(anchorRect: anchorRect, textForSizing: "")
        presentPanelWithoutActivatingApp()
        panel.makeFirstResponder(textView)
        installDismissMonitors()
    }

    func showTranslate(
        sessionID: String,
        text: String,
        sourceLang: String,
        targetLang: String,
        focusInput: Bool
    ) {
        dropdown.dismiss()
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingOverlay.isHidden = true
        image = nil
        preview.image = nil
        lastResult = nil
        retry = nil
        clearStatus?.cancel()
        clearStatus = nil
        statusLabel.stringValue = ""

        currentSessionID = sessionID
        currentHistoryID = ""
        isStarred = false
        detectedLang = ""
        isInputTranslateSession = focusInput
        lastShownAt = Date()
        applyStarAppearance()
        applyDetectedLangPill()
        currentSourceLang = sourceLang.isEmpty ? "auto" : sourceLang
        currentTargetLang = targetLang.isEmpty ? "auto" : targetLang
        defaults.set(currentTargetLang, forKey: Self.targetLangKey)
        applyLanguageTitles()
        setMode(.translate)
        setResultSections([])

        textView.string = text
        textView.textColor = .labelColor
        textView.scrollToBeginningOfDocument(nil)
        updateStatsAndLink()

        if !panel.isVisible {
            positionPanel(anchorRect: nil, textForSizing: text)
        } else {
            resizeHeightForContent(text)
        }
        presentPanelWithoutActivatingApp()
        if focusInput {
            panel.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        } else {
            panel.makeFirstResponder(nil)
        }
        installDismissMonitors()
    }

    func showScreenshotTranslate(
        sessionID: String,
        result: OCRRecognitionResult,
        historyID: String,
        sourceLang: String = "auto",
        targetLang: String = "auto"
    ) {
        currentSessionID = sessionID
        currentHistoryID = historyID
        isInputTranslateSession = false
        currentSourceLang = sourceLang.isEmpty ? "auto" : sourceLang
        currentTargetLang = targetLang.isEmpty ? "auto" : targetLang
        defaults.set(currentTargetLang, forKey: Self.targetLangKey)
        applyLanguageTitles()
        setMode(.translate)
        updateResult(result)
    }

    func updateTranslateSections(sessionID: String, sections: [TextPanelResultSection]) {
        guard !sessionID.isEmpty, sessionID == currentSessionID else { return }
        setResultSections(sections)
    }

    func updateResult(_ result: OCRRecognitionResult) {
        lastResult = result
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingOverlay.isHidden = true

        let resolved = smartParagraph ? result.paragraphText : result.rawText
        textView.string = resolved
        textView.textColor = .labelColor
        textView.scrollToBeginningOfDocument(nil)
        updateStatsAndLink()

        if !panel.isVisible {
            positionPanel(anchorRect: nil, textForSizing: resolved)
            presentPanelWithoutActivatingApp()
        } else {
            resizeHeightForContent(resolved)
        }
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        installDismissMonitors()

        if !result.isEmpty && defaults.bool(forKey: Self.autoCopyKey) {
            copy(defaults.integer(forKey: Self.formatKey), statusMessage: "已自动拷贝")
        }
    }

    func loadHistoryEntry(_ entry: TextHistoryEntry) {
        dropdown.dismiss()
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingOverlay.isHidden = true
        image = nil
        preview.image = nil
        retry = nil
        clearStatus?.cancel()
        clearStatus = nil
        statusLabel.stringValue = ""

        let effectiveRaw = entry.rawText.isEmpty ? entry.sourceText : entry.rawText
        lastResult = OCRRecognitionResult(lines: [], rawText: effectiveRaw, paragraphText: entry.sourceText)

        let resolved = smartParagraph ? entry.sourceText : effectiveRaw
        textView.string = resolved
        textView.textColor = .labelColor
        textView.scrollToBeginningOfDocument(nil)
        updateStatsAndLink()

        if entry.results.isEmpty {
            setMode(.ocr)
            setResultSections([])
        } else {
            setMode(.translate)
            let sections = entry.results.map { item in
                TextPanelResultSection(
                    id: item.serviceID,
                    title: item.serviceName,
                    body: item.text,
                    isStreaming: false,
                    isError: item.isError
                )
            }
            setResultSections(sections)
        }

        if !panel.isVisible {
            positionPanel(anchorRect: nil, textForSizing: resolved)
            presentPanelWithoutActivatingApp()
        } else {
            resizeHeightForContent(resolved)
        }
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        installDismissMonitors()
    }

    func handleExternalDismiss() {
        guard isVisible, !isPinned, !isLoading else { return }
        if panel.attachedSheet != nil || AppleTranslator.isDownloadPromptActive { return }
        if Date().timeIntervalSince(lastShownAt) < 0.35 { return }
        hide()
    }

    func showMessage(_ message: String, isError: Bool = false) {
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingOverlay.isHidden = true
        lastResult = nil
        textView.string = message
        textView.textColor = isError ? .systemRed : .labelColor
        updateStatsAndLink()
        if panel.isVisible {
            resizeHeightForContent(message)
        }
    }

    func setResultSections(_ sections: [TextPanelResultSection]) {
        let pinnedSections = sections.filter { $0.strategy == "pin_to_bar" && $0.idle }
        let visibleSections = sections.filter { !($0.strategy == "pin_to_bar" && $0.idle) }

        let pinnedIDs = pinnedSections.map(\.id)
        if pinnedIDs != lastPinnedIDs {
            lastPinnedIDs = pinnedIDs
            rebuildPinnedBarIcons(pinnedSections)
        }

        let oldIDs = resultSections.map(\.id)
        let newIDs = visibleSections.map(\.id)
        resultSections = visibleSections

        if oldIDs == newIDs, newIDs.allSatisfy({ sectionCardMap[$0] != nil }) {
            for section in visibleSections {
                sectionCardMap[section.id]?.update(section, fontSize: fontSize)
            }
            applyResultSectionsVisibility()
            resizePanelForCurrentContent()
            return
        }

        let newIDSet = Set(newIDs)
        for (id, card) in sectionCardMap where !newIDSet.contains(id) {
            resultStack.removeArrangedSubview(card)
            card.removeFromSuperview()
            sectionCardMap.removeValue(forKey: id)
        }
        for view in resultStack.arrangedSubviews {
            resultStack.removeArrangedSubview(view)
        }

        for section in visibleSections {
            let card: SectionCardView
            if let existing = sectionCardMap[section.id] {
                existing.update(section, fontSize: fontSize)
                card = existing
            } else {
                let created = SectionCardView(
                    section: section,
                    fontSize: fontSize,
                    onSpeak: { [weak self] text in
                        guard let self else { return }
                        self.emitTranslateEvent(kind: "speak", text: text, sourceLang: self.currentTargetLang, targetLang: "")
                    },
                    onCopy: { [weak self] text in
                        self?.copyPlainText(text)
                    },
                    onTriggerService: { [weak self] serviceID in
                        guard let self else { return }
                        self.emitTranslateEvent(
                            kind: "trigger_service",
                            text: self.textView.string,
                            sourceLang: self.currentSourceLang,
                            targetLang: self.currentTargetLang,
                            serviceID: serviceID
                        )
                    },
                    onDownloadLanguagePack: { [weak self] serviceID in
                        guard let self else { return }
                        AppleTranslator.requestDownloadPromptOnNextTranslate()
                        self.emitTranslateEvent(
                            kind: "trigger_service",
                            text: self.textView.string,
                            sourceLang: self.currentSourceLang,
                            targetLang: self.currentTargetLang,
                            serviceID: serviceID
                        )
                    },
                    onSetStrategy: { [weak self] serviceID, strategy in
                        self?.emitTranslateEvent(kind: "set_service_strategy", text: "", sourceLang: "", targetLang: "", serviceID: serviceID, strategy: strategy)
                    },
                    onSetCollapsed: { [weak self] serviceID, collapsed in
                        self?.emitTranslateEvent(
                            kind: "set_service_collapsed",
                            text: "",
                            sourceLang: "",
                            targetLang: "",
                            serviceID: serviceID,
                            strategy: collapsed ? "collapsed" : "expanded"
                        )
                    },
                    onToggleCollapse: { [weak self] in
                        self?.resizePanelForCurrentContent()
                    }
                )
                sectionCardMap[section.id] = created
                card = created
            }
            resultStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: resultStack.widthAnchor).isActive = true
        }
        applyResultSectionsVisibility()
        resizePanelForCurrentContent()
    }

    func toggleImage() {
        showImage.toggle()
        defaults.set(showImage, forKey: Self.showImageKey)
        applyImagePaneVisibility(resizePanel: true)
    }

    func toggleSmartParagraph() {
        smartParagraph.toggle()
        defaults.set(smartParagraph, forKey: Self.smartParagraphKey)
        applySmartParagraphAppearance()
        if let result = lastResult {
            textView.string = smartParagraph ? result.paragraphText : result.rawText
            textView.scrollToBeginningOfDocument(nil)
            updateStatsAndLink()
        }
    }

    func hide() {
        SpeechPlayer.shared.stop()
        let wasVisible = panel.isVisible
        let closingSessionID = currentSessionID
        removeDismissMonitors()
        dropdown.dismiss()
        panel.orderOut(nil)
        currentSessionID = ""
        currentHistoryID = ""
        currentSessionID = ""
        currentHistoryID = ""
        isStarred = false
        detectedLang = ""
        applyStarAppearance()
        applyDetectedLangPill()
        isLoading = false
        loadingSpinner.stopAnimation(nil)
        loadingOverlay.isHidden = true
        image = nil
        preview.image = nil
        lastResult = nil
        retry = nil
        clearStatus?.cancel()
        clearStatus = nil
        textView.string = ""
        textView.textColor = .labelColor
        statusLabel.stringValue = ""
        updateStatsAndLink()
        setResultSections([])
        applyModeVisibility()
        if wasVisible && !closingSessionID.isEmpty {
            onTranslateEvent?(TranslateEvent(
                kind: "panel_closed",
                sessionID: closingSessionID,
                text: "",
                sourceLang: "",
                targetLang: "",
                historyID: "",
                serviceID: "",
                strategy: ""
            ))
        }
    }

    // MARK: - Private Helpers

    private func emitTranslateEvent(
        kind: String,
        text: String,
        sourceLang: String,
        targetLang: String,
        serviceID: String = "",
        strategy: String = ""
    ) {
        onTranslateEvent?(TranslateEvent(
            kind: kind,
            sessionID: currentSessionID,
            text: text,
            sourceLang: sourceLang,
            targetLang: targetLang,
            historyID: currentHistoryID,
            serviceID: serviceID,
            strategy: strategy
        ))
    }

    private func rebuildPinnedBarIcons(_ pinnedSections: [TextPanelResultSection]) {
        for view in pinnedBarStack.arrangedSubviews {
            pinnedBarStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        pinnedBarStack.isHidden = pinnedSections.isEmpty
        for section in pinnedSections {
            let style = ServiceBadgeStyle.resolve(for: section.id)
            let btn = PanelIconButton()
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            btn.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: section.title)?.withSymbolConfiguration(cfg)
            btn.useIconOnlyActive = true
            btn.isActiveState = true
            btn.activeTint = style.color
            btn.toolTip = "点击使用 \(section.title) 翻译"
            btn.setAccessibilityLabel(section.title)
            btn.identifier = NSUserInterfaceItemIdentifier(section.id)
            btn.target = self
            btn.action = #selector(pinnedBarIconClicked(_:))
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 24),
                btn.heightAnchor.constraint(equalToConstant: 24)
            ])
            pinnedBarStack.addArrangedSubview(btn)
        }
    }

    @objc private func pinnedBarIconClicked(_ sender: NSButton) {
        guard let serviceID = sender.identifier?.rawValue, !serviceID.isEmpty else { return }
        emitTranslateEvent(
            kind: "trigger_service",
            text: textView.string,
            sourceLang: currentSourceLang,
            targetLang: currentTargetLang,
            serviceID: serviceID
        )
    }

    private func applyStarAppearance() {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        starButton.image = NSImage(systemSymbolName: isStarred ? "star.fill" : "star", accessibilityDescription: "收藏")?.withSymbolConfiguration(cfg)
        starButton.isActiveState = isStarred
        starButton.setAccessibilityValue(isStarred)
    }

    private func applyDetectedLangPill() {
        let trimmed = detectedLang.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            detectedLangPill.isHidden = true
            detectedLangLabel.stringValue = ""
        } else {
            let attr = NSMutableAttributedString(
                string: "识别为 ",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
            attr.append(NSAttributedString(
                string: Self.languageDisplayName(for: trimmed),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.systemBlue
                ]
            ))
            detectedLangLabel.attributedStringValue = attr
            detectedLangPill.isHidden = false
        }
    }

    private func adjustFontSize(delta: CGFloat) {
        let next = min(20, max(11, fontSize + delta))
        guard next != fontSize else { return }
        fontSize = next
        applyFontSize()
        emitTranslateEvent(kind: "font_size_changed", text: "", sourceLang: "", targetLang: "", strategy: "\(Int(fontSize))")
    }

    private func resetFontSize() {
        guard fontSize != 13 else { return }
        fontSize = 13
        applyFontSize()
        emitTranslateEvent(kind: "font_size_changed", text: "", sourceLang: "", targetLang: "", strategy: "13")
    }

    private func applyFontSize() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        textView.font = font
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
        inputPlaceholderLabel.font = font
        for card in sectionCardMap.values {
            card.setFontSize(fontSize)
        }
        resizePanelForCurrentContent()
    }

    private func applyModeVisibility() {
        let isOCR = (mode == .ocr)
        (panel.contentView as? PanelSurfaceView)?.translateCharcoalMode = true
        titleGroup.isHidden = true
        translatePinButton.isHidden = false
        starButton.isHidden = false
        pinButton.isHidden = true
        screenshotTranslateButton.isHidden = isOCR

        toolbar.isHidden = true
        languageBar.isHidden = isOCR
        inputInlineBar.isHidden = false
        resultDivider.isHidden = true
        updateInputPlaceholderVisibility()

        inlineProcessButton.isHidden = !isOCR
        inlineOCRPill.isHidden = !isOCR
        inlineMetaLabel.isHidden = !isOCR
        inlineTranslateButton.isHidden = !isOCR
        inputClearButton.isHidden = isOCR || textView.string.isEmpty
        if isOCR {
            detectedLangPill.isHidden = true
        } else {
            applyDetectedLangPill()
        }

        scrollBottomToContainer?.isActive = false
        scrollBottomToInlineBar?.isActive = true

        sourceBottomToToolbar?.isActive = false
        if isOCR {
            sourceBottomToLangBar?.isActive = false
            sourceBottomToContent?.isActive = true
        } else {
            sourceBottomToContent?.isActive = false
            sourceBottomToLangBar?.isActive = true
        }

        textContainer.fillColorProvider = {
            let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor.white.withAlphaComponent(0.065) : NSColor.black.withAlphaComponent(0.045)
        }
        textContainer.borderColorProvider = { .clear }
        textContainer.refreshColors()
        languageBar.refreshColors()

        let hasImage = (image != nil)
        imageToggleButton.isHidden = !(isOCR && hasImage)
        rescanButton.isHidden = !(isOCR && hasImage)
        smartParagraphButton.isHidden = (lastResult == nil)
    }

    private func applyLanguageTitles() {
        let srcName = Self.sourceLanguages.first(where: { $0.code == currentSourceLang })?.name ?? currentSourceLang
        let tgtName = Self.targetLanguages.first(where: { $0.code == currentTargetLang })?.name ?? currentTargetLang
        sourceLangButton.configure(title: srcName, symbol: "chevron.down", trailing: true, symbolSize: 8.5, weight: .semibold)
        targetLangButton.configure(title: tgtName, symbol: "chevron.down", trailing: true, symbolSize: 8.5, weight: .semibold)
    }

    private func copyPlainText(_ text: String) {
        board.clearContents()
        let ok = board.setString(text, forType: .string)
        showTransientStatus(ok ? "已拷贝" : "拷贝失败", isError: !ok)
    }

    private func applyImagePaneVisibility(resizePanel: Bool) {
        imageContainer.isHidden = !showImage
        imageToggleButton.isActiveState = showImage
        imageToggleButton.setAccessibilityValue(showImage)
        guard resizePanel else { return }
        let targetWidth: CGFloat = showImage ? 760 : 500
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let newSize = NSSize(width: targetWidth, height: max(210, panel.frame.height))
        panel.setContentSize(newSize)
        panel.setFrameTopLeftPoint(topLeft)
        clampPanelToActiveScreen()
    }

    private func applySmartParagraphAppearance() {
        smartParagraphButton.isActiveToggle = smartParagraph
        smartParagraphButton.state = smartParagraph ? .on : .off
    }

    private func applyResultSectionsVisibility() {
        let isOCR = (mode == .ocr)
        toolbarBottomToResult?.isActive = false
        toolbarBottomToContent?.isActive = false
        if isOCR {
            langBarBottomToResult?.isActive = false
            langBarBottomToContent?.isActive = false
            resultSlotContainer.isHidden = true
            return
        }
        let hidden = resultSections.isEmpty
        resultSlotContainer.isHidden = hidden
        if hidden {
            langBarBottomToResult?.isActive = false
            langBarBottomToContent?.isActive = true
        } else {
            langBarBottomToContent?.isActive = false
            langBarBottomToResult?.isActive = true
        }
    }

    private func resizePanelForCurrentContent() {
        guard panel.isVisible else { return }
        resizeHeightForContent(textView.string)
    }

    private func targetWidth() -> CGFloat {
        showImage ? 760 : 500
    }

    private func targetHeight(for text: String, on screen: NSScreen? = nil) -> CGFloat {
        let lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        let wrappedEstimate = text.isEmpty ? 0 : max(lines, Int(ceil(Double(text.count) / 48.0)))
        var h = CGFloat(132 + wrappedEstimate * 22)
        if mode == .translate {
            h += 38 // languageBar + spacing
            if !resultSections.isEmpty {
                for section in resultSections {
                    let collapsed = sectionCardMap[section.id]?.isCollapsed ?? (section.collapsed || section.idle || (section.body.isEmpty && !section.isStreaming && !section.isError))
                    if collapsed {
                        h += 44
                    } else {
                        let bodyLines = section.body.isEmpty ? 1 : max(
                            section.body.components(separatedBy: .newlines).count,
                            Int(ceil(Double(section.body.count) / 46.0))
                        )
                        h += CGFloat(70 + bodyLines * 20)
                    }
                }
                h += 8
            }
            let maxVisible = (screen ?? activeScreen())?.visibleFrame.height ?? 900
            let maxAllowed = max(220, min(680, maxVisible * 0.90))
            return min(maxAllowed, max(220, h))
        }
        return min(460, max(210, h))
    }

    private func activeScreen() -> NSScreen? {
        panel.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func positionPanel(anchorRect: CGRect?, textForSizing: String) {
        let mouse = NSEvent.mouseLocation
        let screen: NSScreen?
        if let rect = anchorRect, !rect.isEmpty {
            screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main ?? NSScreen.screens.first
        } else {
            screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        }

        let size = NSSize(width: targetWidth(), height: targetHeight(for: textForSizing, on: screen))
        if panel.isVisible {
            let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            panel.setContentSize(size)
            panel.setFrameTopLeftPoint(topLeft)
            clampPanelToActiveScreen()
            return
        }

        let desiredTopLeft: NSPoint
        if let rect = anchorRect, !rect.isEmpty {
            let x = rect.midX - size.width / 2
            let visibleMinY = screen?.visibleFrame.minY ?? 0
            let belowTopY = rect.minY - 8
            if belowTopY - size.height >= visibleMinY {
                desiredTopLeft = NSPoint(x: x, y: belowTopY)
            } else {
                desiredTopLeft = NSPoint(x: x, y: rect.maxY + 8 + size.height)
            }
        } else if mode == .translate {
            let loc = isInputTranslateSession ? inputWindowLocation : selectionWindowLocation
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            switch loc {
            case "last":
                if let saved = lastTranslateOrigin {
                    desiredTopLeft = NSPoint(x: saved.x, y: saved.y + size.height)
                } else {
                    desiredTopLeft = NSPoint(x: visible.midX - size.width / 2, y: visible.midY + size.height / 2)
                }
            case "center":
                desiredTopLeft = NSPoint(x: visible.midX - size.width / 2, y: visible.midY + size.height / 2)
            default:
                desiredTopLeft = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - 24)
            }
        } else {
            desiredTopLeft = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - 24)
        }

        panel.setContentSize(size)
        if let visible = screen?.visibleFrame {
            let clamped = Self.clampedFrameTopLeft(desiredTopLeft, size: size, inside: visible)
            panel.setFrameTopLeftPoint(clamped)
        } else {
            panel.setFrameTopLeftPoint(desiredTopLeft)
        }
    }

    private func resizeHeightForContent(_ text: String) {
        let screen = activeScreen()
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let size = NSSize(width: max(panel.frame.width, targetWidth()), height: targetHeight(for: text, on: screen))
        if abs(size.height - panel.contentLayoutRect.height) < 1 && abs(size.width - panel.contentLayoutRect.width) < 1 {
            return
        }
        if let last = lastAppliedContentSize,
           abs(size.height - last.height) < 1 && abs(size.width - last.width) < 1,
           abs(size.height - panel.contentLayoutRect.height) < 1 && abs(size.width - panel.contentLayoutRect.width) < 1 {
            return
        }
        lastAppliedContentSize = size
        panel.setContentSize(size)
        if let visible = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(Self.clampedFrameTopLeft(topLeft, size: size, inside: visible))
        } else {
            panel.setFrameTopLeftPoint(topLeft)
        }
    }

    private func clampPanelToActiveScreen() {
        guard let visible = activeScreen()?.visibleFrame else { return }
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        panel.setFrameTopLeftPoint(Self.clampedFrameTopLeft(topLeft, size: panel.frame.size, inside: visible))
    }

    nonisolated static func clampedFrameTopLeft(_ point: NSPoint, size: NSSize, inside visible: NSRect) -> NSPoint {
        let margin: CGFloat = 12
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - size.width - margin)
        let x = min(max(point.x, minX), maxX)

        let minTopY = min(visible.maxY - margin, visible.minY + size.height + margin)
        let maxTopY = visible.maxY - margin
        let y = min(max(point.y, minTopY), maxTopY)
        return NSPoint(x: x, y: y)
    }

    private func updateStatsAndLink() {
        let s = textView.string
        let charCount = s.count
        let lineCount = s.isEmpty ? 0 : s.components(separatedBy: .newlines).count
        let stats = "\(charCount) 字 · \(lineCount) 行"
        statsLabel.stringValue = stats
        inlineMetaLabel.stringValue = stats
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        linkButton.isHidden = QRCode.webURL(trimmed) == nil
        inputClearButton.isHidden = (mode == .ocr || s.isEmpty)
        inputCopyButton.isHidden = s.isEmpty
        inputSpeakButton.isHidden = s.isEmpty
        updateInputPlaceholderVisibility()
    }

    private func updateInputPlaceholderVisibility() {
        let hasInput = !textView.string.isEmpty || textView.hasMarkedText()
        inputPlaceholderLabel.isHidden = !(mode == .translate && !hasInput)
    }

    private func showTransientStatus(_ text: String, isError: Bool = false) {
        let color: NSColor = isError ? .systemRed : .systemGreen
        statusLabel.textColor = color
        statusLabel.stringValue = text
        inlineStatusLabel.textColor = color
        inlineStatusLabel.stringValue = text
        inlineStatusLabel.isHidden = text.isEmpty
        clearStatus?.cancel()
        clearStatus = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                self?.statusLabel.stringValue = ""
                self?.inlineStatusLabel.stringValue = ""
                self?.inlineStatusLabel.isHidden = true
            }
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        textView.textColor = .labelColor
        updateStatsAndLink()
    }

    // MARK: - Actions

    @objc private func closeAction() {
        hide()
    }

    @objc private func toggleImageAction() {
        toggleImage()
    }

    func togglePin() {
        isPinned.toggle()
        panel.level = isPinned ? .popUpMenu : .floating
        if isPinned {
            panel.collectionBehavior = pinStaysInSpace ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        let img = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: "固定窗口")?.withSymbolConfiguration(cfg)
        for btn in [pinButton, translatePinButton] {
            btn.image = img
            btn.isActiveState = isPinned
            btn.setAccessibilityValue(isPinned)
        }
    }

    @objc private func toggleStarAction() {
        isStarred.toggle()
        applyStarAppearance()
        emitTranslateEvent(kind: "toggle_star", text: "", sourceLang: "", targetLang: "")
    }

    @objc private func screenshotTranslateAction() {
        let sid = currentSessionID
        if !isPinned {
            hide()
        }
        onTranslateEvent?(TranslateEvent(
            kind: "screenshot_translate",
            sessionID: sid,
            text: "",
            sourceLang: currentSourceLang,
            targetLang: currentTargetLang,
            historyID: currentHistoryID,
            serviceID: "",
            strategy: ""
        ))
    }

    @objc private func speakSourceTextAction() {
        guard !textView.string.isEmpty else { return }
        emitTranslateEvent(kind: "speak", text: textView.string, sourceLang: currentSourceLang, targetLang: "")
    }

    @objc private func copySourceTextAction() {
        guard !textView.string.isEmpty else { return }
        if mode == .ocr {
            copyFullText()
        } else {
            copyPlainText(textView.string)
        }
    }

    @objc private func clearSourceTextAction() {
        textView.string = ""
        textView.didChangeText()
        setResultSections([])
    }

    @objc private func togglePinAction(_ sender: PanelIconButton) {
        togglePin()
    }

    @objc private func historyAction(_ sender: NSButton) {
        let recent = Array(historyStore.load().prefix(15))
        var entries: [PanelDropdownMenu.Entry] = []
        if recent.isEmpty {
            entries.append(.header("暂无历史记录"))
        } else {
            for entry in recent {
                entries.append(.item(title: Self.historyPreview(for: entry), checked: false) { [weak self] in
                    self?.loadHistoryEntry(entry)
                })
            }
        }
        entries.append(.separator)
        entries.append(.item(title: "查看全部历史…", checked: false) { [weak self] in
            self?.openAllHistoryAction()
        })
        dropdown.toggle(entries: entries, anchor: sender)
    }

    private func openAllHistoryAction() {
        if !isPinned {
            hide()
        }
        NotificationCenter.default.post(name: Notification.Name("dev.sgaxun.tack.openTextHistory"), object: nil)
    }

    nonisolated static func historyPreview(for entry: TextHistoryEntry) -> String {
        let collapsed = entry.sourceText
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let prefix = entry.starred ? "★ " : ""
        let maxBodyLen = entry.starred ? 26 : 28
        if collapsed.count > maxBodyLen {
            return prefix + String(collapsed.prefix(maxBodyLen - 1)) + "…"
        }
        return prefix + collapsed
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.window === self.panel || self.dropdown.containsWindow(event.window) {
                return event
            }
            self.handleExternalDismiss()
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleExternalDismiss()
            }
        }

        let resignKey = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.dropdown.containsWindow(NSApp.keyWindow) {
                    return
                }
                self.handleExternalDismiss()
            }
        }

        let resignActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleExternalDismiss()
            }
        }

        let moved = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible, self.mode == .translate else { return }
                self.lastTranslateOrigin = self.panel.frame.origin
            }
        }

        windowObservers = [resignKey, resignActive, moved]
    }

    private func removeDismissMonitors() {
        if let m = localMouseMonitor {
            NSEvent.removeMonitor(m)
            localMouseMonitor = nil
        }
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        for obs in windowObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    @objc private func settingsAction(_ sender: NSButton) {
        let isAutoCopy = defaults.bool(forKey: Self.autoCopyKey)
        dropdown.toggle(
            entries: [
                .item(title: "自动拷贝", checked: isAutoCopy) { [weak self] in
                    self?.toggleAutoCopyAction()
                },
                .separator,
                .item(title: "识别设置…") { [weak self] in
                    self?.openTextSettingsAction()
                }
            ],
            anchor: sender
        )
    }

    private func openTextSettingsAction() {
        if !isPinned {
            hide()
        }
        NotificationCenter.default.post(name: Notification.Name("dev.sgaxun.tack.openTextSettings"), object: nil)
    }

    @objc private func toggleAutoCopyAction() {
        defaults.set(!defaults.bool(forKey: Self.autoCopyKey), forKey: Self.autoCopyKey)
    }

    @objc private func toggleSmartParagraphAction() {
        toggleSmartParagraph()
    }

    @objc private func processAction(_ sender: NSButton) {
        let transforms = [
            "去除换行符", "去除空白行", "去除空格", "首字母大写", "转成大写", "转成小写",
            "转成全角", "转成半角", "URL 编码", "URL 解码", "空格替换换行"
        ]
        var entries: [PanelDropdownMenu.Entry] = []
        if lastResult != nil {
            entries.append(.item(title: "智能分段", checked: smartParagraph) { [weak self] in
                self?.toggleSmartParagraph()
            })
            entries.append(.separator)
        }
        entries.append(contentsOf: transforms.map { name in
            .item(title: name) { [weak self] in
                self?.applyTransform(name)
            }
        })
        dropdown.toggle(entries: entries, anchor: sender)
    }

    private func applyTransform(_ name: String) {
        let s = textView.string
        switch name {
        case "去除换行符":
            textView.string = Self.removeNewlines(s)
        case "去除空白行":
            textView.string = s.split(whereSeparator: \.isNewline)
                .filter { !$0.allSatisfy(\.isWhitespace) }
                .joined(separator: "\n")
        case "去除空格":
            textView.string = s.replacingOccurrences(of: " ", with: "")
        case "首字母大写":
            textView.string = s.prefix(1).uppercased() + s.dropFirst()
        case "转成大写":
            textView.string = s.uppercased()
        case "转成小写":
            textView.string = s.lowercased()
        case "转成全角":
            textView.string = s.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? s
        case "转成半角":
            textView.string = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        case "URL 编码":
            textView.string = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
        case "URL 解码":
            textView.string = s.removingPercentEncoding ?? s
        case "空格替换换行":
            textView.string = s.replacingOccurrences(of: " ", with: "\n")
        default:
            return
        }
        textView.didChangeText()
    }

    @objc private func rescanAction() {
        if let image {
            retry?(image)
        }
    }

    @objc private func sourceLangAction(_ sender: NSButton) {
        let entries: [PanelDropdownMenu.Entry] = Self.sourceLanguages.map { lang in
            .item(title: lang.name, checked: currentSourceLang == lang.code) { [weak self] in
                guard let self, self.currentSourceLang != lang.code else { return }
                self.currentSourceLang = lang.code
                self.applyLanguageTitles()
                self.triggerTranslateRequestIfNonEmpty()
            }
        }
        dropdown.toggle(entries: entries, anchor: sender)
    }

    @objc private func targetLangAction(_ sender: NSButton) {
        let entries: [PanelDropdownMenu.Entry] = Self.targetLanguages.map { lang in
            .item(title: lang.name, checked: currentTargetLang == lang.code) { [weak self] in
                guard let self, self.currentTargetLang != lang.code else { return }
                self.currentTargetLang = lang.code
                self.defaults.set(lang.code, forKey: Self.targetLangKey)
                self.applyLanguageTitles()
                self.triggerTranslateRequestIfNonEmpty()
            }
        }
        dropdown.toggle(entries: entries, anchor: sender)
    }

    @objc private func swapLanguagesAction() {
        let oldSource = currentSourceLang
        let oldTarget = currentTargetLang
        if oldSource == "auto" {
            currentSourceLang = oldTarget == "auto" ? "en" : oldTarget
            currentTargetLang = oldTarget == "en" ? "zh-Hans" : "en"
        } else if oldTarget == "auto" {
            currentSourceLang = "auto"
            currentTargetLang = oldSource
        } else {
            currentSourceLang = oldTarget
            currentTargetLang = oldSource
        }
        defaults.set(currentTargetLang, forKey: Self.targetLangKey)
        applyLanguageTitles()
        triggerTranslateRequestIfNonEmpty()
    }

    @objc private func translateButtonAction() {
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            showTransientStatus("请输入要翻译的文本", isError: true)
            return
        }
        if mode == .ocr {
            let newSessionID = UUID().uuidString
            currentSessionID = newSessionID
            currentSourceLang = "auto"
            applyLanguageTitles()
            setMode(.translate)
            emitTranslateEvent(
                kind: "ocr_translate",
                text: textView.string,
                sourceLang: "auto",
                targetLang: currentTargetLang
            )
        } else {
            if currentSessionID.isEmpty {
                currentSessionID = UUID().uuidString
            }
            emitTranslateEvent(
                kind: "translate_request",
                text: textView.string,
                sourceLang: currentSourceLang,
                targetLang: currentTargetLang
            )
        }
    }

    private func submitTranslateFromKeyboard() {
        translateButtonAction()
    }

    private func triggerTranslateRequestIfNonEmpty() {
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if currentSessionID.isEmpty {
            currentSessionID = UUID().uuidString
        }
        emitTranslateEvent(
            kind: "translate_request",
            text: textView.string,
            sourceLang: currentSourceLang,
            targetLang: currentTargetLang
        )
    }

    @objc private func copyFullText() {
        copy(defaults.integer(forKey: Self.formatKey), statusMessage: "已拷贝")
    }

    private func copySelectionOrAll() {
        let range = textView.selectedRange()
        if panel.firstResponder === textView, range.length > 0 {
            let selected = (textView.string as NSString).substring(with: range)
            board.clearContents()
            let ok = board.setString(selected, forType: .string)
            showTransientStatus(ok ? "已拷贝" : "拷贝失败", isError: !ok)
        } else {
            copyFullText()
        }
    }

    @objc private func formatsAction(_ sender: NSButton) {
        var entries: [PanelDropdownMenu.Entry] = []
        if image != nil {
            entries.append(.item(title: "拷贝原图") { [weak self] in
                self?.copyOriginalImage()
            })
        }
        for index in 1..<QRText.formats.count {
            let name = QRText.formats[index]
            entries.append(.item(title: "拷贝为 " + name) { [weak self] in
                self?.copy(index, statusMessage: "已拷贝")
            })
        }
        entries.append(.separator)
        entries.append(.header("默认拷贝格式"))
        let currentDefault = defaults.integer(forKey: Self.formatKey)
        for (index, name) in QRText.formats.enumerated() {
            entries.append(.item(title: name, checked: currentDefault == index) { [weak self] in
                self?.defaults.set(index, forKey: Self.formatKey)
            })
        }
        dropdown.toggle(entries: entries, anchor: sender)
    }

    private func copy(_ formatIndex: Int, statusMessage: String) {
        board.clearContents()
        let formatted = QRText.format(textView.string, as: formatIndex)
        let ok = board.setString(formatted, forType: .string)
        showTransientStatus(ok ? statusMessage : "拷贝失败", isError: !ok)
    }

    private func copyOriginalImage() {
        guard let image else { return }
        let ok = ImageExporter.copy(image, to: board)
        showTransientStatus(ok ? "已拷贝原图" : "拷贝失败", isError: !ok)
    }

    @objc private func openLinkAction() {
        let trimmed = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = QRCode.webURL(trimmed) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Smart CJK-aware Newline Removal

    nonisolated static func removeNewlines(_ input: String) -> String {
        let lines = input
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return "" }
        var out = first
        for next in lines.dropFirst() {
            if let prevChar = out.last, let nextChar = next.first,
               isCJK(prevChar) || isCJK(nextChar) || prevChar == "-" {
                out += next
            } else {
                out += " " + next
            }
        }
        return out
    }

    nonisolated private static func isCJK(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF,   // CJK Unified Ideographs
                 0x3400...0x4DBF,   // CJK Extension A
                 0x3000...0x303F,   // CJK Symbols and Punctuation
                 0x3040...0x30FF,   // Hiragana & Katakana
                 0xAC00...0xD7AF,   // Hangul
                 0xFF00...0xFFEF:   // Fullwidth forms
                return true
            default:
                return false
            }
        }
    }

    // MARK: - Language & Identifier Helpers

    nonisolated static func languageDisplayName(for code: String) -> String {
        switch code {
        case "zh-Hans": return "简体中文"
        case "zh-Hant": return "繁體中文"
        case "en": return "英语"
        case "ja": return "日语"
        case "ko": return "韩语"
        case "fr": return "法语"
        case "de": return "德语"
        case "es": return "西班牙语"
        case "ru": return "俄语"
        default: return code
        }
    }

    nonisolated static func isShortEnglishIdentifierCandidate(_ body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else { return false }
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isASCIIAlpha = (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            let isSep = (v == 32 || v == 45 || v == 95) // space, '-', '_'
            if !isASCIIAlpha && !isSep {
                return false
            }
        }
        let words = identifierWords(trimmed)
        return words.count >= 1 && words.count <= 6
    }

    nonisolated static func toCamelCase(_ body: String) -> String {
        let words = identifierWords(body)
        guard let first = words.first else { return "" }
        let head = first.lowercased()
        let tail = words.dropFirst().map { word -> String in
            let lower = word.lowercased()
            return lower.prefix(1).uppercased() + lower.dropFirst()
        }
        return ([head] + tail).joined()
    }

    nonisolated static func toSnakeCase(_ body: String) -> String {
        identifierWords(body).map { $0.lowercased() }.joined(separator: "_")
    }

    nonisolated private static func identifierWords(_ body: String) -> [String] {
        body
            .components(separatedBy: CharacterSet(charactersIn: " -_\t\r\n"))
            .filter { !$0.isEmpty }
    }
}
