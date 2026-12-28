import XCTest
@testable import Capture

final class LanguageDetectorTests: XCTestCase {
    func testDetectsSupportedLanguages() {
        XCTAssertEqual(LanguageDetector.detect("今天天气真不错，我们去公园散步吧。"), "zh-Hans")
        XCTAssertEqual(LanguageDetector.detect("今天天氣真不錯，我們去公園散步吧。"), "zh-Hant")
        XCTAssertEqual(LanguageDetector.detect("こんにちは、今日はいい天気ですね。"), "ja")
        XCTAssertEqual(LanguageDetector.detect("東京タワーへ行きました。"), "ja")
        XCTAssertEqual(LanguageDetector.detect("안녕하세요, 오늘 날씨가 정말 좋네요."), "ko")
        XCTAssertEqual(LanguageDetector.detect("The quick brown fox jumps over the lazy dog."), "en")
        XCTAssertEqual(LanguageDetector.detect("Bonjour, comment allez-vous aujourd'hui ?"), "fr")
        XCTAssertEqual(LanguageDetector.detect("Guten Tag, wie geht es Ihnen heute?"), "de")
        XCTAssertEqual(LanguageDetector.detect("Hola, ¿cómo estás hoy? Hace buen tiempo."), "es")
        XCTAssertEqual(LanguageDetector.detect("Привет, как у тебя сегодня дела?"), "ru")
    }

    func testDetectsMixedAndShortFallbackInputs() {
        XCTAssertEqual(LanguageDetector.detect("我正在使用 Swift 和 Xcode 开发 macOS 应用程序。"), "zh-Hans")
        XCTAssertEqual(LanguageDetector.detect("あ"), "ja")
        XCTAssertEqual(LanguageDetector.detect("hi"), "en")
        XCTAssertEqual(LanguageDetector.detect("中"), "zh-Hans")
        XCTAssertEqual(LanguageDetector.detect(""), "auto")
        XCTAssertEqual(LanguageDetector.detect("   \n\t "), "auto")
    }

    func testLookupDictionaryRejectsInvalidQueriesAndBoundsOutput() {
        XCTAssertNil(LanguageDetector.lookupDictionary(""))
        XCTAssertNil(LanguageDetector.lookupDictionary("   \n  "))
        XCTAssertNil(LanguageDetector.lookupDictionary("two words"))
        XCTAssertNil(LanguageDetector.lookupDictionary("hello\nworld"))
        XCTAssertNil(LanguageDetector.lookupDictionary(String(repeating: "a", count: 33)))

        if let def = LanguageDetector.lookupDictionary("apple") {
            XCTAssertFalse(def.isEmpty)
            XCTAssertLessThanOrEqual(def.count, 1200)
        }
    }
}
