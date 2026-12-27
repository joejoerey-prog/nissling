import Foundation

// Milestone 20c F2: plans what to do with pending lines in Vexi/Inbox.md. Fixed rules only, no model.
// A line the reminder parser can set becomes a reminder; any other line becomes a note file.
// Pure: it never reads or writes files and never marks a line. The caller does the work, then calls
// `marked` for the lines that really succeeded, so a failed reminder stays pending for the next run.
enum InboxTriage {
    static let doneSuffix = " [triaged]"
    static let maxPerRun = 20

    enum Action: Equatable, Sendable {
        case reminder(due: Date, text: String)
        case note(fileName: String, body: String)
    }

    struct Item: Equatable, Sendable {
        let lineIndex: Int  // zero-based, counting "\n"-separated lines of the file
        let action: Action
    }

    // Pending lines in file order, at most `maxPerRun`. Done lines, secret lines, the header and
    // blank lines produce nothing. A "remind me" line that is unclear, past or refused becomes a note.
    static func plan(inbox: String, existingNames: Set<String> = [], now: Date,
                     calendar: Calendar = .current, limit: Int? = maxPerRun) -> [Item] {
        var taken = Set(existingNames.map { $0.lowercased() })
        var items: [Item] = []
        for (index, rawLine) in inbox.components(separatedBy: "\n").enumerated() {
            if let limit, items.count >= limit { break }
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine  // CRLF: \r is line ending, not text
            guard line.hasPrefix("- "), !isDone(line), !SecretFilter.containsSecret(line) else { continue }
            let (stamp, text) = split(line)
            if text.isEmpty { continue }
            // Relative times ("in 30 minutes") count from when the line was written, so a late run still fires late.
            let parseNow = stamp.flatMap { stampDate($0, calendar: calendar) } ?? now
            if case .set(let due, let reminderText) = ReminderParser.parse(text, now: parseNow, calendar: calendar) {
                items.append(Item(lineIndex: index, action: .reminder(due: due, text: reminderText)))
                continue
            }
            let words = text.split(whereSeparator: \.isWhitespace).prefix(5).map(String.init)
            let slug = words.map(sanitised).filter { !$0.isEmpty }.joined(separator: "-")
            // Heading only: # [ ] would start a heading, tag or link in Obsidian. The body keeps the original text.
            let heading = words.map { $0.filter { !"#[]".contains($0) } }.filter { !$0.isEmpty }.joined(separator: " ")
            let base = "\(dateText(stamp, now: now, calendar: calendar))-\(slug.isEmpty ? "note" : slug)"
            var name = base + ".md"
            var n = 2
            while taken.contains(name.lowercased()) {
                name = "\(base)-\(n).md"
                n += 1
            }
            taken.insert(name.lowercased())
            let source = stamp.map { "From Inbox.md, \($0)." } ?? "From Inbox.md."
            let body = "# \(heading.isEmpty ? (slug.isEmpty ? "note" : slug) : heading)\n\n\(text)\n\n\(source)\n"
            items.append(Item(lineIndex: index, action: .note(fileName: name, body: body)))
        }
        return items
    }

    // Adds the done mark to exactly these lines. Every other byte stays as it was.
    static func marked(inbox: String, lineIndexes: Set<Int>) -> String {
        inbox.components(separatedBy: "\n").enumerated().map { index, line in
            guard lineIndexes.contains(index), !isDone(line) else { return line }
            return line.hasSuffix("\r") ? String(line.dropLast()) + doneSuffix + "\r" : line + doneSuffix
        }.joined(separator: "\n")
    }

    private static func isDone(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(doneSuffix)
    }

    // "- DD/MM/YYYY HH:MM text" gives the stamp and the text; a line without a stamp gives nil and the rest.
    private static func split(_ line: String) -> (stamp: String?, text: String) {
        let rest = String(line.dropFirst(2))
        if let match = rest.range(of: #"^\d{2}/\d{2}/\d{4} \d{2}:\d{2}(?= |$)"#, options: .regularExpression) {
            return (String(rest[match]), String(rest[match.upperBound...]).trimmingCharacters(in: .whitespaces))
        }
        return (nil, rest.trimmingCharacters(in: .whitespaces))
    }

    // "DD/MM/YYYY HH:mm" to a Date in `calendar`; nil if it is not a real date and time.
    private static func stampDate(_ stamp: String, calendar: Calendar) -> Date? {
        let n = stamp.split(whereSeparator: { "/: ".contains($0) }).compactMap { Int($0) }
        guard n.count == 5 else { return nil }
        let parts = DateComponents(year: n[2], month: n[1], day: n[0], hour: n[3], minute: n[4])
        guard let date = calendar.date(from: parts) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return [back.year, back.month, back.day, back.hour, back.minute] == [n[2], n[1], n[0], n[3], n[4]] ? date : nil
    }

    // "DD/MM/YYYY HH:MM" to "DD-MM-YYYY"; without a stamp, today in `now`'s calendar.
    private static func dateText(_ stamp: String?, now: Date, calendar: Calendar) -> String {
        if let stamp { return String(stamp.prefix(10)).replacingOccurrences(of: "/", with: "-") }
        let parts = calendar.dateComponents([.day, .month, .year], from: now)
        return String(format: "%02d-%02d-%04d", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
    }

    // shortcut: ASCII letters and digits only, so accented words lose those letters; fine for file names.
    private static func sanitised(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0)) }
            .map(Character.init))
    }
}
