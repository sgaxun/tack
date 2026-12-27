import AppKit
import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

enum AppleTranslatorError: LocalizedError {
    case unavailableOS
    case unsupportedPair
    case languagePackNotInstalled
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unavailableOS:
            return "Apple 离线翻译需要 macOS 15.0 或更高版本。"
        case .unsupportedPair:
            return "Apple 离线翻译不支持当前语言组合。"
        case .languagePackNotInstalled:
            return "离线语言包尚未下载，请在「系统设置 → 通用 → 语言与地区 → 翻译语言」中下载对应语言包。"
        case .timedOut:
            return "Apple 离线翻译超时，请检查离线语言包或重试。"
        }
    }
}

enum AppleTranslator {
    static func isAvailable() -> Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return true
        }
        #endif
        return false
    }

    static func translate(text: String, sourceLang: String, targetLang: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return try await translateMacOS15(text: text, sourceLang: sourceLang, targetLang: targetLang)
        }
        #endif
        throw AppleTranslatorError.unavailableOS
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private func translateMacOS15(text: String, sourceLang: String, targetLang: String) async throws -> String {
    let source = normalizedLanguage(sourceLang, allowAuto: true)
    let target = normalizedLanguage(targetLang, allowAuto: false) ?? Locale.Language(identifier: "zh-Hans")

    if let source {
        let availability = LanguageAvailability()
        let status = await availability.status(from: source, to: target)
        switch status {
        case .unsupported:
            throw AppleTranslatorError.unsupportedPair
        case .supported:
            throw AppleTranslatorError.languagePackNotInstalled
        case .installed:
            break
        @unknown default:
            break
        }
    }

    let coordinator = await TranslationBridgeCoordinator(
        text: text,
        configuration: TranslationSession.Configuration(source: source, target: target)
    )
    return try await coordinator.run()
}

@available(macOS 15.0, *)
private func normalizedLanguage(_ code: String, allowAuto: Bool) -> Locale.Language? {
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || (allowAuto && trimmed.lowercased() == "auto") {
        return nil
    }
    return Locale.Language(identifier: trimmed)
}

@available(macOS 15.0, *)
@MainActor
private final class TranslationBridgeCoordinator {
    private let text: String
    private let configuration: TranslationSession.Configuration
    private var window: NSWindow?
    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?

    init(text: String, configuration: TranslationSession.Configuration) {
        self.text = text
        self.configuration = configuration
    }

    func run() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                self.startWindow()
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    self?.complete(with: .failure(AppleTranslatorError.timedOut))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.complete(with: .failure(CancellationError()))
            }
        }
    }

    private func startWindow() {
        let view = TranslationBridgeView(configuration: configuration) { [weak self] session in
            guard let self else { return }
            do {
                let response = try await session.translate(self.text)
                self.complete(with: .success(response.targetText))
            } catch {
                self.complete(with: .failure(error))
            }
        }
        let host = NSHostingView(rootView: view)
        let win = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.contentView = host
        win.orderBack(nil)
        self.window = win
    }

    private func complete(with result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        let cont = continuation
        continuation = nil
        cont?.resume(with: result)
    }
}

@available(macOS 15.0, *)
private struct TranslationBridgeView: View {
    let configuration: TranslationSession.Configuration
    let action: @MainActor (TranslationSession) async -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                await action(session)
            }
    }
}
#endif
