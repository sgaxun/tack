import AppKit
import Vision

enum QRCode {
    static func decode(_ image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .microQR]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).sorted {
            $0.boundingBox.midY > $1.boundingBox.midY
        }.compactMap(\.payloadStringValue)
    }

    static func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value, encodingInvalidCharacters: false),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

enum QRText {
    static let formats = ["原始文本", "小驼峰", "下划线", "大驼峰", "全大写下划线", "短横线"]

    static func format(_ text: String, as index: Int) -> String {
        guard index != 0 else { return text }
        let words = text.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
        guard let first = words.first else { return text }
        switch index {
        case 1: return first + words.dropFirst().map(\.capitalized).joined()
        case 2: return words.joined(separator: "_")
        case 3: return words.map(\.capitalized).joined()
        case 4: return words.joined(separator: "_").uppercased()
        case 5: return words.joined(separator: "-")
        default: return text
        }
    }
}

private final class QRPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 &&
            (firstResponder as? NSTextView)?.hasMarkedText() != true {
            cancelOperation(nil)
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class QRResults: NSObject, NSTextViewDelegate {
    enum Mode { case qr, ocr }
    private let panel = QRPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 301),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let heading = NSTextField(labelWithString: "二维码识别")
    private let picker = NSPopUpButton()
    private let preview = NSImageView()
    private let text = NSTextView()
    private let scroll = NSScrollView()
    private let link = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let board: NSPasteboard
    private let defaults: UserDefaults
    private var mode: Mode = .qr
    private var values: [String] = []
    private var image: CGImage?
    private var retry: ((CGImage) -> Void)?
    private var clearStatus: Task<Void, Never>?
    private var autoKey: String { mode == .ocr ? "capture.ocr.autoCopy" : "capture.qr.autoCopy" }
    private var formatKey: String { mode == .ocr ? "capture.ocr.copyFormat" : "capture.qr.copyFormat" }

    init(board: NSPasteboard = .general, defaults: UserDefaults = .standard) {
        self.board = board
        self.defaults = defaults
        super.init()
        panel.title = "二维码识别"
        panel.onCancel = { [weak self] in self?.hide() }
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let content = NSVisualEffectView(frame: panel.frame)
        content.material = .popover
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 16
        content.layer?.masksToBounds = true
        panel.contentView = content
        heading.font = .systemFont(ofSize: 16, weight: .medium)
        heading.frame = NSRect(x: 16, y: 270, width: 120, height: 22)
        heading.autoresizingMask = .minYMargin
        content.addSubview(heading)
        picker.frame = NSRect(x: 126, y: 268, width: 174, height: 26)
        picker.autoresizingMask = .minYMargin
        picker.target = self
        picker.action = #selector(selectResult)
        content.addSubview(picker)
        func icon(_ symbol: String, _ title: String, _ x: CGFloat, _ action: Selector, top: Bool = false) {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
                                  target: self, action: action)
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.isBordered = false
            button.frame = NSRect(x: x, y: top ? 267 : 16, width: 28, height: 28)
            button.autoresizingMask = top ? .minYMargin : .maxYMargin
            content.addSubview(button)
        }
        icon("gearshape", "识别设置", 318, #selector(settings(_:)), top: true)
        icon("pin.fill", "固定窗口", 352, #selector(togglePin(_:)), top: true)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.cornerRadius = 8
        preview.layer?.masksToBounds = true
        preview.setAccessibilityLabel("识别原图")
        content.addSubview(preview)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.drawsBackground = false
        text.isEditable = true
        text.isRichText = false
        text.isVerticallyResizable = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 0, height: 2)
        text.font = .systemFont(ofSize: 14)
        text.delegate = self
        scroll.documentView = text
        content.addSubview(scroll)
        status.frame = NSRect(x: 16, y: 20, width: 102, height: 20)
        status.textColor = .systemGreen
        content.addSubview(status)
        link.title = "打开链接"
        link.bezelStyle = .rounded
        link.target = self
        link.action = #selector(openLink)
        link.frame = NSRect(x: 119, y: 14, width: 98, height: 32)
        content.addSubview(link)
        icon("paintbrush", "文本处理", 246, #selector(process(_:)))
        icon("arrow.clockwise", "重新识别", 282, #selector(rescan))
        let copy = NSButton(title: "拷贝", target: self, action: #selector(copyValue))
        copy.isBordered = false
        copy.frame = NSRect(x: 318, y: 16, width: 36, height: 28)
        copy.keyEquivalent = "c"
        copy.keyEquivalentModifierMask = [.command, .shift]
        let arrow = NSButton(image: NSImage(systemSymbolName: "arrowtriangle.down.fill", accessibilityDescription: "拷贝格式") ?? NSImage(),
                             target: self, action: #selector(formats(_:)))
        arrow.frame = NSRect(x: 354, y: 16, width: 20, height: 28)
        arrow.isBordered = false
        let background = NSView(frame: NSRect(x: 318, y: 16, width: 56, height: 28))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
        background.layer?.cornerRadius = 8
        [background, copy, arrow].forEach { content.addSubview($0) }
    }

    func show(_ results: [String], mode: Mode = .qr, image: CGImage, retry: @escaping (CGImage) -> Void) {
        guard !results.isEmpty else { hide(); return }
        self.mode = mode
        let titleText = mode == .ocr ? "文字识别 (OCR)" : "二维码识别"
        panel.title = titleText
        heading.stringValue = titleText
        self.image = image
        self.retry = retry
        values = results
        status.stringValue = ""
        preview.image = NSImage(cgImage: image, size: .zero)
        picker.removeAllItems()
        for i in results.indices { picker.addItem(withTitle: "\(mode == .ocr ? "文本" : "二维码") \(i + 1) / \(results.count)") }
        picker.selectItem(at: 0)
        picker.isHidden = results.count < 2
        let height = min(214, max(48, ceil(358 * CGFloat(image.height) / CGFloat(image.width))))
        let scrollHeight: CGFloat = mode == .ocr ? 92 : 30
        let top = panel.frame.maxY
        panel.setContentSize(NSSize(width: 390, height: height + scrollHeight + 99))
        preview.frame = NSRect(x: 16, y: scrollHeight + 59, width: 358, height: height)
        scroll.frame = NSRect(x: 15, y: 48, width: 360, height: scrollHeight)
        text.frame = NSRect(origin: .zero, size: scroll.contentSize)
        selectResult()
        if panel.isVisible {
            panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top))
        } else if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - 12))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        if results.count == 1 && defaults.bool(forKey: autoKey) { copyValue() }
    }

    var isVisible: Bool { panel.isVisible }
    var isPinned: Bool { panel.level == .popUpMenu }

    func hide() {
        panel.orderOut(nil)
        image = nil
        retry = nil
        preview.image = nil
        values = []
        picker.removeAllItems()
        text.string = ""
        clearStatus?.cancel()
    }

    @objc private func selectResult() {
        guard values.indices.contains(picker.indexOfSelectedItem) else { return }
        text.string = values[picker.indexOfSelectedItem]
        text.scrollToBeginningOfDocument(nil)
        link.isHidden = QRCode.webURL(text.string) == nil
    }

    func textDidChange(_ notification: Notification) {
        link.isHidden = QRCode.webURL(text.string) == nil
        if values.indices.contains(picker.indexOfSelectedItem) { values[picker.indexOfSelectedItem] = text.string }
    }

    @objc private func togglePin(_ sender: NSButton) {
        let pinned = panel.level != .popUpMenu
        panel.level = pinned ? .popUpMenu : .floating
        sender.contentTintColor = pinned ? .systemGreen : .secondaryLabelColor
        sender.setAccessibilityValue(pinned)
    }

    @objc private func settings(_ sender: NSButton) {
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "自动拷贝", action: #selector(toggleCopy), keyEquivalent: "")
        item.target = self
        item.state = defaults.bool(forKey: autoKey) ? .on : .off
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func toggleCopy() { defaults.set(!defaults.bool(forKey: autoKey), forKey: autoKey) }

    @objc private func formats(_ sender: NSButton) {
        let menu = NSMenu()
        for mode in [false, true] {
            if mode {
                menu.addItem(.separator())
                menu.addItem(withTitle: "默认拷贝格式", action: nil, keyEquivalent: "")
            }
            for (index, name) in QRText.formats.enumerated() where mode || index != 0 {
                let title = index == 0 ? name : "拷贝为 " + name
                let item = menu.addItem(withTitle: title, action: #selector(formatPicked(_:)), keyEquivalent: "")
                item.tag = index
                item.representedObject = mode
                item.target = self
                if mode && defaults.integer(forKey: formatKey) == index { item.state = .on }
            }
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func formatPicked(_ sender: NSMenuItem) {
        if sender.representedObject as? Bool == true { defaults.set(sender.tag, forKey: formatKey) }
        else { copy(sender.tag) }
    }

    @objc private func process(_ sender: NSButton) {
        let menu = NSMenu()
        for name in ["去除换行符", "去除空白行", "去除空格", "首字母大写", "转成大写", "转成小写",
                     "转成全角", "转成半角", "URL 编码", "URL 解码", "空格替换换行"] {
            menu.addItem(withTitle: name, action: #selector(transform(_:)), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func transform(_ item: NSMenuItem) {
        let s = text.string
        switch item.title {
        case "去除换行符": text.string = s.components(separatedBy: .newlines).joined()
        case "去除空白行": text.string = s.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        case "去除空格": text.string = s.replacingOccurrences(of: " ", with: "")
        case "首字母大写": text.string = s.prefix(1).uppercased() + s.dropFirst()
        case "转成大写": text.string = s.uppercased()
        case "转成小写": text.string = s.lowercased()
        case "转成全角": text.string = s.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? s
        case "转成半角": text.string = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        case "URL 编码": text.string = s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
        case "URL 解码": text.string = s.removingPercentEncoding ?? s
        case "空格替换换行": text.string = s.replacingOccurrences(of: " ", with: "\n")
        default: return
        }
        text.didChangeText()
    }

    @objc private func rescan() { if let image { retry?(image) } }
    @objc private func copyValue() { copy(defaults.integer(forKey: formatKey)) }

    private func copy(_ index: Int) {
        board.clearContents()
        let ok = board.setString(QRText.format(text.string, as: index), forType: .string)
        status.stringValue = ok ? "已拷贝" : "拷贝失败"
        clearStatus?.cancel()
        clearStatus = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { self?.status.stringValue = "" }
        }
    }

    @objc private func openLink() {
        if let url = QRCode.webURL(text.string) { NSWorkspace.shared.open(url) }
    }
}
