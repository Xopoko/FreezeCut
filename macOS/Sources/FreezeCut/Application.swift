import AppKit

@MainActor
final class Application: NSObject, NSApplicationDelegate {
    let instance = DesktopInstance()
    private let command: Command
    private(set) var exitCode: Int32 = 0
    private var desktop: Bool { if case .open = command { true } else { false } }
    private var settings = Settings()
    private var menus: Menus?
    private lazy var shortcuts = Shortcuts { [weak self] region in self?.beginCapture(region: region) }
    private let source = LibrarySource(root: Profile.root)
    private let server = LibraryServer()
    private let capture = ScreenCapture()
    private lazy var notification = CaptureNotification()
    private var editor: EditorController?
    private var preferences: SettingsController?
    private var library: LibraryController?
    private var welcome: WelcomeController?
    private var busy = false
    private var quitting = false
    private struct Preview {
        let image: CGImage
        let png: Data
        let copied: Bool
    }
    private var pending: Preview?
    private var record: CaptureRecord?
    private var statusTask: Task<Void, Never>?
    private var shortcutError: String?
    private var settingsError: String?
    private var hostError: String?
    private var syncStatus: String?
    private var outstanding: [String: Task<Void, Never>] = [:]
    private var failedWrites: [String: (CaptureRecord, CGImage)] = [:]

    var statusMessage: String? { settingsError ?? hostError ?? server.shareError ?? shortcutError ?? syncStatus }

    init(command: Command) {
        self.command = command
        super.init()
        instance.onOpen = { [weak self] in self?.open($0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { settings = try Profile.load() } catch { settingsError = error.localizedDescription }
        if case .open(let destination) = command {
            LoginItem.refreshAtStartup()
            do { try server.start(settings.hostedLibrary) } catch { hostError = error.localizedDescription }
            menus = Menus(app: self)
            registerShortcuts()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(historyChanged), name: Self.changeName, object: nil)
            configureLibrary()
            #if APP_STORE
            // SMAppService.mainApp launches the app without the direct download's --tray argument.
            if destination == .editor, let event = NSAppleEventManager.shared().currentAppleEvent,
               event.eventID == kAEOpenApplication,
               event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
                return
            }
            #endif
            open(destination)
        } else if case let .capture(region, output, preview) = command {
            source.configure(settings)
            beginCapture(region: region, output: output, preview: preview)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if desktop { open(.editor) }
        return true
    }

    private func registerShortcuts() {
        menus?.update(systemRegion: settings.useSystemRegionShortcut)
        shortcutError = shortcuts.install(systemRegion: settings.useSystemRegionShortcut)
        editor?.setShortcuts(screen: shortcuts.screenKeys, region: shortcuts.regionKeys)
    }

    private func configureLibrary() {
        source.configure(settings)
        library?.resetSource()
        statusTask?.cancel()
        syncStatus = nil
        guard let client = source.client else { return }
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                let status = await client.status()
                if Task.isCancelled { return }
                if let error = status.error, !error.isEmpty {
                    self?.syncStatus = L("Library (%1 pending): %2", String(status.pending), error)
                } else {
                    self?.syncStatus = status.pending > 0 ? L("%1 waiting to upload", String(status.pending)) : nil
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func save(_ choice: Settings) throws {
        var next = choice
        try next.validate()
        do {
            do {
                try server.start(next.hostedLibrary)
            } catch {
                guard settings.hostedLibrary.token.isEmpty, next.hostedLibrary.enabled else { throw error }
                next.hostedLibrary.port = 0
                try server.start(next.hostedLibrary)
                guard let port = server.port else { throw error }
                next.hostedLibrary.port = port
                if next.library.transport == .local && next.library.token == next.hostedLibrary.token {
                    next.library.port = port
                }
            }
            try Profile.save(next)
        } catch {
            do { try server.start(settings.hostedLibrary) } catch { hostError = error.localizedDescription }
            throw error
        }
        let keepLocal = next.library.storageKey != settings.library.storageKey ||
            next.library.autoArchive != settings.library.autoArchive
        if keepLocal { record = nil }
        let reconnect = next.library != settings.library || next.hostedLibrary != settings.hostedLibrary || hostError != nil
        let updateKeys = next.useSystemRegionShortcut != settings.useSystemRegionShortcut
        settings = next
        hostError = nil
        settingsError = nil
        if reconnect { configureLibrary() }
        if updateKeys { registerShortcuts() }
    }

    func open(_ destination: Destination) {
        guard !busy, !quitting, destination != .tray else { return }
        if let preferences, preferences.window?.isVisible == true { present(preferences); return }
        if let welcome, welcome.window?.isVisible == true { present(welcome); return }
        switch destination {
        case .editor where desktop && !welcomeCompleted:
            showWelcome()
        case .editor:
            showEditor()
        case .library:
            if library == nil {
                library = LibraryController(source: source) { [weak self] in self?.open(.settings) }
            }
            if let library { present(library) }
        case .settings:
            if !desktop {
                let process = Process()
                process.executableURL = Bundle.main.executableURL
                process.arguments = ["settings"]
                do { try process.run() } catch { showError(error.localizedDescription) }
                return
            }
            let controller = SettingsController(settings: settings) { [weak self] in try self?.save($0) }
            preferences = controller
            present(controller)
            if let settingsError {
                showError(settingsError + "\n\n" + L("Save new settings to replace the unreadable configuration."))
            }
        case .welcome: showWelcome()
        case .tray: break
        }
    }

    private var welcomeCompleted: Bool {
        ["welcome-complete", "settings.json", "history", "library"].contains {
            FileManager.default.fileExists(atPath: Profile.root.appending(path: $0).path)
        }
    }

    private func showWelcome() {
        let controller = WelcomeController(regionKey: settings.useSystemRegionShortcut ? "⌘⇧5" : "⌘⌥⇧2") {
            [weak self] capture in
            guard let self else { return }
            do { try Files.write(Data("1\n".utf8), to: Profile.root.appending(path: "welcome-complete")) }
            catch { showError(error.localizedDescription) }
            showEditor()
            if capture { beginCapture(region: true) }
        }
        welcome = controller
        present(controller)
    }

    private func present(_ controller: NSWindowController) {
        NSApp.activate()
        controller.window?.deminiaturize(nil)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func showEditor() {
        notification.dismiss()
        if editor == nil {
            editor = EditorController(onCapture: { [weak self] in self?.beginCapture(region: $0) },
                                      onLibrary: { [weak self] in self?.open(.library) },
                                      onSettings: { [weak self] in self?.open(.settings) },
                                      onClose: { [weak self] in self?.archive() })
        }
        guard let editor else { return }
        editor.setShortcuts(screen: shortcuts.screenKeys, region: shortcuts.regionKeys)
        if let pending {
            editor.setImage(pending.image)
            self.pending = nil
        }
        present(editor)
    }

    private func showNotification() {
        guard let pending else { return }
        notification.show(pending.image, png: pending.png, copied: pending.copied) { [weak self] in
            self?.showEditor()
        }
    }

    private func canReplaceImage() -> Bool {
        guard let editor else { return true }
        guard !editor.hasDraft else { return false }
        if !editor.hasEdits { return true }
        present(editor)
        return editor.confirmDiscard()
    }

    func beginCapture(region: Bool, output: URL? = nil, preview: Bool = true) {
        guard !busy, !quitting, preferences?.window?.isVisible != true, NSApp.modalWindow == nil,
              editor?.window?.attachedSheet == nil, library?.window?.attachedSheet == nil, canReplaceImage() else { return }
        busy = true
        let windows = [editor?.window, library?.window, welcome?.window].compactMap { $0 }
            .filter { $0.isVisible && !$0.isMiniaturized }
        let hadNotification = notification.isVisible
        notification.dismiss()
        for window in windows { window.orderOut(nil) }
        Task {
            do {
                let image = try await capture.capture(region: region)
                try await accept(image, fullScreen: capture.capturedDisplay, output: output, preview: preview)
                busy = false
                if !desktop { await finishCommand() }
            } catch {
                busy = false
                if desktop || previewingCommand {
                    for window in windows { window.makeKeyAndOrderFront(nil) }
                    if hadNotification { showNotification() }
                    if !(error is CancellationError) { showError(error.localizedDescription) }
                } else {
                    if !(error is CancellationError) { diagnostic(error.localizedDescription) }
                    exitCode = error is CancellationError ? 2 : 1
                    await shutdown()
                    exit(exitCode)
                }
            }
        }
    }

    private func accept(_ image: CGImage, fullScreen: Bool, output: URL?, preview: Bool) async throws {
        let current = CaptureRecord(fullScreen: fullScreen, library: settings.library)
        let png = try await Task.detached(priority: .userInitiated) { try PNG.data(image) }.value
        var errors: [String] = []
        do {
            try await Task.detached(priority: .userInitiated) {
                try current.store(image, data: png, root: Profile.root)
            }.value
            historyChanged()
            if !desktop {
                DistributedNotificationCenter.default().postNotificationName(Self.changeName, object: nil,
                                                                             userInfo: nil, deliverImmediately: true)
            }
        } catch { errors.append(L("Could not save the screenshot in Library. %1", error.localizedDescription)) }

        archive()
        editor?.setImage(nil)
        let copied = settings.autoCopyScreenshot && ImageActions.copy(png)
        if let output {
            do { try png.write(to: output, options: .atomic) }
            catch { errors.append(L("Could not save the PNG to %1. %2", output.path, error.localizedDescription)) }
        }
        pending = Preview(image: image, png: png, copied: copied)
        record = current
        if preview && settings.showCaptureNotification { showNotification() }
        if !errors.isEmpty {
            let message = errors.joined(separator: "\n")
            if desktop { showError(message) } else { exitCode = 1; diagnostic(message) }
        }
    }

    private static let changeName = Notification.Name("io.github.xopoko.Frameline.historyChanged")
    @objc private func historyChanged() { library?.reload() }

    private func archive() {
        guard let record else { return }
        self.record = nil
        guard record.destination != nil, let image = pending?.image ?? editor?.renderedImage else { return }
        enqueue(record, image)
    }

    private func enqueue(_ record: CaptureRecord, _ image: CGImage) {
        outstanding[record.id] = Task {
            do {
                try await Task.detached(priority: .utility) { try record.enqueue(image, root: Profile.root) }.value
                await source.client?.start()
                failedWrites.removeValue(forKey: record.id)
            } catch {
                failedWrites[record.id] = (record, image)
                if !desktop { exitCode = 1; diagnostic(error.localizedDescription) }
                else if !quitting { showError(error.localizedDescription) }
            }
            outstanding.removeValue(forKey: record.id)
        }
    }

    private var previewingCommand = false

    private func finishCommand() async {
        guard !previewingCommand else { return }
        previewingCommand = true
        while !quitting {
            if !busy && !notification.isVisible && editor?.window?.isVisible != true &&
                editor?.window?.isMiniaturized != true && library?.window?.isVisible != true &&
                library?.window?.isMiniaturized != true && NSApp.modalWindow == nil && canReplaceImage() {
                quitting = true
                archive()
                await shutdown()
                exit(exitCode)
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting, !busy, canReplaceImage() else { return .terminateCancel }
        quitting = true
        for (capture, image) in failedWrites.values { enqueue(capture, image) }
        archive()
        Task {
            await shutdown()
            let success = failedWrites.isEmpty
            if !success {
                quitting = false
                configureLibrary()
                do { try server.start(settings.hostedLibrary) } catch { hostError = error.localizedDescription }
                showError(L("Could not save the pending screenshots on this computer. Try again after the queue error clears."))
            }
            sender.reply(toApplicationShouldTerminate: success)
        }
        return .terminateLater
    }

    private func shutdown() async {
        statusTask?.cancel()
        for task in outstanding.values { await task.value }
        if !desktop, let client = source.client {
            for _ in 0..<20 {
                let status = await client.status()
                if status.pending == 0 || status.error != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await source.client?.stop()
        server.stop()
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcuts.stop()
        menus?.remove()
        DistributedNotificationCenter.default().removeObserver(self)
        instance.close()
    }
}
