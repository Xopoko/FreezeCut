import AppKit
import Observation

/// Everything the settings form needs from outside, so tests never touch the real profile.
struct PreferencesServices {
    var root: URL
    var device: String
    var save: (Settings) throws -> Void
    /// The settings as stored, because hosting may have picked another free port while saving.
    var reload: @MainActor () -> Settings?
    var check: @MainActor (LibrarySettings) async throws -> Void
    var tailscaleAddress: @MainActor () async -> String?
    var tailscaleInstalled: @MainActor () -> Bool
    var loginState: @MainActor () throws -> Bool
    var changeLogin: @MainActor (Bool) throws -> (() -> Void)
    var hostRetryDelay = Duration.milliseconds(300)

    @MainActor
    static func live(onSave: @escaping (Settings) throws -> Void) -> PreferencesServices {
        PreferencesServices(
            root: Profile.root,
            device: Profile.device,
            save: onSave,
            reload: { try? Profile.load() },
            check: { settings in
                let client = LibraryClient(settings: settings, root: Profile.root)
                do {
                    try await client.check()
                    await client.stop()
                } catch {
                    await client.stop()
                    throw error
                }
            },
            tailscaleAddress: { await Task.detached { Tailscale.localAddress() }.value },
            tailscaleInstalled: {
                ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].contains {
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
                } || ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"].contains {
                    FileManager.default.isExecutableFile(atPath: $0)
                }
            },
            loginState: LoginItem.state,
            changeLogin: LoginItem.change)
    }
}

@MainActor @Observable
final class PreferencesModel {
    enum Mode: CaseIterable { case local, host, connect, advanced }
    enum Field { case code, sshHost, port, token, device }
    enum HostState: Equatable { case checking, running, failed(String) }
    enum TailscaleState: Equatable { case checking, missing, stopped, ready(String) }

    struct Status: Equatable {
        enum Kind { case progress, success, failure }
        let kind: Kind
        let text: String
    }

    struct Draft: Equatable {
        var language: String
        var showNotification: Bool
        var autoCopy: Bool
        var systemRegionShortcut: Bool
        var login: Bool
        var mode: Mode
        var share: Bool
        var code: String
        var ssh: Bool
        var sshHost: String
        var port: String
        var token: String
        var device: String
        var uploads: [Mode: Bool] = [.local: false, .host: true, .connect: true, .advanced: false]

        var upload: Bool {
            get { uploads[mode] ?? false }
            set { uploads[mode] = newValue }
        }
    }

    var draft: Draft { didSet { draftChanged(from: oldValue) } }
    var focus: Field?
    private(set) var saved: Settings
    private(set) var status: Status?
    private(set) var hostState = HostState.checking
    private(set) var tailscale = TailscaleState.checking
    private(set) var busy = false
    private(set) var savedOnce = false
    let loginProblem: String?

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored private let services: PreferencesServices
    @ObservationIgnored private var hosted: HostedSettings
    @ObservationIgnored private var loginEnabled: Bool
    @ObservationIgnored private(set) var testTask: Task<Void, Never>?
    @ObservationIgnored private(set) var hostTask: Task<Void, Never>?
    @ObservationIgnored private(set) var tailscaleTask: Task<Void, Never>?

    init(settings: Settings, services: PreferencesServices) {
        self.services = services
        saved = settings
        hosted = settings.hostedLibrary
        do {
            loginEnabled = try services.loginState()
            loginProblem = nil
        } catch {
            loginEnabled = false
            loginProblem = error.localizedDescription
        }
        let library = settings.library
        let mode = Self.mode(of: settings)
        let manual = mode == .advanced
        draft = Draft(
            language: settings.language,
            showNotification: settings.showCaptureNotification,
            autoCopy: settings.autoCopyScreenshot,
            systemRegionShortcut: settings.useSystemRegionShortcut,
            login: loginEnabled,
            mode: mode,
            share: settings.hostedLibrary.share,
            code: library.transport == .tailscale ? library.connectionCode : "",
            ssh: library.transport == .ssh,
            sshHost: library.sshHost,
            port: String(manual ? library.port : LibrarySettings().port),
            token: manual ? library.token : "",
            device: library.device.isEmpty ? services.device : library.device)
        draft.upload = library.autoArchive
    }

    static func mode(of settings: Settings) -> Mode {
        if settings.hostedLibrary.enabled { return .host }
        if settings.library.transport == .tailscale { return .connect }
#if APP_STORE
        if settings.library.transport == .ssh { return .local }
#endif
        return settings.library == LibrarySettings() ? .local : .advanced
    }

    func start() {
        checkHost()
        if usesTailscale { refreshTailscale() }
    }

    /// Stops pending checks. Nothing is saved after this.
    func cancel() {
        for task in [testTask, hostTask, tailscaleTask] { task?.cancel() }
        busy = false
    }

    // MARK: Form state

    var usesTailscale: Bool { draft.mode == .connect || (draft.mode == .host && draft.share) }
    var languageChanged: Bool { draft.language != saved.language }
    var stopsHosting: Bool { saved.hostedLibrary.enabled && draft.mode != .host }

    var saveTitle: String {
        switch draft.mode {
        case .host where !saved.hostedLibrary.enabled: L("Create shared library")
        case .host where hostFailed: L("Start hosting")
        case .host where draft.share != saved.hostedLibrary.share: L("Apply sharing")
        case .connect where Self.mode(of: saved) != .connect || trimmed(draft.code) != saved.library.connectionCode:
            L("Connect")
        default: L("Save")
        }
    }

    var hostStatus: Status? {
        guard saved.hostedLibrary.enabled else { return nil }
        return switch hostState {
        case .checking: Status(kind: .progress, text: L("Testing connection…"))
        case .failed(let message): Status(kind: .failure, text: message)
        case .running:
            Status(kind: .success, text: hostedConnectionCode == nil ? L("Shared library is ready on this computer.")
                                                                     : L("Shared library is ready to connect."))
        }
    }

    var tailscaleStatus: Status {
        switch tailscale {
        case .checking: Status(kind: .progress, text: L("Checking Tailscale…"))
        case .missing: Status(kind: .failure, text: L("Install Tailscale to connect your devices over the internet."))
        case .stopped: Status(kind: .failure, text: L("Open Tailscale and connect on this device."))
        case .ready: Status(kind: .success, text: L("Tailscale is connected."))
        }
    }

    /// Available once the saved library is running and other devices can reach it.
    var hostedConnectionCode: String? {
        guard draft.mode == .host, draft.share, saved.hostedLibrary.enabled, saved.hostedLibrary.share,
              hostState == .running, case .ready(let address) = tailscale else { return nil }
        var library = hostedConnection
        library.transport = .tailscale
        library.address = address
        let code = library.connectionCode
        return code.isEmpty ? nil : code
    }

    // MARK: Actions

    func makeSettings() throws -> Settings {
        var result = saved
        result.language = draft.language
        result.showCaptureNotification = draft.showNotification
        result.autoCopyScreenshot = draft.autoCopy
        result.useSystemRegionShortcut = draft.systemRegionShortcut
        result.library = LibrarySettings()
        result.hostedLibrary.enabled = false
        result.hostedLibrary.share = false

        let device = trimmed(draft.device)
        switch draft.mode {
        case .local:
            return result
        case .host:
            if hosted.directory.isEmpty {
                hosted.directory = services.root.appending(path: "library").path(percentEncoded: false)
            }
            if hosted.token.isEmpty { hosted.token = HostedSettings.generateToken() }
            result.hostedLibrary = hosted
            result.hostedLibrary.enabled = true
            result.hostedLibrary.share = draft.share
            result.library.port = hosted.port
            result.library.token = hosted.token
            result.library.device = device.isEmpty ? services.device : device
        case .connect:
            result.library = try LibrarySettings.from(code: trimmed(draft.code), device: device.isEmpty ? services.device : device)
        case .advanced:
#if !APP_STORE
            if draft.ssh {
                result.library.transport = .ssh
                result.library.sshHost = trimmed(draft.sshHost)
            }
#endif
            let port = trimmed(draft.port)
            if !port.isEmpty { result.library.port = Int(port) ?? 0 }
            result.library.device = device
            result.library.token = trimmed(draft.token)
        }
        result.library.autoArchive = draft.upload
        try result.library.validate()
        guard result.library.isConfigured else {
            throw FreezeCutError(L("Complete the library connection settings."))
        }
        return result
    }

    func submit() {
        guard !busy, let settings = readForm() else { return }
        let remote = draft.mode == .connect || draft.mode == .advanced
        if remote, settings.library.storageKey != saved.library.storageKey {
            test(settings.library) { $0.save(settings) }
        } else {
            save(settings)
        }
    }

    func testConnection() {
        guard !busy, let settings = readForm() else { return }
        test(settings.library) {
            $0.status = Status(kind: .success, text: L("Connected. This device can reach the library."))
        }
    }

    func refreshTailscale() {
        tailscaleTask?.cancel()
        if case .ready = tailscale {} else { tailscale = .checking }
        tailscaleTask = Task {
            let address = await services.tailscaleAddress()
            guard !Task.isCancelled else { return }
            tailscale = address.map(TailscaleState.ready) ?? (services.tailscaleInstalled() ? .stopped : .missing)
        }
    }

    func copyConnectionCode() {
        guard let code = hostedConnectionCode else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(code, forType: .string)
        // Ask clipboard managers not to keep the code, which grants access to the library.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        status = Status(kind: .success, text: L("Code copied. Paste it into FreezeCut on a device you trust."))
    }

    func openTailscaleDownload() {
        if !NSWorkspace.shared.open(URL(string: "https://tailscale.com/download")!) {
            status = Status(kind: .failure, text: L("Open tailscale.com/download in your browser to get Tailscale."))
        }
    }

    // MARK: Private

    private var hostFailed: Bool { if case .failed = hostState { true } else { false } }

    private var hostedConnection: LibrarySettings {
        var library = LibrarySettings()
        library.port = saved.hostedLibrary.port
        library.token = saved.hostedLibrary.token
        library.device = services.device
        return library
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func draftChanged(from old: Draft) {
        guard draft != old else { return }
        status = nil
        if usesTailscale, draft.mode != old.mode || draft.share != old.share { refreshTailscale() }
    }

    private func readForm() -> Settings? {
        do {
            return try makeSettings()
        } catch {
            status = Status(kind: .failure, text: error.localizedDescription)
            focus = invalidField
            return nil
        }
    }

    private var invalidField: Field? {
        switch draft.mode {
        case .local: nil
        case .host: .device
        case .connect: (try? LibrarySettings.from(code: trimmed(draft.code), device: services.device)) == nil ? .code : .device
        case .advanced:
            if draft.ssh, trimmed(draft.sshHost).isEmpty { .sshHost }
            else if !trimmed(draft.port).isEmpty, !(1...65535).contains(Int(trimmed(draft.port)) ?? 0) { .port }
            else if trimmed(draft.token).isEmpty { .token }
            else if trimmed(draft.device).isEmpty { .device }
            else { nil }
        }
    }

    private func test(_ library: LibrarySettings, then finish: @escaping @MainActor (PreferencesModel) -> Void) {
        busy = true
        status = Status(kind: .progress, text: L("Testing connection…"))
        testTask = Task {
            var failure: Error?
            do { try await services.check(library) } catch { failure = error }
            guard !Task.isCancelled else { return }
            busy = false
            if let failure {
                status = Status(kind: .failure, text: failure.localizedDescription)
            } else {
                status = nil
                finish(self)
            }
        }
    }

    private func save(_ settings: Settings) {
        // Hosting continues in this window: the next step is copying the connection code.
        let stay = draft.mode == .host && (!saved.hostedLibrary.enabled || hostFailed
                                           || draft.share != saved.hostedLibrary.share)
        var undoLogin: (() -> Void)?
        do {
            // Saving an enabled setting again repoints the entry when the app has moved.
            if loginProblem == nil, draft.login || loginEnabled { undoLogin = try services.changeLogin(draft.login) }
            try services.save(settings)
        } catch {
            undoLogin?()
            status = Status(kind: .failure, text: error.localizedDescription)
            checkHost()
            return
        }
        saved = services.reload() ?? settings
        hosted = saved.hostedLibrary
        loginEnabled = draft.login
        savedOnce = true
        guard stay else {
            onClose()
            return
        }
        checkHost()
        if usesTailscale { refreshTailscale() }
    }

    private func checkHost() {
        hostTask?.cancel()
        hostState = .checking
        guard saved.hostedLibrary.enabled else { return }
        let library = hostedConnection
        hostTask = Task {
            // The server restarts while settings are saved, so give it a moment to accept connections.
            for attempt in 1...5 {
                do {
                    try await services.check(library)
                    if !Task.isCancelled { hostState = .running }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if attempt == 5 { hostState = .failed(error.localizedDescription) }
                }
                try? await Task.sleep(for: services.hostRetryDelay)
                guard !Task.isCancelled else { return }
            }
        }
    }
}
