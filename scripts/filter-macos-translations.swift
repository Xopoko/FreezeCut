import Foundation

// Windows and Linux share the same source catalogs. Only bundle strings used by the Mac app.
let args = CommandLine.arguments
guard args.count >= 4 else {
    fatalError("Expected the Swift source directory, destination and at least one translation catalog.")
}
let sources = URL(filePath: args[1])
let destination = URL(filePath: args[2])
let decoder = JSONDecoder()
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

guard let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
    throw CocoaError(.fileReadNoSuchFile)
}
var keys = Set<String>()
for case let file as URL in files where file.pathExtension == "swift" {
    let source = try String(contentsOf: file, encoding: .utf8)
        .replacingOccurrences(of: #"(?m)^\s*//.*$"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"(?<!\\)"\s*\+\s*""#, with: "", options: .regularExpression)
    for match in source.matches(of: #/"(?:[^"\\\n]|\\.)*"/#) {
        if let key = try? decoder.decode(String.self, from: Data(match.output.utf8)) {
            keys.insert(key)
        }
    }
}

for path in args.dropFirst(3) {
    let file = URL(filePath: path)
    let messages = try decoder.decode([String: String].self, from: Data(contentsOf: file))
    let used = messages.filter { keys.contains($0.key) }
    guard !used.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    try encoder.encode(used).write(to: destination.appending(path: file.lastPathComponent))
}
