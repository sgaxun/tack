import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ShelfItems {
    private static let maxThumbnailEdge: CGFloat = 480

    static let cacheDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("tack-shelf-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    struct Item {
        let id = UUID()
        let thumbnail: CGImage
        let pixelSize: CGSize
        private let imageURL: URL?
        private let originalURL: URL?
        private let docMeta: (size: CGSize, marks: [AnnotationMark], shadow: Bool, radius: CGFloat)?

        init(image: CGImage, document: AnnotationDocument? = nil) {
            self.pixelSize = CGSize(width: image.width, height: image.height)
            self.thumbnail = ShelfItems.makeThumbnail(from: image)
            if max(image.width, image.height) > Int(ShelfItems.maxThumbnailEdge) {
                self.imageURL = ShelfItems.writePNG(image, name: "\(id.uuidString).png")
            } else {
                self.imageURL = nil
            }
            if let document {
                self.docMeta = (document.size, document.marks, document.shadow, document.radius)
                if max(document.original.width, document.original.height) > Int(ShelfItems.maxThumbnailEdge) {
                    self.originalURL = ShelfItems.writePNG(document.original, name: "\(id.uuidString)-orig.png")
                } else {
                    self.originalURL = nil
                }
            } else {
                self.docMeta = nil
                self.originalURL = nil
            }
        }

        func fullImage() -> CGImage {
            if let imageURL, let decoded = ShelfItems.readPNG(imageURL) {
                return decoded
            }
            return thumbnail
        }

        func fullDocument() -> AnnotationDocument? {
            guard let docMeta else { return nil }
            let orig = originalURL.flatMap(ShelfItems.readPNG) ?? fullImage()
            return AnnotationDocument(original: orig, size: docMeta.size, marks: docMeta.marks,
                                      shadow: docMeta.shadow, radius: docMeta.radius)
        }

        func removeFiles() {
            if let imageURL { try? FileManager.default.removeItem(at: imageURL) }
            if let originalURL { try? FileManager.default.removeItem(at: originalURL) }
        }
    }

    private(set) var items: [Item] = []
    private(set) var selection: Set<UUID> = []
    private(set) var focus: UUID?
    private var anchor: UUID?
    var selected: [Item] { items.filter { selection.contains($0.id) } }
    var current: CGImage? { items.first { $0.id == focus }?.thumbnail }
    var currentAspectRatio: CGFloat? {
        guard let item = items.first(where: { $0.id == focus }), item.pixelSize.height > 0 else { return nil }
        return item.pixelSize.width / item.pixelSize.height
    }

    mutating func add(_ image: CGImage, capacity: Int, document: AnnotationDocument? = nil) {
        let item = Item(image: image, document: document)
        items.insert(item, at: 0)
        select(item.id)
        trim(capacity)
    }

    mutating func trim(_ capacity: Int) {
        let limit = max(1, capacity)
        guard items.count > limit else { return }
        remove(Set(items.dropFirst(limit).map(\.id)))
    }

    mutating func select(_ id: UUID, extending: Bool = false, range: Bool = false) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if range, let start = items.firstIndex(where: { $0.id == anchor }) {
            selection = Set(items[min(start, index)...max(start, index)].map(\.id))
        } else {
            anchor = id
            if extending {
                if selection.contains(id), selection.count > 1 {
                    selection.remove(id)
                    focus = selected.first?.id
                    return
                }
                selection.insert(id)
            } else {
                selection = [id]
            }
        }
        focus = id
    }

    mutating func selectAll() { selection = Set(items.map(\.id)) }

    mutating func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for item in items where ids.contains(item.id) {
            item.removeFiles()
        }
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        if selection.isEmpty, let first = items.first { selection.insert(first.id) }
        if let id = focus, ids.contains(id) { focus = selected.first?.id }
        if let id = anchor, ids.contains(id) { anchor = focus }
    }

    mutating func removeAll() {
        for item in items { item.removeFiles() }
        items.removeAll()
        selection.removeAll()
        focus = nil
        anchor = nil
    }

    private static func makeThumbnail(from image: CGImage) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let longest = max(w, h)
        guard longest > maxThumbnailEdge, w > 0, h > 0 else { return image }
        let scale = maxThumbnailEdge / longest
        let tw = max(1, Int((w * scale).rounded()))
        let th = max(1, Int((h * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? image
    }

    private static func writePNG(_ image: CGImage, name: String) -> URL? {
        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let url = cacheDirectory.appendingPathComponent(name)
            guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return url
        } catch {
            return nil
        }
    }

    private static func readPNG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

@MainActor
final class ShelfManager: NSObject {
    var onAction: ((String, CGImage, AnnotationDocument?) -> Void)?
    enum Mode: String { case hanging, preview, mini, off }
    private var mode = Mode.off
    enum Corner: String {
        case topLeft, bottomLeft, bottomRight, topRight
        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
    }
    private var corner = Corner.topRight
    private var display = ""
    private var hover = true
    private var duration = 0
    private var capacity = 10
    private var removeOnDrop = false
    private(set) var shown = false
    private var suspended = false
    private var resetOnResume = false
    private var stopped = false
    private(set) var expanded = false
    private var inside = false
    private var dragging = false
    private var timeout: Timer?
    private var edgeTimer: Timer?
    private var edgeArmed = true
    private var trackingEdge = false
    private var panel: NSPanel?
    private weak var shelfView: ShelfView?
    private var cord: NSPanel?
    private weak var glass: NSVisualEffectView?
    var captureWindowIDs: Set<CGWindowID> {
        guard let panel, panel.isVisible, panel.windowNumber > 0,
              shelfView?.previewVisible != true, !dragging else { return [] }
        var ids: Set<CGWindowID> = [CGWindowID(panel.windowNumber)]
        if let cord, cord.isVisible, cord.windowNumber > 0 { ids.insert(CGWindowID(cord.windowNumber)) }
        return ids
    }
    private(set) var store = ShelfItems()

    private let resolveScreen: (String) -> NSScreen?

    override convenience init() {
        self.init { name in
            (name.isEmpty ? nil : NSScreen.screens.first { $0.localizedName == name })
                ?? NSScreen.main ?? NSScreen.screens.first
        }
    }

    init(resolveScreen: @escaping (String) -> NSScreen?) {
        self.resolveScreen = resolveScreen
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        DispatchQueue.global(qos: .utility).async { ShelfFiles.prune() }
    }

    func configure(mode: String, display: String, corner: String = "topRight", hover: Bool, duration: Int,
                   capacity: Int, removeOnDrop: Bool) {
        guard !stopped else { return }
        let next = Mode(rawValue: mode) ?? .off
        if self.mode != next || self.hover != hover || self.display != display {
            expanded = next != .mini && (shown || !store.items.isEmpty)
            shown = expanded || (next == .mini && !store.items.isEmpty)
            trackingEdge = false
            edgeArmed = true
        }
        self.mode = next
        self.corner = Corner(rawValue: corner) ?? .topRight
        self.display = display
        self.hover = hover
        self.duration = max(0, duration)
        self.capacity = max(1, capacity)
        self.removeOnDrop = removeOnDrop
        store.trim(self.capacity)
        if next == .off {
            shown = false
            store.removeAll()
        }
        refresh()
    }

    func add(_ image: CGImage, document: AnnotationDocument? = nil) {
        guard !stopped, mode != .off else { return }
        let minimized = mode == .preview && shown && !expanded && !store.items.isEmpty
        store.add(image, capacity: capacity, document: document)
        expanded = !minimized && (mode != .mini || (inside && expanded))
        shown = true
        if suspended { resetOnResume = true; return }
        refresh(resetScroll: true)
    }

    func minimize() {
        guard mode == .preview || mode == .mini, shown, expanded, !store.items.isEmpty, !dragging else { return }
        expanded = false
        refresh()
    }

    func toggle() {
        guard !stopped, mode != .off else { return }
        expanded = !shown || !expanded
        shown = expanded || (mode == .mini && !store.items.isEmpty)
        trackingEdge = false
        refresh()
    }

    func suspend(_ value: Bool, untilCovered: Bool = false) {
        guard suspended != value else { return }
        suspended = value
        if value && untilCovered {
            timeout?.invalidate()
            watchEdge(on: nil)
            panel?.ignoresMouseEvents = true
            return
        }
        panel?.ignoresMouseEvents = false
        refresh(resetScroll: resetOnResume)
        if !value { resetOnResume = false }
    }

    func coveredBySelection() {
        if suspended { hidePanels() }
    }

    private func hidePanels() {
        cord?.orderOut(nil)
        panel?.orderOut(nil)
    }

    func shutdown() {
        stopped = true
        NotificationCenter.default.removeObserver(self)
        shown = false
        refresh()
        panel?.close()
        cord?.close()
        cord = nil
        panel = nil
        store.removeAll()
        store = ShelfItems()
        onAction = nil
    }

    @objc private func screenChanged() {
        trackingEdge = false
        refresh()
    }

    static func frame(for mode: Mode, expanded: Bool, count: Int, in area: NSRect,
                      corner: Corner = .topRight, aspectRatio: CGFloat = 1.6) -> NSRect {
        guard mode != .off else { return .zero }
        let compact = !expanded && mode != .preview
        if compact && mode == .mini {
            let size = ShelfView.miniSize
            return NSRect(x: corner.left ? area.minX : area.maxX - size.width,
                          y: corner.top ? area.maxY - size.height - 20 : area.minY + 20,
                          width: size.width, height: size.height)
        }
        if mode == .hanging && expanded && count > 0 {
            let width = min(area.width - 16, CGFloat(min(count, 5)) * ShelfCord.pitch)
            return NSRect(x: floor(area.midX - width / 2), y: area.maxY - ShelfCord.panelHeight,
                          width: width, height: ShelfCord.panelHeight)
        }
        if (mode == .preview || (mode == .mini && expanded)) && count > 0 {
            let width = min(ShelfView.previewSize.width, max(1, area.width - 32))
            let height = min(max(1, area.height - 40), CGFloat(count) * ShelfView.previewPitch - ShelfView.previewGap)
            return NSRect(x: corner.left ? area.minX + 16 : area.maxX - width - 16,
                          y: corner.top ? area.maxY - height - 20 : area.minY + 20,
                          width: width, height: height)
        }
        let width = compact ? 64.0
            : min(area.width - 24, max(256, CGFloat(min(count, 5) * 120 + 16)))
        let height: CGFloat
        if !compact && count == 1 {
            height = min(width, max(108, (width / max(0.01, aspectRatio)).rounded()))
        } else {
            height = compact ? 16 : (count == 0 ? 78 : 136)
        }
        switch mode {
        case .hanging:
            return NSRect(x: floor(area.midX - width/2), y: area.maxY - height, width: width, height: height)
        case .mini, .preview:
            let margin: CGFloat = mode == .mini ? 0 : 12
            return NSRect(x: corner.left ? area.minX + margin : area.maxX - width - margin,
                          y: corner.top ? area.maxY - height - 12 : area.minY + 12,
                          width: width, height: height)
        case .off: return .zero
        }
    }

    // The menu bar sits above visibleFrame. Watching the physical edge also
    // works when the shelf has no on-screen window, without intercepting clicks.
    private var watchesEdge: Bool {
        mode == .hanging && hover && !store.items.isEmpty && !suspended && !stopped
    }

    private func watchEdge(on screen: NSScreen?) {
        edgeTimer?.invalidate()
        edgeTimer = nil
        guard watchesEdge, let screen else { return }
        let frame = screen.frame, area = screen.visibleFrame
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.trackPointer(NSEvent.mouseLocation, screen: frame, area: area)
            }
        }
        timer.tolerance = 0.015
        edgeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func trackPointer(_ point: NSPoint, screen: NSRect, area: NSRect) {
        guard watchesEdge, !dragging else { return }
        let onScreen = point.x >= screen.minX && point.x < screen.maxX && point.y <= screen.maxY
        let atEdge = onScreen && point.y >= screen.maxY - 2
        if !atEdge { edgeArmed = true }
        if atEdge && edgeArmed {
            edgeArmed = false
            trackingEdge = true
            if !shown || !expanded { expand() }
            timeout?.invalidate()
        }
        guard trackingEdge else { return }
        let frame = Self.frame(for: .hanging, expanded: true, count: store.items.count, in: area)
        // Keep the path across the menu bar to the shelf open.
        if atEdge || (onScreen && point.y >= area.maxY) { return }
        trackingEdge = false
        pointer(frame.contains(point))
    }

    private func refresh(resetScroll: Bool = false) {
        shelfView?.closePreview()
        timeout?.invalidate()
        timeout = nil
        let screen = !suspended && !stopped && (shown || watchesEdge) ? resolveScreen(display) : nil
        watchEdge(on: screen)
        guard shown, !suspended, !stopped else {
            hidePanels()
            inside = false
            trackingEdge = false
            if !shown { expanded = false }
            return
        }
        guard !dragging else { return }
        guard let screen else { hidePanels(); return }
        if panel == nil {
            let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.acceptsMouseMovedEvents = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.animationBehavior = .none
            let glass = NSVisualEffectView()
            glass.material = .hudWindow
            glass.blendingMode = .behindWindow
            glass.state = .active
            glass.wantsLayer = true
            glass.layer?.masksToBounds = true
            glass.layer?.cornerCurve = .continuous
            glass.layer?.borderWidth = 0.75
            glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.19).cgColor
            let root = NSView()
            root.wantsLayer = true
            glass.autoresizingMask = [.width, .height]
            root.addSubview(glass)
            self.glass = glass
            window.contentView = root
            let view = ShelfView(manager: self)
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
            root.addSubview(view)
            shelfView = view
            panel = window
        }
        guard let panel, let view = shelfView else { return }
        let compact = !expanded
        let displayMode: Mode = compact && mode == .preview ? .mini : (!compact && mode == .mini ? .preview : mode)
        let stack = displayMode == .preview && !store.items.isEmpty
        let frame = Self.frame(for: displayMode, expanded: expanded, count: store.items.count,
                               in: screen.visibleFrame, corner: corner,
                               aspectRatio: store.currentAspectRatio ?? 1.6)
        panel.setFrame(frame, display: false)
        let suspendedCards = mode == .hanging && expanded && !store.items.isEmpty
        glass?.isHidden = suspendedCards || stack
        if suspendedCards {
            if cord == nil {
                let line = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
                line.isReleasedWhenClosed = false
                line.collectionBehavior = panel.collectionBehavior
                line.level = panel.level
                line.hidesOnDeactivate = false
                line.ignoresMouseEvents = true
                line.backgroundColor = .clear
                line.isOpaque = false
                line.hasShadow = false
                line.animationBehavior = .none
                line.contentView = ShelfCord()
                cord = line
            }
            cord?.setFrame(NSRect(x: screen.frame.minX, y: frame.maxY - ShelfCord.height,
                                  width: screen.frame.width, height: ShelfCord.height), display: true)
            cord?.orderFrontRegardless()
        } else {
            cord?.orderOut(nil)
        }
        let single = !compact && store.items.count == 1
        let mini = displayMode == .mini && compact
        glass?.layer?.borderWidth = mini ? 0 : 0.75
        glass?.layer?.cornerCurve = mini ? .circular : .continuous
        glass?.layer?.cornerRadius = mini ? ShelfView.miniRadius : (compact ? 12 : 16)
        glass?.layer?.maskedCorners = mini
            ? (corner.left ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMinXMaxYCorner])
            : [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        view.cordWidth = screen.frame.width
        view.cordCenter = screen.frame.midX - frame.minX
        view.render(compact: compact, resetScroll: resetScroll, hanging: mode == .hanging,
                    left: corner.left, single: single, stack: stack, top: corner.top)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        inside = panel.frame.contains(NSEvent.mouseLocation)
        view.showTools(inside)
        scheduleTimeout()
    }

    private func scheduleTimeout() {
        timeout?.invalidate()
        guard duration > 0, shown, !suspended, !inside, !dragging, !trackingEdge,
              expanded else { return }
        let timer = Timer(timeInterval: TimeInterval(duration), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.expire()
            }
        }
        timeout = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func expire() {
        guard shown, !suspended, !dragging else { return }
        if mode == .preview || watchesEdge { shown = false }
        expanded = false
        refresh()
    }

    func pointer(_ entered: Bool) {
        guard shown, !suspended, !dragging else { return }
        inside = entered
        if entered { trackingEdge = false }
        if mode == .hanging && hover && expanded != entered {
            expanded = entered
            shown = entered
            refresh()
        } else {
            scheduleTimeout()
        }
    }

    func expand() {
        guard !stopped, !suspended, mode != .off else { return }
        shown = true
        expanded = true
        refresh()
    }

    func select(_ id: UUID, flags: NSEvent.ModifierFlags) {
        store.select(id, extending: flags.contains(.command), range: flags.contains(.shift))
        shelfView?.needsDisplay = true
    }

    func perform(_ action: String) {
        switch action {
        case "all":
            store.selectAll()
            shelfView?.needsDisplay = true
        case "remove":
            remove(store.selection)
        case "hide":
            toggle()
        case "copy", "save", "pin", "edit", "qr":
            if let item = store.items.first(where: { $0.id == store.focus }) {
                onAction?(action, item.fullImage(), item.fullDocument())
            }
        default: break
        }
    }

    private func remove(_ ids: Set<UUID>) {
        store.remove(ids)
        if store.items.isEmpty { shown = false }
        refresh()
    }

    func beginDrag() {
        dragging = true
        if mode == .preview || (mode == .mini && expanded) { panel?.alphaValue = 0 }
        timeout?.invalidate()
    }

    func endDrag(ids: Set<UUID>, accepted: Bool) {
        dragging = false
        panel?.alphaValue = 1
        if watchesEdge, let panel, !panel.frame.contains(NSEvent.mouseLocation) {
            shown = false
        }
        if accepted && removeOnDrop { remove(ids) } else { refresh() }
    }
}
