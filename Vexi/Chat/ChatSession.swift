import Foundation
import Observation

// A line in the chat about memory: something Vexi just remembered (with Undo), or a
// sensitive fact it's asking permission to remember. Questions expire when the chat
// is cleared or Vexi quits.
struct MemoryNotice: Identifiable, Equatable {
    enum State: Equatable {
        case remembered(UUID)
        case forgotten
        case asking
        case declined
    }

    let id = UUID()
    let candidate: MemoryExtractor.Candidate
    var state: State
    // Shown after this many conversation messages, so it sits below the reply it came from.
    let afterMessageCount: Int
}

// A script Vexi was asked to run (Milestone 11c): shown with Run and Cancel, and nothing
// starts until Run. Memory only, cleared with the chat. Its output never enters the
// conversation, the model, memory, history or the cloud.
struct TaskRow: Identifiable, Equatable {
    enum State: Equatable {
        case asking
        case started(UUID)
        case cancelled
        case refused(String)
    }

    let id = UUID()
    let name: String
    let argument: String?
    var state: State
    let afterMessageCount: Int
}

// The live chat: draft text, the in-memory conversation and the reply in progress.
// It reports changes so the companion can show the matching mood. With a memory folder
// set up, it recalls relevant memories before each reply and learns after it. When the
// user has turned cloud chat on (Milestone 4c), replies come from OpenRouter within the
// GBP caps; learning always stays on the local model.
@MainActor
@Observable
final class ChatSession {
    private(set) var conversation = Conversation()
    private(set) var isAwaitingReply = false
    private(set) var errorMessage: String?
    private(set) var hasUnreadReply = false
    // Milestone 21e: the name in the chat header and the text box; Settings calls refreshCompanionName.
    private(set) var companionName = CompanionName.defaultName
    // Bumped each time the chat opens so the view can focus the text field.
    private(set) var focusRequest = 0
    private(set) var notices: [MemoryNotice] = []
    private(set) var taskRows: [TaskRow] = []
    // Fact suggestions from Apple Notes (20d stage 2), read from the store so they survive a
    // restart. Not chat messages: never sent to a model, never learnt.
    private(set) var noteSuggestions: [NoteFactsStore.Suggestion] = []
    private(set) var noteSuggestionsProblem: String?
    // While a web lookup runs: "Looking up… <host>", so the contacted host is visible.
    private(set) var lookupStatus: String?

    var draft = "" {
        didSet {
            onStateChange?()
            if draft != oldValue { draftChanged() }
        }
    }

    // Slash commands (Milestone 11a): the "/search" list, the picked row, and a one-line status
    // after an action. Never part of the conversation.
    private(set) var slashResults: [FoundItem] = []
    private(set) var slashNotice: String?
    private(set) var slashStatus: String?
    private(set) var slashSelection = 0
    // The "/run" list: names of the scripts matching what was typed.
    private(set) var slashTasks: [String] = []
    enum SlashAction { case open, reveal, copy }

    // Milestone 9: true while Vexi is listening to the microphone (press to listen).
    private(set) var isListening = false

    var isOpen = false {
        didSet {
            if isOpen {
                hasUnreadReply = false
                focusRequest += 1
                refreshNoteSuggestions()
            } else if isListening {
                // Listening never carries on with the chat closed.
                stopListening()
            }
            onStateChange?()
        }
    }

    @ObservationIgnored var onStateChange: (() -> Void)?
    // A line for the diagnostics log: never message content, only the model, cost or error kind.
    @ObservationIgnored var onDiagnostic: ((String) -> Void)?
    // Set by the app: starts the mail triage like Settings' Run now; nil result means it started.
    // Set by the app: fetches new mail ("/sync"), starting Mail hidden if it is closed. The
    // closure runs just before a closed Mail is started.
    @ObservationIgnored var fetchMail: ((@escaping @Sendable () -> Void) async throws -> MailFetcher.Outcome)?
    // True from a "/sync" start until it ends; a second "/sync" or "/mail" meanwhile is refused.
    private var isSyncing = false
    // Read-only, for the 14f timer: true while a typed "/sync" runs.
    var isSyncingNow: Bool { isSyncing }
    // Set by the app: true while the 14f timer's fetch runs; a typed "/sync" is refused meanwhile.
    @ObservationIgnored var isAutoFetching: (() -> Bool)?
    @ObservationIgnored var runMailNow: (() -> MailTriageRunner.RunRefusal?)?
    // Press-to-listen speech recognition (Milestone 9); set by the app delegate.
    @ObservationIgnored var listener: (any SpeechListener)?
    @ObservationIgnored private var draftBeforeListening = ""
    @ObservationIgnored private var listenLimit: Task<Void, Never>?
    // Reminders set in chat (Milestone 7c); set by the app delegate.
    @ObservationIgnored var reminders: Reminders?
    // The diary for questions about earlier (Milestone 6); set by the app delegate.
    @ObservationIgnored var history: History?
    // Calendar and mail questions, and event drafts waiting for a yes; set by the app delegate.
    @ObservationIgnored var calendarMail: CalendarMailAssistant?
    // Finding and opening files and apps, and the item waiting for a yes; set by the app delegate.
    @ObservationIgnored var fileHelp: FileHelpAssistant?
    @ObservationIgnored var safariHistory: SafariHistoryAssistant?
    // Apple Notes questions (Milestone 20d); set by the app delegate.
    @ObservationIgnored var appleNotes: NotesAssistant?
    // The waiting fact suggestions from notes; set by the app delegate.
    @ObservationIgnored var noteFactsStore: NoteFactsStore?
    // Running the user's own scripts (Milestone 11c); set by the app delegate.
    @ObservationIgnored var tasks: TaskRunner?
    @ObservationIgnored var keepAwake: KeepAwake?
    @ObservationIgnored var taskItems: () -> [TaskItem] = { [] }
    // Whether the chat has said that calendar and mail were left out of a cloud request.
    @ObservationIgnored private var toldCloudLeftOut = false
    // Set after "For how long?" so the next message is read as the answer.
    @ObservationIgnored private var awaitingKeepAwakeTime = false
    // Reads the front window's text for a chat question (Milestone 5c); set by the app delegate.
    @ObservationIgnored var readScreen: ((_ cloudInUse: Bool) async -> Result<ScreenRead, ScreenText.Refusal>)?
    // Reads a QR code in the front window (Milestone 11e); set by the app delegate.
    // Summarise scope: the selected text or the file in focus, for "summarise this". Set by the app delegate.
    @ObservationIgnored var readFocused: ((_ cloudInUse: Bool) async -> Result<FocusedContent.Read, FocusedContent.Refusal>)?
    @ObservationIgnored var readQRCode: (() async -> Result<ScreenRead, ScreenText.Refusal>)?
    // Reads the front window for "save this page" (Milestone 20c F4); set by the app delegate.
    @ObservationIgnored var readClip: (() async -> Result<ScreenRead, ScreenText.Refusal>)?
    // The memory folder a quick note goes into (Milestone 11e); set by the app delegate.
    @ObservationIgnored var quickNoteFolder: (() -> URL?)?
    // Writes the daily note for a day (Milestone 20c F1); set by AppDelegate, checks the switch itself.
    @ObservationIgnored var writeDailyNote: ((Date) async -> DailyNote.Outcome)?
    @ObservationIgnored private let client: any ModelClient
    @ObservationIgnored private let cloud: CloudAccount?
    @ObservationIgnored private let cloudClient: (any CloudModelClient)?
    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let memory: MemoryStore?
    @ObservationIgnored private let profile: ProfileService?
    @ObservationIgnored private let lookup: (any LookupService)?
    @ObservationIgnored private var replyTask: Task<Void, Never>?
    @ObservationIgnored private var learningTask: Task<Void, Never>?
    @ObservationIgnored private var slashTask: Task<Void, Never>?

    init(client: any ModelClient, preferences: VexiPreferences, memory: MemoryStore? = nil, profile: ProfileService? = nil,
         lookup: (any LookupService)? = nil, cloud: CloudAccount? = nil, cloudClient: (any CloudModelClient)? = nil) {
        self.client = client
        listenSwitch = preferences.isListeningEnabled
        self.cloud = cloud
        self.cloudClient = cloudClient
        self.preferences = preferences
        self.memory = memory
        self.profile = profile
        self.lookup = lookup
        companionName = preferences.companionName
    }

    func refreshCompanionName() {
        let name = preferences.companionName
        if companionName != name { companionName = name }
    }

    // "Cloud: <model>" while the next reply would go to the cloud.
    var cloudLabel: String? {
        guard let cloud, cloud.isInUse else { return nil }
        return "Cloud: \(cloud.displayModel)"
    }

    private var usesCloud: Bool {
        cloudClient != nil && ModelRoute.route(for: .chat, cloudInUse: cloud?.isInUse ?? false) == .cloud
    }

    var mood: CharacterAnimator.Mood {
        CharacterAnimator.mood(
            chatOpen: isOpen,
            isTyping: !draft.isEmpty,
            // A running script shows the thinking mood too, so a reply ending can't clear it.
            isAwaitingReply: isAwaitingReply || (tasks?.isAnyRunning ?? false),
            hasUnreadReply: hasUnreadReply
        )
    }

    func send() {
        // "/notes ..." is a chat question; every other slash draft runs in the box.
        if let mode = SlashCommand.parse(draft), !isNotesSlash(mode) {
            slashSubmit(mode)
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAwaitingReply else { return }
        draft = ""
        errorMessage = nil
        conversation.addUserMessage(text)
        isAwaitingReply = true
        onStateChange?()
        replyTask = Task { [weak self] in await self?.respond(to: text) }
    }

    // MARK: Slash commands

    private func isNotesSlash(_ mode: SlashCommand.Mode) -> Bool {
        if case .notes = mode { return true }
        return false
    }

    // The commands shown for "/" or a start of one, or the results for "/search".
    var slashCount: Int {
        switch SlashCommand.parse(draft) {
        case .menu(let prefix): SlashCommand.matches(prefix).count
        case .search: slashResults.count
        case .run: slashTasks.count
        case .note, .notes, .mail, .sync, .daily, .summarise, .clip, nil: 0
        }
    }

    func slashFolder(_ item: FoundItem) -> String {
        guard let home = fileHelp?.home else { return item.url.deletingLastPathComponent().path }
        return FileHelpLines.tilde(item.url.deletingLastPathComponent().standardizedFileURL.path, home: home)
    }

    func moveSlashSelection(_ step: Int) {
        guard slashCount > 0 else { return }
        slashSelection = min(max(slashSelection + step, 0), slashCount - 1)
    }

    func pickSlashCommand(_ entry: SlashCommand.Entry) {
        // "/mail" runs at once rather than filling the box.
        if entry.name == "mail" { runMail(); return }
        if entry.name == "sync" { runSync(); return }
        if entry.name == "daily" { runDaily(); return }
        if entry.name == "summarise" { runSummarise(); return }
        if entry.name == "clip" { runClip(); return }
        draft = "/\(entry.name) "
    }

    // "/summarise": the same path as typing the words, so every summary rule applies.
    private func runSummarise() {
        draft = "summarise this"
        send()
    }

    // "/clip": the same path as typing the words.
    private func runClip() {
        draft = "save this page"
        send()
    }

    // "/daily": writes today's daily note. A fixed reply, no model; the app does the work and checks the switch.
    private func runDaily() {
        draft = ""
        guard preferences.isDailyNotesEnabled, let write = writeDailyNote else {
            slashStatus = DailyNote.offLine
            return
        }
        Task { [weak self] in
            let outcome = await write(Date())
            guard let self else { return }
            if self.draft.isEmpty { self.slashStatus = DailyNote.reply(for: outcome) }
            self.onDiagnostic?("Daily note from chat: \(outcome).")
        }
    }

    // "/sync": asks an open Mail to fetch new mail. Nothing is added to the chat or sent to a model.
    private func runSync() {
        draft = ""
        guard preferences.isMailEnabled else {
            slashStatus = MailTriage.syncOffLine
            onDiagnostic?("Mail sync from chat: off.")
            return
        }
        guard !isSyncing else { slashStatus = MailTriage.syncBusyLine; return }
        if isAutoFetching?() == true {
            slashStatus = MailTriage.syncBusyLine
            onDiagnostic?("Mail sync from chat: busy with automatic fetch.")
            return
        }
        isSyncing = true
        let fetch = fetchMail
        Task { [weak self] in
            let weakSelf = self
            var line = MailTriage.syncDoneLine
            var result = "asked"
            do {
                guard let fetch else { throw CalendarMailError.mailNotRunning }
                let outcome = try await fetch {
                    Task { @MainActor in
                        if weakSelf?.draft.isEmpty == true { weakSelf?.slashStatus = MailTriage.syncStartingLine }
                    }
                }
                switch outcome {
                case .alreadyOpen: break
                case .startedAndQuit: line = MailTriage.syncClosedAgainLine
                case .startedLeftOpen: line = MailTriage.syncKeptOpenLine
                }
            } catch {
                result = "failed"
                line = (error as? CalendarMailError) == .mailNotRunning ? MailTriage.syncStartFailedLine : CalendarMailLines.line(for: error)
            }
            guard let self else { return }
            self.isSyncing = false
            if self.draft.isEmpty { self.slashStatus = line }
            self.onDiagnostic?("Mail sync from chat: \(result).")
        }
    }

    // Milestone 14c: the same as Settings' Run now. Nothing is added to the chat and nothing
    // goes to a model from here; the check shows its own bubble.
    private func runMail() {
        draft = ""
        guard !isSyncing else { slashStatus = MailTriage.syncBusyLine; return }
        let refusal: MailTriageRunner.RunRefusal? = runMailNow.map { $0() } ?? .off
        switch refusal {
        case .off: slashStatus = MailTriage.runOffLine
        case .busy: slashStatus = MailTriage.runBusyLine
        case nil: break
        }
        onDiagnostic?("Mail check from chat: \(refusal == nil ? "started" : "not started").")
    }

    // Esc: forget the slash text and the list.
    func cancelSlash() { draft = "" }

    // Enter: fills the picked command, or opens the picked result. Never sends "/…" as chat.
    private func slashSubmit(_ mode: SlashCommand.Mode) {
        switch mode {
        case .menu(let prefix):
            let entries = SlashCommand.matches(prefix)
            if entries.indices.contains(slashSelection) { pickSlashCommand(entries[slashSelection]) }
        case .search:
            runSlash(.open)
        case .run(let query):
            // Only posts the row: Run is a separate press, so one stray key never starts a script.
            guard preferences.isTasksEnabled else { return }
            if slashTasks.indices.contains(slashSelection) {
                postTaskRow(name: slashTasks[slashSelection], argument: nil)
            } else if case .run(let name, let argument)? = TaskQuery.parse("run " + query, names: taskItems().map(\.name)) {
                postTaskRow(name: name, argument: argument)
            }
        case .mail:
            runMail()
        case .sync:
            runSync()
        case .daily:
            runDaily()
        case .summarise:
            runSummarise()
        case .clip:
            runClip()
        case .notes:
            break
        case .note(let text):
            // Saved at once, like a menu pick; nothing is posted to the chat or sent to a model.
            let outcome = QuickNote.save(text, vaultRoot: quickNoteFolder?())
            if outcome != .empty { draft = "" }
            slashStatus = QuickNote.reply(for: outcome)
            onDiagnostic?("Quick note: \(outcome == .failed ? "failed" : "handled").")
        }
    }

    // Milestone 11c: the "Run…" button on a "/run" row.
    func pickSlashTask(_ name: String) {
        guard preferences.isTasksEnabled, case .run = SlashCommand.parse(draft) else { return }
        postTaskRow(name: name, argument: nil)
    }

    private func postTaskRow(name: String, argument: String?) {
        draft = ""
        taskRows.append(TaskRow(name: name, argument: argument, state: .asking, afterMessageCount: conversation.messages.count))
        onStateChange?()
    }

    // Whether a chat row shows this run (menu-started runs have none).
    func hasTaskRow(for runID: UUID) -> Bool {
        taskRows.contains { $0.state == .started(runID) }
    }

    // Run on a task row: the press is the choice.
    func runTask(_ row: TaskRow) {
        guard let index = taskRows.firstIndex(where: { $0.id == row.id }), taskRows[index].state == .asking,
              let tasks else { return }
        guard preferences.isTasksEnabled, let item = TaskLibrary.match(row.name, in: taskItems()) else {
            taskRows[index].state = .refused(TaskLines.gone)
            return
        }
        let result = tasks.start(item, argument: row.argument)
        // The approval question can stay open while the chat is cleared.
        guard let index = taskRows.firstIndex(where: { $0.id == row.id }) else { return }
        switch result {
        case .failure(.notApproved): taskRows[index].state = .cancelled
        case .success(let id): taskRows[index].state = .started(id)
        case .failure(.tooMany): taskRows[index].state = .refused(TaskLines.tooMany)
        case .failure(.alreadyRunning): taskRows[index].state = .refused(TaskLines.alreadyRunning(row.name))
        }
        onStateChange?()
    }

    func cancelTask(_ row: TaskRow) {
        guard let index = taskRows.firstIndex(where: { $0.id == row.id }), taskRows[index].state == .asking else { return }
        taskRows[index].state = .cancelled
    }

    // The key press or click is the choice. The draft and list clear at once, so a second
    // Return does nothing; the status line comes when macOS has answered.
    func runSlash(_ action: SlashAction, on item: FoundItem? = nil) {
        guard let fileHelp, case .search = SlashCommand.parse(draft) else { return }
        let target = item ?? (slashResults.indices.contains(slashSelection) ? slashResults[slashSelection] : nil)
        guard let target else { return }
        draft = ""
        Task { [weak self] in
            let line: String
            switch action {
            case .open: line = await fileHelp.openNow(target)
            case .reveal: line = await fileHelp.revealNow(target)
            case .copy: line = await fileHelp.copyNow(target)
            }
            if self?.draft.isEmpty == true { self?.slashStatus = line }
        }
    }

    // Every change: drop the old status and search, then start a new search after a short
    // pause. Only the newest search may fill the list.
    private func draftChanged() {
        slashTask?.cancel()
        slashTask = nil
        slashResults = []
        slashTasks = []
        slashNotice = nil
        slashStatus = nil
        slashSelection = 0
        if case .run(let query) = SlashCommand.parse(draft) {
            guard preferences.isTasksEnabled else {
                slashNotice = TaskLines.off
                return
            }
            let names = taskItems().map(\.name)
            let wanted = TaskLibrary.key(query)
            slashTasks = wanted.isEmpty ? names : names.filter { TaskLibrary.key($0).contains(wanted) }
            // A typed argument ("/run backup ~/Desktop") still posts on Return, so no "nothing" line then.
            if slashTasks.isEmpty, case .run? = TaskQuery.parse("run " + query, names: names) { return }
            if slashTasks.isEmpty { slashNotice = names.isEmpty ? TaskLines.none : "No task called \u{201C}\(query)\u{201D}." }
            return
        }
        guard case .search(let query) = SlashCommand.parse(draft) else { return }
        guard preferences.isFileHelpEnabled else {
            slashNotice = FileHelpLines.off
            return
        }
        guard query.count >= 2, let fileHelp else { return }
        slashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let items = await fileHelp.liveSearch(query)
            guard !Task.isCancelled else { return }
            self?.slashResults = items
            if items.isEmpty { self?.slashNotice = "Nothing called \u{201C}\(query)\u{201D}." }
        }
    }

    func stop() {
        replyTask?.cancel()
    }

    func clear() {
        stop()
        if isListening { stopListening() }
        learningTask?.cancel()
        learningTask = nil
        calendarMail?.clear()
        fileHelp?.clear()
        safariHistory?.clear()
        awaitingKeepAwakeTime = false
        toldCloudLeftOut = false
        conversation.clear()
        notices.removeAll()
        taskRows.removeAll()
        errorMessage = nil
        lookupStatus = nil
        hasUnreadReply = false
        onStateChange?()
    }

    // Whether the Listen button is shown: the switch is on and a listener exists.
    var listenAvailable: Bool {
        listener != nil && listenSwitch
    }

    // "Let Vexi listen when I press Listen" (Milestone 9); off by default, saved in preferences.
    var listenSwitch = false {
        didSet {
            guard listenSwitch != oldValue else { return }
            preferences.isListeningEnabled = listenSwitch
            onDiagnostic?(listenSwitch ? "Listening: switched on." : "Listening: switched off.")
            if !listenSwitch, isListening { stopListening() }
        }
    }

    // Starts listening, only after the user pressed Listen and with the switch on. The
    // transcript fills the text field as it comes; it's never sent on its own.
    func startListening() {
        guard !isListening, !isAwaitingReply, listenSwitch, let listener else { return }
        isListening = true
        errorMessage = nil
        draftBeforeListening = draft
        onDiagnostic?("Listening: started.")
        onStateChange?()
        let before = draftBeforeListening
        Task { [weak self] in
            await listener.start(
                onText: { committed, partial in
                    guard let self, self.isListening else { return }
                    self.draft = ListenRules.draft(before: before, committed: committed, partial: partial)
                },
                onStop: { error in self?.listeningEnded(error) }
            )
        }
        listenLimit = Task { [weak self] in
            try? await Task.sleep(for: ListenRules.maxDuration)
            guard !Task.isCancelled, let self, self.isListening else { return }
            self.onDiagnostic?("Listening: stopped at the 2-minute limit.")
            self.stopListening()
        }
    }

    func stopListening() {
        guard isListening else { return }
        listener?.stop()
        // A listener that had already stopped won't call back again.
        if isListening { listeningEnded(nil) }
    }

    func toggleListening() {
        isListening ? stopListening() : startListening()
    }

    // The one place listening ends. The transcript is never logged.
    private func listeningEnded(_ error: ListenError?) {
        guard isListening else { return }
        isListening = false
        listenLimit?.cancel()
        listenLimit = nil
        if let error { errorMessage = error.message }
        onDiagnostic?(error == nil ? "Listening: stopped." : "Listening: stopped, \(error!.message)")
        focusRequest += 1
        onStateChange?()
    }

    // A thought-bubble comment the user clicked, shown as Vexi's latest message.
    func addVexiMessage(_ text: String, excludedFromCloud: Bool = false) {
        guard !isAwaitingReply else { return }
        conversation.addAssistantMessage(text, excludedFromCloud: excludedFromCloud)
        onStateChange?()
    }

    // Undo for a memory that was just saved: its note moves to the Bin.
    func undo(_ notice: MemoryNotice) {
        guard case .remembered(let id) = notice.state, let index = notices.firstIndex(of: notice) else { return }
        memory?.delete(id)
        if let old = notice.candidate.updating { memory?.restore(old) }
        notices[index].state = .forgotten
    }

    // Reloads the waiting suggestions from the store; the chat shows them while it is open.
    func refreshNoteSuggestions() {
        // Off: the store stays deleted, so it isn't opened.
        noteSuggestions = preferences.isAppleNotesEnabled ? noteFactsStore?.suggestions() ?? [] : []
        if noteSuggestions.isEmpty { noteSuggestionsProblem = nil }
    }

    // Old memory text a suggestion would replace, if that memory still exists.
    func replacedText(for suggestion: NoteFactsStore.Suggestion) -> String? {
        suggestion.updating.flatMap { id in memory?.notes.first { $0.id == id }?.text }
    }

    // Yes: saved with its source note, then removed from the store. A failed save keeps it.
    func acceptNoteSuggestion(_ suggestion: NoteFactsStore.Suggestion) {
        guard let store = noteFactsStore, noteSuggestions.contains(suggestion) else { return }
        let candidate = NoteFacts.candidate(from: suggestion)
        guard let note = memory?.save(candidate, source: NoteFacts.source(title: suggestion.noteTitle)) else {
            noteSuggestionsProblem = NoteFacts.saveFailed
            return
        }
        try? store.accept(id: suggestion.id)
        noteSuggestionsProblem = nil
        notices.append(MemoryNotice(candidate: candidate, state: .remembered(note.id), afterMessageCount: conversation.messages.count))
        refreshNoteSuggestions()
    }

    // No: never suggested again.
    func declineNoteSuggestion(_ suggestion: NoteFactsStore.Suggestion) {
        try? noteFactsStore?.decline(id: suggestion.id)
        refreshNoteSuggestions()
    }

    // The answer to "Remember this?" for a sensitive fact.
    func answer(_ notice: MemoryNotice, remember: Bool) {
        guard notice.state == .asking, let index = notices.firstIndex(of: notice) else { return }
        if remember, let note = memory?.save(notice.candidate) {
            notices[index].state = .remembered(note.id)
        } else {
            notices[index].state = .declined
        }
    }

    // A reply to a waiting event draft first, then a reminder (7c, never the model or the
    // cloud), a screen question (5c), a history question (6), a calendar or mail question
    // or event request (never the model or the cloud), a web lookup (when enabled and the
    // message is a lookup), then the model. Calendar and mail come before the lookup so a
    // question like "what's on today?" never goes to Wikipedia. File help (an open waiting
    // for a yes, then a find or open request) follows the same rules.
    private func respond(to userMessage: String) async {
        if let calendarMail {
            let outcome = await calendarMail.handleDraftReply(userMessage)
            if show(outcome) { return }
        }
        if let fileHelp {
            let outcome = await fileHelp.handleOpenReply(userMessage)
            if show(outcome) { return }
        }
        if let safariHistory {
            let outcome = await safariHistory.handleOpenReply(userMessage)
            if show(outcome) { return }
        }
        if awaitingKeepAwakeTime {
            awaitingKeepAwakeTime = false
            if let keepAwake, case .start(let until, let capped)? = KeepAwakeQuery.parseAnswer(userMessage, now: Date()) {
                keepAwake.start(until: until)
                conversation.addAssistantMessage(KeepAwakeLines.started(until: until, capped: capped))
                finishWithoutReply()
                return
            }
        }
        if let reminders, handleReminder(userMessage, reminders: reminders) {
            finishWithoutReply()
            return
        }
        // "Remember that …" with no memory folder: say nothing was saved, never the model or the cloud.
        if memory?.isActive != true, RememberRequest.isRequest(userMessage) {
            conversation.excludeLastMessageFromCloud(role: .user)
            conversation.addAssistantMessage(RememberRequest.memoryOffLine, excludedFromCloud: true)
            finishWithoutReply()
            return
        }
        // A folder but "Learn from chats" off: also nothing is saved, so say so.
        if memory?.isActive == true, memory?.isLearningEnabled == false, RememberRequest.isRequest(userMessage) {
            conversation.excludeLastMessageFromCloud(role: .user)
            conversation.addAssistantMessage(RememberRequest.learningOffLine, excludedFromCloud: true)
            finishWithoutReply()
            return
        }
        // Quick note and QR code (11e): fixed lines, never the model, the cloud or memory.
        if let text = QuickNote.parse(userMessage) {
            conversation.excludeLastMessageFromCloud(role: .user)
            let outcome = QuickNote.save(text, vaultRoot: quickNoteFolder?())
            conversation.addAssistantMessage(QuickNote.reply(for: outcome), excludedFromCloud: true)
            onDiagnostic?("Quick note: \(outcome == .failed ? "failed" : "handled").")
            finishWithoutReply()
            return
        }
        // Save this page (20c F4): never the model, the cloud or memory.
        if ScreenClip.isRequest(userMessage) {
            conversation.excludeLastMessageFromCloud(role: .user)
            if let reply = await saveClip() { conversation.addAssistantMessage(reply, excludedFromCloud: true) }
            finishWithoutReply()
            return
        }
        if let readQRCode, QRCode.isQuestion(userMessage) {
            conversation.excludeLastMessageFromCloud(role: .user)
            lookupStatus = "Reading the screen…"
            onStateChange?()
            let result = await readQRCode()
            lookupStatus = nil
            guard !Task.isCancelled else {
                finishWithoutReply()
                return
            }
            switch result {
            case .failure(let refusal):
                conversation.addAssistantMessage(refusal.message, excludedFromCloud: true)
            case .success(let read):
                conversation.addAssistantMessage(QRCode.reply(codes: read.codes, appName: read.appName),
                                                 excludedFromCloud: true)
            }
            finishWithoutReply()
            return
        }
        if let readScreen, ScreenText.isQuestion(userMessage) {
            await answerScreenQuestion(userMessage, readScreen: readScreen)
            return
        }
        // "Summarise this", "summarise the latest mail": local model only, never learnt, never the cloud.
        if let target = SummariseQuery.parse(userMessage), await answerSummaryRequest(userMessage, target: target) {
            return
        }
        // Apple Notes (20d): local model only, never the cloud, never learnt. Off, a natural question
        // passes on; "/notes" says the switch is off. It comes before Safari so "my notes" wins.
        if let appleNotes {
            if preferences.isAppleNotesEnabled, !usesCloud, NotesQuery.isQuestion(userMessage) {
                lookupStatus = "Searching your notes…"
                onStateChange?()
            }
            let outcome = await appleNotes.handle(userMessage, cloudInUse: usesCloud)
            lookupStatus = nil
            if outcome.handled {
                fileHelp?.clear()
                safariHistory?.clear()
            }
            if show(outcome) { return }
        }
        // Safari history (12a) comes first while its switch is on; off, it passes the message on.
        if let safariHistory {
            if preferences.isSafariHistoryEnabled, SafariHistoryQuery.isQuestion(userMessage) {
                lookupStatus = "Searching Safari history…"
                onStateChange?()
            }
            let outcome = await safariHistory.handle(userMessage, cloudInUse: usesCloud)
            lookupStatus = nil
            if outcome.handled { fileHelp?.clear() }
            if show(outcome) { return }
        }
        // "What files did I open on Monday?" (file help on) comes before the diary question.
        if let fileHelp {
            let outcome = await fileHelp.handleOpened(userMessage, cloudInUse: usesCloud)
            if outcome.handled { safariHistory?.clear() }
            if show(outcome) { return }
        }
        if let history, HistoryQuery.isQuestion(userMessage) {
            await answerHistoryQuestion(userMessage, history: history)
            return
        }
        if let calendarMail {
            let outcome = await calendarMail.handle(userMessage, cloudInUse: usesCloud)
            if show(outcome) { return }
        }
        // File help, also never the model or the cloud, before the lookup.
        if let fileHelp {
            let outcome = await fileHelp.handle(userMessage, cloudInUse: usesCloud)
            if show(outcome) { return }
        }
        // Running a script: never the model or the cloud. It only asks; Run starts it.
        if preferences.isTasksEnabled, tasks != nil,
           let request = TaskQuery.parse(userMessage, names: taskItems().map(\.name)) {
            conversation.excludeLastMessageFromCloud(role: .user)
            switch request {
            case .run(let name, let argument):
                taskRows.append(TaskRow(name: name, argument: argument, state: .asking,
                                        afterMessageCount: conversation.messages.count))
                onDiagnostic?("Task: asked to run one.")
            case .unknown(let typed):
                conversation.addAssistantMessage(TaskLines.unknown(typed, names: taskItems().map(\.name)),
                                                 excludedFromCloud: true)
                onDiagnostic?("Task: no such task.")
            }
            finishWithoutReply()
            return
        }
        // Keep awake (11d): a direct request, never the model. The lines hold nothing personal.
        if let keepAwake, let request = KeepAwakeQuery.parse(userMessage, now: Date()) {
            awaitingKeepAwakeTime = request == .unclear
            switch request {
            case .start(let until, let capped):
                keepAwake.start(until: until)
                conversation.addAssistantMessage(KeepAwakeLines.started(until: until, capped: capped))
            case .stop:
                keepAwake.stop()
                conversation.addAssistantMessage(KeepAwakeLines.stopped)
            case .status:
                conversation.addAssistantMessage(KeepAwakeLines.status(until: keepAwake.until))
            case .unclear:
                conversation.addAssistantMessage(KeepAwakeLines.unclear)
            }
            finishWithoutReply()
            return
        }
        let grounding: LookupGrounding?
        if preferences.isWebLookupEnabled, let lookup, let request = lookupRequest(for: userMessage) {
            lookupStatus = "Looking up… \(request.host)"
            onStateChange?()
            do {
                grounding = try await lookup.fetch(request)
                lookupStatus = nil
            } catch is CancellationError {
                lookupStatus = nil
                finishWithoutReply()
                return
            } catch {
                // Truthful fallback: name the source and never invent an answer.
                lookupStatus = nil
                conversation.addAssistantMessage(LookupIntent.failureMessage(for: request, error: error))
                finishWithoutReply()
                return
            }
        } else {
            grounding = nil
        }
        if usesCloud, let cloud, let cloudClient {
            await streamCloudReply(userMessage: userMessage, grounding: grounding, cloud: cloud, client: cloudClient)
        } else {
            await streamReply(userMessage: userMessage, grounding: grounding)
        }
    }

    // Nothing is read unless the switch is on and there's a folder to write to. Returns the fixed reply, or nil if cancelled.
    private func saveClip() async -> String? {
        guard preferences.isClipsEnabled, let readClip else { return ScreenClip.offLine }
        guard quickNoteFolder?() != nil else { return ScreenClip.reply(for: .noVault) }
        lookupStatus = "Reading the screen…"
        onStateChange?()
        let result = await readClip()
        lookupStatus = nil
        guard !Task.isCancelled else { return nil }
        // The switch may have been turned off while the read was in flight.
        guard preferences.isClipsEnabled else { return ScreenClip.offLine }
        switch result {
        case .failure(let refusal):
            return refusal.message
        case .success(let read):
            let outcome = ScreenClip.save(text: read.text, appName: read.appName, windowTitle: read.windowTitle,
                                          droppedLines: read.droppedLines, truncated: read.truncated,
                                          vaultRoot: quickNoteFolder?())
            onDiagnostic?("Save page: \(outcome == .failed ? "failed" : "handled").")
            return ScreenClip.reply(for: outcome)
        }
    }

    // Reads the front window once and answers from that text with the local model. Screen
    // text never goes to the cloud: with cloud chat on, Vexi refuses and says why.
    private func answerScreenQuestion(_ userMessage: String, readScreen: (Bool) async -> Result<ScreenRead, ScreenText.Refusal>) async {
        lookupStatus = "Reading the screen…"
        onStateChange?()
        let result = await readScreen(usesCloud)
        lookupStatus = nil
        guard !Task.isCancelled else {
            finishWithoutReply()
            return
        }
        switch result {
        case .failure(let refusal):
            conversation.addAssistantMessage(refusal.message)
            finishWithoutReply()
        case .success(let read):
            await streamReply(userMessage: userMessage, grounding: nil, screen: read)
        }
    }

    // Reads the selection, the file in focus or one unread mail, then summarises it with the local model. Returns false
    // when nothing here can read it (so the model answers the message as ordinary chat).
    private func answerSummaryRequest(_ userMessage: String, target: SummariseQuery.Target) async -> Bool {
        let result: CalendarMailAssistant.SummaryResult
        switch target {
        case .focused:
            guard let readFocused else { return false }
            lookupStatus = "Reading what you have open…"
            onStateChange?()
            switch await readFocused(usesCloud) {
            case .success(let read): result = .read(read)
            case .failure(.nothingFocused) where readScreen != nil:
                // Nothing selected and no file open (a mail app such as Canary, say): read the window as
                // "summarise my screen" does. It keeps the screen-text rules and switch, and the summary format.
                if let readScreen { await answerScreenQuestion(userMessage, readScreen: readScreen) }
                return true
            case .failure(let refusal):
                result = .refused(CalendarMailAssistant.Outcome(lines: [refusal.message], handled: true, privateMessage: true))
            }
        case .mail(let sender):
            guard let calendarMail else { return false }
            lookupStatus = "Reading your mail…"
            onStateChange?()
            result = await calendarMail.mailToSummarise(from: sender, cloudInUse: usesCloud)
        }
        lookupStatus = nil
        guard !Task.isCancelled else {
            finishWithoutReply()
            return true
        }
        switch result {
        case .refused(let outcome):
            _ = show(outcome)
        case .read(let read):
            // The text and the reply stay out of the cloud and out of memory, as for calendar and mail.
            conversation.excludeLastMessageFromCloud(role: .user)
            await streamReply(userMessage: userMessage, grounding: nil, extraSection: FocusedContent.promptSection(read),
                              useMemory: false)
        }
        return true
    }

    // Answers from the diary with the local model. The history never goes to the cloud:
    // with cloud chat on, Vexi refuses and says why. With history off, it says so.
    private func answerHistoryQuestion(_ userMessage: String, history: History) async {
        if usesCloud {
            conversation.addAssistantMessage(HistoryQuery.cloudRefusal)
            onDiagnostic?("History question: refused, cloud chat is on.")
            finishWithoutReply()
            return
        }
        guard history.isEnabled else {
            conversation.addAssistantMessage(HistoryQuery.offMessage)
            onDiagnostic?("History question: history is off.")
            finishWithoutReply()
            return
        }
        let now = Date()
        // A date Vexi can't read is asked about, never guessed (Milestone 6b).
        let resolved: HistoryQuery.Resolved
        switch HistoryQuery.resolve(userMessage, now: now) {
        case .unclear(let question):
            conversation.addAssistantMessage(question)
            onDiagnostic?("History question: the date was unclear, so I asked.")
            finishWithoutReply()
            return
        case .ready(let found):
            resolved = found
        }
        let answer = history.answer(resolved, now: now)
        // Counts only, never apps or titles.
        onDiagnostic?("History question: \(answer.found) stretch\(answer.found == 1 ? "" : "es") found"
            + (answer.fromArchive > 0 ? " (\(answer.fromArchive) from the archive)." : "."))
        // The diary is private, so neither the question nor the reply goes to the cloud.
        conversation.excludeLastMessageFromCloud(role: .user)
        await streamReply(userMessage: userMessage, grounding: nil, extraSection: answer.section)
        // Say which day was assumed, after the reply (so learning never sees it). A word search
        // with no day looked at all time, so "today" would be untrue there.
        let searchedAllTime = resolved.isDefault && (!resolved.searchTerms.isEmpty || resolved.isEmailTopic)
        if let note = resolved.dateNote, !searchedAllTime, errorMessage == nil, !Task.isCancelled {
            conversation.addAssistantMessage(HistoryQuery.followUpLine(note), excludedFromCloud: true)
        }
    }

    // Sets or lists reminders with fixed lines; true when the message was about reminders.
    // The confirmation states the exact time stored, so a misread is easy to spot.
    private func handleReminder(_ userMessage: String, reminders: Reminders) -> Bool {
        let now = Date()
        let personality = preferences.isPersonalityEnabled
        let request = ReminderParser.parse(userMessage, now: now)
        if case .notReminder = request { return false }
        // Reminders never go to a cloud model: neither the request nor any answer.
        conversation.excludeLastMessageFromCloud(role: .user)
        func reply(_ line: String) { conversation.addAssistantMessage(line, excludedFromCloud: true) }
        switch request {
        case .notReminder:
            return false
        case .list:
            reply(ReminderLines.list(reminders.upcoming, now: now, personality: personality))
            onDiagnostic?("Reminders: listed \(reminders.upcoming.count).")
        case .unclear(let question):
            reply(question)
            onDiagnostic?("Reminder: the time was unclear, so I asked.")
        case .refused(let reason):
            reply(reason)
            onDiagnostic?("Reminder: refused.")
        case .set(let due, let text):
            guard let reminder = reminders.add(due: due, text: text, now: now) else {
                reply(ReminderLines.full)
                return true
            }
            reply(ReminderLines.confirmation(
                text: reminder.text, when: ReminderParser.describe(reminder.due, now: now), personality: personality))
        }
        return true
    }

    // Shows calendar and mail lines, all kept out of cloud context; true when that was the
    // whole answer. A dropped draft adds its line and lets the chat carry on.
    private func show(_ outcome: CalendarMailAssistant.Outcome) -> Bool {
        if outcome.privateMessage { conversation.excludeLastMessageFromCloud(role: .user) }
        for line in outcome.lines { conversation.addAssistantMessage(line, excludedFromCloud: true, links: outcome.links) }
        if outcome.handled {
            finishWithoutReply()
        } else if !outcome.lines.isEmpty {
            onStateChange?()
        }
        return outcome.handled
    }

    // Ends the awaiting state after a lookup that produced no model reply.
    private func finishWithoutReply() {
        isAwaitingReply = false
        replyTask = nil
        if !isOpen { hasUnreadReply = true }
        onStateChange?()
    }

    static let privateReplyPlaceholder =
        "(Nissling's reply is left out of memory because the chat holds private calendar, mail or file details.)"

    private func streamReply(userMessage: String, grounding: LookupGrounding?, screen: ScreenRead? = nil,
                             extraSection: String? = nil, useMemory: Bool = true) async {
        var model: String?
        var finished = false
        var usedCalendarMail = false
        var recalledMemories = false
        do {
            let installed = try await client.installedModels()
            let chosen = try Self.chatModel(preferred: preferences.selectedModel, installed: installed)
            model = chosen
            // With a picture (5d), the local vision model writes the reply itself.
            var visionModel: String?
            if screen?.picture != nil {
                visionModel = ScreenText.visionModel(preferred: preferences.visionModel, installed: installed)
                if visionModel == nil { onDiagnostic?("Vision model: none installed, so the reply used text only.") }
            }
            // A screen or summary answer gets no memories or profile: the model reports them as things it can see.
            let built = useMemory && screen == nil
                ? localSystemPrompt(for: userMessage, grounding: grounding)
                : (prompt: cloudSystemPrompt(grounding: grounding), recalledAny: false)
            var prompt = built.prompt
            recalledMemories = built.recalledAny
            if let extraSection { prompt += "\n\n" + extraSection }
            if let screen {
                prompt += "\n\n" + ScreenText.promptSection(screen.text, appName: screen.appName,
                                                            windowTitle: screen.windowTitle, withPicture: visionModel != nil,
                                                            summarise: ScreenText.wantsSummary(userMessage))
            }
            var messages = conversation.contextMessages(systemPrompt: prompt)
            // A reply that could quote calendar or mail is kept out of the cloud and memory.
            usedCalendarMail = messages.contains(where: \.excludedFromCloud)
            if let visionModel, let picture = screen?.picture {
                messages = ScreenText.attachPicture(picture, to: messages)
                lookupStatus = "Looking at the screen…"
                onStateChange?()
                onDiagnostic?("Vision model: asking \(visionModel) about the picture.")
            }
            conversation.startReply()
            for try await piece in client.streamReply(model: visionModel ?? chosen, messages: messages) {
                if lookupStatus != nil { lookupStatus = nil }
                conversation.appendToReply(piece)
            }
            finished = !Task.isCancelled
        } catch {
            let failure = OllamaClient.map(error) as? ModelClientError
            if failure != .cancelled {
                errorMessage = failure?.userMessage ?? error.localizedDescription
            }
        }
        lookupStatus = nil
        let reply = conversation.messages.last.flatMap { $0.role == .assistant ? $0.content : nil } ?? ""
        conversation.endReply()
        // A reply written with recalled memories may repeat them, so it never goes to the cloud (D4).
        // Screen text never goes to the cloud, so nor does a reply that may quote it.
        if usedCalendarMail || recalledMemories || screen != nil, !reply.isEmpty { conversation.excludeLastMessageFromCloud(role: .assistant) }
        isAwaitingReply = false
        replyTask = nil
        if !isOpen { hasUnreadReply = true }
        onStateChange?()
        // Learn only from a reply that finished normally, not one stopped or failed. Learning
        // always uses the chat model, even after a vision reply, and never sees the picture.
        // When the chat holds calendar, mail or file lines, the reply is never learnt (it could
        // quote them), but the user's own words still are.
        if finished, let model, !reply.isEmpty {
            scheduleLearning(model: model, userMessage: userMessage,
                             reply: usedCalendarMail ? Self.privateReplyPlaceholder : reply)
        }
    }

    // A cloud reply: check the caps against the worst case, stream it, then count the
    // reported cost (or the worst case when none arrives). Failures are reported plainly;
    // Vexi never falls back to another model on its own.
    private func streamCloudReply(userMessage: String, grounding: LookupGrounding?,
                                  cloud: CloudAccount, client: any CloudModelClient) async {
        var finished = false
        var accepted = false
        var reportedUSD: Double?
        var worstUSD = 0.0
        let label = cloud.displayModel
        defer {
            let reply = conversation.messages.last.flatMap { $0.role == .assistant ? $0.content : nil } ?? ""
            conversation.endReply()
            // Anything OpenRouter accepted may have cost money, even if it was stopped.
            if accepted {
                let usd = CloudSpend.costToRecordUSD(reportedUSD: reportedUSD, worstCaseUSD: worstUSD)
                cloud.record(usd: usd)
                onDiagnostic?("Cloud reply: \(label), \(CloudSpend.pounds(cloud.lastReplyGBP ?? 0))"
                              + (reportedUSD == nil ? " (worst case counted)." : "."))
            }
            isAwaitingReply = false
            replyTask = nil
            if !isOpen { hasUnreadReply = true }
            onStateChange?()
            if finished, !reply.isEmpty {
                scheduleLearning(model: nil, userMessage: userMessage, reply: reply)
            }
        }
        guard let model = cloud.chosenModel, let caps = cloud.caps, let key = cloud.apiKey() else {
            errorMessage = cloud.blocker?.message ?? CloudError.noKey.userMessage
            return
        }
        // Calendar and mail never go to the cloud (decision 1).
        let messages = conversation.contextMessages(
            systemPrompt: cloudSystemPrompt(grounding: grounding),
            forCloud: true)
        let replyTokens = CloudSpend.replyTokens(for: model)
        worstUSD = CloudSpend.worstCaseUSD(messages: messages, pricing: model.pricing, replyTokens: replyTokens)
        let decision = CloudSpend.check(worstCaseGBP: CloudSpend.gbp(fromUSD: worstUSD, rate: caps.gbpPerUSD),
                                        spentThisMonthGBP: cloud.spentThisMonthGBP, caps: caps)
        if let refusal = CloudSpend.refusal(decision) {
            errorMessage = refusal
            onDiagnostic?("Cloud reply refused by a spending cap.")
            return
        }
        // Said once per chat when something was left out.
        if conversation.hasCloudExcludedMessages, !toldCloudLeftOut {
            toldCloudLeftOut = true
            conversation.addAssistantMessage(CalendarMailLines.cloudStripped, excludedFromCloud: true)
            onDiagnostic?("Cloud reply: calendar and mail messages left out.")
        }
        do {
            conversation.startReply()
            for try await event in client.streamReply(apiKey: key, model: model.id, messages: messages,
                                                      maxTokens: replyTokens, denyTraining: cloud.deniesTraining) {
                switch event {
                case .accepted: accepted = true
                case .text(let piece): conversation.appendToReply(piece)
                case .usage(let cost, _, _): reportedUSD = cost
                }
            }
            finished = !Task.isCancelled
        } catch {
            let failure = OpenRouterClient.map(error) as? CloudError
            if failure != .cancelled {
                errorMessage = failure?.userMessage ?? error.localizedDescription
                onDiagnostic?("Cloud reply failed: \(Self.kind(of: failure)).")
            }
        }
    }

    // The error's kind for the diagnostics log, without OpenRouter's message text.
    private static func kind(of error: CloudError?) -> String {
        guard let error else { return "other" }
        switch error {
        case .forbidden: return "forbidden"
        case .modelUnavailable: return "model unavailable"
        case .server: return "server error"
        case .badResponse(let status): return "HTTP \(status)"
        default: return String(describing: error)
        }
    }

    // The personality, the memories relevant to this message, and any facts just looked up.
    // recalledAny says whether recall or the profile added anything personal, so the reply can be kept from the cloud.
    private func localSystemPrompt(for userMessage: String, grounding: LookupGrounding?) -> (prompt: String, recalledAny: Bool) {
        let recalled = (memory?.isActive == true ? memory?.relevant(to: userMessage) : nil) ?? []
        let state: Personality.Memory = memory?.isActive == true ? .available(recalled: recalled.map(\.text)) : .unavailable
        let profileText = profile?.promptText() ?? ""
        return (prompt(memory: state, grounding: grounding, profile: profileText), !recalled.isEmpty || !profileText.isEmpty)
    }

    // Memories never go to the cloud (D4): this path has no access to memory recall.
    private func cloudSystemPrompt(grounding: LookupGrounding?) -> String {
        prompt(memory: memory?.isActive == true ? .available(recalled: []) : .unavailable, grounding: grounding)
    }

    private func prompt(memory state: Personality.Memory, grounding: LookupGrounding?, profile: String = "") -> String {
        var prompt = Personality.systemPrompt(personalityEnabled: preferences.isPersonalityEnabled, memory: state, profile: profile,
                                            name: preferences.companionName, look: preferences.characterLook,
                                            clean: preferences.isCleanLanguage)
        if let grounding {
            prompt += "\n\n" + Self.groundingSection(grounding)
        }
        return prompt
    }

    // Tells the model to answer from the looked-up facts only, keeping Vexi truthful.
    // The lookup for a message. A weather question that names no place uses the
    // weather bubble's saved place (10a), if there is one.
    private func lookupRequest(for message: String) -> LookupRequest? {
        if let request = LookupIntent.parse(message) { return request }
        guard LookupIntent.asksAboutWeather(message), let place = preferences.weatherPlace else { return nil }
        return LookupRequest(kind: .weather, query: place.name, place: place)
    }

    static func groundingSection(_ grounding: LookupGrounding) -> String {
        """
        The user asked something you just looked up on the web. Answer using ONLY these \
        facts from \(grounding.source) (\(grounding.host)), in your own voice. Do not add \
        facts that aren't here, and if they don't answer the question, say so.

        \(grounding.text)
        """
    }

    // Runs after the reply, one extraction at a time, without blocking the chat. Learning
    // always uses a local model: the one chosen for learning in Settings if installed,
    // otherwise the chat model (after a cloud reply, the local choice if Ollama is running).
    private func scheduleLearning(model: String?, userMessage: String, reply: String) {
        guard let memory, memory.isActive, memory.isLearningEnabled else { return }
        let previous = learningTask
        let position = conversation.messages.count
        learningTask = Task { [weak self] in
            await previous?.value
            await self?.learn(model: model, userMessage: userMessage, reply: reply, position: position)
        }
    }

    private func learn(model: String?, userMessage: String, reply: String, position: Int) async {
        guard let memory, memory.isActive, memory.isLearningEnabled else { return }
        let installed = (try? await client.installedModels()) ?? []
        let fallback = model ?? (try? Self.chatModel(preferred: preferences.selectedModel, installed: installed))
        guard let model = MemoryExtractor.learningModel(preferred: preferences.learningModel, installed: installed, fallback: fallback) else { return }
        let request = MemoryExtractor.messages(
            userMessage: userMessage,
            reply: reply
        )
        guard let json = try? await client.completeJSON(model: model, messages: request, temperature: 0),
              !Task.isCancelled, memory.isActive, memory.isLearningEnabled else { return }
        for var candidate in MemoryExtractor.parse(json, userMessage: userMessage, existing: memory.notes) {
            // The rival check: skip what's already known, or note which memory this replaces.
            let rivals = memory.rivals(for: candidate)
            if !rivals.isEmpty {
                let review = MemoryExtractor.reviewMessages(candidate: candidate, rivals: rivals)
                guard let verdict = try? await client.completeJSON(model: model, messages: review, temperature: 0),
                      !Task.isCancelled, memory.isActive, memory.isLearningEnabled else { continue }
                switch MemoryExtractor.parseReview(verdict, rivals: rivals) {
                case .same, .reject: continue
                case .changed(let id): candidate.updating = id
                case .new: break
                }
            }
            // A fact came from this exchange, so neither message goes to the cloud.
            if candidate.isSensitive {
                notices.append(MemoryNotice(candidate: candidate, state: .asking, afterMessageCount: position))
                conversation.excludeExchange(endingAt: position)
            } else if let note = memory.save(candidate) {
                notices.append(MemoryNotice(candidate: candidate, state: .remembered(note.id), afterMessageCount: position))
                conversation.excludeExchange(endingAt: position)
            }
        }
    }

    static func chatModel(preferred: String?, installed: [String]) throws -> String {
        guard let first = installed.first else { throw ModelClientError.noModels }
        if let preferred, installed.contains(preferred) { return preferred }
        return first
    }
}
