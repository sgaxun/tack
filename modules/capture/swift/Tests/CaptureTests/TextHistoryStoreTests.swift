import Foundation
import XCTest
@testable import Capture

final class TextHistoryStoreTests: XCTestCase {
    private func makeTempStore() throws -> (store: TextHistoryStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TackTextHistoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("text_history.json")
        return (TextHistoryStore(fileURL: fileURL), dir)
    }

    func testDefaultFileURLRespectsTackConfig() {
        let custom = TextHistoryStore.defaultFileURL(environment: ["TACK_CONFIG": "/tmp/tack-custom/config.json"])
        XCTAssertEqual(custom.path, "/tmp/tack-custom/text_history.json")

        let fallback = TextHistoryStore.defaultFileURL(environment: [:])
        XCTAssertTrue(fallback.path.hasSuffix("/Library/Application Support/Tack/text_history.json"))
    }

    func testSaveLoadRoundTripAndJSONContract() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let entry = TextHistoryEntry(
            id: "entry-1",
            createdAt: 1700000123,
            kind: "ocr_translate",
            starred: true,
            sourceText: "Hello World",
            rawText: "Hello\nWorld",
            sourceLang: "en",
            targetLang: "zh-Hans",
            results: [
                TextHistoryResultItem(
                    serviceID: "openai",
                    serviceName: "OpenAI",
                    text: "你好世界",
                    isError: false
                )
            ]
        )

        store.save([entry])
        let loaded = store.load()
        XCTAssertEqual(loaded, [entry])

        // Verify exact JSON field names match Go's internal/texthistory/store.go
        let data = try Data(contentsOf: store.fileURL)
        let jsonArray = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(jsonArray.count, 1)
        let obj = jsonArray[0]
        XCTAssertEqual(obj["id"] as? String, "entry-1")
        XCTAssertEqual(obj["createdAt"] as? Int64, 1700000123)
        XCTAssertEqual(obj["kind"] as? String, "ocr_translate")
        XCTAssertEqual(obj["starred"] as? Bool, true)
        XCTAssertEqual(obj["sourceText"] as? String, "Hello World")
        XCTAssertEqual(obj["rawText"] as? String, "Hello\nWorld")
        XCTAssertEqual(obj["sourceLang"] as? String, "en")
        XCTAssertEqual(obj["targetLang"] as? String, "zh-Hans")

        let results = try XCTUnwrap(obj["results"] as? [[String: Any]])
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0]["serviceID"] as? String, "openai")
        XCTAssertEqual(results[0]["serviceName"] as? String, "OpenAI")
        XCTAssertEqual(results[0]["text"] as? String, "你好世界")
        XCTAssertEqual(results[0]["isError"] as? Bool, false)
    }

    func testRecordOCRTrimsWhitespaceAndConsecutiveDeduplicates() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertNil(store.recordOCR(sourceText: "   \n\t  ", rawText: "   "))
        XCTAssertTrue(store.load().isEmpty)

        let first = try XCTUnwrap(store.recordOCR(sourceText: "  First OCR  ", rawText: "First\nOCR"))
        XCTAssertEqual(first.sourceText, "First OCR")
        XCTAssertEqual(first.rawText, "First\nOCR")
        XCTAssertEqual(first.kind, "ocr")
        XCTAssertFalse(first.starred)

        store.toggleStar(id: first.id)
        let starredFirst = try XCTUnwrap(store.load().first)
        XCTAssertTrue(starredFirst.starred)

        // Consecutive duplicate updates createdAt and preserves starred
        let deduped = try XCTUnwrap(store.recordOCR(sourceText: "First OCR", rawText: "First\nOCR"))
        XCTAssertEqual(deduped.id, first.id)
        XCTAssertTrue(deduped.starred)
        XCTAssertEqual(store.load().count, 1)

        // Different text inserts at index 0
        let second = try XCTUnwrap(store.recordOCR(sourceText: "Second OCR", rawText: "Second OCR"))
        let all = store.load()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].id, second.id)
        XCTAssertEqual(all[1].id, first.id)
    }

    func testMaxEntriesCapPreservesStarredItems() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        var seed: [TextHistoryEntry] = []
        // Index 0 is newest, index 999 is oldest
        for i in 0..<1000 {
            let isOldestStarred = (i == 999 || i == 998)
            seed.append(TextHistoryEntry(
                id: "id-\(i)",
                createdAt: Int64(2000 - i),
                kind: "ocr",
                starred: isOldestStarred,
                sourceText: "Entry \(i)",
                rawText: "Entry \(i)",
                sourceLang: "",
                targetLang: "",
                results: []
            ))
        }
        store.save(seed)
        XCTAssertEqual(store.load().count, 1000)

        // Recording a new entry should prune id-997 (oldest non-starred) and keep id-999 and id-998
        _ = store.recordOCR(sourceText: "Newest Entry", rawText: "Newest Entry")
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1000)
        XCTAssertEqual(loaded.first?.sourceText, "Newest Entry")
        XCTAssertTrue(loaded.contains(where: { $0.id == "id-999" && $0.starred }))
        XCTAssertTrue(loaded.contains(where: { $0.id == "id-998" && $0.starred }))
        XCTAssertFalse(loaded.contains(where: { $0.id == "id-997" }))
    }

    func testToggleStarDeleteAndClearKeepStarred() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = try XCTUnwrap(store.recordOCR(sourceText: "Alpha", rawText: "Alpha"))
        let b = try XCTUnwrap(store.recordOCR(sourceText: "Beta", rawText: "Beta"))
        let c = try XCTUnwrap(store.recordOCR(sourceText: "Gamma", rawText: "Gamma"))

        store.toggleStar(id: b.id)
        XCTAssertTrue(store.load().first(where: { $0.id == b.id })?.starred == true)

        store.delete(id: a.id)
        XCTAssertEqual(store.load().map(\.id), [c.id, b.id])

        store.clear(keepStarred: true)
        XCTAssertEqual(store.load().map(\.id), [b.id])

        store.clear(keepStarred: false)
        XCTAssertTrue(store.load().isEmpty)
    }

    func testWritesPostChangedNotification() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exp = expectation(forNotification: TextHistoryStore.changedNotification, object: nil)
        _ = store.recordOCR(sourceText: "Notify me", rawText: "Notify me")
        wait(for: [exp], timeout: 2.0)
    }
}
