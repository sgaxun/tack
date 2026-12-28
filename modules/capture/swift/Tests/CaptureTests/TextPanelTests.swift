import AppKit
import CoreImage
import XCTest
@testable import Capture

final class TextPanelTests: XCTestCase {
    private func makeFixtureImage(width: Int = 240, height: Int = 120) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let ci = CIImage(color: .white).cropped(to: bounds)
        return try XCTUnwrap(CIContext().createCGImage(ci, from: bounds))
    }

    @MainActor
    private func makePanel() throws -> (panel: TextPanel, board: NSPasteboard, defaults: UserDefaults, suite: String) {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let suite = "Tack.TextPanelTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let panel = TextPanel(board: board, defaults: defaults)
        return (panel, board, defaults, suite)
    }

    @MainActor
    func testShowLoadingToUpdateResultAndHideReleasesImage() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        let image = try makeFixtureImage()
        panel.showLoading(image: image, anchorRect: CGRect(x: 100, y: 400, width: 200, height: 80)) { _ in }
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.isLoading)
        XCTAssertTrue(panel.hasImageReference)

        let result = OCRRecognitionResult(
            lines: [
                OCRLine(text: "Hello", minX: 0.1, minY: 0.8, width: 0.3, height: 0.1),
                OCRLine(text: "World", minX: 0.1, minY: 0.6, width: 0.3, height: 0.1)
            ],
            rawText: "Hello\nWorld",
            paragraphText: "Hello World"
        )
        panel.updateResult(result)
        XCTAssertFalse(panel.isLoading)
        XCTAssertEqual(panel.currentText, "Hello World")
        XCTAssertEqual(panel.statsText, "11 字 · 1 行")

        panel.hide()
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isLoading)
        XCTAssertFalse(panel.hasImageReference)
        XCTAssertEqual(panel.currentText, "")
    }

    @MainActor
    func testSmartParagraphToggleAndPersistence() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        // Default is enabled
        XCTAssertTrue(panel.smartParagraph)

        let image = try makeFixtureImage()
        let result = OCRRecognitionResult(
            lines: [
                OCRLine(text: "Line 1", minX: 0.1, minY: 0.8, width: 0.4, height: 0.1),
                OCRLine(text: "Line 2", minX: 0.1, minY: 0.6, width: 0.4, height: 0.1)
            ],
            rawText: "Line 1\nLine 2",
            paragraphText: "Line 1 Line 2"
        )
        panel.showLoading(image: image) { _ in }
        panel.updateResult(result)
        XCTAssertEqual(panel.currentText, "Line 1 Line 2")

        panel.toggleSmartParagraph()
        XCTAssertFalse(panel.smartParagraph)
        XCTAssertEqual(defaults.object(forKey: TextPanel.smartParagraphKey) as? Bool, false)
        XCTAssertEqual(panel.currentText, "Line 1\nLine 2")
        XCTAssertEqual(panel.statsText, "13 字 · 2 行")

        // Verify persistence across new instance
        let reloaded = TextPanel(board: board, defaults: defaults)
        XCTAssertFalse(reloaded.smartParagraph)
        reloaded.hide()
    }

    @MainActor
    func testOriginalImageCollapseDefaultAndTogglePersistence() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        // Default is collapsed (false)
        XCTAssertFalse(panel.showImage)

        let image = try makeFixtureImage()
        panel.showLoading(image: image) { _ in }
        XCTAssertEqual(panel.panelFrame.width, 500, accuracy: 1)

        panel.toggleImage()
        XCTAssertTrue(panel.showImage)
        XCTAssertEqual(defaults.bool(forKey: TextPanel.showImageKey), true)
        XCTAssertEqual(panel.panelFrame.width, 760, accuracy: 1)

        // Verify persistence across new instance
        let reloaded = TextPanel(board: board, defaults: defaults)
        XCTAssertTrue(reloaded.showImage)
        reloaded.hide()
    }

    @MainActor
    func testResultSectionsSlotVisibilityAndMode() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        XCTAssertEqual(panel.mode, .ocr)
        XCTAssertFalse(panel.isResultSlotVisible)

        let section = TextPanelResultSection(
            id: "openai",
            title: "OpenAI 翻译",
            body: "你好，世界",
            isStreaming: false,
            isError: false
        )
        panel.setMode(.translate)
        panel.setResultSections([section])
        XCTAssertEqual(panel.mode, .translate)
        XCTAssertTrue(panel.isResultSlotVisible)
        XCTAssertEqual(panel.resultSections, [section])

        panel.setMode(.ocr)
        panel.setResultSections([])
        XCTAssertFalse(panel.isResultSlotVisible)
    }

    @MainActor
    func testAutoCopyCarriesOverSharedQRKey() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        board.setString("before", forType: .string)
        let image = try makeFixtureImage()
        let result = OCRRecognitionResult(
            lines: [OCRLine(text: "Tack OCR", minX: 0, minY: 0, width: 1, height: 1)],
            rawText: "Tack OCR",
            paragraphText: "Tack OCR"
        )

        panel.showLoading(image: image) { _ in }
        panel.updateResult(result)
        XCTAssertEqual(board.string(forType: .string), "before")

        defaults.set(true, forKey: TextPanel.autoCopyKey)
        panel.updateResult(result)
        XCTAssertEqual(board.string(forType: .string), "Tack OCR")
        XCTAssertEqual(panel.statusText, "已自动拷贝")
    }

    func testSmartCJKAwareRemoveNewlines() {
        let mixed = "第一行中文\n第二行中文\nHello\nWorld"
        XCTAssertEqual(TextPanel.removeNewlines(mixed), "第一行中文第二行中文Hello World")
    }

    @MainActor
    func testPinStateTogglesAndPersistsUntilUnpinned() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        XCTAssertFalse(panel.isPinned)
        panel.togglePin()
        XCTAssertTrue(panel.isPinned)
        panel.togglePin()
        XCTAssertFalse(panel.isPinned)
    }

    @MainActor
    func testLoadHistoryEntryForOCRAndTranslateResults() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        // First put an image in the panel to confirm loadHistoryEntry clears it
        let image = try makeFixtureImage()
        panel.showLoading(image: image) { _ in }
        XCTAssertTrue(panel.hasImageReference)

        let ocrEntry = TextHistoryEntry(
            id: "h-1",
            createdAt: 1700000000,
            kind: "ocr",
            starred: false,
            sourceText: "Line 1 Line 2",
            rawText: "Line 1\nLine 2",
            sourceLang: "",
            targetLang: "",
            results: []
        )
        panel.loadHistoryEntry(ocrEntry)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isLoading)
        XCTAssertFalse(panel.hasImageReference)
        XCTAssertEqual(panel.mode, .ocr)
        XCTAssertFalse(panel.isResultSlotVisible)
        XCTAssertEqual(panel.currentText, "Line 1 Line 2")

        // Toggling smartParagraph switches to rawText
        panel.toggleSmartParagraph()
        XCTAssertEqual(panel.currentText, "Line 1\nLine 2")

        // Loading a translate entry renders results into resultStack
        let translateEntry = TextHistoryEntry(
            id: "h-2",
            createdAt: 1700000100,
            kind: "ocr_translate",
            starred: true,
            sourceText: "Hello World",
            rawText: "Hello World",
            sourceLang: "en",
            targetLang: "zh-Hans",
            results: [
                TextHistoryResultItem(
                    serviceID: "deepl",
                    serviceName: "DeepL",
                    text: "你好，世界",
                    isError: false
                )
            ]
        )
        panel.loadHistoryEntry(translateEntry)
        XCTAssertEqual(panel.mode, .translate)
        XCTAssertTrue(panel.isResultSlotVisible)
        XCTAssertEqual(panel.resultSections.count, 1)
        XCTAssertEqual(panel.resultSections[0].title, "DeepL")
        XCTAssertEqual(panel.resultSections[0].body, "你好，世界")
    }

    @MainActor
    func testPlanAHandleExternalDismissRespectsPinnedAndLoading() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        let image = try makeFixtureImage()
        panel.showLoading(image: image) { _ in }
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.isLoading)

        // Does NOT hide while isLoading
        panel.handleExternalDismiss()
        XCTAssertTrue(panel.isVisible)

        let result = OCRRecognitionResult(
            lines: [OCRLine(text: "Done", minX: 0, minY: 0, width: 1, height: 1)],
            rawText: "Done",
            paragraphText: "Done"
        )
        panel.updateResult(result)
        XCTAssertFalse(panel.isLoading)

        // Stays visible when pinned
        panel.togglePin()
        XCTAssertTrue(panel.isPinned)
        panel.handleExternalDismiss()
        XCTAssertTrue(panel.isVisible)

        // Hides when unpinned
        panel.togglePin()
        XCTAssertFalse(panel.isPinned)
        panel.handleExternalDismiss()
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    func testTranslateModeDualAutoDefaultAndInPlaceStreamingUpdate() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        panel.showTranslate(sessionID: "sess-1", text: "", sourceLang: "", targetLang: "", focusInput: true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.mode, .translate)
        XCTAssertEqual(panel.currentSourceLang, "auto")
        XCTAssertEqual(panel.currentTargetLang, "auto")

        let idle = [
            TextPanelResultSection(id: "apple", title: "系统翻译", body: "", isStreaming: false, isError: false),
            TextPanelResultSection(id: "chatgpt", title: "OpenAI", body: "", isStreaming: false, isError: false)
        ]
        panel.updateTranslateSections(sessionID: "sess-1", sections: idle)
        XCTAssertTrue(panel.isResultSlotVisible)
        XCTAssertEqual(panel.resultSections.count, 2)

        // Mismatched sessionID is ignored
        panel.updateTranslateSections(
            sessionID: "other",
            sections: [TextPanelResultSection(id: "apple", title: "系统翻译", body: "ignored", isStreaming: false, isError: false)]
        )
        XCTAssertEqual(panel.resultSections[0].body, "")

        // Streaming update for matching sessionID updates in place
        let streaming = [
            TextPanelResultSection(id: "apple", title: "系统翻译", body: "你好", isStreaming: true, isError: false),
            TextPanelResultSection(id: "chatgpt", title: "OpenAI", body: "", isStreaming: true, isError: false)
        ]
        panel.updateTranslateSections(sessionID: "sess-1", sections: streaming)
        XCTAssertEqual(panel.resultSections[0].body, "你好")
        XCTAssertTrue(panel.resultSections[0].isStreaming)
    }

    func testClampedFrameTopLeftNeverClipsBelowVisibleFrameMinY() {
        let visible = NSRect(x: 0, y: 40, width: 1440, height: 860)
        let size = NSSize(width: 500, height: 420)
        // Top-left placed near the bottom of the screen so bottom edge would clip below visible.minY
        let rawTopLeft = NSPoint(x: 100, y: 200)
        let clamped = TextPanel.clampedFrameTopLeft(rawTopLeft, size: size, inside: visible)
        let bottomY = clamped.y - size.height
        XCTAssertGreaterThanOrEqual(bottomY, visible.minY + 12)
        XCTAssertLessThanOrEqual(clamped.y, visible.maxY - 12)
    }

    func testShortEnglishIdentifierDetectionAndCaseConversion() {
        XCTAssertTrue(TextPanel.isShortEnglishIdentifierCandidate("hello world"))
        XCTAssertTrue(TextPanel.isShortEnglishIdentifierCandidate("user-profile-name"))
        XCTAssertFalse(TextPanel.isShortEnglishIdentifierCandidate("你好世界"))
        XCTAssertFalse(TextPanel.isShortEnglishIdentifierCandidate("this is a sentence with more than six words here"))

        XCTAssertEqual(TextPanel.toCamelCase("hello world"), "helloWorld")
        XCTAssertEqual(TextPanel.toSnakeCase("hello world"), "hello_world")
        XCTAssertEqual(TextPanel.toCamelCase("User-Profile Name"), "userProfileName")
        XCTAssertEqual(TextPanel.toSnakeCase("User-Profile Name"), "user_profile_name")
    }

    @MainActor
    func testShowTranslateFocusInputDoesNotActivateApp() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        let wasActive = NSRunningApplication.current.isActive
        panel.showTranslate(
            sessionID: "input-1",
            text: "",
            sourceLang: "auto",
            targetLang: "auto",
            focusInput: true
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(NSRunningApplication.current.isActive, wasActive)
        XCTAssertEqual(panel.mode, .translate)
    }

    @MainActor
    func testInputPlaceholderHidesDuringIMEMarkedText() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        panel.showTranslate(
            sessionID: "ime-1",
            text: "",
            sourceLang: "auto",
            targetLang: "auto",
            focusInput: true
        )
        XCTAssertTrue(panel.isInputPlaceholderVisible)

        panel.inputTextView.setMarkedText(
            "ce'u",
            selectedRange: NSRange(location: 4, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertFalse(panel.isInputPlaceholderVisible)

        panel.inputTextView.setMarkedText(
            "",
            selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(panel.isInputPlaceholderVisible)
    }

    @MainActor
    func testAppleDownloadButtonVisibilityBySectionState() throws {
        let (panel, board, defaults, suite) = try makePanel()
        defer {
            panel.hide()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }

        panel.showTranslate(sessionID: "dl-1", text: "Hello", sourceLang: "en", targetLang: "zh-Hans", focusInput: false)

        // Apple missing language pack error -> download button visible
        panel.updateTranslateSections(sessionID: "dl-1", sections: [
            TextPanelResultSection(
                id: "apple",
                title: "系统翻译",
                body: "离线语言包尚未下载（需要「英语」与「简体中文」），下载一次后即可免费离线使用。",
                isStreaming: false,
                isError: true
            ),
            TextPanelResultSection(
                id: "deepl",
                title: "DeepL",
                body: "离线语言包尚未下载",
                isStreaming: false,
                isError: true
            )
        ])
        XCTAssertTrue(panel.isDownloadButtonVisible(forServiceID: "apple"))
        XCTAssertFalse(panel.isDownloadButtonVisible(forServiceID: "deepl"))

        // Apple normal result -> download button hidden
        panel.updateTranslateSections(sessionID: "dl-1", sections: [
            TextPanelResultSection(
                id: "apple",
                title: "系统翻译",
                body: "你好",
                isStreaming: false,
                isError: false
            )
        ])
        XCTAssertFalse(panel.isDownloadButtonVisible(forServiceID: "apple"))

        // Apple other error -> download button hidden
        panel.updateTranslateSections(sessionID: "dl-1", sections: [
            TextPanelResultSection(
                id: "apple",
                title: "系统翻译",
                body: "Apple 离线翻译超时，请检查离线语言包或重试。",
                isStreaming: false,
                isError: true
            )
        ])
        XCTAssertFalse(panel.isDownloadButtonVisible(forServiceID: "apple"))
    }
}
