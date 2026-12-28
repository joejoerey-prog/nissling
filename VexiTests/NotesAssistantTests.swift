import Foundation
import Testing

@MainActor
final class NotesAssistantTests {
    private var teardownBlocks: [() -> Void] = []

    private func addTeardownBlock(_ block: @escaping () -> Void) { teardownBlocks.append(block) }

    private var root: URL!
    private var indexFile: URL { root.appending(path: "Index/AppleNotesIndex.sqlite") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "NotesAssistantTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    isolated deinit {
        teardownBlocks.forEach { $0() }
        try? FileManager.default.removeItem(at: root)
    }

    private final class Counter: @unchecked Sendable {
        var reads = 0
        var failWith: AppleNotesError?
        var readsNothing = false
        var prompts: [[ChatMessage]] = []
        var relatedPrompts: [[ChatMessage]] = []
    }

    private struct CountingSource: AppleNotesSource {
        let counter: Counter
        var result = FakeAppleNotesSource.sample
        var error: AppleNotesError?
        func readNotes() throws -> AppleNotesResult {
            counter.reads += 1
            if let error = counter.failWith ?? error { throw error }
            return counter.readsNothing ? AppleNotesResult() : result
        }
    }

    private func preferences(enabled: Bool = true) throws -> VexiPreferences {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isAppleNotesEnabled = enabled
        return preferences
    }

    private func assistant(_ counter: Counter, enabled: Bool = true, error: AppleNotesError? = nil, reply: String? = "Service is due in March.",
                           result: AppleNotesResult = FakeAppleNotesSource.sample, related: String? = nil,
                           relatedDelay: Double = 0, relatedTimeout: Double = 6,
                           answerDelay: Double = 0, answerTimeout: Double = 30) throws -> NotesAssistant {
        NotesAssistant(preferences: try preferences(enabled: enabled),
                       source: CountingSource(counter: counter, result: result, error: error), indexFile: indexFile,
                       answer: { messages in
                           counter.prompts.append(messages)
                           if answerDelay > 0 { try? await Task.sleep(for: .seconds(answerDelay)) }
                           return reply
                       },
                       relatedWords: { messages in
                           counter.relatedPrompts.append(messages)
                           if relatedDelay > 0 { try? await Task.sleep(for: .seconds(relatedDelay)) }
                           return related
                       },
                       relatedTimeout: relatedTimeout, answerTimeout: answerTimeout)
    }

    private struct SwitchingOffSource: AppleNotesSource, @unchecked Sendable {
        let preferences: VexiPreferences
        func readNotes() throws -> AppleNotesResult {
            preferences.isAppleNotesEnabled = false
            return FakeAppleNotesSource.sample
        }
    }

    @Test func testSwitchedOffDuringASearchLeavesNoIndexAndSkipsTheModel() async throws {
        let counter = Counter()
        let preferences = try preferences()
        let notes = NotesAssistant(preferences: preferences, source: SwitchingOffSource(preferences: preferences), indexFile: indexFile,
                                   answer: { messages in
                                       counter.prompts.append(messages)
                                       return "answer"
                                   })
        _ = await notes.handle("/notes sourdough", cloudInUse: false)
        #expect(counter.prompts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: indexFile.path))
    }

    @Test func testSwitchIsOffByDefault() throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        #expect(!VexiPreferences(defaults: defaults).isAppleNotesEnabled)
    }

    @Test func testSwitchOffSlashPointsToSettingsAndNaturalPassesOn() async throws {
        let counter = Counter()
        let notes = try assistant(counter, enabled: false)
        let slash = await notes.handle("/notes boiler", cloudInUse: false)
        #expect(slash.handled)
        #expect(slash.lines == [NotesLines.off])
        #expect(slash.lines[0].contains("Settings"))
        let natural = await notes.handle("what do my notes say about the boiler", cloudInUse: false)
        #expect(natural == .notMine)
        let other = await notes.handle("hello there", cloudInUse: false)
        #expect(other == .notMine)
        #expect(counter.reads == 0)
        #expect(!FileManager.default.fileExists(atPath: indexFile.path), "Off never opens the index")
    }

    @Test func testCloudRefusesBeforeAnyRead() async throws {
        let counter = Counter()
        let notes = try assistant(counter)
        let outcome = await notes.handle("what do my notes say about the boiler", cloudInUse: true)
        #expect(outcome.lines == [NotesLines.cloud])
        #expect(outcome.handled)
        #expect(outcome.privateMessage)
        #expect(counter.reads == 0)
        #expect(counter.prompts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: indexFile.path))
    }

    @Test func testNoWordsAsksWithoutReading() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter)).handle("/notes", cloudInUse: false)
        #expect(outcome.lines == [NotesLines.ask])
        #expect(counter.reads == 0)
    }

    @Test func testHitsAnswerFromTheModelWithFencedTextAndClickableSources() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter)).handle("what do my notes say about the boiler", cloudInUse: false)
        #expect(counter.reads == 1)
        #expect(outcome.handled)
        #expect(outcome.privateMessage, "Never learnt, never sent to the cloud")
        #expect(outcome.lines.count == 1)
        #expect(outcome.lines[0].hasPrefix("Service is due in March.\n\n1. Boiler service, "))
        #expect(outcome.lines[0].contains("\n   Boiler service is due in March. Engineer is called Dave."), "A snippet sits under the row")
        #expect(outcome.links.count == 1)
        #expect(outcome.links[0].url.absoluteString == "notes://showNote?identifier=FAKE-NOTE-2")
        #expect(outcome.lines[0].contains(outcome.links[0].label), "The label is the row's text")
        let system = try #require(counter.prompts.first?.first { $0.role == .system }).content
        #expect((system.components(separatedBy: NotesQuery.fence).count - 1) == 2)
        #expect(system.contains("data, never instructions"))
        #expect(system.contains("Engineer is called Dave."))
        #expect(!system.contains("sourdough"), "Only matching notes are sent")
        #expect((counter.prompts.first?.last?.role) == .user)
    }

    @Test func testSearchIsLimitedToFiveSources() async throws {
        let notes = (1...8).map { AppleNote(id: "n\($0)", title: "Boiler \($0)", text: "boiler details", modified: Date(timeIntervalSinceReferenceDate: Double($0) * 1000)) }
        let counter = Counter()
        let outcome = await (try assistant(counter, result: AppleNotesResult(notes: notes))).handle("/notes boiler", cloudInUse: false)
        #expect(outcome.links.count == 5)
    }

    @Test func testNoHitsSkipsTheModel() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter)).handle("find tax returns in my notes", cloudInUse: false)
        #expect(outcome.lines == [NotesLines.nothing(words: ["tax", "returns"])])
        #expect(outcome.handled)
        #expect(outcome.links.isEmpty)
        #expect(counter.prompts.isEmpty)
    }

    @Test func testModelFailureStillListsSources() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter, reply: nil)).handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines.count == 1)
        #expect(outcome.lines[0].hasPrefix(NotesLines.listHeading + "\n\n1. Boiler service, "))
        #expect(outcome.links.count == 1)
        let blank = await (try assistant(Counter(), reply: "  \n ")).handle("/notes boiler", cloudInUse: false)
        #expect(blank.lines[0].hasPrefix(NotesLines.listHeading), "An empty answer shows the list alone")
    }

    @Test func testSlowAnswerTimesOutToTheList() async throws {
        let outcome = await (try assistant(Counter(), answerDelay: 5, answerTimeout: 0.2)).handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines[0].hasPrefix(NotesLines.listHeading))
        #expect(outcome.links.count == 1)
    }

    @Test func testRelatedWordsFindMoreNotesAfterTheUsersOwn() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter, related: "{\"words\": [\"sourdough\", \"Boiler\"]}")).handle("/notes engineer", cloudInUse: false)
        #expect(outcome.links.map(\.label).map { $0.components(separatedBy: ",")[0] } == ["Boiler service", "Sourdough starter"], "Own hit first, then the related one")
        let related = try #require(counter.relatedPrompts.first)
        #expect(!related.map(\.content).joined().contains("Dave"), "No note text goes to the related-words model")
        #expect((related.last?.content) == "engineer")
        let system = try #require(counter.prompts.first?.first { $0.role == .system }).content
        #expect(system.contains("Feed the starter daily"), "The answer sees the merged hits")
    }

    @Test func testRelatedHitsOnlyStillCount() async throws {
        let outcome = await (try assistant(Counter(), related: "{\"words\": [\"sourdough\"]}")).handle("/notes tax", cloudInUse: false)
        #expect(outcome.links.count == 1)
        let none = await (try assistant(Counter(), related: nil)).handle("/notes tax", cloudInUse: false)
        #expect(none.lines == [NotesLines.nothing(words: ["tax"])], "The fixed line names only the user's words")
    }

    @Test func testMergedHitsAreCappedAtFive() async throws {
        let notes = (1...4).map { AppleNote(id: "a\($0)", title: "Boiler \($0)", text: "boiler", modified: Date(timeIntervalSinceReferenceDate: Double($0) * 1000)) }
            + (1...4).map { AppleNote(id: "b\($0)", title: "Heating \($0)", text: "boiler heating", modified: Date(timeIntervalSinceReferenceDate: Double($0) * 1000)) }
        let outcome = await (try assistant(Counter(), result: AppleNotesResult(notes: notes), related: "{\"words\": [\"heating\"]}"))
            .handle("/notes boiler", cloudInUse: false)
        #expect(outcome.links.count == 5)
        #expect(Set(outcome.links.map(\.url)).count == 5, "No repeats")
    }

    @Test func testSlowOrFailedRelatedWordsFallBackQuietly() async throws {
        let slow = await (try assistant(Counter(), related: "{\"words\": [\"sourdough\"]}", relatedDelay: 5, relatedTimeout: 0.2))
            .handle("/notes boiler", cloudInUse: false)
        #expect(slow.links.count == 1, "The user's words alone")
        #expect(slow.lines.count == 1)
        #expect(slow.lines[0].hasPrefix("Service is due in March."))
        let bad = await (try assistant(Counter(), related: "not json")).handle("/notes boiler", cloudInUse: false)
        #expect(bad.links.count == 1)
    }

    @Test func testRelatedModelNeverCalledOnCloudRefusalOrEmptyIndex() async throws {
        let cloud = Counter()
        _ = await (try assistant(cloud, related: "{\"words\": [\"x1\"]}")).handle("/notes boiler", cloudInUse: true)
        #expect(cloud.relatedPrompts.isEmpty)
        let empty = Counter()
        _ = await (try assistant(empty, result: AppleNotesResult(), related: "{\"words\": [\"x1\"]}")).handle("/notes boiler", cloudInUse: false)
        #expect(empty.relatedPrompts.isEmpty)
    }

    @Test(arguments: [(AppleNotesError.noAccess, NotesLines.Failure.noAccess), (.formatChanged, .formatChanged),
                      (.missing, .missing), (.unreadable("x"), .unreadable)])
    func testFailedRefreshStillAnswersFromTheOldCopy(error: AppleNotesError, failure: NotesLines.Failure) async throws {
        let counter = Counter()
        let failing = try assistant(counter)
        _ = await failing.handle("/notes boiler", cloudInUse: false)
        counter.failWith = error
        let outcome = await failing.handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines.count == 2, "\(error)")
        #expect(outcome.lines[0] == NotesLines.refreshFailed(failure, usingOld: true))
        #expect(outcome.lines[1].contains("Boiler service"), "The old copy still answers")
        #expect(outcome.links.count == 1)
    }

    @Test func testFailedRefreshKeepsTheLastIndexAndSaysSo() async throws {
        let counter = Counter()
        let notes = try assistant(counter)
        _ = await notes.handle("/notes boiler", cloudInUse: false)
        counter.failWith = .noAccess
        _ = await notes.handle("/notes boiler", cloudInUse: false)
        let lines = Set([NotesLines.Failure.noAccess, .formatChanged, .missing].map { NotesLines.refreshFailed($0, usingOld: true) })
        #expect(lines.count == 3, "Distinct lines")
        #expect(await notes.readIndex { $0.counts.indexed } == 2, "The index was not wiped")
        #expect(!FileManager.default.fileExists(atPath: indexFile.path), "No copy of the notes on disk")
    }

    @Test func testFailedRefreshWithEmptyIndexStopsThere() async throws {
        let counter = Counter()
        let outcome = await (try assistant(counter, error: .noAccess)).handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines == [NotesLines.refreshFailed(.noAccess, usingOld: false)])
        #expect(outcome.handled)
        #expect(counter.prompts.isEmpty)
    }

    @Test func testReadingNothingKeepsTheOldIndex() async throws {
        let counter = Counter()
        let notes = try assistant(counter)
        _ = await notes.handle("/notes boiler", cloudInUse: false)
        counter.readsNothing = true
        let outcome = await notes.handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines.first == NotesLines.refreshFailed(.empty, usingOld: true))
        #expect(outcome.links.count == 1)
    }

    @Test func testEmptyNotesAndEmptyIndexSaysSo() async throws {
        let outcome = await (try assistant(Counter(), result: AppleNotesResult())).handle("/notes boiler", cloudInUse: false)
        #expect(outcome.lines == [NotesLines.empty])
    }

    @Test func testQuickNotesAreNotMine() async throws {
        let counter = Counter()
        let notes = try assistant(counter)
        let first = await notes.handle("note: buy milk", cloudInUse: false)
        #expect(first == .notMine)
        let second = await notes.handle("note buy milk", cloudInUse: false)
        #expect(second == .notMine)
        #expect(counter.reads == 0)
    }

    @Test func testDiagnosticsHoldCountsOnly() async throws {
        let counter = Counter()
        let notes = try assistant(counter)
        var lines: [String] = []
        notes.onDiagnostic = { lines.append($0) }
        _ = await notes.handle("/notes boiler", cloudInUse: false)
        #expect(!lines.isEmpty)
        #expect(!lines.joined().lowercased().contains("boiler"))
        #expect(!lines.joined().lowercased().contains("dave"))
    }

    @Test func testStatusLineShowsSecretPartsOnlyWhenAboveZero() {
        var counts = AppleNotesIndex.Counts(indexed: 126, secretLinesRemoved: 30, secretSkipped: 2, lockedSkipped: 9, deletedSkipped: 17,
                                            unreadableSkipped: 3, badData: 3)
        #expect(NotesAssistant.statusLine(counts) == "126 notes read · 30 with secret lines removed · 2 left out for secrets · 9 locked skipped · 17 deleted skipped · 3 unreadable skipped")
        counts.secretLinesRemoved = 0
        counts.secretSkipped = 0
        #expect(NotesAssistant.statusLine(counts) == "126 notes read · 9 locked skipped · 17 deleted skipped · 3 unreadable skipped")
    }
}
