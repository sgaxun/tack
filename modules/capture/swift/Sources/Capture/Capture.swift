import AppKit
import UniformTypeIdentifiers

@MainActor
func makeService() -> any Service { CaptureService() }

@MainActor
final class CaptureService: Service {
    private let selection = SelectionSession()
    private let scroll = ScrollCapture()
    private let shelf = ShelfManager()
    private let pins = PinManager()
    private lazy var results = QRResults()
    private lazy var textPanel: TextPanel = {
        let panel = TextPanel()
        panel.onTranslateEvent = { [weak self] event in
            self?.translateHandler?(event)
        }
        return panel
    }()
    private var translateHandler: (@Sendable (TranslateEvent) -> Void)?
    private var pendingScreenshotTranslate = false
    private var options: Options?
    private var scanning: Task<Void, Never>?
    private var stopped = false
    private lazy var captureSound = NSSound(named: "Tink")
    private var active = false {
        didSet {
            guard active != oldValue else { return }
            if !active { shelf.suspend(false) }
            NotificationCenter.default.post(name: .init("dev.sgaxun.tack.capture.active"), object: active)
        }
    }

    init() {
        selection.onCovered = { [weak self] in self?.shelf.coveredBySelection() }
        selection.onAction = { [weak self] action, image, rect, document in
            self?.selected(action, image: image, rect: rect, document: document)
        }
        shelf.onAction = { [weak self] action, image, document in self?.perform(action, image, document) }
        pins.onAction = shelf.onAction
    }

    func configure(options o: Options) {
        guard !stopped else { return }
        options = o
        selection.border = o.border
        selection.doubleLeftAction = o.doubleLeftAction
        selection.singleRightAction = o.singleRightAction
        selection.doubleRightAction = o.doubleRightAction
        pins.configure(scale: o.scale, opacity: o.opacity, border: o.pinBorder, shadow: o.pinShadow,
                       rounded: o.rounded, doubleClose: o.doubleClose, restore: o.restore, reverse: o.reverse)
        shelf.configure(mode: o.shelfMode, display: o.shelfDisplay, corner: o.shelfCorner, hover: o.hover,
                        duration: o.duration, capacity: o.capacity, removeOnDrop: o.removeOnDrop)
    }

    func displays() -> [String] { NSScreen.screens.map(\.localizedName) }

    func run(action: String) {
        guard let o = options, !stopped, !active else { return }
        switch action {
        case "capture", "qr", "ocr", "screenshotTranslate", "captureHotkey", "qrHotkey", "ocrHotkey", "screenshotTranslateHotkey":
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                let alert = NSAlert()
                alert.messageText = "截图需要屏幕录制权限"
                alert.informativeText = "请在系统设置中允许 Tack 录制屏幕，按系统提示重新打开 Tack。"
                alert.addButton(withTitle: "打开系统设置")
                alert.addButton(withTitle: "取消")
                if alert.runModal() == .alertFirstButtonReturn,
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            scanning?.cancel()
            let hotkey = action.hasSuffix("Hotkey")
            let isPlainCapture = action == "capture" || action == "captureHotkey"
            pendingScreenshotTranslate = (action == "screenshotTranslate" || action == "screenshotTranslateHotkey")
            let shouldHideResults = !isPlainCapture && !results.isPinned
            let shouldHideTextPanel = !isPlainCapture && !textPanel.isPinned
            let dismissedResult = (shouldHideResults && results.isVisible) || (shouldHideTextPanel && textPanel.isVisible)
            let shelfIDs = hotkey && !dismissedResult ? shelf.captureWindowIDs : []
            let needsDismissal = !hotkey || (shelf.shown && shelfIDs.isEmpty) || dismissedResult
            if shouldHideResults { results.hide() }
            if shouldHideTextPanel { textPanel.hide() }
            shelf.suspend(true, untilCovered: !shelfIDs.isEmpty)
            active = true
            let mode: SelectionSession.CaptureMode = action.hasPrefix("qr")
                ? .qr
                : ((action.hasPrefix("ocr") || action.hasPrefix("screenshotTranslate")) ? .ocr : .normal)
            if mode == .ocr {
                OCRWorkerClient.shared.warmup()
                if pendingScreenshotTranslate {
                    AppleTranslator.warmup(sourceLang: "en", targetLang: "zh-Hans")
                }
            }
            // A plain shortcut has no menu to dismiss. Freeze before the desktop moves.
            DispatchQueue.main.asyncAfter(deadline: .now() + (needsDismissal ? 0.12 : 0)) { [weak self] in
                guard let self, !self.stopped, self.active else { return }
                self.selection.start(cursor: o.cursor, crosshair: o.crosshair, magnifier: o.magnifier,
                                     hint: o.hint, shadow: o.shadow, mode: mode, excluding: shelfIDs)
            }
        case "pin", "clipboardQR", "clipboardOCR":
            guard let image = ImageExporter.clipboardImage() else { report("剪贴板中没有图片"); return }
            let target = action == "pin" ? "pin" : (action == "clipboardOCR" ? "ocr" : "qr")
            perform(target, image)
        case "toggle": pins.toggle()
        case "unlock": pins.unlockAll()
        case "shelf": shelf.toggle()
        default: break
        }
    }

    private func selected(_ action: String, image: CGImage?, rect: CGRect, document: AnnotationDocument?) {
        guard !stopped, let o = options else { return }
        if action == "copyKeep", let image {
            if !ImageExporter.copy(image) { report("写入剪贴板失败") }
            else if o.sound { captureSound?.play() }
            return
        }
        if action == "scroll" || action == "autoScroll" {
            guard rect.width >= 16, rect.height >= 32, NSScreen.screens.contains(where: { $0.frame.contains(rect) }) else {
                active = false
                report("滚动截图请在一块屏幕内选择至少 16 × 32 的区域")
                return
            }
            scroll.start(rect: rect, automatic: action == "autoScroll") { [weak self] longImage, next in
                guard let self, !self.stopped else { return }
                if next == "back" {
                    self.selection.start(cursor: o.cursor, crosshair: o.crosshair, magnifier: o.magnifier,
                                         hint: o.hint, shadow: o.shadow, restoring: rect)
                } else if let longImage, next == "edit" {
                    self.selection.edit(longImage)
                } else {
                    let output = longImage.map { o.border && next != "qr" ? ImageExporter.bordered($0) : $0 }
                    self.selected(next, image: output, rect: .zero, document: nil)
                }
            }
            return
        }
        guard let output = image else {
            active = false
            pendingScreenshotTranslate = false
            if action == "error" { report("无法获取截图，请检查屏幕录制权限和显示器连接") }
            return
        }
        if action == "qr" || action == "ocr" {
            let resolvedAction = (action == "ocr" && pendingScreenshotTranslate) ? "screenshotTranslate" : action
            pendingScreenshotTranslate = false
            active = false
            perform(resolvedAction, output, anchorRect: rect.isEmpty ? nil : rect)
            return
        }
        pendingScreenshotTranslate = false
        let resolved: String
        if action == "finish" {
            switch o.doubleLeftAction {
            case "copy", "save", "copySave", "pin":
                resolved = o.doubleLeftAction
            default:
                resolved = "copy"
            }
        } else {
            resolved = action
        }
        if resolved == "pin" {
            pins.add(output, at: rect, document: document)
        }
        // Add while suspended so resuming shows only the final shelf.
        shelf.add(output, document: document)
        active = false
        if o.sound {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.captureSound?.play()
            }
        }
        if resolved == "fullScreen" || resolved == "copySave" {
            perform("copy", output)
            perform("save", output)
        } else if resolved != "pin" {
            perform(resolved, output)
        }
    }

    private func perform(_ action: String, _ image: CGImage, _ document: AnnotationDocument? = nil, anchorRect: CGRect? = nil, bypassCache: Bool = false) {
        guard let o = options, !stopped, !active else { return }
        switch action {
        case "copy":
            if !ImageExporter.copy(image) { report("写入剪贴板失败") }
        case "save", "saveAs":
            let destination: URL?
            if action == "saveAs" {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [o.format == "jpeg" ? .jpeg : .png]
                panel.nameFieldStringValue = ImageExporter.baseName(o, date: Date())
                panel.directoryURL = URL(fileURLWithPath: (o.directory as NSString).expandingTildeInPath)
                panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let url = panel.url else { return }
                destination = url
            } else { destination = nil }
            Task { [weak self] in
                do { _ = try await Task.detached { try ImageExporter.save(image, options: o, to: destination) }.value }
                catch { self?.report("保存截图失败", detail: error.localizedDescription) }
            }
        case "edit":
            shelf.suspend(true)
            active = true
            selection.edit(image, document: document)
        case "pin": pins.add(image, at: .zero, document: document)
        case "qr":
            scanning?.cancel()
            scanning = Task { [weak self] in
                do {
                    let values = try await Task.detached { try QRCode.decode(image) }.value
                    guard let self, !Task.isCancelled else { return }
                    if values.isEmpty { self.report("未识别到二维码，请保留二维码周围的白边") }
                    else {
                        self.results.show(values, mode: .qr, image: image) { [weak self] source in
                            self?.perform("qr", source)
                        }
                    }
                } catch {
                    if !Task.isCancelled { self?.report("二维码识别失败", detail: error.localizedDescription) }
                }
            }
        case "ocr", "screenshotTranslate":
            let isScreenshotTranslate = (action == "screenshotTranslate")
            scanning?.cancel()
            textPanel.showLoading(image: image, anchorRect: anchorRect) { [weak self] src in
                self?.perform(action, src, anchorRect: anchorRect, bypassCache: true)
            }
            if isScreenshotTranslate {
                textPanel.setMode(.translate)
            }
            scanning = Task { [weak self] in
                do {
                    let result = try await Task.detached { try OCR.recognizeStructured(image, bypassCache: bypassCache) }.value
                    guard let self, !Task.isCancelled else { return }
                    if result.isEmpty {
                        self.textPanel.showMessage("未识别到文字")
                    } else if isScreenshotTranslate {
                        let sessionID = UUID().uuidString
                        self.textPanel.showScreenshotTranslate(
                            sessionID: sessionID,
                            result: result,
                            historyID: "",
                            sourceLang: "auto",
                            targetLang: ""
                        )
                        self.translateHandler?(TranslateEvent(
                            kind: "ocr_translate",
                            sessionID: sessionID,
                            text: self.textPanel.currentText,
                            sourceLang: "auto",
                            targetLang: "",
                            historyID: "",
                            serviceID: "",
                            strategy: result.rawText
                        ))
                    } else {
                        self.textPanel.updateResult(result)
                        self.translateHandler?(TranslateEvent(
                            kind: "ocr_record",
                            sessionID: "",
                            text: result.paragraphText,
                            sourceLang: "",
                            targetLang: "",
                            historyID: "",
                            serviceID: "",
                            strategy: result.rawText
                        ))
                    }
                } catch {
                    if !Task.isCancelled {
                        self?.textPanel.showMessage("文字识别失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
        default: break
        }
    }

    private func report(_ title: String, detail: String = "") {
        guard !stopped else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    func setTranslateHandler(handler: @escaping @Sendable (TranslateEvent) -> Void) {
        translateHandler = handler
    }

    func configureTranslatePanel(prefs: TranslatePanelPrefs) {
        textPanel.configureTranslatePanel(prefs)
    }

    func openTranslatePanel(sessionID: String, text: String, sourceLang: String, targetLang: String, focusInput: Bool) {
        textPanel.showTranslate(
            sessionID: sessionID,
            text: text,
            sourceLang: sourceLang,
            targetLang: targetLang,
            focusInput: focusInput
        )
    }

    func setTranslateMeta(sessionID: String, detectedLang: String, resolvedTarget: String, historyID: String, starred: Bool) {
        textPanel.setTranslateMeta(
            sessionID: sessionID,
            detectedLang: detectedLang,
            resolvedTarget: resolvedTarget,
            historyID: historyID,
            starred: starred
        )
    }

    func updateTranslateSections(sessionID: String, sections: [TranslateSection]) {
        let mapped = sections.map {
            TextPanelResultSection(
                id: $0.id,
                title: $0.title,
                body: $0.body,
                isStreaming: $0.isStreaming,
                isError: $0.isError,
                strategy: $0.strategy,
                collapsed: $0.collapsed,
                idle: $0.idle
            )
        }
        textPanel.updateTranslateSections(sessionID: sessionID, sections: mapped)
    }

    func grabSelectedText() async throws -> String {
        try await SelectionGrabber.grabSelectedText()
    }

    func keychainGet(account: String) throws -> String {
        try KeychainHelper.get(account: account)
    }

    func keychainSet(account: String, value: String) throws {
        try KeychainHelper.set(account: account, value: value)
    }

    func keychainDelete(account: String) throws {
        try KeychainHelper.delete(account: account)
    }

    func appleTranslateAvailable() -> Bool {
        AppleTranslator.isAvailable()
    }

    func appleTranslate(text: String, sourceLang: String, targetLang: String) async throws -> String {
        try await AppleTranslator.translate(
            text: text,
            sourceLang: sourceLang,
            targetLang: targetLang,
            hostWindow: { [weak self] in self?.textPanel.activeWindow }
        )
    }

    func speakOffline(text: String, lang: String, rate: Double) {
        SpeechPlayer.shared.speakOffline(text: text, lang: lang, rate: rate)
    }

    func playAudioData(data: Data) throws {
        try SpeechPlayer.shared.playAudioData(data)
    }

    func stopSpeaking() {
        SpeechPlayer.shared.stop()
    }

    func detectLanguage(text: String) -> String {
        LanguageDetector.detect(text)
    }

    func lookupDictionary(text: String) -> String {
        LanguageDetector.lookupDictionary(text) ?? ""
    }

    func copyText(text: String) {
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func shutdown() {
        guard !stopped else { return }
        stopped = true
        scanning?.cancel()
        results.hide()
        textPanel.hide()
        selection.close()
        scroll.cancel()
        shelf.shutdown()
        pins.shutdown()
        active = false
    }
}
