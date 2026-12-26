import SwiftUI

/// The settings window. Create a new controller each time the window opens.
@MainActor
final class SettingsController: NSWindowController, NSWindowDelegate {
    private let model: PreferencesModel

    init(settings: Settings, onSave: @escaping (Settings) throws -> Void) {
        model = PreferencesModel(settings: settings, services: .live(onSave: onSave))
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
        let available = (NSScreen.main?.visibleFrame.height ?? 800) - 80
        window.setContentSize(NSSize(width: 600, height: min(720, max(420, available))))
        window.center()
        super.init(window: window)
        window.delegate = self
        model.onClose = { [weak self] in self?.close() }
        model.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func showWindow(_ sender: Any?) {
        NSApp.activate()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The user may be returning from installing or connecting Tailscale.
        if model.usesTailscale { model.refreshTailscale() }
    }

    func windowWillClose(_ notification: Notification) { model.cancel() }
}
