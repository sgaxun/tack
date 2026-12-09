import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit

final class WindowSwitcherController: @unchecked Sendable {
    private struct WindowEntry {
        let title: String
        let axElement: AXUIElement?
        let nsWindow: NSWindow?
        let minimized: Bool
        let frame: CGRect
        let cgWindowID: CGWindowID?
    }

    private struct AppEntry {
        let bundleID: String
        let name: String
        let icon: NSImage
        let isPinned: Bool
        let isRunning: Bool
        let runningApp: NSRunningApplication?
        let windows: [WindowEntry]
        let shortcutIndex: Int?
    }

    @MainActor private var panel: NSPanel?
    @MainActor private var subPanel: NSPanel?
    @MainActor private var pinnedApps: [AppInfo] = []
    @MainActor private var currentEntries: [AppEntry] = []
    @MainActor private var onPinAction: ((String, String, String) -> Void)?

    private let frameLock = NSLock()
    private var visibleFrameCocoa: NSRect?
    private var visibleSubFrameCocoa: NSRect?
    private var cachedPrimaryHeight: CGFloat = 900

    @MainActor private var keyMonitor: Any?
    @MainActor private var localKeyMonitor: Any?
    @MainActor private var globalClickMonitor: Any?
    @MainActor private var localClickMonitor: Any?

    @MainActor private weak var selectedCardView: SwitcherCardView?
    @MainActor private var hoveredBundleID: String?
    @MainActor private var subPanelHideWork: DispatchWorkItem?
    @MainActor private var subPanelGen: UInt64 = 0

    @MainActor private var pinnedCardViews: [SwitcherCardView] = []
    @MainActor private var pinnedGridColumns: Int = 5
    @MainActor private var pinnedGridStartY: CGFloat = 20
    @MainActor private var draggingOriginalIndex: Int?
    @MainActor private var draggingTargetIndex: Int?

    private let cardWidth: CGFloat = 172
    private let cardHeight: CGFloat = 58
    private let cardGap: CGFloat = 10
    private let outerPad: CGFloat = 18

    @MainActor
    func toggle(pinnedApps: [AppInfo], onPinAction: @escaping (String, String, String) -> Void) {
        self.pinnedApps = pinnedApps
        self.onPinAction = onPinAction
        if let panel, panel.isVisible {
            hide()
            return
        }
        show()
    }

    @MainActor
    func updatePinnedApps(_ pinnedApps: [AppInfo]) {
        self.pinnedApps = pinnedApps
        if let panel, panel.isVisible {
            rebuildContent(keepingFrameOrigin: true)
        }
    }

    @MainActor
    func hide() {
        subPanelHideWork?.cancel()
        subPanelHideWork = nil
        subPanelGen &+= 1
        frameLock.lock()
        visibleFrameCocoa = nil
        visibleSubFrameCocoa = nil
        frameLock.unlock()
        removeMonitors()
        subPanel?.orderOut(nil)
        panel?.orderOut(nil)
        currentEntries = []
        selectedCardView = nil
        hoveredBundleID = nil
        pinnedCardViews = []
        draggingOriginalIndex = nil
        draggingTargetIndex = nil
    }

    func containsCGPoint(_ cgPoint: CGPoint) -> Bool {
        frameLock.lock()
        let frame = visibleFrameCocoa
        let subFrame = visibleSubFrameCocoa
        let pHeight = cachedPrimaryHeight
        frameLock.unlock()
        let cocoaPt = NSPoint(x: cgPoint.x, y: pHeight - cgPoint.y)
        if let frame, NSPointInRect(cocoaPt, frame) {
            return true
        }
        if let subFrame, NSPointInRect(cocoaPt, subFrame) {
            return true
        }
        return false
    }

    @MainActor
    private func show() {
        ensurePanel()
        rebuildContent(keepingFrameOrigin: false)
        installMonitors()
        if let frame = panel?.frame {
            let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            frameLock.lock()
            visibleFrameCocoa = frame
            cachedPrimaryHeight = pHeight
            frameLock.unlock()
        }
        panel?.orderFrontRegardless()
    }

    @MainActor
    private func ensurePanel() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 320),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.animationBehavior = .utilityWindow
            panel = p
        }
        if subPanel == nil {
            let sp = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            sp.isFloatingPanel = true
            sp.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            sp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            sp.backgroundColor = .clear
            sp.isOpaque = false
            sp.hasShadow = true
            sp.hidesOnDeactivate = false
            sp.animationBehavior = .none
            subPanel = sp
        }
    }

    @MainActor
    private func pinnedSlotFrame(index: Int) -> NSRect {
        let row = index / pinnedGridColumns
        let col = index % pinnedGridColumns
        return NSRect(
            x: CGFloat(col) * (cardWidth + cardGap),
            y: pinnedGridStartY + CGFloat(row) * (cardHeight + cardGap),
            width: cardWidth,
            height: cardHeight
        )
    }

    @MainActor
    private func rebuildContent(keepingFrameOrigin: Bool) {
        guard let panel else { return }
        hideSubPanelImmediately()
        pinnedCardViews = []
        draggingOriginalIndex = nil
        draggingTargetIndex = nil
        let entries = collectEntries()
        currentEntries = entries

        let pinned = entries.filter { $0.isPinned }
        let others = entries.filter { !$0.isPinned }

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSPointInRect(mouseLoc, $0.frame) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cols = visible.width >= 980 ? 5 : 4

        let gridWidth = CGFloat(cols) * cardWidth + CGFloat(cols - 1) * cardGap
        let totalWidth = gridWidth + outerPad * 2

        let pinnedRows = pinned.isEmpty ? 0 : (pinned.count + cols - 1) / cols
        let otherRows = others.isEmpty ? 0 : (others.count + cols - 1) / cols

        var bodyHeight: CGFloat = outerPad * 2 + 28 + 16
        if pinnedRows > 0 {
            bodyHeight += 20 + CGFloat(pinnedRows) * cardHeight + CGFloat(max(0, pinnedRows - 1)) * cardGap + 12
        }
        if otherRows > 0 {
            bodyHeight += 20 + CGFloat(otherRows) * cardHeight + CGFloat(max(0, otherRows - 1)) * cardGap + 4
        }
        if pinnedRows == 0 && otherRows == 0 {
            bodyHeight += 60
        }

        let maxHeight = min(bodyHeight, visible.height - 80)
        let totalHeight = max(180, maxHeight)

        let origin: NSPoint
        if keepingFrameOrigin {
            origin = NSPoint(
                x: panel.frame.origin.x,
                y: panel.frame.maxY - totalHeight
            )
        } else {
            origin = NSPoint(
                x: visible.midX - totalWidth * 0.5,
                y: visible.minY + (visible.height - totalHeight) * 0.62
            )
        }
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: totalWidth, height: totalHeight), display: false)
        if keepingFrameOrigin {
            let pHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            frameLock.lock()
            visibleFrameCocoa = panel.frame
            cachedPrimaryHeight = pHeight
            frameLock.unlock()
        }

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: totalWidth, height: totalHeight))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor

        let root = NSView(frame: effect.bounds)
        root.autoresizingMask = [.width, .height]
        effect.addSubview(root)

        // Header
        let headerY = totalHeight - outerPad - 22
        let titleLabel = NSTextField(labelWithString: "应用与窗口切换")
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.frame = NSRect(x: outerPad, y: headerY, width: 200, height: 20)
        root.addSubview(titleLabel)

        let hintLabel = NSTextField(labelWithString: "悬停多窗口选窗口 · 拖动固定卡片排序 · 1–9 直达 · Esc 关闭")
        hintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = NSColor(white: 1.0, alpha: 0.55)
        hintLabel.alignment = .right
        hintLabel.frame = NSRect(x: totalWidth - outerPad - 400, y: headerY + 1, width: 400, height: 18)
        root.addSubview(hintLabel)

        // Scrollable grid area
        let scrollY = outerPad
        let scrollTop = headerY - 8
        let scrollHeight = max(60, scrollTop - scrollY)

        let scroll = NSScrollView(frame: NSRect(x: outerPad, y: scrollY, width: gridWidth, height: scrollHeight))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        var rawDocHeight: CGFloat = 0
        if pinnedRows > 0 {
            rawDocHeight += 20 + CGFloat(pinnedRows) * cardHeight + CGFloat(max(0, pinnedRows - 1)) * cardGap + 12
        }
        if otherRows > 0 {
            rawDocHeight += 20 + CGFloat(otherRows) * cardHeight + CGFloat(max(0, otherRows - 1)) * cardGap + 4
        }
        scroll.hasVerticalScroller = (rawDocHeight > scrollHeight + 1)
        let docHeight = max(rawDocHeight, scrollHeight)

        let docView = FlippedView(frame: NSRect(x: 0, y: 0, width: gridWidth, height: docHeight))
        var cursorY: CGFloat = 0

        if !pinned.isEmpty {
            let sec = sectionLabel("固定应用", frame: NSRect(x: 0, y: cursorY, width: gridWidth, height: 16))
            docView.addSubview(sec)
            cursorY += 20
            pinnedGridColumns = cols
            pinnedGridStartY = cursorY
            cursorY = layoutGrid(entries: pinned, columns: cols, in: docView, startY: cursorY) + 12
        }

        if !others.isEmpty {
            let sec = sectionLabel("运行中的应用", frame: NSRect(x: 0, y: cursorY, width: gridWidth, height: 16))
            docView.addSubview(sec)
            cursorY += 20
            _ = layoutGrid(entries: others, columns: cols, in: docView, startY: cursorY)
        }

        if pinned.isEmpty && others.isEmpty {
            let empty = NSTextField(labelWithString: "暂无运行中的应用")
            empty.font = NSFont.systemFont(ofSize: 13)
            empty.textColor = NSColor(white: 1.0, alpha: 0.55)
            empty.alignment = .center
            empty.frame = NSRect(x: 0, y: (docHeight - 20) * 0.5, width: gridWidth, height: 20)
            docView.addSubview(empty)
        }

        scroll.documentView = docView
        root.addSubview(scroll)
        panel.contentView = effect
    }

    private func sectionLabel(_ text: String, frame: NSRect) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        lbl.textColor = NSColor(white: 1.0, alpha: 0.55)
        lbl.frame = frame
        return lbl
    }

    @MainActor
    private func layoutGrid(entries: [AppEntry], columns: Int, in container: NSView, startY: CGFloat) -> CGFloat {
        for (idx, entry) in entries.enumerated() {
            let row = idx / columns
            let col = idx % columns
            let x = CGFloat(col) * (cardWidth + cardGap)
            let y = startY + CGFloat(row) * (cardHeight + cardGap)
            let card = SwitcherCardView(
                frame: NSRect(x: x, y: y, width: cardWidth, height: cardHeight),
                entry: entry,
                onHover: { [weak self] cardView in
                    guard let self, self.draggingOriginalIndex == nil else { return }
                    self.subPanelHideWork?.cancel()
                    self.subPanelHideWork = nil
                    self.selectedCardView?.setHovered(false)
                    cardView.setHovered(true)
                    self.selectedCardView = cardView
                    if entry.windows.count >= 2 {
                        self.showSubPanel(for: entry, anchorCard: cardView)
                    } else {
                        self.hideSubPanelImmediately()
                    }
                },
                onHoverExit: { [weak self] in
                    guard let self, self.draggingOriginalIndex == nil else { return }
                    self.scheduleSubPanelHide()
                },
                onActivate: { [weak self] in
                    self?.activateApp(entry)
                },
                onPinAction: { [weak self] kind in
                    self?.onPinAction?(kind, entry.bundleID, entry.name)
                },
                onHideApp: { [weak self] in
                    entry.runningApp?.hide()
                    self?.hide()
                },
                onQuitApp: { [weak self] in
                    guard let self else { return }
                    if entry.bundleID == Bundle.main.bundleIdentifier {
                        self.hideSubPanelImmediately()
                        for w in Self.selfNormalWindows() {
                            w.close()
                        }
                        self.rebuildContent(keepingFrameOrigin: true)
                        if let panel = self.panel {
                            self.frameLock.lock()
                            self.visibleFrameCocoa = panel.frame
                            self.frameLock.unlock()
                        }
                        return
                    }
                    if entry.bundleID != "com.apple.finder" {
                        entry.runningApp?.terminate()
                    }
                    self.hideSubPanelImmediately()
                    for delay in [0.25, 0.75] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            Task { @MainActor [weak self] in
                                guard let self, let panel = self.panel, panel.isVisible else { return }
                                self.rebuildContent(keepingFrameOrigin: true)
                                self.frameLock.lock()
                                self.visibleFrameCocoa = panel.frame
                                self.frameLock.unlock()
                            }
                        }
                    }
                },
                onDragBegin: !entry.isPinned ? nil : { [weak self] card in
                    guard let self, self.pinnedCardViews.count >= 2,
                          let origIdx = self.pinnedCardViews.firstIndex(where: { $0 === card }) else { return }
                    self.hideSubPanelImmediately()
                    self.draggingOriginalIndex = origIdx
                    self.draggingTargetIndex = origIdx
                    card.superview?.addSubview(card, positioned: .above, relativeTo: nil)
                    card.setDraggingStyle(true)
                },
                onDragMove: !entry.isPinned ? nil : { [weak self] card in
                    guard let self, self.draggingOriginalIndex != nil, self.pinnedCardViews.count >= 2 else { return }
                    let cx = card.frame.midX
                    let cy = card.frame.midY
                    let col = max(0, min(self.pinnedGridColumns - 1, Int(floor((cx + self.cardGap * 0.5) / (self.cardWidth + self.cardGap)))))
                    let row = max(0, Int(floor((cy - self.pinnedGridStartY + self.cardGap * 0.5) / (self.cardHeight + self.cardGap))))
                    let targetIdx = max(0, min(self.pinnedCardViews.count - 1, row * self.pinnedGridColumns + col))
                    if targetIdx != self.draggingTargetIndex {
                        self.draggingTargetIndex = targetIdx
                        let others = self.pinnedCardViews.filter { $0 !== card }
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.14
                            ctx.allowsImplicitAnimation = true
                            for (i, other) in others.enumerated() {
                                let slot = i >= targetIdx ? i + 1 : i
                                other.animator().frame = self.pinnedSlotFrame(index: slot)
                            }
                        }
                    }
                },
                onDragEnd: !entry.isPinned ? nil : { [weak self] card in
                    guard let self else { return }
                    card.setDraggingStyle(false)
                    let orig = self.draggingOriginalIndex
                    let target = self.draggingTargetIndex
                    self.draggingOriginalIndex = nil
                    self.draggingTargetIndex = nil
                    if let orig, let target, orig != target {
                        if let appIdx = self.pinnedApps.firstIndex(where: { $0.bundleID == card.bundleID }) {
                            let moved = self.pinnedApps.remove(at: appIdx)
                            self.pinnedApps.insert(moved, at: min(target, self.pinnedApps.count))
                        }
                        self.onPinAction?("switcher_pin_move", card.bundleID, "\(target)")
                        self.rebuildContent(keepingFrameOrigin: true)
                    } else if let orig {
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.14
                            ctx.allowsImplicitAnimation = true
                            card.animator().frame = self.pinnedSlotFrame(index: orig)
                        }
                    }
                }
            )
            if entry.isPinned {
                pinnedCardViews.append(card)
            }
            container.addSubview(card)
        }
        let rows = (entries.count + columns - 1) / columns
        return startY + CGFloat(rows) * cardHeight + CGFloat(max(0, rows - 1)) * cardGap
    }

    @MainActor
    private func scheduleSubPanelHide() {
        subPanelHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.hideSubPanelImmediately()
            }
        }
        subPanelHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    @MainActor
    private func hideSubPanelImmediately() {
        subPanelHideWork?.cancel()
        subPanelHideWork = nil
        hoveredBundleID = nil
        subPanelGen &+= 1
        frameLock.lock()
        visibleSubFrameCocoa = nil
        frameLock.unlock()
        subPanel?.orderOut(nil)
    }

    @MainActor
    private func showSubPanel(for entry: AppEntry, anchorCard: NSView) {
        guard let panel, let subPanel else { return }
        if hoveredBundleID == entry.bundleID && subPanel.isVisible {
            return
        }
        hoveredBundleID = entry.bundleID
        subPanelGen &+= 1
        let gen = subPanelGen

        let cardRectInWin = anchorCard.convert(anchorCard.bounds, to: nil)
        let cardScreenRect = panel.convertToScreen(cardRectInWin)
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let hasScreenPerm = CGPreflightScreenCaptureAccess()
        let maxThumbsPerRow = 3
        let thumbW: CGFloat = 176
        let thumbH: CGFloat = 126
        let pad: CGFloat = 12
        let gap: CGFloat = 10

        let winCount = entry.windows.count
        let popW: CGFloat
        let popH: CGFloat
        if hasScreenPerm {
            let cols = min(winCount, maxThumbsPerRow)
            let rows = (winCount + maxThumbsPerRow - 1) / maxThumbsPerRow
            popW = pad * 2 + CGFloat(cols) * thumbW + CGFloat(max(0, cols - 1)) * gap
            popH = pad * 2 + 20 + CGFloat(rows) * thumbH + CGFloat(max(0, rows - 1)) * gap
        } else {
            popW = 264
            let rowsH = CGFloat(min(winCount, 6)) * 32 + CGFloat(max(0, min(winCount, 6) - 1)) * 4
            popH = pad * 2 + 20 + rowsH + 34 // includes Screen Recording prompt footer
        }

        // Flush below the card (0pt gap so moving cursor down never touches another card),
        // or flush above if not enough room below.
        var popX = cardScreenRect.origin.x
        if popX + popW > visible.maxX - 8 {
            popX = visible.maxX - 8 - popW
        }
        if popX < visible.minX + 8 {
            popX = visible.minX + 8
        }
        var popY = cardScreenRect.origin.y - popH
        if popY < visible.minY + 8 {
            popY = cardScreenRect.maxY
        }

        let popFrame = NSRect(x: popX, y: popY, width: popW, height: popH)
        subPanel.setFrame(popFrame, display: false)
        frameLock.lock()
        visibleSubFrameCocoa = popFrame
        frameLock.unlock()

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: popW, height: popH))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1.0
        effect.layer?.borderColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.45).cgColor

        let hoverWrap = SubPanelContainerView(frame: effect.bounds) { [weak self] inside in
            if inside {
                self?.subPanelHideWork?.cancel()
                self?.subPanelHideWork = nil
            } else {
                self?.scheduleSubPanelHide()
            }
        }
        effect.addSubview(hoverWrap)

        let header = NSTextField(labelWithString: "\(entry.name)（\(winCount) 个窗口）")
        header.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        header.textColor = NSColor(white: 1.0, alpha: 0.85)
        header.frame = NSRect(x: pad, y: popH - pad - 16, width: popW - pad * 2, height: 16)
        hoverWrap.addSubview(header)

        if hasScreenPerm {
            var thumbViews: [(CGWindowID, NSImageView)] = []
            let startY = popH - pad - 20 - thumbH
            for (idx, win) in entry.windows.enumerated() {
                let row = idx / maxThumbsPerRow
                let col = idx % maxThumbsPerRow
                let x = pad + CGFloat(col) * (thumbW + gap)
                let y = startY - CGFloat(row) * (thumbH + gap)
                let card = WindowThumbCard(
                    frame: NSRect(x: x, y: y, width: thumbW, height: thumbH),
                    title: win.title,
                    minimized: win.minimized
                ) { [weak self] in
                    self?.activateWindow(entry: entry, window: win)
                }
                hoverWrap.addSubview(card)
                if let wid = win.cgWindowID {
                    thumbViews.append((wid, card.imageView))
                }
            }
            if !thumbViews.isEmpty {
                loadThumbnails(for: thumbViews, expectedGen: gen)
            }
        } else {
            var y = popH - pad - 20 - 30
            for win in entry.windows.prefix(6) {
                let rowBtn = WindowRowButton(
                    frame: NSRect(x: pad, y: y, width: popW - pad * 2, height: 30),
                    title: win.title,
                    minimized: win.minimized
                ) { [weak self] in
                    self?.activateWindow(entry: entry, window: win)
                }
                hoverWrap.addSubview(rowBtn)
                y -= 34
            }
            let permBtn = ActionLinkButton(
                frame: NSRect(x: pad, y: pad, width: popW - pad * 2, height: 24),
                title: "开启「屏幕录制」可显示窗口缩略图预览"
            ) { [weak self] in
                self?.hide()
                _ = CGRequestScreenCaptureAccess()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            hoverWrap.addSubview(permBtn)
        }

        subPanel.contentView = effect
        subPanel.orderFrontRegardless()
    }

    @MainActor
    private func loadThumbnails(for items: [(CGWindowID, NSImageView)], expectedGen: UInt64) {
        let wantedIDs = Set(items.map { $0.0 })
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else {
                return
            }
            let scWindows = content.windows.filter { wantedIDs.contains($0.windowID) }
            for scWin in scWindows {
                let wid = scWin.windowID
                let filter = SCContentFilter(desktopIndependentWindow: scWin)
                let cfg = SCStreamConfiguration()
                cfg.width = 336
                cfg.height = 192
                cfg.showsCursor = false
                guard let cgImg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else {
                    continue
                }
                let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                await MainActor.run { [weak self] in
                    guard let self, self.subPanelGen == expectedGen else { return }
                    if let target = items.first(where: { $0.0 == wid })?.1 {
                        target.image = nsImg
                    }
                }
            }
        }
    }

    @MainActor
    private func activateApp(_ entry: AppEntry) {
        hide()
        if entry.bundleID == Bundle.main.bundleIdentifier {
            if let win = Self.selfNormalWindows().first {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                onPinAction?("switcher_open_settings", entry.bundleID, "")
            }
            return
        }
        if let app = entry.runningApp {
            if app.isHidden {
                app.unhide()
            }
            if !entry.windows.isEmpty && entry.windows.allSatisfy({ $0.minimized }),
               let firstWin = entry.windows[0].axElement {
                AXUIElementSetAttributeValue(firstWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                AXUIElementPerformAction(firstWin, kAXRaiseAction as CFString)
            }
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            if entry.windows.isEmpty || !app.isActive {
                if let url = app.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg)
                }
            }
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        }
    }

    @MainActor
    private func activateWindow(entry: AppEntry, window: WindowEntry) {
        hide()
        if let nsWin = window.nsWindow {
            if nsWin.isMiniaturized {
                nsWin.deminiaturize(nil)
            }
            nsWin.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let axWin = window.axElement else { return }
        if let app = entry.runningApp {
            if app.isHidden {
                app.unhide()
            }
            app.activate(options: [.activateIgnoringOtherApps])
        }
        if window.minimized {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
        if let app = entry.runningApp, !app.isActive,
           let url = app.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            nonisolated(unsafe) let targetWin = axWin
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
                DispatchQueue.main.async {
                    AXUIElementSetAttributeValue(targetWin, kAXMainAttribute as CFString, kCFBooleanTrue)
                    AXUIElementPerformAction(targetWin, kAXRaiseAction as CFString)
                }
            }
        }
    }

    @MainActor
    private static func selfNormalWindows() -> [NSWindow] {
        NSApp.windows.filter { win in
            !(win is NSPanel)
                && win.level == .normal
                && (win.isVisible || win.isMiniaturized)
                && win.frame.width >= 160
                && win.frame.height >= 100
        }
    }

    @MainActor
    private static func selfWindowEntries() -> [WindowEntry] {
        selfNormalWindows().map { win in
            let title = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let wid: CGWindowID? = win.windowNumber > 0 ? CGWindowID(win.windowNumber) : nil
            return WindowEntry(
                title: title.isEmpty ? "Tack" : title,
                axElement: nil,
                nsWindow: win,
                minimized: win.isMiniaturized,
                frame: win.frame,
                cgWindowID: wid
            )
        }
    }

    @MainActor
    private func collectEntries() -> [AppEntry] {
        let selfID = Bundle.main.bundleIdentifier
        var runningByBundle: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bid = app.bundleIdentifier, !bid.isEmpty, bid != selfID else { continue }
            if runningByBundle[bid] == nil {
                runningByBundle[bid] = app
            }
        }

        let selfWins = Self.selfWindowEntries()
        if let selfID, !selfID.isEmpty, !selfWins.isEmpty {
            runningByBundle[selfID] = NSRunningApplication.current
        }

        let cgWindowsByPID = Self.collectCGWindowsByPID()
        var result: [AppEntry] = []
        var pinnedSet = Set<String>()

        for (idx, p) in pinnedApps.enumerated() {
            guard !p.bundleID.isEmpty, pinnedSet.insert(p.bundleID).inserted else { continue }
            let isSelf = (p.bundleID == selfID)
            let runApp = isSelf ? NSRunningApplication.current : runningByBundle[p.bundleID]
            let name = runApp?.localizedName ?? (p.name.isEmpty ? p.bundleID : p.name)
            let icon = Self.iconForApp(bundleID: p.bundleID, runningApp: runApp)
            let windows: [WindowEntry]
            if isSelf {
                windows = selfWins
            } else {
                windows = runApp.map { Self.axWindows(for: $0.processIdentifier, cgList: cgWindowsByPID[$0.processIdentifier] ?? []) } ?? []
            }
            result.append(AppEntry(
                bundleID: p.bundleID,
                name: name,
                icon: icon,
                isPinned: true,
                isRunning: isSelf || runApp != nil,
                runningApp: runApp,
                windows: windows,
                shortcutIndex: idx < 9 ? idx + 1 : nil
            ))
        }

        let others = runningByBundle
            .filter { !pinnedSet.contains($0.key) }
            .sorted { lhs, rhs in
                let ln = lhs.value.localizedName ?? lhs.key
                let rn = rhs.value.localizedName ?? rhs.key
                let cmp = ln.localizedCaseInsensitiveCompare(rn)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.key < rhs.key
            }

        let assignNumbersToOthers = result.isEmpty
        for (idx, (bid, runApp)) in others.enumerated() {
            let name = runApp.localizedName ?? bid
            let icon = Self.iconForApp(bundleID: bid, runningApp: runApp)
            let windows: [WindowEntry]
            if bid == selfID {
                windows = selfWins
            } else {
                windows = Self.axWindows(for: runApp.processIdentifier, cgList: cgWindowsByPID[runApp.processIdentifier] ?? [])
            }
            result.append(AppEntry(
                bundleID: bid,
                name: name,
                icon: icon,
                isPinned: false,
                isRunning: true,
                runningApp: runApp,
                windows: windows,
                shortcutIndex: (assignNumbersToOthers && idx < 9) ? idx + 1 : nil
            ))
        }

        return result
    }

    private struct CGWinInfo {
        let id: CGWindowID
        let frame: CGRect
        let name: String
    }

    private static func collectCGWindowsByPID() -> [pid_t: [CGWinInfo]] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var map: [pid_t: [CGWinInfo]] = [:]
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            guard let num = w[kCGWindowNumber as String] as? UInt32 else { continue }
            guard let bDict = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bDict as CFDictionary) else { continue }
            if rect.width < 160 || rect.height < 100 { continue }
            let name = (w[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            map[pid, default: []].append(CGWinInfo(id: CGWindowID(num), frame: rect, name: name))
        }
        return map
    }

    @MainActor
    private static func iconForApp(bundleID: String, runningApp: NSRunningApplication?) -> NSImage {
        if bundleID == Bundle.main.bundleIdentifier, let appIcon = NSApp.applicationIconImage {
            return appIcon
        }
        if let icon = runningApp?.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private static func axWindows(for pid: pid_t, cgList: [CGWinInfo]) -> [WindowEntry] {
        let appEl = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else {
            return []
        }

        var usedCGIDs = Set<CGWindowID>()
        var out: [WindowEntry] = []
        var untitledIdx = 0
        let primaryW = NSScreen.screens.first?.frame.width ?? 1440

        for win in list {
            var roleVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleVal) == .success,
               let role = roleVal as? String, role != (kAXWindowRole as String) {
                continue
            }

            var minVal: CFTypeRef?
            var minimized = false
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minVal) == .success,
               let b = minVal as? Bool {
                minimized = b
            }

            var pos = CGPoint.zero
            var sz = CGSize.zero
            var posVal: CFTypeRef?
            var sizeVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posVal) == .success,
               let pAX = posVal {
                AXValueGetValue(pAX as! AXValue, .cgPoint, &pos)
            }
            if AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeVal) == .success,
               let sAX = sizeVal {
                AXValueGetValue(sAX as! AXValue, .cgSize, &sz)
            }
            let frame = CGRect(origin: pos, size: sz)
            if !minimized && (sz.width < 160 || sz.height < 100) {
                continue
            }

            // Match closest CGWindowID for ScreenCaptureKit thumbnail
            var matchedCG: CGWinInfo?
            var bestScore = CGFloat.greatestFiniteMagnitude
            for cg in cgList where !usedCGIDs.contains(cg.id) {
                let score = abs(cg.frame.minX - frame.minX) + abs(cg.frame.minY - frame.minY)
                    + abs(cg.frame.width - frame.width) + abs(cg.frame.height - frame.height)
                if score < bestScore && score < 80 {
                    bestScore = score
                    matchedCG = cg
                }
            }
            if let matchedCG {
                usedCGIDs.insert(matchedCG.id)
            }

            var titleVal: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleVal)
            var title = (titleVal as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if title.isEmpty, let cgName = matchedCG?.name, !cgName.isEmpty {
                title = cgName
            }
            if title.isEmpty {
                var docVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXDocumentAttribute as CFString, &docVal) == .success,
                   let docStr = docVal as? String, !docStr.isEmpty {
                    title = URL(fileURLWithPath: docStr).lastPathComponent
                }
            }
            if title.isEmpty {
                var descVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXDescriptionAttribute as CFString, &descVal) == .success,
                   let descStr = descVal as? String {
                    title = descStr.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if title.isEmpty {
                title = extractTopChildText(win, winTopY: pos.y)
            }
            if title.isEmpty {
                untitledIdx += 1
                let midX = frame.midX
                let posLabel: String
                if midX < primaryW * 0.38 {
                    posLabel = "左侧"
                } else if midX > primaryW * 0.62 {
                    posLabel = "右侧"
                } else {
                    posLabel = "居中"
                }
                if sz.width > 0 && sz.height > 0 {
                    title = "窗口 \(untitledIdx) · \(posLabel) \(Int(sz.width))×\(Int(sz.height))"
                } else {
                    title = "窗口 \(untitledIdx)"
                }
            }

            out.append(WindowEntry(
                title: title,
                axElement: win,
                nsWindow: nil,
                minimized: minimized,
                frame: frame,
                cgWindowID: matchedCG?.id
            ))
        }
        return out
    }

    private static func extractTopChildText(_ root: AXUIElement, winTopY: CGFloat) -> String {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !queue.isEmpty && visited < 35 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            if depth > 0 {
                var roleVal: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleVal)
                let role = roleVal as? String ?? ""

                var isTopBar = true
                var posVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
                   let pAX = posVal {
                    var p = CGPoint.zero
                    AXValueGetValue(pAX as! AXValue, .cgPoint, &p)
                    if p.y - winTopY > 85 {
                        isTopBar = false
                    }
                }

                if isTopBar && (role == (kAXStaticTextRole as String) || role == (kAXRadioButtonRole as String)) {
                    for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                        var v: CFTypeRef?
                        if AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success,
                           let s = v as? String {
                            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                            if t.count >= 2 && t.count <= 40 {
                                return t
                            }
                        }
                    }
                }
            }
            if depth < 4 {
                var childrenVal: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenVal) == .success,
                   let children = childrenVal as? [AXUIElement] {
                    for c in children.prefix(15) {
                        queue.append((c, depth + 1))
                    }
                }
            }
        }
        return ""
    }

    @MainActor
    private func installMonitors() {
        removeMonitors()

        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            Task { @MainActor [weak self] in
                _ = self?.handleKeyEvent(ev)
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if self?.handleKeyEvent(ev) == true {
                return nil
            }
            return ev
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let loc = NSEvent.mouseLocation
                let inMain = NSPointInRect(loc, panel.frame)
                let inSub = (self.subPanel?.isVisible == true) && NSPointInRect(loc, self.subPanel!.frame)
                if !inMain && !inSub {
                    self.hide()
                }
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] ev in
            guard let self, let panel = self.panel, panel.isVisible else { return ev }
            let loc = NSEvent.mouseLocation
            let inMain = NSPointInRect(loc, panel.frame)
            let inSub = (self.subPanel?.isVisible == true) && NSPointInRect(loc, self.subPanel!.frame)
            if !inMain && !inSub {
                self.hide()
            }
            return ev
        }
    }

    @MainActor
    private func removeMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
    }

    @MainActor
    private func handleKeyEvent(_ ev: NSEvent) -> Bool {
        guard let panel, panel.isVisible else { return false }
        if ev.keyCode == 53 { // Esc
            hide()
            return true
        }
        if let chars = ev.charactersIgnoringModifiers, chars.count == 1,
           let num = Int(chars), num >= 1 && num <= 9 {
            if let entry = currentEntries.first(where: { $0.shortcutIndex == num }) {
                activateApp(entry)
                return true
            }
        }
        return false
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class SubPanelContainerView: NSView {
        private let onHoverChange: (Bool) -> Void
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, onHoverChange: @escaping (Bool) -> Void) {
            self.onHoverChange = onHoverChange
            super.init(frame: frame)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { onHoverChange(true) }
        override func mouseExited(with event: NSEvent) { onHoverChange(false) }
    }

    private final class SwitcherCardView: NSView {
        private let entry: AppEntry
        private let onHover: (SwitcherCardView) -> Void
        private let onHoverExit: () -> Void
        private let onActivate: () -> Void
        private let onPinAction: (String) -> Void
        private let onHideApp: () -> Void
        private let onQuitApp: () -> Void
        private let onDragBegin: ((SwitcherCardView) -> Void)?
        private let onDragMove: ((SwitcherCardView) -> Void)?
        private let onDragEnd: ((SwitcherCardView) -> Void)?

        var bundleID: String { entry.bundleID }

        private var trackingArea: NSTrackingArea?
        private weak var staticBadge: NSView?
        private weak var hoverControls: NSView?
        private var dragStartPointInSuper: NSPoint?
        private var dragStartOrigin: NSPoint = .zero
        private var isDragging = false

        init(
            frame: NSRect,
            entry: AppEntry,
            onHover: @escaping (SwitcherCardView) -> Void,
            onHoverExit: @escaping () -> Void,
            onActivate: @escaping () -> Void,
            onPinAction: @escaping (String) -> Void,
            onHideApp: @escaping () -> Void,
            onQuitApp: @escaping () -> Void,
            onDragBegin: ((SwitcherCardView) -> Void)? = nil,
            onDragMove: ((SwitcherCardView) -> Void)? = nil,
            onDragEnd: ((SwitcherCardView) -> Void)? = nil
        ) {
            self.entry = entry
            self.onHover = onHover
            self.onHoverExit = onHoverExit
            self.onActivate = onActivate
            self.onPinAction = onPinAction
            self.onHideApp = onHideApp
            self.onQuitApp = onQuitApp
            self.onDragBegin = onDragBegin
            self.onDragMove = onDragMove
            self.onDragEnd = onDragEnd
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.borderWidth = 1.0
            setHovered(false)

            let iconView = NSImageView(frame: NSRect(x: 10, y: (frame.height - 32) * 0.5, width: 32, height: 32))
            iconView.image = entry.icon
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.alphaValue = entry.isRunning ? 1.0 : 0.45
            addSubview(iconView)

            let titleX: CGFloat = 50
            let titleW = frame.width - titleX - 28
            let nameLabel = NSTextField(labelWithString: entry.name)
            nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            nameLabel.textColor = entry.isRunning ? .white : NSColor(white: 1.0, alpha: 0.55)
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.frame = NSRect(x: titleX, y: frame.height - 25, width: titleW, height: 17)
            addSubview(nameLabel)

            let subtitleText: String
            if !entry.isRunning {
                subtitleText = "未运行 · 点击启动"
            } else if let firstWin = entry.windows.first {
                subtitleText = firstWin.title
            } else if entry.bundleID == Bundle.main.bundleIdentifier {
                subtitleText = "点击打开设置"
            } else {
                subtitleText = "运行中"
            }
            let subLabel = NSTextField(labelWithString: subtitleText)
            subLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            subLabel.textColor = NSColor(white: 1.0, alpha: entry.isRunning ? 0.62 : 0.42)
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.frame = NSRect(x: titleX, y: 10, width: frame.width - titleX - 10, height: 14)
            addSubview(subLabel)

            if entry.windows.count >= 2 {
                let badge = NSTextField(labelWithString: "\(entry.windows.count)")
                badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
                badge.textColor = .white
                badge.alignment = .center
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 7
                badge.layer?.backgroundColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
                badge.frame = NSRect(x: frame.width - 26, y: frame.height - 22, width: 18, height: 14)
                addSubview(badge)
                staticBadge = badge
            } else if let num = entry.shortcutIndex {
                let badge = NSTextField(labelWithString: "\(num)")
                badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                badge.textColor = NSColor(white: 1.0, alpha: 0.55)
                badge.alignment = .right
                badge.frame = NSRect(x: frame.width - 24, y: frame.height - 22, width: 16, height: 14)
                addSubview(badge)
                staticBadge = badge
            }

            let canQuit = entry.isRunning
                && entry.bundleID != "com.apple.finder"
                && (entry.bundleID != Bundle.main.bundleIdentifier || !entry.windows.isEmpty)
            let quitColor = NSColor(srgbRed: 0.88, green: 0.26, blue: 0.24, alpha: 0.85)
            let gap: CGFloat = 3
            var buttons: [NSButton] = []

            if entry.isPinned {
                buttons.append(makeMiniButton(title: "‹", frame: NSRect(x: 0, y: 0, width: 16, height: 17), toolTip: "左移一位", action: #selector(doMoveLeft)))
                buttons.append(makeMiniButton(title: "›", frame: NSRect(x: 0, y: 0, width: 16, height: 17), toolTip: "右移一位", action: #selector(doMoveRight)))
                buttons.append(makeMiniButton(title: "解", symbolName: "pin.slash", frame: NSRect(x: 0, y: 0, width: 18, height: 17), toolTip: "取消固定", action: #selector(doTogglePin)))
            } else {
                buttons.append(makeMiniButton(title: "固", symbolName: "pin", frame: NSRect(x: 0, y: 0, width: 18, height: 17), toolTip: "固定到顶部", action: #selector(doTogglePin)))
            }
            if canQuit {
                buttons.append(makeMiniButton(title: "×", frame: NSRect(x: 0, y: 0, width: 18, height: 17), bgColor: quitColor, toolTip: "退出应用", action: #selector(doQuitApp)))
            }

            var curX: CGFloat = 0
            for (i, btn) in buttons.enumerated() {
                var f = btn.frame
                f.origin.x = curX
                btn.frame = f
                curX += f.width + (i + 1 < buttons.count ? gap : 0)
            }
            let totalW = curX
            let controls = NSView(frame: NSRect(x: frame.width - totalW - 6, y: frame.height - 23, width: totalW, height: 17))
            for btn in buttons {
                controls.addSubview(btn)
            }
            controls.isHidden = true
            addSubview(controls)
            hoverControls = controls
        }

        private func makeMiniButton(
            title: String,
            symbolName: String? = nil,
            frame: NSRect,
            bgColor: NSColor = NSColor(white: 0.12, alpha: 0.72),
            toolTip: String? = nil,
            action: Selector
        ) -> NSButton {
            let btn = NSButton(frame: frame)
            if let symbolName,
               let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
                btn.image = img.withSymbolConfiguration(cfg)
                btn.imagePosition = .imageOnly
                btn.title = ""
            } else {
                btn.title = title
            }
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            btn.contentTintColor = .white
            btn.toolTip = toolTip
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 5
            btn.layer?.backgroundColor = bgColor.cgColor
            btn.target = self
            btn.action = action
            return btn
        }

        required init?(coder: NSCoder) { nil }

        func setHovered(_ hovered: Bool) {
            hoverControls?.isHidden = !hovered
            staticBadge?.isHidden = hovered
            if hovered {
                layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.16).cgColor
                layer?.borderColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.75).cgColor
            } else {
                layer?.backgroundColor = NSColor(white: 1.0, alpha: entry.isRunning ? 0.07 : 0.03).cgColor
                layer?.borderColor = NSColor(white: 1.0, alpha: entry.isPinned ? 0.16 : 0.08).cgColor
            }
        }

        func setDraggingStyle(_ dragging: Bool) {
            if dragging {
                hoverControls?.isHidden = true
                layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.24).cgColor
                layer?.borderColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.95).cgColor
                layer?.borderWidth = 1.5
            } else {
                layer?.borderWidth = 1.0
                setHovered(false)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            onHover(self)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverExit()
        }

        override func mouseDown(with event: NSEvent) {
            guard event.buttonNumber == 0 else {
                super.mouseDown(with: event)
                return
            }
            let loc = convert(event.locationInWindow, from: nil)
            if let controls = hoverControls, !controls.isHidden, controls.frame.contains(loc) {
                super.mouseDown(with: event)
                return
            }
            dragStartPointInSuper = superview?.convert(event.locationInWindow, from: nil)
            dragStartOrigin = frame.origin
            isDragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard entry.isPinned, let start = dragStartPointInSuper, let sv = superview else { return }
            let cur = sv.convert(event.locationInWindow, from: nil)
            let dx = cur.x - start.x
            let dy = cur.y - start.y
            if !isDragging {
                guard hypot(dx, dy) >= 6 else { return }
                isDragging = true
                onDragBegin?(self)
            }
            frame.origin = NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy)
            onDragMove?(self)
        }

        override func mouseUp(with event: NSEvent) {
            if event.buttonNumber == 0 {
                if isDragging {
                    isDragging = false
                    dragStartPointInSuper = nil
                    onDragEnd?(self)
                    return
                }
                dragStartPointInSuper = nil
                let loc = convert(event.locationInWindow, from: nil)
                if let controls = hoverControls, !controls.isHidden, controls.frame.contains(loc) {
                    return
                }
                if bounds.contains(loc) {
                    onActivate()
                }
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            let menu = NSMenu()
            if entry.isPinned {
                let unpin = NSMenuItem(title: "取消固定", action: #selector(doTogglePin), keyEquivalent: "")
                unpin.target = self
                menu.addItem(unpin)

                let moveLeft = NSMenuItem(title: "左移一位", action: #selector(doMoveLeft), keyEquivalent: "")
                moveLeft.target = self
                menu.addItem(moveLeft)

                let moveRight = NSMenuItem(title: "右移一位", action: #selector(doMoveRight), keyEquivalent: "")
                moveRight.target = self
                menu.addItem(moveRight)
            } else {
                let pin = NSMenuItem(title: "固定到顶部", action: #selector(doTogglePin), keyEquivalent: "")
                pin.target = self
                menu.addItem(pin)
            }

            if entry.isRunning {
                menu.addItem(.separator())
                let hideItem = NSMenuItem(title: "隐藏应用", action: #selector(doHideApp), keyEquivalent: "")
                hideItem.target = self
                menu.addItem(hideItem)

                if entry.bundleID != "com.apple.finder" {
                    let quitItem = NSMenuItem(title: "退出应用", action: #selector(doQuitApp), keyEquivalent: "")
                    quitItem.target = self
                    menu.addItem(quitItem)
                }
            }

            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func doTogglePin() { onPinAction("switcher_pin_toggle") }
        @objc private func doMoveLeft() { onPinAction("switcher_pin_left") }
        @objc private func doMoveRight() { onPinAction("switcher_pin_right") }
        @objc private func doHideApp() { onHideApp() }
        @objc private func doQuitApp() { onQuitApp() }
    }

    private final class WindowThumbCard: NSView {
        let imageView: NSImageView
        private let onClick: () -> Void
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, title: String, minimized: Bool, onClick: @escaping () -> Void) {
            self.onClick = onClick
            self.imageView = NSImageView(frame: NSRect(x: 6, y: 26, width: frame.width - 12, height: frame.height - 32))
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
            layer?.borderWidth = 1.0
            layer?.borderColor = NSColor(white: 1.0, alpha: 0.14).cgColor

            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.wantsLayer = true
            imageView.layer?.cornerRadius = 5
            imageView.layer?.masksToBounds = true
            imageView.layer?.backgroundColor = NSColor(white: 0.0, alpha: 0.25).cgColor
            addSubview(imageView)

            let display = minimized ? "⎯ \(title)" : title
            let lbl = NSTextField(labelWithString: display)
            lbl.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            lbl.textColor = minimized ? NSColor(white: 1.0, alpha: 0.6) : .white
            lbl.lineBreakMode = .byTruncatingTail
            lbl.frame = NSRect(x: 8, y: 6, width: frame.width - 16, height: 16)
            addSubview(lbl)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            layer?.backgroundColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.26).cgColor
            layer?.borderColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
        }

        override func mouseExited(with event: NSEvent) {
            layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
            layer?.borderColor = NSColor(white: 1.0, alpha: 0.14).cgColor
        }

        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick()
            }
        }
    }

    private final class WindowRowButton: NSView {
        private let onClick: () -> Void
        private var trackingArea: NSTrackingArea?

        init(frame: NSRect, title: String, minimized: Bool, onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: frame)

            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
            layer?.borderWidth = 1.0
            layer?.borderColor = NSColor(white: 1.0, alpha: 0.12).cgColor

            let display = minimized ? "⎯ \(title)" : title
            let lbl = NSTextField(labelWithString: display)
            lbl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            lbl.textColor = minimized ? NSColor(white: 1.0, alpha: 0.65) : .white
            lbl.lineBreakMode = .byTruncatingTail
            lbl.frame = NSRect(x: 10, y: 6, width: frame.width - 20, height: 18)
            addSubview(lbl)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            layer?.backgroundColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.28).cgColor
            layer?.borderColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 0.85).cgColor
        }

        override func mouseExited(with event: NSEvent) {
            layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
            layer?.borderColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        }

        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick()
            }
        }
    }

    private final class ActionLinkButton: NSView {
        private let onClick: () -> Void

        init(frame: NSRect, title: String, onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 0.22).cgColor

            let lbl = NSTextField(labelWithString: title)
            lbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            lbl.textColor = NSColor(srgbRed: 0.99, green: 0.82, blue: 0.40, alpha: 1.0)
            lbl.alignment = .center
            lbl.frame = NSRect(x: 6, y: 4, width: frame.width - 12, height: 16)
            addSubview(lbl)
        }

        required init?(coder: NSCoder) { nil }

        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick()
            }
        }
    }
}
