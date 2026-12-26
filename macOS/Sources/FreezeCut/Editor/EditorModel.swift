import AppKit
import Observation

@MainActor @Observable
final class EditorModel {
    static let colors: [(name: String, rgb: UInt32)] = [
        ("Red", 0xff5373), ("Orange", 0xff9e4b), ("Yellow", 0xffdb6a), ("Green", 0x60d9a2),
        ("Blue", 0x6db6ff), ("Purple", 0xb58aff), ("White", 0xffffff), ("Black", 0x111420)
    ]
    static let widths: [CGFloat] = [2, 4, 6, 10, 16]

    /// The tool, color and stroke width for the next mark.
    var style = Markup(tool: .arrow, color: colors[0].rgb, width: 6, points: []) {
        didSet { view.canvas.style = style }
    }
    private(set) var pixelSize: CGSize?
    private(set) var zoom: CGFloat = 1
    private(set) var isFit = true
    private(set) var message: String?
    var regionKeys = ""
    var screenKeys = ""

    @ObservationIgnored let view = MarkupScrollView()
    @ObservationIgnored private(set) var history: MarkupHistory?
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var messageTimer: Task<Void, Never>?

    init() {
        view.canvas.style = style
        view.canvas.onCommit = { [weak self] in self?.add($0) }
        view.canvas.onDraftChange = { [weak self] in self?.onChange() }
        view.onZoom = { [weak self] in
            guard let self else { return }
            // Layout can report a zoom that has not changed.
            if zoom != view.zoom { zoom = view.zoom }
            if isFit != view.isFit { isFit = view.isFit }
        }
    }

    func setImage(_ image: CGImage?) {
        view.canvas.cancel()
        history = image.map { MarkupHistory($0) }
        pixelSize = image.map { CGSize(width: $0.width, height: $0.height) }
        hideMessage()
        view.show(image)
        onChange()
    }

    func add(_ mark: Markup) {
        guard let history else { return }
        if !history.add(mark) { NSSound.beep() }
        refresh()
    }

    func undo() {
        history?.undo()
        refresh()
    }

    func redo() {
        history?.redo()
        refresh()
    }

    func markClean() {
        history?.markClean()
        onChange()
    }

    private func refresh() {
        view.canvas.image = history?.image
        onChange()
    }

    func stepZoom(_ direction: Int) {
        view.setZoom(view.zoom * pow(1.25, CGFloat(direction)))
    }

    func toggleFit() {
        if view.isFit, abs(view.zoom - 1) > 0.001 { view.setZoom(1) } else { view.fit() }
    }

    func flash(_ text: String) {
        message = text
        NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        messageTimer?.cancel()
        messageTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled { self?.message = nil }
        }
    }

    func hideMessage() {
        messageTimer?.cancel()
        message = nil
    }
}
