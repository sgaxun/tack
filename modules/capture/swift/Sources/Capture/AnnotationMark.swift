import AppKit

enum AnnotationTool: CaseIterable {
    case rectangle, ellipse, line, arrow, pen, marker, text, number, eraser, mosaic

    var shortcut: String? {
        switch self {
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .line: return "l"
        case .arrow: return "a"
        case .pen: return "b"
        case .marker: return "h"
        case .text: return "t"
        case .number: return "1"
        case .mosaic: return "m"
        case .eraser: return "e"
        }
    }

    var button: (String, String) {
        switch self {
        case .rectangle: return ("矩形", "square")
        case .ellipse: return ("椭圆形", "circle")
        case .arrow: return ("箭头", "arrow.up.right")
        case .line: return ("直线", "line.diagonal")
        case .pen: return ("绘制", "scribble")
        case .marker: return ("荧光笔", "highlighter")
        case .text: return ("文本", "textformat")
        case .number: return ("计数器", "1.circle")
        case .mosaic: return ("马赛克", "square.grid.3x3.fill")
        case .eraser: return ("橡皮擦", "eraser")
        }
    }

    var hasEndpoints: Bool { self == .arrow || self == .line }
    var freehand: Bool { self == .pen || self == .marker }
}

struct MarkOptions: Equatable {
    enum Fill: Int { case outline, translucent, solid }
    var fill: Fill = .outline
    var dashed = false
    var corner: CGFloat = 16
    var thick = false
    var tapered = false
    var border = false
    var path = 0
    var opacity: CGFloat = 1
    var letters = false
    var pointed = false
    var notes = false
    var start = 1
}

struct AnnotationMark {
    let tool: AnnotationTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text = ""
    var options = MarkOptions()
    var note = ""

    var font: NSFont { .systemFont(ofSize: 12 + 3 * width, weight: .semibold) }
    var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: color] }
    var stroke: CGFloat {
        if tool == .marker { return width * 5 }
        return tool == .arrow && options.thick ? width * 2 : width
    }

    // Use the same label for sizing, hit testing and drawing, including export badges.
    var counterLabel: String {
        guard options.letters, var value = Int(text), value > 0 else { return text }
        var label = ""
        while value > 0 {
            value -= 1
            label = String(UnicodeScalar(65 + value % 26)!) + label
            value /= 26
        }
        return label
    }

    private var badge: CGRect {
        let radius = max(font.pointSize * 0.8, (counterLabel as NSString).size(withAttributes: attributes).width / 2 + 5)
        let center = points[0]
        return CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    }

    private var pointer: CGPath? {
        guard options.pointed, points.count > 1 else { return nil }
        let center = points[0], r = badge.width / 2
        var tip = points.last!
        if hypot(tip.x - center.x, tip.y - center.y) <= r {
            tip = CGPoint(x: center.x + r * 1.25, y: center.y - r * 1.25)
        }
        let angle = atan2(tip.y - center.y, tip.x - center.x)
        let triangle = CGMutablePath()
        triangle.move(to: tip)
        for offset: CGFloat in [-0.66, 0.66] {
            triangle.addLine(to: CGPoint(x: center.x + r * 0.95 * cos(angle + offset),
                                         y: center.y + r * 0.95 * sin(angle + offset)))
        }
        triangle.closeSubpath()
        return triangle
    }

    var rect: CGRect {
        let a = points[0]
        switch tool {
        case .number:
            return badge.union(pointer?.boundingBoxOfPath ?? .null)
        case .arrow:
            return path.boundingBoxOfPath
        case .text:
            let size = (text as NSString).size(withAttributes: attributes)
            return CGRect(x: a.x, y: a.y - ceil(size.height), width: ceil(size.width), height: ceil(size.height))
        default:
            return points.dropFirst().reduce(CGRect(origin: a, size: .zero)) {
                $0.union(CGRect(origin: $1, size: .zero))
            }
        }
    }

    var handles: [CGPoint] {
        if tool.hasEndpoints { return [points[0], points.last!] }
        guard [.rectangle, .ellipse, .mosaic].contains(tool) else { return [] }
        let r = rect
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
                CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    func handle(at point: CGPoint) -> Int? {
        handles.firstIndex { hypot($0.x - point.x, $0.y - point.y) <= 6 }
    }

    func contains(_ point: CGPoint) -> Bool {
        switch tool {
        case .number:
            let r = badge
            return hypot(point.x - r.midX, point.y - r.midY) <= r.width / 2 + 3 ||
                pointer?.contains(point) == true
        case .text, .mosaic: return rect.insetBy(dx: -3, dy: -3).contains(point)
        default:
            if options.fill != .outline && (tool == .rectangle || tool == .ellipse) && path.contains(point) { return true }
            if tool == .arrow && (options.thick || options.tapered) && arrow.head.contains(point) { return true }
            return path.copy(strokingWithWidth: stroke + 9, lineCap: .round, lineJoin: .round,
                             miterLimit: 1).contains(point, using: .winding)
        }
    }

    // Use the final tangent for the head, including on curved and right-angle shafts.
    private var arrow: (shaft: CGPath, head: CGPath) {
        let a = points[0], b = points.last!
        let dx = b.x - a.x, dy = b.y - a.y
        let shaft = CGMutablePath(), head = CGMutablePath()
        if options.tapered {
            let angle = atan2(dy, dx)
            let length = hypot(dx, dy)
            let unit = min(stroke, length / 6)
            func point(_ back: CGFloat, _ side: CGFloat) -> CGPoint {
                CGPoint(x: b.x - back * cos(angle) - side * sin(angle),
                        y: b.y - back * sin(angle) + side * cos(angle))
            }
            head.addLines(between: [b, point(unit * 4, unit * 2), point(unit * 4, unit),
                                    point(length, unit * 0.25), point(length, -unit * 0.25),
                                    point(unit * 4, -unit), point(unit * 4, -unit * 2)])
            head.closeSubpath()
            return (shaft, head)
        }
        shaft.move(to: a)
        var tangent = a
        if options.path == 1 {
            tangent = CGPoint(x: a.x + dx / 2 - dy * 0.4, y: a.y + dy / 2 + dx * 0.4)
        } else {
            if options.path == 2 && dx != 0 && dy != 0 {
                tangent = abs(dy) >= abs(dx) ? CGPoint(x: b.x, y: a.y) : CGPoint(x: a.x, y: b.y)
                shaft.addLine(to: tangent)
            }
        }
        let angle = atan2(b.y - tangent.y, b.x - tangent.x)
        let length = min(hypot(dx, dy) * 0.55, 8 + stroke * 3)
        // End a thick stroke inside its triangular head, including the round cap.
        let inset = options.thick ? min(length * 0.65, stroke * 1.6) : 0
        let end = CGPoint(x: b.x - inset * cos(angle), y: b.y - inset * sin(angle))
        if options.path == 1 { shaft.addQuadCurve(to: end, control: tangent) }
        else { shaft.addLine(to: end) }
        head.move(to: b)
        for offset: CGFloat in [-0.48, 0.48] {
            head.addLine(to: CGPoint(x: b.x - length * cos(angle + offset), y: b.y - length * sin(angle + offset)))
            if !options.thick { head.move(to: b) }
        }
        if options.thick { head.closeSubpath() }
        return (shaft, head)
    }

    private var path: CGPath {
        let path = CGMutablePath()
        switch tool {
        case .rectangle:
            let corner = min(options.corner, min(rect.width, rect.height) / 2)
            path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
        case .ellipse: path.addEllipse(in: rect)
        case .arrow:
            let shape = arrow
            path.addPath(shape.shaft)
            path.addPath(shape.head)
        default: path.addLines(between: points)
        }
        return path
    }

    func draw(in context: CGContext, mosaic: CGImage?, bounds: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        switch tool {
        case .mosaic:
            context.clip(to: rect)
            context.interpolationQuality = .none
            if let mosaic { context.draw(mosaic, in: bounds) }
            else {
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(rect)
            }
        case .text:
            (text as NSString).draw(at: rect.origin, withAttributes: attributes)
        case .number:
            context.setFillColor(color.cgColor)
            if let pointer { context.addPath(pointer); context.fillPath() }
            context.fillEllipse(in: badge)
            var label = attributes
            label[.foregroundColor] = (color.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0) > 0.95 &&
                (color.usingColorSpace(.deviceRGB)?.greenComponent ?? 0) > 0.8 ? NSColor.black : NSColor.white
            let title = counterLabel as NSString
            let size = title.size(withAttributes: label)
            title.draw(at: CGPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2),
                       withAttributes: label)
        default:
            context.setStrokeColor(color.cgColor)
            if (tool == .rectangle || tool == .ellipse) && options.fill != .outline {
                context.setFillColor(color.cgColor)
                if options.fill == .translucent { context.setAlpha(0.35) }
                context.addPath(path)
                context.fillPath()
                return
            }
            if options.dashed { context.setLineDash(phase: 0, lengths: [stroke * 2, stroke * 2]) }
            if tool == .marker { context.setAlpha(0.35) }
            if tool == .arrow { context.setAlpha(max(0, min(1, options.opacity))) }
            context.setLineWidth(stroke)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            if tool == .arrow {
                let shape = arrow
                context.setFillColor(color.cgColor)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                let filled = options.thick || options.tapered
                if options.border {
                    context.saveGState()
                    context.setStrokeColor(NSColor.white.cgColor)
                    context.setLineWidth(stroke + 3)
                    context.addPath(shape.shaft)
                    context.strokePath()
                    if filled { context.setLineWidth(3) }
                    context.addPath(shape.head)
                    context.strokePath()
                    context.restoreGState()
                }
                context.addPath(shape.shaft)
                context.strokePath()
                context.addPath(shape.head)
                context.drawPath(using: filled ? .fill : .stroke)
                context.endTransparencyLayer()
            } else {
                context.addPath(path)
                context.strokePath()
            }
        }
    }
}
