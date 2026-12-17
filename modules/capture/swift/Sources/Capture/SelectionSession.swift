import AppKit

@MainActor
final class SelectionSession {
    var onAction: ((String, CGImage?, CGRect, AnnotationDocument?) -> Void)?
    var onCovered: (() -> Void)?
    var border = false
    private let outputCache = SelectionOutputCache()

    private var panels = [SelectionPanel]()
    private var targets = [SelectionTarget]()
    private var pending: Task<Void, Never>?
    private var deferredAction: String?
    private var screenObserver: NSObjectProtocol?
    private var cursor = false
    var doubleLeftAction = "copy"
    var singleRightAction = "none"
    var doubleRightAction = "cancel"
    private var pendingRightClick: DispatchWorkItem?
    enum CaptureMode { case normal, qr, ocr }
    private var captureMode: CaptureMode = .normal
    private var shadow = false
    private var windowSelected = false
    private var windowSource: SelectionDisplay?
    private var limits: CGRect { windowSource?.frame ?? desktop }
    private var radius: CGFloat = 0
    private var pixelSize = CGSize.zero
    private var saveOnSpaceUp = false
    private var editing = false
    private var canvas: AnnotationCanvas?
    private var selection = CGRect.zero
    private var hover: SelectionTarget?
    private enum Mode { case fresh, move, resize(CGPoint) }
    private struct Drag {
        let start: CGPoint
        let original: CGRect
        let mode: Mode
    }
    private var drag: Drag?
    private var panAnchor: (point: CGPoint, rect: CGRect)?
    var space = false {
        didSet {
            if !space { panAnchor = nil }
        }
    }
    var tracking: Bool { drag != nil }
    private var desktop: CGRect { panels.reduce(CGRect.null) { $0.union($1.frame) } }

    init() {}

    func start(cursor: Bool, crosshair: Bool, magnifier: Bool, hint: Bool,
               shadow: Bool, mode: CaptureMode = .normal, restoring rect: CGRect? = nil, excluding shelfIDs: Set<CGWindowID> = []) {
        close()
        self.cursor = cursor
        self.shadow = shadow
        self.captureMode = mode
        observeScreens()
        pending = Task { [weak self] in
            do {
                let (displays, windows) = try await SelectionCapture.freeze(cursor: cursor, excluding: shelfIDs)
                guard !Task.isCancelled, let self else { return }
                self.pending = nil
                self.targets = windows
                for display in displays {
                    let panel = SelectionPanel(frame: display.frame, session: self)
                    panel.surface.display = display
                    panel.surface.crosshair = crosshair
                    panel.surface.magnifier = magnifier
                    panel.surface.hint = hint
                    self.panels.append(panel)
                }
                self.present()
                if !shelfIDs.isEmpty { self.onCovered?() }
                if let rect, self.desktop.contains(rect) {
                    self.selection = rect
                    self.crop()
                }
            } catch {
                if !Task.isCancelled { self?.end("error") }
            }
        }
    }

    func edit(_ output: CGImage, document: AnnotationDocument? = nil) {
        close()
        editing = true
        let image = document?.original ?? output
        shadow = document?.shadow ?? false
        windowSelected = shadow
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { end("error"); return }
        observeScreens()
        let panel = SelectionPanel(frame: screen.frame, session: self)
        panels = [panel]
        let area = screen.visibleFrame.insetBy(dx: 24, dy: 90)
        let preferredWidth = document?.size.width ?? CGFloat(image.width) / screen.backingScaleFactor
        let scale = min(preferredWidth, area.width) / CGFloat(image.width)
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let height = min(size.height, area.height)
        selection = CGRect(x: area.midX - size.width / 2, y: area.midY - height / 2,
                           width: size.width, height: height).integral
        let scroll = NSScrollView(frame: panel.convertFromScreen(selection))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = size.height > height
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        panel.surface.addSubview(scroll)
        let view = AnnotationCanvas(frame: CGRect(origin: .zero, size: size))
        scroll.documentView = view
        scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, size.height - scroll.contentSize.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        install(view, image: image, panel: panel, rect: scroll.frame)
        if let document {
            view.restore(document)
            setRadius(document.radius)
        }
        present()
    }

    private func observeScreens() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.end("cancel") }
        }
    }

    private func present() {
        // The first visible frame must already have its window cutout. Otherwise
        // a fully dimmed desktop can flash before the first mouse-moved event.
        let pointer = NSEvent.mouseLocation
        // ScreenCaptureKit finishes displays in arbitrary order. Present the
        // pointer's screen first so a secondary display cannot dim ahead of it.
        if let active = panels.firstIndex(where: { $0.frame.contains(pointer) }), active != 0 {
            panels.insert(panels.remove(at: active), at: 0)
        }
        if !editing { moved(pointer) }
        for panel in panels { panel.prepareFirstFrame() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            for panel in panels { panel.orderFrontRegardless() }
            panels.first?.makeKey()
        }
    }

    func close() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        clearSelection()
        for panel in panels {
            panel.surface.session = nil
            panel.surface.display = nil
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        targets.removeAll()
        editing = false
        space = false
        saveOnSpaceUp = false
        captureMode = .normal
        cancelPendingRightClick()
        drag = nil
        hover = nil
    }

    private func clearSelection(preservingCanvas: Bool = false) {
        outputCache.clear()
        pending?.cancel()
        pending = nil
        deferredAction = nil
        if !preservingCanvas { canvas?.onAction = nil }
        canvas?.toolbar.removeFromSuperview()
        canvas?.removeFromSuperview()
        if !preservingCanvas { canvas = nil }
        selection = .zero
        if !preservingCanvas {
            windowSelected = false
            windowSource = nil
            radius = 0
        }
    }

    private func end(_ action: String, _ image: CGImage? = nil) {
        let rect = editing ? CGRect.zero : selection
        let document = image == nil ? nil : canvas?.document(shadow: windowSelected && shadow, radius: radius)
        if action != "copyKeep" { close() }
        onAction?(action, image, rect, document)
    }

    func action(_ name: String) {
        if name == "doubleClick" {
            performMouseAction(doubleLeftAction)
            return
        }
        if name == "cancel" || name == "error" { end(name); return }
        if name.hasPrefix("radius:"), let value = Double(name.dropFirst(7)) {
            setRadius(CGFloat(value))
            return
        }
        if name == "shadow" {
            shadow.toggle()
            canvas?.layer?.shadowOpacity = windowSelected && shadow ? 0.45 : 0
            refreshControls()
            prepareOutput()
            return
        }
        let scroll = name == "scroll" || name == "autoScroll"
        guard !(editing && scroll), !selection.isEmpty, drag == nil else { return }
        if pending != nil { deferredAction = name; return }
        guard let canvas else { return }
        if scroll { end(name); return }
        guard let rendered = canvas.rendered() else { end("error"); return }
        if name == "qr" { end(name, rendered); return }
        guard let result = outputCache.result(for: output(rendered, canvas)) else { end("error"); return }
        end(name, result)
    }

    private func output(_ image: CGImage, _ canvas: AnnotationCanvas) -> SelectionOutput {
        SelectionOutput(image: image, radius: radius,
                        shadowScale: windowSelected && shadow ? pixelSize.width / canvas.bounds.width : nil,
                        border: border)
    }

    private func prepareOutput() {
        guard let canvas, canvas.marks.isEmpty, let image = canvas.image else {
            outputCache.clear()
            return
        }
        outputCache.prepare(output(image, canvas))
    }

    private func refreshControls() {
        guard let canvas else { return }
        canvas.toolbar.configureSelection(
            size: pixelSize, window: windowSelected, shadow: shadow, radius: radius)
    }

    private func setRadius(_ value: CGFloat) {
        guard let canvas, pixelSize.width > 0 else { return }
        radius = min(max(0, value), min(pixelSize.width, pixelSize.height) / 2)
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = radius * canvas.bounds.width / pixelSize.width
        canvas.layer?.masksToBounds = radius > 0
        refreshControls()
        prepareOutput()
    }

    func scrollRadius(_ event: NSEvent) -> Bool {
        guard !editing, let canvas, drag == nil, event.scrollingDeltaY != 0,
              event.window === canvas.window, canvas.frame.contains(event.locationInWindow) else { return false }
        let step = min(8, max(-8, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.25 : 1)))
        if let tool = canvas.styleTool, tool != .eraser && tool != .mosaic {
            canvas.adjustSlider(step, modifiers: event.modifierFlags)
            return true
        }
        if event.modifierFlags.isDisjoint(with: [.command, .option]) { setRadius(radius + step) }
        return true
    }

    func releaseSpace() {
        space = false
        if saveOnSpaceUp && !tracking { action("save") }
        saveOnSpaceUp = false
    }

    private func update() {
        for panel in panels {
            let surface = panel.surface
            surface.area = panel.convertFromScreen(selection.isEmpty ? hover?.frame ?? .zero : selection)
            surface.adjustable = !editing && !selection.isEmpty && drag == nil
            surface.aiming = !editing && (selection.isEmpty || drag != nil)
            surface.measuring = drag != nil
            surface.needsDisplay = true
        }
    }

    func moved(_ point: CGPoint) {
        guard !editing, drag == nil, selection.isEmpty else { return }
        let target = targets.first { $0.frame.contains(point) }
        if hover?.frame == target?.frame && panels.allSatisfy({
            $0.surface.aiming && !$0.surface.measuring &&
                $0.surface.area == $0.convertFromScreen(target?.frame ?? .zero)
        }) {
            hover = target
            for panel in panels { panel.surface.movePointer(to: panel.convertPoint(fromScreen: point)) }
            return
        }
        hover = target
        for panel in panels { panel.surface.pointer = panel.convertPoint(fromScreen: point) }
        update()
    }

    func down(_ point: CGPoint, clicks: Int) {
        cancelPendingRightClick()
        saveOnSpaceUp = false
        panAnchor = nil
        if editing {
            if clicks == 2 && selection.contains(point) { performMouseAction(doubleLeftAction) }
            return
        }
        let original = selection
        let mode: Mode
        if space && !selection.isEmpty {
            mode = .move
        } else if !selection.isEmpty, let handle = SelectionGeometry.handles.first(where: {
            let p = SelectionGeometry.point($0, in: selection)
            return abs(point.x - p.x) <= 6 && abs(point.y - p.y) <= 6
        }) {
            mode = .resize(handle)
        } else if selection.contains(point) && !selection.isEmpty {
            if clicks == 2 && doubleLeftAction != "none" && !doubleLeftAction.isEmpty {
                performMouseAction(doubleLeftAction)
                return
            }
            mode = .move
        } else {
            mode = .fresh
        }
        drag = Drag(start: point, original: original, mode: mode)
    }

    func dragged(_ point: CGPoint) {
        guard let drag else { return }
        if space, case .fresh = drag.mode, !selection.isEmpty, canvas == nil {
            let anchor = panAnchor ?? (point: point, rect: selection)
            panAnchor = anchor
            let moved = SelectionGeometry.move(anchor.rect, dx: (point.x - anchor.point.x).rounded(),
                                               dy: (point.y - anchor.point.y).rounded(), in: desktop)
            let start = CGPoint(x: drag.start.x + moved.minX - selection.minX,
                                y: drag.start.y + moved.minY - selection.minY)
            self.drag = Drag(start: start, original: drag.original, mode: .fresh)
            selection = moved
            for panel in panels { panel.surface.pointer = panel.convertPoint(fromScreen: point) }
            update()
            return
        }
        let dx = (point.x - drag.start.x).rounded()
        let dy = (point.y - drag.start.y).rounded()
        if dx == 0 && dy == 0 && selection == drag.original { return }
        if canvas?.superview != nil || pending != nil {
            if case .fresh = drag.mode { clearSelection() }
            else { clearSelection(preservingCanvas: true) }
        }
        hover = nil
        switch drag.mode {
        case .fresh:
            selection = CGRect(x: drag.start.x.rounded(), y: drag.start.y.rounded(),
                               width: dx, height: dy).standardized.intersection(desktop)
        case .move:
            selection = SelectionGeometry.move(drag.original, dx: dx, dy: dy, in: limits)
        case .resize(let handle):
            selection = SelectionGeometry.resize(drag.original, handle: handle, dx: dx, dy: dy, in: limits)
        }
        for panel in panels { panel.surface.pointer = panel.convertPoint(fromScreen: point) }
        update()
    }

    func up(_ point: CGPoint) {
        dragged(point)
        guard let drag else { return }
        self.drag = nil
        panAnchor = nil
        if case .fresh = drag.mode,
           abs(point.x - drag.start.x) < 2 && abs(point.y - drag.start.y) < 2 {
            clearSelection()
            if let target = targets.first(where: { $0.frame.contains(drag.start) }) {
                choose(target)
            } else if let panel = panels.first(where: { $0.frame.contains(drag.start) }) {
                selection = panel.frame
                crop()
            }
        } else if canvas?.superview == nil && pending == nil {
            crop()
        }
    }

    private func choose(_ target: SelectionTarget) {
        selection = target.frame
        windowSelected = true
        guard let window = target.window else {
            crop()
            return
        }
        update()
        let includeCursor = cursor
        pending = Task { [weak self] in
            let image = try? await SelectionCapture.window(window, cursor: includeCursor)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            if let image {
                self.windowSource = SelectionDisplay(frame: target.frame, image: image)
                self.show(image)
            } else {
                self.windowSelected = false
                self.selection = target.frame.intersection(self.desktop)
                self.crop()
            }
        }
    }

    private func crop() {
        if let windowSource, let image = SelectionDisplay.crop(selection, from: [windowSource]) {
            show(image)
            return
        }
        let displays = panels.compactMap { $0.surface.display }
        guard displays.contains(where: { !$0.frame.intersection(selection).isEmpty }) else {
            clearSelection()
            moved(NSEvent.mouseLocation)
            return
        }
        guard let image = SelectionDisplay.crop(selection, from: displays) else { end("error"); return }
        show(image)
    }

    private func show(_ image: CGImage) {
        if captureMode == .qr { end("qr", image); return }
        if captureMode == .ocr { end("ocr", image); return }
        func coverage(_ panel: SelectionPanel) -> CGFloat {
            let rect = panel.frame.intersection(selection)
            return rect.width * rect.height
        }
        guard let panel = panels.max(by: { coverage($0) < coverage($1) }) else { end("error"); return }
        var rect = panel.convertFromScreen(selection)
        // A single canvas cannot receive events across separate display Spaces.
        // Fit an entire spanning window/region on its largest participating display.
        if !panel.surface.bounds.contains(rect) {
            let bounds = panel.surface.bounds.insetBy(dx: 24, dy: 60)
            let factor = min(1, bounds.width / rect.width, bounds.height / rect.height)
            let w = rect.width * factor, h = rect.height * factor
            rect = CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
        }
        let view = canvas ?? AnnotationCanvas(frame: rect)
        view.frame = rect
        panel.surface.addSubview(view)
        install(view, image: image, panel: panel, rect: rect)
        if panel.isVisible { panel.makeKey() }
        update()
        if let deferredAction { action(deferredAction) }
    }

    private func install(_ view: AnnotationCanvas, image: CGImage, panel: SelectionPanel, rect: CGRect) {
        let replacing = canvas === view
        canvas = view
        view.onAction = { [weak self] in self?.action($0) }
        view.setEditingImage(editing)
        if replacing {
            view.replaceImage(image)
        } else {
            view.load(image)
        }
        view.layer?.shadowOpacity = 0
        if windowSelected {
            view.wantsLayer = true
            view.layer?.shadowRadius = 12
            view.layer?.shadowOffset = CGSize(width: 0, height: -5)
            view.layer?.shadowOpacity = shadow ? 0.45 : 0
        }
        let toolbar = view.toolbar
        pixelSize = CGSize(width: image.width, height: image.height)
        setRadius(radius)
        panel.surface.addSubview(toolbar)
        panel.surface.position(toolbar, below: rect)
    }

    func beginRightDrag(_ point: CGPoint) -> Bool {
        guard !editing, drag == nil else { return false }
        clearSelection()
        down(point, clicks: 1)
        return true
    }

    func cancelPendingRightClick() {
        pendingRightClick?.cancel()
        pendingRightClick = nil
    }

    private func performMouseAction(_ mouseAction: String) {
        switch mouseAction {
        case "", "none":
            return
        case "cancel":
            end("cancel")
        case "copy", "save", "copySave", "pin":
            action(mouseAction)
        default:
            return
        }
    }

    func rightClick(_ clicks: Int) {
        cancelPendingRightClick()
        let hasSingle = singleRightAction != "none" && !singleRightAction.isEmpty
        let hasDouble = doubleRightAction != "none" && !doubleRightAction.isEmpty
        guard hasSingle || hasDouble else { return }
        if clicks >= 2 {
            if hasDouble {
                performMouseAction(doubleRightAction)
            } else if hasSingle {
                performMouseAction(singleRightAction)
            }
            return
        }
        if !hasSingle {
            if doubleRightAction == "cancel" && !editing && !selection.isEmpty {
                drag = nil
                clearSelection()
                moved(NSEvent.mouseLocation)
            }
            return
        }
        if !hasDouble {
            performMouseAction(singleRightAction)
            return
        }
        let actionToRun = singleRightAction
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRightClick = nil
            self.performMouseAction(actionToRun)
        }
        pendingRightClick = work
        let delay = min(max(NSEvent.doubleClickInterval, 0.15), 0.4)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func doubleClickInEditor(_ point: CGPoint) -> Bool {
        guard editing, doubleLeftAction != "none", !doubleLeftAction.isEmpty,
              let scroll = canvas?.enclosingScrollView, scroll.frame.contains(point),
              canvas?.isDrawing == false else { return false }
        performMouseAction(doubleLeftAction)
        return true
    }

    func key(_ event: NSEvent, typing: Bool = false) -> Bool {
        if typing { return canvas?.handleKey(event) ?? false }
        if event.keyCode == 49 && !event.modifierFlags.contains(.command) {
            if editing { if !event.isARepeat { action("save") }; return true }
            if !space { saveOnSpaceUp = !tracking && !selection.isEmpty }
            if !space, let drag, case .fresh = drag.mode, !selection.isEmpty {
                panAnchor = (NSEvent.mouseLocation, selection)
            }
            space = true
            return true
        }
        if canvas?.handleKey(event) == true { return true }
        if event.keyCode == 53 { end("cancel"); return true }
        let command = event.modifierFlags.contains(.command)
        let character = event.charactersIgnoringModifiers?.lowercased()
        let direct = selection.isEmpty && (event.keyCode == 36 || event.keyCode == 76)
        if !editing && (direct || (command && character == "a") || (!command && character == "f")) {
            guard let panel = panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) else { return true }
            drag = nil
            clearSelection(preservingCanvas: true)
            windowSource = nil
            windowSelected = false
            selection = panel.frame
            if direct { deferredAction = "fullScreen" }
            crop()
            return true
        }
        guard !selection.isEmpty, drag == nil else { return false }
        if !command && character == "p" { action("pin"); return true }
        if command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": action("copy")
            case "s": action("save")
            case "p": action("pin")
            default: return false
            }
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 { action("finish"); return true }
        guard !editing, (123...126).contains(event.keyCode) else { return false }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
        let dy: CGFloat = event.keyCode == 125 ? -step : (event.keyCode == 126 ? step : 0)
        let next = event.modifierFlags.contains(.option)
            ? SelectionGeometry.resize(selection, handle: CGPoint(x: 1, y: 1), dx: dx, dy: dy, in: limits)
            : SelectionGeometry.move(selection, dx: dx, dy: dy, in: limits)
        if next != selection {
            clearSelection(preservingCanvas: true)
            selection = next
            crop()
        }
        return true
    }
}
