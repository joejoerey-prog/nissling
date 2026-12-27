import Foundation
import Testing

// Milestone 20b stage 2, step 3: the daily tidy runner, with a scripted model, a fake clock and a
// real memory store in a temporary folder. Nothing here needs Ollama or the Mac's power state.
extension VexiTestMemoryFolder {
@MainActor
final class MemoryTidyRunnerTests {
    private var defaults: UserDefaults!
    private let suiteName = "VexiMemoryTidyRunnerTests-\(UUID().uuidString)"

    private var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }
    private var vexi: URL { testRoot.appending(path: "Nissling", directoryHint: .isDirectory) }

    init() {
        defaults = UserDefaults(suiteName: suiteName)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: testRoot)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    // MARK: Doubles

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ start: Date) { value = start }
        var time: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    private struct ModelDown: Error {}

    // `answer` maps the pair prompt to the JSON the model returns.
    private final class ScriptedModel: ModelClient, @unchecked Sendable {
        private let lock = NSLock()
        private var prompts: [String] = []
        var installed: [String]? = ["m"]
        var failOnCall: Int?
        var onCall: (@Sendable () -> Void)?
        var delay: Duration?
        let answer: @Sendable (String) -> String

        init(_ answer: @escaping @Sendable (String) -> String = { _ in #"{"relation": "different"}"# }) { self.answer = answer }

        var calls: Int { lock.withLock { prompts.count } }
        var allPrompts: [String] { lock.withLock { prompts } }

        func installedModels() async throws -> [String] {
            guard let installed else { throw ModelDown() }
            return installed
        }

        func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish() }
        }

        func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
            let text = messages.map(\.content).joined(separator: "\n")
            let number = lock.withLock { () -> Int in prompts.append(text); return prompts.count }
            onCall?()
            if let delay { try await Task.sleep(for: delay) }
            if failOnCall == number { throw ModelDown() }
            return answer(messages.last?.content ?? "")
        }
    }

    @MainActor private final class Flags {
        var enabled = true, away = false, battery = false, profileRebuilds = 0
        var diagnostics: [String] = []
    }

    private func makeMemory() -> MemoryStore {
        MemoryStore(preferences: VexiPreferences(defaults: defaults), arguments: [
            MemoryStore.testFolderArgument, VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
        ])
    }

    private func makeRunner(_ memory: MemoryStore, model: ScriptedModel = ScriptedModel(), flags: Flags = Flags(),
                            clock: Clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))) -> MemoryTidyRunner {
        let runner = MemoryTidyRunner(
            memory: memory, preferences: VexiPreferences(defaults: defaults), client: model,
            isEnabled: { flags.enabled }, isOnBattery: { flags.battery }, isAway: { flags.away },
            rebuildProfile: { flags.profileRebuilds += 1 }, now: { clock.time })
        runner.onDiagnostic = { flags.diagnostics.append($0) }
        return runner
    }

    @discardableResult
    private func save(_ store: MemoryStore, _ text: String, _ category: MemoryNote.Category = .fact) throws -> MemoryNote {
        let candidate = MemoryExtractor.Candidate(text: text, category: category, evidence: text, updating: nil, isSensitive: false)
        return try #require(store.save(candidate))
    }

    private func count(_ folder: String) -> Int {
        let url = vexi.appending(path: "Memories/\(folder)", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasSuffix(".md") }.count
    }

    private var lintText: String? { try? String(contentsOf: vexi.appending(path: "Lint.md"), encoding: .utf8) }
    private var logText: String { (try? String(contentsOf: vexi.appending(path: "Log.md"), encoding: .utf8)) ?? "" }
    private var stateStore: MemoryTidyStateStore { MemoryTidyStateStore(vexiFolder: vexi) }

    private func saveTwoSimilar(_ store: MemoryStore) throws {
        try save(store, "Works from home on Fridays every week.")
        try save(store, "Works in the office on Fridays every week.")
    }

    // MARK: Gates

    @Test func testGateTruthTable() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func gate(enabled: Bool = true, memory: Bool = true, away: Bool = false, battery: Bool = false,
                  last: Date? = nil, ignoreGap: Bool = false) -> MemoryTidyRunner.Gate {
            MemoryTidyRunner.gate(enabled: enabled, memoryActive: memory, away: away, onBattery: battery,
                                  lastRun: last, now: now, ignoreGap: ignoreGap)
        }
        #expect(gate() == .run)
        #expect(gate(enabled: false) == .stop(.switchedOff))
        #expect(gate(memory: false) == .stop(.noMemory))
        #expect(gate(away: true) == .stop(.away))
        #expect(gate(battery: true) == .stop(.onBattery))
        #expect(gate(last: now.addingTimeInterval(-3_600)) == .waitForGap)
        #expect(gate(last: now.addingTimeInterval(-86_399)) == .waitForGap)
        #expect(gate(last: now.addingTimeInterval(-86_400)) == .run)
        #expect(gate(last: now.addingTimeInterval(-3_600), ignoreGap: true) == .run, "Tidy now ignores only the gap")
        #expect(gate(enabled: false, last: now.addingTimeInterval(-3_600), ignoreGap: true) == .stop(.switchedOff))
        #expect(gate(away: true, ignoreGap: true) == .stop(.away))
        #expect(gate(battery: true, ignoreGap: true) == .stop(.onBattery))
        #expect(gate(enabled: false, memory: false, away: true, battery: true) == .stop(.switchedOff), "the order is fixed")
    }

    @Test func testSwitchOffRunsNothingAndWritesNothing() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let flags = Flags(); flags.enabled = false
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model, flags: flags)
        await runner.tidyNow()
        #expect(model.calls == 0)
        #expect(lintText == nil)
        #expect(stateStore.stateURL.flatMap { try? Data(contentsOf: $0) } == nil)
        #expect(runner.status.lastStop == nil)
        #expect(flags.profileRebuilds == 0)
    }

    @Test func testMemoryOffStopsWithNoMemory() async {
        let memory = MemoryStore(preferences: VexiPreferences(defaults: defaults), arguments: [])
        #expect(!memory.isActive)
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model)
        await runner.tidyNow()
        #expect(runner.status.lastStop == .noMemory)
        #expect(model.calls == 0)
    }

    @Test(arguments: [(false, true, MemoryTidyRunner.StopReason.onBattery), (true, false, .away)])
    func testOnBatteryAndAwayDoNothing(away: Bool, battery: Bool, reason: MemoryTidyRunner.StopReason) async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        let flags = Flags(); flags.away = away; flags.battery = battery
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model, flags: flags)
        await runner.tidyNow()
        #expect(runner.status.lastStop == reason)
        #expect(model.calls == 0)
        #expect(count("") == 2, "nothing was merged")
        #expect(flags.profileRebuilds == 0)
    }

    @Test func testOllamaDownAndNoModelStopTheRunBeforeAnythingChanges() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        let down = ScriptedModel(); down.installed = nil
        let runnerDown = makeRunner(memory, model: down)
        await runnerDown.tidyNow()
        #expect(runnerDown.status.lastStop == .ollamaDown)
        #expect(count("") == 2)
        #expect(runnerDown.status.lastRun == nil)

        let none = ScriptedModel(); none.installed = []
        let runnerNone = makeRunner(memory, model: none)
        await runnerNone.tidyNow()
        #expect(runnerNone.status.lastStop == .modelUnavailable)
        #expect(count("") == 2)
    }

    @Test func testTheDailyGapBlocksTickButNotTidyNow() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
        var recent = MemoryTidyState()
        recent.lastRun = clock.time.addingTimeInterval(-3_600)
        try stateStore.save(recent)
        let runner = makeRunner(memory, clock: clock)
        await runner.tick()
        #expect(count("") == 2, "an hour after the last run, the wake-up does nothing")
        await runner.tidyNow()
        #expect(count("") == 1, "Tidy now runs")

        // And a day later the wake-up runs again.
        try save(memory, "Likes very strong black tea daily?")
        clock.advance(25 * 3_600)
        await runner.tick()
        #expect(count("") == 1)
        #expect(count("Old") == 2)
    }

    // MARK: What a run does

    @Test func testExactDuplicatesMoveToOldWithALogLineAndNeedNoModelCall() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        let model = ScriptedModel()
        let flags = Flags()
        let runner = makeRunner(memory, model: model, flags: flags)
        await runner.tidyNow()
        #expect(model.calls == 0)
        #expect(count("") == 1)
        #expect(count("Old") == 1)
        #expect(runner.status.merged == 1)
        #expect(runner.status.lastStop == .completed)
        #expect(logText.contains("Tidy: moved"))
        #expect(logText.contains("Memories/Old"))
        #expect(lintText == MemoryTidy.lintDocument(lines: []))
        #expect(flags.profileRebuilds == 1)
    }

    @Test func testAModelDuplicateIsAFindingNeverAMerge() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let runner = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "duplicate"}"# })
        await runner.tidyNow()
        #expect(count("") == 2)
        #expect(count("Old") == 0)
        let lint = try #require(lintText)
        #expect(lint.contains(" vs "))
        #expect(lint.contains("| possible duplicate"))
    }

    @Test func testAContradictionIsListedWithBothFiles() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let runner = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "contradiction"}"# })
        await runner.tidyNow()
        let lint = try #require(lintText)
        #expect(lint.contains("Works from home on Fridays every week.md"))
        #expect(lint.contains("Works in the office on Fridays every week.md"))
        #expect(lint.contains("| contradiction"))
        #expect(runner.status.findings == 1)
    }

    @Test func testThinNotesAreListed() async throws {
        let memory = makeMemory()
        try save(memory, "Likes tea")
        let runner = makeRunner(memory)
        await runner.tidyNow()
        #expect(try #require(lintText).contains("| Likes tea.md | thin note"))
    }

    // MARK: Caps

    private func saveMany(_ memory: MemoryStore, _ n: Int) throws {
        for i in 0..<n { try save(memory, "Fact number \(i) about the user today.") }
    }

    @Test func testTheModelCallCapIsTwentyAndTheNextRunCarriesOn() async throws {
        let memory = makeMemory()
        try saveMany(memory, 30)
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model)
        await runner.tidyNow()
        #expect(model.calls == MemoryTidyRunner.maxModelCalls)
        #expect(runner.status.lastStop == .callLimit)
        #expect(runner.status.lastRun != nil, "a capped run still counts as the day's run")
        let judgedAfterFirst = stateStore.load().judgedPairs.count
        #expect(judgedAfterFirst == 20)
        await runner.tidyNow()
        #expect(model.calls > 20, "the second run asks about pairs the first did not reach")
        #expect(stateStore.load().judgedPairs.count > judgedAfterFirst)
    }

    @Test func testTheNinetySecondCapStopsTheRun() async throws {
        let memory = makeMemory()
        try saveMany(memory, 10)
        let clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
        let model = ScriptedModel()
        model.onCall = { clock.advance(40) }
        let runner = makeRunner(memory, model: model, clock: clock)
        await runner.tidyNow()
        #expect(model.calls == 3, "40, 80 and 120 seconds: the check before the fourth call stops it")
        #expect(runner.status.lastStop == .timeLimit)
    }

    @Test func testFindingsFromAnEarlierRunStayInLintWhenALaterRunChecksNoPairs() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let first = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "contradiction"}"# })
        await first.tidyNow()
        let before = try #require(lintText)
        let model = ScriptedModel()
        let second = makeRunner(memory, model: model)
        await second.tidyNow()
        #expect(model.calls == 0, "the pair was judged and the notes are unchanged")
        #expect(lintText == before)
    }

    // MARK: Safety

    @Test func testAModelErrorLeavesTheNotesUntouchedAndDoesNotCountAsARun() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let model = ScriptedModel { _ in #"{"relation": "duplicate"}"# }
        model.failOnCall = 1
        let flags = Flags()
        let runner = makeRunner(memory, model: model, flags: flags)
        await runner.tidyNow()
        #expect(runner.status.lastStop == .modelFailed)
        #expect(count("") == 2)
        #expect(count("Old") == 0)
        #expect(runner.status.lastRun == nil)
        #expect(stateStore.load().lastRun == nil)
        #expect(stateStore.load().judgedPairs.isEmpty)
        #expect(flags.profileRebuilds == 0)
    }

    @Test func testRunningTwiceChangesNothingTheSecondTime() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        try saveTwoSimilar(memory)
        try save(memory, "Short")
        let model = ScriptedModel { _ in #"{"relation": "contradiction"}"# }
        let runner = makeRunner(memory, model: model)
        await runner.tidyNow()
        let calls = model.calls
        let lint = lintText
        let live = Set(memory.notes.map(\.id))
        let counts = (count(""), count("Old"))
        await runner.tidyNow()
        #expect(model.calls == calls, "no pair is judged twice")
        #expect(lintText == lint)
        #expect(Set(memory.notes.map(\.id)) == live)
        #expect(count("") == counts.0)
        #expect(count("Old") == counts.1)
        #expect(runner.status.merged == 0)
    }

    @Test func testEveryNoteIsStillOnDiskAfterARun() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        try save(memory, "likes very strong black tea daily")
        try saveTwoSimilar(memory)
        let before = count("") + count("Old")
        let runner = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "duplicate"}"# })
        await runner.tidyNow()
        #expect((count("") + count("Old")) == before)
    }

    @Test func testNotesThatLookLikeSecretsNeverReachThePrompt() async throws {
        let memory = makeMemory()
        let secret = "My password is hunter2 and key sk-abcdefghijklmnopqrstuvwxyz123456"
        #expect(SecretFilter.containsSecret(secret), "Test text must trip the filter")
        try save(memory, secret)
        try saveTwoSimilar(memory)
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model)
        await runner.tidyNow()
        #expect(model.calls > 0)
        #expect(!model.allPrompts.contains { $0.contains("hunter2") || $0.contains("sk-abc") })
    }

    @Test func testDiagnosticsAndStatusHoldNoNoteText() async throws {
        let memory = makeMemory()
        try save(memory, "Collects zebra figurines from every country.")
        try save(memory, "Collects zebra figurines from many countries.")
        let flags = Flags()
        let runner = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "contradiction"}"# }, flags: flags)
        await runner.tidyNow()
        #expect(!flags.diagnostics.isEmpty)
        #expect(!flags.diagnostics.contains { $0.lowercased().contains("zebra") })
        #expect(!"\(runner.status)".lowercased().contains("zebra"))
    }

    @Test(arguments: [MemoryTidyRunner.StopReason.completed, .callLimit, .timeLimit, .switchedOff, .noMemory, .away,
                      .onBattery, .ollamaDown, .modelUnavailable, .modelFailed, .logFailed, .cancelled])
    func testEveryStopReasonHasAName(reason: MemoryTidyRunner.StopReason) {
        #expect(!reason.rawValue.isEmpty)
    }

    @Test func testTheProfileIsRebuiltOnlyWhenARunFinishes() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let flags = Flags()
        let runner = makeRunner(memory, flags: flags)
        await runner.tidyNow()
        #expect(flags.profileRebuilds == 1)
        flags.away = true
        await runner.tidyNow()
        #expect(flags.profileRebuilds == 1, "a run stopped at the gate leaves the profile alone")
    }

    @Test func testAWakeUpWhileARunIsInProgressDoesNotStartASecond() async throws {
        let memory = makeMemory()
        try saveMany(memory, 6)
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model)
        async let first: Void = runner.tidyNow()
        async let second: Void = runner.tidyNow()
        _ = await (first, second)
        #expect(!runner.isRunning)
        #expect(model.calls <= MemoryTidyRunner.maxModelCalls)
    }

    // MARK: M1: one folder read per run

    @Test func testTheFolderIsReadOnceARunNotOncePerNote() async throws {
        let memory = makeMemory()
        try saveMany(memory, 30)
        #expect(memory.folderRereads == 0)
        let model = ScriptedModel()
        let runner = makeRunner(memory, model: model)
        await runner.tidyNow()
        #expect(model.calls == MemoryTidyRunner.maxModelCalls, "the run really searched for neighbours")
        #expect(memory.folderRereads == 1, "one re-read at the start of the run, none per note")
    }

    @Test func testTheSnapshotSearchGivesTheSamePairsInTheSameOrderAsThePerNoteSearch() throws {
        let memory = makeMemory()
        try saveMany(memory, 30)
        try saveTwoSimilar(memory)
        memory.refresh()
        let notes = memory.notes
        let snapshot = MemoryTidy.candidatePairs(notes: notes, judged: [], limit: 50) { memory.neighbours(of: $0) }
        let perNote = MemoryTidy.candidatePairs(notes: notes, judged: [], limit: 50) {
            memory.rivals(for: MemoryExtractor.Candidate(text: $0.text, category: $0.category, evidence: "", updating: nil, isSensitive: false))
        }
        #expect(!snapshot.isEmpty)
        #expect(snapshot.map(\.key) == perNote.map(\.key))
    }

    // MARK: M2: a verdict for a note that changed mid-judgement is dropped

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    @Test func testAVerdictIsDroppedWhenANoteIsEditedWhileTheModelJudgesIt() async throws {
        let memory = makeMemory()
        try save(memory, "Works from home on Fridays every week.")
        let b = try save(memory, "Works in the office on Fridays every week.")
        let url = vexi.appending(path: "Memories/\(try #require(memory.fileName(for: b.id)))")
        let once = Once()
        let model = ScriptedModel { _ in #"{"relation": "contradiction"}"# }
        model.onCall = {
            guard once.first() else { return }
            // The edit lands after the prompt was built and before the reply is used.
            let text = try! String(contentsOf: url, encoding: .utf8)
            try! text.replacingOccurrences(of: "in the office", with: "from a cafe").write(to: url, atomically: true, encoding: .utf8)
            try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        }
        let flags = Flags()
        let runner = makeRunner(memory, model: model, flags: flags)
        await runner.tidyNow()
        #expect(model.calls == 1)
        #expect(!(try #require(lintText).contains("contradiction")), "the stale verdict is not stored")
        #expect(stateStore.load().judgedPairs.isEmpty, "the pair stays unjudged")
        #expect(flags.diagnostics.contains { $0.contains("1 discarded") })

        // The next run judges the pair again, on the edited text, and keeps that verdict.
        await runner.tidyNow()
        #expect(model.calls == 2)
        #expect(try #require(lintText).contains("| contradiction"))
        #expect(stateStore.load().judgedPairs.count == 1)
    }

    @Test func testAnUneditedPairKeepsItsVerdict() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let runner = makeRunner(memory, model: ScriptedModel { _ in #"{"relation": "contradiction"}"# })
        await runner.tidyNow()
        #expect(try #require(lintText).contains("| contradiction"))
        #expect(stateStore.load().judgedPairs.count == 1)
    }

    // MARK: Low-severity review items

    @Test func testSecretLookingNotesAreNamedWithAPlaceholderInTheLogAndLintFile() async throws {
        let memory = makeMemory()
        let secret = "My password is hunter2 and key sk-abcdefghijklmnopqrstuvwxyz123456"
        let lone = "sk-abcdefghijklmnopqrstuvwxyz123456"
        #expect(SecretFilter.containsSecret(secret) && SecretFilter.containsSecret(lone), "Test texts must trip the filter")
        try save(memory, secret)
        try save(memory, secret + "!")      // an exact duplicate: merged, and the log names both notes
        try save(memory, lone)              // one word: a thin-note finding in Lint.md
        let runner = makeRunner(memory)
        await runner.tidyNow()
        #expect(runner.status.merged == 1)
        #expect(logText.contains(MemoryTidyRunner.secretPlaceholder))
        #expect(!(logText.contains("hunter2") || logText.contains("sk-abc")), "no secret reaches Log.md")
        let lint = try #require(lintText)
        #expect(lint.contains("| \(MemoryTidyRunner.secretPlaceholder) | thin note"))
        #expect(!(lint.contains("hunter2") || lint.contains("sk-abc")), "no secret reaches Lint.md")
    }

    @Test func testStopCancelsARunInFlightAndItIsReportedAsStoppedNotAsAFailure() async throws {
        let memory = makeMemory()
        try saveTwoSimilar(memory)
        let model = ScriptedModel()
        model.delay = .seconds(30)
        let runner = makeRunner(memory, model: model)
        runner.startTidyNow()
        var waited = 0
        while model.calls == 0, waited < 100 { try await Task.sleep(for: .milliseconds(50)); waited += 1 }
        #expect(model.calls == 1, "the run reached the model")
        runner.stop()
        waited = 0
        while runner.isRunning, waited < 100 { try await Task.sleep(for: .milliseconds(50)); waited += 1 }
        #expect(!runner.isRunning)
        #expect(runner.status.lastStop == .cancelled)
        let line = MemoryTidyRunner.statusLine(runner.status)
        #expect(line.hasSuffix("\nStopped."), Comment(rawValue: line))
        #expect(!line.contains("didn't answer"))
        #expect(logText.contains("Tidy: stopped."))
        #expect(runner.status.lastRun == nil, "a stopped run does not count as the day's run")
        #expect(count("") == 2)
    }

    @Test func testAFailedMoveIsLoggedAsFailedAndNeverAsMoved() async throws {
        let memory = makeMemory()
        try save(memory, "Likes very strong black tea daily.")
        try save(memory, "Likes very strong black tea daily!")
        // A file where the Old folder should be makes the move fail.
        try Data("not a folder".utf8).write(to: vexi.appending(path: "Memories/Old"))
        let runner = makeRunner(memory)
        await runner.tidyNow()
        #expect(runner.status.merged == 0)
        #expect(count("") == 2, "both notes are still where they were")
        #expect(logText.contains("Tidy: could not move"))
        #expect(!logText.contains("Tidy: moved"))
    }

    @Test func testAnEditMadeInObsidianSinceTheLastRunIsSeenBeforeTheRunDecides() async throws {
        let memory = makeMemory()
        let a = try save(memory, "Likes very strong black tea daily.")
        let b = try save(memory, "Drinks two cups of coffee every morning.")
        #expect(Set(memory.notes.map { MemoryTidy.normalisedKey($0.text) }).count == 2)
        // Obsidian rewrites b's body so it says the same as a. Nothing reloads the store.
        let url = vexi.appending(path: "Memories/\(try #require(memory.fileName(for: b.id)))")
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: "Drinks two cups of coffee every morning.", with: a.text).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        #expect(Set(memory.notes.map { MemoryTidy.normalisedKey($0.text) }).count == 2, "the store has not seen the edit")
        let runner = makeRunner(memory)
        await runner.tidyNow()
        #expect(runner.status.merged == 1, "the run re-read the folder first and saw the duplicate")
        #expect(count("") == 1)
    }
}
}
