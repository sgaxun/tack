import AppKit
import ImageIO
import XCTest
@testable import Capture

final class ShelfTests: XCTestCase {
    @MainActor func testCaptureDefersHidingShelfUntilCoveredAndRestoresOnCancel() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let shelf = ShelfManager { _ in screen }
        defer { shelf.shutdown() }
        shelf.configure(mode: "hanging", display: "", hover: false,
                        duration: 0, capacity: 2, removeOnDrop: false)
        shelf.add(image())
        let ids = shelf.captureWindowIDs
        XCTAssertEqual(ids.count, 2)
        let windows = ids.compactMap { NSApp.window(withWindowNumber: Int($0)) }
        let panel = try XCTUnwrap(windows.first { !$0.ignoresMouseEvents })
        let cord = try XCTUnwrap(windows.first { $0.ignoresMouseEvents })
        XCTAssertEqual(cord.frame.width, screen.frame.width)
        XCTAssertEqual(panel.frame.width, ShelfCord.pitch)
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? ShelfView }.first)
        XCTAssertEqual(view.bounds.size, panel.frame.size)
        XCTAssertTrue(panel.contentView?.subviews.first(where: { $0 is NSVisualEffectView })?.isHidden == true)
        XCTAssertEqual(cord.contentView?.bounds.height, ShelfCord.height)
        shelf.suspend(true, untilCovered: true)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.ignoresMouseEvents)
        shelf.suspend(false)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(shelf.captureWindowIDs, ids)
        shelf.suspend(true, untilCovered: true)
        shelf.coveredBySelection()
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(cord.isVisible)
        shelf.suspend(false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(shelf.store.items.count, 1)
        XCTAssertTrue(cord.isVisible)
        shelf.configure(mode: "preview", display: "", hover: false, duration: 0, capacity: 2, removeOnDrop: false)
        XCTAssertFalse(cord.isVisible)
        XCTAssertEqual(shelf.captureWindowIDs.count, 1)
        XCTAssertEqual(view.bounds.size, panel.frame.size)
        XCTAssertTrue(panel.contentView?.subviews.first(where: { $0 is NSVisualEffectView })?.isHidden == true)
        shelf.suspend(true)
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor func testHangingShelfFitsImageAndKeepsControlsInside() throws {
        let area = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        let view = ShelfView(manager: shelf)
        for count in [1, 2, 5, 10] {
            let frame = ShelfManager.frame(for: .hanging, expanded: true, count: count,
                                           in: area)
            XCTAssertEqual(frame.maxY, area.maxY)
            XCTAssertEqual(frame.width, CGFloat(min(5, count)) * ShelfCord.pitch)
            shelf.configure(mode: "hanging", display: "", hover: false, duration: 0, capacity: 10, removeOnDrop: false)
            while shelf.store.items.count < count { shelf.add(image()) }
            view.frame = frame
            view.render(compact: false, resetScroll: true, hanging: true, single: count == 1)
            let buttons = view.subviews.compactMap { $0 as? NSButton }
            XCTAssertTrue(buttons.allSatisfy(\.isHidden))
            view.showTools(true)
            let visible = buttons.filter { !$0.isHidden }
            XCTAssertEqual(visible.count, count == 1 ? 4 : 8)
            XCTAssertTrue(visible.allSatisfy { view.bounds.contains($0.frame) })
            view.showTools(false)
            XCTAssertTrue(buttons.allSatisfy(\.isHidden))
        }
        view.frame = ShelfManager.frame(for: .mini, expanded: false, count: 2, in: area)
        view.render(compact: true, resetScroll: true)
        view.showTools(true)
        XCTAssertTrue(view.subviews.compactMap { $0 as? NSButton }.allSatisfy(\.isHidden))
    }

    @MainActor func testResumeShelfAfterAddingDuringCapture() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        var lookups = 0
        let shelf = ShelfManager { _ in lookups += 1; return screen }
        defer { shelf.shutdown() }
        shelf.configure(mode: "preview", display: "", hover: false, duration: 0, capacity: 5, removeOnDrop: false)
        shelf.add(image(6))
        shelf.suspend(true)
        lookups = 0
        shelf.add(image(7))
        XCTAssertTrue(shelf.captureWindowIDs.isEmpty)
        shelf.suspend(false)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(shelf.store.current?.width, 7)
        XCTAssertEqual(shelf.captureWindowIDs.count, 1)
    }

    @MainActor func testStackHoverAndMinimize() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let shelf = ShelfManager { _ in screen }
        defer { shelf.shutdown() }
        shelf.configure(mode: "preview", display: "", hover: false, duration: 0, capacity: 10, removeOnDrop: false)
        shelf.add(image(6))
        shelf.add(image(7))
        let id = try XCTUnwrap(shelf.captureWindowIDs.first)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: Int(id)))
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? ShelfView }.first)
        XCTAssertEqual(view.bounds.size, CGSize(width: 200, height: 266))
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        let mini = try XCTUnwrap(buttons.first { $0.toolTip == "切换到迷你模式" })
        func move(_ y: CGFloat) {
            view.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 100, y: y),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        move(180)
        XCTAssertFalse(mini.isHidden)
        XCTAssertEqual(mini.frame.maxY, 258)
        move(133)
        XCTAssertTrue(buttons.allSatisfy(\.isHidden))
        move(60)
        XCTAssertEqual(mini.frame.maxY, 117)
        XCTAssertFalse(mini.isHidden)
        var copied = 0
        shelf.onAction = { _, image, _ in copied = image.width }
        let copy = try XCTUnwrap(buttons.first { $0.toolTip == "复制" })
        XCTAssertTrue(copy.sendAction(copy.action, to: copy.target))
        XCTAssertEqual(copied, 6)
        XCTAssertTrue(mini.sendAction(mini.action, to: mini.target))
        XCTAssertFalse(shelf.expanded)
        XCTAssertEqual(panel.frame.size, CGSize(width: 40, height: 125))
        shelf.add(image())
        XCTAssertFalse(shelf.expanded)
        shelf.expand()
        XCTAssertEqual(view.bounds.height, 407)
        XCTAssertEqual(shelf.store.items.count, 3)
    }

    @MainActor func testMiniExpandsToPreviewStackAndMinimizesBack() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let shelf = ShelfManager { _ in screen }
        defer { shelf.shutdown() }
        shelf.configure(mode: "mini", display: "", hover: false, duration: 0, capacity: 10, removeOnDrop: false)
        shelf.add(image(6))
        shelf.add(image(7))
        XCTAssertFalse(shelf.expanded)
        let id = try XCTUnwrap(shelf.captureWindowIDs.first)
        let panel = try XCTUnwrap(NSApp.window(withWindowNumber: Int(id)))
        XCTAssertEqual(panel.frame.size, CGSize(width: 40, height: 125))
        shelf.expand()
        XCTAssertTrue(shelf.expanded)
        let view = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? ShelfView }.first)
        XCTAssertEqual(view.bounds.size, CGSize(width: 200, height: 266))
        XCTAssertTrue(panel.contentView?.subviews.first(where: { $0 is NSVisualEffectView })?.isHidden == true)
        view.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 100, y: 180),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)!)
        let mini = try XCTUnwrap(view.subviews.compactMap { $0 as? NSButton }.first { $0.toolTip == "切换到迷你模式" })
        XCTAssertFalse(mini.isHidden)
        XCTAssertTrue(mini.sendAction(mini.action, to: mini.target))
        XCTAssertFalse(shelf.expanded)
        XCTAssertTrue(shelf.shown)
        XCTAssertEqual(panel.frame.size, CGSize(width: 40, height: 125))
    }

    @MainActor func testPreviewPopoverEdgeAndSize() {
        XCTAssertEqual(ShelfView.previewEdge(hanging: false, left: false), .minX)
        XCTAssertEqual(ShelfView.previewEdge(hanging: false, left: true), .maxX)
        XCTAssertEqual(ShelfView.previewEdge(hanging: true, left: false), .minY)
        XCTAssertEqual(ShelfView.previewEdge(hanging: true, left: true), .minY)

        let shelfSize = CGSize(width: 200, height: 266)
        let large = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(
            ShelfView.previewContentSize(for: large, in: CGSize(width: 1440, height: 900),
                                           shelfSize: shelfSize, hanging: false),
            CGSize(width: 960, height: 540)
        )
        XCTAssertEqual(
            ShelfView.previewContentSize(for: large, in: CGSize(width: 900, height: 700),
                                           shelfSize: shelfSize, hanging: false),
            CGSize(width: 652, height: 367)
        )
        XCTAssertEqual(
            ShelfView.previewContentSize(for: CGSize(width: 300, height: 200),
                                           in: CGSize(width: 1440, height: 900),
                                           shelfSize: shelfSize, hanging: false),
            CGSize(width: 300, height: 200)
        )
    }

    @MainActor func testSinglePreviewRevealsActionsOnHover() {
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        let view = ShelfView(manager: shelf)
        view.frame = ShelfManager.frame(for: .preview, expanded: true, count: 1,
                                        in: CGRect(x: 0, y: 0, width: 1440, height: 900))
        XCTAssertEqual(view.frame.size, CGSize(width: 200, height: 125))
        view.render(compact: false, resetScroll: true, single: true)
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        XCTAssertFalse(buttons.isEmpty)
        XCTAssertTrue(buttons.allSatisfy(\.isHidden))
        view.showTools(true)
        XCTAssertTrue(buttons.allSatisfy { !$0.isHidden && view.bounds.contains($0.frame) })
        view.showTools(false)
        XCTAssertTrue(buttons.allSatisfy(\.isHidden))
    }

    private func image(_ width: Int = 4) -> CGImage {
        CGContext(data: nil, width: width, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    @MainActor
    func testActionsUseFocusedOriginalImage() {
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        shelf.configure(mode: "hanging", display: "", hover: false, duration: 0, capacity: 2, removeOnDrop: false)
        let original = image()
        shelf.add(original)
        shelf.add(image(8))
        shelf.select(shelf.store.items[1].id, flags: [.command])
        var actions: [String] = []
        shelf.onAction = { action, received, _ in
            XCTAssertTrue(received === original)
            actions.append(action)
        }
        let expected = ["copy", "save", "pin", "edit", "qr"]
        expected.forEach { shelf.perform($0) }
        shelf.perform("remove")
        shelf.perform("copy")
        XCTAssertEqual(actions, expected)
    }

    @MainActor
    func testHangingTimeoutKeepsContentAndSuspensionPreservesState() {
        var screens: [String] = []
        let shelf = ShelfManager { screens.append($0); return nil }
        defer { shelf.shutdown() }
        shelf.configure(mode: "hanging", display: "External", hover: true,
                        duration: 2, capacity: 3, removeOnDrop: true)
        shelf.suspend(true)
        shelf.add(image())
        shelf.expire()
        XCTAssertTrue(screens.isEmpty)
        shelf.suspend(false)
        XCTAssertEqual(screens, ["External"])
        XCTAssertTrue(shelf.expanded)
        shelf.expire()
        XCTAssertFalse(shelf.shown)
        XCTAssertFalse(shelf.expanded)
        XCTAssertEqual(shelf.store.items.count, 1)
        shelf.toggle()
        XCTAssertTrue(shelf.expanded)
        shelf.pointer(false)
        XCTAssertFalse(shelf.expanded)
        XCTAssertNotNil(shelf.store.current)
        shelf.expire()
        shelf.expand()
        XCTAssertTrue(shelf.expanded)
        shelf.toggle()
        shelf.suspend(true)
        shelf.suspend(false)
        XCTAssertFalse(shelf.shown)
    }

    @MainActor
    func testPhysicalEdgeReopensHiddenShelfAndKeepsSelectionAcrossMenuBar() {
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        shelf.configure(mode: "hanging", display: "", hover: true, duration: 0, capacity: 2, removeOnDrop: false)
        let screen = NSRect(x: -1440, y: 100, width: 1440, height: 900)
        let area = NSRect(x: -1440, y: 150, width: 1440, height: 820)
        func move(_ x: CGFloat, _ y: CGFloat) {
            shelf.trackPointer(NSPoint(x: x, y: y), screen: screen, area: area)
        }
        shelf.add(image())
        shelf.add(image(8))
        shelf.perform("all")
        let ids = shelf.store.selection
        shelf.expire()
        move(50, 999)
        move(-710, 970)
        XCTAssertFalse(shelf.shown)
        move(-1300, 999)
        XCTAssertTrue(shelf.shown && shelf.expanded)
        move(-1050, 980)
        XCTAssertTrue(shelf.expanded)
        move(-720, 930)
        shelf.pointer(false)
        XCTAssertFalse(shelf.shown)
        shelf.suspend(true)
        move(-720, 1000)
        XCTAssertFalse(shelf.shown)
        shelf.suspend(false)
        move(-720, 1000)
        XCTAssertTrue(shelf.expanded)
        shelf.toggle()
        move(-720, 1000)
        XCTAssertFalse(shelf.shown)
        move(-720, 850)
        move(-720, 1000)
        XCTAssertTrue(shelf.expanded)
        move(-100, 840)
        XCTAssertFalse(shelf.shown)
        XCTAssertEqual(shelf.store.selection, ids)
        shelf.configure(mode: "hanging", display: "", hover: false, duration: 1,
                        capacity: 5, removeOnDrop: false)
        shelf.expire()
        move(-720, 1000)
        XCTAssertFalse(shelf.expanded)
        shelf.toggle()
        XCTAssertTrue(shelf.expanded)
    }

    @MainActor
    func testModePlacementOnSecondaryScreen() {
        let area = NSRect(x: -1280, y: 90, width: 1200, height: 800)
        func frame(_ mode: ShelfManager.Mode, _ expanded: Bool) -> NSRect {
            ShelfManager.frame(for: mode, expanded: expanded, count: 3, in: area)
        }
        XCTAssertEqual(frame(.off, false), .zero)
        XCTAssertEqual(frame(.preview, true).maxX, area.maxX - 16)
        XCTAssertEqual(frame(.preview, true).maxY, area.maxY - 20)
        for expanded in [true, false] {
            XCTAssertEqual(frame(.mini, expanded).maxX, area.maxX - (expanded ? 16 : 0))
            XCTAssertEqual(frame(.mini, expanded).maxY, area.maxY - 20)
            if expanded {
                XCTAssertEqual(frame(.mini, true), frame(.preview, true))
            }
            for corner in [ShelfManager.Corner.topLeft, .bottomLeft, .bottomRight, .topRight] {
                for mode in [ShelfManager.Mode.preview, .mini] {
                    let r = ShelfManager.frame(for: mode, expanded: expanded, count: 3, in: area, corner: corner)
                    let margin: CGFloat = mode == .mini && !expanded ? 0 : 16
                    XCTAssertEqual(corner.left ? r.minX - area.minX : area.maxX - r.maxX, margin)
                    XCTAssertEqual(corner.top ? area.maxY - r.maxY : r.minY - area.minY, 20)
                }
            }
            XCTAssertEqual(frame(.hanging, expanded).midX, area.midX)
            XCTAssertEqual(frame(.hanging, expanded).maxY, area.maxY)
        }
        XCTAssertEqual(frame(.mini, false).size, CGSize(width: 40, height: 125))
    }

    @MainActor
    func testModesAndShutdown() {
        let shelf = ShelfManager { _ in nil }
        func configure(_ mode: String) {
            shelf.configure(mode: mode, display: "", hover: false, duration: 1,
                            capacity: 2, removeOnDrop: false)
        }
        shelf.add(image())
        shelf.toggle()
        XCTAssertFalse(shelf.shown)
        XCTAssertTrue(shelf.store.items.isEmpty)
        configure("mini")
        shelf.add(image())
        shelf.pointer(true)
        XCTAssertFalse(shelf.expanded)
        shelf.expand()
        shelf.perform("hide")
        XCTAssertTrue(shelf.shown)
        XCTAssertFalse(shelf.expanded)
        shelf.toggle()
        XCTAssertTrue(shelf.expanded)
        shelf.expire()
        XCTAssertTrue(shelf.shown)
        XCTAssertFalse(shelf.expanded)
        configure("preview")
        shelf.expire()
        XCTAssertFalse(shelf.shown)
        shelf.toggle()
        XCTAssertNotNil(shelf.store.current)
        configure("off")
        shelf.add(image())
        shelf.toggle()
        XCTAssertFalse(shelf.shown)
        XCTAssertTrue(shelf.store.items.isEmpty)
        shelf.shutdown()
        configure("hanging")
        shelf.add(image())
        XCTAssertTrue(shelf.store.items.isEmpty)
    }

    func testRangeCommandAndCapacity() {
        var items = ShelfItems()
        for width in 1...5 { items.add(image(width), capacity: 4) }
        XCTAssertEqual(items.items.map { $0.fullImage().width }, [5, 4, 3, 2])
        items.select(items.items[2].id, range: true)
        items.select(items.items[1].id, extending: true)
        XCTAssertEqual(items.selected.map { $0.fullImage().width }, [5, 3])
        items.select(items.items[3].id)
        items.trim(2)
        XCTAssertEqual(items.current?.width, 5)
        items.selectAll()
        XCTAssertEqual(items.selected.count, 2)
    }

    @MainActor
    func testOnlySuccessfulDropRemovesDraggedIDsWhenEnabled() {
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        for enabled in [false, true] {
            shelf.configure(mode: "hanging", display: "", hover: false, duration: 3,
                            capacity: 10, removeOnDrop: enabled)
            shelf.add(image())
            shelf.add(image(6))
            shelf.perform("all")
            let ids = shelf.store.selection
            shelf.beginDrag()
            shelf.expire()
            XCTAssertTrue(shelf.expanded)
            shelf.endDrag(ids: ids, accepted: false)
            XCTAssertEqual(shelf.store.selection, ids)
            shelf.beginDrag()
            shelf.add(image(9))
            shelf.endDrag(ids: ids, accepted: true)
            XCTAssertEqual(shelf.store.items.count, enabled ? 1 : ids.count + 1)
            XCTAssertEqual(shelf.store.current?.width, 9)
        }
    }

    @MainActor
    func testMultipleFileURLsOnPrivatePasteboard() throws {
        let files = try ShelfFiles(images: [image(), image(9)])
        defer { files.finish(accepted: false) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects(files.writers))
        let entries = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(entries.count, 2)
        for (entry, url) in zip(entries, files.urls) {
            XCTAssertEqual(entry.data(forType: .png), try Data(contentsOf: url))
        }
        let urls = entries.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) }
        XCTAssertEqual(urls, files.urls)
        XCTAssertTrue(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testPNGFilesGracePeriodCancellationAndStaleCleanup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let unrelated = root.appendingPathComponent("Tack-Shelf-unrelated")
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let files = try ShelfFiles(images: [image(), image(7)], root: root)
        XCTAssertEqual(Set(files.urls).count, 2)
        files.finish(accepted: true)
        ShelfFiles.prune(root: root)
        let widths = try files.urls.map { url in
            XCTAssertTrue(url.isFileURL)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
        }
        XCTAssertEqual(widths, [4, 7])
        let cancelled = try ShelfFiles(images: [image()], root: root)
        cancelled.finish(accepted: false)
        XCTAssertFalse(fm.fileExists(atPath: cancelled.directory.path))
        ShelfFiles.prune(root: root, now: Date().addingTimeInterval(7200))
        XCTAssertFalse(fm.fileExists(atPath: files.directory.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
    }
}
