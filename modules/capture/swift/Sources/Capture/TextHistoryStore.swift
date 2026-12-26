import Foundation

struct TextHistoryResultItem: Codable, Equatable, Sendable {
    let serviceID: String
    let serviceName: String
    let text: String
    let isError: Bool
}

struct TextHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let createdAt: Int64
    let kind: String
    var starred: Bool
    let sourceText: String
    let rawText: String
    let sourceLang: String
    let targetLang: String
    let results: [TextHistoryResultItem]
}

final class TextHistoryStore: @unchecked Sendable {
    static let shared = TextHistoryStore()
    static let changedNotification = Notification.Name("dev.sgaxun.tack.textHistoryChanged")
    static let maxEntries = 1000

    let fileURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()
    private let decoder = JSONDecoder()

    convenience init() {
        self.init(fileURL: Self.defaultFileURL())
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        if let rawConfig = environment["TACK_CONFIG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawConfig.isEmpty {
            return URL(fileURLWithPath: rawConfig)
                .deletingLastPathComponent()
                .appendingPathComponent("text_history.json")
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Tack", isDirectory: true)
            .appendingPathComponent("text_history.json")
    }

    func load() -> [TextHistoryEntry] {
        lock.withLock {
            loadUnlocked()
        }
    }

    @discardableResult
    func recordOCR(sourceText: String, rawText: String) -> TextHistoryEntry? {
        let trimmedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else { return nil }
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRaw = trimmedRaw.isEmpty ? trimmedSource : trimmedRaw
        let now = Int64(Date().timeIntervalSince1970)

        let recorded: TextHistoryEntry? = lock.withLock {
            var entries = loadUnlocked()
            let entry: TextHistoryEntry
            if let first = entries.first, first.kind == "ocr", first.sourceText == trimmedSource {
                entry = TextHistoryEntry(
                    id: first.id,
                    createdAt: now,
                    kind: "ocr",
                    starred: first.starred,
                    sourceText: trimmedSource,
                    rawText: effectiveRaw,
                    sourceLang: "",
                    targetLang: "",
                    results: []
                )
                entries[0] = entry
            } else {
                entry = TextHistoryEntry(
                    id: UUID().uuidString,
                    createdAt: now,
                    kind: "ocr",
                    starred: false,
                    sourceText: trimmedSource,
                    rawText: effectiveRaw,
                    sourceLang: "",
                    targetLang: "",
                    results: []
                )
                entries.insert(entry, at: 0)
                pruneUnlocked(&entries)
            }
            guard saveUnlocked(entries) else { return nil }
            return entry
        }

        if recorded != nil {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
        return recorded
    }

    func toggleStar(id: String) {
        let didWrite = lock.withLock {
            var entries = loadUnlocked()
            guard let idx = entries.firstIndex(where: { $0.id == id }) else { return false }
            entries[idx].starred.toggle()
            return saveUnlocked(entries)
        }
        if didWrite {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    func delete(id: String) {
        let didWrite = lock.withLock {
            var entries = loadUnlocked()
            let before = entries.count
            entries.removeAll { $0.id == id }
            guard entries.count != before else { return false }
            return saveUnlocked(entries)
        }
        if didWrite {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    func clear(keepStarred: Bool = true) {
        let didWrite = lock.withLock {
            var entries = loadUnlocked()
            let before = entries.count
            if keepStarred {
                entries.removeAll { !$0.starred }
            } else {
                entries.removeAll()
            }
            guard entries.count != before else { return false }
            return saveUnlocked(entries)
        }
        if didWrite {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    func save(_ entries: [TextHistoryEntry]) {
        let didWrite = lock.withLock {
            var normalized = entries
            pruneUnlocked(&normalized)
            return saveUnlocked(normalized)
        }
        if didWrite {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    // MARK: - Private Helpers

    private func loadUnlocked() -> [TextHistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return []
        }
        return (try? decoder.decode([TextHistoryEntry].self, from: data)) ?? []
    }

    private func saveUnlocked(_ entries: [TextHistoryEntry]) -> Bool {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func pruneUnlocked(_ entries: inout [TextHistoryEntry]) {
        guard entries.count > Self.maxEntries else { return }
        var idx = entries.count - 1
        while entries.count > Self.maxEntries && idx >= 0 {
            if !entries[idx].starred {
                entries.remove(at: idx)
            }
            idx -= 1
        }
    }
}
