import Foundation

// Milestone 7c: reads "remind me …" chat messages with fixed rules, never the model, so a
// time is never guessed. It understands a delay ("in 20 minutes", "in an hour and a half"),
// a clock time ("at 3pm", "at 15:30", "at half past four"), "tomorrow" and a weekday
// ("on Friday at 10am"), with the time before or after the text. Anything else that is
// plainly a reminder request gets a question back instead of a guess.
enum ReminderParser {
    static let maxDaysAhead = 30
    static let maxTextLength = 200

    enum Outcome: Equatable {
        // Not a reminder request; the chat carries on as usual.
        case notReminder
        case set(due: Date, text: String)
        // A reminder request Vexi couldn't read; the question is the reply.
        case unclear(String)
        // Readable, but refused (a secret in the text, too far ahead); the reason is the reply.
        case refused(String)
        // "What are my reminders?"
        case list
    }

    static let askWhen = "When? Give me a time, like \u{201C}in 20 minutes\u{201D} or \u{201C}at 3pm\u{201D}. I'm not psychic."
    static let askWhat = "Remind you to do what, exactly? Say it like \u{201C}remind me at 3pm to call Sam\u{201D}."
    static let askWhatTime = "What time? Say it like \u{201C}tomorrow at 9\u{201D}."
    static let pastTime = "That time has already gone. Give me one in the future."
    static let tooFar = "That's more than \(maxDaysAhead) days away. I'm a desktop companion, not a diary."
    static let tooLong = "That's too long for a reminder. Keep it under \(maxTextLength) characters."
    static let secret = "That looks like it has a password, key or card number in it, so I won't store it. Leave the secret out."

    private static let listPhrases = [
        "what are my reminders", "what reminders", "list my reminders", "list reminders",
        "show my reminders", "show me my reminders", "any reminders", "my reminders?",
    ]

    static func parse(_ message: String, now: Date, calendar: Calendar = .current) -> Outcome {
        let lower = normalise(message)
        if listPhrases.contains(where: { lower.contains($0) }) { return .list }
        guard let rest = afterTrigger(lower), let original = afterTrigger(original: message) else { return .notReminder }

        // "remind me to <text> <when>": the time is a suffix.
        if rest.hasPrefix("to ") || rest.hasPrefix("about ") || rest.hasPrefix("that ") {
            let lead = rest.hasPrefix("to ") ? 3 : rest.hasPrefix("about ") ? 6 : 5
            let body = String(rest.dropFirst(lead))
            let bodyOriginal = String(original.dropFirst(lead))
            let words = body.split(separator: " ", omittingEmptySubsequences: true)
            for split in 1..<max(words.count, 1) {
                let suffix = words[split...].joined(separator: " ")
                guard let spec = Spec.parse(suffix) else { continue }
                let textWords = bodyOriginal.split(separator: " ", omittingEmptySubsequences: true)
                let text = textWords.prefix(split).joined(separator: " ")
                return finish(spec: spec, text: text, now: now, calendar: calendar)
            }
            return .unclear(askWhen)
        }

        // "remind me <when> to <text>": the time is a prefix.
        let words = rest.split(separator: " ", omittingEmptySubsequences: true)
        let originalWords = original.split(separator: " ", omittingEmptySubsequences: true)
        for (index, word) in words.enumerated() where ["to", "about", "that"].contains(word) && index > 0 {
            guard let spec = Spec.parse(words[..<index].joined(separator: " ")) else { continue }
            let text = originalWords.dropFirst(index + 1).joined(separator: " ")
            return finish(spec: spec, text: text, now: now, calendar: calendar)
        }
        // A time with no text ("remind me in 10 minutes").
        if Spec.parse(rest) != nil { return .unclear(askWhat) }
        // Starts like a time but isn't one we can read: ask, don't guess.
        let timeWords = ["in", "at", "on", "tomorrow", "today", "next", "this"] + Spec.weekdays
        if let first = words.first, timeWords.contains(String(first)) { return .unclear(askWhen) }
        // "remind me what I did yesterday" and the like aren't reminders.
        return .notReminder
    }

    // The text after "remind me", lower case, or nil if the message isn't one.
    private static func afterTrigger(_ lower: String) -> String? {
        guard let range = lower.range(of: "remind me ") else { return nil }
        let before = lower[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        // Only at the start, after a few polite words: "vexi, please remind me…".
        let polite = ["", "please", "vexi", "vexi please", "nissling", "nissling please", "can you", "could you", "can you please",
                      "could you please", "will you", "would you", "vexi can you", "vexi could you", "hey vexi",
                      "nissling can you", "nissling could you", "hey nissling", "oi"]
        guard polite.contains(before.replacingOccurrences(of: ",", with: "")) else { return nil }
        return String(lower[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    // The same, keeping the user's case and punctuation for the reminder text.
    private static func afterTrigger(original message: String) -> String? {
        let collapsed = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let range = collapsed.range(of: "remind me ", options: .caseInsensitive) else { return nil }
        return String(collapsed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    // Lower case, single spaces, without a trailing full stop, question mark or "please".
    static func normalise(_ text: String) -> String {
        var lower = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = lower.last, ".!?".contains(last) { lower.removeLast() }
        if lower.hasSuffix(" please") { lower.removeLast(7) }
        return lower.replacingOccurrences(of: "\u{2019}", with: "'")
    }

    private static func finish(spec: Spec, text rawText: String, now: Date, calendar: Calendar) -> Outcome {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!?,".contains(last) { text.removeLast() }
        if text.lowercased().hasSuffix(" please") { text.removeLast(7) }
        guard !text.isEmpty else { return .unclear(askWhat) }
        guard text.count <= maxTextLength else { return .refused(tooLong) }
        guard !SecretFilter.containsSecret(text) else { return .refused(secret) }
        guard let due = spec.date(after: now, calendar: calendar) else { return .unclear(askWhatTime) }
        guard due > now else { return .refused(pastTime) }
        guard due <= now.addingTimeInterval(TimeInterval(maxDaysAhead) * 86_400) else { return .refused(tooFar) }
        return .set(due: due, text: text)
    }

    // When a reminder is due, as said back to the user: "15:30 today", "09:00 tomorrow",
    // "10:00 on Friday 24 October".
    static func describe(_ due: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = clock(due, calendar: calendar)
        if calendar.isDate(due, inSameDayAs: now) { return "\(time) today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(due, inSameDayAs: tomorrow) {
            return "\(time) tomorrow"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "EEEE d MMMM"
        return "\(time) on \(formatter.string(from: due))"
    }

    static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    // A parsed "when": a delay, or a day and a clock time.
    enum Spec: Equatable {
        case after(TimeInterval)
        case at(day: Day, hour: Int, minute: Int, meridiem: Meridiem)

        enum Day: Equatable {
            case unspecified, today, tomorrow
            case weekday(Int)  // 1 is Sunday, as in Calendar
            case missingTime(Day.Kind)

            enum Kind: Equatable { case today, tomorrow, weekday }
        }

        enum Meridiem: Equatable { case am, pm, none }

        static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

        static func parse(_ text: String) -> Spec? {
            let text = text.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("in ") { return parseDelay(String(text.dropFirst(3))).map(Spec.after) }
            if text == "in" { return nil }
            // "<day> at <clock>", "at <clock> <day>", "at <clock>", or a day alone.
            var dayText = ""
            var clockText: String?
            if let range = text.range(of: "at ") , range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)] == " " {
                dayText = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let after = String(text[range.upperBound...])
                // A day may follow the clock: "at 9 tomorrow".
                let afterWords = after.split(separator: " ")
                var clockWords = afterWords
                for count in [3, 2, 1] where afterWords.count > count {
                    let tail = afterWords.suffix(count).joined(separator: " ")
                    if parseDay(tail) != nil, dayText.isEmpty {
                        dayText = tail
                        clockWords = Array(afterWords.dropLast(count))
                        break
                    }
                }
                clockText = clockWords.joined(separator: " ")
            } else {
                dayText = text
            }
            let day: Day
            if dayText.isEmpty {
                day = .unspecified
            } else if let parsed = parseDay(dayText) {
                day = parsed
            } else {
                return nil
            }
            guard let clockText else {
                // A day alone ("tomorrow") is a reminder with no time: asked about.
                switch day {
                case .today: return .at(day: .missingTime(.today), hour: 0, minute: 0, meridiem: .none)
                case .tomorrow: return .at(day: .missingTime(.tomorrow), hour: 0, minute: 0, meridiem: .none)
                case .weekday: return .at(day: .missingTime(.weekday), hour: 0, minute: 0, meridiem: .none)
                default: return nil
                }
            }
            guard let clock = parseClock(clockText) else { return nil }
            return .at(day: day, hour: clock.hour, minute: clock.minute, meridiem: clock.meridiem)
        }

        static func parseDay(_ text: String) -> Day? {
            var text = text
            for lead in ["on ", "next ", "this "] where text.hasPrefix(lead) { text.removeFirst(lead.count) }
            if text.hasPrefix("next ") { text.removeFirst(5) }
            if text == "today" || text == "later today" { return .today }
            if text == "tomorrow" { return .tomorrow }
            if let index = weekdays.firstIndex(of: text) { return .weekday(index + 1) }
            return nil
        }

        // "3pm", "3 pm", "15:30", "3:30pm", "3.30 pm", "9", "noon", "midnight",
        // "half past four", "quarter past 4", "quarter to five", "four o'clock".
        static func parseClock(_ text: String) -> (hour: Int, minute: Int, meridiem: Meridiem)? {
            var text = text.trimmingCharacters(in: .whitespaces)
            if text == "noon" || text == "midday" { return (12, 0, .pm) }
            if text == "midnight" { return (0, 0, .am) }
            var meridiem = Meridiem.none
            for (suffix, value) in [("am", Meridiem.am), ("pm", .pm), ("a.m", .am), ("p.m", .pm), ("in the morning", .am),
                                    ("in the afternoon", .pm), ("in the evening", .pm), ("tonight", .pm)]
            where text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                meridiem = value
                break
            }
            if text.hasSuffix(" o'clock") { text = String(text.dropLast(8)) }
            for (lead, minute, hourOffset) in [("half past ", 30, 0), ("quarter past ", 15, 0), ("quarter to ", 45, -1)]
            where text.hasPrefix(lead) {
                guard let hour = number(String(text.dropFirst(lead.count))), (1...12).contains(hour) else { return nil }
                return (hour + hourOffset == 0 ? 12 : hour + hourOffset, minute, meridiem)
            }
            let parts = text.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
            guard (1...2).contains(parts.count), let hour = number(parts[0]) else { return nil }
            let minute = parts.count == 2 ? Int(parts[1]) : 0
            guard let minute, (0...59).contains(minute), parts.count == 1 || parts[1].count == 2 else { return nil }
            switch meridiem {
            case .none: guard (0...23).contains(hour) else { return nil }
            case .am, .pm: guard (1...12).contains(hour) else { return nil }
            }
            return (hour, minute, meridiem)
        }

        // "20 minutes", "2 hours", "an hour", "half an hour", "an hour and a half",
        // "1 hour and 15 minutes", "2 and a half hours", "a quarter of an hour", "90 mins".
        static func parseDelay(_ text: String) -> TimeInterval? {
            let text = text.replacingOccurrences(of: "-", with: " ")
            switch text {
            case "half an hour", "a half hour": return 30 * 60
            case "a quarter of an hour", "quarter of an hour", "a quarter hour": return 15 * 60
            case "an hour and a half", "one hour and a half", "1 hour and a half", "one and a half hours",
                 "1 and a half hours", "an hour and half": return 90 * 60
            default: break
            }
            var total: TimeInterval = 0
            var words = text.split(separator: " ").map(String.init)
            guard !words.isEmpty else { return nil }
            while !words.isEmpty {
                if words.first == "and" { words.removeFirst(); continue }
                // "<n> and a half hours"
                if words.count >= 5, let n = number(words[0]), words[1] == "and", words[2] == "a", words[3] == "half",
                   let unit = unitSeconds(words[4]) {
                    total += (Double(n) + 0.5) * unit
                    words.removeFirst(5)
                    continue
                }
                // "forty five minutes"
                if words.count >= 3, let n = number(words[0] + " " + words[1]), let unit = unitSeconds(words[2]) {
                    total += Double(n) * unit
                    words.removeFirst(3)
                    continue
                }
                guard words.count >= 2, let n = number(words[0]), let unit = unitSeconds(words[1]) else { return nil }
                total += Double(n) * unit
                words.removeFirst(2)
            }
            return total > 0 ? total : nil
        }

        private static func unitSeconds(_ word: String) -> TimeInterval? {
            switch word {
            case "minute", "minutes", "min", "mins": 60
            case "hour", "hours", "hr", "hrs": 3600
            case "day", "days": 86_400
            default: nil
            }
        }

        static func number(_ word: String) -> Int? {
            if let value = Int(word) { return value }
            let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
                         "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20,
                         "thirty": 30, "forty": 40, "forty five": 45, "fortyfive": 45, "fifty": 50, "sixty": 60, "ninety": 90]
            return words[word]
        }

        // The moment this spec means, after `now`; nil when a day was given without a time.
        func date(after now: Date, calendar: Calendar) -> Date? {
            switch self {
            case .after(let seconds):
                return now.addingTimeInterval(seconds)
            case .at(let day, let hour, let minute, let meridiem):
                if case .missingTime = day { return nil }
                let today = calendar.startOfDay(for: now)
                func at(_ dayStart: Date, _ hour24: Int) -> Date? {
                    calendar.date(bySettingHour: hour24, minute: minute, second: 0, of: dayStart)
                }
                // Without am or pm, 1 to 12 could be either: today's next one, else the
                // morning one from 7 or the afternoon one below 7 on a later day.
                let fixed: Int? = switch meridiem {
                case .am: hour == 12 ? 0 : hour
                case .pm: hour == 12 ? 12 : hour + 12
                case .none: hour == 0 || hour > 12 ? hour : nil
                }
                let laterDayHour = fixed ?? (hour >= 7 ? hour % 12 + (hour == 12 ? 12 : 0) : hour + 12)
                switch day {
                case .unspecified, .today:
                    let candidates = fixed.map { [$0] } ?? [hour % 12 + (hour == 12 ? 12 : 0), hour == 12 ? 0 : hour + 12]
                    let todays = candidates.compactMap { at(today, $0) }.filter { $0 > now }.sorted()
                    if let first = todays.first { return first }
                    if day == .today { return candidates.compactMap { at(today, $0) }.max() }
                    guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
                    return at(tomorrow, laterDayHour)
                case .tomorrow:
                    guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
                    return at(tomorrow, laterDayHour)
                case .weekday(let weekday):
                    // The nearest such day still ahead: today if it's that day and the time hasn't gone.
                    for offset in 0...7 {
                        guard let candidate = calendar.date(byAdding: .day, value: offset, to: today),
                              calendar.component(.weekday, from: candidate) == weekday,
                              let date = at(candidate, laterDayHour), date > now else { continue }
                        return date
                    }
                    return nil
                case .missingTime:
                    return nil
                }
            }
        }
    }
}

// The fixed lines Vexi uses for reminders (decision C5): no model, so they're instant and
// can't garble the text.
enum ReminderLines {
    static func confirmation(text: String, when: String, personality: Bool) -> String {
        personality ? "Fine. \(when): \(text). Don't make me nag twice." : "Reminder set for \(when): \(text)."
    }

    static let jabs = [
        "Oi. You asked me to remind you:",
        "Wake up. You told me to nag you:",
        "Right, you wanted this shoved in your face:",
        "Here's the thing you'd have forgotten:",
    ]

    // What the bubble shows when a reminder is due; `late` is set when it's shown more
    // than two minutes after it was due (Vexi quit, the Mac asleep, or Vexi hidden).
    static func due(text: String, dueAt: Date, late: Bool, personality: Bool, jab: Int, calendar: Calendar = .current) -> String {
        let missed = late ? "Missed at \(ReminderParser.clock(dueAt, calendar: calendar)): " : ""
        let lead = personality && !late ? jabs[abs(jab) % jabs.count] + " " : ""
        return "\u{23F0} " + lead + missed + text
    }

    static func list(_ reminders: [Reminder], now: Date, personality: Bool, calendar: Calendar = .current) -> String {
        guard !reminders.isEmpty else {
            return personality ? "No reminders. Your memory must be flawless. It isn't." : "You have no reminders."
        }
        let lines = reminders.map { "- \(ReminderParser.describe($0.due, now: now, calendar: calendar)): \($0.text)" }
        return (personality ? "Your reminders, since you can't keep track:\n" : "Your reminders:\n") + lines.joined(separator: "\n")
    }

    static let full = "You already have \(ReminderList.maxCount) reminders. Delete some in Settings first."
}
