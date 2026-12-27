import Foundation

// Milestone 11c: which scripts Vexi can run. Only files directly in the Application Scripts
// folder count: no sub-folders, nothing hidden, no symbolic link that points outside it.
// Vexi never writes anything in that folder; only the user puts scripts there.
struct TaskItem: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case executable, appleScript, workflow, shortcut }

    let name: String
    let url: URL
    let kind: Kind
    // For a .shortcut file: the Shortcut's name (its first non-empty line).
    var shortcutName: String? = nil
}

enum TaskLibrary {
    // ~/Library/Application Scripts/com.joerey.vexi/ (Vexi is not sandboxed).
    static func folder() -> URL {
        (try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Scripts/com.joerey.vexi", isDirectory: true)
    }

    // For Settings' "Open Scripts Folder": makes the folder if it isn't there.
    @discardableResult
    static func createFolder() -> URL {
        let url = folder()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func list(in folder: URL) -> [TaskItem] {
        let fileManager = FileManager.default
        let root = folder.resolvingSymlinksInPath()
        guard let urls = try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return [] }
        var items: [TaskItem] = []
        for url in urls {
            // The real file must sit directly in the folder, so a link can't point elsewhere.
            let target = url.resolvingSymlinksInPath()
            guard target.deletingLastPathComponent().path == root.path else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: target.path, isDirectory: &isDirectory) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            guard !name.isEmpty else { continue }
            switch url.pathExtension.lowercased() {
            case "scpt", "applescript":
                if !isDirectory.boolValue { items.append(TaskItem(name: name, url: target, kind: .appleScript)) }
            case "workflow":
                if isDirectory.boolValue { items.append(TaskItem(name: name, url: target, kind: .workflow)) }
            case "shortcut":
                if !isDirectory.boolValue, let shortcut = shortcutName(in: target) {
                    items.append(TaskItem(name: name, url: target, kind: .shortcut, shortcutName: shortcut))
                }
            default:
                if !isDirectory.boolValue, fileManager.isExecutableFile(atPath: target.path) {
                    items.append(TaskItem(name: name, url: target, kind: .executable))
                }
            }
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func shortcutName(in file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    // What to launch. The argument is ONE argv entry and never goes through a shell;
    // a leading "~/" becomes the home folder.
    static func command(for item: TaskItem, argument: String?, home: URL) -> (executable: URL, arguments: [String]) {
        var arg = argument?.trimmingCharacters(in: .whitespacesAndNewlines)
        if arg == "~" { arg = home.path } else if let text = arg, text.hasPrefix("~/") { arg = home.path + "/" + text.dropFirst(2) }
        if arg?.isEmpty == true { arg = nil }
        switch item.kind {
        case .executable:
            return (item.url, arg.map { [$0] } ?? [])
        case .appleScript:
            return (URL(fileURLWithPath: "/usr/bin/osascript"), [item.url.path] + (arg.map { [$0] } ?? []))
        case .workflow:
            return (URL(fileURLWithPath: "/usr/bin/automator"), (arg.map { ["-i", $0] } ?? []) + [item.url.path])
        case .shortcut:
            return (URL(fileURLWithPath: "/usr/bin/shortcuts"),
                    ["run", item.shortcutName ?? item.name] + (arg.map { ["-i", $0] } ?? []))
        }
    }

    // "resize photos" finds "resize-photos": case, spaces, dashes and underscores don't matter.
    static func key(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").joined(separator: " ")
    }

    static func match(_ name: String, in items: [TaskItem]) -> TaskItem? {
        let wanted = key(name)
        return items.first { key($0.name) == wanted }
    }
}
