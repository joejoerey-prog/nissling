import Foundation
import Observation

// Milestones 14b and 14c: runs the morning mail triage. A timer checks once a minute; when it's due
// (MailTriage.isDue) and Vexi is free to show a bubble, it reads the unread mail through Mail,
// asks the LOCAL model which messages need the user, and shows a fixed line built from counts.
// The list waits in memory (`lastList`) for a tap on the bubble. Nothing is saved anywhere, and
// the diagnostics get counts only, never a sender, subject or text. With the 14c switches on,
// and only after a real ranked run, it then saves reply drafts, flags mail and adds to-dos for
// the mail the model said needs the user (MailActions). It never sends, moves or deletes.
@MainActor
@Observable
final class MailTriageRunner {
    static let fastArgument = "--vexi-fast-triage"
    static let readingLine = "Reading your mail…"
    static let modelTimeout: Duration = .seconds(120)

    var isEnabled: Bool {
        didSet {
            preferences.isTriageEnabled = isEnabled
            activity?("Mail triage: \(isEnabled ? "on" : "off").")
            restart()
        }
    }
    private(set) var isRunning = false

    // The list for the chat and the bubble line it goes with, kept in memory only.
    @ObservationIgnored private(set) var lastList: String?
    @ObservationIgnored private(set) var lastBubble: String?

    // Set by the app delegate.
    @ObservationIgnored var canShow: () -> Bool = { false }
    @ObservationIgnored var show: ((String) -> Void)?
    @ObservationIgnored var activity: ((String) -> Void)?
    // The LOCAL model only: nil when it isn't available or gave nothing.
    @ObservationIgnored var rank: @MainActor ([ChatMessage]) async -> String? = { _ in nil }
    // The LOCAL model's plain-text reply for a draft: nil when it isn't available or gave nothing.
    @ObservationIgnored var write: @MainActor ([ChatMessage]) async -> String? = { _ in nil }
    // Adds one line to Vexi/Inbox.md; true only when it was saved.
    @ObservationIgnored var saveTodo: (String) -> Bool = { _ in false }
    @ObservationIgnored var eventCount: () async -> Int? = { nil }
    @ObservationIgnored var reminderCount: () -> Int? = { nil }

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let mail: any MailSource
    @ObservationIgnored private let writer: any MailWriting
    @ObservationIgnored private let ledger: MailActionLedger
    @ObservationIgnored private let isFast: Bool
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    init(preferences: VexiPreferences, mail: any MailSource, writer: any MailWriting, ledger: MailActionLedger,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.preferences = preferences
        self.mail = mail
        self.writer = writer
        self.ledger = ledger
        isFast = arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(Self.fastArgument)
        isEnabled = preferences.isTriageEnabled
        restart()
    }

    // Why runNow() did nothing, for the chat line.
    enum RunRefusal: Equatable {
        case off
        case busy
    }

    // The Run now button and "/mail": ignores the clock, but still needs both switches.
    @discardableResult
    func runNow() -> RunRefusal? {
        guard isEnabled, preferences.isMailEnabled else { return .off }
        guard !isRunning else { return .busy }
        start(now: Date())
        return nil
    }

    private func restart() {
        tickTask?.cancel()
        tickTask = nil
        guard isEnabled else { return }
        let tick: Duration = isFast ? .seconds(1) : .seconds(60)
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: tick)
            }
        }
    }

    private func check() {
        guard isEnabled, preferences.isMailEnabled, !isRunning else { return }
        let now = Date()
        guard MailTriage.isDue(now: now, lastRun: preferences.triageLastRun,
                               earliestHour: isFast ? 0 : MailTriage.earliestHour,
                               latestHour: isFast ? 24 : MailTriage.latestHour,
                               interval: isFast ? MailTriage.fastInterval : nil),
              canShow() else { return }
        start(now: now)
    }

    // The run is recorded as started, so a failure isn't retried the same morning.
    private func start(now: Date) {
        preferences.triageLastRun = now
        isRunning = true
        lastList = nil
        lastBubble = nil
        show?(Self.readingLine)
        activity?("Mail triage: started.")
        Task { [weak self] in
            await self?.run()
            self?.isRunning = false
        }
    }

    private func run() async {
        let fetched: [MailBody]
        do {
            fetched = try await mail.unreadMessages(limit: MailTriage.maxMessages)
        } catch {
            activity?("Mail triage: Mail gave nothing.")
            show?((error as? CalendarMailError) == .mailNotRunning
                  ? MailTriage.mailClosed : CalendarMailLines.line(for: error))
            return
        }
        let messages = MailTriage.prepared(fetched.map {
            MailTriage.Message(sender: $0.item.senderName.isEmpty ? $0.item.senderAddress : $0.item.senderName,
                               subject: $0.item.subject, date: $0.item.date, body: $0.body,
                               isBulk: $0.isBulk, messageID: $0.messageID)
        })
        var picks: [Int]?
        if !messages.isEmpty, let reply = await timed(MailTriage.prompt(for: messages), using: rank) {
            picks = MailTriage.parse(reply, count: messages.count)
        }
        let ranked = MailTriage.ranked(messages, picks: picks)
        let events = preferences.isCalendarEnabled ? await eventCount() : nil
        let synced = MailTriage.syncedLine(await mail.lastSynced())
        var line = MailTriage.bubbleLine(needing: ranked.needing, total: ranked.messages.count,
                                         topSender: ranked.needing > 0 ? ranked.messages.first?.sender : nil,
                                         eventCount: events, reminderCount: reminderCount(),
                                         personality: preferences.isPersonalityEnabled, ranked: ranked.wasRanked,
                                         pick: Int.random(in: 0..<2))
        if let synced { line += " " + synced }
        lastList = (synced.map { $0 + "\n" } ?? "") + MailTriage.listText(ranked)
        lastBubble = line
        show?(line)
        activity?("Mail triage: \(ranked.messages.count) unread, \(ranked.needing) need you"
                  + (ranked.wasRanked ? "." : " (not ranked)."))
        await act(on: ranked)
    }

    // The 14c actions, after the first bubble: to-dos, then flags, then drafts. Each is recorded
    // in the ledger only after it worked, so a failed one can be tried again another day.
    private func act(on ranked: MailTriage.Ranked) async {
        guard ranked.wasRanked,
              preferences.isTriageTodosEnabled || preferences.isTriageFlagsEnabled || preferences.isTriageDraftsEnabled
        else { return }
        let ledger = ledger
        var todos: [MailTriage.Message] = [], flagged: [MailTriage.Message] = [], drafted: [MailTriage.Message] = []
        var failed = 0
        var mailClosed = false
        if preferences.isTriageTodosEnabled {
            for message in MailActions.todoTargets(ranked, alreadyDone: { ledger.isDone(.todo, messageID: $0) }) {
                if saveTodo(MailActions.todoLine(for: message)) {
                    ledger.record(.todo, messageID: message.messageID)
                    todos.append(message)
                } else {
                    failed += 1
                }
            }
        }
        if preferences.isTriageFlagsEnabled {
            for message in MailActions.flagTargets(ranked, alreadyDone: { ledger.isDone(.flag, messageID: $0) }) {
                do {
                    try await writer.flag(messageID: message.messageID)
                    ledger.record(.flag, messageID: message.messageID)
                    flagged.append(message)
                } catch CalendarMailError.mailNotRunning {
                    mailClosed = true
                    break
                } catch {
                    failed += 1
                }
            }
        }
        if preferences.isTriageDraftsEnabled, !mailClosed {
            for message in MailActions.draftTargets(ranked, alreadyDone: { ledger.isDone(.draft, messageID: $0) }) {
                guard let reply = await timed(MailActions.draftPrompt(for: message), using: write),
                      let draft = MailActions.checkedDraft(reply) else {
                    failed += 1
                    continue
                }
                do {
                    try await writer.saveReplyDraft(messageID: message.messageID,
                                                    body: MailActions.replyBody(draft: draft, message: message))
                    ledger.record(.draft, messageID: message.messageID)
                    drafted.append(message)
                } catch CalendarMailError.mailNotRunning {
                    mailClosed = true
                    break
                } catch {
                    failed += 1
                }
            }
        }
        activity?("Mail triage actions: \(drafted.count) drafts, \(flagged.count) flags, \(todos.count) to-dos, \(failed) failed"
                  + (mailClosed ? ", Mail closed." : "."))
        let parts = [MailActions.summary(drafts: drafted.count, flags: flagged.count, todos: todos.count),
                     mailClosed ? MailActions.mailClosed : nil, MailActions.failedLine(failed)].compactMap { $0 }
        guard !parts.isEmpty else { return }
        if let text = MailActions.actionsText(drafted: drafted, flagged: flagged, todos: todos) {
            lastList = (lastList.map { $0 + "\n\n" } ?? "") + text
        }
        let line = parts.joined(separator: " ")
        lastBubble = line
        show?(line)
    }

    // The local model's answer, or nil after the timeout (the request is cancelled).
    private func timed(_ messages: [ChatMessage], using call: @escaping @MainActor ([ChatMessage]) async -> String?) async -> String? {
        let work = Task { await call(messages) }
        let timer = Task {
            try? await Task.sleep(for: Self.modelTimeout)
            work.cancel()
        }
        let reply = await work.value
        timer.cancel()
        return reply
    }
}
