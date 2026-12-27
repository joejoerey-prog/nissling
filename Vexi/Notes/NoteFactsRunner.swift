import Foundation
import IOKit.ps

// Milestone 20d stage 2: the background round that suggests facts from Apple Notes. It wakes
// every 10 minutes and, when allowed, checks up to 20 notes with the local learning model
// (never the cloud client) and files up to 5 suggestions. Nothing is saved without a yes.
// Note text and titles are never logged: diagnostics and the status hold counts and fixed
// strings only.
@MainActor
final class NoteFactsRunner {
    // With --vexi-test-preferences, runs one round at once (UI tests).
    static let nowArgument = "--vexi-note-facts-now"
    static let wakeInterval: TimeInterval = 10 * 60
    static let roundGap: TimeInterval = 30 * 60
    static let notesPerRound = 20
    static let suggestionsPerRound = 5

    // Why the last round ended, in plain words for Settings. Fixed strings, never note text.
    enum StopReason: String, Sendable {
        case completed = "Finished the round."
        case limit = "Reached the suggestion limit."
        case switchedOff = "a switch was turned off"
        case away = "the screen is locked or the Mac is asleep"
        case cancelled = "stopped"
        case noMemory = "no memory folder"
        case notesUnreadable = "couldn't read the notes"
        case modelUnavailable = "no local model is installed"
        case modelFailed = "the local model didn't answer"
        case ollamaDown = "Ollama isn't running"
        case onBattery = "waiting for mains power"
    }

    struct Status: Equatable {
        var lastRound: Date?
        var notesChecked = 0
        var waiting = 0
        var lastStop: StopReason?
        // Set only while a Check All round runs: the note being checked, of how many.
        var progressNote: Int?
        var progressTotal: Int?
    }

    // The slice of memory a round needs, so tests need no vault.
    struct MemoryAccess {
        var isActive: @MainActor () -> Bool
        var notes: @MainActor () -> [MemoryNote]
        var rivals: @MainActor (MemoryExtractor.Candidate) -> [MemoryNote]

        init(isActive: @escaping @MainActor () -> Bool, notes: @escaping @MainActor () -> [MemoryNote],
             rivals: @escaping @MainActor (MemoryExtractor.Candidate) -> [MemoryNote]) {
            self.isActive = isActive
            self.notes = notes
            self.rivals = rivals
        }
    }

    private(set) var status: Status
    private(set) var isRunning = false
    var onDiagnostic: ((String) -> Void)?
    // Called with the count after a round adds any. The chat announces them (next step).
    var onNewSuggestions: ((Int) -> Void)?
    // Called after the store is deleted (Apple Notes switched off), so the chat drops its rows.
    var onStoreDeleted: (() -> Void)?

    private let preferences: VexiPreferences
    private let notes: NotesAssistant
    private let store: NoteFactsStore
    private let memory: MemoryAccess
    private let client: any ModelClient
    private let isOnBattery: () -> Bool
    private let isAway: () -> Bool
    private let now: () -> Date
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private var deleteWhenDone = false

    init(preferences: VexiPreferences, notes: NotesAssistant, store: NoteFactsStore, memory: MemoryAccess,
         client: any ModelClient, isOnBattery: @escaping () -> Bool = NoteFactsRunner.systemIsOnBattery,
         isAway: @escaping () -> Bool = { false }, now: @escaping () -> Date = Date.init,
         interval: TimeInterval = NoteFactsRunner.wakeInterval) {
        self.preferences = preferences
        self.notes = notes
        self.store = store
        self.memory = memory
        self.client = client
        self.isOnBattery = isOnBattery
        self.isAway = isAway
        self.now = now
        self.interval = interval
        status = Status(lastRound: store.lastRound, waiting: store.suggestions().count)
    }

    // MARK: Rules

    static func shouldRun(enabled: Bool, notesEnabled: Bool, waiting: Int, lastRound: Date?, now: Date,
                          onBattery: Bool, away: Bool) -> Bool {
        guard enabled, notesEnabled, waiting == 0, !onBattery, !away else { return false }
        return lastRound.map { now.timeIntervalSince($0) >= roundGap } ?? true
    }

    // True only on battery power. A desktop with no battery reports mains, and so does an
    // unreadable answer (the other switches and rules still apply).
    nonisolated static func systemIsOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    // "20 notes checked · 3 waiting · last check 01/11/2026 14:30", then why a round stopped early.
    // Counts and fixed words only, no note text.
    static func statusLine(_ status: Status, timeZone: TimeZone = .current) -> String {
        if let note = status.progressNote, let total = status.progressTotal { return "Checking note \(note) of \(total)…" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        var line = "\(status.notesChecked) \(status.notesChecked == 1 ? "note" : "notes") checked · \(status.waiting) waiting · "
            + (status.lastRound.map { "last check \(formatter.string(from: $0))" } ?? "no check yet")
        if let stop = status.lastStop, stop != .completed, stop != .limit { line += "\nStopped early: \(stop.rawValue)." }
        if status.waiting > 0 { line += "\nAnswer the waiting suggestions first." }
        return line
    }

    // MARK: Loop

    // `runNow` runs one round at once (UI tests), then carries on with the usual wake-ups.
    func start(runNow: Bool = false) {
        guard task == nil else { return }
        task = Task { [weak self] in
            if runNow { await self?.runRound() } else { await self?.tick() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.interval ?? Self.wakeInterval))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func tick() async {
        // Off: the store is not even opened (it may have just been deleted).
        guard preferences.isNoteFactsEnabled, preferences.isAppleNotesEnabled else { return }
        status.waiting = store.suggestions().count
        status.notesChecked = store.checkedNotes().count
        status.lastRound = store.lastRound
        guard Self.shouldRun(enabled: true, notesEnabled: true, waiting: status.waiting, lastRound: store.lastRound,
                             now: now(), onBattery: false, away: isAway()) else { return }
        if isOnBattery() {
            status.lastStop = .onBattery
            return
        }
        await runRound()
    }

    // The status with the waiting and checked counts read fresh from the store, so answering a
    // suggestion shows at once. Off, or a delete pending, it reads nothing: the store is never
    // opened again after it was deleted. While a round runs, the round keeps the status itself.
    func currentStatus() -> Status {
        guard preferences.isNoteFactsEnabled, preferences.isAppleNotesEnabled, !deleteWhenDone, !isRunning else { return status }
        status.waiting = store.suggestions().count
        status.notesChecked = store.checkedNotes().count
        status.lastRound = store.lastRound
        return status
    }

    // "Check All Notes": a round at once over every unchecked note. Ignores the gap, the battery
    // rule and the round limits. Does nothing when a round runs, a switch is off or suggestions wait.
    func checkAllNotes() async {
        guard !isRunning, preferences.isNoteFactsEnabled, preferences.isAppleNotesEnabled,
              store.suggestions().isEmpty else { return }
        await runRound(checkAll: true)
    }

    // Apple Notes was switched off: drops the suggestions, checked list and declined list. A round
    // in flight is already stopping (its next check sees the switch), but it may be reading the
    // store on another thread, so the delete waits for it to end. The store never comes back after.
    func deleteStore() {
        status = Status()
        if isRunning {
            deleteWhenDone = true
        } else {
            store.deleteAll()
            onStoreDeleted?()
        }
    }

    // MARK: Round

    private struct Tally {
        var added = 0
        var checked = 0
    }

    func runRound(checkAll: Bool = false) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var tally = Tally()
        let reason = await round(&tally, checkAll: checkAll)
        status.progressNote = nil
        status.progressTotal = nil
        if deleteWhenDone {
            deleteWhenDone = false
            status = Status()
            store.deleteAll()
            onDiagnostic?("Note facts: round stopped, suggestions deleted.")
            onStoreDeleted?()
            return
        }
        // Only a round that finished, or hit the limit, counts: anything else retries at a later wake.
        if reason == .completed || reason == .limit {
            try? store.markRound(now: now())
            status.lastRound = store.lastRound
        }
        status.lastStop = reason
        status.waiting = store.suggestions().count
        onDiagnostic?("Note facts: \(tally.checked) notes checked, \(tally.added) suggested, \(reason == .completed || reason == .limit ? "round done" : "stopped").")
        if tally.added > 0 { onNewSuggestions?(tally.added) }
    }

    private func interruption() -> StopReason? {
        if Task.isCancelled { return .cancelled }
        guard preferences.isNoteFactsEnabled, preferences.isAppleNotesEnabled else { return .switchedOff }
        if isAway() { return .away }
        return memory.isActive() ? nil : .noMemory
    }

    private func round(_ tally: inout Tally, checkAll: Bool) async -> StopReason {
        if let stop = interruption() { return stop }
        // The learning model if set and installed, else the chat model, as learning does. Local only.
        guard let installed = try? await client.installedModels() else { return .ollamaDown }
        // The chat model as ChatSession.chatModel picks it: the chosen one if installed, else the first.
        let chat = preferences.selectedModel.flatMap { installed.contains($0) ? $0 : nil } ?? installed.first
        guard let model = MemoryExtractor.learningModel(preferred: preferences.learningModel, installed: installed, fallback: chat)
        else { return .modelUnavailable }

        // Never starts Notes: the same locked read as a question.
        let refreshed = await notes.refreshIndex()
        if let stop = interruption() { return stop }
        guard refreshed.failure == nil else { return .notesUnreadable }
        let checked = store.checkedNotes()
        let limit = checkAll ? Int.max : Self.notesPerRound
        let suggestionLimit = checkAll ? Int.max : Self.suggestionsPerRound
        let batch = await notes.readIndex { NoteFactsStore.unchecked(from: $0, checked: checked, limit: limit) }
        guard let batch else { return .notesUnreadable }

        for (index, note) in batch.enumerated() {
            if let stop = interruption() { return stop }
            if tally.added >= suggestionLimit { return .limit }
            if checkAll {
                status.progressNote = index + 1
                status.progressTotal = batch.count
            }
            let json: String
            do {
                json = try await client.completeJSON(model: model, messages: NoteFacts.messages(title: note.title, text: note.text), temperature: 0)
            } catch {
                return Task.isCancelled ? .cancelled : .modelFailed
            }
            if let stop = interruption() { return stop }
            for var candidate in NoteFacts.parse(json, noteText: note.text, existing: memory.notes()) {
                // Room for this fact? If not, the note stays unchecked so its facts aren't lost.
                if tally.added >= suggestionLimit { return .limit }
                // The rival check, as chat learning does it. An unreadable verdict rejects the fact.
                let rivals = memory.rivals(candidate)
                if !rivals.isEmpty {
                    let review = MemoryExtractor.reviewMessages(candidate: candidate, rivals: rivals)
                    let verdict: String
                    do {
                        verdict = try await client.completeJSON(model: model, messages: review, temperature: 0)
                    } catch {
                        return Task.isCancelled ? .cancelled : .modelFailed
                    }
                    if let stop = interruption() { return stop }
                    switch MemoryExtractor.parseReview(verdict, rivals: rivals) {
                    case .same, .reject: continue
                    case .changed(let id): candidate.updating = id
                    case .new: break
                    }
                }
                if (try? store.add(candidate, noteID: note.id, noteTitle: note.title, noteModified: note.modified)) != nil {
                    tally.added += 1
                }
            }
            // The model answered, so the note is checked, even when it gave no facts.
            if (try? store.markChecked(id: note.id, modified: note.modified)) != nil {
                tally.checked += 1
                status.notesChecked = store.checkedNotes().count
            }
        }
        return .completed
    }
}
