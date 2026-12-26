import AppKit

/// Presents text recognition for an image as a sheet. Used by the editor and the library viewer.
@MainActor
final class ScanController {
    private var sheet: NSWindow?

    init() {}

    /// `excluded` lists pixel rectangles, origin at the top left, whose text must be ignored.
    func begin(_ image: CGImage, in window: NSWindow, excluding excluded: [CGRect] = []) {
        guard sheet == nil, window.attachedSheet == nil else { return }
        let content = ScanViewController(image: image) { try await TextScan.recognize($0, excluding: excluded) }
        let sheet = NSWindow(contentViewController: content)
        sheet.styleMask = [.titled, .resizable]
        sheet.title = L("Scan text")
        sheet.isReleasedWhenClosed = false
        sheet.contentMinSize = ScanViewController.minimumSize
        sheet.setContentSize(ScanViewController.idealSize(for: image, in: window))
        self.sheet = sheet
        window.beginSheet(sheet) { [weak self, weak sheet] _ in
            content.stop()
            if let self, self.sheet === sheet { self.sheet = nil }
        }
        content.scan()
    }

    func cancel() {
        guard let sheet else { return }
        self.sheet = nil
        (sheet.contentViewController as? ScanViewController)?.stop()
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }
}

@MainActor
final class ScanViewController: NSViewController {
    static let minimumSize = CGSize(width: 560, height: 360)

    static func idealSize(for image: CGImage, in window: NSWindow) -> CGSize {
        let parent = window.contentLayoutRect.size
        let screen = window.screen?.visibleFrame.size ?? parent
        let scale = window.backingScaleFactor
        func side(_ image: CGFloat, _ parent: CGFloat, _ screen: CGFloat, _ minimum: CGFloat) -> CGFloat {
            max(minimum, min(image, max(parent - 32, minimum * 1.25), screen - 80))
        }
        return CGSize(width: side(CGFloat(image.width) / scale + 48, parent.width, screen.width, minimumSize.width),
                      height: side(CGFloat(image.height) / scale + 144, parent.height, screen.height, minimumSize.height))
    }

    let textView: ScanTextView
    var pasteboard = NSPasteboard.general
    private(set) var task: Task<Void, Never>?

    private let image: CGImage
    private let recognize: TextScan.Recognizer
    private let scrollView = ScanScrollView()
    private let spinner = NSProgressIndicator()
    private let symbol = NSImageView()
    private let status = NSTextField(labelWithString: "")
    private var retry = NSButton()
    private var zoomButton = NSButton()
    private var copySelection = NSButton()
    private var copyAll = NSButton()
    private var fits = true
    private var shownZoom: CGFloat = 0
    private var statusReset: Task<Void, Never>?

    init(image: CGImage, recognize: @escaping TextScan.Recognizer) {
        self.image = image
        self.recognize = recognize
        textView = ScanTextView(image: image)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Scanning

    func scan() {
        stop()
        loadViewIfNeeded()
        textView.page = TextScan.Page()
        copyAll.isEnabled = false
        show(L("Scanning text…"), busy: true)
        task = Task { [weak self, image, recognize] in
            let result: Result<TextScan.Page, any Error>
            do { result = .success(try await recognize(image)) } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            self?.finish(result)
        }
    }

    func stop() {
        task?.cancel()
        statusReset?.cancel()
    }

    private func finish(_ result: Result<TextScan.Page, any Error>) {
        switch result {
        case .success(let page):
            textView.page = page
            copyAll.isEnabled = !page.words.isEmpty
            if page.words.isEmpty { show(L("No text found"), symbol: "text.viewfinder") } else { showHint() }
        case .failure(let error):
            show((error as? TextScan.Failure ?? .recognition).message, symbol: "exclamationmark.triangle", failed: true)
        }
        announce(status.stringValue)
    }

    private func show(_ text: String, symbol name: String? = nil, busy: Bool = false, failed: Bool = false) {
        statusReset?.cancel()
        status.stringValue = text
        status.toolTip = text
        symbol.image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        symbol.isHidden = name == nil
        retry.isHidden = !failed
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func showHint() { show(L("Click a word or drag to select text"), symbol: "character.cursor.ibeam") }

    private func announce(_ text: String) {
        NSAccessibility.post(element: view.window ?? view, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // MARK: Actions

    func copyText(all: Bool) {
        let text = textView.text(all: all)
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return }
        show(L("Text copied"), symbol: "checkmark")
        announce(status.stringValue)
        statusReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.showHint() }
        }
    }

    @objc private func copySelectedText() { copyText(all: false) }
    @objc private func copyAllText() { copyText(all: true) }
    @objc private func scanAgain() { scan() }

    @objc private func done() {
        stop()
        guard let sheet = view.window else { return }
        sheet.sheetParent?.endSheet(sheet)
    }

    override func cancelOperation(_ sender: Any?) { done() }

    // MARK: Zoom

    /// Image pixels per screen pixel, so 1 is actual size on every display.
    private var zoom: CGFloat { scrollView.magnification * backingScale }
    private var backingScale: CGFloat { view.window?.backingScaleFactor ?? 1 }

    private func setZoom(_ value: CGFloat, at point: CGPoint? = nil) {
        fits = false
        let visible = scrollView.documentVisibleRect
        scrollView.setMagnification(min(max(value, 0.025), 8) / backingScale,
                                    centeredAt: point ?? CGPoint(x: visible.midX, y: visible.midY))
        zoomChanged()
    }

    private func fit() {
        fits = true
        let available = scrollView.bounds.insetBy(dx: 16, dy: 16).size
        guard available.width > 0, available.height > 0 else { return }
        let value = min(1 / backingScale, available.width / textView.frame.width, available.height / textView.frame.height)
        if abs(scrollView.magnification - value) > 0.0001 { scrollView.magnification = value }
        zoomChanged()
    }

    private func zoomChanged() {
        guard shownZoom != zoom else { return }
        shownZoom = zoom
        textView.refreshHighlights()
        updateZoomButton()
    }

    private func updateZoomButton() {
        zoomButton.title = "\(Int((zoom * 100).rounded()))%"
        zoomButton.toolTip = fits ? L("Fitted to the window. Click for actual size  ·  1")
            : L("Click to fit the window  ·  0")
    }

    @objc private func zoomIn() { setZoom(zoom * 1.25) }
    @objc private func zoomOut() { setZoom(zoom / 1.25) }
    @objc private func toggleFit() {
        if fits, abs(zoom - 1) > 0.001 { setZoom(1) } else { fit() }
        updateZoomButton()
    }

    /// Handles zoom keys with or without Command.
    fileprivate func handleZoomKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.control, .option]) else { return false }
        switch event.characters {
        case "+", "=": zoomIn()
        case "-": zoomOut()
        case "0": fit()
        case "1": setZoom(1)
        default: return false
        }
        updateZoomButton()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if !handleZoomKey(event) { super.keyDown(with: event) }
    }

    // MARK: Layout

    override func loadView() {
        let root = ScanRootView()
        root.controller = self
        root.setFrameSize(Self.minimumSize)
        view = root

        scrollView.contentView = CenteringClipView()
        scrollView.documentView = textView
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .underPageBackgroundColor
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        // Leave room for every zoom level on 1x and 2x displays.
        scrollView.minMagnification = 0.01
        scrollView.maxMagnification = 8
        scrollView.onZoom = { [weak self] factor, point in
            guard let self else { return }
            setZoom(zoom * factor, at: point)
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pinched), name: NSScrollView.willStartLiveMagnifyNotification,
                           object: scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                           object: scrollView.contentView)

        textView.onSelectionChange = { [weak self] in
            guard let self else { return }
            copySelection.isEnabled = textView.selection != nil
        }
        textView.onCopy = { [weak self] in self?.copyText(all: $0) }

        spinner.style = .spinning
        spinner.controlSize = .small
        symbol.contentTintColor = .secondaryLabelColor
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retry = button("Try again", #selector(scanAgain))
        retry.controlSize = .small
        zoomButton = NSButton(title: "100%", target: self, action: #selector(toggleFit))
        zoomButton.isBordered = false
        zoomButton.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        zoomButton.widthAnchor.constraint(equalToConstant: 52).isActive = true
        zoomButton.setAccessibilityLabel(L("Zoom"))
        copySelection = button("Copy selection", #selector(copySelectedText), tip: "Copy selected text")
        copySelection.keyEquivalent = "c"
        copySelection.keyEquivalentModifierMask = .command
        copyAll = button("Copy all text", #selector(copyAllText), tip: "Copy all recognized text")
        copySelection.isEnabled = false
        copyAll.isEnabled = false
        let done = button("Done", #selector(done), tip: "Exit text scan  ·  Esc")
        done.keyEquivalent = "\r"

        let header = bar([spinner, symbol, status, retry], [
            icon("minus.magnifyingglass", "Zoom out", #selector(zoomOut)), zoomButton,
            icon("plus.magnifyingglass", "Zoom in", #selector(zoomIn)),
        ])
        let footer = bar([copySelection, copyAll], [done])
        let stack = NSStackView(views: [header, separator(), scrollView, separator(), footer])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            footer.heightAnchor.constraint(equalToConstant: 52),
        ] + stack.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if fits { fit() }
    }

    @objc private func pinched() {
        fits = false
        updateZoomButton()
    }

    @objc private func scrolled() { zoomChanged() }

    private func button(_ title: String, _ action: Selector, tip: String? = nil) -> NSButton {
        let button = NSButton(title: L(title), target: self, action: action)
        button.toolTip = tip.map { L($0) }
        return button
    }

    private func icon(_ name: String, _ title: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: L(title)) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.toolTip = L(title)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func bar(_ leading: [NSView], _ trailing: [NSView]) -> NSStackView {
        let bar = NSStackView()
        bar.setViews(leading, in: .leading)
        bar.setViews(trailing, in: .trailing)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        return bar
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }
}

/// Claims shortcuts before the main menu, which would otherwise act on the window behind the sheet.
private final class ScanRootView: NSView {
    weak var controller: ScanViewController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard let controller, event.modifierFlags.contains(.command),
              event.modifierFlags.isDisjoint(with: [.control, .option]) else { return false }
        switch event.characters {
        case "a": controller.textView.selectAll(nil)
        case "c": break
        default: return controller.handleZoomKey(event)
        }
        return true
    }
}

private final class ScanScrollView: NSScrollView {
    var onZoom: (_ factor: CGFloat, _ point: CGPoint) -> Void = { _, _ in }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let documentView else { return super.scrollWheel(with: event) }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.1)
        if delta != 0 { onZoom(exp(min(max(delta, -0.5), 0.5)), documentView.convert(event.locationInWindow, from: nil)) }
    }
}

/// Keeps an image smaller than the viewport in the middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = document.midX - rect.width / 2 }
        if rect.height > document.height { rect.origin.y = document.midY - rect.height / 2 }
        return rect
    }
}
