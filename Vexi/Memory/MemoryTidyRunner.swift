import Foundation

// Milestone 20b stage 2, step 3: the daily tidy. Once a day, while the user is at a plugged-in Mac
// and Ollama answers, it merges exact duplicates into Memories/Old, asks the local learning model
// about a few pairs of similar notes, lists what it finds in `Vexi/Lint.md` and rebuilds the
// profile. It never deletes. It takes `any ModelClient` only, so it cannot reach the cloud client.
// Diagnostics and the status hold counts and fixed words only, never note text.
// Not wired into the app yet (step 4): the switch, the clock and the Mac's state come in as closures.
@MainActor
final class MemoryTidyRunner {
    // With --vexi-test-preferences, runs "Tidy now" once at launch (UI tests).
    static let nowArgument = "--vexi-tidy-now"
    static let wakeInterval: TimeInterval = 10 * 60
    static let runGap: TimeInterval = 24 * 60 * 60
    static let maxModelCalls = 20
    static let maxSeconds: TimeInterval = 90

    // Why the last run ended, in plain words. Fixed strings, never note text.
    enum StopReason: String, Sendable {
        case completed = "Finished the tidy."
        case callLimit = "Reached the model-call limit."
        case timeLimit = "Reached the time limit."
        case switchedOff = "the switch was turned off"
        case noMemory = "no memory folder"
        case away = "the screen is locked or the Mac is asleep"
        case onBattery = "waiting for mains power"
        case ollamaDown = "Ollama isn't running"
        case modelUnavailable = "no local model is installed"
        case modelFailed = "the local model didn't answer"
        case logFailed = "couldn't write the log"
        case cancelled = "stopped"

        // A run that got as far as asking its questions counts as done for the day.
        var countsAsRun: Bool { self == .completed || self == .callLimit || self == .timeLimit }
    }

    struct Status: Equatable {
        var lastRun: Date?
        var merged = 0
        var findings = 0
        var lastStop: StopReason?
    }

    enum Gate: Equatable {
        case run
        case waitForGap
        case stop(StopReason)
    }

    // The rules in one place, in the order they are checked. Battery, away and Ollama are the same
    // checks 20d stage 2 uses (`NoteFactsRunner.systemIsOnBattery`, the app's away closure,
    // `installedModels()`); the 24-hour gap is the only rule "Tidy now" ignores.
    static func gate(enabled: Bool, memoryActive: Bool, away: Bool, onBattery: Bool,
                     lastRun: Date?, now: Date, ignoreGap: Bool) -> Gate {
        guard enabled else { return .stop(.switchedOff) }
        guard memoryActive else { return .stop(.noMemory) }
        guard !away else { return .stop(.away) }
        guard !onBattery else { return .stop(.onBattery) }
        if !ignoreGap, let lastRun, now.timeIntervalSince(lastRun) < runGap { return .waitForGap }
        return .run
    }

    private(set) var status = Status()
    private(set) var isRunning = false
    var onDiagnostic: ((String) -> Void)?

    private let memory: MemoryStore
    private let preferences: VexiPreferences
    private let client: any ModelClient
    private let isEnabled: @MainActor () -> Bool
    private let isOnBattery: @MainActor () -> Bool
    private let isAway: @MainActor () -> Bool
    private let rebuildProfile: @MainActor () -> Void
    private let now: @MainActor () -> Date
    private let interval: TimeInterval
    private var task: Task<Void, Never>?
    private var manualRun: Task<Void, Never>?

    init(memory: MemoryStore, preferences: VexiPreferences, client: any ModelClient,
         isEnabled: @escaping @MainActor () -> Bool,
         isOnBattery: @escaping @MainActor () -> Bool = { NoteFactsRunner.systemIsOnBattery() },
         isAway: @escaping @MainActor () -> Bool = { false },
         rebuildProfile: @escaping @MainActor () -> Void = {},
         now: @escaping @MainActor () -> Date = { Date() },
         interval: TimeInterval = MemoryTidyRunner.wakeInterval) {
        self.memory = memory
        self.preferences = preferences
        self.client = client
        self.isEnabled = isEnabled
        self.isOnBattery = isOnBattery
        self.isAway = isAway
        self.rebuildProfile = rebuildProfile
        self.now = now
        self.interval = interval
        status.lastRun = store.load().lastRun
    }

    // "Last tidy 28/11/2026 14:30 · 2 merged · 3 findings", then why a run stopped early. Counts and
    // fixed words only, no note text.
    static func statusLine(_ status: Status, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        var line = status.lastRun.map { "Last tidy \(formatter.string(from: $0))" } ?? "No tidy yet"
        line += " · \(status.merged) merged · \(status.findings) \(status.findings == 1 ? "finding" : "findings")"
        if let stop = status.lastStop, !stop.countsAsRun {
            line += stop == .cancelled ? "\nStopped." : "\nStopped early: \(stop.rawValue)."
        }
        return line
    }

    // `Vexi/Lint.md`, for Settings to open. Nil while there is no memory folder.
    var lintURL: URL? { store.lintURL }

    private var vexiFolder: URL? { memory.folder.map { AppFolder.url(in: $0) } }
    private var store: MemoryTidyStateStore { MemoryTidyStateStore(vexiFolder: vexiFolder) }
    private var logURL: URL? { vexiFolder?.appending(path: "Log.md") }

    // MARK: Loop

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            await self?.tick()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.interval ?? Self.wakeInterval))
                guard !Task.isCancelled, let self else { return }
                await self.tick()
            }
        }
    }

    // Cancels the wake-up loop and any "Tidy now" run in flight. Called when the app quits.
    func stop() {
        task?.cancel()
        task = nil
        manualRun?.cancel()
        manualRun = nil
    }

    // "Tidy now" as a task the runner keeps, so `stop()` can cancel it. A second press while one
    // runs does nothing.
    func startTidyNow() {
        guard manualRun == nil else { return }
        manualRun = Task { [weak self] in
            await self?.tidyNow()
            self?.manualRun = nil
        }
    }

    // The usual wake-up: runs only when every rule holds, 24 hours after the last run.
    func tick() async {
        await run(ignoreGap: false)
    }

    // "Tidy now": the same rules, except the 24-hour gap.
    func tidyNow() async {
        await run(ignoreGap: true)
    }

    // MARK: Run

    private func run(ignoreGap: Bool) async {
        guard !isRunning else { return }
        let state = store.load()
        switch Self.gate(enabled: isEnabled(), memoryActive: memory.isActive, away: isAway(), onBattery: isOnBattery(),
                         lastRun: state.lastRun, now: now(), ignoreGap: ignoreGap) {
        case .waitForGap: return
        case .stop(let reason):
            // A switched-off tidy leaves no trace, as the 20d runner does.
            if reason != .switchedOff { status.lastStop = reason }
            return
        case .run: break
        }
        isRunning = true
        defer { isRunning = false }
        let outcome = await tidy(state: state)
        status.lastStop = outcome.reason
        status.merged = outcome.merged
        status.findings = outcome.findings
        if outcome.reason.countsAsRun { status.lastRun = outcome.lastRun }
        onDiagnostic?("Tidy: \(outcome.merged) merged, \(outcome.findings) findings, \(outcome.calls) model calls, "
                      + (outcome.discarded > 0 ? "\(outcome.discarded) discarded, " : "")
                      + (outcome.reason.countsAsRun ? "done" : "stopped") + ".")
    }

    // The file name to show in Log.md and Lint.md. A note that looks like it holds a secret is shown as
    // "(secret note)", because its file name is the start of its text. Nil if the note has no file.
    private func displayName(_ note: MemoryNote) -> String? {
        guard let name = memory.fileName(for: note.id) else { return nil }
        return SecretFilter.containsSecret(note.text) ? Self.secretPlaceholder : name
    }

    static let secretPlaceholder = "(secret note)"

    // A cancelled call throws CancellationError (or any error while the task is cancelled).
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || Task.isCancelled
    }

    // True while the note on disk still has the text and edit time it had when the pair was planned.
    private func isUnchanged(_ note: MemoryNote) -> Bool {
        guard let fresh = memory.freshNote(note.id) else { return false }
        return fresh.text == note.text && fresh.updated == note.updated && fresh.supersededBy == nil
    }

    private struct Outcome {
        var reason: StopReason
        var discarded = 0
        var merged = 0
        var findings = 0
        var calls = 0
        var lastRun: Date?
    }

    private func tidy(state startState: MemoryTidyState) async -> Outcome {
        var state = startState
        let started = now()
        var outcome = Outcome(reason: .completed)

        // The one re-read of the memory folder this run makes (M1). Everything below works from this
        // snapshot: the duplicate check, the pairs and the neighbour searches. It also picks up an
        // edit made in Obsidian since the last run.
        memory.refresh()

        // The model first: Ollama must answer, and a learning or chat model must be installed.
        let installed: [String]
        do { installed = try await client.installedModels() }
        catch { return Outcome(reason: Self.isCancellation(error) ? .cancelled : .ollamaDown) }
        let chat = preferences.selectedModel.flatMap { installed.contains($0) ? $0 : nil } ?? installed.first
        guard let model = MemoryExtractor.learningModel(preferred: preferences.learningModel, installed: installed, fallback: chat)
        else { return Outcome(reason: .modelUnavailable) }

        // 1. Exact duplicates: the older note moves to Memories/Old. The log says "moved" only after the
        // move worked, and says so when it did not. A secret-looking note is named "(secret note)".
        // A log that cannot be written stops the run after that move.
        let log = logURL.map { MemoryLog(fileURL: $0) }
        for group in MemoryTidy.exactDuplicates(in: memory.notes) {
            for old in group.replaced {
                guard let oldName = displayName(old), let keepName = displayName(group.keep) else { continue }
                let moved = memory.merge(old.id, into: group.keep.id)
                if moved { outcome.merged += 1 }
                let line = moved ? "Tidy: moved \"\(oldName)\" to Memories/Old as a duplicate of \"\(keepName)\"."
                                 : "Tidy: could not move \"\(oldName)\" to Memories/Old."
                do { try log?.append(summary: line, before: nil) }
                catch { outcome.reason = .logFailed; return finish(outcome, state: state, started: started) }
            }
        }

        // 2. Pairs for the local model, at most 20 questions and 90 seconds a run.
        let notes = memory.notes
        let pairs = MemoryTidy.candidatePairs(notes: notes, judged: state.judgedPairs, limit: Self.maxModelCalls) { note in
            self.memory.neighbours(of: note)
        }
        if pairs.count >= Self.maxModelCalls { outcome.reason = .callLimit }
        for pair in pairs {
            if Task.isCancelled { outcome.reason = .cancelled; break }
            if !isEnabled() { outcome.reason = .switchedOff; break }
            if isAway() { outcome.reason = .away; break }
            if isOnBattery() { outcome.reason = .onBattery; break }
            if now().timeIntervalSince(started) >= Self.maxSeconds { outcome.reason = .timeLimit; break }
            outcome.calls += 1
            let reply: String
            do { reply = try await client.completeJSON(model: model, messages: MemoryTidy.pairMessages(pair), temperature: 0) }
            catch { outcome.reason = Self.isCancellation(error) ? .cancelled : .modelFailed; break }
            // M2: the verdict counts only for the notes the model saw. If either was edited, moved or
            // removed while it was judging, drop the verdict and leave the pair unjudged for the next run.
            guard isUnchanged(pair.newer), isUnchanged(pair.older) else { outcome.discarded += 1; continue }
            state.markJudged(pair)
            if let finding = MemoryTidy.finding(for: MemoryTidy.parseRelation(reply), pair: pair) {
                // The stamps come from the pair, which holds the notes as the model saw them.
                state.add(finding, notes: [pair.newer, pair.older], found: now())
            }
        }

        // 3. Thin notes, from the notes as they are now.
        for finding in MemoryTidy.thinNotes(in: memory.notes) { state.add(finding, notes: memory.notes, found: now()) }
        return finish(outcome, state: state, started: started)
    }

    // Drops findings that no longer hold, writes Lint.md from what is open, rebuilds the profile,
    // logs one summary line and saves the state. A failed write is reported by the reason only.
    private func finish(_ outcome: Outcome, state startState: MemoryTidyState, started: Date) -> Outcome {
        var state = startState
        var outcome = outcome
        let notes = memory.notes
        state.revalidate(notes: notes)
        outcome.findings = state.openFindings.count
        var names: [UUID: String] = [:]
        for note in notes { names[note.id] = displayName(note) }
        let wrote = (try? store.writeLint(state.lintDocument(fileNames: names.compactMapValues { $0 }))) ?? false
        // The closure checks the profile switch (step 4); a run that stopped early leaves the profile alone.
        if outcome.reason.countsAsRun { rebuildProfile() }
        if outcome.reason.countsAsRun {
            state.lastRun = now()
            outcome.lastRun = state.lastRun
        }
        if wrote, let logURL {
            let summary = outcome.reason == .cancelled
                ? "Tidy: stopped. \(outcome.merged) merged, \(outcome.findings) findings so far."
                : "Tidy: \(outcome.merged) merged, \(outcome.findings) findings in Lint.md."
            try? MemoryLog(fileURL: logURL).append(summary: summary, before: nil)
        }
        _ = try? store.save(state)
        return outcome
    }
}
