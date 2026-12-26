import AppKit

enum Destination: String, Sendable {
    case editor, library, settings, welcome, tray
}

enum Command: Equatable {
    case open(Destination)
    case capture(region: Bool, output: URL?, preview: Bool)
    case help, version

    static let usage = """
        Capture and annotate screenshots.

        FreezeCut [--tray]
        FreezeCut library | settings | welcome
        FreezeCut capture full|region [--output <file.png>] [--no-preview]
        """

    static func parse(_ args: [String]) throws -> Command {
        var positional: [String] = []
        var output: String?
        var preview = true
        var tray = false
        var remaining = args.makeIterator()
        func invalid(_ reason: String) -> FreezeCutError { FreezeCutError(reason + "\nUse --help for usage.") }

        while let arg = remaining.next() {
            switch arg {
            case "-h", "--help", "-?": return .help
            case "-v", "--version": return .version
            case "--no-preview": preview = false
            case "--tray": tray = true
            case "-o", "--output":
                guard let path = remaining.next(), output == nil else { throw invalid("Expected one PNG path.") }
                output = path
            case "-NSDocumentRevisionsDebugMode", "-ApplePersistenceIgnoreState", "-NSOpen", "-NSShowNonLocalizedStrings":
                _ = remaining.next()
            default:
                if arg.hasPrefix("-psn_") { continue }
                if arg.hasPrefix("--output="), output == nil { output = String(arg.dropFirst(9)) }
                else if arg.hasPrefix("-") { throw invalid("Unknown option \(arg).") }
                else { positional.append(arg) }
            }
        }
        if tray && !positional.isEmpty { throw invalid("Use --tray without a command.") }
        if positional.first == "capture" {
            guard positional.count == 2, ["region", "full"].contains(positional[1]) else {
                throw invalid("The capture mode must be 'full' or 'region'.")
            }
            guard preview || output != nil else { throw invalid("--no-preview requires --output <file.png>.") }
            let url = output.map { URL(filePath: $0) }
            if let url, url.pathExtension.lowercased() != "png" {
                throw invalid("The --output path must end in .png.")
            }
            return .capture(region: positional[1] == "region", output: url, preview: preview)
        }
        guard output == nil, preview else { throw invalid("--output and --no-preview require the capture command.") }
        if positional.isEmpty { return .open(tray ? .tray : .editor) }
        guard positional.count == 1, let destination = Destination(rawValue: positional[0]),
              [.settings, .library, .welcome].contains(destination) else {
            throw invalid("Expected 'library', 'settings', 'welcome', 'capture full' or 'capture region'.")
        }
        return .open(destination)
    }
}

func diagnostic(_ message: String) {
    FileHandle.standardError.write(Data("freezecut: \(message)\n".utf8))
}

/// Capture commands run independently. Desktop invocations only forward a window name.
@MainActor
final class DesktopInstance: NSObject {
    private static let name = Notification.Name((Bundle.main.bundleIdentifier ?? "io.github.xopoko.Frameline") + ".activateWindow")
    private var lock: FileHandle?
    var onOpen: ((Destination) -> Void)?

    func acquire(_ destination: Destination, at root: URL) throws -> Bool {
        try Files.privateDirectory(root)
        let path = root.appending(path: ".desktop.lock").path
        let descriptor = open(path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        lock = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let center = DistributedNotificationCenter.default()
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK else { throw CocoaError(.fileLocking) }
            if destination != .tray {
                center.postNotificationName(Self.name, object: destination.rawValue, userInfo: nil, deliverImmediately: true)
            }
            return false
        }
        center.addObserver(self, selector: #selector(receive), name: Self.name, object: nil, suspensionBehavior: .deliverImmediately)
        return true
    }

    @objc private func receive(_ notice: Notification) {
        guard let value = notice.object as? String, let destination = Destination(rawValue: value) else { return }
        onOpen?(destination)
    }

    func close() {
        DistributedNotificationCenter.default().removeObserver(self)
        try? lock?.close()
        lock = nil
    }
}

@main
enum FreezeCutMain {
    @MainActor static func main() {
        do {
            let command = try Command.parse(Array(CommandLine.arguments.dropFirst()))
            switch command {
            case .help:
                print(Command.usage)
            case .version:
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                print("FreezeCut " + (version ?? "development"))
            case .open, .capture:
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                let controller = Application(command: command)
                if case .open(let destination) = command,
                   try !controller.instance.acquire(destination, at: Profile.root) { return }
                app.delegate = controller
                withExtendedLifetime(controller) { app.run() }
                exit(controller.exitCode)
            }
        } catch {
            diagnostic(error.localizedDescription)
            exit(1)
        }
    }
}
