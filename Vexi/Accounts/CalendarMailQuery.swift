import Foundation

// Reads a chat message as a calendar question, with fixed rules and never the model.
// A message that names the calendar ("any meetings tomorrow?") is always a calendar
// question, so with the switch off it gets the off line. A vaguer one ("what's next?")
// counts only while the Calendar switch is on, so it doesn't steal ordinary chat, unless
// it names a day ("what's on today?"), which is plainly about the calendar.
enum CalendarQuery {
    enum Span: Equatable, Sendable { case next, today, tomorrow, week }

    struct Request: Equatable, Sendable {
        let span: Span
        // Names the calendar outright, rather than a phrase like "what's next?".
        let explicit: Bool
    }

    static let calendarWords: Set<String> = [
        "calendar", "calendars", "meeting", "meetings", "appointment", "appointments", "schedule", "agenda", "events", "diary",
    ]
    static let vaguePhrases = [
        "what's next", "whats next", "what is next", "what have i got",
        "what've i got", "am i free", "am i busy", "what's my day", "what does my day",
        "what's up next", "what's coming up", "whats coming up",
    ]
    // "What's on" is also used for TV and plans, so it counts only with a day word.
    static let onPhrases = ["what's on", "whats on", "what is on", "anything on"]
    // Words a calendar or mail question can start with.
    static let dayWords: Set<String> = ["today", "tomorrow", "tonight", "week"]
    static let questionStarts: Set<String> = [
        "what", "what's", "whats", "what've", "when", "any", "anything", "show", "list", "check", "do", "am", "is",
        "are", "have", "has", "had", "got", "tell", "read", "did", "who", "how", "new", "unread", "latest", "recent",
    ]

    static func parse(_ message: String) -> Request? {
        let lower = ReminderParser.normalise(message)
        let words = CalendarMailText.words(lower)
        guard !words.isEmpty else { return nil }
        let isQuestion = CalendarMailText.isQuestion(message, words: words)
        let namesDay = words.contains(where: dayWords.contains)
        let vague = vaguePhrases.contains { lower.hasPrefix($0) }
            || (namesDay && onPhrases.contains { lower.hasPrefix($0) })
        let explicit = (words.contains(where: calendarWords.contains) || (vague && namesDay)) && isQuestion
        guard explicit || vague else { return nil }
        return Request(span: span(lower, words: words), explicit: explicit)
    }

    static func span(_ lower: String, words: [String]) -> Span {
        if words.contains("tomorrow") { return .tomorrow }
        if words.contains("week") { return .week }
        if words.contains("today") || words.contains("tonight") { return .today }
        return .next
    }

    // The window searched for a span: today and tomorrow are whole days, "next" and
    // "this week" run seven days from now.
    static func range(for span: Span, now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let day: TimeInterval = 86_400
        switch span {
        case .today:
            return (today, calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(day))
        case .tomorrow:
            let start = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(day)
            return (start, calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(day))
        case .next, .week:
            return (now, calendar.date(byAdding: .day, value: 7, to: now) ?? now.addingTimeInterval(7 * day))
        }
    }

    // Soonest first, at most 10; "next" leaves out what has already finished.
    static func select(_ items: [CalendarItem], span: Span, now: Date) -> [CalendarItem] {
        items.filter { span != .next || $0.end > now }
            .sorted { $0.start == $1.start ? $0.title < $1.title : $0.start < $1.start }
    }
}

// Reads a chat message as a question about the inbox. Asking Vexi to send, write, reply
// or forward isn't a mail question, so it goes to the model as usual (which can't send).
enum MailQuery {
    // How many of the newest inbox messages are read for one answer.
    static let scanLimit = 50

    struct Request: Equatable, Sendable {
        var unreadOnly = false
        var from: String?
        var todayOnly = false
    }

    static let mailWords: Set<String> = ["mail", "mails", "email", "emails", "e-mail", "e-mails", "inbox"]
    static let writeWords: Set<String> = ["send", "write", "draft", "compose", "reply", "forward", "sending", "writing"]
    private static let fromStops: Set<String> = ["today", "yesterday", "this", "in", "on", "lately", "recently", "please"]

    static func parse(_ message: String) -> Request? {
        let lower = ReminderParser.normalise(message)
        let words = CalendarMailText.words(lower)
        guard !words.isEmpty, words.contains(where: mailWords.contains),
              !words.contains(where: writeWords.contains) else { return nil }
        let isQuestion = CalendarMailText.isQuestion(message, words: words)
        guard isQuestion else { return nil }
        var request = Request()
        request.unreadOnly = words.contains("unread") || words.contains("new") || lower.contains("haven't read")
            || lower.contains("not read")
        request.todayOnly = words.contains("today")
        // "from Sam", keeping the user's spelling.
        let original = CalendarMailText.words(message.replacingOccurrences(of: "\u{2019}", with: "'"), keepCase: true)
        if let index = original.firstIndex(where: { $0.lowercased() == "from" }) {
            let name = original[(index + 1)...].prefix { !fromStops.contains($0.lowercased()) }
                .joined(separator: " ")
            if !name.isEmpty { request.from = name }
        }
        return request
    }

    // Whether a message is from the sender named, by name or address. Any message, when no sender is named.
    static func matches(_ item: MailItem, sender: String?) -> Bool {
        guard let wanted = sender?.lowercased(), !wanted.isEmpty else { return true }
        return item.senderName.lowercased().contains(wanted) || item.senderAddress.lowercased().contains(wanted)
    }

    // Newest first, filtered by the request; the caller caps the list at 10.
    static func select(_ items: [MailItem], request: Request, now: Date, calendar: Calendar = .current) -> [MailItem] {
        items.filter { item in
            if request.unreadOnly, item.isRead { return false }
            if request.todayOnly, !calendar.isDate(item.date, inSameDayAs: now) { return false }
            if let from = request.from?.lowercased() {
                return item.senderName.lowercased().contains(from) || item.senderAddress.lowercased().contains(from)
            }
            return true
        }
        .sorted { $0.date > $1.date }
    }
}

enum CalendarMailText {
    private static let polite: Set<String> = ["can", "could", "would", "will", "you", "please", "vexi", "nissling", "hey", "oi"]

    // Ends with a question mark, or starts (after "can you" and the like) with a question word.
    static func isQuestion(_ message: String, words: [String]) -> Bool {
        if message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { return true }
        guard let first = words.first(where: { !polite.contains($0) }) else { return false }
        return CalendarQuery.questionStarts.contains(first)
    }

    // Words of a message, without punctuation other than apostrophes and hyphens.
    static func words(_ text: String, keepCase: Bool = false) -> [String] {
        let source = keepCase ? text : text.lowercased()
        return source.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" || $0 == "@" || $0 == ".") })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".'-")) }
            .filter { !$0.isEmpty }
    }
}

// The fixed lines for calendar and mail: no model, so nothing is garbled or invented,
// and the secret filter runs on every title, subject and sender before it's shown.
enum CalendarMailLines {
    static let maxItems = 10
    static let hidden = "[hidden: looked like a password or code]"

    static let calendarOff = "Calendar is off, so I can't see it. Turn on Calendar in Settings → Calendar & Mail, then ask again."
    static let mailOff = "Mail is off, so I can't see your inbox. Turn on Mail in Settings → Calendar & Mail, then ask again."
    static let addEventsOff = "Adding events is off. Turn on Let Nissling add events in Settings → Calendar & Mail, then ask again."
    static let cloudRefusal = "Your calendar and mail never go to the cloud model, not even the question. Use Local Model in the menu to ask me that."
    static let cloudStripped = "(Some private lines from earlier in this chat were left out of what went to the cloud model.)"
    static let calendarDenied = "macOS hasn't given me your calendars. Allow Nissling in System Settings → Privacy & Security → Calendars (full access), then ask again."
    static let noCalendar = "There's no calendar I can add events to. Add one in the Calendar app first."
    static let mailRefused = "macOS wouldn't let me ask Mail. Allow Nissling for Mail in System Settings → Privacy & Security → Automation. If it's already allowed, this build of Nissling isn't permitted to script Mail."
    static let mailNotRunning = "Mail isn't open. Open Mail and ask again; I won't start it for you."
    static let mailFilesNoAccess = "Nissling needs Full Disk Access to read Mail with Mail closed. Settings → Permissions."
    static let mailFilesChanged = "Mail's files changed shape, probably after a macOS update. Open Mail and I can still read it."
    static let mailMessageNotFound = "I couldn't find that message in Mail any more, so I left it alone."
    static let mailTimedOut = "Mail took too long to answer, so I've got nothing. Try again in a moment."

    static func mailFailed(_ code: Int) -> String {
        "Mail didn't answer properly (error \(code)), so I've got nothing, and I won't make it up."
    }

    static func safe(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "(no title)" }
        return SecretFilter.containsSecret(trimmed) ? hidden : trimmed
    }

    static func line(for error: Error) -> String {
        switch error as? CalendarMailError {
        case .calendarDenied: calendarDenied
        case .noCalendar: noCalendar
        case .saveFailed(let reason): "Calendar didn't save that (\(reason)). Nothing was added."
        case .mailRefused: mailRefused
        case .mailNotRunning: mailNotRunning
        case .mailTimedOut: mailTimedOut
        case .mailFilesNoAccess: mailFilesNoAccess
        case .mailFilesChanged: mailFilesChanged
        case .mailMessageNotFound: mailMessageNotFound
        case .mailFailed(let code): mailFailed(code)
        case nil: "That didn't work (\(error.localizedDescription)), and I won't make up an answer."
        }
    }

    // MARK: Calendar

    static func calendarAnswer(_ items: [CalendarItem], span: CalendarQuery.Span, now: Date, personality: Bool,
                               calendar: Calendar = .current) -> String {
        guard !items.isEmpty else {
            let when = switch span {
            case .next: "in the next 7 days"
            case .today: "today"
            case .tomorrow: "tomorrow"
            case .week: "in the next 7 days"
            }
            return personality ? "Nothing in your calendar \(when). Suspiciously free." : "There's nothing in your calendar \(when)."
        }
        let shown = items.prefix(maxItems).map { "- " + eventLine($0, now: now, calendar: calendar) }
        var text = (personality ? "Here's what's eating your time:\n" : "From your calendar:\n") + shown.joined(separator: "\n")
        if items.count > maxItems { text += "\n…and \(items.count - maxItems) more." }
        return text
    }

    static func eventLine(_ item: CalendarItem, now: Date, calendar: Calendar = .current) -> String {
        var day = dayName(item.start, now: now, calendar: calendar)
        // A long all-day event also names its last day; a midnight end belongs to the day before.
        let last = max(item.start, item.end.addingTimeInterval(-1))
        if item.isAllDay, !calendar.isDate(item.start, inSameDayAs: last) {
            day += " to \(dayName(last, now: now, calendar: calendar))"
        }
        let when = item.isAllDay ? "\(day), all day"
            : "\(day), \(ReminderParser.clock(item.start, calendar: calendar))–\(ReminderParser.clock(item.end, calendar: calendar))"
        let name = safe(item.calendarName)
        return "\(when): \(safe(item.title))" + (item.calendarName.isEmpty ? "" : " (\(name))")
    }

    // "Today", "Tomorrow" or "Fri 31 Oct".
    static func dayName(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return format(date, "EEE d MMM", calendar: calendar)
    }

    static func format(_ date: Date, _ pattern: String, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    // MARK: Mail

    static func mailAnswer(_ items: [MailItem], request: MailQuery.Request, now: Date, personality: Bool,
                           calendar: Calendar = .current) -> String {
        let filtered = request.unreadOnly || request.from != nil || request.todayOnly
        let scope = filtered ? " in your \(MailQuery.scanLimit) newest inbox messages" : ""
        guard !items.isEmpty else {
            return personality ? "Nothing\(scope). Either you've read it all or nobody's writing to you."
                : "There's nothing that matches\(scope)."
        }
        // Rows that would read the same (one sender, one shown subject) share a line, so a run
        // of hidden codes doesn't fill the list; different emails from one person stay apart.
        var groups: [[MailItem]] = []
        for item in items {
            let key = { (mail: MailItem) in [mail.senderAddress.lowercased(), safe(mail.subject)] }
            if let index = groups.firstIndex(where: { key($0[0]) == key(item) }) {
                groups[index].append(item)
            } else {
                groups.append([item])
            }
        }
        let shown = Array(groups.prefix(maxItems))
        // An address is shown only where two senders share a name.
        let clashing = Set(Dictionary(grouping: shown.map { $0[0] }, by: { $0.senderName.lowercased() })
            .filter { Set($0.value.map { $0.senderAddress.lowercased() }).count > 1 }.keys)
        let lines = shown.map { group in
            let item = group[0]
            let sender = safe(item.senderName) + (clashing.contains(item.senderName.lowercased()) ? " <\(item.senderAddress)>" : "")
            let when = "\(dayName(item.date, now: now, calendar: calendar)) \(ReminderParser.clock(item.date, calendar: calendar))"
            let unread = group.filter { !$0.isRead }.count
            guard group.count > 1 else { return "- \(when), \(sender): \(safe(item.subject))" + (unread > 0 ? " (unread)" : "") }
            return "- \(when), \(sender) (\(group.count) emails): \(safe(item.subject))" + (unread > 0 ? " (\(unread) unread)" : "")
        }
        let header = filtered ? "From your \(MailQuery.scanLimit) newest inbox messages:\n"
            : (personality ? "Your inbox, newest first, in all its glory:\n" : "Your newest inbox messages:\n")
        var text = header + lines.joined(separator: "\n")
        if groups.count > maxItems { text += "\n…and \(groups.count - maxItems) more." }
        return text
    }
}
