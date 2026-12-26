import Foundation
import Testing
@testable import FreezeCut

@MainActor
struct PreferencesTests {
    private final class Backend {
        var saves: [Settings] = []
        var logins: [Bool] = []
        var loginUndone = false
        var closed = false
        var saveError: Error?
    }

    private let backend = Backend()

    private func model(login: @escaping @MainActor () throws -> Bool = { false }) -> PreferencesModel {
        let backend = backend
        let model = PreferencesModel(settings: Settings(), login: .init(state: login, change: { enabled in
            backend.logins.append(enabled)
            return { backend.loginUndone = true }
        }), onSave: {
            if let error = backend.saveError { throw error }
            backend.saves.append($0)
        })
        model.onClose = { backend.closed = true }
        return model
    }

    @Test func savesOptionsWithoutTouchingLogin() {
        let model = model()
        var expected = Settings()
        expected.autoCopyScreenshot = false
        expected.showCaptureNotification = false
        expected.useSystemRegionShortcut = true
        expected.language = "ru"
        model.settings = expected
        #expect(model.languageChanged)
        model.save()
        #expect(backend.saves == [expected])
        #expect(backend.closed && backend.logins.isEmpty)
    }

    @Test func failedSaveRestoresLoginSetting() {
        backend.saveError = FreezeCutError("disk full")
        let model = model()
        model.startsAtLogin = true
        model.save()
        #expect(backend.logins == [true] && backend.loginUndone && !backend.closed)
        #expect(model.error == "disk full")
    }

    @Test func savingAgainRefreshesAnEnabledLoginItem() {
        model(login: { true }).save()
        #expect(backend.logins == [true] && backend.closed && !backend.loginUndone)
    }

    @Test func unreadableLoginItemIsLeftAlone() {
        let model = model(login: { throw FreezeCutError("not a file") })
        #expect(model.loginProblem == "not a file")
        model.save()
        #expect(backend.logins.isEmpty && backend.saves.count == 1)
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
