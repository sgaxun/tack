import CoreServices
import Foundation
import NaturalLanguage

enum LanguageDetector {
    private static let languageMap: [NLLanguage: String] = [
        .simplifiedChinese: "zh-Hans",
        .traditionalChinese: "zh-Hant",
        .english: "en",
        .japanese: "ja",
        .korean: "ko",
        .french: "fr",
        .german: "de",
        .spanish: "es",
        .russian: "ru",
    ]

    static func detect(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "auto" }

        // Kana (Hiragana / Katakana) unambiguously identifies Japanese even in short mixed text.
        if containsKana(trimmed) {
            return "ja"
        }

        // Hangul unambiguously identifies Korean.
        if containsHangul(trimmed) {
            return "ko"
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)

        if let dominant = recognizer.dominantLanguage,
           let mapped = languageMap[dominant] {
            // NLLanguageRecognizer can over-weight ASCII tokens in mixed CJK+English text
            // (e.g. "我正在使用 Swift 和 Xcode 开发 macOS 应用程序。").
            if mapped == "en" {
                let (cjkCount, latinCount) = cjkAndLatinCounts(trimmed)
                if cjkCount >= 2, cjkCount * 3 >= latinCount {
                    return detectChineseScript(trimmed)
                }
            }
            return mapped
        }

        // Check top hypotheses in case dominantLanguage was undetermined or outside the 9 primary languages
        // while a supported language has strong signal.
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        if let bestSupported = hypotheses
            .compactMap({ lang, prob -> (String, Double)? in
                guard let code = languageMap[lang], prob >= 0.25 else { return nil }
                return (code, prob)
            })
            .max(by: { $0.1 < $1.1 }) {
            return bestSupported.0
        }

        return fallbackByUnicodeScript(trimmed)
    }

    static func lookupDictionary(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 32,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }

        let nsText = trimmed as NSString
        let range = CFRange(location: 0, length: nsText.length)
        guard let rawRef = DCSCopyTextDefinition(nil, nsText as CFString, range) else {
            return nil
        }

        let raw = rawRef.takeRetainedValue() as String
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let maxLength = 1200
        if cleaned.count <= maxLength {
            return cleaned
        }
        return String(cleaned.prefix(maxLength - 1)) + "…"
    }

    private static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3040...0x309F).contains(v) // Hiragana
                || (0x30A0...0x30FF).contains(v) // Katakana
                || (0x31F0...0x31FF).contains(v) // Katakana Phonetic Extensions
                || (0xFF65...0xFF9F).contains(v) // Halfwidth Katakana
        }
    }

    private static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0xAC00...0xD7AF).contains(v) // Hangul Syllables
                || (0x1100...0x11FF).contains(v) // Hangul Jamo
                || (0x3130...0x318F).contains(v) // Hangul Compatibility Jamo
        }
    }

    private static func fallbackByUnicodeScript(_ text: String) -> String {
        var hasCJK = false
        var hasCyrillic = false
        var hasLatin = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hasCJK = true
            } else if (0x0400...0x04FF).contains(v) {
                hasCyrillic = true
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                hasLatin = true
            }
        }

        if hasCJK { return "zh-Hans" }
        if hasCyrillic { return "ru" }
        if hasLatin { return "en" }
        return "auto"
    }

    private static func cjkAndLatinCounts(_ text: String) -> (cjk: Int, latin: Int) {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                latin += 1
            }
        }
        return (cjk, latin)
    }

    private static func detectChineseScript(_ text: String) -> String {
        let cjkOnly = String(text.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
        })
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(cjkOnly)
        if recognizer.dominantLanguage == .traditionalChinese {
            return "zh-Hant"
        }
        return "zh-Hans"
    }
}
