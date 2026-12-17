import AppKit
import ApplicationServices
import Carbon
import Foundation

@MainActor
final class InputSourceHUDController {
    private var panel: NonActivatingHUDPanel?
    private var effectView: HUDEffectView?
    private var iconView: NSImageView?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var iconCache: [String: NSImage] = [:]
    private var iconMisses = Set<String>()

    func show(sourceID: String, shortLabel: String, fullName: String, position: String) {
        let text = Self.formatText(shortLabel: shortLabel, fullName: fullName, position: position)
        let icon = resolveIcon(for: sourceID)
        guard !text.isEmpty || icon != nil else { return }

        generation &+= 1
        let gen = generation
        hideWorkItem?.cancel()
        hideWorkItem = nil

        let (panel, effect, iconView, label) = ensurePanel()
        let isBottom = (position == "bottom")

        label.font = isBottom
            ? .systemFont(ofSize: 15, weight: .medium)
            : .systemFont(ofSize: 13, weight: .semibold)
        label.stringValue = text
        label.isHidden = text.isEmpty

        let iconSize: CGFloat = isBottom ? 18 : 16
        let hasIcon = (icon != nil)
        let hasText = !text.isEmpty
        if let icon {
            iconView.image = icon
            iconView.isHidden = false
            iconView.layer?.cornerRadius = icon.isTemplate ? 0 : (isBottom ? 4 : 3)
            iconView.contentTintColor = icon.isTemplate ? .labelColor : nil
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }

        let mouseLoc = NSEvent.mouseLocation
        let anchorPoint: NSPoint
        let screenPoint: NSPoint
        if isBottom {
            anchorPoint = mouseLoc
            screenPoint = mouseLoc
        } else if let caret = Self.focusedCaretPoint() {
            anchorPoint = caret
            screenPoint = caret
        } else {
            anchorPoint = mouseLoc
            screenPoint = mouseLoc
        }

        let screen = NSScreen.screens.first(where: { NSMouseInRect(screenPoint, $0.frame, false) })
            ?? NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let horizontalPad: CGFloat = isBottom ? 16 : 10
        let spacing: CGFloat = (hasIcon && hasText) ? 6 : 0
        let minWidth: CGFloat = isBottom ? 64 : 32
        let height: CGFloat = isBottom ? 38 : 28
        let cornerRadius: CGFloat = isBottom ? 12 : 8

        let iconBlockWidth: CGFloat = hasIcon ? iconSize : 0
        let fittingTextWidth: CGFloat = hasText ? ceil(label.fittingSize.width) : 0
        let maxWidth = max(120, visibleFrame.width - 40)
        let rawContentWidth = iconBlockWidth + spacing + fittingTextWidth
        let width = min(maxWidth, max(minWidth, rawContentWidth + horizontalPad * 2))
        let panelSize = NSSize(width: width, height: height)

        let origin = Self.computeOrigin(
            panelSize: panelSize,
            position: position,
            anchorPoint: anchorPoint,
            visibleFrame: visibleFrame
        )

        effect.frame = NSRect(origin: .zero, size: panelSize)
        effect.layer?.cornerRadius = cornerRadius
        effect.applyBorder()

        let availableContentWidth = width - horizontalPad * 2
        let actualTextWidth = hasText ? min(fittingTextWidth, max(0, availableContentWidth - iconBlockWidth - spacing)) : 0
        let actualContentWidth = iconBlockWidth + spacing + actualTextWidth
        var cursorX = round((width - actualContentWidth) * 0.5)

        if hasIcon {
            iconView.frame = NSRect(
                x: cursorX,
                y: round((height - iconSize) * 0.5),
                width: iconSize,
                height: iconSize
            )
            cursorX += iconSize + spacing
        }
        if hasText {
            let textHeight = ceil(label.fittingSize.height)
            label.frame = NSRect(
                x: cursorX,
                y: round((height - textHeight) * 0.5),
                width: actualTextWidth,
                height: textHeight
            )
        }

        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen, let panel = self.panel else { return }
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    panel.orderOut(nil)
                } else {
                    NSAnimationContext.runAnimationGroup({ ctx in
                        ctx.duration = 0.22
                        panel.animator().alphaValue = 0
                    }, completionHandler: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.generation == gen else { return }
                            self.panel?.orderOut(nil)
                        }
                    })
                }
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    func hide() {
        generation &+= 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> (NonActivatingHUDPanel, HUDEffectView, NSImageView, NSTextField) {
        if let panel, let effectView, let iconView, let label {
            return (panel, effectView, iconView, label)
        }

        let p = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 48, height: 28),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        let effect = HUDEffectView(frame: NSRect(x: 0, y: 0, width: 48, height: 28))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.applyBorder()

        let imgView = NSImageView()
        imgView.imageScaling = .scaleProportionallyUpOrDown
        imgView.imageAlignment = .alignCenter
        imgView.wantsLayer = true
        imgView.layer?.masksToBounds = true
        imgView.isHidden = true
        effect.addSubview(imgView)

        let lbl = NSTextField(labelWithString: "")
        lbl.alignment = .center
        lbl.lineBreakMode = .byTruncatingTail
        lbl.textColor = .labelColor
        lbl.drawsBackground = false
        lbl.isBezeled = false
        lbl.isEditable = false
        lbl.isSelectable = false
        effect.addSubview(lbl)

        p.contentView = effect
        self.panel = p
        self.effectView = effect
        self.iconView = imgView
        self.label = lbl
        return (p, effect, imgView, lbl)
    }

    private func resolveIcon(for sourceID: String) -> NSImage? {
        let key = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if let cached = iconCache[key] {
            return cached
        }
        if iconMisses.contains(key) {
            return nil
        }

        if let loaded = Self.loadTISIcon(for: key) {
            iconCache[key] = loaded
            return loaded
        }
        iconMisses.insert(key)
        return nil
    }

    private static func loadTISIcon(for sourceID: String) -> NSImage? {
        if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let currentID = tisStringProperty(current, kTISPropertyInputSourceID),
           currentID == sourceID {
            return extractIcon(from: current)
        }

        let filter = [kTISPropertyInputSourceID as String: sourceID] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else {
            return nil
        }
        return extractIcon(from: source)
    }

    private static func tisStringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func extractIcon(from source: TISInputSource) -> NSImage? {
        var image: NSImage?
        var hintTemplate = false

        if let rawURL = TISGetInputSourceProperty(source, kTISPropertyIconImageURL) {
            let url = Unmanaged<CFURL>.fromOpaque(rawURL).takeUnretainedValue() as URL
            if let loaded = NSImage(contentsOf: url), loaded.isValid {
                image = loaded
                if url.pathExtension.lowercased() == "pdf"
                    || url.lastPathComponent.localizedCaseInsensitiveContains("template") {
                    hintTemplate = true
                }
            }
        }

        if image == nil, let rawRef = TISGetInputSourceProperty(source, kTISPropertyIconRef) {
            let iconRef = IconRef(rawRef)
            let loaded = NSImage(iconRef: iconRef)
            if loaded.isValid {
                image = loaded
            }
        }

        guard let result = image, let copied = result.copy() as? NSImage else {
            return nil
        }
        copied.size = NSSize(width: 18, height: 18)
        if copied.isTemplate || hintTemplate || isMonochromeDarkIcon(copied) {
            copied.isTemplate = true
        }
        return copied
    }

    private static func isMonochromeDarkIcon(_ image: NSImage) -> Bool {
        let dim = 16
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: dim,
            pixelsHigh: dim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: dim * 4,
            bitsPerPixel: 32
        ) else {
            return false
        }
        rep.size = NSSize(width: dim, height: dim)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: dim, height: dim).fill()
        image.draw(
            in: NSRect(x: 0, y: 0, width: dim, height: dim),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return false }
        var visibleCount = 0
        var lumSum = 0.0
        let total = dim * dim
        for i in 0..<total {
            let offset = i * 4
            let a = Int(data[offset + 3])
            guard a > 16 else { continue }
            visibleCount += 1
            // Un-premultiply roughly for chroma & luminance check.
            let r = min(255, Int(data[offset]) * 255 / a)
            let g = min(255, Int(data[offset + 1]) * 255 / a)
            let b = min(255, Int(data[offset + 2]) * 255 / a)
            let chroma = max(r, g, b) - min(r, g, b)
            if chroma > 24 {
                return false
            }
            lumSum += (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255.0
        }
        guard visibleCount > 0 else { return false }
        let avgLum = lumSum / Double(visibleCount)
        let opaqueRatio = Double(visibleCount) / Double(total)
        return avgLum < 0.35 && opaqueRatio < 0.95
    }

    nonisolated static func formatText(shortLabel: String, fullName: String, position: String) -> String {
        let short = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if position == "bottom" {
            return !full.isEmpty ? full : short
        }
        return !short.isEmpty ? short : full
    }

    nonisolated static func computeOrigin(
        panelSize: NSSize,
        position: String,
        anchorPoint: NSPoint,
        visibleFrame: NSRect
    ) -> NSPoint {
        let margin: CGFloat = 10
        var x: CGFloat
        var y: CGFloat

        if position == "bottom" {
            x = visibleFrame.midX - panelSize.width * 0.5
            y = visibleFrame.minY + 88
        } else {
            x = anchorPoint.x + 14
            y = anchorPoint.y - panelSize.height - 10
            if x + panelSize.width > visibleFrame.maxX - margin {
                x = anchorPoint.x - panelSize.width - 14
            }
            if y < visibleFrame.minY + margin {
                y = anchorPoint.y + 18
            }
        }

        let maxX = max(visibleFrame.minX + margin, visibleFrame.maxX - panelSize.width - margin)
        let maxY = max(visibleFrame.minY + margin, visibleFrame.maxY - panelSize.height - margin)
        x = min(maxX, max(visibleFrame.minX + margin, x))
        y = min(maxY, max(visibleFrame.minY + margin, y))
        return NSPoint(x: round(x), y: round(y))
    }

    private static func focusedCaretPoint() -> NSPoint? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.03)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef else { return nil }
        let focused = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.03)

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else { return nil }

        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            focused,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        ) == .success, let boundsRef else { return nil }

        var rect = CGRect.zero
        guard AXValueGetType(boundsRef as! AXValue) == .cgRect,
              AXValueGetValue(boundsRef as! AXValue, .cgRect, &rect) else { return nil }
        guard rect.height > 0, rect.height < 200, rect.width < 1000,
              rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }

        guard let primaryHeight = NSScreen.screens.first?.frame.height, primaryHeight > 0 else { return nil }
        return NSPoint(x: rect.maxX, y: primaryHeight - rect.maxY)
    }
}

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class HUDEffectView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorder()
    }

    func applyBorder() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.18).cgColor
            : NSColor.black.withAlphaComponent(0.12).cgColor
    }
}
