import AppKit
import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

enum AppleTranslatorError: LocalizedError, Equatable {
    case unavailableOS
    case unsupportedPair(source: String?, target: String)
    case languagePackNotInstalled(source: String?, target: String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unavailableOS:
            return "Apple 离线翻译需要 macOS 15.0 或更高版本。"
        case let .unsupportedPair(source, target):
            if let source, !source.isEmpty {
                return "Apple 离线翻译不支持当前语言组合（「\(source)」与「\(target)」）。"
            }
            return "Apple 离线翻译不支持当前语言（「\(target)」）。"
        case let .languagePackNotInstalled(source, target):
            if let source, !source.isEmpty {
                return "离线语言包尚未下载（需要「\(source)」与「\(target)」），下载一次后即可免费离线使用。"
            }
            return "离线语言包尚未下载（需要「\(target)」），下载一次后即可免费离线使用。"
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

    static func translate(
        text: String,
        sourceLang: String,
        targetLang: String,
        hostWindow: (@MainActor () -> NSWindow?)? = nil
    ) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return try await translateMacOS15(
                text: text,
                sourceLang: sourceLang,
                targetLang: targetLang,
                hostWindow: hostWindow
            )
        }
        #endif
        throw AppleTranslatorError.unavailableOS
    }

    @MainActor
    static var isDownloadPromptActive: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return AppleTranslationDownloadGate.shared.isPromptActive
        }
        #endif
        return false
    }

    @MainActor
    static func requestDownloadPromptOnNextTranslate() {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            AppleTranslationDownloadGate.shared.requestDownload()
        }
        #endif
    }

    static func warmup(sourceLang: String, targetLang: String) {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            Task {
                let requestedSource = normalizedLanguage(sourceLang, allowAuto: true)
                let requestedTarget = normalizedLanguage(targetLang, allowAuto: false) ?? Locale.Language(identifier: "zh-Hans")
                guard let resolution = try? await resolveLanguagePair(
                    source: requestedSource,
                    target: requestedTarget,
                    availability: LanguageAvailabilityCache.shared
                ) else {
                    return
                }
                guard case let .installed(source, target) = resolution else {
                    return
                }
                let config = TranslationSession.Configuration(source: source, target: target)
                _ = try? await TranslationSessionPool.shared.session(for: config)
            }
        }
        #endif
    }

    static func displayName(for language: Locale.Language) -> String {
        let code = language.languageCode?.identifier.lowercased() ?? ""
        if code == "zh" {
            if language.script == .hanTraditional {
                return "繁体中文"
            }
            if language.script == .hanSimplified {
                return "简体中文"
            }
            let region = language.region?.identifier.uppercased()
            if region == "TW" || region == "HK" || region == "MO" {
                return "繁体中文"
            }
            return "简体中文"
        }

        let knownNames: [String: String] = [
            "en": "英语",
            "ja": "日语",
            "ko": "韩语",
            "fr": "法语",
            "de": "德语",
            "es": "西班牙语",
            "ru": "俄语",
        ]
        if let name = knownNames[code] {
            return name
        }

        let zhLocale = Locale(identifier: "zh-Hans")
        if let localized = zhLocale.localizedString(forIdentifier: language.minimalIdentifier), !localized.isEmpty {
            return localized
        }
        if !code.isEmpty, let localized = zhLocale.localizedString(forLanguageCode: code), !localized.isEmpty {
            return localized
        }
        return language.minimalIdentifier
    }

    static func displayName(forCode code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            return "自动检测"
        }
        return displayName(for: Locale.Language(identifier: trimmed))
    }

    struct ParagraphSplit: Equatable, Sendable {
        let paragraphs: [String]
        let separators: [String]

        var isMultiParagraph: Bool {
            paragraphs.count >= 2
        }
    }

    static func splitParagraphs(_ text: String) -> ParagraphSplit {
        let hasDoubleNewline = text.contains("\n\n") || text.contains("\r\n\r\n")
        let pattern: String
        if hasDoubleNewline {
            pattern = "(?:\\r?\\n){2,}"
        } else {
            let nonEmptyLines = text
                .split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard nonEmptyLines.count >= 3 else {
                return ParagraphSplit(paragraphs: [text], separators: ["", ""])
            }
            pattern = "\\r?\\n"
        }

        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return ParagraphSplit(paragraphs: [text], separators: ["", ""])
        }

        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: fullRange)

        var rawTokens: [String] = []
        var rawDelimiters: [String] = []
        var cursor = text.startIndex

        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            rawTokens.append(String(text[cursor..<range.lowerBound]))
            rawDelimiters.append(String(text[range]))
            cursor = range.upperBound
        }
        rawTokens.append(String(text[cursor..<text.endIndex]))

        var paragraphs: [String] = []
        var separators: [String] = []
        var pendingSeparator = ""

        for index in rawTokens.indices {
            let token = rawTokens[index]
            if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingSeparator += token
            } else {
                separators.append(pendingSeparator)
                paragraphs.append(token)
                pendingSeparator = ""
            }
            if index < rawDelimiters.count {
                pendingSeparator += rawDelimiters[index]
            }
        }
        separators.append(pendingSeparator)

        guard paragraphs.count >= 2 else {
            return ParagraphSplit(paragraphs: [text], separators: ["", ""])
        }
        return ParagraphSplit(paragraphs: paragraphs, separators: separators)
    }

    static func reassembleParagraphs(_ translated: [String], separators: [String]) -> String {
        guard separators.count == translated.count + 1 else {
            return translated.joined(separator: "\n\n")
        }
        var result = separators[0]
        for index in translated.indices {
            result += translated[index]
            result += separators[index + 1]
        }
        return result
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
protocol LanguageAvailabilityChecking: Sendable {
    func status(from source: Locale.Language, to target: Locale.Language?) async -> LanguageAvailability.Status
    func supportedLanguages() async -> [Locale.Language]
}

@available(macOS 15.0, *)
struct SystemLanguageAvailabilityChecker: LanguageAvailabilityChecking {
    func status(from source: Locale.Language, to target: Locale.Language?) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: source, to: target)
    }

    func supportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }
}

@available(macOS 15.0, *)
actor LanguageAvailabilityCache: LanguageAvailabilityChecking {
    static let shared = LanguageAvailabilityCache()
    static let defaultTTL: TimeInterval = 300

    private struct StatusKey: Hashable, Sendable {
        let source: Locale.Language
        let target: Locale.Language?
    }

    private struct CacheEntry<Value: Sendable>: Sendable {
        let value: Value
        let timestamp: Date
    }

    private let checker: any LanguageAvailabilityChecking
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date

    private var statusCache: [StatusKey: CacheEntry<LanguageAvailability.Status>] = [:]
    private var supportedLanguagesEntry: CacheEntry<[Locale.Language]>?

    init(
        checker: any LanguageAvailabilityChecking = SystemLanguageAvailabilityChecker(),
        ttl: TimeInterval = LanguageAvailabilityCache.defaultTTL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.checker = checker
        self.ttl = ttl
        self.now = now
    }

    func status(from source: Locale.Language, to target: Locale.Language?) async -> LanguageAvailability.Status {
        let key = StatusKey(source: source, target: target)
        let current = now()
        if let entry = statusCache[key], current.timeIntervalSince(entry.timestamp) < ttl {
            return entry.value
        }
        let fetched = await checker.status(from: source, to: target)
        statusCache[key] = CacheEntry(value: fetched, timestamp: now())
        return fetched
    }

    func supportedLanguages() async -> [Locale.Language] {
        let current = now()
        if let entry = supportedLanguagesEntry, current.timeIntervalSince(entry.timestamp) < ttl {
            return entry.value
        }
        let fetched = await checker.supportedLanguages()
        supportedLanguagesEntry = CacheEntry(value: fetched, timestamp: now())
        return fetched
    }

    func invalidate() {
        statusCache.removeAll()
        supportedLanguagesEntry = nil
    }
}

@available(macOS 15.0, *)
enum LanguagePairResolution: Equatable, Sendable {
    case installed(source: Locale.Language?, target: Locale.Language)
    case needsDownload(source: Locale.Language, target: Locale.Language)
}

@available(macOS 15.0, *)
@MainActor
final class AppleTranslationDownloadGate {
    static let shared = AppleTranslationDownloadGate()

    private(set) var shouldPromptDownload = false
    private var isPromptInFlight = false

    var isPromptActive: Bool { isPromptInFlight }

    init() {}

    func requestDownload() {
        shouldPromptDownload = true
    }

    func consumeDownloadRequest() -> Bool {
        let requested = shouldPromptDownload
        shouldPromptDownload = false
        return requested
    }

    func beginDownloadPrompt(source: Locale.Language, target: Locale.Language) throws {
        let requested = consumeDownloadRequest()
        if !requested || isPromptInFlight {
            throw AppleTranslatorError.languagePackNotInstalled(
                source: AppleTranslator.displayName(for: source),
                target: AppleTranslator.displayName(for: target)
            )
        }
        isPromptInFlight = true
    }

    func endDownloadPrompt() {
        isPromptInFlight = false
    }
}

@available(macOS 15.0, *)
extension AppleTranslator {
    static func matchesLanguage(_ candidate: Locale.Language, requested: Locale.Language) -> Bool {
        guard let reqCode = requested.languageCode,
              let candCode = candidate.languageCode,
              reqCode == candCode else {
            return false
        }
        if let reqScript = requested.script {
            return candidate.script == reqScript
        }
        return true
    }

    static func resolveLanguagePair(
        source: Locale.Language?,
        target: Locale.Language,
        availability: any LanguageAvailabilityChecking = SystemLanguageAvailabilityChecker()
    ) async throws -> LanguagePairResolution {
        guard let source else {
            let supported = await availability.supportedLanguages()
            if supported.isEmpty || supported.contains(target) {
                return .installed(source: nil, target: target)
            }
            if let matchedTarget = supported.first(where: { matchesLanguage($0, requested: target) }) {
                return .installed(source: nil, target: matchedTarget)
            }
            return .installed(source: nil, target: target)
        }

        let initialStatus = await availability.status(from: source, to: target)
        switch initialStatus {
        case .installed:
            return .installed(source: source, target: target)
        case .unsupported:
            throw AppleTranslatorError.unsupportedPair(
                source: displayName(for: source),
                target: displayName(for: target)
            )
        case .supported:
            let supported = await availability.supportedLanguages()
            let sourceCandidates = candidateLanguages(for: source, supportedLanguages: supported)
            let targetCandidates = candidateLanguages(for: target, supportedLanguages: supported)
            for candidateSource in sourceCandidates {
                for candidateTarget in targetCandidates {
                    if candidateSource == source && candidateTarget == target {
                        continue
                    }
                    if await availability.status(from: candidateSource, to: candidateTarget) == .installed {
                        return .installed(source: candidateSource, target: candidateTarget)
                    }
                }
            }
            return .needsDownload(source: source, target: target)
        @unknown default:
            return .installed(source: source, target: target)
        }
    }

    private static func candidateLanguages(
        for requested: Locale.Language,
        supportedLanguages: [Locale.Language]
    ) -> [Locale.Language] {
        var result: [Locale.Language] = [requested]
        for candidate in supportedLanguages where matchesLanguage(candidate, requested: requested) {
            if !result.contains(candidate) {
                result.append(candidate)
            }
        }
        return result
    }
}

@available(macOS 15.0, *)
private func translateMacOS15(
    text: String,
    sourceLang: String,
    targetLang: String,
    hostWindow: (@MainActor () -> NSWindow?)?,
    availability: any LanguageAvailabilityChecking = LanguageAvailabilityCache.shared
) async throws -> String {
    let requestedSource = normalizedLanguage(sourceLang, allowAuto: true)
    let requestedTarget = normalizedLanguage(targetLang, allowAuto: false) ?? Locale.Language(identifier: "zh-Hans")

    let resolution = try await AppleTranslator.resolveLanguagePair(
        source: requestedSource,
        target: requestedTarget,
        availability: availability
    )

    switch resolution {
    case let .installed(source, target):
        let configuration = TranslationSession.Configuration(source: source, target: target)
        return try await translateWithPool(text: text, configuration: configuration)

    case let .needsDownload(source, target):
        try await AppleTranslationDownloadGate.shared.beginDownloadPrompt(source: source, target: target)
        let coordinator = await TranslationBridgeCoordinator(
            text: text,
            configuration: TranslationSession.Configuration(source: source, target: target),
            needsDownload: true,
            hostWindowProvider: hostWindow
        )
        do {
            let result = try await coordinator.run()
            await AppleTranslationDownloadGate.shared.endDownloadPrompt()
            await LanguageAvailabilityCache.shared.invalidate()
            return result
        } catch is CancellationError {
            await AppleTranslationDownloadGate.shared.endDownloadPrompt()
            await LanguageAvailabilityCache.shared.invalidate()
            throw CancellationError()
        } catch {
            await AppleTranslationDownloadGate.shared.endDownloadPrompt()
            await LanguageAvailabilityCache.shared.invalidate()
            let status = await availability.status(from: source, to: target)
            if status != .installed {
                throw AppleTranslatorError.languagePackNotInstalled(
                    source: AppleTranslator.displayName(for: source),
                    target: AppleTranslator.displayName(for: target)
                )
            }
            throw error
        }
    }
}

@available(macOS 15.0, *)
private func translateWithPool(
    text: String,
    configuration: TranslationSession.Configuration
) async throws -> String {
    do {
        let session = try await TranslationSessionPool.shared.session(for: configuration)
        return try await translateWithTimeout(text: text, using: session)
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        await TranslationSessionPool.shared.evict(for: configuration)
        let session = try await TranslationSessionPool.shared.session(for: configuration)
        do {
            return try await translateWithTimeout(text: text, using: session)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await TranslationSessionPool.shared.evict(for: configuration)
            throw error
        }
    }
}

@available(macOS 15.0, *)
@MainActor
private func translateWithTimeout(
    text: String,
    using session: TranslationSession,
    timeoutNanoseconds: UInt64 = 30_000_000_000
) async throws -> String {
    let workTask = Task { @MainActor in
        try await translateText(text, using: session)
    }
    let timeoutTask = Task { @MainActor in
        try await Task.sleep(nanoseconds: timeoutNanoseconds)
        workTask.cancel()
    }
    defer { timeoutTask.cancel() }
    do {
        return try await withTaskCancellationHandler {
            try await workTask.value
        } onCancel: {
            workTask.cancel()
            timeoutTask.cancel()
        }
    } catch is CancellationError {
        if Task.isCancelled {
            throw CancellationError()
        }
        throw AppleTranslatorError.timedOut
    }
}

@available(macOS 15.0, *)
@MainActor
private func translateText(_ text: String, using session: TranslationSession) async throws -> String {
    let split = AppleTranslator.splitParagraphs(text)
    if split.isMultiParagraph {
        let requests = split.paragraphs.enumerated().map { index, paragraph in
            TranslationSession.Request(sourceText: paragraph, clientIdentifier: String(index))
        }
        do {
            let responses = try await session.translations(from: requests)
            var byId: [String: String] = [:]
            byId.reserveCapacity(responses.count)
            for response in responses {
                if let id = response.clientIdentifier {
                    byId[id] = response.targetText
                }
            }
            var translated: [String] = []
            translated.reserveCapacity(split.paragraphs.count)
            if byId.count == split.paragraphs.count {
                for index in split.paragraphs.indices {
                    if let target = byId[String(index)] {
                        translated.append(target)
                    }
                }
            } else if responses.count == split.paragraphs.count {
                translated = responses.map(\.targetText)
            }
            if translated.count == split.paragraphs.count {
                return AppleTranslator.reassembleParagraphs(translated, separators: split.separators)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Fall back to single-string translation below.
        }
    }
    return try await session.translate(text).targetText
}

@available(macOS 15.0, *)
@MainActor
final class TranslationSessionPool {
    static let shared = TranslationSessionPool()
    private static let startupTimeoutNanoseconds: UInt64 = 15_000_000_000

    private struct PoolKey: Hashable {
        let sourceIdentifier: String
        let targetIdentifier: String

        init(configuration: TranslationSession.Configuration) {
            self.sourceIdentifier = configuration.source?.minimalIdentifier ?? "auto"
            self.targetIdentifier = configuration.target?.minimalIdentifier ?? ""
        }
    }

    private final class PooledEntry {
        let key: PoolKey
        var window: NSWindow?
        var session: TranslationSession?
        var waiters: [UUID: CheckedContinuation<TranslationSession, Error>] = [:]
        var keepAliveContinuation: CheckedContinuation<Void, Never>?
        var startupTimeoutTask: Task<Void, Never>?
        var isInvalidated = false

        init(key: PoolKey) {
            self.key = key
        }
    }

    private let maxEntries: Int
    private var entries: [PoolKey: PooledEntry] = [:]
    private var lruOrder: [PoolKey] = []

    init(maxEntries: Int = 4) {
        self.maxEntries = max(1, maxEntries)
    }

    func session(for configuration: TranslationSession.Configuration) async throws -> TranslationSession {
        let key = PoolKey(configuration: configuration)
        if let existing = entries[key], !existing.isInvalidated {
            touchLRU(key)
            if let session = existing.session {
                return session
            }
            return try await waitForSession(in: existing)
        }

        while entries.count >= maxEntries, let oldest = lruOrder.first {
            evict(key: oldest, error: CancellationError())
        }

        let entry = PooledEntry(key: key)
        entries[key] = entry
        lruOrder.append(key)

        let view = TranslationBridgeView(configuration: configuration) { [weak self, weak entry] session in
            guard let self, let entry, !entry.isInvalidated else { return }
            entry.startupTimeoutTask?.cancel()
            entry.startupTimeoutTask = nil
            entry.session = session
            let waiters = Array(entry.waiters.values)
            entry.waiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: session)
            }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if entry.isInvalidated {
                    cont.resume()
                } else {
                    entry.keepAliveContinuation = cont
                }
            }
            _ = self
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
        entry.window = win

        entry.startupTimeoutTask = Task { @MainActor [weak self, weak entry] in
            do {
                try await Task.sleep(nanoseconds: Self.startupTimeoutNanoseconds)
            } catch {
                return
            }
            guard let self, let entry, !entry.isInvalidated, entry.session == nil else { return }
            self.evict(key: entry.key, error: AppleTranslatorError.timedOut)
        }

        return try await waitForSession(in: entry)
    }

    func evict(for configuration: TranslationSession.Configuration) {
        evict(key: PoolKey(configuration: configuration), error: CancellationError())
    }

    private func waitForSession(in entry: PooledEntry) async throws -> TranslationSession {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if entry.isInvalidated {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if let session = entry.session {
                    cont.resume(returning: session)
                    return
                }
                entry.waiters[waiterID] = cont
            }
        } onCancel: {
            Task { @MainActor [weak entry] in
                guard let entry else { return }
                if let cont = entry.waiters.removeValue(forKey: waiterID) {
                    cont.resume(throwing: CancellationError())
                }
            }
        }
    }

    private func touchLRU(_ key: PoolKey) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }

    private func evict(key: PoolKey, error: Error) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        entry.isInvalidated = true
        entry.startupTimeoutTask?.cancel()
        entry.startupTimeoutTask = nil
        let waiters = Array(entry.waiters.values)
        entry.waiters.removeAll()
        for waiter in waiters {
            waiter.resume(throwing: error)
        }
        entry.keepAliveContinuation?.resume()
        entry.keepAliveContinuation = nil
        entry.session = nil
        entry.window?.orderOut(nil)
        entry.window?.contentView = nil
        entry.window = nil
    }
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
    private static let translationTimeoutNanoseconds: UInt64 = 30_000_000_000
    private static let downloadSafetyTimeoutNanoseconds: UInt64 = 600_000_000_000

    private let text: String
    private let configuration: TranslationSession.Configuration
    private let needsDownload: Bool
    private let hostWindowProvider: (@MainActor () -> NSWindow?)?
    private var ownedWindow: NSWindow?
    private var attachedHostingView: NSView?
    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?

    init(
        text: String,
        configuration: TranslationSession.Configuration,
        needsDownload: Bool,
        hostWindowProvider: (@MainActor () -> NSWindow?)?
    ) {
        self.text = text
        self.configuration = configuration
        self.needsDownload = needsDownload
        self.hostWindowProvider = hostWindowProvider
    }

    func run() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                self.startWindow()
                let timeout = self.needsDownload
                    ? Self.downloadSafetyTimeoutNanoseconds
                    : Self.translationTimeoutNanoseconds
                self.scheduleTimeout(nanoseconds: timeout)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.complete(with: .failure(CancellationError()))
            }
        }
    }

    private func scheduleTimeout(nanoseconds: UInt64) {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.complete(with: .failure(AppleTranslatorError.timedOut))
        }
    }

    private func startWindow() {
        let view = TranslationBridgeView(configuration: configuration) { [weak self] session in
            guard let self else { return }
            do {
                if self.needsDownload {
                    try await session.prepareTranslation()
                    self.scheduleTimeout(nanoseconds: Self.translationTimeoutNanoseconds)
                }
                let translated = try await translateText(self.text, using: session)
                self.complete(with: .success(translated))
            } catch {
                self.complete(with: .failure(error))
            }
        }

        if needsDownload {
            if let parentWindow = hostWindowProvider?(),
               parentWindow.isVisible,
               let contentView = parentWindow.contentView {
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
                contentView.addSubview(host)
                self.attachedHostingView = host
                NSApp.activate(ignoringOtherApps: true)
                return
            }

            let host = NSHostingView(rootView: view)
            let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
            let width: CGFloat = 360
            let height: CGFloat = 120
            let origin = NSPoint(
                x: screenFrame.midX - width / 2,
                y: screenFrame.midY - height / 2
            )
            let win = NSWindow(
                contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            win.title = "Apple 离线翻译"
            win.isReleasedWhenClosed = false
            win.alphaValue = 1
            win.level = .floating
            win.contentView = host
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            self.ownedWindow = win
            return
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
        self.ownedWindow = win
    }

    private func complete(with result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        attachedHostingView?.removeFromSuperview()
        attachedHostingView = nil
        ownedWindow?.orderOut(nil)
        if needsDownload {
            ownedWindow?.close()
        }
        ownedWindow?.contentView = nil
        ownedWindow = nil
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
