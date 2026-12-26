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
}

private enum PanelTheme {
    static let skyBlue = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0) // #38BDF8
    static let primaryFill = NSColor(srgbRed: 0.055, green: 0.647, blue: 0.914, alpha: 1.0) // #0EA5E9
    static let primaryHover = NSColor(srgbRed: 0.02, green: 0.56, blue: 0.83, alpha: 1.0)
}

private final class UnifiedTextPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onCancel: (() -> Void)?
    var onCopySelectionOrAll: (() -> Void)?
    var onCopyAll: (() -> Void)?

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
        }
        super.sendEvent(event)
    }
}

private final class PanelSurfaceView: NSVisualEffectView {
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
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        }
    }
}

private final class HairlineBoxView: NSView {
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
            layer?.borderWidth = 1
            layer?.borderColor = borderColorProvider().cgColor
        }
    }
}

private final class PanelIconButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { refreshAppearance() } }
    var isActiveState = false { didSet { refreshAppearance() } }
    var activeTint: NSColor = PanelTheme.skyBlue { didSet { refreshAppearance() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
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
                layer?.backgroundColor = activeTint.withAlphaComponent(isHovered ? 0.22 : 0.14).cgColor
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

    var symbolName: String?
    var symbolPointSize: CGFloat = 10.5
    var symbolWeight: NSFont.Weight = .medium
    var trailingSymbol = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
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

@MainActor
final class TextPanel: NSObject, NSTextViewDelegate {
    static let autoCopyKey = "tack.capture.qr.autoCopy"
    static let formatKey = "tack.capture.qr.format"
    static let showImageKey = "tack.capture.ocr.showImage"
    static let smartParagraphKey = "tack.capture.ocr.smartParagraph"

    private let panel = UnifiedTextPanel(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 240),
        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    private let heading = NSTextField(labelWithString: "文字识别")
    private let ocrBadgeView = HairlineBoxView()
    private let ocrBadgeLabel = NSTextField(labelWithString: "OCR")
    private let historyButton = PanelIconButton()
    private let imageToggleButton = PanelIconButton()
    private let pinButton = PanelIconButton()
    private let settingsButton = PanelIconButton()
    private let closeButton = PanelIconButton()

    private let sourceSplitStack = NSStackView()
    private let imageContainer = HairlineBoxView()
    private let preview = ClickableImageView()
    private let textContainer = HairlineBoxView()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private let loadingOverlay = NSView()
    private let loadingSpinner = NSProgressIndicator()
    private let loadingLabel = NSTextField(labelWithString: "正在识别文字…")

    private let statsLabel = NSTextField(labelWithString: "0 字 · 0 行")
    private let statusLabel = NSTextField(labelWithString: "")
    private let linkButton = PanelPillButton()
    private let smartParagraphButton = PanelPillButton()
    private let processButton = PanelPillButton()
    private let rescanButton = PanelIconButton()
    private let copySplitView = PrimarySplitCopyView()

    private let resultSlotContainer = NSView()
    private let resultDivider = NSBox()
    private let resultStack = NSStackView()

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

    private var image: CGImage?
    private var lastResult: OCRRecognitionResult?
    private var retry: ((CGImage) -> Void)?
    private var clearStatus: Task<Void, Never>?
    private let dropdown = PanelDropdownMenu()
    private nonisolated(unsafe) var localMouseMonitor: Any?
    private nonisolated(unsafe) var globalMouseMonitor: Any?
    private nonisolated(unsafe) var windowObservers: [NSObjectProtocol] = []

    var isVisible: Bool { panel.isVisible }
    var currentText: String { textView.string }
    var statsText: String { statsLabel.stringValue }
    var statusText: String { statusLabel.stringValue }
    var hasImageReference: Bool { image != nil || preview.image != nil }
    var isResultSlotVisible: Bool { !resultSlotContainer.isHidden }
    var panelFrame: NSRect { panel.frame }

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
        super.init()
        configurePanel()
        configureLayout()
        applyImagePaneVisibility(resizePanel: false)
        applySmartParagraphAppearance()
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
        let headerBar = NSView()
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

        let titleGroup = NSStackView(views: [heading, ocrBadgeView])
        titleGroup.orientation = .horizontal
        titleGroup.spacing = 6
        titleGroup.alignment = .centerY
        titleGroup.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(titleGroup)

        configureIconButton(historyButton, symbol: "clock.arrow.circlepath", title: "历史记录", action: #selector(historyAction(_:)))
        configureIconButton(imageToggleButton, symbol: "photo", title: "显示/隐藏原图", action: #selector(toggleImageAction))
        configureIconButton(pinButton, symbol: "pin", title: "固定窗口", action: #selector(togglePinAction(_:)))
        configureIconButton(settingsButton, symbol: "gearshape", title: "设置", action: #selector(settingsAction(_:)))
        configureIconButton(closeButton, symbol: "xmark", title: "关闭", action: #selector(closeAction))

        let headerButtons = NSStackView(views: [historyButton, imageToggleButton, pinButton, settingsButton, closeButton])
        headerButtons.orientation = .horizontal
        headerButtons.spacing = 4
        headerButtons.translatesAutoresizingMaskIntoConstraints = false
        headerBar.addSubview(headerButtons)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            headerBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            headerBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            headerBar.heightAnchor.constraint(equalToConstant: 28),
            titleGroup.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            titleGroup.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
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
        imageContainer.fillColorProvider = { NSColor.labelColor.withAlphaComponent(0.05) }
        imageContainer.borderColorProvider = { NSColor.separatorColor.withAlphaComponent(0.6) }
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
        scroll.documentView = textView
        textContainer.addSubview(scroll)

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
            scroll.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor),

            loadingOverlay.topAnchor.constraint(equalTo: textContainer.topAnchor),
            loadingOverlay.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            loadingOverlay.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),
            loadingOverlay.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor),
            loadingStack.centerXAnchor.constraint(equalTo: loadingOverlay.centerXAnchor),
            loadingStack.centerYAnchor.constraint(equalTo: loadingOverlay.centerYAnchor)
        ])

        sourceSplitStack.addArrangedSubview(imageContainer)
        sourceSplitStack.addArrangedSubview(textContainer)

        NSLayoutConstraint.activate([
            imageContainer.heightAnchor.constraint(equalTo: sourceSplitStack.heightAnchor),
            textContainer.heightAnchor.constraint(equalTo: sourceSplitStack.heightAnchor),
            textContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 96)
        ])

        // 3. Source Toolbar
        let toolbar = NSView()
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

        configureIconButton(rescanButton, symbol: "arrow.clockwise", title: "重新识别", action: #selector(rescanAction), pointSize: 12)

        copySplitView.copyButton.target = self
        copySplitView.copyButton.action = #selector(copyFullText)
        copySplitView.formatButton.target = self
        copySplitView.formatButton.action = #selector(formatsAction(_:))

        let rightToolbar = NSStackView(views: [smartParagraphButton, processButton, rescanButton, copySplitView])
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

            resultStack.topAnchor.constraint(equalTo: resultDivider.bottomAnchor, constant: 10),
            resultStack.leadingAnchor.constraint(equalTo: resultSlotContainer.leadingAnchor),
            resultStack.trailingAnchor.constraint(equalTo: resultSlotContainer.trailingAnchor),
            resultStack.bottomAnchor.constraint(equalTo: resultSlotContainer.bottomAnchor),

            resultSlotContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            resultSlotContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            resultSlotContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            sourceSplitStack.topAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: 10),
            sourceSplitStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            sourceSplitStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            sourceSplitStack.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -10)
        ])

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
        panel.title = isOCR ? "文字识别 (OCR)" : "翻译"
        heading.stringValue = isOCR ? "文字识别" : "翻译"
        ocrBadgeView.isHidden = !isOCR
        applyResultSectionsVisibility()
    }

    func showLoading(image: CGImage, anchorRect: CGRect? = nil, retry: @escaping (CGImage) -> Void) {
        dropdown.dismiss()
        self.image = image
        self.retry = retry
        self.lastResult = nil
        preview.image = NSImage(cgImage: image, size: .zero)
        textView.string = ""
        textView.textColor = .labelColor
        statusLabel.stringValue = ""
        clearStatus?.cancel()
        updateStatsAndLink()

        isLoading = true
        loadingOverlay.isHidden = false
        loadingSpinner.startAnimation(nil)

        positionPanel(anchorRect: anchorRect, textForSizing: "")
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        installDismissMonitors()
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
            panel.makeKeyAndOrderFront(nil)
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
            panel.makeKeyAndOrderFront(nil)
        } else {
            resizeHeightForContent(resolved)
        }
        panel.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        installDismissMonitors()
    }

    func handleExternalDismiss() {
        guard isVisible, !isPinned, !isLoading else { return }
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
        resultSections = sections
        for view in resultStack.arrangedSubviews {
            resultStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for section in sections {
            let card = makeSectionCard(section)
            resultStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: resultStack.widthAnchor).isActive = true
        }
        applyResultSectionsVisibility()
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
        removeDismissMonitors()
        dropdown.dismiss()
        panel.orderOut(nil)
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
    }

    // MARK: - Private Helpers

    private func makeSectionCard(_ section: TextPanelResultSection) -> NSView {
        let card = HairlineBoxView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.fillColorProvider = {
            section.isError ? NSColor.systemRed.withAlphaComponent(0.08) : NSColor.labelColor.withAlphaComponent(0.05)
        }
        card.borderColorProvider = { NSColor.separatorColor.withAlphaComponent(0.5) }
        card.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: section.title + (section.isStreaming ? " …" : ""))
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = section.isError ? .systemRed : .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let body = NSTextField(wrappingLabelWithString: section.body)
        body.font = .systemFont(ofSize: 13)
        body.textColor = section.isError ? .systemRed : .labelColor
        body.isSelectable = true
        body.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(title)
        card.addSubview(body)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        ])
        return card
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
        let hidden = resultSections.isEmpty
        resultSlotContainer.isHidden = hidden
        if hidden {
            toolbarBottomToResult?.isActive = false
            toolbarBottomToContent?.isActive = true
        } else {
            toolbarBottomToContent?.isActive = false
            toolbarBottomToResult?.isActive = true
        }
    }

    private func targetWidth() -> CGFloat {
        showImage ? 760 : 500
    }

    private func targetHeight(for text: String) -> CGFloat {
        let lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        let wrappedEstimate = text.isEmpty ? 0 : max(lines, Int(ceil(Double(text.count) / 48.0)))
        let h = CGFloat(132 + wrappedEstimate * 22)
        return min(460, max(210, h))
    }

    private func positionPanel(anchorRect: CGRect?, textForSizing: String) {
        let size = NSSize(width: targetWidth(), height: targetHeight(for: textForSizing))
        if panel.isVisible {
            let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            panel.setContentSize(size)
            panel.setFrameTopLeftPoint(topLeft)
            clampPanelToActiveScreen()
            return
        }

        let mouse = NSEvent.mouseLocation
        let screen: NSScreen?
        let desiredTopLeft: NSPoint
        if let rect = anchorRect, !rect.isEmpty {
            screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main ?? NSScreen.screens.first
            let x = rect.midX - size.width / 2
            let visibleMinY = screen?.visibleFrame.minY ?? 0
            let belowTopY = rect.minY - 8
            if belowTopY - size.height >= visibleMinY {
                desiredTopLeft = NSPoint(x: x, y: belowTopY)
            } else {
                desiredTopLeft = NSPoint(x: x, y: rect.maxY + 8 + size.height)
            }
        } else {
            screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
            desiredTopLeft = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - 24)
        }

        panel.setContentSize(size)
        if let visible = screen?.visibleFrame {
            let clamped = clampTopLeft(desiredTopLeft, size: size, inside: visible)
            panel.setFrameTopLeftPoint(clamped)
        } else {
            panel.setFrameTopLeftPoint(desiredTopLeft)
        }
    }

    private func resizeHeightForContent(_ text: String) {
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let size = NSSize(width: max(panel.frame.width, targetWidth()), height: targetHeight(for: text))
        panel.setContentSize(size)
        panel.setFrameTopLeftPoint(topLeft)
        clampPanelToActiveScreen()
    }

    private func clampPanelToActiveScreen() {
        guard let visible = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        panel.setFrameTopLeftPoint(clampTopLeft(topLeft, size: panel.frame.size, inside: visible))
    }

    private func clampTopLeft(_ point: NSPoint, size: NSSize, inside visible: NSRect) -> NSPoint {
        let minX = visible.minX + 8
        let maxX = max(minX, visible.maxX - size.width - 8)
        let x = min(max(point.x, minX), maxX)

        let minTopY = min(visible.maxY - 8, visible.minY + size.height + 8)
        let maxTopY = visible.maxY - 8
        let y = min(max(point.y, minTopY), maxTopY)
        return NSPoint(x: x, y: y)
    }

    private func updateStatsAndLink() {
        let s = textView.string
        let charCount = s.count
        let lineCount = s.isEmpty ? 0 : s.components(separatedBy: .newlines).count
        statsLabel.stringValue = "\(charCount) 字 · \(lineCount) 行"
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        linkButton.isHidden = QRCode.webURL(trimmed) == nil
    }

    private func showTransientStatus(_ text: String, isError: Bool = false) {
        statusLabel.textColor = isError ? .systemRed : .systemGreen
        statusLabel.stringValue = text
        clearStatus?.cancel()
        clearStatus = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled {
                self?.statusLabel.stringValue = ""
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
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        pinButton.image = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: "固定窗口")?.withSymbolConfiguration(cfg)
        pinButton.isActiveState = isPinned
        pinButton.setAccessibilityValue(isPinned)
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

        windowObservers = [resignKey, resignActive]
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
        let entries: [PanelDropdownMenu.Entry] = transforms.map { name in
            .item(title: name) { [weak self] in
                self?.applyTransform(name)
            }
        }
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
}
