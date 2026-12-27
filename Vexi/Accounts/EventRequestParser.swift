import Foundation

// Calendar writing (added 25 October 2026): reads "add lunch with Sam on Friday at 1pm"
// with fixed rules, never the model, so a time is never guessed. It understands the
// reminder parser's times ("tomorrow at 9", "on Friday at 1pm", "in 2 hours"), a date
// ("on 3 November at 10am"), a length ("for 2 hours"), a calendar ("in my Work calendar")
// and, only if given, "location: …" and "note: …". The answer is always a draft first.
enum EventRequestParser {
    static let maxTitleLength = 200
    static let maxDaysAhead = 365
    static let minDuration: TimeInterval = 5 * 60
    static let maxDuration: TimeInterval = 24 * 3600

    // What a request said, before the calendar name is checked against the Mac's calendars.
    struct Parsed: Equatable, Sendable {
        var title: String
        var start: Date
        var duration: TimeInterval = EventDraft.defaultDuration
        var calendarName: String?
        var location: String?
        var note: String?
    }

    enum Outcome: Equatable, Sendable {
        // Not a request to add an event; the chat carries on as usual.
        case notRequest
        case parsed(Parsed)
        // A request Vexi couldn't read; the question is the reply.
        case unclear(String)
        // Readable, but refused; the reason is the reply.
        case refused(String)
    }

    // A reply to a draft that's waiting.
    struct Change: Equatable, Sendable {
        var title: String?
        var start: Date?
        var duration: TimeInterval?
        var calendarName: String?
    }

    enum Reply: Equatable, Sendable {
        case confirm
        case cancel
        case change(Change)
        // Anything else: the draft is dropped and the message is handled as usual.
        case other
    }

    static let askWhen = "When? Say it like \u{201C}add lunch with Sam on Friday at 1pm\u{201D}."
    static let askWhatTime = "What time? Say it like \u{201C}on Friday at 1pm\u{201D}. I don't add all-day events."
    static let pastTime = "That time has already gone. Give me one in the future."
    static let tooFar = "That's more than a year away. Pick something sooner."
    static let tooLong = "That title's too long. Keep it under \(maxTitleLength) characters."
    static let secret = "That looks like it has a password, key or card number in it, so I won't put it in your calendar."
    static let badDuration = "An event has to last between 5 minutes and 24 hours."

    // "put" and "book" left out: "put the kettle on at 6pm" is chat, not an event.
    private static let verbs: Set<String> = ["add", "create", "schedule"]
    private static let polite: Set<String> = ["please", "vexi", "nissling", "hey", "oi", "can", "could", "will", "would", "you"]
    // Words that make a message about the calendar even without a time.
    private static let eventWords: Set<String> = ["event", "calendar", "meeting", "appointment"]

    static func parse(_ message: String, now: Date, calendar: Calendar = .current) -> Outcome {
        var words = tokens(message)
        var lower = words.map { bare($0.lowercased()) }
        var start = 0
        while start < lower.count, polite.contains(lower[start]) { start += 1 }
        guard start < lower.count, verbs.contains(lower[start]) else { return .notRequest }
        start += 1
        var mentionsEvent = lower[start...].contains(where: eventWords.contains)
        // "add an event called …", "add a new event: …", or just "add a …".
        if let eventIndex = lower[start...].prefix(4).firstIndex(where: { $0 == "event" || $0 == "event:" }),
           lower[start..<eventIndex].allSatisfy({ ["a", "an", "new", "calendar"].contains($0) }) {
            mentionsEvent = true
            start = eventIndex + 1
            if start < lower.count, ["called", "named", "for"].contains(lower[start]) { start += 1 }
        } else if start < lower.count - 1, ["a", "an"].contains(lower[start]) {
            start += 1
        }
        words = Array(words[start...])
        lower = Array(lower[start...])

        // "location: …" and "note: …" run to the next marker or the end.
        var extras: [String: String] = [:]
        if let first = lower.firstIndex(where: { ["location:", "note:", "notes:"].contains($0.lowercased()) }) {
            var key = ""
            var collected: [String] = []
            for (word, low) in zip(words[first...], lower[first...]) {
                if ["location:", "note:", "notes:"].contains(low) {
                    if !key.isEmpty { extras[key] = collected.joined(separator: " ") }
                    key = low.hasPrefix("location") ? "location" : "note"
                    collected = []
                } else {
                    collected.append(word)
                }
            }
            if !key.isEmpty { extras[key] = collected.joined(separator: " ") }
            words = Array(words[..<first])
            lower = Array(lower[..<first])
        }

        let calendarName = takeCalendar(&words, &lower)
        let duration = takeDuration(&words, &lower)

        // The time is a suffix; the words before it are the title.
        for split in 1..<max(lower.count, 1) {
            let suffix = lower[split...].joined(separator: " ")
            guard let time = EventTime.parse(suffix, now: now, calendar: calendar) else { continue }
            let title = clean(words[..<split].joined(separator: " "))
            guard case .date(let date) = time else { return .unclear(askWhatTime) }
            return finish(Parsed(title: title, start: date, duration: duration ?? EventDraft.defaultDuration,
                                 calendarName: calendarName, location: extras["location"].map(clean).flatMap(nonEmpty),
                                 note: extras["note"].map(clean).flatMap(nonEmpty)), now: now)
        }
        // "add milk to the list" isn't an event; "add a meeting with Sam" without a time is asked about.
        return mentionsEvent || calendarName != nil ? .unclear(askWhen) : .notRequest
    }

    // Reads a reply to a waiting draft.
    static func reply(to message: String, draft: EventDraft, now: Date, calendar: Calendar = .current) -> Reply {
        let lower = ReminderParser.normalise(message).replacingOccurrences(of: ",", with: "")
        let confirms: Set<String> = ["yes", "y", "yep", "yeah", "yes please", "save", "save it", "yes save it", "confirm",
                                     "do it", "go ahead", "ok", "okay", "sure", "add it", "yes add it", "sounds good",
                                     "perfect", "that's right", "correct", "ok save it", "okay save it"]
        let cancels: Set<String> = ["no", "nope", "cancel", "cancel it", "never mind", "nevermind", "forget it",
                                    "don't", "dont", "stop", "no thanks", "drop it", "scrap it"]
        if confirms.contains(lower) { return .confirm }
        if cancels.contains(lower) { return .cancel }

        var words = tokens(message)
        var low = words.map { bare($0.lowercased()) }
        let leads = [["change", "the", "time", "to"], ["change", "it", "to"], ["change", "to"], ["move", "it", "to"],
                     ["make", "it"], ["move", "it"], ["put", "it"], ["no"], ["actually"], ["instead"], ["but"], ["and"], ["ok"], ["make"]]
        var stripped = true
        while stripped {
            stripped = false
            for lead in leads where low.starts(with: lead) && low.count > lead.count {
                words.removeFirst(lead.count)
                low.removeFirst(lead.count)
                stripped = true
                break
            }
        }
        var change = Change()
        for lead in [["change", "the", "title", "to"], ["rename", "it", "to"], ["rename", "it"], ["call", "it"],
                     ["name", "it"], ["title", "it"], ["title"]] where low.starts(with: lead) && low.count > lead.count {
            change.title = clean(words.dropFirst(lead.count).joined(separator: " "))
            return .change(change)
        }
        change.calendarName = takeCalendar(&words, &low)
        change.duration = takeDuration(&words, &low)
        if !low.isEmpty {
            let text = low.joined(separator: " ")
            if change.duration == nil, let delay = ReminderParser.Spec.parseDelay(text), !text.hasPrefix("in ") {
                // "make it 2 hours"
                change.duration = delay
            } else if case .date(let date)? = EventTime.parse(text, now: now, calendar: calendar),
                      !isClockOnly(text) {
                change.start = date
            } else if let date = EventTime.clock(text, on: draft.start, calendar: calendar) {
                // "make it 2pm" keeps the draft's day.
                change.start = date
            } else {
                return .other
            }
        }
        return change == Change() ? .other : .change(change)
    }

    // Checks a draft's numbers; nil when it's fine, otherwise the reason.
    static func problem(title: String, start: Date, duration: TimeInterval, now: Date) -> String? {
        if title.isEmpty { return askWhen }
        if title.count > maxTitleLength { return tooLong }
        if SecretFilter.containsSecret(title) { return secret }
        if start <= now { return pastTime }
        if start > now.addingTimeInterval(TimeInterval(maxDaysAhead) * 86_400) { return tooFar }
        if duration < minDuration || duration > maxDuration { return badDuration }
        return nil
    }

    private static func finish(_ parsed: Parsed, now: Date) -> Outcome {
        if parsed.title.isEmpty { return .unclear(askWhen) }
        if let problem = problem(title: parsed.title, start: parsed.start, duration: parsed.duration, now: now) {
            return .refused(problem)
        }
        for extra in [parsed.location, parsed.note].compactMap({ $0 }) where SecretFilter.containsSecret(extra) {
            return .refused(secret)
        }
        return .parsed(parsed)
    }

    // "… to my Work calendar", "… in the calendar": the name, "" for no name, nil for none.
    private static func takeCalendar(_ words: inout [String], _ lower: inout [String]) -> String? {
        guard let last = lower.last, last == "calendar" else { return nil }
        let end = lower.count - 1
        guard let prep = lower[..<end].lastIndex(where: { ["to", "in", "on", "into"].contains($0) }),
              end - prep <= 5 else { return nil }
        var nameStart = prep + 1
        if nameStart < end, ["my", "the"].contains(lower[nameStart]) { nameStart += 1 }
        let name = words[nameStart..<end].map { bare($0) }.joined(separator: " ")
        words.removeSubrange(prep...)
        lower.removeSubrange(prep...)
        return name
    }

    // "for 2 hours", "for half an hour", anywhere after the first word.
    private static func takeDuration(_ words: inout [String], _ lower: inout [String]) -> TimeInterval? {
        for index in lower.indices where lower[index] == "for" {
            for end in stride(from: min(lower.count, index + 7), to: index + 1, by: -1) {
                guard let delay = ReminderParser.Spec.parseDelay(lower[(index + 1)..<end].joined(separator: " ")) else { continue }
                words.removeSubrange(index..<end)
                lower.removeSubrange(index..<end)
                return delay
            }
        }
        return nil
    }

    private static func isClockOnly(_ text: String) -> Bool {
        let trimmed = text.hasPrefix("at ") ? String(text.dropFirst(3)) : text
        return ReminderParser.Spec.parseClock(trimmed) != nil
    }

    // The message's words, single-spaced, without a trailing full stop, question mark or "please".
    private static func tokens(_ message: String) -> [String] {
        var text = message.replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = text.last, ".!?".contains(last) { text.removeLast() }
        var words = text.split(separator: " ").map(String.init)
        if words.count > 1, words.last?.lowercased() == "please" { words.removeLast() }
        return words
    }

    // A word without commas around it, for matching.
    private static func bare(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet(charactersIn: ","))
    }

    private static func clean(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ",;:-".contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static func nonEmpty(_ text: String) -> String? { text.isEmpty ? nil : text }
}

// A "when" for an event: the reminder parser's forms, or a date like "3 November".
enum EventTime: Equatable, Sendable {
    case date(Date)
    // A day with no time: Vexi asks rather than making an all-day event.
    case missingTime

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                         "october", "november", "december"]

    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> EventTime? {
        if let spec = ReminderParser.Spec.parse(text) {
            if case .at(.missingTime, _, _, _) = spec { return .missingTime }
            return spec.date(after: now, calendar: calendar).map(EventTime.date)
        }
        // "on 3 November at 10am", "at 10am on 3 November", "November 3rd at 10".
        var words = text.split(separator: " ").map(String.init)
        var clockWords: [String] = []
        if let at = words.firstIndex(of: "at") {
            if at == 0 {
                guard let on = words.firstIndex(of: "on") else { return nil }
                clockWords = Array(words[1..<on])
                words = Array(words[on...])
            } else {
                clockWords = Array(words[(at + 1)...])
                words = Array(words[..<at])
            }
            guard !clockWords.isEmpty else { return nil }
        }
        guard let day = day(words, now: now, calendar: calendar) else { return nil }
        guard !clockWords.isEmpty else { return .missingTime }
        return clock(clockWords.joined(separator: " "), on: day, calendar: calendar).map(EventTime.date)
    }

    // A clock time on a given day. Without am or pm, 1 to 6 is the afternoon.
    static func clock(_ text: String, on day: Date, calendar: Calendar = .current) -> Date? {
        let trimmed = text.hasPrefix("at ") ? String(text.dropFirst(3)) : text
        guard let clock = ReminderParser.Spec.parseClock(trimmed) else { return nil }
        let hour: Int = switch clock.meridiem {
        case .am: clock.hour == 12 ? 0 : clock.hour
        case .pm: clock.hour == 12 ? 12 : clock.hour + 12
        case .none: (1...6).contains(clock.hour) ? clock.hour + 12 : clock.hour
        }
        return calendar.date(bySettingHour: hour, minute: clock.minute, second: 0, of: calendar.startOfDay(for: day))
    }

    // "3 November", "3rd of November", "November 3", with an optional year. Without a
    // year, a date already gone this year means next year.
    static func day(_ words: [String], now: Date, calendar: Calendar = .current) -> Date? {
        var words = words.filter { !["on", "the", "of"].contains($0) }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
        var year: Int?
        if words.count == 3, let last = Int(words[2]), last > 2000 {
            year = last
            words.removeLast()
        }
        guard words.count == 2 else { return nil }
        let (dayText, monthText) = month(words[0]) != nil ? (words[1], words[0]) : (words[0], words[1])
        guard let month = month(monthText), let day = dayNumber(dayText) else { return nil }
        let thisYear = calendar.component(.year, from: now)
        var components = DateComponents(year: year ?? thisYear, month: month, day: day)
        guard var date = calendar.date(from: components),
              calendar.component(.day, from: date) == day else { return nil }
        if year == nil, date < calendar.startOfDay(for: now) {
            components.year = thisYear + 1
            guard let next = calendar.date(from: components) else { return nil }
            date = next
        }
        return date
    }

    private static func month(_ word: String) -> Int? {
        let word = word.lowercased()
        guard word.count >= 3 else { return nil }
        if word == "sept" { return 9 }
        return months.firstIndex { $0 == word || $0.hasPrefix(word) && word.count == 3 }.map { $0 + 1 }
    }

    private static func dayNumber(_ word: String) -> Int? {
        var word = word.lowercased()
        for suffix in ["st", "nd", "rd", "th"] where word.hasSuffix(suffix) { word.removeLast(2) }
        guard let value = Int(word), (1...31).contains(value) else { return nil }
        return value
    }
}

// The fixed lines for drafts and saves.
enum EventDraftLines {
    static let dropped = "Dropped that draft. Nothing was saved."
    static let droppedSwitchOff = "Adding events was switched off, so I dropped the draft. Nothing was saved."

    static func draft(_ draft: EventDraft, calendars: CalendarList, now: Date, personality: Bool,
                      calendar: Calendar = .current) -> String {
        let header = personality ? "Here's the draft. Not saved until you say so:" : "Draft event, not saved yet:"
        var lines = [header, "- \(CalendarMailLines.safe(draft.title))", "- " + when(draft, now: now, calendar: calendar)]
        if let chosen = draft.calendar {
            lines.append("- Calendar: \(calendars.label(for: chosen))")
        } else if let fallback = calendars.defaultCalendar {
            lines.append("- Calendar: \(calendars.label(for: fallback)) (your default, as you didn't name one)")
        }
        if let location = draft.location { lines.append("- Location: \(CalendarMailLines.safe(location))") }
        if let note = draft.note { lines.append("- Note: \(CalendarMailLines.safe(note))") }
        lines.append("Say \u{201C}yes\u{201D} to save it, tell me what to change, or say anything else to drop it.")
        return lines.joined(separator: "\n")
    }

    static func saved(_ draft: EventDraft, to chosen: CalendarChoice, calendars: CalendarList, now: Date,
                      personality: Bool, calendar: Calendar = .current) -> String {
        let text = "\(CalendarMailLines.safe(draft.title)), \(when(draft, now: now, calendar: calendar)), in \(calendars.label(for: chosen))."
        return personality ? "Saved: \(text) Now actually turn up." : "Saved: \(text)"
    }

    // "Friday 31 October, 13:00–14:00 (1 hour)".
    static func when(_ draft: EventDraft, now: Date, calendar: Calendar = .current) -> String {
        let day = CalendarMailLines.dayName(draft.start, now: now, calendar: calendar)
        let longDay = ["Today", "Tomorrow"].contains(day) ? day : CalendarMailLines.format(draft.start, "EEEE d MMMM", calendar: calendar)
        let clock = ReminderParser.clock(draft.start, calendar: calendar) + "–" + ReminderParser.clock(draft.end, calendar: calendar)
        return "\(longDay), \(clock) (\(length(draft.duration)))"
    }

    static func length(_ duration: TimeInterval) -> String {
        let minutes = Int((duration / 60).rounded())
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) minutes" }
        let hourText = hours == 1 ? "1 hour" : "\(hours) hours"
        return rest == 0 ? hourText : "\(hourText) \(rest) minutes"
    }
}
