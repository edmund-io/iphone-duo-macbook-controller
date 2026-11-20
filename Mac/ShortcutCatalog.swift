import Foundation

enum ShortcutCatalog {
    enum CLIError: LocalizedError {
        case list, run
        var errorDescription: String? {
            switch self {
            case .list: return "The Mac couldn’t read its shortcuts. Open Shortcuts on the Mac and try again."
            case .run: return "The shortcut didn’t finish successfully. Check the Shortcuts app on the Mac."
            }
        }
    }

    /// 'shortcuts list --show-identifiers' prints one "name (identifier)" per line.
    /// Parsing only the final suffix preserves names with spaces and parentheses.
    static func parse(_ output: String) -> [MacShortcut] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line -> MacShortcut? in
            guard line.last == ")", let separator = line.range(of: " (", options: .backwards) else { return nil }
            let rawID = String(line[separator.upperBound..<line.index(before: line.endIndex)])
            guard let id = UUID(uuidString: rawID)?.uuidString, seen.insert(id).inserted else { return nil }
            let name = String(line[..<separator.lowerBound])
            guard !name.isEmpty else { return nil }
            return MacShortcut(id: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func list() throws -> [MacShortcut] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list", "--show-identifiers"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { throw CLIError.list }
        return parse(text)
    }

    static func select(id: String, from catalog: [MacShortcut]) -> MacShortcut? {
        catalog.first { $0.id == id }
    }

    static func run(_ shortcut: MacShortcut) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", shortcut.id]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CLIError.run }
    }
}
