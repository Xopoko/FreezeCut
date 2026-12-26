import AppKit

@MainActor
final class Menus: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status = NSMenuItem()
    private let region = NSMenuItem(title: L("Capture Region"), action: nil, keyEquivalent: "")
    private let screen = NSMenuItem(title: L("Capture Screen"), action: nil, keyEquivalent: "1")
    private weak var app: Application?

    init(app: Application) {
        self.app = app
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        for (command, icon, action) in [(region, "viewfinder", #selector(captureRegion)),
                                         (screen, "rectangle.inset.filled", #selector(captureFull))] {
            command.target = self
            command.action = action
            command.image = symbol(icon)
            command.keyEquivalentModifierMask = [.command, .option, .shift]
            menu.addItem(command)
        }
        menu.addItem(.separator())
        menu.addItem(button("Open FreezeCut", "pencil.and.outline", #selector(editor)))
        menu.addItem(button("Library", "photo.stack", #selector(library)))
        menu.addItem(button("Settings…", "gearshape", #selector(settings), ","))
        status.isHidden = true
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(button("Welcome Guide…", "book", #selector(welcome)))
        menu.addItem(button("Privacy Policy", "hand.raised", #selector(privacy)))
        menu.addItem(button("Open Source Licenses…", "doc.text", #selector(license)))
        menu.addItem(.separator())
        menu.addItem(button("Quit FreezeCut", "power", #selector(quit), "q"))
        item.button?.image = symbol("camera.viewfinder")
        item.button?.toolTip = "FreezeCut"
        item.button?.setAccessibilityLabel("FreezeCut")
        item.menu = menu
        installMainMenu()
    }

    private func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    private func button(_ key: String, _ icon: String, _ action: Selector, _ shortcut: String = "") -> NSMenuItem {
        let button = NSMenuItem(title: L(key), action: action, keyEquivalent: shortcut)
        button.image = symbol(icon)
        button.target = self
        return button
    }

    func update(systemRegion: Bool) {
        region.keyEquivalent = systemRegion ? "5" : "2"
        region.keyEquivalentModifierMask = systemRegion ? [.command, .shift] : [.command, .option, .shift]
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard let app else { return }
        let message = app.statusMessage
        status.isHidden = message == nil
        status.title = message ?? ""
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }

    /// Accessory apps still need a responder menu for standard shortcuts in text fields.
    private func installMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu(title: "FreezeCut")
        appMenu.addItem(button("Settings…", "gearshape", #selector(settings), ","))
        appMenu.addItem(button("Quit FreezeCut", "power", #selector(quit), "q"))
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
                                     ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
                                     ("Close", "performClose:", "w")] {
            edit.addItem(withTitle: L(title), action: NSSelectorFromString(action), keyEquivalent: key)
        }
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }

    @objc private func editor() { app?.open(.editor) }
    @objc private func library() { app?.open(.library) }
    @objc private func settings() { app?.open(.settings) }
    @objc private func welcome() { app?.open(.welcome) }
    @objc private func captureRegion() { app?.beginCapture(region: true) }
    @objc private func captureFull() { app?.beginCapture(region: false) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func privacy() {
        if let url = URL(string: "https://github.com/Xopoko/FreezeCut/blob/main/PRIVACY.md") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func license() {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let alert = NSAlert()
        alert.messageText = L("Open Source Licenses")
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}
