import AppKit

extension MenuBarOptions {
    var sources: Set<String> {
        Set(items).subtracting(["icon", "battery", "percent"])
    }
}

@MainActor
final class MenuBarMetrics {
    private var task: Task<Void, Never>?
    private var last: [Column] = []
    private var generation = 0
    private var options: MenuBarOptions?
    private var latest: SystemSample?
    private var send: (@Sendable (Data, [MenuBarColumn]) -> Void)?

    struct Column: Equatable {
        let top, bottom: String
        let width: CGFloat
        var image: Data? = nil
        var large = false
        var stacked = false

        var layout: MenuBarColumn { MenuBarColumn(width: Int(width), stacked: stacked) }
    }

    func configure(_ next: MenuBarOptions, sensors: (@Sendable () -> MonitorSensors)?,
                   onIcon: @escaping @Sendable (Data, [MenuBarColumn]) -> Void) {
        // Moving items or changing battery state must not reset rate counters.
        let reuse = task != nil && options?.seconds == next.seconds &&
            options?.sources == next.sources
        options = next
        send = next.items.isEmpty ? nil : onIcon
        last = []
        if reuse {
            if let latest { publish(latest, generation) }
            return
        }
        task?.cancel()
        task = nil
        latest = nil
        generation += 1
        let id = generation
        guard !next.items.isEmpty else { return }
        guard next.seconds > 0, !next.sources.isEmpty else {
            publish(SystemSample(), id)
            return
        }
        task = Task.detached(priority: .utility) { [weak self] in
            let sampler = SystemSampler()
            var baseline = next.items.contains("network") || next.items.contains("cpu")
            let delay = next.sources == ["disk"] ? 30 : next.seconds
            while !Task.isCancelled {
                let sample = sampler.menuSample(next, sensors: sensors)
                if !baseline {
                    guard let self else { return }
                    await self.publish(sample, id)
                }
                do {
                    try await Task.sleep(for: baseline ? .milliseconds(160) : .seconds(delay))
                } catch { return }
                baseline = false
            }
        }
    }

    deinit { task?.cancel() }

    private func publish(_ sample: SystemSample, _ id: Int) {
        guard id == generation, let options else { return }
        latest = sample
        let columns = Self.columns(sample, options)
        guard !columns.isEmpty, columns != last, let png = Self.render(columns) else { return }
        last = columns
        send?(png, columns.map(\.layout))
    }

    static func columns(_ s: SystemSample, _ options: MenuBarOptions) -> [Column] {
        func percent(_ value: Double?) -> String {
            value.map { String(format: "%.0f%%", $0) } ?? "—"
        }
        func temp(_ value: Double?) -> String {
            guard let value, value > 0 else { return "—" }
            return String(format: "%.0f°", value)
        }
        func rate(_ value: Double?) -> String {
            guard var value else { return "—" }
            for unit in ["B", "K", "M", "G"] {
                if value < 1024 || unit == "G" {
                    return String(format: value < 10 && unit != "B" ? "%.1f" : "%.0f", value) + unit
                }
                value /= 1024
            }
            return "—"
        }
        var result: [Column] = []
        var pending: String?
        func flush() {
            if let row = pending { result.append(Column(top: row, bottom: "", width: 48)) }
            pending = nil
        }
        func metric(_ title: String, _ value: String) {
            if !options.compact {
                result.append(Column(top: title, bottom: value, width: 31))
                return
            }
            let line = title + " " + value
            if let previous = pending {
                result.append(Column(top: previous, bottom: line, width: 48, stacked: true))
                pending = nil
            } else { pending = line }
        }
        for key in options.items {
            switch key {
            case "icon", "battery":
                flush()
                result.append(Column(top: "", bottom: "", width: key == "icon" ? 20 : 35,
                                     image: key == "icon" ? options.icon : options.battery))
            case "percent":
                flush()
                result.append(Column(top: options.percent, bottom: "", width: 39, large: true))
            case "network":
                flush()
                result.append(Column(top: "↑ " + rate(s.rates?.up), bottom: "↓ " + rate(s.rates?.down), width: 45))
            case "cpu": metric("CPU", percent(s.cores.isEmpty ? nil : s.cores.reduce(0,+) / Double(s.cores.count)))
            case "memory": metric("MEM", percent(s.memory.map { 100 * $0 / s.total }))
            case "gpu": metric("GPU", s.gpu.map { "\($0)%" } ?? "—")
            case "disk": metric("SSD", percent(s.disk.map { 100 * (1 - $0.free / $0.total) }))
            case "cpuTemp": metric("CPU", temp(s.sensors?.cpuc))
            case "gpuTemp": metric("GPU", temp(s.sensors?.gpuc))
            case "fan": metric("RPM", s.sensors?.fanRPM.max().map(String.init) ?? "—")
            default: break
            }
        }
        flush()
        return result
    }

    private struct TextStyle: @unchecked Sendable {
        let font: NSFont
        let attrs: [NSAttributedString.Key: Any]
        let lineHeightOffset: CGFloat

        init(size: CGFloat) {
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            self.font = font
            self.attrs = [.font: font, .foregroundColor: NSColor.black]
            self.lineHeightOffset = font.descender.magnitude + font.capHeight / 2
        }
    }

    private static let largeStyle = TextStyle(size: 12)
    private static let splitTopStyle = TextStyle(size: 8)
    private static let splitBottomStyle = TextStyle(size: 10)
    private static let compactStyle = TextStyle(size: 8.5)

    static func render(_ columns: [Column]) -> Data? {
        var x: CGFloat = 0
        let width = columns.reduce(CGFloat.zero) { $0 + $1.width }
        guard width > 0, let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2),
            pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = NSSize(width: width, height: 18)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context

        func drawLine(_ line: String, style: TextStyle, center: CGFloat, x: CGFloat, width: CGFloat) {
            let left = x + (width - line.size(withAttributes: style.attrs).width) / 2
            let y = center - style.lineHeightOffset
            line.draw(at: NSPoint(x: (left * 2).rounded() / 2, y: (y * 2).rounded() / 2), withAttributes: style.attrs)
        }

        for column in columns {
            if let data = column.image {
                NSImage(data: data)?.draw(in: NSRect(x: x + 1, y: 0, width: column.width - 2, height: 18))
            }
            let single = column.bottom.isEmpty
            let split = column.width == 31
            if !column.top.isEmpty {
                let style = column.large ? largeStyle : (split ? splitTopStyle : compactStyle)
                drawLine(column.top, style: style, center: single ? 9 : 13.5, x: x, width: column.width)
            }
            if !column.bottom.isEmpty {
                let style = column.large ? largeStyle : (split ? splitBottomStyle : compactStyle)
                drawLine(column.bottom, style: style, center: 4.5, x: x, width: column.width)
            }
            x += column.width
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}
