import Foundation

// Answers calendar and mail questions in chat, and keeps the one event draft waiting for
// a "yes". Every line it returns is fixed text, never the model's, and the chat keeps
// those lines (and the question) out of cloud context, memory and the history.
@MainActor
final class CalendarMailAssistant {
    struct Outcome: Equatable {
        // What Vexi says, in order.
        var lines: [String] = []
        // True when the message was dealt with here; false lets the chat carry on.
        var handled = false
        // True when the user's message was itself about calendar or mail.
        var privateMessage = false
        // Clickable labels inside the lines (Safari history list).
        var links: [ChatLink] = []

        static let notMine = Outcome()
    }

    private(set) var pendingDraft: EventDraft?
    var onDiagnostic: ((String) -> Void)?

    private let preferences: VexiPreferences
    private let calendarSource: any CalendarSource
    private let mailSource: any MailSource
    private let now: () -> Date
    private let clock: Calendar
    private var pendingCalendars = CalendarList(calendars: [], defaultID: nil)

    init(preferences: VexiPreferences, calendar: any CalendarSource, mail: any MailSource,
         now: @escaping () -> Date = { Date() }, clock: Calendar = .current) {
        self.preferences = preferences
        calendarSource = calendar
        mailSource = mail
        self.now = now
        self.clock = clock
    }

    // Clearing the chat drops a waiting draft.
    func clear() {
        pendingDraft = nil
    }

    // A reply to a waiting draft: "yes" saves it, a change updates it, anything else drops
    // it and the chat carries on with the message. Runs before every other check.
    func handleDraftReply(_ message: String) async -> Outcome {
        guard let draft = pendingDraft else { return .notMine }
        guard preferences.isCalendarWriteEnabled else {
            pendingDraft = nil
            return Outcome(lines: [EventDraftLines.droppedSwitchOff])
        }
        let now = now()
        switch EventRequestParser.reply(to: message, draft: draft, now: now, calendar: clock) {
        case .confirm:
            return await save(draft, now: now)
        case .cancel:
            pendingDraft = nil
            onDiagnostic?("Calendar: draft dropped.")
            return Outcome(lines: [EventDraftLines.dropped], handled: true, privateMessage: true)
        case .other:
            pendingDraft = nil
            onDiagnostic?("Calendar: draft dropped.")
            return Outcome(lines: [EventDraftLines.dropped])
        case .change(let change):
            return await apply(change, to: draft, now: now)
        }
    }

    // A new event request, or a calendar or mail question. With cloud chat on, Vexi
    // refuses: none of it goes to the cloud model, not even the question.
    func handle(_ message: String, cloudInUse: Bool) async -> Outcome {
        let now = now()
        let request = EventRequestParser.parse(message, now: now, calendar: clock)
        if request != .notRequest {
            guard preferences.isCalendarWriteEnabled else { return reply(CalendarMailLines.addEventsOff) }
            if cloudInUse { return refuse("Calendar request") }
            return await startDraft(request, now: now)
        }
        if let question = CalendarQuery.parse(message), question.explicit || preferences.isCalendarEnabled {
            guard preferences.isCalendarEnabled else { return reply(CalendarMailLines.calendarOff) }
            if cloudInUse { return refuse("Calendar question") }
            return await answerCalendar(question, now: now)
        }
        if let question = MailQuery.parse(message) {
            guard preferences.isMailEnabled else { return reply(CalendarMailLines.mailOff) }
            if cloudInUse { return refuse("Mail question") }
            return await answerMail(question, now: now)
        }
        return .notMine
    }

    // MARK: Reading

    private func answerCalendar(_ question: CalendarQuery.Request, now: Date) async -> Outcome {
        guard await calendarSource.ensureAccess() else { return reply(CalendarMailLines.calendarDenied) }
        let range = CalendarQuery.range(for: question.span, now: now, calendar: clock)
        do {
            let items = CalendarQuery.select(try await calendarSource.events(from: range.start, to: range.end),
                                             span: question.span, now: now)
            // Counts only, never titles.
            onDiagnostic?("Calendar question: \(min(items.count, CalendarMailLines.maxItems)) of \(items.count) events shown.")
            return reply(CalendarMailLines.calendarAnswer(items, span: question.span, now: now,
                                                          personality: preferences.isPersonalityEnabled, calendar: clock))
        } catch {
            onDiagnostic?("Calendar question: failed.")
            return reply(CalendarMailLines.line(for: error))
        }
    }

    private func answerMail(_ question: MailQuery.Request, now: Date) async -> Outcome {
        do {
            let items = MailQuery.select(try await mailSource.recentMessages(limit: MailQuery.scanLimit),
                                         request: question, now: now, calendar: clock)
            onDiagnostic?("Mail question: \(min(items.count, CalendarMailLines.maxItems)) of \(items.count) messages shown.")
            return reply(CalendarMailLines.mailAnswer(items, request: question, now: now,
                                                      personality: preferences.isPersonalityEnabled, calendar: clock))
        } catch {
            onDiagnostic?("Mail question: failed.")
            return reply(CalendarMailLines.line(for: error))
        }
    }

    // Summarise scope: the text of the newest message, read or unread, from a sender if one is named. Local model only, so
    // cloud chat refuses.
    static let noMailToSummarise = "I can't find a message to summarise in your newest inbox messages."

    enum SummaryResult {
        case read(FocusedContent.Read)
        case refused(Outcome)
    }

    func mailToSummarise(from sender: String?, cloudInUse: Bool) async -> SummaryResult {
        guard preferences.isMailEnabled else { return .refused(reply(CalendarMailLines.mailOff)) }
        if cloudInUse { return .refused(refuse("Mail summary")) }
        do {
            let found = try await mailSource.newestMessage(from: sender)
            guard let message = found else { return .refused(reply(Self.noMailToSummarise)) }
            let cleaned = ScreenText.clean(message.body.components(separatedBy: .newlines), limit: FocusedContent.maxCharacters)
            guard !cleaned.text.isEmpty else { return .refused(reply(FocusedContent.Refusal.nothingRead.message)) }
            // Counts only, never the sender, subject or text.
            onDiagnostic?("Mail summary: 1 message read, \(cleaned.text.count) characters.")
            return .read(FocusedContent.Read(
                source: .mail(sender: CalendarMailLines.safe(message.item.senderName),
                              subject: CalendarMailLines.safe(message.item.subject)),
                appName: "Mail", text: cleaned.text, droppedLines: cleaned.droppedLines))
        } catch {
            onDiagnostic?("Mail summary: failed.")
            return .refused(reply(CalendarMailLines.line(for: error)))
        }
    }

    // MARK: Writing

    private func startDraft(_ request: EventRequestParser.Outcome, now: Date) async -> Outcome {
        let parsed: EventRequestParser.Parsed
        switch request {
        case .notRequest: return .notMine
        case .unclear(let line), .refused(let line): return reply(line)
        case .parsed(let found): parsed = found
        }
        guard await calendarSource.ensureAccess() else { return reply(CalendarMailLines.calendarDenied) }
        let calendars: CalendarList
        do {
            calendars = try await calendarSource.writableCalendars()
        } catch {
            return reply(CalendarMailLines.line(for: error))
        }
        var chosen: CalendarChoice?
        if let name = parsed.calendarName, !name.isEmpty {
            guard let found = calendars.named(name) else { return reply(Self.notFound(name, in: calendars)) }
            chosen = found
        } else if calendars.defaultCalendar == nil {
            return reply(calendars.calendars.isEmpty ? CalendarMailLines.noCalendar : Self.whichCalendar(calendars))
        }
        let draft = EventDraft(title: parsed.title, start: parsed.start, duration: parsed.duration, calendar: chosen,
                               location: parsed.location, note: parsed.note)
        pendingDraft = draft
        pendingCalendars = calendars
        onDiagnostic?("Calendar: draft shown, waiting for a yes.")
        return reply(EventDraftLines.draft(draft, calendars: calendars, now: now,
                                           personality: preferences.isPersonalityEnabled, calendar: clock))
    }

    private func apply(_ change: EventRequestParser.Change, to draft: EventDraft, now: Date) async -> Outcome {
        var updated = draft
        if let title = change.title { updated.title = title }
        if let start = change.start { updated.start = start }
        if let duration = change.duration { updated.duration = duration }
        if let name = change.calendarName {
            if name.isEmpty {
                updated.calendar = nil
            } else if let found = pendingCalendars.named(name) {
                updated.calendar = found
            } else {
                // The draft stays as it was.
                return reply(Self.notFound(name, in: pendingCalendars))
            }
        }
        if let problem = EventRequestParser.problem(title: updated.title, start: updated.start,
                                                    duration: updated.duration, now: now) {
            return reply(problem + " The draft is unchanged.")
        }
        pendingDraft = updated
        onDiagnostic?("Calendar: draft changed, waiting for a yes.")
        return reply(EventDraftLines.draft(updated, calendars: pendingCalendars, now: now,
                                           personality: preferences.isPersonalityEnabled, calendar: clock))
    }

    // Saves only a draft the user just confirmed, once.
    private func save(_ draft: EventDraft, now: Date) async -> Outcome {
        pendingDraft = nil
        if let problem = EventRequestParser.problem(title: draft.title, start: draft.start,
                                                    duration: draft.duration, now: now) {
            return reply(problem + " Nothing was saved.")
        }
        guard await calendarSource.ensureAccess() else { return reply(CalendarMailLines.calendarDenied) }
        do {
            let chosen = try await calendarSource.save(draft)
            onDiagnostic?("Calendar: 1 event saved after a yes.")
            return reply(EventDraftLines.saved(draft, to: chosen, calendars: pendingCalendars, now: now,
                                               personality: preferences.isPersonalityEnabled, calendar: clock))
        } catch {
            onDiagnostic?("Calendar: saving failed.")
            return reply(CalendarMailLines.line(for: error))
        }
    }

    // MARK: Lines

    private func reply(_ line: String) -> Outcome {
        Outcome(lines: [line], handled: true, privateMessage: true)
    }

    private func refuse(_ what: String) -> Outcome {
        onDiagnostic?("\(what): refused, cloud chat is on.")
        return reply(CalendarMailLines.cloudRefusal)
    }

    static func notFound(_ name: String, in calendars: CalendarList) -> String {
        "I can't find a calendar called \u{201C}\(CalendarMailLines.safe(name))\u{201D} that I can add to. " + names(calendars)
    }

    static func whichCalendar(_ calendars: CalendarList) -> String {
        "Which calendar? macOS has no default one set. " + names(calendars)
    }

    private static func names(_ calendars: CalendarList) -> String {
        let names = calendars.calendars.prefix(CalendarMailLines.maxItems).map { CalendarMailLines.safe(calendars.label(for: $0)) }
        return names.isEmpty ? "You have none I can write to." : "Yours: " + names.joined(separator: ", ") + "."
    }
}
