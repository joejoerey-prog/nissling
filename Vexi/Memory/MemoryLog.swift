import Foundation

// Someone who shares the memory folder can plant a link there that leads to a private file,
// so Vexi's fixed files are never read or written through one.
extension URL {
    var isSymbolicLink: Bool {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }
}

struct PlantedLinkError: Error {}

// Write-ahead log of changes Vexi makes to memory notes. Each entry is written before the
// change, with the note's text as it was (`before`), so the newest change can be undone.
// Vexi/Log.md is plain Markdown that the user can read and edit in Obsidian.
struct MemoryLog: Sendable {
    struct Entry: Equatable, Sendable {
        let id: UUID
        let date: Date
        let summary: String
        let before: String?
    }

    let fileURL: URL
    private let now: @Sendable () -> Date

    init(fileURL: URL, now: @escaping @Sendable () -> Date = { .now }) {
        self.fileURL = fileURL
        self.now = now
    }

    private static let header = """
    # Nissling log

    Nissling writes each change to a memory note here before making it, so the newest change can be undone. Lines Nissling does not understand are ignored.

    """
    private static let fence = "~~~~"
    private static let maxSummary = 200

    // Appends one entry. The file is rewritten with .atomic, which writes a temporary file and
    // replaces the original, so a crash never leaves a half-written log.
    func append(summary: String, before: String?) throws {
        let fileManager = FileManager.default
        if fileURL.isSymbolicLink { throw PlantedLinkError() }
        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text: String
        if fileManager.fileExists(atPath: fileURL.path) {
            // Throws rather than overwrites when the existing log can't be read.
            text = try String(contentsOf: fileURL, encoding: .utf8)
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        } else {
            text = Self.header + "\n"
        }
        let stamp = Self.formatter().string(from: now())
        text += "- \(stamp) — \(Self.flatten(summary)) <!-- id:\(UUID().uuidString) -->\n"
        if let before {
            let body = before.components(separatedBy: "\n").map(Self.escape).joined(separator: "\n")
            text += "\(Self.fence)\n\(body)\n\(Self.fence)\n"
        }
        try Data(text.utf8).write(to: fileURL, options: .atomic)
    }

    // Every entry the log understands, oldest first. A missing file gives no entries.
    func entries() -> [Entry] {
        guard !fileURL.isSymbolicLink, let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        let lines = text.components(separatedBy: "\n")
        var result: [Entry] = []
        var index = 0
        while index < lines.count {
            let head = Self.parseHead(lines[index])
            index += 1
            guard let head else { continue }
            if index < lines.count, lines[index] == Self.fence {
                // An entry whose fence is never closed is ignored.
                guard let close = lines[(index + 1)...].firstIndex(of: Self.fence) else { continue }
                let before = lines[(index + 1)..<close].map(Self.unescape).joined(separator: "\n")
                result.append(Entry(id: head.id, date: head.date, summary: head.summary, before: before))
                index = close + 1
            } else {
                result.append(Entry(id: head.id, date: head.date, summary: head.summary, before: nil))
            }
        }
        return result
    }

    // The newest entry that has a before text, for undo.
    func lastEntryWithBefore() -> Entry? {
        entries().last { $0.before != nil }
    }

    private static func formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    // One line only: newlines become spaces, then the summary is cut to 200 characters.
    private static func flatten(_ summary: String) -> String {
        String(summary.components(separatedBy: .newlines).joined(separator: " ").prefix(maxSummary))
    }

    // A body line that is only fence characters (after any spaces) gets one space in front,
    // so the closing fence is always the first line that is exactly "~~~~".
    private static func escape(_ line: String) -> String {
        line.drop(while: { $0 == " " }) == fence ? " " + line : line
    }

    private static func unescape(_ line: String) -> String {
        guard line.hasPrefix(" "), line.dropFirst().drop(while: { $0 == " " }) == fence else { return line }
        return String(line.dropFirst())
    }

    // Parses "- <date> — <summary> <!-- id:<UUID> -->". Anything else returns nil.
    private static func parseHead(_ line: String) -> (id: UUID, date: Date, summary: String)? {
        guard line.hasPrefix("- "), line.hasSuffix(" -->"),
              let dash = line.range(of: " — "),
              let open = line.range(of: " <!-- id:", options: .backwards),
              open.lowerBound >= dash.upperBound,
              dash.lowerBound >= line.index(line.startIndex, offsetBy: 2) else { return nil }
        let dateText = String(line[line.index(line.startIndex, offsetBy: 2)..<dash.lowerBound])
        guard let date = formatter().date(from: dateText) else { return nil }
        let idStart = open.upperBound
        let idEnd = line.index(line.endIndex, offsetBy: -4)
        guard idStart <= idEnd, let id = UUID(uuidString: String(line[idStart..<idEnd])) else { return nil }
        return (id, date, String(line[dash.upperBound..<open.lowerBound]))
    }
}
