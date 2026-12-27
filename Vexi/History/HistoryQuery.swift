import Foundation

// Milestone 6's rules for asking about the diary, kept free of storage and UI code so they
// can be unit tested: which chat messages are history questions, which stretch of time
// they mean, and how the matching entries are put to the model, with totals worked out
// here so the model never has to add up.
enum HistoryQuery {
    static let questionPhrases = [
        "what was i doing", "what was i working on", "what did i do", "what did i work on",
        "what have i been doing", "what have i been working on", "how long was i in", "how long was i on",
        "how long did i spend", "how much time did i spend", "how long have i been in", "where did my time go",
        "what was i up to",
        // Milestone 6b: word questions and older dates.
        "when did i have", "when did i last open", "when did i last use", "when did i open",
        "when was i last in", "when was i last on", "which emails did i", "what emails did i",
        "which websites did i", "which sites did i", "what did i read", "who sent that email",
        "who sent the email", "who emailed me",
    ]

    static let cloudRefusal = "Your history never goes to the cloud model. Use Local Model in the menu to ask me that."
    static let offMessage = "I'm not keeping a history, so I can't tell you. Turn on Keep a History in Settings → History if you want me to remember your day."

    // A chat message asking about what the user did earlier. Checked before web lookup.
    static func isQuestion(_ message: String) -> Bool {
        let lower = normalised(message)
        return questionPhrases.contains { lower.contains($0) }
    }

    // The stretch of time a question means. Defaults to today so far. (An unclear date also
    // falls back to today here; the chat asks instead, through resolve.)
    static func interval(for message: String, now: Date, calendar: Calendar = .current) -> DateInterval {
        if case .ready(let resolved) = resolve(message, now: now, calendar: calendar) { return resolved.interval }
        return DateInterval(start: calendar.startOfDay(for: now), end: now)
    }

    // The time of day inside one day: a clock time, "morning", and so on. Defaults to the
    // whole day, clipped to now.
    static func intervalWithin(day base: Date, text lower: String, now: Date, calendar: Calendar) -> DateInterval {
        func at(_ hour: Int, on base: Date) -> Date { calendar.date(byAdding: .hour, value: hour, to: base) ?? base }
        func clipped(_ start: Date, _ end: Date) -> DateInterval {
            DateInterval(start: start, end: max(start, min(end, now)))
        }

        if lower.contains("last hour") || lower.contains("past hour") {
            return DateInterval(start: now.addingTimeInterval(-3600), end: now)
        }
        if let hour = clockHour(in: lower) {
            let centre = at(hour.hour, on: base).addingTimeInterval(TimeInterval(hour.minute * 60))
            return clipped(centre.addingTimeInterval(-30 * 60), centre.addingTimeInterval(30 * 60))
        }
        if lower.contains("morning") { return clipped(at(6, on: base), at(12, on: base)) }
        if lower.contains("afternoon") { return clipped(at(12, on: base), at(18, on: base)) }
        if lower.contains("evening") || lower.contains("tonight") { return clipped(at(18, on: base), at(24, on: base)) }
        return clipped(base, at(24, on: base))
    }

    // A clock time in the question: "15:00" or "3:30pm", "3pm" or "3 pm", or "at 3" /
    // "around 3" (a bare hour from 1 to 7 is taken as the afternoon). nil if there's none.
    static func clockHour(in text: String) -> (hour: Int, minute: Int)? {
        func firstMatch(_ pattern: String) -> [String?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
        func adjusted(_ hour: Int, _ suffix: String?) -> Int {
            switch suffix {
            case "pm" where hour < 12: hour + 12
            case "am" where hour == 12: 0
            default: hour
            }
        }
        if let parts = firstMatch(#"\b(\d{1,2}):(\d{2})\s*(am|pm)?\b"#),
           let hour = parts[0].flatMap(Int.init), let minute = parts[1].flatMap(Int.init),
           (0...23).contains(hour), (0...59).contains(minute) {
            return (adjusted(hour, parts[2]), minute)
        }
        if let parts = firstMatch(#"\b(\d{1,2})\s*(am|pm)\b"#), let hour = parts[0].flatMap(Int.init), (1...12).contains(hour) {
            return (adjusted(hour, parts[1]), 0)
        }
        if let parts = firstMatch(#"\b(?:at|around|about)\s+(\d{1,2})\b"#), let hour = parts[0].flatMap(Int.init),
           (0...23).contains(hour) {
            return ((1...7).contains(hour) ? hour + 12 : hour, 0)
        }
        return nil
    }

    struct Total: Equatable {
        let appName: String
        let seconds: TimeInterval
    }

    // Time per app inside the interval, longest first. Excluded and away time are kept as
    // their own lines, so the totals add up truthfully.
    static func totals(_ entries: [HistoryEntry], in interval: DateInterval) -> [Total] {
        var seconds: [String: TimeInterval] = [:]
        for entry in entries {
            let start = max(entry.start, interval.start)
            let end = min(entry.end, interval.end)
            guard end > start else { continue }
            seconds[entry.appName, default: 0] += end.timeIntervalSince(start)
        }
        return seconds.map { Total(appName: $0.key, seconds: $0.value) }
            .sorted { $0.seconds == $1.seconds ? $0.appName < $1.appName : $0.seconds > $1.seconds }
    }

    static func minutes(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    static let maxLines = 60
    // Window titles are cut so 60 lines can't overflow the chat model's context (OllamaClient.chatContextSize).
    static let maxTitleCharacters = 60

    // The section added to the chat prompt for a history question.
    static func promptSection(_ entries: [HistoryEntry], interval: DateInterval, now: Date,
                              calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE d MMM HH:mm"
        let timeOnly = DateFormatter()
        timeOnly.calendar = calendar
        timeOnly.timeZone = calendar.timeZone
        timeOnly.dateFormat = "HH:mm"
        // Over several days, the lines and the period carry dates (Milestone 6b).
        let multiDay = !calendar.isDate(interval.start, inSameDayAs: interval.end.addingTimeInterval(-1))
        let ends = multiDay ? formatter.string(from: interval.end) : timeOnly.string(from: interval.end)
        let period = "\(formatter.string(from: interval.start)) to \(ends)"
        let stamp = multiDay ? formatter : timeOnly
        guard !entries.isEmpty else {
            return """
            History: the user asked about \(period). Nissling's history has nothing recorded for that time \
            (watching may have been off or paused). Say so plainly; don't guess what they were doing.
            """
        }
        let lines = entries.suffix(maxLines).map { entry in
            let what = entry.title.map { "\(entry.appName), \u{201C}\(String($0.prefix(maxTitleCharacters)))\u{201D}" } ?? entry.appName
            return "- \(stamp.string(from: entry.start))–\(timeOnly.string(from: entry.end)): \(what)"
        }
        let totals = totals(entries, in: interval).map { "- \($0.appName): \(minutes($0.seconds))" }
        return """
        History: the user asked about \(period). These are the stretches of activity Nissling recorded on their \
        Mac (app, window title, time), oldest first, and the totals worked out from them. Answer only from \
        these. Times outside them weren't recorded. "An excluded app" means a private window or app Nissling \
        doesn't look at; never guess what it was.
        \(entries.count > maxLines ? "(Only the last \(maxLines) stretches are listed.)\n" : "")\
        \(lines.joined(separator: "\n"))
        Totals:
        \(totals.joined(separator: "\n"))
        """
    }

    // The section for a word question ("when did I have the Smith wedding open?", "which
    // emails did I read in October?"): matching stretches grouped by app and window, with
    // dates, and totals worked out here. App names and window titles only, which the prompt says.
    static func searchPromptSection(_ entries: [HistoryEntry], interval: DateInterval, terms: [String],
                                    isEmailTopic: Bool, isAnyTime: Bool, calendar: Calendar = .current) -> String {
        let when = DateFormatter()
        when.calendar = calendar
        when.timeZone = calendar.timeZone
        when.dateFormat = "EEE d MMM HH:mm"
        let day = DateFormatter()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.dateFormat = "EEE d MMM yyyy"
        let period = isAnyTime ? "any time Nissling has recorded"
            : "\(day.string(from: interval.start)) to \(day.string(from: interval.end))"
        let looking = (terms.isEmpty ? [] : ["windows matching \u{201C}\(terms.joined(separator: " "))\u{201D}"])
            + (isEmailTopic ? ["emails (mail apps' windows)"] : [])
        let rules = """
        Nissling only recorded app names and window titles, never what was inside a window, so don't claim to \
        know content or anything not in a title. \(isEmailTopic ? "In a mail app a window's title is normally the email's subject, not who sent it, and the sender isn't recorded: list the subjects and say plainly that you can't tell who sent them. " : "")\
        Answer only from these lines.
        """
        guard !entries.isEmpty else {
            return """
            History search: the user asked about \(looking.joined(separator: " and ")), \(period). Nissling's history \
            (including its archive of older days) has no matching window for that time. Say so plainly and don't \
            guess. \(rules)
            """
        }
        struct Group { var app: String; var title: String?; var first: Date; var last: Date; var count = 0; var seconds: TimeInterval = 0 }
        var groups: [String: Group] = [:]
        for entry in entries {
            let key = entry.appName + "\u{1F}" + (entry.title ?? "")
            var group = groups[key] ?? Group(app: entry.appName, title: entry.title, first: entry.start, last: entry.start)
            group.first = min(group.first, entry.start)
            group.last = max(group.last, entry.start)
            group.count += 1
            group.seconds += entry.duration
            groups[key] = group
        }
        let ordered = groups.values.sorted { $0.first == $1.first ? $0.app < $1.app : $0.first < $1.first }
        let shown = ordered.suffix(maxLines)
        let lines = shown.map { group -> String in
            let what = group.title.map { "\(group.app), \u{201C}\(String($0.prefix(maxTitleCharacters)))\u{201D}" } ?? group.app
            let span = group.count == 1 ? when.string(from: group.first)
                : "\(when.string(from: group.first)) to \(when.string(from: group.last))"
            return "- \(what): \(group.count) stretch\(group.count == 1 ? "" : "es"), \(minutes(group.seconds)), \(span)"
        }
        let byApp = totals(entries, in: DateInterval(start: .distantPast, end: .distantFuture))
            .map { "- \($0.appName): \(minutes($0.seconds))" }
        return """
        History search: the user asked about \(looking.joined(separator: " and ")), \(period). These are the matching \
        windows Nissling recorded on their Mac (from its recent history and its archive of older days), grouped by \
        app and window title, oldest first, with times worked out from them. \(rules)
        \(ordered.count > maxLines ? "(Only the last \(maxLines) windows are listed.)\n" : "")\(lines.joined(separator: "\n"))
        Totals by app:
        \(byApp.joined(separator: "\n"))
        """
    }

    // The Safari lines added after a history answer (12a stage 2): time, page title and site
    // only, never an address. Empty when there are no rows.
    static func safariSection(_ rows: [SafariArchiveRow], calendar: Calendar = .current) -> String {
        guard !rows.isEmpty else { return "" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        let lines = rows.map { "- \(formatter.string(from: $0.time)) \($0.title) (\($0.host))" }
        // Separate from the diary above, so "nothing recorded" there doesn't cancel these.
        return "Separately, Safari pages visited in that time, from the archive (page title and site only). Use these too:\n"
            + lines.joined(separator: "\n")
    }

    // Today's summary for comments (decision H3): the top apps by time, without titles.
    static func todaySummary(_ entries: [HistoryEntry], now: Date, calendar: Calendar = .current) -> String? {
        let interval = DateInterval(start: calendar.startOfDay(for: now), end: now)
        let top = totals(entries, in: interval).filter { $0.appName != ActivityLog.awayName }.prefix(5)
        guard !top.isEmpty else { return nil }
        return top.map { "- \($0.appName): \(minutes($0.seconds))" }.joined(separator: "\n")
    }

    static func normalised(_ message: String) -> String {
        message.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
