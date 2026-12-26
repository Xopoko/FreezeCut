import Foundation

struct FreezeCutError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Languages {
    static let directory: URL = {
        if let folder = Bundle.main.resourceURL?.appending(path: "i18n"),
           FileManager.default.fileExists(atPath: folder.path) { return folder }
        #if DEBUG
        return URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../resources/i18n").standardizedFileURL
        #else
        return Bundle.main.bundleURL.appending(path: "Contents/Resources/i18n")
        #endif
    }()

    static let all: [(code: String, name: String)] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let names = ["zh-Hans": "简体中文", "zh-Hant": "繁體中文", "pt-BR": "Português (Brasil)",
                     "id": "Bahasa Indonesia", "es": "Español"]
        let choices = files.filter { $0.hasSuffix(".json") }.map { file in
            let code = String(file.dropLast(5))
            let locale = Locale(identifier: code)
            let title = names[code] ?? locale.localizedString(forLanguageCode: code) ?? code
            return (code: code, name: title.prefix(1).uppercased(with: locale) + title.dropFirst())
        }
        return [("en", "English")] + choices.sorted { $0.name < $1.name }
    }()

    static let current: String = {
        guard let data = try? Files.read(Profile.root.appending(path: "settings.json"), limit: 8192),
              let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["language"] as? String,
              all.contains(where: { $0.code == code }) else { return "en" }
        return code
    }()

    static let messages: [String: String] = {
        guard current != "en", let data = try? Data(contentsOf: directory.appending(path: current + ".json")),
              let catalog = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return catalog
    }()
}

func L(_ key: String, _ arguments: String...) -> String {
    let format = Languages.messages[key] ?? key
    guard !arguments.isEmpty else { return format }
    var result = ""
    var remaining = format[...]
    while let percent = remaining.firstIndex(of: "%") {
        let after = remaining.index(after: percent)
        result += remaining[..<percent]
        remaining = remaining[after...]
        if let n = remaining.first?.wholeNumberValue, (1...arguments.count).contains(n) {
            result += arguments[n - 1]
            remaining = remaining.dropFirst()
        } else {
            result += "%"
        }
    }
    return result + remaining
}
