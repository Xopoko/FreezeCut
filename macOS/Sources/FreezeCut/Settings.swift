import CryptoKit
import Foundation

enum Transport: String, Codable, CaseIterable, Sendable {
    case local, ssh, tailscale
}

private extension Data {
    var urlEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct LibrarySettings: Codable, Equatable, Sendable {
    var transport: Transport = .local
    var sshHost = ""
    var port = 18745
    var token = ""
    var device = ""
    var autoArchive = false
    var address = ""

    var isConfigured: Bool { !token.isEmpty && (try? validate()) != nil }

    func validate() throws {
        if self == LibrarySettings() { return }
        guard (1...65535).contains(port) else { throw FreezeCutError(L("Port must be between 1 and 65535.")) }
        switch transport {
        case .ssh:
            guard sshHost.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]{0,127}/) != nil else {
                throw FreezeCutError(L("Enter an SSH host or alias using letters, numbers, dots, underscores, or hyphens."))
            }
        case .local:
            guard sshHost.isEmpty else { throw FreezeCutError(L("A local connection does not use an SSH host.")) }
        case .tailscale:
            guard sshHost.isEmpty, Tailscale.isValid(address) else {
                throw FreezeCutError(L("Paste a FreezeCut connection code with a valid Tailscale address."))
            }
        }
        guard transport == .tailscale || address.isEmpty else {
            throw FreezeCutError(L("A Tailscale address requires a Tailscale connection."))
        }
        guard LibraryRules.isToken(token) else {
            throw FreezeCutError(L("Enter the library access token (32–256 letters, numbers, underscores, or hyphens)."))
        }
        guard (1...48).contains(device.utf8.count), device.utf8.allSatisfy({ (32...126).contains($0) }),
              !device.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw FreezeCutError(L("Enter a device label of 1–48 printable ASCII characters."))
        }
    }

    var storageKey: String {
        guard isConfigured else { return "" }
        let endpoint = transport == .tailscale ? address : sshHost
        let key = [transport.rawValue, endpoint, String(port), token].joined(separator: "\n")
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var connectionCode: String {
        guard transport == .tailscale, sshHost.isEmpty, LibraryRules.isToken(token),
              (1...65535).contains(port), Tailscale.isValid(address) else { return "" }
        return "SF1-" + Data("\(address)\n\(port)\n\(token)".utf8).urlEncoded
    }

    static func from(code: String, device: String) throws -> Self {
        let invalid = FreezeCutError(L("Paste a valid FreezeCut connection code."))
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.count <= 512, trimmed.hasPrefix("SF1-") else { throw invalid }
        var encoded = trimmed.dropFirst(4).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded), let fields = String(data: data, encoding: .utf8)?
            .components(separatedBy: "\n"), fields.count == 3, let port = Int(fields[1]) else { throw invalid }
        let label = device.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = Self(transport: .tailscale, port: port, token: fields[2],
                            device: label.isEmpty ? Profile.device : label, address: fields[0])
        guard settings.connectionCode == trimmed else { throw invalid }
        try settings.validate()
        return settings
    }
}

struct HostedSettings: Codable, Equatable, Sendable {
    var enabled = false
    var directory = ""
    var token = ""
    var port = 18746
    var share = false

    static func generateToken() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).urlEncoded }
    }

    func validate() throws {
        guard (1...65535).contains(port) else { throw FreezeCutError(L("Port must be between 1 and 65535.")) }
        if !enabled && directory.isEmpty && token.isEmpty && !share { return }
        guard directory.hasPrefix("/"), !directory.contains("\0"), directory.utf16.count <= 2048,
              URL(filePath: directory).standardizedFileURL.path != "/" else {
            throw FreezeCutError(L("Choose a folder for the library on this computer."))
        }
        guard LibraryRules.isToken(token) else { throw FreezeCutError(L("The library on this computer needs a valid access token.")) }
    }
}

struct Settings: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var language = "en"
    var autoCopyScreenshot = true
    var showCaptureNotification = true
    var useSystemRegionShortcut = false
    var library = LibrarySettings()
    var hostedLibrary = HostedSettings()

    func validate() throws {
        guard schemaVersion == 1 else { throw FreezeCutError(L("Unsupported FreezeCut settings format.")) }
        try library.validate()
        try hostedLibrary.validate()
        if hostedLibrary.enabled && library.transport == .local && library.token == hostedLibrary.token &&
            library.port != hostedLibrary.port {
            throw FreezeCutError(L("The library on this computer and its connection must use the same port."))
        }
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

    static var device: String {
        // ProcessInfo.hostName can block the settings window on a reverse DNS lookup.
        var hostname = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&hostname, hostname.count - 1) == 0 else { return "This computer" }
        let local = hostname.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let name = local.components(separatedBy: ".")[0].decomposedStringWithCanonicalMapping
        let label = String(name.filter { $0.isASCII && $0 >= " " && $0 <= "~" }.prefix(48))
            .trimmingCharacters(in: .whitespaces)
        return label.isEmpty ? "This computer" : label
    }

    static func data(at directory: URL) throws -> Data? {
        let file = directory.appending(path: "settings.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Files.read(file, limit: 8192) else {
            throw FreezeCutError(L("Could not read FreezeCut settings."))
        }
        return data
    }

    static func load(at directory: URL = root) throws -> Settings {
        guard let bytes = try data(at: directory) else { return Settings() }
        // Older profiles omit optional keys, including the entire hosting section.
        guard let saved = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              saved["schemaVersion"] as? Int == 1,
              let library = saved["library"] as? [String: Any], library["transport"] is String else {
            throw FreezeCutError(L("Unsupported FreezeCut settings format."))
        }
        let defaults = try JSONEncoder().encode(Settings())
        var fields = try JSONSerialization.jsonObject(with: defaults) as! [String: Any]
        for (key, value) in saved {
            if let nested = value as? [String: Any], let original = fields[key] as? [String: Any] {
                fields[key] = original.merging(nested) { _, new in new }
            } else {
                fields[key] = value
            }
        }
        let resolved = try JSONSerialization.data(withJSONObject: fields)
        guard var settings = try? JSONDecoder().decode(Settings.self, from: resolved) else {
            throw FreezeCutError(L("FreezeCut settings are not valid JSON."))
        }
        if !Languages.all.contains(where: { $0.code == settings.language }) { settings.language = "en" }
        let path = settings.hostedLibrary.directory
        #if APP_STORE
        if directory == root, !path.isEmpty, let home = accountHome {
            settings.hostedLibrary.directory = copiedLibrary(path, home: home, profile: directory)
        }
        #else
        if directory.lastPathComponent == ".frameline", !path.isEmpty {
            let old = directory.deletingLastPathComponent().appending(path: ".screenframe")
            if path.hasPrefix(old.path + "/"), !FileManager.default.fileExists(atPath: old.path) {
                settings.hostedLibrary.directory = directory.path + path.dropFirst(old.path.count)
            }
        }
        #endif
        try settings.validate()
        return settings
    }

    #if APP_STORE
    // The sandbox reports its container as home. Only use the account path to recognize a copied setting.
    private static var accountHome: URL? {
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(geteuid(), &entry, bytes.baseAddress, bytes.count, &result) == 0,
                  let path = result?.pointee.pw_dir else { return nil }
            return URL(filePath: String(cString: path))
        }
    }

    static func copiedLibrary(_ path: String, home: URL, profile: URL) -> String {
        let copy = profile.appending(path: "library")
        let defaults = [".frameline/library", ".screenframe/library"].map { home.appending(path: $0).path }
        guard defaults.contains(URL(filePath: path).standardizedFileURL.path), Files.isDirectory(copy) else {
            return path
        }
        return copy.path
    }
    #endif

    static func save(_ settings: Settings, at directory: URL = root) throws {
        try settings.validate()
        let data = try JSONEncoder().encode(settings)
        guard data.count <= 8192 else { throw FreezeCutError(L("Could not save FreezeCut settings. %1", directory.path)) }
        try Files.privateDirectory(directory)
        try Files.write(data, to: directory.appending(path: "settings.json"))
    }
}
