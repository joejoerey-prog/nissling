import Foundation

// Milestone 12a stage 2: Safari visits written as day notes, `Vexi/History/Safari/2026-10-27.md`,
// in the user's memory vault. Same rules as HistoryArchive: notes are only created, never
// overwritten, and are never memories. Privacy: the note holds the time, page title and site
// (host) only, never the full address; excluded sites and secret-looking pages are dropped.
struct SafariArchiveRow: Equatable, Sendable {
    let time: Date
    let title: String
    let host: String
}

final class SafariArchive {
    static let sourceLine = "source: Vexi Safari history"

    let folder: URL
    // Moves a file to the Bin. Unit tests replace it so they don't fill the user's Bin.
    var moveToBin: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    init(folder: URL) {
        self.folder = folder
    }

    func noteURL(forDayKey key: String) -> URL {
        folder.appending(path: key + ".md")
    }

    func hasNote(for day: Date, calendar: Calendar = .current) -> Bool {
        FileManager.default.fileExists(atPath: noteURL(forDayKey: HistoryArchive.dayKey(day, calendar: calendar)).path)
    }

    // MARK: - Filtering

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // One day's visits as rows: excluded sites and secret-looking addresses or titles dropped;
    // the same title on the same site kept once, the earliest; oldest first.
    static func rows(for visits: [SafariVisit], excludedDomains: [String]) -> [SafariArchiveRow] {
        var seen = Set<String>()
        var result: [SafariArchiveRow] = []
        for visit in visits.sorted(by: { $0.time < $1.time }) {
            guard !excludedDomains.contains(where: { ExclusionList.host(visit.host, isOn: $0) }),
                  !SecretFilter.containsSecret(visit.url), !SecretFilter.containsSecret(visit.title) else { continue }
            let title = HistoryArchive.normalised(visit.title)
            guard seen.insert(folded(title) + "\u{0}" + folded(visit.host)).inserted else { continue }
            result.append(SafariArchiveRow(time: visit.time, title: title, host: visit.host))
        }
        return result
    }

    // MARK: - The note format

    private static func formatter(_ calendar: Calendar, _ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = format
        return formatter
    }

    static func markdown(day: Date, rows: [SafariArchiveRow], calendar: Calendar = .current) -> String {
        let time = formatter(calendar, "HH:mm")
        var lines = [
            "---",
            "date: \(HistoryArchive.dayKey(day, calendar: calendar))",
            sourceLine,
            "---",
            "# \(formatter(calendar, "EEEE d MMMM yyyy").string(from: day))",
            "",
            "| Time | Page | Site |",
            "|---|---|---|",
        ]
        for row in rows.sorted(by: { $0.time < $1.time }) {
            lines.append("| \(time.string(from: row.time)) | \(HistoryArchive.escape(row.title)) | \(HistoryArchive.escape(row.host)) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // The rows in a note, read back. Lines that aren't table rows are ignored, so a note the
    // user has added to still reads.
    static func parse(_ markdown: String, calendar: Calendar = .current) -> [SafariArchiveRow] {
        var dateText: String?
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("date:") {
                dateText = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard let dateText, let day = HistoryArchive.date(fromKey: dateText, calendar: calendar) else { return [] }
        var rows: [SafariArchiveRow] = []
        for line in markdown.split(separator: "\n") {
            let cells = HistoryArchive.splitRow(String(line))
            guard cells.count >= 2, let time = clock(cells[0], on: day, calendar: calendar) else { continue }
            rows.append(SafariArchiveRow(time: time, title: HistoryArchive.unescape(cells[1]),
                                         host: cells.count > 2 ? HistoryArchive.unescape(cells[2]) : ""))
        }
        return rows
    }

    private static func clock(_ text: String, on day: Date, calendar: Calendar) -> Date? {
        let numbers = text.split(separator: ":").compactMap { Int($0) }
        guard numbers.count == 2, text.count == 5, (0...23).contains(numbers[0]), (0...59).contains(numbers[1]) else { return nil }
        return calendar.date(bySettingHour: numbers[0], minute: numbers[1], second: 0, of: day)
    }

    // MARK: - Writing

    // Writes the day's note and checks it by reading it back. Never overwrites: a note that
    // already exists is left alone, and counts as archived only if it holds at least one row.
    @discardableResult
    func write(day: Date, rows: [SafariArchiveRow], calendar: Calendar = .current) throws -> HistoryArchive.WriteResult {
        // Callers skip empty days; an empty note would look like a failed one.
        guard !rows.isEmpty else { throw HistoryArchive.ArchiveError.cannotWrite }
        let key = HistoryArchive.dayKey(day, calendar: calendar)
        let url = noteURL(forDayKey: key)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw HistoryArchive.ArchiveError.cannotCreateFolder
        }
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = (try? String(contentsOf: url, encoding: .utf8)).map { Self.parse($0, calendar: calendar) } ?? []
            guard !existing.isEmpty else { throw HistoryArchive.ArchiveError.existingNoteIsEmpty(key + ".md") }
            return .alreadyThere
        }
        // Hidden temp file, then a move: the move fails if the note appeared meanwhile.
        let temporary = folder.appending(path: ".\(key).md.tmp")
        do {
            try Data(Self.markdown(day: day, rows: rows, calendar: calendar).utf8).write(to: temporary, options: .atomic)
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw HistoryArchive.ArchiveError.cannotWrite
        }
        guard verify(url, against: rows, calendar: calendar) else { throw HistoryArchive.ArchiveError.verifyFailed }
        return .written
    }

    // The note on disk must give back the same rows: same count, titles and sites.
    private func verify(_ url: URL, against rows: [SafariArchiveRow], calendar: Calendar) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let parsed = Self.parse(text, calendar: calendar)
        let wanted = rows.sorted { $0.time < $1.time }
        guard parsed.count == wanted.count else { return false }
        return zip(parsed, wanted).allSatisfy {
            $0.title == HistoryArchive.normalised($1.title) && $0.host == HistoryArchive.normalised($1.host)
        }
    }

    // MARK: - Reading and searching

    // The day notes, by file name. Only files named like a date are Vexi's.
    func noteNames() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(HistoryArchive.isDayNoteName).sorted()
    }

    // Rows inside the interval, oldest first; only notes whose day overlaps it are read.
    func rows(in interval: DateInterval, calendar: Calendar = .current) -> [SafariArchiveRow] {
        var result: [SafariArchiveRow] = []
        for name in noteNames() {
            guard let start = HistoryArchive.date(fromKey: String(name.dropLast(3)), calendar: calendar),
                  let end = calendar.date(byAdding: .day, value: 1, to: start),
                  start < interval.end, end > interval.start,
                  let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else { continue }
            result += Self.parse(text, calendar: calendar).filter { $0.time >= interval.start && $0.time < interval.end }
        }
        return result.sorted { $0.time < $1.time }
    }

    // shortcut: reads note files on each search, no index; add one if more than about a year of notes gets slow.
    func search(_ words: [String], in interval: DateInterval?, calendar: Calendar = .current) -> [SafariArchiveRow] {
        let wanted = words.map(Self.folded)
        let all = interval ?? DateInterval(start: .distantPast, end: .distantFuture)
        return rows(in: all, calendar: calendar).filter { row in
            let haystack = Self.folded(row.title + " " + row.host)
            return wanted.allSatisfy { haystack.contains($0) }
        }
    }

    // MARK: - Deleting

    // Moves Vexi's Safari day notes to the Bin. Nothing else in the folder, or the vault, is touched.
    func trashAll() throws {
        for name in noteNames() {
            try moveToBin(folder.appending(path: name))
        }
    }
}
