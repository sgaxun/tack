import Foundation

enum OCRParagraphProcessor {
    static func sortReadingOrder(_ lines: [OCRLine]) -> [OCRLine] {
        guard lines.count > 1 else { return lines }

        if let (leftColumn, rightColumn) = splitTwoColumns(lines) {
            return sortSingleColumnReadingOrder(leftColumn) + sortSingleColumnReadingOrder(rightColumn)
        }
        return sortSingleColumnReadingOrder(lines)
    }

    private static func splitTwoColumns(_ lines: [OCRLine]) -> ([OCRLine], [OCRLine])? {
        guard lines.count >= 4 else { return nil }

        let sortedByMinX = lines.sorted {
            if $0.minX != $1.minX { return $0.minX < $1.minX }
            return $0.maxX < $1.maxX
        }

        var runningMaxX = sortedByMinX[0].maxX
        var bestSplitIndex: Int?
        var bestGutter: Double = 0

        for i in 1..<sortedByMinX.count {
            let gutter = sortedByMinX[i].minX - runningMaxX
            let leftCount = i
            let rightCount = sortedByMinX.count - i
            if gutter >= 0.06, leftCount >= 2, rightCount >= 2, gutter > bestGutter {
                bestGutter = gutter
                bestSplitIndex = i
            }
            if sortedByMinX[i].maxX > runningMaxX {
                runningMaxX = sortedByMinX[i].maxX
            }
        }

        guard let split = bestSplitIndex else { return nil }
        return (Array(sortedByMinX[..<split]), Array(sortedByMinX[split...]))
    }

    private static func sortSingleColumnReadingOrder(_ lines: [OCRLine]) -> [OCRLine] {
        guard lines.count > 1 else { return lines }

        // Sort top-to-bottom (descending midY in Vision's bottom-up coordinates),
        // then left-to-right (ascending minX) as a deterministic tie-breaker.
        let byVertical = lines.sorted {
            if $0.midY != $1.midY { return $0.midY > $1.midY }
            return $0.minX < $1.minX
        }

        // Group into visual rows using a deterministic anchor so sorting is a strict weak order.
        var rows: [[OCRLine]] = []
        var rowAnchor: OCRLine?
        for line in byVertical {
            if let anchor = rowAnchor, isSameVisualLine(anchor, line) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
                rowAnchor = line
            }
        }

        return rows.flatMap { row in
            row.sorted { $0.minX < $1.minX }
        }
    }

    static func raw(_ lines: [OCRLine]) -> String {
        let sorted = sortReadingOrder(lines)
        return sorted.map(\.text).joined(separator: "\n")
    }

    static func format(_ lines: [OCRLine]) -> String {
        let sorted = sortReadingOrder(lines)
        guard !sorted.isEmpty else { return "" }
        if sorted.count == 1 { return sorted[0].text }

        let heights = sorted.map(\.height).filter { $0 > 0 }.sorted()
        let medianHeight: Double = heights.isEmpty ? 0.02 : heights[heights.count / 2]

        let widths = sorted.map(\.width).filter { $0 > 0 }.sorted()
        let typicalWidth: Double = widths.isEmpty ? 0 : widths[min(widths.count - 1, Int(Double(widths.count) * 0.75))]

        var paragraphs: [String] = []
        var current = sorted[0].text
        var inCodeBlock = isCodeLikeLine(sorted[0].text)

        for idx in 1..<sorted.count {
            let prev = sorted[idx - 1]
            let next = sorted[idx]

            if isSameVisualLine(prev, next) {
                current = joinLines(current, next.text)
                continue
            }

            let verticalGap = prev.minY - next.maxY
            let nextIsCode = isCodeLikeLine(next.text)
            let normalLineSpacing = verticalGap <= 0.55 * medianHeight

            if normalLineSpacing && ((inCodeBlock && nextIsCode) || (isCodeLikeLine(prev.text) && nextIsCode) || (inCodeBlock && abs(next.minX - prev.minX) > 0.5 * medianHeight)) {
                current += "\n" + next.text
                inCodeBlock = true
                continue
            }

            if shouldBreakParagraph(prev: prev, next: next, medianHeight: medianHeight, typicalWidth: typicalWidth) {
                paragraphs.append(current)
                current = next.text
                inCodeBlock = nextIsCode
            } else {
                current = joinLines(current, next.text)
                inCodeBlock = false
            }
        }
        paragraphs.append(current)
        return paragraphs.joined(separator: "\n\n")
    }

    static func isSameVisualLine(_ a: OCRLine, _ b: OCRLine) -> Bool {
        let minH = min(a.height, b.height)
        guard minH > 0 else { return abs(a.midY - b.midY) < 0.005 }
        return abs(a.midY - b.midY) <= 0.45 * minH
    }

    private static func shouldBreakParagraph(
        prev: OCRLine,
        next: OCRLine,
        medianHeight: Double,
        typicalWidth: Double
    ) -> Bool {
        // 1. Vertical gap significantly larger than normal line spacing.
        let verticalGap = prev.minY - next.maxY
        if verticalGap > 0.55 * medianHeight {
            return true
        }

        // 2. Previous line ends with strong sentence-ending punctuation and is noticeably shorter than typical line width.
        if endsWithStrongSentencePunctuation(prev.text) && typicalWidth > 0 && prev.width < typicalWidth * 0.82 {
            return true
        }

        // 3. Next line starts with a list marker.
        if startsWithListMarker(next.text) {
            return true
        }

        // 4. Significant left indentation shift.
        if abs(next.minX - prev.minX) > 1.2 * medianHeight {
            return true
        }

        return false
    }

    private static func endsWithStrongSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return "。！？.!?:：".contains(last)
    }

    static func startsWithListMarker(_ text: String) -> Bool {
        let trimmed = text.drop(while: { $0.isWhitespace })
        let bulletPrefixes = ["- ", "• ", "* ", "· ", "◦ ", "▪ ", "▪︎ ", "— "]
        for prefix in bulletPrefixes where trimmed.hasPrefix(prefix) {
            return true
        }

        // Match numbered list markers like "1. ", "12. ", "1、", "1) ", "1）"
        var digitCount = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
            digitCount += 1
            if digitCount > 3 { return false }
            idx = trimmed.index(after: idx)
        }
        guard digitCount > 0, idx < trimmed.endIndex else { return false }
        let rest = trimmed[idx...]
        return rest.hasPrefix(". ") || rest.hasPrefix("、") || rest.hasPrefix(") ") || rest.hasPrefix("）")
    }

    static func joinLines(_ lhs: String, _ rhs: String) -> String {
        let left = trimTrailingWhitespace(lhs)
        let right = trimLeadingWhitespace(rhs)
        guard !left.isEmpty else { return String(right) }
        guard !right.isEmpty else { return String(left) }

        // Remove trailing soft hyphen before an ASCII letter (e.g., "infor-" + "mation" -> "information").
        if left.hasSuffix("\u{00AD}"), let firstRight = right.first, isASCIILetter(firstRight) {
            return String(left.dropLast()) + right
        }
        if left.hasSuffix("-"), left.count >= 2,
           let beforeHyphen = left.dropLast().last, isASCIILetter(beforeHyphen),
           let firstRight = right.first, isASCIILetter(firstRight) {
            return String(left.dropLast()) + right
        }

        guard let lastChar = left.last, let firstChar = right.first else {
            return String(left) + right
        }

        // CJK-to-CJK or CJK punctuation boundary: join with no space.
        if isCJKPunctuation(lastChar) || isCJKPunctuation(firstChar) {
            return String(left) + right
        }
        if isCJKCharacter(lastChar) && isCJKCharacter(firstChar) {
            return String(left) + right
        }

        return String(left) + " " + right
    }

    private static func trimTrailingWhitespace(_ s: String) -> Substring {
        var end = s.endIndex
        while end > s.startIndex {
            let prev = s.index(before: end)
            if s[prev].isWhitespace {
                end = prev
            } else {
                break
            }
        }
        return s[..<end]
    }

    private static func trimLeadingWhitespace(_ s: String) -> Substring {
        s.drop(while: \.isWhitespace)
    }

    private static func isCodeLikeLine(_ text: String) -> Bool {
        let trimmed = text.drop(while: \.isWhitespace)
        guard !trimmed.isEmpty else { return false }

        if text.hasPrefix("  ") || text.hasPrefix("\t") {
            return true
        }
        if trimmed.hasSuffix("{") || trimmed.hasSuffix("}") || trimmed.hasSuffix(";") || trimmed == "{" || trimmed == "}" {
            return true
        }

        let codePrefixes = [
            "func ", "let ", "var ", "const ", "def ", "class ", "struct ", "enum ",
            "protocol ", "import ", "return ", "if ", "else ", "for ", "while ",
            "switch ", "case ", "guard ", "private ", "public ", "static ", "//", "/*"
        ]
        for prefix in codePrefixes where trimmed.hasPrefix(prefix) {
            return true
        }

        let codeTokens = ["->", "=>", ":=", "==", "!=", "<=", ">=", "&&", "||", " = "]
        for token in codeTokens where trimmed.contains(token) {
            return true
        }

        if trimmed.contains("(") && trimmed.contains(")") && !trimmed.contains("。") && !trimmed.hasSuffix(".") {
            return true
        }

        return false
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        ch.isASCII && ch.isLetter
    }

    private static func isCJKCharacter(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF,   // CJK Unified Ideographs
                 0x3400...0x4DBF,   // CJK Extension A
                 0x20000...0x2A6DF, // CJK Extension B
                 0xF900...0xFAFF,   // CJK Compatibility Ideographs
                 0x3040...0x309F,   // Hiragana
                 0x30A0...0x30FF,   // Katakana
                 0xAC00...0xD7AF:   // Hangul Syllables
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func isCJKPunctuation(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x3000...0x303F, // CJK Symbols and Punctuation (、。〈〉《》「」『』【】 etc.)
                 0xFF01...0xFF60, // Fullwidth ASCII variants (，．！？：；（） etc.)
                 0xFFE0...0xFFE6,
                 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x00B7:
                return true
            default:
                continue
            }
        }
        return false
    }
}
