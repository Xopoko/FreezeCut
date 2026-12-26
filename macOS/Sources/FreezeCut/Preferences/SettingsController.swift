import SwiftUI

/// The settings window. Create a new controller each time the window opens.
@MainActor
final class SettingsController: NSWindowController {
    init(settings: Settings, onSave: @escaping (Settings) throws -> Void) {
        let model = PreferencesModel(settings: settings, onSave: onSave)
        // A changed language applies after a restart, so follow the one in use.
        let locale = Locale(identifier: Languages.current)
        let view = PreferencesView(model: model)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, locale.language.characterDirection == .rightToLeft
                ? .rightToLeft : .leftToRight)
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = L("Settings — FreezeCut")
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.setContentSize(NSSize(width: 500, height: 520))
        window.center()
        super.init(window: window)
        model.onClose = { [weak self] in self?.close() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func showWindow(_ sender: Any?) {
        NSApp.activate()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }
}
