import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics

enum SelectionGrabber {
    @MainActor
    static func grabSelectedText() async throws -> String {
        if AXIsProcessTrusted(), let axText = readFocusedAXSelectedText(), !axText.isEmpty {
            return axText
        }
        return try await copySelectionViaPasteboard()
    }

    private static func readFocusedAXSelectedText() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusStatus == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let focusedElement = focusedRef as! AXUIElement
        var selectedRef: CFTypeRef?
        let textStatus = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        )
        guard textStatus == .success, let text = selectedRef as? String else {
            return nil
        }
        return text
    }

    @MainActor
    private static func copySelectionViaPasteboard() async throws -> String {
        let board = NSPasteboard.general
        let snapshot = snapshotPasteboard(board)
        let initialChangeCount = board.changeCount

        postCmdC()

        let backoffMillis: [UInt64] = [2, 3, 5, 8, 12, 15, 15, 15, 15, 15, 15, 15, 15, 15]
        var copied = ""
        for delayMs in backoffMillis {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: delayMs * 1_000_000)
            if board.changeCount != initialChangeCount {
                copied = board.string(forType: .string) ?? ""
                break
            }
        }

        if board.changeCount != initialChangeCount {
            restorePasteboard(board, snapshot: snapshot)
        }
        return copied
    }

    private static func postCmdC() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode: CGKeyCode = 8 // kVK_ANSI_C
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
    }

    @MainActor
    private static func snapshotPasteboard(_ board: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = board.pasteboardItems else { return [] }
        let maxBytes = 16 * 1024 * 1024
        var totalBytes = 0
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    guard data.count <= maxBytes, totalBytes + data.count <= maxBytes else {
                        continue
                    }
                    totalBytes += data.count
                    dict[type] = data
                }
            }
            return dict
        }
    }

    @MainActor
    private static func restorePasteboard(_ board: NSPasteboard, snapshot: [[NSPasteboard.PasteboardType: Data]]) {
        board.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.compactMap { entry in
            guard !entry.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            board.writeObjects(items)
        }
    }
}
