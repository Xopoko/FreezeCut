import Foundation

struct Settings: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var language = "en"
    var autoCopyScreenshot = true
    var showCaptureNotification = true
    var useSystemRegionShortcut = false

    func validate() throws {
        guard schemaVersion == 1 else { throw FreezeCutError(L("Unsupported FreezeCut settings format.")) }
    }
}

extension Settings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        language = try values.decodeIfPresent(String.self, forKey: .language) ?? language
        autoCopyScreenshot = try values.decodeIfPresent(Bool.self, forKey: .autoCopyScreenshot) ?? autoCopyScreenshot
        showCaptureNotification = try values.decodeIfPresent(Bool.self, forKey: .showCaptureNotification) ?? showCaptureNotification
        useSystemRegionShortcut = try values.decodeIfPresent(Bool.self, forKey: .useSystemRegionShortcut) ?? useSystemRegionShortcut
    }
}

enum Profile {
    static let root: URL = {
        #if APP_STORE
        return URL.applicationSupportDirectory.appending(path: "FreezeCut/.frameline")
        #else
        let fm = FileManager.default
        let current = fm.homeDirectoryForCurrentUser.appending(path: ".frameline")
        let legacy = fm.homeDirectoryForCurrentUser.appending(path: ".screenframe")
        return !fm.fileExists(atPath: current.path) && fm.fileExists(atPath: legacy.path) ? legacy : current
        #endif
    }()

    // Import only the capture and interface options. Leave the older app's profile intact.
    static func data(at directory: URL) throws -> Data? {
        for name in ["preferences.json", "settings.json"] {
            let file = directory.appending(path: name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            return try Files.read(file, limit: 8192)
        }
        return nil
    }

    static func load(at directory: URL = root) throws -> Settings {
        let data: Data?
        do { data = try self.data(at: directory) } catch { throw FreezeCutError(L("Could not read FreezeCut settings.")) }
        guard let data else { return Settings() }
        guard var settings = try? JSONDecoder().decode(Settings.self, from: data) else {
            throw FreezeCutError(L("FreezeCut settings are not valid JSON."))
        }
        try settings.validate()
        if !Languages.all.contains(where: { $0.code == settings.language }) { settings.language = "en" }
        return settings
    }

    static func save(_ settings: Settings, at directory: URL = root) throws {
        try settings.validate()
        try Files.privateDirectory(directory)
        try Files.write(JSONEncoder().encode(settings), to: directory.appending(path: "preferences.json"))
    }
}
