import AppKit

/// Shows the image in pixel coordinates with selectable words on top.
/// Zoom comes from the enclosing scroll view, so highlights never become part of the image.
@MainActor
final class ScanTextView: NSView, NSUserInterfaceValidations {
    var onSelectionChange: () -> Void = {}
    var onCopy: (_ all: Bool) -> Void = { _ in }

    var page = TextScan.Page() {
        didSet {
            anchor = nil
            focus = nil
            selectionChanged()
            window?.invalidateCursorRects(for: self)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
    private(set) var selection: ClosedRange<Int>?
    private let overlay = Highlights()
    private var anchor: Int?
    private var focus: Int?
    private var press: CGPoint?

    init(image: CGImage) {
        super.init(frame: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let picture = NSView(frame: bounds)
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        picture.layer = layer
        picture.wantsLayer = true
        overlay.frame = bounds
        overlay.owner = self
        for view in [picture, overlay] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(L("Recognized text"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Screen points per image pixel.
    private var scale: CGFloat { enclosingScrollView?.magnification ?? 1 }

    func text(all: Bool) -> String {
        if all { return page.string }
        return selection.map(page.text(in:)) ?? ""
    }

    func refreshHighlights() { overlay.needsDisplay = true }

    // MARK: Selection

    func select(from anchor: Int?, to focus: Int?) {
        self.anchor = anchor
        self.focus = focus
        selectionChanged()
    }

    private func selectionChanged() {
        var value: ClosedRange<Int>?
        if let anchor, let focus { value = min(anchor, focus)...max(anchor, focus) }
        overlay.needsDisplay = true
        guard value != selection else { return }
        selection = value
        onSelectionChange()
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    override func resetCursorRects() {
        if !page.words.isEmpty { addCursorRect(visibleRect, cursor: .iBeam) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !page.words.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        press = point
        let word = page.word(near: point, scale: scale, dragging: false)
        if event.modifierFlags.contains(.shift), let anchor {
            select(from: anchor, to: page.word(near: point, scale: scale, dragging: true))
        } else if event.clickCount > 1, let word {
            let line = page.lines[page.line(of: word)]
            select(from: line.lowerBound, to: line.upperBound - 1)
        } else {
            select(from: word, to: word)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        autoscroll(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if anchor == nil {
            guard hypot(point.x - press.x, point.y - press.y) * scale >= 4 else { return }
            // A drag that starts on empty space selects from the first word it crosses.
            let crossed = CGRect(x: min(press.x, point.x), y: min(press.y, point.y),
                                 width: abs(point.x - press.x), height: abs(point.y - press.y))
                .insetBy(dx: -1 / scale, dy: -1 / scale)
            anchor = page.word(near: press, scale: scale, dragging: true, crossing: crossed)
        }
        if anchor != nil { select(from: anchor, to: page.word(near: point, scale: scale, dragging: true)) }
    }

    override func mouseUp(with event: NSEvent) { press = nil }

    override func keyDown(with event: NSEvent) {
        let last = page.words.count - 1
        guard last >= 0, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              let key = event.specialKey, [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key)
        else { return super.keyDown(with: event) }
        let target: Int
        if let focus {
            target = switch key {
            case .leftArrow: max(0, focus - 1)
            case .rightArrow: min(last, focus + 1)
            case .upArrow: page.word(from: focus, movingLines: -1)
            default: page.word(from: focus, movingLines: 1)
            }
        } else {
            target = 0
        }
        select(from: event.modifierFlags.contains(.shift) ? anchor ?? target : target, to: target)
        scrollToVisible(page.words[target].bounds.insetBy(dx: -24 / scale, dy: -24 / scale))
    }

    // MARK: Commands

    @objc func copy(_ sender: Any?) { onCopy(false) }
    @objc private func copyAll(_ sender: Any?) { onCopy(true) }

    override func selectAll(_ sender: Any?) {
        if !page.words.isEmpty { select(from: 0, to: page.words.count - 1) }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? selection != nil : !page.words.isEmpty
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !page.words.isEmpty else { return nil }
        let menu = NSMenu()
        for (title, action) in [("Copy selection", #selector(copy(_:))), ("Copy all text", #selector(copyAll(_:)))] {
            menu.addItem(withTitle: L(title), action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    // MARK: Accessibility

    override func accessibilityValue() -> Any? { page.string }
    override func accessibilityNumberOfCharacters() -> Int { page.string.utf16.count }
    override func accessibilitySelectedText() -> String? { text(all: false) }
    override func accessibilitySelectedTextRange() -> NSRange { selection.map(page.range(of:)) ?? NSRange() }
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        let words = page.words(in: range)
        select(from: words?.lowerBound, to: words?.upperBound)
    }
    override func accessibilityVisibleCharacterRange() -> NSRange {
        NSRange(location: 0, length: page.string.utf16.count)
    }
    override func accessibilityString(for range: NSRange) -> String? {
        NSMaxRange(range) <= page.string.utf16.count ? (page.string as NSString).substring(with: range) : nil
    }
    override func accessibilityLine(for index: Int) -> Int {
        page.ranges.lastIndex { $0.location <= index }.map(page.line(of:)) ?? 0
    }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        guard page.lines.indices.contains(line) else { return NSRange(location: NSNotFound, length: 0) }
        return page.range(of: page.lines[line].lowerBound...(page.lines[line].upperBound - 1))
    }
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let window, let words = page.words(in: range) else { return .zero }
        let box = page.words[words].dropFirst().reduce(page.words[words.lowerBound].bounds) { $0.union($1.bounds) }
        return window.convertToScreen(convert(box, to: nil))
    }

    // MARK: Drawing

    private final class Highlights: NSView {
        weak var owner: ScanTextView?
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            guard let owner else { return }
            let unit = 1 / owner.scale
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let ink = NSColor(srgbRed: 84 / 255, green: 125 / 255, blue: 1, alpha: 1)
            for (box, selected) in owner.page.highlights(selection: owner.selection) {
                let box = box.insetBy(dx: -2 * unit, dy: -2 * unit)
                guard box.insetBy(dx: -unit, dy: -unit).intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: box, xRadius: 3 * unit, yRadius: 3 * unit)
                path.lineWidth = (contrast ? 2 : 1) * unit
                ink.withAlphaComponent(selected ? 0.46 : 0.12).setFill()
                ink.withAlphaComponent(selected || contrast ? 0.98 : 0.52).setStroke()
                path.fill()
                path.stroke()
            }
        }
    }
}
