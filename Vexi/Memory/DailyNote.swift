import Foundation

// Milestone 20c F1: one note per day in `Vexi/Daily/DD-MM-YYYY.md` in the memory vault, with that
// day's calendar titles and `note:` lines. Local only, off by default, never overwrites a file.
// Every line goes through SecretFilter. Pure: callers fetch the events.
enum DailyNote {
    enum Outcome: Equatable, Sendable {
        case written
        case exists
        case off
        case noVault
        case failed
        case calendarUnavailable
    }

    static let offLine = "Daily notes are off. Turn on \"Write daily notes\" in Settings → Memory."

    static func reply(for outcome: Outcome, day: Date = Date(), calendar: Calendar = .current) -> String {
        switch outcome {
        case .written: return "Wrote Daily/\(fileName(for: day, calendar: calendar))."
        case .exists: return "Today's daily note is already there. I don't change it."
        case .off: return offLine
        case .noVault: return "No memory folder set, so there's nowhere to put it. Pick one in Settings → Memory."
        case .failed: return "Couldn't write the daily note. Check the memory folder still exists."
        case .calendarUnavailable: return "Calendar isn't available. Allow access or turn off the Calendar switch, then try again."
        }
    }

    // UK order: DD-MM-YYYY.md
    static func fileName(for day: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.day, .month, .year], from: day)
        return String(format: "%02d-%02d-%04d.md", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
    }

    static func fileURL(for day: Date, vaultRoot: URL, calendar: Calendar = .current) -> URL {
        AppFolder.url(in: vaultRoot)
            .appending(path: "Daily", directoryHint: .isDirectory)
            .appending(path: fileName(for: day, calendar: calendar))
    }

    static func exists(day: Date, vaultRoot: URL, calendar: Calendar = .current) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: day, vaultRoot: vaultRoot, calendar: calendar).path)
    }

    // Lines QuickNote wrote that day, as "- HH:mm text". QuickNote lines read "- DD/MM/YYYY HH:mm text".
    static func inboxLines(_ inbox: String, on day: Date, calendar: Calendar = .current) -> [String] {
        let parts = calendar.dateComponents([.day, .month, .year], from: day)
        let prefix = String(format: "- %02d/%02d/%04d ", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
        return inbox.components(separatedBy: .newlines).compactMap { line in
            guard line.hasPrefix(prefix) else { return nil }
            var rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if rest.hasSuffix(InboxTriage.doneSuffix) {  // show the original text, not the triage mark
                rest = String(rest.dropLast(InboxTriage.doneSuffix.count)).trimmingCharacters(in: .whitespaces)
            }
            return rest.isEmpty || SecretFilter.containsSecret(rest) ? nil : "- " + rest
        }
    }

    static func text(day: Date, events: [CalendarItem], noteLines: [String], calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.day, .month, .year], from: day)
        let heading = String(format: "%02d/%02d/%04d", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
        // EventKit returns one item per calendar copy of an event, so keep the first of each.
        var seen = Set<String>()
        let unique = events.filter { item in
            let title = item.title.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            return seen.insert("\(item.start.timeIntervalSince1970)|\(item.isAllDay)|\(title)").inserted
        }
        let eventLines = unique.sorted { $0.start < $1.start }.compactMap { item -> String? in
            let title = item.title.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            if title.isEmpty || SecretFilter.containsSecret(title) { return nil }
            if item.isAllDay { return "- All day: \(title)" }
            let time = calendar.dateComponents([.hour, .minute], from: item.start)
            return String(format: "- %02d:%02d %@", time.hour ?? 0, time.minute ?? 0, title)
        }
        let safeNotes = noteLines.filter { !SecretFilter.containsSecret($0) }
        let none = "Nothing recorded."
        return """
            # \(heading)

            ## Calendar

            \(eventLines.isEmpty ? none : eventLines.joined(separator: "\n"))

            ## Notes

            \(safeNotes.isEmpty ? none : safeNotes.joined(separator: "\n"))

            """
    }

    // Writes the day's note unless the switch is off or the file is already there. Never overwrites.
    static func write(day: Date, vaultRoot: URL?, enabled: Bool, events: [CalendarItem],
                      calendar: Calendar = .current) -> Outcome {
        guard enabled else { return .off }
        guard let vaultRoot else { return .noVault }
        let file = fileURL(for: day, vaultRoot: vaultRoot, calendar: calendar)
        if FileManager.default.fileExists(atPath: file.path) { return .exists }
        let inboxURL = AppFolder.url(in: vaultRoot).appending(path: "Inbox.md")
        let inbox = inboxURL.isSymbolicLink ? "" : (try? String(contentsOf: inboxURL, encoding: .utf8)) ?? ""
        let body = text(day: day, events: events, noteLines: inboxLines(inbox, on: day, calendar: calendar),
                        calendar: calendar)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: file, options: .withoutOverwriting)
            return .written
        } catch {
            return FileManager.default.fileExists(atPath: file.path) ? .exists : .failed
        }
    }
}
