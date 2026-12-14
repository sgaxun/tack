import AppKit
import XCTest
@testable import Capture

final class AnnotationCanvasTests: XCTestCase {
    @MainActor func testHoverHintFollowsToolAndStaysInsideSurface() throws {
        let canvas = makeCanvas()
        let bar = canvas.toolbar
        let host = NSView(frame: NSRect(x: 0, y: 0, width: bar.fittingSize.width, height: 300))
        host.addSubview(bar)
        bar.frame = NSRect(origin: .zero, size: bar.fittingSize)
        bar.layoutSubtreeIfNeeded()
        let buttons = bar.subviews.compactMap { $0 as? NSButton }
        let rectangle = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "矩形  R" })
        let qr = try XCTUnwrap(buttons.first { $0.identifier?.rawValue == "qr" })
        let enter = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, trackingNumber: 1, userData: nil))
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 2, trackingNumber: 1, userData: nil))
        rectangle.mouseEntered(with: enter)
        let hint = try XCTUnwrap(host.subviews.first { $0 !== bar })
        func labels() -> [String] {
            hint.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
        }
        XCTAssertEqual(labels(), ["矩形", "R"])
        XCTAssertTrue(host.bounds.contains(hint.frame))
        XCTAssertGreaterThan(hint.frame.minY, bar.frame.maxY)
        XCTAssertNil(hint.hitTest(CGPoint(x: hint.frame.midX, y: hint.frame.midY)))
        qr.mouseEntered(with: enter)
        rectangle.mouseExited(with: exit)
        XCTAssertEqual(labels(), ["识别二维码"])
        XCTAssertTrue(hint.superview === host)
        qr.mouseExited(with: exit)
        XCTAssertNil(hint.superview)
        bar.setFrameOrigin(CGPoint(x: 0, y: host.bounds.maxY - bar.frame.height))
        rectangle.mouseEntered(with: enter)
        XCTAssertLessThan(hint.frame.maxY, bar.frame.minY)
        bar.removeFromSuperview()
        XCTAssertNil(hint.superview)
    }

    @MainActor func testWindowControlGroupsAndHitTesting() throws {
        let canvas = makeCanvas()
        let bar = canvas.toolbar
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        host.addSubview(bar)
        for window in [true, false] {
            bar.configureSelection(size: CGSize(width: 1520, height: 1400), window: window, shadow: true, radius: 0)
            bar.layoutSubtreeIfNeeded()
            let groups = bar.subviews.compactMap { $0 as? NSVisualEffectView }
                .filter { !$0.isHidden && $0.frame.height == 26 }.sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(groups.count, window ? 3 : 2)
            for (a, b) in zip(groups, groups.dropFirst()) {
                XCTAssertEqual(b.frame.minX - a.frame.maxX, 4)
                XCTAssertNil(bar.hitTest(CGPoint(x: a.frame.maxX + 2, y: a.frame.midY)))
            }
            let last = try XCTUnwrap(groups.last)
            XCTAssertTrue(bar.hitTest(CGPoint(x: last.frame.midX, y: last.frame.midY)) is NSSlider)
        }
    }

    @MainActor private func makeCanvas() -> AnnotationCanvas {
        _ = NSApplication.shared
        let context = CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        let canvas = AnnotationCanvas(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        canvas.load(context.makeImage()!)
        return canvas
    }

    @MainActor func testShapeFillAndEdgeResize() throws {
        let canvas = makeCanvas()
        canvas.choose(.rectangle)
        canvas.begin(CGPoint(x: 10, y: 10))
        canvas.update(CGPoint(x: 90, y: 60))
        canvas.complete()
        let center = CGPoint(x: 50, y: 35)
        let mark = try XCTUnwrap(canvas.marks.first)
        XCTAssertEqual(mark.handles.count, 8)
        XCTAssertFalse(mark.contains(center))
        canvas.configure(MarkOptions(fill: .solid, corner: 10))
        XCTAssertTrue(try XCTUnwrap(canvas.marks.first).contains(center))
        canvas.begin(CGPoint(x: 50, y: 60))
        canvas.update(CGPoint(x: 75, y: 72))
        canvas.complete()
        XCTAssertEqual(canvas.marks.first?.rect, CGRect(x: 10, y: 10, width: 80, height: 62))
        canvas.performAction("undo")
        XCTAssertEqual(canvas.marks.first?.rect, mark.rect)
    }

    @MainActor func testGeometryAndHistory() {
        let canvas = makeCanvas()
        let parent = NSView(frame: canvas.frame)
        parent.addSubview(canvas)
        let start = CGPoint(x: 12, y: 10)
        XCTAssertNil(canvas.hitTest(start))
        canvas.choose(.rectangle)
        XCTAssertTrue(canvas.isDrawing)
        canvas.begin(start)
        canvas.update(CGPoint(x: 42, y: 30), shift: true)
        canvas.complete()
        XCTAssertEqual(canvas.marks.first?.rect, CGRect(x: 12, y: 10, width: 30, height: 30))
        canvas.begin(start)
        canvas.update(CGPoint(x: 5, y: 5))
        canvas.complete()
        XCTAssertEqual(canvas.marks.first?.rect.width, 37)
        canvas.choose(nil)
        XCTAssertFalse(canvas.isDrawing)
        let edge = CGPoint(x: 5, y: 23)
        XCTAssertTrue(canvas.hitTest(edge) === canvas)
        canvas.begin(edge)
        canvas.update(CGPoint(x: 15, y: 30))
        canvas.complete()
        XCTAssertEqual(canvas.marks.first?.rect.minX, 15)
        canvas.performAction("undo")
        XCTAssertEqual(canvas.marks.first?.rect.minX, 5)
        canvas.performAction("redo")
        XCTAssertEqual(canvas.marks.first?.rect.minX, 15)
        canvas.choose(.eraser)
        canvas.begin(CGPoint(x: 15, y: 30))
        canvas.complete()
        XCTAssertTrue(canvas.marks.isEmpty)
        canvas.performAction("undo")
        XCTAssertEqual(canvas.marks.count, 1)
        canvas.performAction("clear")
        canvas.performAction("redo")
        XCTAssertTrue(canvas.marks.isEmpty)
    }

    @MainActor func testRenderingAndText() throws {
        let canvas = makeCanvas()
        let original = try XCTUnwrap(canvas.rendered())
        canvas.choose(.line)
        canvas.style(color: .black, width: 5)
        canvas.begin(CGPoint(x: 10, y: 10))
        canvas.update(CGPoint(x: 80, y: 10))
        canvas.complete()
        let image = try XCTUnwrap(canvas.rendered())
        XCTAssertEqual(image.width, 240)
        XCTAssertEqual(image.height, 160)
        let pixels = NSBitmapImageRep(cgImage: image)
        XCTAssertLessThan(pixels.colorAt(x: 60, y: 140)!.redComponent, 0.1)
        XCTAssertGreaterThan(pixels.colorAt(x: 60, y: 20)!.redComponent, 0.9)
        canvas.choose(.text)
        let origin = CGPoint(x: 10, y: 65)
        canvas.begin(origin)
        (canvas.subviews.first as? NSTextView)?.string = "文字"
        _ = canvas.rendered()
        XCTAssertEqual(canvas.marks.last?.text, "文字")
        XCTAssertEqual(canvas.marks.last?.points.first, origin)
        canvas.begin(CGPoint(x: 15, y: 55), clicks: 2)
        (canvas.subviews.first as? NSTextView)?.string = "修改"
        _ = canvas.rendered()
        XCTAssertEqual(canvas.marks.last?.text, "修改")
        canvas.performAction("undo")
        XCTAssertEqual(canvas.marks.last?.text, "文字")
        canvas.load(original)
        canvas.performAction("undo")
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertFalse(canvas.isDrawing)
    }

    @MainActor func testToolsAndRecrop() throws {
        let canvas = makeCanvas()
        let base = try XCTUnwrap(canvas.rendered())
        for tool in [AnnotationTool.ellipse, .arrow, .pen, .marker, .number, .mosaic] {
            canvas.load(base)
            canvas.choose(tool)
            canvas.begin(CGPoint(x: 12, y: 20))
            canvas.update(CGPoint(x: 60, y: 40))
            canvas.complete()
            XCTAssertEqual(canvas.marks.first?.tool, tool)
            XCTAssertEqual(canvas.rendered()?.width, 240)
            canvas.replaceImage(base)
            XCTAssertEqual(canvas.tool, tool)
            XCTAssertEqual(canvas.marks.count, 1)
            canvas.performAction("undo")
            XCTAssertTrue(canvas.marks.isEmpty)
            canvas.performAction("redo")
            XCTAssertEqual(canvas.marks.count, 1)
        }
    }

    @MainActor func testEditableShelfRoundTrip() throws {
        let original = makeCanvas()
        original.choose(.arrow)
        original.begin(CGPoint(x: 12, y: 20))
        original.update(CGPoint(x: 80, y: 40))
        original.complete()
        let image = try XCTUnwrap(original.rendered())
        let shelf = ShelfManager { _ in nil }
        defer { shelf.shutdown() }
        shelf.configure(mode: "hanging", display: "", hover: false, duration: 0, capacity: 2, removeOnDrop: false)
        shelf.add(image, document: original.document(shadow: true))
        var received: AnnotationDocument?
        shelf.onAction = { action, result, document in
            XCTAssertEqual(action, "edit")
            XCTAssertTrue(result === image)
            received = document
        }
        shelf.perform("edit")
        let reopened = makeCanvas()
        let document = try XCTUnwrap(received)
        XCTAssertTrue(document.shadow)
        reopened.restore(document)
        XCTAssertEqual(reopened.marks.first?.points, original.marks.first?.points)
        reopened.performAction("clear")
        XCTAssertTrue(reopened.rendered() === document.original)
        reopened.performAction("undo")
        XCTAssertEqual(reopened.marks.count, 1)
    }

    @MainActor func testPanelUndoAndRedoEraser() throws {
        let canvas = makeCanvas()
        let session = SelectionSession()
        let panel = SelectionPanel(frame: canvas.frame, session: session)
        defer { panel.close() }
        panel.surface.addSubview(canvas)
        func key(_ text: String, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: panel.windowNumber, context: nil, characters: text,
                             charactersIgnoringModifiers: text, isARepeat: false, keyCode: 6)!
        }
        canvas.choose(.line)
        canvas.begin(CGPoint(x: 10, y: 20))
        canvas.update(CGPoint(x: 90, y: 20))
        canvas.complete()
        XCTAssertEqual(canvas.marks.count, 1)
        canvas.choose(.eraser)
        let cursor = try XCTUnwrap(canvas.toolCursor)
        XCTAssertNotNil(cursor.image.tiffRepresentation)
        XCTAssertEqual(cursor.hotSpot, NSPoint(x: 5.5, y: 18.5))
        canvas.begin(CGPoint(x: 50, y: 20))
        canvas.complete()
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertTrue(panel.performKeyEquivalent(with: key("z")))
        XCTAssertEqual(canvas.marks.count, 1)
        XCTAssertTrue(panel.performKeyEquivalent(with: key("Z", [.command, .shift])))
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertTrue(panel.performKeyEquivalent(with: key("")))
        XCTAssertEqual(canvas.marks.count, 1)
        XCTAssertTrue(canvas.handleKey(key("z")))
        XCTAssertTrue(canvas.marks.isEmpty)
        canvas.choose(.rectangle)
        XCTAssertEqual(canvas.toolCursor, .crosshair)
    }

    @MainActor func testToolHoverBeforeFirstClick() throws {
        let canvas = makeCanvas()
        let session = SelectionSession()
        let panel = SelectionPanel(frame: CGRect(x: 0, y: 0, width: 240, height: 160), session: session)
        let original = NSCursor.current
        defer { panel.close(); original.set() }
        panel.surface.addSubview(canvas)
        func move(_ point: CGPoint) {
            panel.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                clickCount: 0, pressure: 0)!)
        }
        for tool in AnnotationTool.allCases {
            canvas.choose(tool)
            let expected = try XCTUnwrap(canvas.toolCursor)
            NSCursor.arrow.set()
            move(CGPoint(x: 50, y: 40))
            XCTAssertTrue(NSCursor.current === expected, "\(tool)")
            move(CGPoint(x: 180, y: 100))
            XCTAssertFalse(NSCursor.current === expected, "\(tool)")
        }
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(canvas.marks.isEmpty)
        withExtendedLifetime(session) {}
    }

    @MainActor func testRepeatedEraserEntryAndCursorRestoration() throws {
        let canvas = makeCanvas()
        let session = SelectionSession()
        let panel = SelectionPanel(frame: CGRect(x: 0, y: 0, width: 240, height: 160), session: session)
        let original = NSCursor.current
        defer { panel.close(); original.set(); withExtendedLifetime(session) {} }
        canvas.frame.origin = CGPoint(x: 30, y: 40)
        panel.surface.addSubview(canvas)
        canvas.choose(.eraser)
        canvas.updateTrackingAreas()
        XCTAssertTrue(canvas.trackingAreas.contains { $0.options.contains([.activeAlways, .cursorUpdate]) })
        let eraser = try XCTUnwrap(canvas.toolCursor)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.enterExitEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                                   trackingNumber: 1, userData: nil)!
        }
        for i in 0..<100 {
            let entry = event(.mouseEntered, CGPoint(x: 31 + i, y: 41))
            canvas.mouseEntered(with: entry)
            XCTAssertTrue(NSCursor.current === eraser)
            NSCursor.arrow.set()
            canvas.cursorUpdate(with: entry)
            XCTAssertTrue(NSCursor.current === eraser)
            canvas.mouseExited(with: event(.mouseExited, CGPoint(x: 70, y: 20)))
            XCTAssertTrue(NSCursor.current === NSCursor.arrow)
        }
    }

    @MainActor func testTypeSizesIndependentOfStroke() throws {
        let canvas = makeCanvas()
        canvas.choose(.pen)
        canvas.style(width: 7)
        canvas.choose(.text)
        canvas.begin(CGPoint(x: 8, y: 70))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        XCTAssertEqual(field.font?.pointSize, 18)
        field.string = "文字"
        canvas.choose(.number)
        canvas.begin(CGPoint(x: 90, y: 25))
        XCTAssertEqual(canvas.marks.map { $0.font.pointSize }, [18, 18])
        canvas.style(width: 5)
        canvas.choose(.text)
        XCTAssertEqual(canvas.width, 2)
        canvas.choose(.pen)
        XCTAssertEqual(canvas.width, 7)
    }

    @MainActor func testFreehandPreviewAndTextFrame() throws {
        let canvas = makeCanvas()
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = canvas
        func hasGreenBorder(_ output: NSBitmapImageRep? = nil) throws -> Bool {
            let rep = try XCTUnwrap(output ?? canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            if output == nil { canvas.cacheDisplay(in: canvas.bounds, to: rep) }
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    if let pixel = rep.colorAt(x: x, y: y), pixel.greenComponent > pixel.redComponent + 0.15 {
                        return true
                    }
                }
            }
            return false
        }
        for tool in [AnnotationTool.marker, .pen] {
            canvas.choose(tool)
            canvas.begin(CGPoint(x: 12, y: 15))
            canvas.update(CGPoint(x: 90, y: 38))
            XCTAssertFalse(try hasGreenBorder())
            canvas.complete()
            XCTAssertFalse(try hasGreenBorder())
            canvas.performAction("undo")
        }
        canvas.choose(.text)
        canvas.begin(CGPoint(x: 12, y: 74))
        let field = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        let initial = field.frame
        XCTAssertTrue(try hasGreenBorder())
        field.string = "文字输入\n换行"
        canvas.textDidChange(Notification(name: NSText.didChangeNotification, object: field))
        XCTAssertGreaterThan(field.frame.height, initial.height)
        XCTAssertGreaterThan(field.frame.width, initial.width)
        XCTAssertEqual(field.frame.maxY, initial.maxY)
        XCTAssertTrue(try hasGreenBorder())
        let output = try XCTUnwrap(canvas.rendered())
        XCTAssertNil(field.superview)
        XCTAssertFalse(try hasGreenBorder(NSBitmapImageRep(cgImage: output)))
    }

    @MainActor func testToolKeysAndTextEditing() {
        let canvas = makeCanvas()
        func key(_ text: String, flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                             isARepeat: repeatKey, keyCode: 15)!
        }
        for (keyName, tool) in [("r", AnnotationTool.rectangle), ("o", .ellipse), ("l", .line),
                                ("1", .number), ("t", .text)] {
            XCTAssertTrue(canvas.handleKey(key(keyName)))
            XCTAssertEqual(canvas.tool, tool)
            XCTAssertTrue(canvas.handleKey(key(keyName, repeatKey: true)))
            XCTAssertEqual(canvas.tool, tool)
        }
        XCTAssertFalse(canvas.handleKey(key("r", flags: .command)))
        XCTAssertFalse(canvas.handleKey(key("p")))
        XCTAssertFalse(canvas.handleKey(key("f")))
        canvas.begin(CGPoint(x: 20, y: 30))
        XCTAssertFalse(canvas.handleKey(key("r")))
        XCTAssertEqual(canvas.tool, .text)
    }

    @MainActor func testSecondaryControlsAndPinnedActionOrder() throws {
        let canvas = makeCanvas()
        let bar = canvas.toolbar
        var actions: [String] = []
        canvas.onAction = { actions.append($0) }
        bar.configureSelection(size: CGSize(width: 882, height: 444), window: true, shadow: true, radius: 8)
        bar.layoutSubtreeIfNeeded()
        let controls = bar.subviews.flatMap { $0.subviews }
        let slider = try XCTUnwrap(controls.compactMap { $0 as? NSSlider }.first { $0.toolTip == "圆角" })
        XCTAssertEqual(slider.integerValue, 8)
        XCTAssertFalse(slider.isHidden)
        slider.integerValue = 16
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(actions, ["radius:16"])
        let shadow = try XCTUnwrap(controls.first { $0.toolTip == "切换窗口阴影" })
        XCTAssertFalse(shadow.isHidden)
        canvas.choose(.rectangle)
        bar.layoutSubtreeIfNeeded()
        XCTAssertTrue(shadow.isHidden)
        XCTAssertTrue(slider.isHidden)
        XCTAssertTrue(controls.contains { $0.toolTip == "粗细和字号" && !$0.isHidden })
        for width in [bar.fittingSize.width, 260] {
            bar.frame.size.width = width
            bar.needsLayout = true
            bar.layoutSubtreeIfNeeded()
            let buttons = bar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertEqual(buttons.suffix(4).compactMap { $0.identifier?.rawValue }, ["more", "pin", "cancel", "finish"])
        }
    }

    @MainActor func testToolbarAndActions() {
        let canvas = makeCanvas()
        let bar = canvas.toolbar
        let normal = bar.fittingSize
        canvas.setEditingImage(true)
        XCTAssertLessThan(bar.fittingSize.width, normal.width)
        bar.frame.size = bar.fittingSize
        bar.layoutSubtreeIfNeeded()
        let visible = bar.subviews.filter { !$0.isHidden }
        XCTAssertTrue(visible.allSatisfy { !["滚动截图", "自动滚动截图", "切换窗口阴影"].contains($0.accessibilityLabel() ?? "") })
        XCTAssertTrue(visible.compactMap { $0 as? NSButton }.allSatisfy { $0.image != nil })
        bar.frame.size.width = 85
        bar.layoutSubtreeIfNeeded()
        XCTAssertTrue(bar.subviews.contains { !$0.isHidden && $0.identifier?.rawValue == "more" })
        XCTAssertTrue(bar.subviews.filter { !$0.isHidden }.allSatisfy { bar.bounds.contains($0.frame) })
        canvas.setEditingImage(false)
        XCTAssertEqual(bar.fittingSize, normal)
        var received: [String] = []
        canvas.onAction = { received.append($0) }
        let actions = ["copy", "save", "pin", "qr", "scroll", "autoScroll", "cancel", "finish", "shadow"]
        actions.forEach { canvas.performAction($0) }
        XCTAssertEqual(received, actions)
    }

    @MainActor func testDoubleClickFinishesWithActiveToolsAndNonEditableMarks() {
        let canvas = makeCanvas()
        var actions: [String] = []
        canvas.onAction = { actions.append($0) }

        for tool in [AnnotationTool.rectangle, .arrow, .pen, .eraser] {
            canvas.choose(tool)
            canvas.begin(CGPoint(x: 30, y: 30), clicks: 1)
            canvas.begin(CGPoint(x: 30, y: 30), clicks: 2)
            canvas.complete()
            XCTAssertEqual(actions, ["doubleClick"], "\(tool)")
            XCTAssertTrue(canvas.marks.isEmpty, "\(tool)")
            actions.removeAll()
        }

        canvas.choose(.rectangle)
        canvas.begin(CGPoint(x: 10, y: 10))
        canvas.update(CGPoint(x: 80, y: 60))
        canvas.complete()
        canvas.begin(CGPoint(x: 10, y: 30), clicks: 1)
        canvas.begin(CGPoint(x: 10, y: 30), clicks: 2)
        XCTAssertEqual(actions, ["doubleClick"])
        XCTAssertEqual(canvas.marks.count, 1)

        actions.removeAll()
        canvas.choose(.text)
        canvas.begin(CGPoint(x: 20, y: 35))
        (canvas.subviews.first as? NSTextView)?.string = "标签"
        _ = canvas.rendered()
        canvas.begin(CGPoint(x: 25, y: 25), clicks: 1)
        canvas.begin(CGPoint(x: 25, y: 25), clicks: 2)
        XCTAssertTrue(actions.isEmpty)
        XCTAssertTrue(canvas.subviews.contains { $0 is NSTextView })
        _ = canvas.rendered()

        actions.removeAll()
        canvas.choose(.number)
        canvas.configure(MarkOptions(notes: true))
        canvas.begin(CGPoint(x: 90, y: 40))
        (canvas.subviews.first as? NSTextView)?.string = "说明"
        _ = canvas.rendered()
        canvas.begin(CGPoint(x: 90, y: 40), clicks: 1)
        canvas.begin(CGPoint(x: 90, y: 40), clicks: 2)
        XCTAssertTrue(actions.isEmpty)
        XCTAssertTrue(canvas.subviews.contains { $0 is NSTextView })
    }

    @MainActor func testDoubleClickWithCounterAndTextTools() throws {
        let canvas = makeCanvas()
        var actions: [String] = []
        canvas.onAction = { actions.append($0) }

        canvas.choose(.number)
        canvas.begin(CGPoint(x: 40, y: 40), clicks: 1)
        canvas.begin(CGPoint(x: 40, y: 40), clicks: 2)
        XCTAssertEqual(actions, ["doubleClick"])
        XCTAssertTrue(canvas.marks.isEmpty)

        actions.removeAll()
        canvas.configure(MarkOptions(notes: true))
        canvas.begin(CGPoint(x: 40, y: 40), clicks: 1)
        canvas.begin(CGPoint(x: 40, y: 40), clicks: 2)
        XCTAssertEqual(actions, ["doubleClick"])
        XCTAssertTrue(canvas.marks.isEmpty)
        XCTAssertFalse(canvas.subviews.contains { $0 is NSTextView })

        actions.removeAll()
        canvas.configure(MarkOptions(notes: false))
        canvas.begin(CGPoint(x: 50, y: 40), clicks: 1)
        canvas.choose(nil)
        canvas.begin(CGPoint(x: 50, y: 40), clicks: 1)
        canvas.begin(CGPoint(x: 50, y: 40), clicks: 2)
        XCTAssertEqual(actions, ["doubleClick"])
        XCTAssertEqual(canvas.marks.count, 1)

        actions.removeAll()
        let session = SelectionSession()
        let panel = SelectionPanel(frame: canvas.frame, session: session)
        panel.alphaValue = 0
        defer { panel.orderOut(nil); panel.close(); withExtendedLifetime(session) {} }
        panel.surface.addSubview(canvas)
        panel.orderFront(nil)
        canvas.choose(.text)
        func click(_ clicks: Int, at point: CGPoint) throws {
            let down = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: clicks,
                clickCount: clicks, pressure: 1))
            let up = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: clicks,
                clickCount: clicks, pressure: 0))
            panel.sendEvent(down)
            panel.sendEvent(up)
        }
        let point = CGPoint(x: 20, y: 50)
        try click(1, at: point)
        let editor = try XCTUnwrap(canvas.subviews.first as? NSTextView)
        XCTAssertTrue(editor.string.isEmpty)
        try click(2, at: point)
        XCTAssertEqual(actions, ["doubleClick"])
        XCTAssertFalse(canvas.subviews.contains { $0 is NSTextView })

        actions.removeAll()
        try click(1, at: point)
        let populated = try XCTUnwrap(canvas.subviews.first as? NSTextView)
        populated.string = "文本"
        XCTAssertFalse(canvas.doubleClickEmptyEditor(populated))
        try click(2, at: point)
        XCTAssertTrue(actions.isEmpty)
        XCTAssertTrue(populated.superview === canvas || canvas.marks.last?.text == "文本")
    }
}
