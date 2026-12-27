import Foundation

// Milestone 6b: which dates and words a history question means. Dates are read in UK
// order (3/9 is 3 September). A date with no year means the most recent one that isn't in
// the future. Kept free of storage and UI code so it can be unit tested widely.
extension HistoryQuery {
    struct Resolved: Equatable {
        var interval: DateInterval
        // No date or time was given, so the interval is just today so far.
        var isDefault: Bool
        // Words to look for in app names and window titles; empty for a plain timeline question.
        var searchTerms: [String]
        // The question is about emails: only mail apps' windows count, whose titles are
        // subjects, not senders.
        var isEmailTopic: Bool
        // Which day Vexi assumed, to be said back to the user; nil when they named the day exactly.
        var dateNote: DateNote? = nil
    }

    enum DateNote: Equatable {
        case weekday(Date)  // a bare weekday: the day used
        case today          // no day given at all
    }

    enum Resolution: Equatable {
        case ready(Resolved)
        // The date can't be read; Vexi asks rather than guessing.
        case unclear(String)
    }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august",
                             "september", "october", "november", "december"]
    static let monthPattern = "january|february|march|april|may|june|july|august|september|sept|october|november|december|jan|feb|mar|apr|jun|jul|aug|sep|oct|nov|dec"
    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    static func monthNumber(_ text: String) -> Int? {
        let lower = text.lowercased()
        return monthNames.firstIndex { $0 == lower || ($0.hasPrefix(lower) && lower.count >= 3) }.map { $0 + 1 }
    }

    // Everything the chat needs to answer: the stretch of time, any words to look for, and
    // whether the question is about emails.
    static func resolve(_ message: String, now: Date, calendar: Calendar = .current) -> Resolution {
        var text = normalised(message)
        let today = calendar.startOfDay(for: now)
        var week = calendar
        week.firstWeekday = 2  // UK weeks start on Monday
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        func result(_ interval: DateInterval, isDefault: Bool = false, note: DateNote? = nil) -> Resolution {
            .ready(Resolved(interval: interval, isDefault: isDefault,
                            searchTerms: searchTerms(in: text), isEmailTopic: isEmailQuestion(message), dateNote: note))
        }
        func clipped(_ interval: DateInterval) -> DateInterval {
            DateInterval(start: interval.start, end: max(interval.start, min(interval.end, now)))
        }

        // A single day, by number: "3/9", "03/09/2026".
        if let match = firstMatch(#"\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b"#, in: text) {
            let parts = match.groups.map { $0.flatMap(Int.init) }
            text = match.remainder
            switch resolveDay(day: parts[0] ?? 0, month: parts[1] ?? 0, year: parts[2], today: today, calendar: calendar) {
            case .some(let found): return result(intervalWithin(day: found, text: text, now: now, calendar: calendar))
            case .none: return .unclear(unclearDate(match.matched))
            }
        }
        // A single day, by name: "3 September", "the 3rd of September 2025", "September 3rd".
        let dayMonth = #"\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?("# + monthPattern + #")\b(?:,?\s+(\d{4}))?"#
        let monthDay = #"\b("# + monthPattern + #")\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4}))?"#
        for (pattern, dayFirst) in [(dayMonth, true), (monthDay, false)] {
            guard let match = firstMatch(pattern, in: text) else { continue }
            let dayText = match.groups[dayFirst ? 0 : 1] ?? ""
            let monthText = match.groups[dayFirst ? 1 : 0] ?? ""
            let year = match.groups[2].flatMap(Int.init)
            text = match.remainder
            switch resolveDay(day: Int(dayText) ?? 0, month: monthNumber(monthText) ?? 0, year: year, today: today, calendar: calendar) {
            case .some(let found): return result(intervalWithin(day: found, text: text, now: now, calendar: calendar))
            case .none: return .unclear(unclearDate(match.matched))
            }
        }
        // A weekday, bare, "on" or "last": always the one strictly before today. Only a bare or
        // "on" weekday carries a note, since "last" is exact.
        if let match = firstMatch(#"\b(last\s+|on\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#, in: text),
           let name = match.groups[1], let target = weekdayNames.firstIndex(of: name) {
            let isLast = match.groups[0]?.hasPrefix("last") == true
            text = match.remainder
            for back in 1...7 where calendar.component(.weekday, from: day(-back)) - 1 == target {
                return result(intervalWithin(day: day(-back), text: text, now: now, calendar: calendar),
                              note: isLast ? nil : .weekday(day(-back)))
            }
        }
        // Weeks and months.
        if firstMatch(#"\blast\s+week\b"#, in: text) != nil, let this = week.dateInterval(of: .weekOfYear, for: now) {
            let start = week.date(byAdding: .day, value: -7, to: this.start) ?? this.start
            return result(clipped(DateInterval(start: start, end: this.start)))
        }
        if firstMatch(#"\bthis\s+week\b"#, in: text) != nil, let this = week.dateInterval(of: .weekOfYear, for: now) {
            return result(clipped(DateInterval(start: this.start, end: now)))
        }
        if firstMatch(#"\blast\s+month\b"#, in: text) != nil,
           let this = calendar.dateInterval(of: .month, for: now),
           let before = calendar.date(byAdding: .month, value: -1, to: this.start) {
            return result(clipped(DateInterval(start: before, end: this.start)))
        }
        if let match = firstMatch(#"\bin\s+("# + monthPattern + #")\b(?:\s+(\d{4}))?"#, in: text),
           let month = monthNumber(match.groups[0] ?? "") {
            let explicitYear = match.groups[1].flatMap(Int.init)
            let currentMonth = calendar.component(.month, from: today)
            let currentYear = calendar.component(.year, from: today)
            let year = explicitYear ?? (month <= currentMonth ? currentYear : currentYear - 1)
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)), start <= now,
                  let range = calendar.dateInterval(of: .month, for: start) else {
                return .unclear(unclearDate(match.matched))
            }
            text = match.remainder
            return result(clipped(range))
        }
        // Today, yesterday, a time of day, or nothing at all.
        let base = text.contains("yesterday") ? day(-1) : today
        let interval = intervalWithin(day: base, text: text, now: now, calendar: calendar)
        let isDefault = base == today && interval == intervalWithin(day: today, text: "", now: now, calendar: calendar)
            && !text.contains("today")
        return result(interval, isDefault: isDefault, note: isDefault ? .today : nil)
    }

    // The day a date means, or nil if there's no such day. With no year it's the most
    // recent such date that isn't in the future (looking back far enough for 29 February).
    static func resolveDay(day: Int, month: Int, year: Int?, today: Date, calendar: Calendar) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        func candidate(_ year: Int) -> Date? {
            guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let days = calendar.range(of: .day, in: .month, for: first), days.contains(day) else { return nil }
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        if let year {
            let full = year < 100 ? 2000 + year : year
            guard let found = candidate(full), found <= today else { return nil }
            return found
        }
        let thisYear = calendar.component(.year, from: today)
        for back in 0...8 {
            if let found = candidate(thisYear - back), found <= today { return found }
        }
        return nil
    }

    static func unclearDate(_ text: String) -> String {
        "I'm not sure which date you mean by \u{201C}\(text)\u{201D}. I read dates day first, so 3/9 is 3 September, and I can only look back, not ahead. Which day do you mean?"
    }

    // The fixed line said after an answer that assumed a day.
    static func followUpLine(_ note: DateNote, calendar: Calendar = .current) -> String {
        switch note {
        case .today:
            return "That was today. Give me a date for another day."
        case .weekday(let day):
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "en_GB")
            formatter.dateFormat = "EEEE dd/MM/yyyy"
            let name = formatter.string(from: day)
            return "That was \(name). If you meant another \(name.split(separator: " ")[0]), give me the date."
        }
    }

    // MARK: Words

    static func isEmailQuestion(_ message: String) -> Bool {
        let lower = normalised(message)
        return firstMatch(#"\be-?mail(?:s|ed)?\b"#, in: lower) != nil || lower.contains("who sent") || lower.contains("sent me")
    }

    // A mail app: its windows are titled with the email's subject, not the sender.
    static func isMailApp(_ appName: String) -> Bool {
        let lower = appName.lowercased()
        return ["mail", "outlook", "spark", "thunderbird", "superhuman"].contains { lower.contains($0) }
    }

    static let stopwords: Set<String> = [
        "what", "was", "i", "doing", "working", "on", "did", "do", "does", "how", "long", "much", "time", "spend", "spent",
        "in", "at", "the", "a", "an", "my", "me", "when", "last", "first", "open", "opened", "which", "who", "where", "go",
        "went", "have", "had", "been", "up", "to", "of", "for", "from", "with", "and", "or", "it", "that", "this", "those",
        "these", "is", "are", "were", "be", "about", "around", "day", "days", "week", "weeks", "month", "months", "year",
        "years", "today", "yesterday", "morning", "afternoon", "evening", "night", "tonight", "earlier", "before", "after",
        "ago", "please", "tell", "show", "give", "list", "see", "read", "visit", "visited", "look", "looked", "looking",
        "use", "used", "using", "work", "worked", "between", "during", "throughout", "all", "any", "some", "can", "you",
        "your", "just", "now", "then", "there", "here", "also", "would", "could", "should", "will", "might", "email",
        "emails", "sent", "send", "sender", "hour", "hours", "minute", "minutes", "past", "recently", "lately",
        "stuff", "things", "thing", "anything", "something", "again", "ever", "so", "far", "out", "over",
    ]

    // The words to look for: what's left of the question once the question words, dates and
    // times are taken out. "how long was I in Xcode today" leaves "xcode".
    static func searchTerms(in text: String) -> [String] {
        var seen = Set<String>()
        return text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { word in
                guard word.count >= 2, !stopwords.contains(word) else { return false }
                guard !monthNames.contains(word), !weekdayNames.contains(word),
                      !["jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"].contains(word) else { return false }
                // Numbers and clock or date forms: 15, 3pm, 3rd.
                return word.range(of: #"^\d+(am|pm|st|nd|rd|th)?$"#, options: .regularExpression) == nil
            }
            .filter { seen.insert($0).inserted }
    }

    // The whole recorded past, for a word question that names no date.
    static func allTime(now: Date, calendar: Calendar = .current) -> DateInterval {
        DateInterval(start: calendar.date(byAdding: .year, value: -10, to: now) ?? .distantPast, end: now)
    }

    // MARK: Regular expressions

    struct Match {
        let matched: String
        // The capture groups, nil where a group didn't take part.
        let groups: [String?]
        // The text with the match taken out.
        let remainder: String
    }

    static func firstMatch(_ pattern: String, in text: String) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(found.range, in: text) else { return nil }
        let groups = (1..<max(found.numberOfRanges, 1)).map { Range(found.range(at: $0), in: text).map { String(text[$0]) } }
        var remainder = text
        remainder.replaceSubrange(whole, with: " ")
        return Match(matched: String(text[whole]), groups: groups, remainder: remainder)
    }
}
