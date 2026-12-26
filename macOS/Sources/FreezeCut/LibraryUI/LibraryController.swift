import SwiftUI

@MainActor
final class LibraryController: NSWindowController, NSWindowDelegate {
    private let source: LibrarySource
    private let model: LibraryModel
    private let scan = ScanController()

    init(source: LibrarySource, onSettings: @escaping () -> Void) {
        self.source = source
        model = LibraryModel(
            list: { try await source.list(shared: $0, cursor: $1) },
            image: { try await source.image(shared: $0, id: $1, thumbnail: $2) })
        let window = LibraryWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: true)
        super.init(window: window)

        let locale = Locale(identifier: Languages.current)
        model.rightToLeft = locale.language.characterDirection == .rightToLeft
        model.setHasShared(source.hasShared)
        let hosting = NSHostingController(rootView: LibraryView(model: model, onSettings: onSettings)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, model.rightToLeft ? .rightToLeft : .leftToRight))
        hosting.sceneBridgingOptions = [.title, .toolbars]
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.title = L("Library")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 980, height: 700))
        window.center()
        window.delegate = self
        window.onKey = { [model] in model.handle($0) }

        model.onCopy = { ImageActions.copy($0) }
        model.onSave = { [weak window] in ImageActions.save($0, in: window) }
        model.onScan = { [scan, weak window] in if let window { scan.begin($0, in: window) } }
        model.onCancelScan = { [scan] in scan.cancel() }
        model.onClose = { [weak window] in window?.performClose(nil) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Call after a capture is stored or the library settings change. A hidden window refreshes when shown.
    func reload() {
        model.setHasShared(source.hasShared)
        model.invalidate()
        if window?.isVisible == true { model.refreshIfNeeded() }
    }

    /// Call after the source points at another shared library, so nothing from the previous one stays on screen.
    func resetSource() {
        model.resetShared()
        reload()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        model.refreshIfNeeded()
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refreshIfNeeded() }

    func windowWillClose(_ notification: Notification) {
        scan.cancel()
        model.invalidate()
    }
}

/// Handles the keys that no view, such as the text scan overlay, wanted first.
private final class LibraryWindow: NSWindow {
    var onKey: (LibraryKey) -> Bool = { _ in false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard Self.modifiers(event) == .command else { return false }
        switch Self.latin(event) {
        case "c": return onKey(.copy)
        case "s": return onKey(.save)
        case "r": return onKey(.refresh)
        default: return false
        }
    }

    override func keyDown(with event: NSEvent) {
        if let key = key(event), onKey(key) { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) { _ = onKey(.escape) }

    private func key(_ event: NSEvent) -> LibraryKey? {
        guard Self.modifiers(event).isEmpty else { return nil }
        switch event.specialKey {
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .upArrow: return .up
        case .downArrow: return .down
        case .home: return .home
        case .end: return .end
        case .carriageReturn, .enter: return .open
        default: break
        }
        if event.keyCode == 53 { return .escape }
        switch event.characters {
        case "0": return .fit
        case "1": return .actual
        default: return Self.latin(event) == "t" ? .scan : nil
        }
    }

    private static func modifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection([.command, .option, .control, .shift])
    }

    /// Cyrillic, Greek and other layouts switch to Latin letters while Command is held.
    private static func latin(_ event: NSEvent) -> String? {
        event.characters(byApplyingModifiers: .command)?.lowercased()
    }
}
