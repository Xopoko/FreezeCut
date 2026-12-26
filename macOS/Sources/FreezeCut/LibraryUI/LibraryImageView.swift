import SwiftUI

/// A screenshot that fits the window, or scrolls at any other scale. Pinching sets a custom one.
struct LibraryImageView: NSViewRepresentable {
    let image: CGImage
    @Binding var zoom: LibraryZoom

    func makeNSView(context: Context) -> LibraryScrollView { LibraryScrollView() }

    func updateNSView(_ view: LibraryScrollView, context: Context) {
        view.onZoom = { zoom = $0 }
        view.show(image, zoom: zoom)
    }
}

final class LibraryScrollView: NSScrollView {
    var onZoom: (LibraryZoom) -> Void = { _ in }
    private(set) var zoom = LibraryZoom.fit
    private let canvas = LibraryCanvas()
    private static let margin: CGFloat = 32

    init() {
        super.init(frame: .zero)
        contentView = CenteredClipView()
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 8
        documentView = canvas
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // Arrow keys switch screenshots, so they have to reach the window.
    override var acceptsFirstResponder: Bool { false }

    func show(_ image: CGImage, zoom: LibraryZoom) {
        let changed = canvas.image !== image
        guard changed || zoom != self.zoom else { return }
        self.zoom = zoom
        canvas.image = image
        resizeCanvas()
        if zoom == .actual { magnification = 1 }
    }

    /// One image pixel covers one screen pixel at a magnification of 1.
    private func resizeCanvas() {
        guard let image = canvas.image else { return }
        let scale = window?.backingScaleFactor ?? 1
        canvas.setFrameSize(NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        fit()
    }

    private func fit() {
        guard zoom == .fit, canvas.frame.width > 0, canvas.frame.height > 0 else { return }
        let available = NSSize(width: max(1, frame.width - 2 * Self.margin), height: max(1, frame.height - 2 * Self.margin))
        let target = min(1, available.width / canvas.frame.width, available.height / canvas.frame.height)
        if abs(target - magnification) > 0.0001 { magnification = target }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resizeCanvas()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeCanvas()
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        report(.custom)
    }

    override func smartMagnify(with event: NSEvent) {
        report(zoom == .fit ? .actual : .fit)
        if zoom == .actual {
            setMagnification(1, centeredAt: canvas.convert(event.locationInWindow, from: nil))
        } else {
            fit()
        }
    }

    private func report(_ value: LibraryZoom) {
        guard zoom != value else { return }
        zoom = value
        onZoom(value)
    }
}

private final class LibraryCanvas: NSView {
    var image: CGImage? {
        didSet {
            needsDisplay = true
            setAccessibilityValue(image.map { "\($0.width) × \($0.height) px" })
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        self.shadow = shadow
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Screenshot preview"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image
        layer?.contentsGravity = .resize
        // Mipmaps keep text legible when a large screenshot is fitted to the window.
        layer?.minificationFilter = .trilinear
    }
}

private final class CenteredClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposed)
        guard let size = documentView?.frame.size else { return bounds }
        if bounds.width > size.width { bounds.origin.x = (size.width - bounds.width) / 2 }
        if bounds.height > size.height { bounds.origin.y = (size.height - bounds.height) / 2 }
        return bounds
    }
}
