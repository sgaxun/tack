import Foundation

// Use Cocoa coordinates throughout. AX and Cocoa mirror around the primary screen.
enum LayoutGeometry {
    static func flip(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    static func screenIndex(for frame: CGRect, in screens: [CGRect]) -> Int? {
        var best: Int?
        var area: CGFloat = 0
        for (i, screen) in screens.enumerated() {
            let overlap = frame.intersection(screen)
            if !overlap.isNull && overlap.width * overlap.height > area {
                best = i
                area = overlap.width * overlap.height
            }
        }
        return best
    }

    static func fit(_ rect: CGRect, inside area: CGRect) -> CGRect {
        let w = min(rect.width, area.width), h = min(rect.height, area.height)
        return CGRect(x: min(max(rect.minX, area.minX), area.maxX - w),
                      y: min(max(rect.minY, area.minY), area.maxY - h), width: w, height: h)
    }

    // Preserve relative position and size across different resolutions and Dock insets.
    static func transfer(_ rect: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return fit(rect, inside: target) }
        let sx = target.width / source.width, sy = target.height / source.height
        return fit(CGRect(x: target.minX + ((rect.minX - source.minX) * sx).rounded(),
                          y: target.minY + ((rect.minY - source.minY) * sy).rounded(),
                          width: (rect.width * sx).rounded(), height: (rect.height * sy).rounded()), inside: target)
    }

    static func tile(_ action: String, in area: CGRect, size: CGSize, gap: CGFloat) -> CGRect? {
        guard area.width > 4 * gap, area.height > 3 * gap else { return nil }
        if action == "center" {
            return fit(CGRect(x: (area.midX - size.width / 2).rounded(),
                              y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height),
                       inside: area)
        }
        // Round shared boundaries, so adjacent tiles are exactly one gap apart.
        func grid(_ cols: Int, _ rows: Int, _ x: Int, _ y: Int, span: Int = 1) -> CGRect {
            let dx = (area.width - gap) / CGFloat(cols), dy = (area.height - gap) / CGFloat(rows)
            let left = (dx * CGFloat(x)).rounded() + gap, bottom = (dy * CGFloat(y)).rounded() + gap
            return CGRect(x: area.minX + left, y: area.minY + bottom,
                          width: (dx * CGFloat(x + span)).rounded() - left,
                          height: (dy * CGFloat(y + 1)).rounded() - bottom)
        }
        switch action {
        case "maximize": return grid(1, 1, 0, 0)
        case "left": return grid(2, 1, 0, 0)
        case "right": return grid(2, 1, 1, 0)
        case "top": return grid(1, 2, 0, 1)
        case "bottom": return grid(1, 2, 0, 0)
        case "top_left": return grid(2, 2, 0, 1)
        case "top_right": return grid(2, 2, 1, 1)
        case "bottom_left": return grid(2, 2, 0, 0)
        case "bottom_right": return grid(2, 2, 1, 0)
        case "third_left": return grid(3, 1, 0, 0)
        case "third_center": return grid(3, 1, 1, 0)
        case "third_right": return grid(3, 1, 2, 0)
        case "two_left": return grid(3, 1, 0, 0, span: 2)
        case "two_right": return grid(3, 1, 1, 0, span: 2)
        default: return nil
        }
    }
}
