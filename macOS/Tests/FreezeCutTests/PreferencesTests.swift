import Foundation
import Testing
@testable import FreezeCut

@MainActor
struct PreferencesTests {
    private final class Backend {
        var saves: [Settings] = []
        var checks: [LibrarySettings] = []
        var logins: [Bool] = []
        var loginUndone = false
        var closed = false
        var checkError: Error?
        var saveError: Error?
        var hostPort: Int?
        var address: String? = "100.64.0.1"
    }

    private static let token = String(repeating: "a", count: 43)
    private let backend = Backend()

    private func model(_ settings: Settings = Settings()) -> PreferencesModel {
        let backend = backend
        let model = PreferencesModel(settings: settings, services: PreferencesServices(
            root: URL(filePath: "/tmp/freezecut-profile"),
            device: "Test Mac",
            save: {
                if let error = backend.saveError { throw error }
                backend.saves.append($0)
            },
            reload: {
                var stored = backend.saves.last
                if let port = backend.hostPort { stored?.hostedLibrary.port = port }
                return stored
            },
            check: {
                backend.checks.append($0)
                if let error = backend.checkError { throw error }
            },
            tailscaleAddress: { backend.address },
            tailscaleInstalled: { true },
            loginState: { false },
            changeLogin: { enabled in
                backend.logins.append(enabled)
                return { backend.loginUndone = true }
            },
            hostRetryDelay: .zero))
        model.onClose = { backend.closed = true }
        return model
    }

    private func remote() -> LibrarySettings {
        LibrarySettings(transport: .tailscale, token: Self.token, address: "100.64.0.2")
    }

    @Test func savesCaptureOptionsWithoutTouchingLibraryOrLogin() {
        let model = model()
        model.draft.autoCopy = false
        model.draft.showNotification = false
        model.draft.systemRegionShortcut = true
        model.draft.language = "ru"
        model.submit()
        var expected = Settings()
        expected.autoCopyScreenshot = false
        expected.showCaptureNotification = false
        expected.useSystemRegionShortcut = true
        expected.language = "ru"
        #expect(backend.saves == [expected])
        #expect(backend.closed && backend.checks.isEmpty && backend.logins.isEmpty)
    }

    @Test func connectsOnlyAfterSuccessfulCheck() async {
        let model = model()
        model.draft.mode = .connect
        model.draft.code = " \(remote().connectionCode)\n"
        backend.checkError = FreezeCutError("offline")
        model.submit()
        #expect(model.busy)
        await model.testTask?.value
        #expect(backend.saves.isEmpty && !backend.closed && !model.busy)
        #expect(model.status == .init(kind: .failure, text: "offline"))

        backend.checkError = nil
        model.submit()
        await model.testTask?.value
        #expect(backend.closed)
        #expect(backend.saves.first?.library.address == "100.64.0.2")
        #expect(backend.saves.first?.library.device == "Test Mac")
        #expect(backend.saves.first?.library.autoArchive == true)
    }

    @Test func cancellingACheckNeverSaves() async {
        let model = model()
        model.draft.mode = .connect
        model.draft.code = remote().connectionCode
        model.submit()
        model.cancel()
        await model.testTask?.value
        #expect(backend.saves.isEmpty)
    }

    @Test func invalidInputIsReportedAndFocused() {
        let model = model()
        model.draft.mode = .connect
        model.draft.code = "SF1-broken"
        model.submit()
        #expect(model.status?.kind == .failure && model.focus == .code)

        model.draft.mode = .advanced
        #expect(model.status == nil)
        model.draft.token = Self.token
        model.draft.port = "70000"
        model.submit()
        #expect(model.status?.kind == .failure && model.focus == .port)
        #expect(backend.saves.isEmpty && backend.checks.isEmpty)
    }

    @Test func hostingUsesTheStoredPortAndOffersACode() async throws {
        backend.hostPort = 20000
        let model = model()
        model.draft.mode = .host
        model.draft.share = true
        #expect(model.saveTitle == L("Create shared library"))
        model.submit()
        await model.hostTask?.value
        await model.tailscaleTask?.value

        let saved = try #require(backend.saves.first)
        #expect(saved.hostedLibrary.enabled && saved.hostedLibrary.share)
        #expect(saved.hostedLibrary.directory == "/tmp/freezecut-profile/library")
        #expect(saved.library.token == saved.hostedLibrary.token && saved.library.port == saved.hostedLibrary.port)
        #expect(!backend.closed && model.savedOnce && model.hostState == .running)
        let code = try LibrarySettings.from(code: #require(model.hostedConnectionCode), device: "Other")
        #expect(code.port == 20000 && code.address == "100.64.0.1" && code.token == saved.hostedLibrary.token)

        model.draft.share = false
        #expect(model.hostedConnectionCode == nil && model.saveTitle == L("Apply sharing"))
    }

    @Test func stoppingHostingKeepsItsFolderAndToken() {
        var settings = Settings()
        settings.hostedLibrary = HostedSettings(enabled: true, directory: "/tmp/shots", token: Self.token, share: true)
        let model = model(settings)
        model.draft.mode = .local
        #expect(model.stopsHosting)
        model.submit()
        #expect(backend.saves.first?.library == LibrarySettings())
        #expect(backend.saves.first?.hostedLibrary == HostedSettings(directory: "/tmp/shots", token: Self.token))
    }

    @Test func unreachableHostOffersToStartAgain() async {
        var settings = Settings()
        settings.hostedLibrary = HostedSettings(enabled: true, directory: "/tmp/shots", token: Self.token)
        backend.checkError = FreezeCutError("refused")
        let model = model(settings)
        model.start()
        await model.hostTask?.value
        #expect(model.hostState == .failed("refused") && model.saveTitle == L("Start hosting"))
    }

    @Test func failedSaveRestoresLoginSetting() {
        backend.saveError = FreezeCutError("disk full")
        let model = model()
        model.draft.login = true
        model.submit()
        #expect(backend.logins == [true] && backend.loginUndone && !backend.closed)
        #expect(model.status == .init(kind: .failure, text: "disk full"))
    }
}

struct LaunchAgentTests {
    /// Runs the body in a temporary folder holding an executable copy of the app.
    private func withAgent(_ body: (LaunchAgent, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "freezecut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "A & \"B\"/FreezeCut.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let executable = folder.appending(path: "FreezeCut")
        #expect(FileManager.default.createFile(atPath: executable.path, contents: Data(),
                                               attributes: [.posixPermissions: 0o755]))
        try body(LaunchAgent(directory: root.appending(path: "LaunchAgents"), executable: executable), root)
    }

    private func entry(_ label: String, _ executable: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: LaunchAgent.entry(label: label, executable: executable),
                                           format: .xml, options: 0)
    }

    @Test func togglesTheEntry() throws {
        try withAgent { agent, _ in
            #expect(try agent.contents(of: LaunchAgent.label) == nil)
            try agent.setEnabled(true)
            let data = try #require(try agent.contents(of: LaunchAgent.label))
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            #expect(plist?["Label"] as? String == "io.github.xopoko.Frameline")
            #expect(plist?["ProgramArguments"] as? [String] == [agent.executable!.path, "--tray"])
            #expect(plist?["RunAtLoad"] as? Bool == true)
            try agent.setEnabled(false)
            try agent.setEnabled(false)
            #expect(try agent.contents(of: LaunchAgent.label) == nil)
        }
    }

    @Test func migratesOnlyEntriesOfThisInstallation() throws {
        try withAgent { agent, root in
            let apps = root.appending(path: "A & \"B\"").path
            let old = try entry(LaunchAgent.legacyLabel, "\(apps)/ScreenFrame.app/Contents/MacOS/ScreenFrame")
            try agent.replace(LaunchAgent.legacyLabel, with: old)
            try agent.migrate()
            let current = try #require(try agent.contents(of: LaunchAgent.label))
            #expect(String(decoding: current, as: UTF8.self).contains("FreezeCut.app"))
            #expect(try agent.contents(of: LaunchAgent.legacyLabel) == nil)

            try agent.replace(LaunchAgent.label,
                              with: entry(LaunchAgent.label, "\(apps)/Frameline.app/Contents/MacOS/Frameline"))
            try agent.migrate()
            #expect(try agent.contents(of: LaunchAgent.label) == current)

            let other = try entry(LaunchAgent.label, "/Other/Frameline.app/Contents/MacOS/Frameline")
            try agent.replace(LaunchAgent.label, with: other)
            try agent.migrate()
            #expect(try agent.contents(of: LaunchAgent.label) == other)
        }
    }

    @Test func refusesSymbolicLinks() throws {
        try withAgent { agent, root in
            try FileManager.default.createDirectory(at: agent.directory, withIntermediateDirectories: true)
            let link = agent.directory.appending(path: "\(LaunchAgent.label).plist")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "target"))
            #expect(throws: (any Error).self) { try agent.contents(of: LaunchAgent.label) }
            #expect(throws: (any Error).self) { try agent.setEnabled(true) }
        }
    }
}
