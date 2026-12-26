import CoreGraphics

/// One display's pixels at the moment the screen froze.
struct FrozenDisplay: Sendable {
    let id: CGDirectDisplayID
    /// Global desktop points with a top-left origin, as used by Core Graphics.
    let bounds: CGRect
    let image: CGImage
}

struct FrozenDesktop: Sendable {
    struct Part {
        let display: Int
        let source: CGRect
        let destination: CGRect
    }

    struct CropPlan {
        let width: Int
        let height: Int
        let parts: [Part]
    }

    let displays: [FrozenDisplay]

    func displayIndex(at point: CGPoint) -> Int? {
        displays.firstIndex { $0.bounds.contains(point) }
    }

    /// The pointer never reaches the far edge of a display, so its last point also
    /// addresses that edge unless another display continues there.
    func selectionPoint(_ point: CGPoint) -> CGPoint {
        let desktop = displays.reduce(CGRect.null) { $0.union($1.bounds) }
        guard !desktop.isNull else { return point }
        var result = point
        if let index = displayIndex(at: point) {
            let bounds = displays[index].bounds
            if point.x >= bounds.maxX - 1, displayIndex(at: CGPoint(x: bounds.maxX, y: point.y)) == nil {
                result.x = bounds.maxX
            }
            if point.y >= bounds.maxY - 1, displayIndex(at: CGPoint(x: point.x, y: bounds.maxY)) == nil {
                result.y = bounds.maxY
            }
        }
        return CGPoint(x: min(max(result.x, desktop.minX), desktop.maxX),
                       y: min(max(result.y, desktop.minY), desktop.maxY))
    }

    /// Selections on one display keep its native pixels. Selections across displays use
    /// the highest density among them.
    func cropPlan(for area: CGRect) -> CropPlan? {
        let pieces = displays.enumerated().compactMap { index, display -> (Int, CGRect, CGRect)? in
            let visible = display.bounds.intersection(area)
            guard !visible.isEmpty else { return nil }
            let scaleX = CGFloat(display.image.width) / display.bounds.width
            let scaleY = CGFloat(display.image.height) / display.bounds.height
            let source = Self.pixelRect(visible.offsetBy(dx: -display.bounds.minX, dy: -display.bounds.minY),
                                        scaleX: scaleX, scaleY: scaleY)
                .intersection(CGRect(x: 0, y: 0, width: display.image.width, height: display.image.height))
            return source.isEmpty ? nil : (index, visible, source)
        }
        guard let first = pieces.first else { return nil }
        if pieces.count == 1 {
            let size = first.2.size
            return CropPlan(width: Int(size.width), height: Int(size.height),
                            parts: [Part(display: first.0, source: first.2, destination: CGRect(origin: .zero, size: size))])
        }

        let scale = pieces.reduce(CGFloat(1)) {
            max($0, CGFloat(displays[$1.0].image.width) / displays[$1.0].bounds.width)
        }
        let target = Self.pixelRect(area, scaleX: scale, scaleY: scale)
        return CropPlan(width: Int(target.width), height: Int(target.height), parts: pieces.map { index, visible, source in
            Part(display: index, source: source,
                 destination: Self.pixelRect(visible, scaleX: scale, scaleY: scale)
                     .offsetBy(dx: -target.minX, dy: -target.minY))
        })
    }

    func crop(_ area: CGRect) -> CGImage? {
        guard let plan = cropPlan(for: area) else { return nil }
        // Displays of different sizes can leave transparent gaps in the selection.
        return Self.render(width: plan.width, height: plan.height, opaque: plan.parts.count == 1) { context in
            for part in plan.parts {
                guard let image = displays[part.display].image.cropping(to: part.source) else { return false }
                let target = part.destination
                context.interpolationQuality = target.size == part.source.size ? .none : .high
                context.draw(image, in: CGRect(x: target.minX, y: CGFloat(plan.height) - target.maxY,
                                               width: target.width, height: target.height))
            }
            return true
        }
    }

    /// Copies into a compact 8-bit sRGB bitmap that no longer references the source.
    static func normalized(_ image: CGImage, opaque: Bool) -> CGImage? {
        render(width: image.width, height: image.height, opaque: opaque) { context in
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
    }

    /// Protected windows can come back as an entirely transparent image.
    static func isBlank(_ image: CGImage) -> Bool {
        guard let context = context(width: image.width, height: image.height, opaque: false) else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return true }
        for row in 0..<context.height {
            let pixels = UnsafeRawBufferPointer(start: data + row * context.bytesPerRow, count: context.width * 4)
            for alpha in stride(from: 3, to: pixels.count, by: 4) where pixels[alpha] != 0 {
                return false
            }
        }
        return true
    }

    private static func pixelRect(_ rect: CGRect, scaleX: CGFloat, scaleY: CGFloat) -> CGRect {
        let x = (rect.minX * scaleX).rounded(), y = (rect.minY * scaleY).rounded()
        return CGRect(x: x, y: y, width: (rect.maxX * scaleX).rounded() - x, height: (rect.maxY * scaleY).rounded() - y)
    }

    private static func context(width: Int, height: Int, opaque: Bool) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func render(width: Int, height: Int, opaque: Bool, draw: (CGContext) -> Bool) -> CGImage? {
        guard let context = context(width: width, height: height, opaque: opaque) else { return nil }
        context.setBlendMode(.copy)
        return draw(context) ? context.makeImage() : nil
    }
}

/// Hover, click and drag rules, kept apart from the panels that display them.
struct SelectionState {
    enum Choice: Equatable {
        case region(CGRect)
        case window(Int)
        case display(Int)
    }

    let desktop: FrozenDesktop
    /// Window bounds in desktop points, ordered front to back.
    let windows: [CGRect]
    private(set) var highlighted: Int?
    private(set) var isPressed = false
    private(set) var isDragging = false
    private(set) var cursor = CGPoint.zero
    private var pressPoint = CGPoint.zero
    private var anchor = CGPoint.zero

    init(desktop: FrozenDesktop, windows: [CGRect]) {
        self.desktop = desktop
        self.windows = windows
    }

    var selection: CGRect? {
        if isDragging {
            return CGRect(x: min(anchor.x, cursor.x), y: min(anchor.y, cursor.y),
                          width: abs(cursor.x - anchor.x), height: abs(cursor.y - anchor.y))
        }
        return highlighted.map { windows[$0] }
    }

    mutating func hover(_ point: CGPoint?) {
        guard !isPressed else { return }
        highlighted = point.flatMap { point in windows.firstIndex { $0.contains(point) } }
    }

    mutating func press(_ point: CGPoint) {
        guard !isPressed else { return }
        hover(point)
        isPressed = true
        pressPoint = point
        anchor = desktop.selectionPoint(point)
        cursor = anchor
    }

    mutating func drag(to point: CGPoint) {
        guard isPressed else { return }
        if !isDragging {
            // Ignore pointer jitter, but never turn a drag back into a click.
            guard abs(point.x - pressPoint.x) + abs(point.y - pressPoint.y) >= 3 else { return }
            isDragging = true
            highlighted = nil
        }
        cursor = desktop.selectionPoint(point)
    }

    /// Returns nil when the drag collapsed to nothing and selection should continue.
    mutating func release(at point: CGPoint) -> Choice? {
        guard isPressed else { return nil }
        drag(to: point)
        isPressed = false
        guard isDragging else {
            return highlighted.map(Choice.window) ?? desktop.displayIndex(at: pressPoint).map(Choice.display)
        }
        if let area = selection, desktop.cropPlan(for: area) != nil {
            return .region(area)
        }
        isDragging = false
        hover(point)
        return nil
    }
}
