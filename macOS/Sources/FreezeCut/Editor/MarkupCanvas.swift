import AppKit

/// Shows the screenshot at a chosen zoom and keeps the point under the cursor in place while it changes.
///
/// At a zoom of 1, one image pixel covers one screen pixel.
final class MarkupScrollView: NSScrollView {
    let canvas = MarkupCanvas()
    private(set) var zoom: CGFloat = 1
    private(set) var isFit = true
    var onZoom: () -> Void = {}

    private static let margin: CGFloat = 24
    private static let limits: ClosedRange<CGFloat> = 0.025...8

    init() {
        super.init(frame: .zero)
        backgroundColor = .underPageBackgroundColor
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        documentView = canvas
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ image: CGImage?) {
        canvas.image = image
        fit()
    }

    func fit() {
        isFit = true
        arrange()
        onZoom()
    }

    /// The anchor is in this view's coordinates and defaults to the center.
    func setZoom(_ value: CGFloat, around anchor: NSPoint? = nil) {
        guard canvas.image != nil else { return }
        isFit = false
        zoom = min(max(value, Self.limits.lowerBound), Self.limits.upperBound)
        arrange(around: anchor)
        onZoom()
    }

    private func arrange(around anchor: NSPoint? = nil) {
        guard let image = canvas.image, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixels = CGSize(width: image.width, height: image.height)
        if isFit {
            zoom = min(1, max(1, bounds.width - 2 * Self.margin) * scale / pixels.width,
                       max(1, bounds.height - 2 * Self.margin) * scale / pixels.height)
        }

        let anchor = anchor ?? NSPoint(x: contentView.frame.midX, y: contentView.frame.midY)
        let old = canvas.imageRect
        let held = canvas.convert(anchor, from: self)
        let ratio = old.isEmpty ? CGPoint(x: 0.5, y: 0.5)
            : CGPoint(x: (held.x - old.minX) / old.width, y: (held.y - old.minY) / old.height)

        let size = CGSize(width: max(1, floor(pixels.width * zoom)) / scale,
                          height: max(1, floor(pixels.height * zoom)) / scale)
        let needed = CGSize(width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
        let viewport = viewport(for: needed)
        canvas.setFrameSize(NSSize(width: max(needed.width, viewport.width), height: max(needed.height, viewport.height)))
        let rect = CGRect(x: floor((canvas.frame.width - size.width) / 2 * scale) / scale,
                          y: floor((canvas.frame.height - size.height) / 2 * scale) / scale,
                          width: size.width, height: size.height)
        canvas.imageRect = rect

        let now = canvas.convert(anchor, from: self)
        var visible = contentView.bounds
        visible.origin.x += rect.minX + ratio.x * rect.width - now.x
        visible.origin.y += rect.minY + ratio.y * rect.height - now.y
        contentView.scroll(to: contentView.constrainBoundsRect(visible).origin)
        reflectScrolledClipView(contentView)
    }

    private func viewport(for needed: CGSize) -> CGSize {
        var size = bounds.size
        guard scrollerStyle == .legacy else { return size }
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        // A scroll bar on one side can make the other one necessary.
        for _ in 0..<2 {
            if needed.width > size.width { size.height = bounds.height - bar }
            if needed.height > size.height { size.width = bounds.width - bar }
        }
        return size
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
        if isFit { onZoom() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        arrange()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        arrange()
    }

    override func scrollWheel(with event: NSEvent) {
        guard !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return super.scrollWheel(with: event) }
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        let notches = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 30 : 1)
        setZoom(zoom * pow(1.2, min(max(notches, -3), 3)), around: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        if isFit, zoom != 1 {
            setZoom(1, around: convert(event.locationInWindow, from: nil))
        } else {
            fit()
        }
    }
}

/// Turns drags into marks. The screenshot sits in the middle, and the space around it is part of the view.
final class MarkupCanvas: NSView {
    /// Used by the next mark. A mark in progress keeps the style it started with.
    var style = Markup(tool: .arrow, color: 0, width: 1, points: [])
    var onCommit: (Markup) -> Void = { _ in }
    var onDraftChange: () -> Void = {}

    var image: CGImage? {
        didSet {
            picture.image = image
            setAccessibilityValue(image.map { "\($0.width) × \($0.height) px" })
        }
    }

    var imageRect = CGRect.zero {
        didSet {
            picture.frame = imageRect
            showDraft()
            window?.invalidateCursorRects(for: self)
        }
    }

    /// While the Space key is down, dragging moves the view instead of drawing.
    var isPanning = false {
        didSet {
            if isPanning != oldValue { window?.invalidateCursorRects(for: self) }
        }
    }

    private(set) var draft: Markup? {
        didSet {
            showDraft()
            if (draft == nil) != (oldValue == nil) { onDraftChange() }
        }
    }
    private var isDraggingView = false
    private let picture = PictureView()
    private let overlay = DraftView()

    init() {
        super.init(frame: .zero)
        addSubview(picture)
        addSubview(overlay)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func cancel() {
        draft = nil
        isPanning = false
    }

    /// Keeps a mark whose mouse-up has not arrived.
    func finishDraft() {
        guard let mark = draft else { return }
        draft = nil
        if mark.isVisible { onCommit(mark) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func resetCursorRects() {
        if isPanning {
            addCursorRect(visibleRect, cursor: .openHand)
        } else {
            addCursorRect(visibleRect.intersection(imageRect), cursor: .crosshair)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishDraft()
        guard image != nil else { return }
        if isPanning {
            isDraggingView = true
            NSCursor.closedHand.set()
        } else if imageRect.contains(convert(event.locationInWindow, from: nil)) {
            var mark = style
            mark.points = [imagePoint(event)]
            draft = mark
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if isDraggingView { return pan(event) }
        guard draft != nil else { return }
        autoscroll(with: event)
        draft?.extend(to: imagePoint(event))
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingView {
            isDraggingView = false
            window?.invalidateCursorRects(for: self)
            return
        }
        draft?.extend(to: imagePoint(event))
        finishDraft()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { pan(event) } else { super.otherMouseDragged(with: event) }
    }

    private func pan(_ event: NSEvent) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -event.deltaX, dy: -event.deltaY)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        guard let image, !imageRect.isEmpty else { return .zero }
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max((point.x - imageRect.minX) / imageRect.width, 0), 1) * CGFloat(image.width),
                       y: min(max((point.y - imageRect.minY) / imageRect.height, 0), 1) * CGFloat(image.height))
    }

    /// The overlay covers only what is on screen, so its size does not grow with the zoom.
    private func showDraft() {
        overlay.isHidden = draft == nil
        guard let draft, let image else { return }
        overlay.frame = visibleRect.intersection(imageRect)
        overlay.draft = draft
        overlay.origin = CGPoint(x: imageRect.minX - overlay.frame.minX, y: imageRect.minY - overlay.frame.minY)
        overlay.scale = imageRect.width / CGFloat(image.width)
        overlay.needsDisplay = true
    }
}

/// Lets the GPU scale the screenshot, which keeps zooming and drawing smooth on large displays.
private final class PictureView: NSView {
    var image: CGImage? {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        self.shadow = shadow
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        layer?.backgroundColor = Self.checkers.cgColor
    }

    private static let checkers = NSColor(patternImage: NSImage(size: NSSize(width: 16, height: 16), flipped: false) { area in
        NSColor(white: 0.96, alpha: 1).setFill()
        area.fill()
        NSColor(white: 0.84, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSRect(x: 8, y: 8, width: 8, height: 8).fill()
        return true
    })
}

private final class DraftView: NSView {
    var draft: Markup?
    var origin = CGPoint.zero
    var scale: CGFloat = 1

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let draft, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clip(to: bounds)
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        guard draft.tool == .blur else { return draft.draw(in: context) }
        guard draft.isVisible else { return }
        context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor)
        context.fill(draft.bounds)
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(1.5 / scale)
        context.setLineDash(phase: 0, lengths: [5 / scale, 3 / scale])
        context.stroke(draft.bounds)
    }
}
