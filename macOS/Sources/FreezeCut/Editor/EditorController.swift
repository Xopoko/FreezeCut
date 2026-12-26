import AppKit
import SwiftUI

@MainActor
final class EditorController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
                              NSToolbarItemValidation, NSMenuItemValidation {
    private let model = EditorModel()
    private let scan = ScanController()
    private let onCapture: (Bool) -> Void
    private let onLibrary: () -> Void
    private let onSettings: () -> Void
    private let onClose: () -> Void
    private var isDiscarding = false

    /// Asks before closing with unsaved marks. Returns true to discard them.
    var confirmDiscard: () -> Bool = {
        let alert = NSAlert()
        alert.messageText = L("Discard your edits?")
        alert.informativeText = L("The markup on this screenshot hasn’t been copied or saved.")
        alert.addButton(withTitle: L("Keep Editing"))
        alert.addButton(withTitle: L("Discard")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    init(onCapture: @escaping (Bool) -> Void, onLibrary: @escaping () -> Void,
         onSettings: @escaping () -> Void, onClose: @escaping () -> Void, language: String = Languages.current) {
        self.onCapture = onCapture
        self.onLibrary = onLibrary
        self.onSettings = onSettings
        self.onClose = onClose
        let window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "FreezeCut"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        let rightToLeft = Locale.Language(identifier: language).characterDirection == .rightToLeft
        let content = NSHostingView(rootView: EditorView(model: model, onCapture: onCapture)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight))
        content.sizingOptions = [.minSize]
        window.contentView = content
        window.setContentSize(NSSize(width: 1180, height: 780))
        window.delegate = self
        window.center()
        model.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The screenshot with every current mark applied.
    var renderedImage: CGImage? { model.history?.image }

    /// True when the marks have changed since the screenshot was opened, copied or saved.
    var hasEdits: Bool { model.history?.hasEdits ?? false }

    /// True while a mark is being drawn. It is not in `renderedImage` yet, so wait before replacing the image or quitting.
    var hasDraft: Bool { model.view.canvas.draft != nil }

    /// Replaces the screenshot, its marks and any mark being drawn. Check `hasDraft` and `hasEdits` first.
    func setImage(_ image: CGImage?) {
        scan.cancel()
        model.setImage(image)
    }

    /// Shows the global shortcuts on the empty page. Pass an empty string for one that is unavailable.
    func setShortcuts(screen: String, region: String) {
        model.screenKeys = screen
        model.regionKeys = region
    }

    private func refresh() {
        guard let window else { return }
        window.isDocumentEdited = hasEdits
        let identifier: NSToolbar.Identifier = renderedImage == nil ? "editor.empty" : "editor"
        if window.toolbar?.identifier != identifier {
            let toolbar = NSToolbar(identifier: identifier)
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            window.toolbar = toolbar
        }
        window.toolbar?.validateVisibleItems()
    }

    // MARK: Actions

    @objc func captureRegion(_ sender: Any?) { if isReady(for: #selector(captureRegion(_:))) { onCapture(true) } }
    @objc func captureScreen(_ sender: Any?) { if isReady(for: #selector(captureScreen(_:))) { onCapture(false) } }
    @objc func openLibrary(_ sender: Any?) { onLibrary() }
    @objc func openSettings(_ sender: Any?) { onSettings() }
    @objc func undo(_ sender: Any?) { if isReady(for: #selector(undo(_:))) { model.undo() } }
    @objc func redo(_ sender: Any?) { if isReady(for: #selector(redo(_:))) { model.redo() } }

    /// Actions can arrive without menu or toolbar validation, so each one checks again.
    private func isReady(for action: Selector) -> Bool {
        if canPerform(action) { return true }
        NSSound.beep()
        return false
    }

    @objc func scanText(_ sender: Any?) {
        guard isReady(for: #selector(scanText(_:))), let history = model.history, let window else { return }
        // Recognition can read solid blocks as punctuation.
        scan.begin(history.image, in: window, excluding: history.redactedAreas)
    }

    @objc func copy(_ sender: Any?) {
        guard isReady(for: #selector(copy(_:))), let renderedImage else { return }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        ImageActions.copy(renderedImage)
        guard pasteboard.changeCount != before, pasteboard.availableType(from: [.png]) != nil else { return }
        model.markClean()
        model.flash(L("Copied to clipboard"))
    }

    @objc func saveDocument(_ sender: Any?) {
        guard isReady(for: #selector(saveDocument(_:))), let renderedImage, ImageActions.save(renderedImage, in: window) else { return }
        model.markClean()
        model.flash(L("Screenshot saved"))
    }

    /// A text scan sheet handles its own commands, even though menu actions can still reach this window.
    /// Nothing may export, replace or rewind the image while a mark is being drawn.
    func canPerform(_ action: Selector?) -> Bool {
        guard window?.attachedSheet == nil else { return false }
        if hasDraft, action != #selector(openLibrary(_:)), action != #selector(openSettings(_:)) { return false }
        return switch action {
        case #selector(undo(_:)): model.history?.canUndo ?? false
        case #selector(redo(_:)): model.history?.canRedo ?? false
        case #selector(copy(_:)), #selector(saveDocument(_:)), #selector(scanText(_:)): renderedImage != nil
        default: true
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { canPerform(item.action) }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { canPerform(item.action) }

    // MARK: Keyboard

    /// Tools use single keys that work with any keyboard layout.
    func handleKey(_ event: NSEvent) -> Bool {
        guard renderedImage != nil, window?.attachedSheet == nil,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        let canvas = model.view.canvas
        switch event.keyCode {
        case 53: canvas.cancel() // Escape
        case 49: canvas.isPanning = true // Space
        default:
            if handleZoomKey(event) { return true }
            let letter = Self.letter(event)
            if letter == "t" {
                scanText(nil)
            } else if let tool = MarkupTool.allCases.first(where: { $0.key == letter }) {
                model.style.tool = tool
            } else {
                return false
            }
        }
        return true
    }

    /// Works with or without Command.
    private func handleZoomKey(_ event: NSEvent) -> Bool {
        switch (event.keyCode, event.characters) {
        case (29, _), (82, _): model.view.fit() // 0
        case (18, _), (83, _): model.view.setZoom(1) // 1
        case (_, "+"), (_, "="): model.stepZoom(1)
        case (_, "-"), (_, "−"): model.stepZoom(-1)
        default: return false
        }
        return true
    }

    func handleKeyUp(_ event: NSEvent) -> Bool {
        guard event.keyCode == 49, model.view.canvas.isPanning else { return false }
        model.view.canvas.isPanning = false
        return true
    }

    /// Covers the standard commands when the app has no matching menu item.
    func handleCommand(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard renderedImage != nil, window?.attachedSheet == nil, modifiers.contains(.command) else { return false }
        if modifiers.isDisjoint(with: [.option, .control]), handleZoomKey(event) { return true }
        let action: Selector
        switch (Self.letter(event), modifiers) {
        case ("z", [.command]): action = #selector(undo(_:))
        case ("z", [.command, .shift]): action = #selector(redo(_:))
        case ("c", [.command]): action = #selector(copy(_:))
        case ("s", [.command]): action = #selector(saveDocument(_:))
        default: return false
        }
        guard canPerform(action) else { return false }
        perform(action, with: nil)
        return true
    }

    /// Layouts such as Russian produce Latin letters while Command is down.
    private static func letter(_ event: NSEvent) -> Character? {
        let typed = [event.charactersIgnoringModifiers, event.characters(byApplyingModifiers: .command)]
        return typed.compactMap { $0?.lowercased().first }.first { ("a"..."z").contains($0) }
    }

    // MARK: Window

    func windowDidResignKey(_ notification: Notification) { model.view.canvas.isPanning = false }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !hasDraft else {
            NSSound.beep()
            return false
        }
        guard hasEdits else { return true }
        isDiscarding = confirmDiscard()
        return isDiscarding
    }

    func windowWillClose(_ notification: Notification) {
        scan.cancel()
        model.view.canvas.finishDraft()
        model.view.canvas.cancel()
        model.hideMessage()
        // The app may upload the image here. Keep the marks until then so a redaction is never lost.
        onClose()
        if isDiscarding {
            isDiscarding = false
            model.setImage(model.history?.source)
        }
    }

    // MARK: Toolbar

    private enum Item: String {
        case region, screen, library, undo, redo, scan, copy, save, settings

        var identifier: NSToolbarItem.Identifier { .init(rawValue) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let settings = Item.settings.identifier
        guard toolbar.identifier == "editor" else { return [.flexibleSpace, Item.library.identifier, settings] }
        return [Item.region, .screen, .library].map(\.identifier) + [.flexibleSpace]
            + [Item.undo, .redo].map(\.identifier) + [.space]
            + [Item.scan, .copy, .save].map(\.identifier) + [.space, settings]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let kind = Item(rawValue: identifier.rawValue) else { return nil }
        let (label, help, symbol, action): (String, String, String, Selector) = switch kind {
        case .region: (L("Region"), L("Capture a region or window"), "viewfinder", #selector(captureRegion(_:)))
        case .screen: (L("Screen"), L("Capture the screen"), "display", #selector(captureScreen(_:)))
        case .library: (L("Library"), L("Browse screenshots"), "photo.on.rectangle", #selector(openLibrary(_:)))
        case .undo: (L("Undo"), L("Undo") + "  ·  ⌘Z", "arrow.uturn.backward", #selector(undo(_:)))
        case .redo: (L("Redo"), L("Redo") + "  ·  ⇧⌘Z", "arrow.uturn.forward", #selector(redo(_:)))
        case .scan: (L("Scan text"), L("Scan text  ·  T"), "text.viewfinder", #selector(scanText(_:)))
        case .copy: (L("Copy"), L("Copy to clipboard") + "  ·  ⌘C", "doc.on.doc", #selector(copy(_:)))
        case .save: (L("Save"), L("Save as PNG") + "  ·  ⌘S", "square.and.arrow.down", #selector(saveDocument(_:)))
        case .settings: (L("Settings"), L("Settings"), "gearshape", #selector(openSettings(_:)))
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.toolTip = help
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.isBordered = true
        item.target = self
        item.action = action
        return item
    }
}

/// Routes keys and the Edit menu to the editor. NSWindow would otherwise answer Undo and Redo itself.
final class EditorWindow: NSWindow {
    private var editor: EditorController? { windowController as? EditorController }

    override func keyDown(with event: NSEvent) {
        if editor?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if editor?.handleKeyUp(event) != true { super.keyUp(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || editor?.handleCommand(event) == true
    }

    @objc func undo(_ sender: Any?) { editor?.undo(sender) }
    @objc func redo(_ sender: Any?) { editor?.redo(sender) }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)), #selector(redo(_:)): editor?.canPerform(item.action) ?? false
        default: super.validateMenuItem(item)
        }
    }
}
