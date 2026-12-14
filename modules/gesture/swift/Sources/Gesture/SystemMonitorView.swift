import AppKit
import QuartzCore

private func bytes(_ value: Double, unit: Double = 1024) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var number = value, index = 0
    while number >= unit && index < units.count - 1 {
        number /= unit
        index += 1
    }
    return String(format: number >= 100 || index == 0 ? "%.0f " : "%.1f ", number) + units[index]
}

private func gigabytes(_ value: Double) -> String {
    String(format: "%.1f", value / 1_073_741_824)
}

/// Colour carries state only: blue for data, orange for a warning, red when critical.
enum MonitorLevel: Int, Comparable {
    case normal, warning, critical

    static func < (a: MonitorLevel, b: MonitorLevel) -> Bool { a.rawValue < b.rawValue }

    var ink: NSColor {
        switch self {
        case .normal: .labelColor
        case .warning: .systemOrange
        case .critical: .systemRed
        }
    }

    /// The identity colour while normal; state colours override it.
    func accent(_ identity: NSColor) -> NSColor { self == .normal ? identity : ink }
}

/// Identity colours: CPU blue, memory purple, GPU teal. Orange, red and the
/// green status dot stay reserved for state.
/// Graphics (curves, bars) need 3:1 against the card and use the system hues;
/// labels need 4.5:1, so text is darker in light mode and lighter in dark mode.
private extension NSColor {
    static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        func rgb(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        }
    }

    static let cpuAccent = NSColor.systemBlue
    static let memoryAccent = NSColor.systemPurple
    // System teal is only 2.4:1 on a light card, so light mode uses a deeper teal.
    static let gpuAccent = adaptive(light: 0x13889A, dark: 0x40C8E0)
    static let cpuText = adaptive(light: 0x0062CC, dark: 0x4DA3FF)
    static let memoryText = adaptive(light: 0x8A3FC0, dark: 0xC97CF5)
    static let gpuText = adaptive(light: 0x0B6E7C, dark: 0x40C8E0)
}

@MainActor
private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

private extension NSView {
    func resolved(_ color: NSColor) -> CGColor {
        var result = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private func label(_ parent: NSView, _ frame: NSRect, _ size: CGFloat, weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor, right: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.frame = frame
    field.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.alignment = right ? .right : .left
    field.lineBreakMode = .byTruncatingTail
    parent.addSubview(field)
    return field
}

/// Bold reading followed by a secondary detail, on one truncating line.
private func pair(_ main: String, _ detail: String, color: NSColor = .labelColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let text = NSMutableAttributedString(string: main, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
        .foregroundColor: color, .paragraphStyle: paragraph,
    ])
    text.append(NSAttributedString(string: detail, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
    ]))
    return text
}

/// A themed card whose content is laid out top-down, with a tint for the critical state.
@MainActor
private final class Card {
    let view: CCThemedCardView
    let content = FlippedView()
    private let tint = CALayer()

    init(_ frame: NSRect) {
        view = CCThemedCardView(frame: frame)
        content.frame = view.bounds
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
        tint.cornerRadius = 12
        tint.opacity = 0
        tint.frame = view.bounds
        view.layer?.insertSublayer(tint, at: 0)
    }

    func resize(height: CGFloat) {
        view.frame.size.height = height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = view.bounds
        CATransaction.commit()
    }

    func setCritical(_ critical: Bool) {
        CATransaction.begin()
        // Enter quickly, leave slowly so a value hovering at the threshold does not flash.
        CATransaction.setAnimationDuration(reduceMotion ? 0 : (critical ? 0.3 : 0.6))
        tint.backgroundColor = view.resolved(.systemRed).copy(alpha: 0.12)
        tint.opacity = critical ? 1 : 0
        CATransaction.commit()
    }
}

/// A right-aligned curve of the last minute. New points slide in from the right.
private final class TrendView: NSView {
    var fill = true
    var maximum: Double? = 100
    var tint: NSColor = .systemBlue {
        didSet { if tint != oldValue { applyColors(animated: true) } }
    }
    private let content = CALayer()
    private let line = CAShapeLayer()
    private let area = CAShapeLayer()
    private let secondary = CAShapeLayer()
    private let guide = CAShapeLayer()
    private var values: [Double] = []
    private var second: [Double] = []
    private let capacity = MonitorHistory.capacity

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        guide.lineDashPattern = [2, 3]
        guide.lineWidth = 1
        guide.fillColor = nil
        for shape in [line, secondary] {
            shape.fillColor = nil
            shape.lineWidth = 1.4
            shape.lineJoin = .round
            shape.lineCap = .round
        }
        secondary.opacity = 0.4
        layer?.addSublayer(guide)
        layer?.addSublayer(content)
        content.addSublayer(area)
        content.addSublayer(secondary)
        content.addSublayer(line)
        applyColors(animated: false)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        redraw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(animated: false)
    }

    func set(_ main: [Double], _ other: [Double] = []) {
        values = Array(main.suffix(capacity))
        second = Array(other.suffix(capacity))
        content.removeAllAnimations()
        redraw()
    }

    func push(_ value: Double?, _ other: Double? = nil, animated: Bool) {
        guard let value else { return }
        values = Array((values + [value]).suffix(capacity))
        if let other { second = Array((second + [other]).suffix(capacity)) }
        redraw()
        guard animated, !reduceMotion, values.count > 1, window != nil else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = step
        slide.toValue = 0
        slide.duration = 1
        slide.timingFunction = CAMediaTimingFunction(name: .linear)
        content.add(slide, forKey: "slide")
    }

    private var step: CGFloat { bounds.width / CGFloat(capacity - 1) }

    private func path(_ list: [Double], top: Double, closed: Bool) -> CGPath {
        let path = CGMutablePath()
        let height = bounds.height
        for (i, v) in list.enumerated() {
            let point = CGPoint(x: bounds.width - CGFloat(list.count - 1 - i) * step,
                                y: 1 + (height - 2) * CGFloat(min(1, max(0, v / top))))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        if closed {
            path.addLine(to: CGPoint(x: bounds.width, y: 0))
            path.addLine(to: CGPoint(x: bounds.width - CGFloat(list.count - 1) * step, y: 0))
            path.closeSubpath()
        }
        return path
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in [content, line, area, secondary, guide] { item.frame = bounds }
        let top = maximum ?? max(1, (values + second).max() ?? 1) * 1.15
        line.path = values.count > 1 ? path(values, top: top, closed: false) : nil
        area.path = fill && values.count > 1 ? path(values, top: top, closed: true) : nil
        secondary.path = second.count > 1 ? path(second, top: top, closed: false) : nil
        let midline = CGMutablePath()
        if fill {
            midline.move(to: CGPoint(x: 0, y: bounds.midY))
            midline.addLine(to: CGPoint(x: bounds.width, y: bounds.midY))
        }
        guide.path = midline
        CATransaction.commit()
    }

    private func applyColors(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated && !reduceMotion ? 0.3 : 0)
        CATransaction.setDisableActions(!animated || reduceMotion)
        let color = resolved(tint)
        line.strokeColor = color
        secondary.strokeColor = color
        area.fillColor = color.copy(alpha: 0.16)
        guide.strokeColor = resolved(.separatorColor)
        CATransaction.commit()
    }
}

/// One bar per core: performance cores solid, efficiency cores lighter after a small gap.
private final class CoreBarsView: NSView {
    var tint: NSColor = .systemBlue
    private var bars: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    func update(_ cores: [Double], efficiency: Int?) {
        let e = min(max(0, efficiency ?? 0), cores.count)
        let ordered = Array(cores[e...]) + Array(cores[..<e])
        let performance = cores.count - e
        if bars.count != ordered.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = ordered.map { _ in
                let bar = CALayer()
                bar.cornerRadius = 1.5
                layer?.addSublayer(bar)
                return bar
            }
        }
        guard !ordered.isEmpty else { return }
        let count = CGFloat(ordered.count)
        let gap: CGFloat = 2
        let split: CGFloat = e > 0 && performance > 0 ? 3 : 0
        let width = max(2, min(5, (bounds.width - gap * (count - 1) - split) / count))
        var x = bounds.width - (width * count + gap * (count - 1) + split)
        let color = resolved(tint)
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (i, (bar, value)) in zip(bars, ordered).enumerated() {
            if i == performance && i > 0 { x += split }
            bar.backgroundColor = color
            bar.opacity = i < performance ? 1 : 0.5
            let height = max(1.5, bounds.height * CGFloat(min(100, max(0, value))) / 100)
            bar.frame = CGRect(x: x, y: 0, width: width, height: height)
            x += width + gap
        }
        CATransaction.commit()
    }
}

/// A rounded bar split into coloured parts (memory breakdown, disk usage).
private final class SegmentBar: NSView {
    private let track = CALayer()
    private var parts: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        layer?.masksToBounds = true
        layer?.addSublayer(track)
    }

    required init?(coder: NSCoder) { nil }

    func set(_ fractions: [Double], _ colors: [NSColor]) {
        while parts.count < fractions.count {
            let part = CALayer()
            layer?.addSublayer(part)
            parts.append(part)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        track.frame = bounds
        track.backgroundColor = resolved(.quaternaryLabelColor)
        var x: CGFloat = 0
        for (i, part) in parts.enumerated() {
            let fraction = i < fractions.count ? min(1, max(0, fractions[i])) : 0
            let width = min(bounds.width - x, bounds.width * CGFloat(fraction))
            part.frame = CGRect(x: x, y: 0, width: max(0, width), height: bounds.height)
            part.backgroundColor = resolved(i < colors.count ? colors[i] : .clear)
            x += max(0, width)
        }
        CATransaction.commit()
    }
}

/// The status dot pulses once when a problem appears. It never loops.
private final class StatusDot: NSView {
    private let dot = CALayer()
    private let ring = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for item in [ring, dot] {
            item.frame = bounds
            item.cornerRadius = frame.width / 2
            layer?.addSublayer(item)
        }
        ring.opacity = 0
    }

    required init?(coder: NSCoder) { nil }

    func set(_ level: MonitorLevel, pulse: Bool) {
        let color = resolved(level == .normal ? .systemGreen : level.ink)
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : 0.3)
        dot.backgroundColor = color
        ring.backgroundColor = color
        CATransaction.commit()
        guard pulse, !reduceMotion, window != nil else { return }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 2.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.6
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(group, forKey: "pulse")
    }
}

/// One process line. Hovering an app shows Quit; a second click confirms, ⌥ forces.
private final class ProcessRow: NSView {
    override var isFlipped: Bool { true }
    var onQuit: ((Bool) -> Void)?
    private let icon = NSImageView(frame: NSRect(x: 6, y: 8, width: 16, height: 16))
    private let highlight = NSView()
    private let barTrack = NSView()
    private let bar = NSView()
    private var name: NSTextField!
    private var value: NSTextField!
    private var quit: NSButton!
    private var canQuit = false
    private var hovering = false
    private var confirming = false
    private var tracking: NSTrackingArea?

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 32))
        for item in [highlight, barTrack, bar] { item.wantsLayer = true }
        highlight.frame = bounds
        highlight.layer?.cornerRadius = 6
        highlight.alphaValue = 0
        addSubview(highlight)
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)
        name = label(self, NSRect(x: 30, y: 5, width: width - 30 - 76, height: 17), 12.5)
        barTrack.frame = NSRect(x: 30, y: 23, width: width - 30 - 76, height: 2)
        bar.frame = NSRect(x: 30, y: 23, width: 0, height: 2)
        bar.layer?.cornerRadius = 1
        addSubview(bar)
        value = label(self, NSRect(x: width - 6 - 64, y: 8, width: 64, height: 16), 12.5, right: true)
        quit = NSButton(title: "退出", target: self, action: #selector(quitTapped))
        quit.controlSize = .small
        quit.bezelStyle = .rounded
        quit.font = .systemFont(ofSize: 11)
        quit.frame = NSRect(x: width - 6 - 64, y: 5, width: 64, height: 22)
        quit.isHidden = true
        quit.toolTip = "按住 ⌥ 点击为强制退出"
        addSubview(quit)
    }

    required init?(coder: NSCoder) { nil }

    func configure(name text: String, image: NSImage, reading: String, fraction: Double,
                   accent: NSColor, hot: Bool, canQuit quitable: Bool) {
        canQuit = quitable
        icon.image = image
        name.stringValue = text
        name.toolTip = text
        name.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: hot ? .semibold : .regular)
        value.stringValue = reading
        value.textColor = hot ? .systemRed : .labelColor
        value.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: hot ? .semibold : .regular)
        bar.layer?.backgroundColor = resolved(hot ? .systemRed : accent)
        highlight.layer?.backgroundColor = resolved(.systemRed).copy(alpha: 0.12)
        var frame = bar.frame
        frame.size.width = max(2, barTrack.frame.width * CGFloat(min(1, max(0, fraction))))
        bar.animator().frame = frame
        highlight.animator().alphaValue = hot ? 1 : 0
        refreshQuit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        refreshQuit()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        confirming = false
        refreshQuit()
    }

    private func refreshQuit() {
        let show = hovering && canQuit
        quit.isHidden = !show
        value.isHidden = show
        quit.title = confirming ? "确认" : "退出"
    }

    @objc private func quitTapped() {
        guard confirming else {
            confirming = true
            refreshQuit()
            return
        }
        confirming = false
        onQuit?(NSEvent.modifierFlags.contains(.option))
        refreshQuit()
    }
}

@MainActor
final class SystemMonitorView: NSView {
    override var isFlipped: Bool { true }

    private struct ProcessMeta {
        let name: String
        let image: NSImage
        let application: NSRunningApplication?
    }

    private var height: NSLayoutConstraint!
    private var header: NSTextField!
    private var status: NSTextField!
    private let dot = StatusDot(frame: NSRect(x: 3, y: 5, width: 8, height: 8))

    private let cpuCard = Card(NSRect(x: 0, y: 26, width: 144, height: 140))
    private var cpuTitle, cpuTemp, cpuValue, cpuFoot: NSTextField!
    private let cores = CoreBarsView(frame: NSRect(x: 68, y: 35, width: 64, height: 22))
    private let trend = TrendView(frame: NSRect(x: 12, y: 62, width: 120, height: 40))

    private let memCard = Card(NSRect(x: 152, y: 26, width: 144, height: 140))
    private var memTitle, memValue, memChip, memTotal, memLegend, memCompressed: NSTextField!
    private let memBar = SegmentBar(frame: NSRect(x: 12, y: 62, width: 120, height: 6))

    private let listCard = Card(NSRect(x: 0, y: 174, width: 296, height: 128))
    private var gpuText, netText, diskText, batteryText, batteryNote: NSTextField!
    private var batteryKey: NSTextField!
    private var batteryDivider: NSView!
    private let gpuSpark = TrendView(frame: NSRect(x: 232, y: 11, width: 52, height: 16))
    private let netSpark = TrendView(frame: NSRect(x: 232, y: 41, width: 52, height: 16))
    private let diskBar = SegmentBar(frame: NSRect(x: 232, y: 77, width: 52, height: 4))

    private let processCard = Card(NSRect(x: 0, y: 310, width: 296, height: 204))
    private let sort = NSSegmentedControl(labels: ["CPU", "内存"], trackingMode: .selectOne, target: nil, action: nil)
    private var rows: [ProcessIdentity: ProcessRow] = [:]
    private var fading: Set<ProcessIdentity> = []
    private var metas: [ProcessIdentity: ProcessMeta] = [:]

    private var batteryShown = true
    private var sample: SystemSample?
    private var cpuHighSince: ContinuousClock.Instant?
    private var cpuLevel: MonitorLevel = .normal
    private var level: MonitorLevel = .normal

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 296).isActive = true
        height = heightAnchor.constraint(equalToConstant: 514)
        height.isActive = true

        // The header stays the first text field: it names the chip and uptime.
        header = label(self, NSRect(x: 150, y: 2, width: 146, height: 14), 11, color: .secondaryLabelColor, right: true)
        status = label(self, NSRect(x: 16, y: 0, width: 150, height: 17), 13, weight: .semibold)
        addSubview(dot)

        for card in [cpuCard, memCard, listCard, processCard] { addSubview(card.view) }
        buildCPU()
        buildMemory()
        buildList()
        buildProcesses()
        arrange()
        clearReadings()
    }

    required init?(coder: NSCoder) { nil }

    private func buildCPU() {
        let c = cpuCard.content
        cpuTitle = label(c, NSRect(x: 12, y: 10, width: 60, height: 14), 11, weight: .semibold, color: .cpuText)
        cpuTitle.stringValue = "CPU"
        cpuTemp = label(c, NSRect(x: 72, y: 10, width: 60, height: 14), 11, color: .secondaryLabelColor, right: true)
        cpuValue = label(c, NSRect(x: 12, y: 29, width: 60, height: 28), 24, weight: .bold)
        c.addSubview(cores)
        c.addSubview(trend)
        trend.setAccessibilityLabel("CPU 最近一分钟")
        cpuFoot = label(c, NSRect(x: 12, y: 107, width: 120, height: 15), 11, color: .secondaryLabelColor)
    }

    private func buildMemory() {
        let c = memCard.content
        memTitle = label(c, NSRect(x: 12, y: 10, width: 60, height: 14), 11, weight: .semibold, color: .memoryText)
        memTitle.stringValue = "内存"
        memChip = label(c, NSRect(x: 96, y: 9, width: 36, height: 16), 10.5, weight: .semibold)
        memChip.alignment = .center
        memChip.wantsLayer = true
        memChip.layer?.cornerRadius = 8
        memValue = label(c, NSRect(x: 12, y: 29, width: 120, height: 28), 24, weight: .bold)
        c.addSubview(memBar)
        memTotal = label(c, NSRect(x: 12, y: 73, width: 120, height: 15), 11)
        memLegend = label(c, NSRect(x: 12, y: 92, width: 120, height: 14), 10.5, color: .secondaryLabelColor)
        memCompressed = label(c, NSRect(x: 12, y: 107, width: 120, height: 14), 10.5, color: .secondaryLabelColor)
    }

    private func buildList() {
        let c = listCard.content
        func row(_ index: Int, _ key: String) -> (NSTextField, NSTextField) {
            let top = 4 + CGFloat(index) * 30
            if index > 0 {
                let divider = NSView(frame: NSRect(x: 12, y: top, width: 272, height: 1))
                divider.wantsLayer = true
                divider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
                c.addSubview(divider)
                if index == 3 { batteryDivider = divider }
            }
            let name = label(c, NSRect(x: 12, y: top + 8, width: 34, height: 14), 11, weight: .semibold, color: .secondaryLabelColor)
            name.stringValue = key
            let text = label(c, NSRect(x: 54, y: top + 6, width: 170, height: 17), 12.5)
            return (name, text)
        }
        let gpu = row(0, "GPU")
        gpu.0.textColor = .gpuText
        gpuText = gpu.1
        netText = row(1, "网络").1
        diskText = row(2, "磁盘").1
        let battery = row(3, "电池")
        batteryKey = battery.0
        batteryText = battery.1
        batteryNote = label(c, NSRect(x: 222, y: 4 + 90 + 8, width: 62, height: 14), 11, color: .secondaryLabelColor, right: true)
        gpuSpark.fill = false
        gpuSpark.tint = .gpuAccent
        netSpark.fill = false
        netSpark.tint = .systemGray
        netSpark.maximum = nil
        for item in [gpuSpark, netSpark, diskBar] as [NSView] { c.addSubview(item) }
    }

    private func buildProcesses() {
        let c = processCard.content
        let title = label(c, NSRect(x: 12, y: 11, width: 90, height: 14), 11, weight: .semibold, color: .secondaryLabelColor)
        title.stringValue = "占用最高"
        sort.controlSize = .small
        sort.font = .systemFont(ofSize: 11)
        sort.selectedSegment = 0
        sort.target = self
        sort.action = #selector(changeSort)
        sort.frame = NSRect(x: 158, y: 6, width: 92, height: 20)
        sort.setAccessibilityLabel("进程排序")
        c.addSubview(sort)
        let activity = NSButton(image: NSImage(systemSymbolName: "arrow.up.forward.app",
                                               accessibilityDescription: "打开活动监视器") ?? NSImage(),
                                target: self, action: #selector(openActivityMonitor))
        activity.isBordered = false
        activity.contentTintColor = .secondaryLabelColor
        activity.toolTip = "打开活动监视器"
        activity.frame = NSRect(x: 258, y: 6, width: 26, height: 20)
        c.addSubview(activity)
    }

    private func arrange() {
        let listHeight = CGFloat(batteryShown ? 4 : 3) * 30 + 8
        for item: NSView in [batteryKey!, batteryText!, batteryNote!] { item.isHidden = !batteryShown }
        batteryDivider.isHidden = !batteryShown
        listCard.resize(height: listHeight)
        processCard.view.frame.origin.y = 174 + listHeight + 8
        height.constant = processCard.view.frame.maxY
    }

    @discardableResult
    func updateBattery(_ s: ControlCenterState) -> Bool {
        let changed = batteryShown != s.batteryPresent
        if changed {
            batteryShown = s.batteryPresent
            arrange()
        }
        guard s.batteryPresent else { return changed }
        var detail = s.batteryIsCharging ? " 充电中" : (s.batteryExternalConnected ? " 已接电" : " 使用电池")
        if s.batteryIsCharging || s.batteryExternalConnected {
            if s.batterySystemWatts > 0 { detail += String(format: " · 系统 %.1f W", s.batterySystemWatts) }
        } else if abs(s.batteryWatts) > 0.05 {
            detail += String(format: " · %.1f W", abs(s.batteryWatts))
        }
        batteryText.attributedStringValue = pair("\(s.batteryPercent)%", detail)
        batteryNote.stringValue = s.batteryHealthPercent > 0 ? "健康 \(s.batteryHealthPercent)%"
            : (s.batteryTemperatureC > 0 ? String(format: "%.0f°C", s.batteryTemperatureC) : "")
        var tip = ["\(s.batteryCycleCount) 次循环"]
        if s.batteryTemperatureC > 0 { tip.append(String(format: "%.1f°C", s.batteryTemperatureC)) }
        batteryText.toolTip = tip.joined(separator: " · ")
        return changed
    }

    func clearReadings() {
        header.stringValue = ""
        status.stringValue = "正在读取…"
        layoutStatus()
        dot.set(.normal, pulse: false)
        for field in [cpuValue, memValue] { field?.stringValue = "—" }
        for field in [cpuTemp, cpuFoot, memTotal, memLegend, memCompressed, memChip] { field?.stringValue = "" }
        memChip.layer?.backgroundColor = nil
        for field in [gpuText, netText, diskText] { field?.attributedStringValue = pair("—", "") }
        rows.values.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        fading.removeAll()
        metas.removeAll()
        sample = nil
        cpuHighSince = nil
        level = .normal
    }

    func resetCharts() {
        trend.set([])
        gpuSpark.set([])
        netSpark.set([])
    }

    func restoreHistory(_ history: MonitorHistory) {
        trend.set(history.cpu)
        gpuSpark.set(history.gpu)
        netSpark.set(history.down, history.up)
    }

    func render(_ s: SystemSample, cached: Bool = false) {
        sample = s
        let model = s.chip.replacingOccurrences(of: "Apple ", with: "")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let hours = s.uptime / 3600
        header.stringValue = cached ? "上次记录 · 正在刷新" : "\(model) · 已运行 \(hours / 24) 天 \(hours % 24) 小时"
        header.toolTip = "\(s.chip) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        var issues: [(MonitorLevel, String)] = []

        // CPU: warn after ten seconds at 85%, critical at 95%; recover below 80%.
        let n = s.cores.count
        let cpu = n == 0 ? nil : s.cores.reduce(0, +) / Double(n)
        let now = ContinuousClock.now
        if !cached {
            if let cpu, cpu >= 85 {
                if cpuHighSince == nil { cpuHighSince = now }
            } else if (cpu ?? 0) < 80 {
                cpuHighSince = nil
            }
        }
        cpuLevel = .normal
        if let since = cpuHighSince, since.duration(to: now) >= .seconds(10) {
            let elapsed = Int(since.duration(to: now).components.seconds)
            let time = elapsed >= 60 ? "\(elapsed / 60) 分 \(elapsed % 60) 秒" : "\(elapsed) 秒"
            cpuLevel = (cpu ?? 0) >= 95 ? .critical : .warning
            issues.append((cpuLevel, (cpuLevel == .critical ? "CPU 满载 " : "CPU 负载偏高 ") + time))
        }
        if let t = s.sensors?.cpuc, t >= 95 {
            cpuLevel = .critical
            issues.append((.critical, String(format: "CPU 温度 %.0f°C", t)))
        }
        cpuValue.stringValue = cpu.map { String(format: "%.0f%%", $0) } ?? "—"
        cpuValue.textColor = cpuLevel.ink
        cpuTitle.textColor = cpuLevel.accent(.cpuText)
        cpuTemp.stringValue = s.sensors.map { $0.cpuc > 0 ? String(format: "%.0f°C", $0.cpuc) : "" } ?? ""
        cpuTemp.textColor = cpuLevel == .normal ? .secondaryLabelColor : cpuLevel.ink
        cores.tint = cpuLevel.accent(.cpuAccent)
        cores.update(s.cores, efficiency: s.efficiencyCores)
        trend.tint = cpuLevel.accent(.cpuAccent)
        if !cached { trend.push(cpu, animated: true) }
        cpuCard.setCritical(cpuLevel == .critical)

        // Fans live on the CPU card. Fanless Macs show the core layout instead.
        if let sensors = s.sensors, let rpm = sensors.fanRPM.max() {
            let speed = zip(sensors.fanRPM, sensors.fanMax).compactMap { v, limit in
                limit > 0 ? min(100, Double(v) * 100 / Double(limit)) : nil
            }.max()
            cpuFoot.stringValue = "风扇 \(rpm.formatted()) RPM" + (speed.map { String(format: " · %.0f%%", $0) } ?? "")
            cpuFoot.toolTip = sensors.fanRPM.count > 1 ? sensors.fanRPM.map(String.init).joined(separator: " / ") + " RPM" : nil
            let fast = (speed ?? 0) >= 80
            cpuFoot.textColor = fast ? .systemOrange : .secondaryLabelColor
            if fast { issues.append((.warning, "风扇高速运转")) }
        } else {
            cpuFoot.stringValue = s.coreLayout ?? (n == 0 ? "" : "\(n) 核")
            cpuFoot.toolTip = nil
            cpuFoot.textColor = .secondaryLabelColor
        }

        // Memory: judged by pressure, not by percentage.
        let pressure: MonitorLevel = s.pressure == "紧张" ? .critical : (s.pressure == "偏高" ? .warning : .normal)
        if pressure != .normal { issues.append((pressure, "内存压力" + s.pressure)) }
        let used = s.memory.map { 100 * $0 / s.total }
        memValue.stringValue = used.map { String(format: "%.0f%%", $0) } ?? "—"
        memValue.textColor = pressure.ink
        memTitle.textColor = pressure.accent(.memoryText)
        memChip.stringValue = s.pressure
        memChip.textColor = pressure == .normal ? .secondaryLabelColor : pressure.ink
        memChip.layer?.backgroundColor = s.pressure.isEmpty ? nil
            : resolved(pressure == .normal ? .quaternaryLabelColor : pressure.ink).copy(alpha: pressure == .normal ? 1 : 0.15)
        let chipWidth = ceil(memChip.attributedStringValue.size().width) + 12
        memChip.frame = NSRect(x: 132 - chipWidth, y: 9, width: chipWidth, height: 16)
        if let memory = s.memory {
            memTotal.stringValue = bytes(memory) + " / " + bytes(s.total)
        }
        if let parts = s.memoryParts, s.total > 0 {
            memBar.set([parts.app / s.total, parts.wired / s.total, parts.compressed / s.total],
                       [.memoryAccent, NSColor.memoryAccent.blended(withFraction: 0.35, of: .black) ?? .memoryAccent,
                        NSColor.memoryAccent.withAlphaComponent(0.35)])
            memLegend.stringValue = "App \(gigabytes(parts.app)) · 联动 \(gigabytes(parts.wired))"
            memCompressed.stringValue = "压缩 \(gigabytes(parts.compressed)) GB"
        } else {
            memBar.set(used.map { [$0 / 100] } ?? [], [.memoryAccent])
        }
        memCard.setCritical(pressure == .critical)

        // Secondary readings.
        gpuText.attributedStringValue = pair(s.gpu.map { "\($0)%" } ?? "—",
                                            s.gpuCores.map { " · \($0) 核" } ?? (s.gpu == nil ? " · 暂无数据" : ""))
        if !cached { gpuSpark.push(s.gpu.map(Double.init), animated: false) }
        if let rates = s.rates {
            netText.attributedStringValue = pair("↓ " + bytes(rates.down) + "/s", "  ↑ " + bytes(rates.up) + "/s")
            if !cached { netSpark.push(rates.down, rates.up, animated: false) }
        } else {
            netText.attributedStringValue = pair("—", " " + s.network)
        }
        netText.toolTip = s.network
        if let d = s.disk, d.total > 0 {
            let free = d.free / d.total
            let diskLevel: MonitorLevel = free < 0.05 ? .critical : (free < 0.10 ? .warning : .normal)
            if diskLevel != .normal { issues.append((diskLevel, diskLevel == .critical ? "磁盘空间不足" : "磁盘空间偏紧")) }
            diskText.attributedStringValue = pair(bytes(d.free, unit: 1000), " 可用 · 共 " + bytes(d.total, unit: 1000),
                                                 color: diskLevel.ink)
            diskBar.set([1 - free], [diskLevel.accent(.systemGray)])
        } else {
            diskText.attributedStringValue = pair("—", " 暂无数据")
            diskBar.set([], [])
        }

        // One sentence on top: the most severe issue, and how many more.
        issues.sort { $0.0 > $1.0 }
        let next = issues.first?.0 ?? .normal
        status.stringValue = issues.first.map { $0.1 + (issues.count > 1 ? " · 另有 \(issues.count - 1) 项" : "") } ?? "运行平稳"
        layoutStatus()
        dot.set(next, pulse: !cached && next > level)
        level = next

        renderProcesses(animated: !cached)
    }

    private func layoutStatus() {
        status.sizeToFit()
        let width = min(ceil(status.frame.width), 186)
        status.frame = NSRect(x: 16, y: 0, width: width, height: 17)
        let left = status.frame.maxX + 8
        header.frame = NSRect(x: left, y: 2, width: max(0, 296 - left), height: 14)
    }

    private func meta(_ p: ProcessUsage) -> ProcessMeta {
        if let cached = metas[p.identity] { return cached }
        let candidate = NSRunningApplication(processIdentifier: p.identity.pid)
        let app = p.identity.isCurrent() ? candidate : nil
        let name = app?.localizedName ?? p.name
        let image = app?.icon ?? Self.letterIcon(name)
        let canQuit = app?.activationPolicy == .regular && p.identity.pid != getpid()
        let result = ProcessMeta(name: name, image: image, application: canQuit ? app : nil)
        metas[p.identity] = result
        return result
    }

    private static func letterIcon(_ name: String) -> NSImage {
        let letter = String(name.prefix(1)).uppercased()
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.systemGray.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .bold),
                                                        .foregroundColor: NSColor.white]
            let size = letter.size(withAttributes: attrs)
            letter.draw(at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2),
                        withAttributes: attrs)
            return true
        }
    }

    private func renderProcesses(animated: Bool) {
        guard let s = sample else { return }
        let byMemory = sort.selectedSegment == 1
        let list = byMemory ? s.memoryProcesses : s.processes
        let top = max(0.001, list.first.map { byMemory ? $0.memory : $0.cpu } ?? 1)
        let hot = !byMemory && cpuLevel == .critical ? list.first?.identity : nil
        // Rows that finished fading out last time leave now.
        for identity in fading where !list.contains(where: { $0.identity == identity }) {
            rows.removeValue(forKey: identity)?.removeFromSuperview()
        }
        fading.removeAll()
        let live = Set(list.map(\.identity))
        metas = metas.filter { live.contains($0.key) || rows[$0.key] != nil }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && !reduceMotion ? 0.25 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for (rank, p) in list.enumerated() {
                let frame = NSRect(x: 6, y: 32 + CGFloat(rank) * 32, width: 284, height: 32)
                let row: ProcessRow
                if let existing = self.rows[p.identity] {
                    row = existing
                    row.animator().frame = frame
                } else {
                    row = ProcessRow(width: 284)
                    row.frame = frame
                    row.alphaValue = 0
                    self.processCard.content.addSubview(row)
                    self.rows[p.identity] = row
                }
                row.animator().alphaValue = 1
                let info = self.meta(p)
                let reading = byMemory ? bytes(p.memory)
                    : (p.cpu >= 100 ? String(format: "%.0f%%", p.cpu) : String(format: "%.1f%%", p.cpu))
                row.onQuit = { [identity = p.identity, app = info.application] force in
                    // Keep the displayed application instance and reject stale samples at confirmation.
                    guard let app, !app.isTerminated, app.activationPolicy == .regular,
                          identity.isCurrent() else { return }
                    _ = force ? app.forceTerminate() : app.terminate()
                }
                row.configure(name: info.name, image: info.image, reading: reading,
                              fraction: (byMemory ? p.memory : p.cpu) / top,
                              accent: byMemory ? .memoryAccent : .cpuAccent, hot: p.identity == hot, canQuit: info.application != nil)
            }
            for (identity, row) in self.rows where !live.contains(identity) {
                row.animator().alphaValue = 0
                self.fading.insert(identity)
            }
        }
    }

    @objc private func changeSort() {
        renderProcesses(animated: true)
    }

    @objc private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
}
