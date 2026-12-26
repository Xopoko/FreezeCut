import AppKit

/// Covers every frozen display with a panel and waits for one choice.
@MainActor
final class RegionSelector {
    private(set) var state: SelectionState
    private var panels: [SelectionPanel] = []
    private var continuation: CheckedContinuation<SelectionState.Choice, any Error>?
    private var screenObserver: (any NSObjectProtocol)?

    init(desktop: FrozenDesktop, windows: [CGRect]) {
        state = SelectionState(desktop: desktop, windows: windows)
    }

    func choose() async throws -> SelectionState.Choice {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            show()
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    func hover(_ point: CGPoint?) {
        state.hover(point)
        refresh()
    }

    func press(_ point: CGPoint) {
        state.press(point)
        refresh()
    }

    func drag(to point: CGPoint) {
        state.drag(to: point)
        refresh()
    }

    func release(at point: CGPoint) {
        if let choice = state.release(at: point) {
            finish(.success(choice))
        } else {
            refresh()
        }
    }

    private func show() {
        let pointer = Self.pointerLocation
        for display in state.desktop.displays {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == display.id }),
                  CGDisplayBounds(display.id) == display.bounds else {
                finish(.failure(CaptureError.screenUnavailable))
                return
            }
            panels.append(SelectionPanel(display: display, screen: screen, selector: self))
        }
        guard let active = panels.first(where: { $0.overlay.display.bounds.contains(pointer) }) ?? panels.first else {
            finish(.failure(CaptureError.screenUnavailable))
            return
        }

        // Dock and menu bar changes post this too, so only react when the displays themselves change.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelIfDisplaysChanged() }
        }
        hover(pointer)
        panels.forEach { $0.orderFrontRegardless() }
        active.makeKey()
        active.overlay.pointerMoved(to: active.overlay.viewPoint(pointer))
    }

    private func cancelIfDisplaysChanged() {
        let current = Set(NSScreen.screens.compactMap(\.displayID))
        if state.desktop.displays.contains(where: { !current.contains($0.id) || CGDisplayBounds($0.id) != $0.bounds }) {
            cancel()
        }
    }

    private func refresh() {
        guard !panels.isEmpty else { return }
        let area = state.selection
        var measurement: String?
        if state.isDragging, let area, let plan = state.desktop.cropPlan(for: area) {
            measurement = "\(plan.width) × \(plan.height) px"
        }
        // The far edge of the desktop belongs to no display, so fall back to the nearest one.
        let labelled = state.desktop.displayIndex(at: state.cursor)
            ?? state.desktop.displays.firstIndex { $0.bounds.insetBy(dx: -1, dy: -1).contains(state.cursor) }
        for (index, panel) in panels.enumerated() {
            panel.overlay.update(selection: area, isDragging: state.isDragging,
                                 measurement: index == labelled ? measurement : nil)
        }
    }

    private func finish(_ result: Result<SelectionState.Choice, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if !panels.isEmpty { NSCursor.arrow.set() }
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels = []
        continuation.resume(with: result)
    }

    static var pointerLocation: CGPoint {
        CGEvent(source: nil)?.location ?? desktopPoint(NSEvent.mouseLocation)
    }

    /// Converts AppKit's bottom-left screen coordinates to top-left desktop points.
    static func desktopPoint(_ point: NSPoint) -> CGPoint {
        CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
    }
}

/// Takes the keyboard without activating FreezeCut, so the previous app stays in front.
private final class SelectionPanel: NSPanel {
    let overlay: SelectionOverlay

    init(display: FrozenDisplay, screen: NSScreen, selector: RegionSelector) {
        overlay = SelectionOverlay(display: display, topInset: screen.safeAreaInsets.top, selector: selector)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = L("FreezeCut — Select region")
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
        animationBehavior = .none
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        contentView = overlay
        initialFirstResponder = overlay
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class SelectionOverlay: NSView {
    // The overlay sits on arbitrary screen content, so it keeps one dark treatment.
    private static let accent = NSColor(srgbRed: 167 / 255, green: 178 / 255, blue: 1, alpha: 1)
    private static let panelColor = NSColor(srgbRed: 32 / 255, green: 32 / 255, blue: 36 / 255, alpha: 1)
    private static let panelBorder = NSColor(srgbRed: 83 / 255, green: 83 / 255, blue: 91 / 255, alpha: 1)
    private static let panelText = NSColor(srgbRed: 245 / 255, green: 244 / 255, blue: 242 / 255, alpha: 1)

    let display: FrozenDisplay
    private weak var selector: RegionSelector?
    private let canvas = FlippedView()
    private let photo = CALayer()
    private let scrim = CAShapeLayer()
    private let outlineShadow = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let corners = CAShapeLayer()
    private let guideShadow = CAShapeLayer()
    private let guides = CAShapeLayer()
    private let hint = NSStackView()
    private let hintLabel = NSTextField(labelWithString: "")
    private let badge = FlippedView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private(set) lazy var cancelButton = NSButton(title: L("Cancel  ·  Esc"), target: self, action: #selector(cancelSelection))
    private let windowHint = L("Click to capture this window  ·  Drag for a region")
    private let screenHint = L("Click to capture the screen  ·  Drag for a region")

    init(display: FrozenDisplay, topInset: CGFloat, selector: RegionSelector) {
        self.display = display
        self.selector = selector
        super.init(frame: CGRect(origin: .zero, size: display.bounds.size))
        wantsLayer = true
        setUpCanvas()
        setUpHint(topInset: topInset)
        setUpBadge()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                              .mouseEnteredAndExited, .cursorUpdate], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("Select screen region"))
        setAccessibilityHelp(L("Click a window to capture it or click the desktop for the screen. Drag for a region. Press Esc or right-click to cancel."))
        update(selection: nil, isDragging: false, measurement: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Everything except the Cancel button lets the selection through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit.isDescendant(of: cancelButton) ? hit : self
    }

    // MARK: Appearance

    func viewPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - display.bounds.minX, y: point.y - display.bounds.minY)
    }

    func update(selection: CGRect?, isDragging: Bool, measurement: String?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let area = selection.map { $0.offsetBy(dx: -display.bounds.minX, dy: -display.bounds.minY) }
        let visible = area?.intersection(bounds) ?? .null
        let shown = visible.isEmpty ? nil : area

        let dark = CGMutablePath()
        dark.addRect(bounds)
        if shown != nil { dark.addRect(visible) }
        scrim.path = dark
        let border = shown.map { CGPath(rect: $0, transform: nil) }
        outlineShadow.path = border
        outline.path = border
        outline.lineWidth = isDragging ? 1 : 2
        corners.path = shown.flatMap(Self.cornerMarks)

        hint.isHidden = isDragging
        hintLabel.stringValue = shown == nil ? screenHint : windowHint
        if isDragging { moveGuides(to: nil) }

        badge.isHidden = true
        if let measurement, shown != nil {
            badgeLabel.stringValue = measurement
            let text = badgeLabel.intrinsicContentSize
            if let frame = Self.badgeFrame(size: CGSize(width: ceil(text.width) + 18, height: 26), near: visible, in: bounds) {
                badge.frame = frame
                badgeLabel.frame = CGRect(x: 0, y: (26 - text.height) / 2, width: frame.width, height: text.height)
                badge.isHidden = false
            }
        }
    }

    private func isOverCancel(_ point: CGPoint) -> Bool {
        !hint.isHidden && cancelButton.convert(cancelButton.bounds, to: self).contains(point)
    }

    func pointerMoved(to point: CGPoint) {
        let overCancel = isOverCancel(point)
        let inside = bounds.contains(point) && !overCancel
        (overCancel ? NSCursor.arrow : .crosshair).set()
        moveGuides(to: inside ? point : nil)
        selector?.hover(inside ? CGPoint(x: point.x + display.bounds.minX, y: point.y + display.bounds.minY) : nil)
    }

    /// Prefers below the selection, then above it, then beside it.
    static func badgeFrame(size: CGSize, near selection: CGRect, in container: CGRect) -> CGRect? {
        let gap: CGFloat = 8
        let bounds = container.insetBy(dx: gap, dy: gap)
        guard !bounds.isNull, size.width <= bounds.width, size.height <= bounds.height else { return nil }
        let x = min(max(selection.maxX - size.width, bounds.minX), bounds.maxX - size.width)
        if selection.maxY + gap + size.height <= bounds.maxY {
            return CGRect(origin: CGPoint(x: x, y: selection.maxY + gap), size: size)
        }
        if selection.minY - gap - size.height >= bounds.minY {
            return CGRect(origin: CGPoint(x: x, y: selection.minY - gap - size.height), size: size)
        }
        let y = min(max(selection.maxY - size.height - gap, bounds.minY), bounds.maxY - size.height)
        if selection.maxX + gap + size.width <= bounds.maxX {
            return CGRect(origin: CGPoint(x: selection.maxX + gap, y: y), size: size)
        }
        let left = selection.minX - gap - size.width
        return CGRect(origin: CGPoint(x: left >= bounds.minX ? left : x, y: y), size: size)
    }

    private static func cornerMarks(for selection: CGRect) -> CGPath? {
        let length = min(14, selection.width / 4, selection.height / 4)
        guard length >= 3 else { return nil }
        let rect = selection.insetBy(dx: -1, dy: -1)
        let path = CGMutablePath()
        for (x, dx) in [(rect.minX, length), (rect.maxX, -length)] {
            for (y, dy) in [(rect.minY, length), (rect.maxY, -length)] {
                path.addLines(between: [CGPoint(x: x + dx, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: y + dy)])
            }
        }
        return path
    }

    private func moveGuides(to point: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func cross(_ point: CGPoint) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: point.x, y: 0), CGPoint(x: point.x, y: bounds.maxY)])
            path.addLines(between: [CGPoint(x: 0, y: point.y), CGPoint(x: bounds.maxX, y: point.y)])
            return path
        }
        let center = point.map { CGPoint(x: floor($0.x) + 0.5, y: floor($0.y) + 0.5) }
        guides.path = center.map(cross)
        guideShadow.path = center.map { cross(CGPoint(x: $0.x + 1, y: $0.y + 1)) }
    }

    private func setUpCanvas() {
        canvas.wantsLayer = true
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)

        photo.contents = display.image
        photo.contentsGravity = .resize
        photo.isOpaque = true
        scrim.fillRule = .evenOdd
        scrim.fillColor = NSColor(srgbRed: 18 / 255, green: 18 / 255, blue: 22 / 255, alpha: 138 / 255).cgColor
        for (layer, color, width) in [
            (guideShadow, NSColor.black.withAlphaComponent(0.27), 1),
            (guides, Self.panelText.withAlphaComponent(0.44), 1),
            (outlineShadow, NSColor(srgbRed: 16 / 255, green: 16 / 255, blue: 20 / 255, alpha: 0.82), 3),
            (outline, Self.accent, 2),
            (corners, Self.accent, 2),
        ] as [(CAShapeLayer, NSColor, CGFloat)] {
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
        }
        for layer in [photo, scrim, outlineShadow, outline, corners, guideShadow, guides] {
            layer.frame = bounds
            layer.contentsScale = CGFloat(display.image.width) / display.bounds.width
            canvas.layer?.addSublayer(layer)
        }
    }

    private func setUpHint(topInset: CGFloat) {
        let icon = NSImageView(image: NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = Self.accent
        icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        icon.setAccessibilityElement(false)

        hintLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        hintLabel.textColor = Self.panelText
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.bezelStyle = .rounded
        cancelButton.toolTip = L("Press Esc or right-click to cancel")
        cancelButton.setAccessibilityLabel(L("Cancel region selection"))

        for view in [icon, hintLabel, cancelButton] { hint.addArrangedSubview(view) }
        hint.spacing = 8
        hint.setCustomSpacing(14, after: hintLabel)
        hint.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        style(hint, radius: 10)
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hint)
        NSLayoutConstraint.activate([
            hint.heightAnchor.constraint(equalToConstant: 40),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.topAnchor.constraint(equalTo: topAnchor, constant: topInset + 20),
            hint.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16),
        ])
    }

    private func setUpBadge() {
        style(badge, radius: 5)
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = Self.panelText
        badgeLabel.alignment = .center
        badge.addSubview(badgeLabel)
        addSubview(badge)
    }

    private func style(_ view: NSView, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = Self.panelColor.cgColor
        view.layer?.borderColor = Self.panelBorder.cgColor
        view.layer?.borderWidth = 1
        view.layer?.cornerRadius = radius
    }

    // MARK: Input

    private func desktopPoint(_ event: NSEvent) -> CGPoint {
        RegionSelector.desktopPoint(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }

    override func cursorUpdate(with event: NSEvent) {
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        // The key panel owns the keyboard and the cursor, so follow the pointer between displays.
        if selector?.state.isPressed == false { window?.makeKey() }
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        moveGuides(to: nil)
        selector?.hover(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            cancelSelection()
        } else {
            selector?.press(desktopPoint(event))
        }
    }

    override func mouseDragged(with event: NSEvent) { selector?.drag(to: desktopPoint(event)) }

    override func mouseUp(with event: NSEvent) { selector?.release(at: desktopPoint(event)) }

    override func rightMouseDown(with event: NSEvent) { cancelSelection() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            cancelSelection()
        case 36, 76:
            // Return picks whatever is under the pointer, the same as a click.
            if !event.isARepeat, window?.firstResponder === self { activate(at: RegionSelector.pointerLocation) }
        case 48:
            super.keyDown(with: event)
        default:
            break
        }
    }

    override func cancelOperation(_ sender: Any?) { cancelSelection() }

    override func accessibilityPerformPress() -> Bool {
        activate(at: RegionSelector.pointerLocation)
        return true
    }

    override func accessibilityPerformCancel() -> Bool {
        cancelSelection()
        return true
    }

    func activate(at point: CGPoint) {
        guard let selector, !selector.state.isPressed, display.bounds.contains(point) else { return }
        if isOverCancel(viewPoint(point)) {
            cancelSelection()
            return
        }
        selector.press(point)
        selector.release(at: point)
    }

    @objc private func cancelSelection() { selector?.cancel() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
