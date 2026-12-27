import Foundation

// Milestone 6b: the history archive. Each whole day of history is written as one plain
// Markdown note, `Vexi/History/2026-09-03.md`, in the user's memory vault, so Obsidian can
// search it and Vexi's chat can answer about older dates. The notes are the source of
// truth; a separate search index (SQLite, in Vexi's container) is rebuilt from them.
// Notes are only ever created, never overwritten, and are never memories.
final class HistoryArchive {
    enum ArchiveError: Error, Equatable {
        case cannotCreateFolder
        case cannotWrite
        case verifyFailed
        case existingNoteIsEmpty(String)
    }

    enum WriteResult: Equatable {
        case written
        case alreadyThere
    }

    let folder: URL
    private let index: HistoryStore?
    // Parsed notes by file name, reused while a file's modification date is unchanged.
    private var cache: [String: (modified: Date, entries: [HistoryEntry])] = [:]
    // Moves a file to the Bin. Unit tests replace it so they don't fill the user's Bin.
    var moveToBin: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    // `index` is the disposable search index; nil means a throwaway in-memory one.
    init(folder: URL, indexFileURL: URL?) {
        self.folder = folder
        index = try? HistoryStore(fileURL: indexFileURL)
    }

    // MARK: - File names and days

    // "2026-09-03", in the user's calendar.
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func isDayNoteName(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}\.md$"#, options: .regularExpression) != nil
    }

    func noteURL(forDayKey key: String) -> URL {
        folder.appending(path: key + ".md")
    }

    // MARK: - The note format

    static let sourceLine = "source: Vexi history"
    static let excludedLabel = ActivityLog.excludedName
    static let awayLabel = "Away"

    // Backslash-escapes what would break the table or make Obsidian links, tags or HTML.
    static let escaped: Set<Character> = ["\\", "|", "[", "]", "#", "<"]

    static func escape(_ text: String) -> String {
        var result = ""
        for character in normalised(text) {
            if escaped.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    static func unescape(_ text: String) -> String {
        var result = ""
        var pending = false
        for character in text {
            if pending {
                result.append(character)
                pending = false
            } else if character == "\\" {
                pending = true
            } else {
                result.append(character)
            }
        }
        if pending { result.append("\\") }
        return result
    }

    // One line, trimmed: what a title becomes in the note, and what it's compared against.
    static func normalised(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func timeFormatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm"
        return formatter
    }

    // The day's note. Excluded entries carry no name or title, away time is just "Away".
    static func markdown(day: Date, entries: [HistoryEntry], calendar: Calendar = .current) -> String {
        let time = timeFormatter(calendar)
        let heading = DateFormatter()
        heading.calendar = calendar
        heading.timeZone = calendar.timeZone
        heading.locale = Locale(identifier: "en_GB")
        heading.dateFormat = "EEEE d MMMM yyyy"
        var lines = [
            "---",
            "date: \(dayKey(day, calendar: calendar))",
            sourceLine,
            "---",
            "# \(heading.string(from: day))",
            "",
            "| Time | App | Window |",
            "|---|---|---|",
        ]
        for entry in entries.sorted(by: { $0.start < $1.start }) {
            let app: String
            let title: String
            switch entry.kind {
            case .excluded: (app, title) = (excludedLabel, "")
            case .away: (app, title) = (awayLabel, "")
            case .app: (app, title) = (escape(entry.appName), escape(entry.title ?? ""))
            }
            lines.append("| \(time.string(from: entry.start))–\(time.string(from: entry.end)) | \(app) | \(title) |")
        }
        lines += ["", "## Totals"]
        let totals = HistoryQuery.totals(entries, in: DateInterval(start: .distantPast, end: .distantFuture))
        for total in totals {
            let name = total.appName == ActivityLog.awayName ? awayLabel : escape(total.appName)
            lines.append("- \(name): \(HistoryQuery.minutes(total.seconds))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // The entries in a note, read back. Lines that aren't table rows are ignored, so a
    // note the user has added to or edited still reads.
    static func parse(_ markdown: String, calendar: Calendar = .current) -> [HistoryEntry] {
        var dateText: String?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("date:") {
                dateText = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard let dateText, let day = date(fromKey: dateText, calendar: calendar) else { return [] }
        var entries: [HistoryEntry] = []
        for line in markdown.split(separator: "\n") {
            let cells = splitRow(String(line))
            guard cells.count >= 2, let range = parseTimes(cells[0], on: day, calendar: calendar) else { continue }
            let app = unescape(cells[1])
            let title = cells.count > 2 ? unescape(cells[2]) : ""
            let kind: HistoryEntry.Kind = app == excludedLabel && title.isEmpty ? .excluded
                : app == awayLabel && title.isEmpty ? .away : .app
            entries.append(HistoryEntry(appName: app, title: title.isEmpty ? nil : title,
                                        start: range.start, end: range.end, kind: kind))
        }
        return entries
    }

    static func date(fromKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, key.count == 10 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    // A table row's cells, split on pipes that aren't escaped.
    static func splitRow(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return [] }
        var cells: [String] = []
        var current = ""
        var pending = false
        for character in trimmed.dropFirst() {
            if pending {
                current.append("\\")
                current.append(character)
                pending = false
            } else if character == "\\" {
                pending = true
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        // The text after the last pipe is only kept if there's something there.
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { cells.append(tail) }
        return cells
    }

    // "09:12–10:40" on the given day; an end before the start means it ran past midnight.
    static func parseTimes(_ text: String, on day: Date, calendar: Calendar) -> (start: Date, end: Date)? {
        let parts = text.split(separator: "–", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let start = clock(parts[0], on: day, calendar: calendar),
              var end = clock(parts[1], on: day, calendar: calendar) else { return nil }
        if end < start { end = calendar.date(byAdding: .day, value: 1, to: end) ?? end }
        return (start, end)
    }

    private static func clock(_ text: String, on day: Date, calendar: Calendar) -> Date? {
        let numbers = text.split(separator: ":").compactMap { Int($0) }
        guard numbers.count == 2, (0...23).contains(numbers[0]), (0...59).contains(numbers[1]) else { return nil }
        return calendar.date(bySettingHour: numbers[0], minute: numbers[1], second: 0, of: day)
    }

    // MARK: - Writing

    // Writes the day's note and checks it by reading it back. Never overwrites: a note that
    // already exists (after a crash, or one the user edited) is left alone, and counts as
    // archived only if it holds at least one row. Throws if nothing safe was written.
    @discardableResult
    func write(day: Date, entries: [HistoryEntry], calendar: Calendar = .current) throws -> WriteResult {
        let key = Self.dayKey(day, calendar: calendar)
        let url = noteURL(forDayKey: key)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ArchiveError.cannotCreateFolder
        }
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = (try? String(contentsOf: url, encoding: .utf8)).map { Self.parse($0, calendar: calendar) } ?? []
            guard !existing.isEmpty else { throw ArchiveError.existingNoteIsEmpty(key + ".md") }
            return .alreadyThere
        }
        // Written beside the note under a hidden name, then moved into place: the move fails
        // if the note appeared meanwhile, and a crash never leaves half a note.
        let temporary = folder.appending(path: ".\(key).md.tmp")
        do {
            try Data(Self.markdown(day: day, entries: entries, calendar: calendar).utf8).write(to: temporary, options: .atomic)
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw ArchiveError.cannotWrite
        }
        guard verify(url, against: entries, calendar: calendar) else { throw ArchiveError.verifyFailed }
        return .written
    }

    // The note on disk must give back the same rows: same count, apps and titles.
    private func verify(_ url: URL, against entries: [HistoryEntry], calendar: Calendar) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let parsed = Self.parse(text, calendar: calendar)
        let wanted = entries.sorted { $0.start < $1.start }
        guard parsed.count == wanted.count else { return false }
        for (read, original) in zip(parsed, wanted) {
            let title = original.title.map(Self.normalised).flatMap { $0.isEmpty ? nil : $0 }
            guard read.kind == original.kind, read.appName == Self.normalised(original.appName), read.title == title else { return false }
        }
        return true
    }

    // MARK: - Reading and searching

    // The day notes, by file name. Only files named like a date are Vexi's.
    func noteNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(Self.isDayNoteName).sorted()
    }

    // Rebuilds the search index from the notes if any changed. Returns the number of notes.
    @discardableResult
    func refresh(calendar: Calendar = .current) -> Int {
        let names = noteNames()
        var next: [String: (modified: Date, entries: [HistoryEntry])] = [:]
        var changed = Set(cache.keys) != Set(names)
        for name in names {
            let url = folder.appending(path: name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if let cached = cache[name], cached.modified == modified {
                next[name] = cached
            } else {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                next[name] = (modified, Self.parse(text, calendar: calendar))
                changed = true
            }
        }
        cache = next
        if changed {
            try? index?.rebuild(with: names.flatMap { next[$0]?.entries ?? [] })
        }
        return names.count
    }

    func entries(in interval: DateInterval) -> [HistoryEntry] {
        refresh()
        return index?.entries(in: interval, limit: 100_000) ?? []
    }

    func search(_ text: String, in interval: DateInterval?) -> [HistoryEntry] {
        refresh()
        return index?.search(text, in: interval, limit: 500) ?? []
    }

    // MARK: - Deleting

    // Moves Vexi's day notes to the Bin. Nothing else in the folder, or the vault, is touched.
    func trashAll() throws {
        for name in noteNames() {
            try moveToBin(folder.appending(path: name))
        }
        cache = [:]
        try index?.rebuild(with: [])
    }
}
