import Foundation
#if canImport(Translation)
import Translation
#endif
import XCTest
@testable import Capture

final class AppleTranslatorTests: XCTestCase {
    func testDisplayNameForAllSupportedLanguagesAndFallback() {
        XCTAssertEqual(AppleTranslator.displayName(forCode: "auto"), "自动检测")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "zh-Hans"), "简体中文")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "zh-Hant"), "繁体中文")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "en"), "英语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "ja"), "日语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "ko"), "韩语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "fr"), "法语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "de"), "德语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "es"), "西班牙语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "ru"), "俄语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "en-GB"), "英语")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "zh-Hans-CN"), "简体中文")
        XCTAssertEqual(AppleTranslator.displayName(forCode: "zh-Hant-TW"), "繁体中文")
        XCTAssertFalse(AppleTranslator.displayName(forCode: "pt").isEmpty)
    }

    func testErrorDescriptionFormattingIncludesRequiredLanguageNames() {
        let missingPair = AppleTranslatorError.languagePackNotInstalled(source: "英语", target: "简体中文")
        XCTAssertEqual(
            missingPair.errorDescription,
            "离线语言包尚未下载（需要「英语」与「简体中文」），下载一次后即可免费离线使用。"
        )

        let missingTargetOnly = AppleTranslatorError.languagePackNotInstalled(source: nil, target: "简体中文")
        XCTAssertEqual(
            missingTargetOnly.errorDescription,
            "离线语言包尚未下载（需要「简体中文」），下载一次后即可免费离线使用。"
        )

        let unsupported = AppleTranslatorError.unsupportedPair(source: "英语", target: "日语")
        XCTAssertEqual(
            unsupported.errorDescription,
            "Apple 离线翻译不支持当前语言组合（「英语」与「日语」）。"
        )
    }

    #if canImport(Translation)
    func testDirectInstalledMatchReturnsImmediatelyWithoutQueryingSupportedLanguages() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let en = Locale.Language(identifier: "en")
        let zhHans = Locale.Language(identifier: "zh-Hans")
        let mock = MockLanguageAvailabilityChecker(
            supported: [Locale.Language(identifier: "en-GB"), Locale.Language(identifier: "zh-Hans-CN")],
            statuses: [LangPairKey(source: en, target: zhHans): .installed]
        )

        let resolution = try await AppleTranslator.resolveLanguagePair(
            source: en,
            target: zhHans,
            availability: mock
        )
        XCTAssertEqual(resolution, .installed(source: en, target: zhHans))
        let supportedCalls = await mock.supportedLanguagesCallCount
        XCTAssertEqual(supportedCalls, 0)
    }

    func testFallbackFromEnToZhHansResolvesToEnGBAndZhHansCN() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let en = Locale.Language(identifier: "en")
        let enUS = Locale.Language(identifier: "en-US")
        let enGB = Locale.Language(identifier: "en-GB")
        let zhHans = Locale.Language(identifier: "zh-Hans")
        let zhHansCN = Locale.Language(identifier: "zh-Hans-CN")

        let mock = MockLanguageAvailabilityChecker(
            supported: [enUS, enGB, zhHansCN],
            statuses: [
                LangPairKey(source: en, target: zhHans): .supported,
                LangPairKey(source: en, target: zhHansCN): .supported,
                LangPairKey(source: enUS, target: zhHans): .supported,
                LangPairKey(source: enUS, target: zhHansCN): .supported,
                LangPairKey(source: enGB, target: zhHans): .supported,
                LangPairKey(source: enGB, target: zhHansCN): .installed,
            ]
        )

        let resolution = try await AppleTranslator.resolveLanguagePair(
            source: en,
            target: zhHans,
            availability: mock
        )
        XCTAssertEqual(resolution, .installed(source: enGB, target: zhHansCN))
    }

    func testScriptPreservationZhHansNeverFallsBackToZhHantAndViceVersa() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let en = Locale.Language(identifier: "en")
        let zhHans = Locale.Language(identifier: "zh-Hans")
        let zhHant = Locale.Language(identifier: "zh-Hant")
        let zhHansCN = Locale.Language(identifier: "zh-Hans-CN")
        let zhHantTW = Locale.Language(identifier: "zh-Hant-TW")

        // Only zh-Hant-TW is installed, requesting zh-Hans must NOT fall back to zh-Hant-TW
        let mockHans = MockLanguageAvailabilityChecker(
            supported: [en, zhHantTW],
            statuses: [
                LangPairKey(source: en, target: zhHans): .supported,
                LangPairKey(source: en, target: zhHantTW): .installed,
            ]
        )
        let hansResolution = try await AppleTranslator.resolveLanguagePair(
            source: en,
            target: zhHans,
            availability: mockHans
        )
        XCTAssertEqual(hansResolution, .needsDownload(source: en, target: zhHans))

        // Only zh-Hans-CN is installed, requesting zh-Hant must NOT fall back to zh-Hans-CN
        let mockHant = MockLanguageAvailabilityChecker(
            supported: [en, zhHansCN],
            statuses: [
                LangPairKey(source: en, target: zhHant): .supported,
                LangPairKey(source: en, target: zhHansCN): .installed,
            ]
        )
        let hantResolution = try await AppleTranslator.resolveLanguagePair(
            source: en,
            target: zhHant,
            availability: mockHant
        )
        XCTAssertEqual(hantResolution, .needsDownload(source: en, target: zhHant))
    }

    func testUnsupportedPairThrowsUnsupportedError() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let zhHans = Locale.Language(identifier: "zh-Hans")
        let zhHant = Locale.Language(identifier: "zh-Hant")
        let mock = MockLanguageAvailabilityChecker(
            supported: [zhHans, zhHant],
            statuses: [LangPairKey(source: zhHans, target: zhHant): .unsupported]
        )

        do {
            _ = try await AppleTranslator.resolveLanguagePair(
                source: zhHans,
                target: zhHant,
                availability: mock
            )
            XCTFail("Expected unsupportedPair")
        } catch let error as AppleTranslatorError {
            XCTAssertEqual(error, .unsupportedPair(source: "简体中文", target: "繁体中文"))
        }
    }

    func testAutoSourceResolvesTargetVariantWhenNeeded() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let zhHans = Locale.Language(identifier: "zh-Hans")
        let zhHansCN = Locale.Language(identifier: "zh-Hans-CN")
        let mock = MockLanguageAvailabilityChecker(
            supported: [zhHansCN],
            statuses: [:]
        )

        let resolution = try await AppleTranslator.resolveLanguagePair(
            source: nil,
            target: zhHans,
            availability: mock
        )
        XCTAssertEqual(resolution, .installed(source: nil, target: zhHansCN))
    }

    func testSupportedPairWithoutInstalledVariantReturnsNeedsDownload() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let ja = Locale.Language(identifier: "ja")
        let zhHans = Locale.Language(identifier: "zh-Hans")
        let mock = MockLanguageAvailabilityChecker(
            supported: [ja, zhHans],
            statuses: [LangPairKey(source: ja, target: zhHans): .supported]
        )

        let resolution = try await AppleTranslator.resolveLanguagePair(
            source: ja,
            target: zhHans,
            availability: mock
        )
        XCTAssertEqual(resolution, .needsDownload(source: ja, target: zhHans))
    }

    @MainActor
    func testDownloadGateOptInOneShotAndConcurrencyGuard() throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let gate = AppleTranslationDownloadGate()
        let en = Locale.Language(identifier: "en")
        let ja = Locale.Language(identifier: "ja")
        let zhHans = Locale.Language(identifier: "zh-Hans")

        // Default is denied: normal/automatic translation never pops up the sheet
        XCTAssertFalse(gate.shouldPromptDownload)
        XCTAssertThrowsError(try gate.beginDownloadPrompt(source: en, target: zhHans)) { error in
            XCTAssertEqual(error as? AppleTranslatorError, .languagePackNotInstalled(source: "英语", target: "简体中文"))
        }
        XCTAssertFalse(gate.isPromptActive)

        // Explicit opt-in allows once and consumes the flag
        gate.requestDownload()
        XCTAssertTrue(gate.shouldPromptDownload)
        try gate.beginDownloadPrompt(source: en, target: zhHans)
        XCTAssertFalse(gate.shouldPromptDownload)
        XCTAssertTrue(gate.isPromptActive)

        // Concurrent prompt while active is blocked even if requestDownload() is called
        gate.requestDownload()
        XCTAssertThrowsError(try gate.beginDownloadPrompt(source: ja, target: zhHans)) { error in
            XCTAssertEqual(error as? AppleTranslatorError, .languagePackNotInstalled(source: "日语", target: "简体中文"))
        }
        // Consume the leftover flag from the blocked call before ending prompt
        XCTAssertFalse(gate.shouldPromptDownload)

        gate.endDownloadPrompt()
        XCTAssertFalse(gate.isPromptActive)

        // Subsequent call without opt-in is denied again
        XCTAssertThrowsError(try gate.beginDownloadPrompt(source: en, target: zhHans)) { error in
            XCTAssertEqual(error as? AppleTranslatorError, .languagePackNotInstalled(source: "英语", target: "简体中文"))
        }
    }

    func testLanguageAvailabilityCacheHitInvalidationAndTTLExpiration() async throws {
        guard #available(macOS 15.0, *) else {
            throw XCTSkip("Requires macOS 15.0+")
        }

        let en = Locale.Language(identifier: "en")
        let zhHans = Locale.Language(identifier: "zh-Hans")
        let mock = MockLanguageAvailabilityChecker(
            supported: [en, zhHans],
            statuses: [LangPairKey(source: en, target: zhHans): .installed]
        )
        let clock = TestClock(now: Date(timeIntervalSince1970: 1_000_000))
        let cache = LanguageAvailabilityCache(checker: mock, ttl: 300, now: { clock.current })

        // First queries hit underlying checker
        let s1 = await cache.status(from: en, to: zhHans)
        let l1 = await cache.supportedLanguages()
        XCTAssertEqual(s1, .installed)
        XCTAssertEqual(l1, [en, zhHans])
        var statusCalls = await mock.statusCallCount
        var supportedCalls = await mock.supportedLanguagesCallCount
        XCTAssertEqual(statusCalls, 1)
        XCTAssertEqual(supportedCalls, 1)

        // Second queries within TTL hit cache
        clock.advance(by: 120)
        let s2 = await cache.status(from: en, to: zhHans)
        let l2 = await cache.supportedLanguages()
        XCTAssertEqual(s2, .installed)
        XCTAssertEqual(l2, [en, zhHans])
        statusCalls = await mock.statusCallCount
        supportedCalls = await mock.supportedLanguagesCallCount
        XCTAssertEqual(statusCalls, 1)
        XCTAssertEqual(supportedCalls, 1)

        // Invalidate forces refresh
        await cache.invalidate()
        _ = await cache.status(from: en, to: zhHans)
        _ = await cache.supportedLanguages()
        statusCalls = await mock.statusCallCount
        supportedCalls = await mock.supportedLanguagesCallCount
        XCTAssertEqual(statusCalls, 2)
        XCTAssertEqual(supportedCalls, 2)

        // TTL expiration forces refresh
        clock.advance(by: 301)
        _ = await cache.status(from: en, to: zhHans)
        _ = await cache.supportedLanguages()
        statusCalls = await mock.statusCallCount
        supportedCalls = await mock.supportedLanguagesCallCount
        XCTAssertEqual(statusCalls, 3)
        XCTAssertEqual(supportedCalls, 3)
    }
    #endif

    func testParagraphSplitAndReassemble() {
        // Double newline splits into paragraphs and preserves exact separators
        let doubleNewline = AppleTranslator.splitParagraphs("Hello\n\nWorld")
        XCTAssertTrue(doubleNewline.isMultiParagraph)
        XCTAssertEqual(doubleNewline.paragraphs, ["Hello", "World"])
        XCTAssertEqual(doubleNewline.separators, ["", "\n\n", ""])
        XCTAssertEqual(
            AppleTranslator.reassembleParagraphs(["你好", "世界"], separators: doubleNewline.separators),
            "你好\n\n世界"
        )

        // Preserves leading, trailing, and whitespace-only intermediate lines
        let padded = AppleTranslator.splitParagraphs("\n\nFirst\n\n   \n\nSecond\n\n")
        XCTAssertTrue(padded.isMultiParagraph)
        XCTAssertEqual(padded.paragraphs, ["First", "Second"])
        XCTAssertEqual(
            AppleTranslator.reassembleParagraphs(["一", "二"], separators: padded.separators),
            "\n\n一\n\n   \n\n二\n\n"
        )

        // 3+ non-empty lines without \n\n split by line
        let threeLines = AppleTranslator.splitParagraphs("Line 1\nLine 2\nLine 3")
        XCTAssertTrue(threeLines.isMultiParagraph)
        XCTAssertEqual(threeLines.paragraphs, ["Line 1", "Line 2", "Line 3"])
        XCTAssertEqual(threeLines.separators, ["", "\n", "\n", ""])
        XCTAssertEqual(
            AppleTranslator.reassembleParagraphs(["1", "2", "3"], separators: threeLines.separators),
            "1\n2\n3"
        )

        // 2 non-empty lines without \n\n stay single paragraph
        let twoLines = AppleTranslator.splitParagraphs("Line 1\nLine 2")
        XCTAssertFalse(twoLines.isMultiParagraph)
        XCTAssertEqual(twoLines.paragraphs, ["Line 1\nLine 2"])

        // Single paragraph with trailing \n\n stays single paragraph
        let singleWithTrailing = AppleTranslator.splitParagraphs("Only one\n\n")
        XCTAssertFalse(singleWithTrailing.isMultiParagraph)
    }
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct LangPairKey: Hashable, Sendable {
    let source: Locale.Language
    let target: Locale.Language
}

@available(macOS 15.0, *)
private actor MockLanguageAvailabilityChecker: LanguageAvailabilityChecking {
    let supported: [Locale.Language]
    let statuses: [LangPairKey: LanguageAvailability.Status]
    private(set) var statusCallCount = 0
    private(set) var supportedLanguagesCallCount = 0

    init(
        supported: [Locale.Language],
        statuses: [LangPairKey: LanguageAvailability.Status]
    ) {
        self.supported = supported
        self.statuses = statuses
    }

    func status(from source: Locale.Language, to target: Locale.Language?) async -> LanguageAvailability.Status {
        statusCallCount += 1
        guard let target else { return .unsupported }
        return statuses[LangPairKey(source: source, target: target)] ?? .unsupported
    }

    func supportedLanguages() async -> [Locale.Language] {
        supportedLanguagesCallCount += 1
        return supported
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(now: Date) {
        self.date = now
    }

    var current: Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        date = date.addingTimeInterval(seconds)
        lock.unlock()
    }
}
#endif
