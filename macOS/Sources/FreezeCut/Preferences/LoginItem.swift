import Foundation
import ServiceManagement

@MainActor
enum LoginItem {
    static var enabled: Bool { (try? state()) ?? false }

    static func setEnabled(_ enabled: Bool) throws { _ = try change(to: enabled) }

#if APP_STORE
    static func state() throws -> Bool {
        // A registration awaiting approval can still be removed. macOS controls when it runs.
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    /// Applies the choice and returns an action that restores the previous one.
    static func change(to enabled: Bool) throws -> () -> Void {
        let previous = try state()
        guard previous != enabled else { return {} }
        try register(enabled)
        return { try? register(previous) }
    }

    static func refreshAtStartup() {}

    private static func register(_ enabled: Bool) throws {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            throw FreezeCutError(L("Could not change the FreezeCut login setting.") + " " + error.localizedDescription)
        }
    }
#else
    static func state() throws -> Bool { try agent.contents(of: LaunchAgent.label) != nil }

    /// Applies the choice and returns an action that restores the previous one.
    static func change(to enabled: Bool) throws -> () -> Void {
        let agent = agent
        let previous = try agent.contents(of: LaunchAgent.label)
        try agent.setEnabled(enabled)
        return { try? agent.replace(LaunchAgent.label, with: previous) }
    }

    /// Repoints entries that Frameline and ScreenFrame created for this installation.
    static func refreshAtStartup() { try? agent.migrate() }

    private static var agent: LaunchAgent {
        LaunchAgent(directory: URL.homeDirectory.appending(path: "Library/LaunchAgents"),
                    executable: Bundle.main.executableURL)
    }
#endif
}

/// The per-user launch agent of the direct download. Its label predates the FreezeCut name.
struct LaunchAgent {
    static let label = "io.github.xopoko.Frameline"
    static let legacyLabel = "io.github.xopoko.ScreenFrame"

    let directory: URL
    let executable: URL?

    static func entry(label: String, executable: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": [executable, "--tray"], "RunAtLoad": true]
    }

    func contents(of label: String) throws -> Data? {
        let url = file(label)
        guard let type = fileType(url) else { return nil }
        guard type == .typeRegular else {
            throw FreezeCutError(L("The FreezeCut startup entry is not a regular file."))
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw FreezeCutError(L("Could not read the FreezeCut startup entry. %1", error.localizedDescription))
        }
        guard data.count <= 64 * 1024 else {
            throw FreezeCutError(L("Could not read the FreezeCut startup entry."))
        }
        return data
    }

    func replace(_ label: String, with data: Data?) throws {
        let url = file(label)
        let type = fileType(url)
        guard let data else {
            guard type != nil else { return }
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw FreezeCutError(L("Could not remove the FreezeCut startup entry. %1", error.localizedDescription))
            }
            return
        }
        guard type == nil || type == .typeRegular else {
            throw FreezeCutError(L("Could not create the FreezeCut startup entry."))
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw FreezeCutError(L("Could not create the startup folder."))
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw FreezeCutError(L("Could not save the FreezeCut startup entry. %1", error.localizedDescription))
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        try replace(Self.label, with: enabled ? currentEntry() : nil)
    }

    func migrate() throws {
        guard let executable, executable.lastPathComponent == "FreezeCut" else { return }
        let desired = try currentEntry()
        let current = try contents(of: Self.label)
        let outdated = matches(current, label: Self.label, product: "Frameline")
        if let current, !outdated,
           !Self.equal(current, Self.entry(label: Self.label, executable: executable.path(percentEncoded: false))) {
            return // The entry belongs to another copy or was edited by hand.
        }
        let legacy = matches(try contents(of: Self.legacyLabel), label: Self.legacyLabel, product: "ScreenFrame")
        if outdated || (current == nil && legacy) { try replace(Self.label, with: desired) }
        if legacy { try replace(Self.legacyLabel, with: nil) }
    }

    private func currentEntry() throws -> Data {
        // A quarantined app runs from a temporary translocated path that disappears after it quits.
        guard let path = executable?.path(percentEncoded: false), !path.contains("/AppTranslocation/"),
              FileManager.default.isExecutableFile(atPath: path) else {
            throw FreezeCutError(L("Could not find the FreezeCut application to start at login."))
        }
        return try PropertyListSerialization.data(fromPropertyList: Self.entry(label: Self.label, executable: path),
                                                  format: .xml, options: 0)
    }

    private func matches(_ data: Data?, label: String, product: String) -> Bool {
        guard let data, let executable else { return false }
        let folder = executable.deletingLastPathComponent()
        var candidates = [folder.appending(path: product)]
        if folder.path(percentEncoded: false).contains("/FreezeCut.app/Contents/MacOS") {
            let parent = folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(parent.appending(path: "\(product).app/Contents/MacOS/\(product)"))
        }
        return candidates.contains {
            Self.equal(data, Self.entry(label: label, executable: $0.path(percentEncoded: false)))
        }
    }

    private static func equal(_ data: Data, _ entry: [String: Any]) -> Bool {
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary
        return plist?.isEqual(to: entry) ?? false
    }

    private func file(_ label: String) -> URL { directory.appending(path: "\(label).plist") }

    private func fileType(_ url: URL) -> FileAttributeType? {
        // attributesOfItem does not follow a symbolic link at the end of the path.
        let path = url.path(percentEncoded: false)
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }
}
