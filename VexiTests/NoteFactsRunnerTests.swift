import Foundation
import Testing

// Milestone 20d stage 2: the background round and its start rules. A scripted local model, a
// made-up notes source, and a temp store and index, so nothing real is read or written.
@MainActor
final class NoteFactsRunnerTests {
    private var root: URL!
    private var suiteName = ""
    private var defaults: UserDefaults!

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "NoteFactsRunnerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Doubles

    private struct StubSource: AppleNotesSource {
        let notes: [AppleNote]
        func readNotes() throws -> AppleNotesResult {
            AppleNotesResult(notes: notes, lockedSkipped: 0, deletedSkipped: 0, badData: 0)
        }
    }

    private struct ModelDown: Error {}

    // `respond` gets the note title (nil for a rival review) and the messages.
    private final class ScriptedModel: ModelClient, @unchecked Sendable {
        let respond: @Sendable (String?, [ChatMessage]) throws -> String
        private let lock = NSLock()
        private var count = 0
        var calls: Int { lock.withLock { count } }

        init(_ respond: @escaping @Sendable (String?, [ChatMessage]) throws -> String) { self.respond = respond }

        func installedModels() async throws -> [String] { ["m"] }

        func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
            AsyncThrowingStream { $0.finish() }
        }

        func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
            lock.withLock { count += 1 }
            let isReview = messages.contains { $0.content.contains(MemoryExtractor.reviewMarker) }
            let title = messages.last?.content.components(separatedBy: "\n").first?.replacingOccurrences(of: "Note title: ", with: "")
            return try respond(isReview ? nil : title, messages)
        }
    }

    nonisolated private static let topics = [("hiking", "chess"), ("baking", "piano"), ("sailing", "violin")]

    // Titles T0, T1, T2, newest first. Each note holds two facts.
    private func notes(_ count: Int) -> [AppleNote] {
        (0..<count).map { i in
            AppleNote(id: "n\(i)", title: "T\(i)", text: "I enjoy \(Self.topics[i].0). I play \(Self.topics[i].1).",
                      modified: Date(timeIntervalSinceReferenceDate: Double(1000 - i)))
        }
    }

    nonisolated private static func facts(_ title: String?, count: Int = 2) -> String {
        guard let title, let i = Int(title.dropFirst()) else { return "{\"memories\":[]}" }
        let (a, b) = Self.topics[i]
        let all = [("Enjoys \(a).", "I enjoy \(a)"), ("Plays \(b).", "I play \(b)")].prefix(count)
        let items = all.map { "{\"text\":\"\($0.0)\",\"category\":\"habit\",\"evidence\":\"\($0.1)\",\"sensitive\":false}" }
        return "{\"memories\":[\(items.joined(separator: ","))]}"
    }

    // Many notes, two distinct facts each. Titles T0, T1, ... newest first.
    nonisolated private static func word(_ i: Int) -> String {
        String([UInt8(97 + i / 26), UInt8(97 + i % 26)].map { Character(UnicodeScalar($0)) })
    }

    private func manyNotes(_ count: Int) -> [AppleNote] {
        (0..<count).map { i in
            AppleNote(id: "n\(i)", title: "T\(i)", text: "I enjoy h\(Self.word(i)). I play p\(Self.word(i)).",
                      modified: Date(timeIntervalSinceReferenceDate: Double(5000 - i)))
        }
    }

    nonisolated private static func manyFacts(_ title: String?) -> String {
        guard let title, let i = Int(title.dropFirst()) else { return "{\"memories\":[]}" }
        let w = word(i)
        let items = [("Enjoys h\(w).", "I enjoy h\(w)"), ("Plays p\(w).", "I play p\(w)")]
            .map { "{\"text\":\"\($0.0)\",\"category\":\"habit\",\"evidence\":\"\($0.1)\",\"sensitive\":false}" }
        return "{\"memories\":[\(items.joined(separator: ","))]}"
    }

    private struct Rig {
        let runner: NoteFactsRunner
        let store: NoteFactsStore
        let model: ScriptedModel
        let assistant: NotesAssistant
        let preferences: VexiPreferences
    }

    private func makeRig(notes list: [AppleNote], rivals: [MemoryNote] = [],
                         respond: @escaping @Sendable (String?, [ChatMessage]) throws -> String) throws -> Rig {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isAppleNotesEnabled = true
        preferences.isNoteFactsEnabled = true
        let assistant = NotesAssistant(preferences: preferences, source: StubSource(notes: list),
                                       indexFile: root.appending(path: "Index/AppleNotesIndex.sqlite"), answer: { _ in nil })
        let store = try NoteFactsStore(fileURL: root.appending(path: "Store/NoteFacts.sqlite"))
        let model = ScriptedModel(respond)
        let memory = NoteFactsRunner.MemoryAccess(isActive: { true }, notes: { [] }, rivals: { _ in rivals })
        let runner = NoteFactsRunner(preferences: preferences, notes: assistant, store: store, memory: memory, client: model,
                                     isOnBattery: { false }, isAway: { false })
        return Rig(runner: runner, store: store, model: model, assistant: assistant, preferences: preferences)
    }

    private func unchecked(_ rig: Rig) async -> Int {
        nonisolated(unsafe) let store = rig.store
        return await rig.assistant.readIndex { store.uncheckedNotes(from: $0, limit: 50).count } ?? -1
    }

    // MARK: shouldRun

    @Test func testShouldRunTruthTable() {
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        func run(enabled: Bool = true, notes: Bool = true, waiting: Int = 0, last: Date? = nil,
                 battery: Bool = false, away: Bool = false) -> Bool {
            NoteFactsRunner.shouldRun(enabled: enabled, notesEnabled: notes, waiting: waiting, lastRound: last,
                                      now: now, onBattery: battery, away: away)
        }
        #expect(run())
        #expect(!run(enabled: false))
        #expect(!run(notes: false))
        #expect(!run(waiting: 1))
        #expect(!run(battery: true))
        #expect(!run(away: true))
        #expect(run(last: now.addingTimeInterval(-30 * 60)), "exactly 30 minutes is allowed")
        #expect(!run(last: now.addingTimeInterval(-30 * 60 + 1)))
        #expect(run(last: now.addingTimeInterval(-5 * 3600)))
    }

    @Test func testSwitchIsOffByDefault() {
        #expect(!VexiPreferences(defaults: defaults).isNoteFactsEnabled)
    }

    // MARK: Rounds

    @Test func testRoundAddsSuggestionsAndMarksNotesChecked() async throws {
        let rig = try makeRig(notes: notes(2)) { title, _ in Self.facts(title) }
        var announced = 0
        rig.runner.onNewSuggestions = { announced += $0 }
        await rig.runner.runRound()

        #expect(rig.store.suggestions().count == 4)
        #expect(announced == 4)
        #expect(rig.store.lastRound != nil)
        #expect(rig.runner.status.lastStop == .completed)
        #expect(rig.runner.status.notesChecked == 2)
        #expect(rig.runner.status.waiting == 4)
        let unchecked = await unchecked(rig)
        #expect(unchecked == 0)
    }

    @Test func testFiveSuggestionLimitLeavesTheRestUnchecked() async throws {
        let rig = try makeRig(notes: notes(3)) { title, _ in Self.facts(title) }
        await rig.runner.runRound()

        #expect(rig.store.suggestions().count == 5)
        #expect(rig.runner.status.lastStop == .limit)
        #expect(rig.store.lastRound != nil, "hitting the limit counts as a round")
        #expect(rig.runner.status.notesChecked == 2, "the note cut short stays unchecked")
        let unchecked = await unchecked(rig)
        #expect(unchecked == 1)
    }

    @Test func testModelFailureLeavesNoteUncheckedAndNoRoundMarked() async throws {
        let rig = try makeRig(notes: notes(2)) { title, _ in
            if title == "T1" { throw ModelDown() }
            return Self.facts(title, count: 1)
        }
        await rig.runner.runRound()

        #expect(rig.store.suggestions().count == 1)
        #expect(rig.store.lastRound == nil)
        #expect(rig.runner.status.lastStop == .modelFailed)
        #expect(rig.runner.status.notesChecked == 1)
        let unchecked = await unchecked(rig)
        #expect(unchecked == 1)
    }

    @Test func testNoFactsStillMarksTheNoteChecked() async throws {
        let rig = try makeRig(notes: notes(1)) { _, _ in "{\"memories\":[]}" }
        await rig.runner.runRound()
        #expect(rig.store.suggestions().count == 0)
        #expect(rig.runner.status.notesChecked == 1)
        #expect(rig.store.lastRound != nil)
    }

    @Test func testRivalSameDropsTheFact() async throws {
        let rival = MemoryNote(text: "Enjoys hiking.", category: .habit, source: "s")
        let rig = try makeRig(notes: notes(1), rivals: [rival]) { title, _ in
            title == nil ? "{\"decision\":\"same\"}" : Self.facts(title, count: 1)
        }
        await rig.runner.runRound()
        #expect(rig.store.suggestions().count == 0)
        #expect(rig.runner.status.notesChecked == 1)
    }

    @Test func testRivalChangedSetsUpdating() async throws {
        let rival = MemoryNote(text: "Enjoys walking.", category: .habit, source: "s")
        let rig = try makeRig(notes: notes(1), rivals: [rival]) { title, _ in
            title == nil ? "{\"decision\":\"changed\",\"id\":\"\(rival.id.uuidString)\"}" : Self.facts(title, count: 1)
        }
        await rig.runner.runRound()
        let list = rig.store.suggestions()
        #expect(list.count == 1)
        #expect((list.first?.updating) == rival.id)
    }

    @Test func testUnreadableReviewRejectsTheFact() async throws {
        let rival = MemoryNote(text: "Enjoys hiking.", category: .habit, source: "s")
        let rig = try makeRig(notes: notes(1), rivals: [rival]) { title, _ in
            title == nil ? "not json" : Self.facts(title, count: 1)
        }
        await rig.runner.runRound()
        #expect(rig.store.suggestions().count == 0)
    }

    @Test func testDeclinedFactIsNotAddedAgain() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title, count: 1) }
        await rig.runner.runRound()
        let first = try #require(rig.store.suggestions().first)
        try rig.store.decline(id: first.id)
        // The note changed since: it is checked again, but the declined fact stays out.
        try rig.store.markChecked(id: "n0", modified: Date(timeIntervalSinceReferenceDate: 1))
        await rig.runner.runRound()
        #expect(rig.store.suggestions().count == 0)
        // One note, checked twice: the count is notes, and it survives a restart.
        #expect(rig.runner.status.notesChecked == 1)
    }

    @Test func testSwitchOffBetweenNotesStopsTheRound() async throws {
        nonisolated(unsafe) let flags = try #require(defaults)
        let rig = try makeRig(notes: notes(3)) { _, _ in
            // The switch goes off while the first note is with the model.
            flags.set(false, forKey: "notes.facts.enabled")
            return "{\"memories\":[]}"
        }
        await rig.runner.runRound()
        #expect(rig.model.calls == 1)
        #expect(rig.runner.status.lastStop == .switchedOff)
        #expect(rig.store.lastRound == nil)
        #expect(rig.runner.status.notesChecked == 0)
    }

    @Test func testAwayStopsBeforeAnyModelCall() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title) }
        let away = NoteFactsRunner(preferences: rig.preferences, notes: rig.assistant, store: rig.store,
                                   memory: .init(isActive: { true }, notes: { [] }, rivals: { _ in [] }),
                                   client: rig.model, isOnBattery: { false }, isAway: { true })
        await away.runRound()
        #expect(rig.model.calls == 0)
        #expect(away.status.lastStop == .away)
    }

    @Test func testTickWaitsWhenSuggestionsAreWaiting() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title, count: 1) }
        await rig.runner.runRound()
        let calls = rig.model.calls
        // A fresh, never-run store would run, but one suggestion is now waiting.
        await rig.runner.tick()
        #expect(rig.model.calls == calls)
    }

    // MARK: Check All Notes

    @Test func testCheckAllGoesPastTheNoteAndSuggestionLimits() async throws {
        let rig = try makeRig(notes: manyNotes(25)) { title, _ in Self.manyFacts(title) }
        var announced = 0
        // A recent round and a battery would stop an automatic round: Check All ignores both.
        try rig.store.markRound(now: Date())
        let onBattery = NoteFactsRunner(preferences: rig.preferences, notes: rig.assistant, store: rig.store,
                                        memory: .init(isActive: { true }, notes: { [] }, rivals: { _ in [] }),
                                        client: rig.model, isOnBattery: { true }, isAway: { false })
        onBattery.onNewSuggestions = { announced += $0 }
        await onBattery.checkAllNotes()

        #expect(rig.model.calls == 25)
        #expect(rig.store.suggestions().count == 50)
        #expect(announced == 50)
        #expect(onBattery.status.lastStop == .completed)
        #expect(onBattery.status.notesChecked == 25)
        #expect(onBattery.status.progressNote == nil)
        #expect(onBattery.status.progressTotal == nil)
        let unchecked = await unchecked(rig)
        #expect(unchecked == 0)
    }

    @Test func testCheckAllMarksTheRoundOnlyWhenComplete() async throws {
        let rig = try makeRig(notes: notes(2)) { title, _ in
            if title == "T1" { throw ModelDown() }
            return Self.facts(title, count: 1)
        }
        await rig.runner.checkAllNotes()
        #expect(rig.store.lastRound == nil)
        #expect(rig.runner.status.lastStop == .modelFailed)
    }

    @Test func testCheckAllSwitchOffDoesNothing() async throws {
        let rig = try makeRig(notes: notes(2)) { title, _ in Self.facts(title) }
        rig.preferences.isNoteFactsEnabled = false
        await rig.runner.checkAllNotes()
        #expect(rig.model.calls == 0)
        #expect(rig.store.checkedNotes().count == 0)
    }

    @Test func testCheckAllSwitchOffMidRunStopsIt() async throws {
        nonisolated(unsafe) let flags = try #require(defaults)
        let rig = try makeRig(notes: notes(3)) { _, _ in
            flags.set(false, forKey: "notes.facts.enabled")
            return "{\"memories\":[]}"
        }
        await rig.runner.checkAllNotes()
        #expect(rig.model.calls == 1)
        #expect(rig.runner.status.lastStop == .switchedOff)
        #expect(rig.store.lastRound == nil)
    }

    @Test func testCheckAllStopsWhenAway() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title) }
        let away = NoteFactsRunner(preferences: rig.preferences, notes: rig.assistant, store: rig.store,
                                   memory: .init(isActive: { true }, notes: { [] }, rivals: { _ in [] }),
                                   client: rig.model, isOnBattery: { false }, isAway: { true })
        await away.checkAllNotes()
        #expect(rig.model.calls == 0)
        #expect(away.status.lastStop == .away)
    }

    @Test func testCheckAllResumesAfterAModelFailure() async throws {
        nonisolated(unsafe) var fail = true
        let rig = try makeRig(notes: manyNotes(3)) { title, _ in
            if title == "T1", fail { throw ModelDown() }
            return "{\"memories\":[]}"
        }
        await rig.runner.checkAllNotes()
        #expect(rig.runner.status.lastStop == .modelFailed)
        #expect(rig.store.checkedNotes().count == 1, "the rest stay unchecked")
        let left = await unchecked(rig)
        #expect(left == 2)

        fail = false
        await rig.runner.checkAllNotes()
        #expect(rig.runner.status.lastStop == .completed)
        #expect(rig.store.checkedNotes().count == 3)
        #expect(rig.store.lastRound != nil)
    }

    @Test func testCheckAllWillNotStartWithWaitingSuggestions() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title, count: 1) }
        await rig.runner.runRound()
        let calls = rig.model.calls
        try rig.store.markChecked(id: "n0", modified: Date(timeIntervalSinceReferenceDate: 1))
        await rig.runner.checkAllNotes()
        #expect(rig.model.calls == calls)
    }

    @Test func testCheckAllWillNotStartWhileARoundRuns() async throws {
        let rig = try makeRig(notes: notes(1)) { _, _ in "{\"memories\":[]}" }
        let runner = rig.runner
        let first = Task { @MainActor in await runner.runRound() }
        while !runner.isRunning { await Task.yield() }
        await runner.checkAllNotes()
        await first.value
        #expect(rig.model.calls == 1, "the second press must not start a second round")
    }

    @Test func testCurrentStatusWaitingDropsAfterDecline() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title, count: 1) }
        await rig.runner.runRound()
        #expect(rig.runner.currentStatus().waiting == 1)
        let first = try #require(rig.store.suggestions().first)
        try rig.store.decline(id: first.id)
        #expect(rig.runner.currentStatus().waiting == 0)
        #expect(rig.runner.currentStatus().notesChecked == 1)
    }

    @Test func testCurrentStatusDoesNotOpenTheStoreWhenOff() async throws {
        let rig = try makeRig(notes: notes(1)) { title, _ in Self.facts(title, count: 1) }
        await rig.runner.runRound()
        rig.runner.deleteStore()
        rig.preferences.isNoteFactsEnabled = false
        let file = root.appending(path: "Store/NoteFacts.sqlite")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = rig.runner.currentStatus()
        #expect(!FileManager.default.fileExists(atPath: file.path), "an off runner must not recreate the store")
    }

    @Test func testStatusLineShowsProgressAndWaitingHint() {
        var status = NoteFactsRunner.Status(notesChecked: 3, waiting: 2)
        #expect(NoteFactsRunner.statusLine(status).contains("Answer the waiting suggestions first."))
        status.progressNote = 12
        status.progressTotal = 138
        #expect(NoteFactsRunner.statusLine(status) == "Checking note 12 of 138…")
    }
}
