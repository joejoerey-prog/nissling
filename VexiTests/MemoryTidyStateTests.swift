import Foundation
import Testing

// Milestone 20b stage 2, step 2: the tidy state, the Lint.md text and the two files.
final class MemoryTidyStateTests {
    private let base = 1_800_000_000.0
    private let utc = TimeZone(identifier: "UTC")!

    private func note(_ text: String, age: Double = 0, supersededBy: UUID? = nil) -> MemoryNote {
        let date = Date(timeIntervalSince1970: base - age)
        return MemoryNote(text: text, category: .fact, created: date, source: "s", evidence: "said so", supersededBy: supersededBy)
    }

    private var folder: URL!

    init() {
        folder = FileManager.default.temporaryDirectory.appending(path: "VexiTidyState-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Judged pairs

    @Test func testAJudgedPairIsSkippedOnTheNextRun() {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        let all = [a, b]
        var state = MemoryTidyState()
        let first = MemoryTidy.candidatePairs(notes: all, judged: state.judgedPairs, limit: 10, neighbours: { _ in all })
        #expect(first.count == 1)
        first.forEach { state.markJudged($0) }
        #expect(state.isJudged(first[0]))
        #expect(MemoryTidy.candidatePairs(notes: all, judged: state.judgedPairs, limit: 10, neighbours: { _ in all }).isEmpty)
    }

    @Test(arguments: [(true, false), (false, true)])
    func testAChangedStampOnEitherNoteMakesThePairEligibleAgain(changedA: Bool, changedB: Bool) {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.markJudged(MemoryTidy.Pair(newer: a, older: b))
        var x = a, y = b
        if changedA { x.updated = x.updated.addingTimeInterval(60) }
        if changedB { y.updated = y.updated.addingTimeInterval(60) }
        let all = [x, y]
        let pairs = MemoryTidy.candidatePairs(notes: all, judged: state.judgedPairs, limit: 10, neighbours: { _ in all })
        #expect(pairs.count == 1, "changed a: \(changedA), changed b: \(changedB)")
    }

    @Test func testPairKeysKeepTheStepOneFormat() {
        let a = note("One fact about the user here.", age: 0), b = note("Another fact about the user here.", age: 10)
        let expected = [a, b].map { "\($0.id.uuidString)@\(Int($0.updated.timeIntervalSince1970))" }.sorted().joined(separator: "|")
        #expect(MemoryTidy.Pair(newer: a, older: b).key == expected)
        var state = MemoryTidyState()
        state.markJudged(MemoryTidy.Pair(newer: a, older: b))
        #expect(state.judgedPairs == [expected])
    }

    @Test func testRevalidateDropsJudgedKeysForGoneOrEditedNotes() {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.markJudged(MemoryTidy.Pair(newer: a, older: b))
        state.revalidate(notes: [a, b])
        #expect(state.judgedPairs.count == 1)
        var edited = b
        edited.updated = edited.updated.addingTimeInterval(1)
        state.revalidate(notes: [a, edited])
        #expect(state.judgedPairs.isEmpty)
    }

    // MARK: Persistence

    @Test func testStateSurvivesASaveAndReload() throws {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.lastRun = Date(timeIntervalSince1970: base)
        state.markJudged(MemoryTidy.Pair(newer: a, older: b))
        state.add(.init(type: .contradiction, ids: [a.id, b.id]), notes: [a, b], found: Date(timeIntervalSince1970: base))
        let store = MemoryTidyStateStore(vexiFolder: folder)
        #expect(try store.save(state))
        #expect(store.load() == state)
        #expect((store.stateURL?.lastPathComponent) == ".tidy-state.json")
    }

    @Test func testMissingOrDamagedFileReadsAsAFreshState() throws {
        let store = MemoryTidyStateStore(vexiFolder: folder)
        #expect(store.load() == MemoryTidyState())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: try #require(store.stateURL))
        #expect(store.load() == MemoryTidyState())
    }

    @Test func testNothingIsWrittenWithoutAMemoryFolder() throws {
        let store = MemoryTidyStateStore(vexiFolder: nil)
        #expect(!(try store.save(MemoryTidyState())))
        #expect(!(try store.writeLint("x")))
        #expect(store.load() == MemoryTidyState())
        #expect(store.stateURL == nil)
        #expect(store.lintURL == nil)
    }

    @Test func testTheStateFileHoldsNoNoteText() throws {
        let a = note("Distinctive words about a zebra collection.", age: 0), b = note("Another zebra remark entirely different.", age: 10)
        var state = MemoryTidyState()
        state.markJudged(MemoryTidy.Pair(newer: a, older: b))
        state.add(.init(type: .possibleDuplicate, ids: [a.id, b.id]), notes: [a, b], found: .now)
        let store = MemoryTidyStateStore(vexiFolder: folder)
        try store.save(state)
        let text = try String(contentsOf: try #require(store.stateURL), encoding: .utf8)
        #expect(!text.lowercased().contains("zebra"))
    }

    // MARK: Findings and Lint.md

    @Test func testFindingsSurviveARunThatChecksNoPairs() {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.add(.init(type: .contradiction, ids: [a.id, b.id]), notes: [a, b], found: Date(timeIntervalSince1970: base))
        // A later run with no new pairs and unchanged notes still revalidates against the same notes.
        state.revalidate(notes: [a, b])
        #expect(state.openFindings.count == 1)
        let names = [a.id: "A.md", b.id: "B.md"]
        #expect(state.lintDocument(fileNames: names, timeZone: utc).contains("A.md vs B.md | contradiction"))
    }

    @Test func testAFindingDropsWhenANoteIsEditedMergedOrRemoved() {
        // `a` is really thin (10 characters), because a stored thin finding is now checked against the rule.
        let a = note("Works home", age: 0), b = note("Works in the office on Fridays.", age: 10)
        #expect(MemoryTidy.isThin(a))
        var state = MemoryTidyState()
        state.add(.init(type: .contradiction, ids: [a.id, b.id]), notes: [a, b], found: .now)
        state.add(.init(type: .thinNote, ids: [a.id]), notes: [a, b], found: .now)
        #expect(state.openFindings.count == 2)

        var edited = b
        edited.updated = edited.updated.addingTimeInterval(5)
        var s1 = state; s1.revalidate(notes: [a, edited])
        #expect(s1.openFindings.map(\.type) == ["thin note"], "the edit settles the contradiction only")

        var s2 = state; s2.revalidate(notes: [a])
        #expect(s2.openFindings.map(\.type) == ["thin note"], "a removed note settles the pair")

        var s3 = state; s3.revalidate(notes: [note("x", supersededBy: UUID()), b])
        #expect(s3.openFindings.isEmpty, "a merged (replaced) note drops every finding about it")
    }

    // The thin rule changed on 28/11/2026 (4 words to 2). A thin finding stored under the old rule is
    // dropped when its note is not thin now, and kept when it still is, with no edit to either note.
    @Test func testAStoredThinFindingIsDroppedWhenTheNoteIsNoLongerThinAndKeptWhenItStillIs() {
        let notThin = note("Born in Norwich", age: 0), stillThin = note("Likes tea", age: 10)
        #expect(!MemoryTidy.isThin(notThin))
        #expect(MemoryTidy.isThin(stillThin))
        var state = MemoryTidyState()
        state.add(.init(type: .thinNote, ids: [notThin.id]), notes: [notThin, stillThin], found: .now)
        state.add(.init(type: .thinNote, ids: [stillThin.id]), notes: [notThin, stillThin], found: .now)
        #expect(state.openFindings.count == 2)
        state.revalidate(notes: [notThin, stillThin])
        #expect(state.openFindings.map(\.ids) == [[stillThin.id]], "only the note that is still thin keeps its finding")
        let lint = state.lintDocument(fileNames: [notThin.id: "Born in Norwich.md", stillThin.id: "Likes tea.md"], timeZone: utc)
        #expect(!lint.contains("Born in Norwich"))
        #expect(lint.contains("| Likes tea.md | thin note"))
    }

    @Test func testAddingTheSameFindingTwiceKeepsOneWithTheFirstDate() {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.add(.init(type: .contradiction, ids: [a.id, b.id]), notes: [a, b], found: Date(timeIntervalSince1970: base))
        state.add(.init(type: .contradiction, ids: [b.id, a.id]), notes: [a, b], found: Date(timeIntervalSince1970: base + 86_400))
        #expect(state.openFindings.count == 1)
        #expect(state.openFindings[0].found == Date(timeIntervalSince1970: base))
    }

    @Test func testAddRefusesAFindingAboutAnUnknownNote() {
        let a = note("Works from home on Fridays.")
        var state = MemoryTidyState()
        let ok1 = !state.add(.init(type: .contradiction, ids: [a.id, UUID()]), notes: [a], found: .now)
        #expect(ok1)
        #expect(state.openFindings.isEmpty)
    }

    @Test func testLintDocumentListsNewestFirstAndSkipsUnknownFiles() {
        let a = note("Works from home on Fridays.", age: 0), b = note("Works in the office on Fridays.", age: 10)
        var state = MemoryTidyState()
        state.add(.init(type: .thinNote, ids: [b.id]), notes: [a, b], found: Date(timeIntervalSince1970: base - 86_400))
        state.add(.init(type: .thinNote, ids: [a.id]), notes: [a, b], found: Date(timeIntervalSince1970: base))
        let both = state.lintDocument(fileNames: [a.id: "A.md", b.id: "B.md"], timeZone: utc).components(separatedBy: "\n")
        #expect(both[0] == MemoryTidy.lintHeader)
        #expect(both[1].hasSuffix("| A.md | thin note"))
        #expect(both[2].hasSuffix("| B.md | thin note"))
        let onlyA = state.lintDocument(fileNames: [a.id: "A.md"], timeZone: utc)
        #expect(!onlyA.contains("B.md"))
    }

    @Test func testLintIsReplacedWholeAndAtomically() throws {
        let store = MemoryTidyStateStore(vexiFolder: folder)
        #expect(try store.writeLint("first\n"))
        #expect(try store.writeLint("second\n"))
        let url = try #require(store.lintURL)
        #expect(try String(contentsOf: url, encoding: .utf8) == "second\n")
        #expect(url.lastPathComponent == "Lint.md")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["Lint.md"], "no temporary file is left behind")
    }
}

// Merging notes never lowers the count of notes on disk: every note is in Memories or Memories/Old.
extension VexiTestMemoryFolder {
@MainActor
final class MemoryTidyNeverDeletesTests {
    private var defaults: UserDefaults!
    private let suiteName = "VexiMemoryTidyNeverDeletes-\(UUID().uuidString)"

    private var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }

    init() {
        defaults = UserDefaults(suiteName: suiteName)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: testRoot)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func count(_ folder: String) -> Int {
        let url = testRoot.appending(path: "Nissling/Memories/\(folder)", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasSuffix(".md") }.count
    }

    @Test func testMergingExactDuplicatesKeepsEveryNoteOnDisk() throws {
        let store = MemoryStore(preferences: VexiPreferences(defaults: defaults), arguments: [
            MemoryStore.testFolderArgument, VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
        ])
        for text in ["Likes strong tea.", "Likes strong tea!", "likes strong tea", "Lives in a flat in Glasgow."] {
            let candidate = MemoryExtractor.Candidate(text: text, category: .fact, evidence: text, updating: nil, isSensitive: false)
            #expect(store.save(candidate) != nil)
        }
        let before = count("") + count("Old")
        #expect(before == 4)
        for group in MemoryTidy.exactDuplicates(in: store.notes) {
            for old in group.replaced { #expect(store.merge(old.id, into: group.keep.id)) }
        }
        #expect((count("") + count("Old")) == before)
        #expect(count("Old") == 2)
        #expect(store.notes.count == 2)
        #expect(MemoryTidy.exactDuplicates(in: store.notes).isEmpty, "a second pass changes nothing")
    }
}
}
