import CoreGraphics

nonisolated enum MarkupTool: CaseIterable, Sendable {
    case arrow, pen, rectangle, blur, redact
}

/// One mark in image pixels, measured from the top-left corner.
nonisolated struct Markup: Equatable, Sendable {
    var tool: MarkupTool
    var color: UInt32
    var width: CGFloat
    var points: [CGPoint]

    static let redaction: UInt32 = 0x131522

    /// Pen keeps the whole path. Every other tool keeps where the drag started and where it is now.
    mutating func extend(to point: CGPoint) {
        guard points.last != point else { return }
        if tool == .pen || points.count == 1 {
            points.append(point)
        } else {
            points[points.count - 1] = point
        }
    }

    var bounds: CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    /// Leaves out accidental clicks. A pen click still draws a dot.
    var isVisible: Bool {
        guard let first = points.first, let last = points.last else { return false }
        return switch tool {
        case .pen: true
        case .arrow: hypot(last.x - first.x, last.y - first.y) >= 2
        case .rectangle, .blur, .redact: bounds.width >= 2 && bounds.height >= 2
        }
    }

    /// Whole pixels that cover everything the mark can change.
    var affectedPixels: CGRect {
        guard isVisible else { return .null }
        switch tool {
        case .blur, .redact:
            return bounds.integral
        case .arrow, .pen, .rectangle:
            let reach = (tool == .arrow ? max(10, width * 3.5) : width) / 2 + 2
            return bounds.insetBy(dx: -reach, dy: -reach).integral
        }
    }

    /// Expects a context in image pixels with the origin at the top left. Blur has nothing to draw.
    func draw(in context: CGContext) {
        guard isVisible, let first = points.first, let last = points.last else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let paint = Self.cgColor(tool == .redact ? Self.redaction : color)
        context.setStrokeColor(paint)
        context.setFillColor(paint)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch tool {
        case .arrow:
            drawArrow(from: first, to: last, in: context)
        case .pen:
            context.addLines(between: points.count == 1 ? [first, first] : points)
            context.strokePath()
        case .rectangle:
            context.stroke(bounds)
        case .redact:
            context.setShouldAntialias(false)
            context.fill(bounds.integral)
        case .blur:
            break
        }
    }

    private func drawArrow(from start: CGPoint, to end: CGPoint, in context: CGContext) {
        let length = hypot(end.x - start.x, end.y - start.y)
        let axis = CGVector(dx: (end.x - start.x) / length, dy: (end.y - start.y) / length)
        let head = min(length * 0.55, max(10, width * 3.5))
        func point(back distance: CGFloat, side: CGFloat = 0) -> CGPoint {
            CGPoint(x: end.x - axis.dx * distance - axis.dy * side, y: end.y - axis.dy * distance + axis.dx * side)
        }
        context.move(to: start)
        context.addLine(to: point(back: head * 0.65))
        context.strokePath()
        context.addLines(between: [end, point(back: head, side: head * 0.48), point(back: head, side: -head * 0.48)])
        context.fillPath()
    }

    static func cgColor(_ rgb: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}
