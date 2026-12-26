import AppKit

/// Click anywhere to edit, or drag the thumbnail to share the full-resolution PNG.
@MainActor
final class NotificationCard: NSView, NSDraggingSource {
    var onEdit: () -> Void = {}
    var onCopy: () -> Void = {}
    var onSave: () -> Void = {}
    var onDismiss: () -> Void = {}
    /// Called when the pointer leaves or a drag ends.
    var onRelease: () -> Void = {}

    private(set) var isDragging = false
    let thumbnail: ThumbnailView

    private let png: Data
    private let drops: DropFiles
    private let capturedAt = Date.now
    private let title = NSTextField(labelWithString: "")
    private let details: NSTextField
    private var copyButton: CardButton!
    private var hovered = false { didSet { needsDisplay = true } }

    private var press: NSPoint?
    private var dragged = false
    /// Keeps the source window alive if the notification closes during a drag.
    private var dragWindow: NSWindow?

    init(image: CGImage, png: Data, copied: Bool, drops: DropFiles) {
        self.png = png
        self.drops = drops
        thumbnail = ThumbnailView(image)
        details = NSTextField(labelWithString: L("%1 × %2 px  ·  Click to edit",
                                                String(image.width), String(image.height)))
        super.init(frame: .zero)

        copyButton = CardButton(L("Copy"), symbol: "doc.on.doc") { [weak self] in self?.onCopy() }
        let save = CardButton(L("Save…"), symbol: "square.and.arrow.down") { [weak self] in self?.onSave() }
        let close = CardButton(L("Dismiss"), symbol: "xmark") { [weak self] in self?.onDismiss() }
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = L("Dismiss")

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        details.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        details.textColor = .secondaryLabelColor
        thumbnail.onPress = { [weak self] in self?.onEdit() }
        setTitle(copied ? L("Screenshot copied") : L("Screenshot captured"))

        for view in [thumbnail, title, close, details, copyButton!, save] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            thumbnail.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            thumbnail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            thumbnail.widthAnchor.constraint(equalToConstant: ThumbnailView.size.width),
            thumbnail.heightAnchor.constraint(equalToConstant: ThumbnailView.size.height),

            title.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 14),
            title.topAnchor.constraint(equalTo: thumbnail.topAnchor, constant: 1),
            close.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            close.widthAnchor.constraint(equalToConstant: 24),
            close.heightAnchor.constraint(equalToConstant: 24),

            details.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            details.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            details.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            copyButton.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            copyButton.bottomAnchor.constraint(equalTo: thumbnail.bottomAnchor),
            save.leadingAnchor.constraint(equalTo: copyButton.trailingAnchor, constant: 8),
            save.centerYAnchor.constraint(equalTo: copyButton.centerYAnchor),
            save.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Screenshot"))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                             .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func showCopied() {
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        setTitle(L("Copied to clipboard"))
    }

    private func setTitle(_ text: String) {
        title.stringValue = text
        thumbnail.setAccessibilityHelp("\(text). \(details.stringValue)")
    }

    override func draw(_ dirtyRect: NSRect) {
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        (hovered ? NSColor.controlAccentColor : .separatorColor).setStroke()
        border.stroke()
    }

    // MARK: Pointer

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Labels and the thumbnail belong to the card; only buttons handle their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }

    override func mouseMoved(with event: NSEvent) {
        (thumbnail.frame.contains(location(event)) ? NSCursor.openHand : .arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        NSCursor.arrow.set()
        onRelease()
    }

    override func mouseDown(with event: NSEvent) {
        endPress()
        press = location(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, !dragged, thumbnail.frame.contains(press) else { return }
        let point = location(event)
        let offset = NSSize(width: point.x - press.x, height: point.y - press.y)
        guard hypot(offset.width, offset.height) >= 4 else { return }
        dragged = true
        startDrag(with: event, offset: offset)
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = press != nil && !dragged && bounds.contains(location(event))
        endPress()
        if clicked { onEdit() }
    }

    private func location(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    private func endPress() {
        press = nil
        dragged = false
    }

    // MARK: Drag

    private func startDrag(with event: NSEvent, offset: NSSize) {
        guard let window, window.isVisible else { return }
        do {
            let file = try drops.write(png, capturedAt: capturedAt)
            let item = NSDraggingItem(pasteboardWriter: DroppedScreenshot(file: file))
            let frame = thumbnail.convert(thumbnail.imageFrame, to: self)
                .offsetBy(dx: offset.width, dy: offset.height)
            item.setDraggingFrame(frame, contents: thumbnail.image)
            isDragging = true
            dragWindow = window
            beginDraggingSession(with: [item], event: event, source: self)
        } catch {
            endPress()
            showError(L("Could not save screenshot") + "\n" + error.localizedDescription)
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Some destinations report no operation even after accepting the file, so always keep it for a while.
        Task.detached(priority: .utility) { [drops] in
            try? await Task.sleep(for: .seconds(DropFiles.lifetime + 1))
            drops.removeExpired()
        }
        endPress()
        isDragging = false
        onRelease()
        dragWindow = nil
    }
}

/// A downscaled preview that acts as the Edit button for assistive technologies.
@MainActor
final class ThumbnailView: NSView {
    static let size = NSSize(width: 112, height: 84)

    var onPress: () -> Void = {}
    let image: NSImage

    init(_ source: CGImage) {
        image = Self.preview(source)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Edit screenshot"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }

    var imageFrame: NSRect {
        NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
               width: image.size.width, height: image.size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip()
        NSColor.quaternaryLabelColor.setFill()
        bounds.fill()
        image.draw(in: imageFrame)
    }

    /// Fits the preview area without enlarging small captures.
    static func fittedSize(width: Int, height: Int) -> NSSize {
        let width = CGFloat(width), height = CGFloat(height)
        let scale = min(1, size.width / width, size.height / height)
        return NSSize(width: max(1, width * scale), height: max(1, height * scale))
    }

    private static func preview(_ source: CGImage) -> NSImage {
        let size = fittedSize(width: source.width, height: source.height)
        let pixels = CGRect(x: 0, y: 0, width: (size.width * 2).rounded(), height: (size.height * 2).rounded())
        let space = source.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(source, in: pixels)
        return NSImage(cgImage: context?.makeImage() ?? source, size: size)
    }
}

/// Works on the first click even though the notification never becomes key.
@MainActor
private final class CardButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(_ title: String, symbol: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.handler = handler
        self.title = title
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        imagePosition = .imageLeading
        bezelStyle = .push
        setAccessibilityLabel(title)
        target = self
        action = #selector(run)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func run() { handler() }
}
