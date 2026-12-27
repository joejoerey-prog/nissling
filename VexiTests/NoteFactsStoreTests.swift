import Foundation
import Testing

final class NoteFactsStoreTests {
    private var root: URL!
    private var file: URL { root.appending(path: "Store/NoteFacts.sqlite") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "NoteFactsStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func date(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    private func candidate(_ text: String, updating: UUID? = nil) -> MemoryExtractor.Candidate {
        MemoryExtractor.Candidate(text: text, category: .habit, evidence: "my words", updating: updating, isSensitive: true)
    }

    private func index(_ notes: [(String, Double)]) throws -> AppleNotesIndex {
        let index = try AppleNotesIndex(fileURL: root.appending(path: "Index/AppleNotesIndex.sqlite"))
        let list = notes.map { AppleNote(id: $0.0, title: "T\($0.0)", text: "text of \($0.0)", modified: date($0.1)) }
        try index.refresh(from: AppleNotesResult(notes: list, lockedSkipped: 0, deletedSkipped: 0, badData: 0))
        return index
    }

    @Test func testAddListAndReopen() throws {
        let updating = UUID()
        var store: NoteFactsStore? = try NoteFactsStore(fileURL: file)
        let added = try store?.add(candidate("Cycles to work.", updating: updating), noteID: "n1", noteTitle: "Plan", noteModified: date(5))
        #expect(added != nil)
        #expect((try store?.add(candidate("Plays chess."), noteID: "n2", noteTitle: "B", noteModified: date(6))) != nil)
        store = nil

        let reopened = try NoteFactsStore(fileURL: file)
        let list = reopened.suggestions()
        #expect(list.map(\.text) == ["Cycles to work.", "Plays chess."])
        #expect(list[0].id == (added?.id))
        #expect(list[0].updating == updating)
        #expect(list[0].category == .habit)
        #expect(list[0].evidence == "my words")
        #expect(list[0].isSensitive)
        #expect(list[0].noteID == "n1")
        #expect(list[0].noteTitle == "Plan")
        #expect(list[0].noteModified == date(5))
        #expect(list[1].updating == nil)

        try reopened.remove(id: list[0].id)
        #expect(reopened.suggestions().map(\.text) == ["Plays chess."])
    }

    @Test func testDuplicateWaitingFactDropped() throws {
        let store = try NoteFactsStore(fileURL: file)
        #expect(try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(1)) != nil)
        #expect(try store.add(candidate("cycles to WORK"), noteID: "b", noteTitle: "B", noteModified: date(2)) == nil)
        #expect(store.suggestions().count == 1)
    }

    @Test func testDeclinedNeverReturns() throws {
        let store = try NoteFactsStore(fileURL: file)
        let added = try #require(try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(1)))
        try store.decline(id: added.id)
        #expect(store.suggestions().isEmpty)
        // A changed note offering the same fact again.
        #expect(try store.add(candidate("Cycles to work!"), noteID: "a", noteTitle: "A", noteModified: date(9)) == nil)
        #expect(store.suggestions().isEmpty)
        let reopened = try NoteFactsStore(fileURL: file)
        #expect(try reopened.add(candidate("Cycles to work."), noteID: "z", noteTitle: "Z", noteModified: date(3)) == nil)
    }

    @Test func testAcceptedNeverReturns() throws {
        let store = try NoteFactsStore(fileURL: file)
        let added = try #require(try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(1)))
        try store.accept(id: added.id)
        #expect(store.suggestions().isEmpty)
        #expect(try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(9)) == nil)
        #expect(store.suggestions().isEmpty)
    }

    @Test func testCheckedFilteringByModifiedDate() throws {
        let notes = try index([("a", 10), ("b", 30), ("c", 20)])
        let store = try NoteFactsStore(fileURL: file)
        #expect(store.uncheckedNotes(from: notes, limit: 10).map(\.id) == ["b", "c", "a"])
        #expect(store.uncheckedNotes(from: notes, limit: 2).map(\.id) == ["b", "c"])
        try store.markChecked(id: "b", modified: date(30))
        try store.markChecked(id: "c", modified: date(20))
        #expect(store.uncheckedNotes(from: notes, limit: 10).map(\.id) == ["a"])
        // Note c is edited: it comes back.
        let changed = try index([("a", 10), ("b", 30), ("c", 40)])
        #expect(store.uncheckedNotes(from: changed, limit: 10).map(\.id) == ["c", "a"])
        // Checked state survives reopen.
        let reopened = try NoteFactsStore(fileURL: file)
        #expect(reopened.uncheckedNotes(from: changed, limit: 10).map(\.id) == ["c", "a"])
    }

    @Test func testUncheckedPagesPastCheckedNotes() throws {
        let many = (0..<(NoteFactsStore.pageSize + 5)).map { ("n\($0)", Double($0 + 1)) }
        let notes = try index(many)
        let store = try NoteFactsStore(fileURL: file)
        for (id, seconds) in many.suffix(NoteFactsStore.pageSize) { try store.markChecked(id: id, modified: date(seconds)) }
        #expect(store.uncheckedNotes(from: notes, limit: 3).count == 3)
    }

    @Test func testRoundTiming() throws {
        let store = try NoteFactsStore(fileURL: file)
        #expect(store.lastRound == nil)
        try store.markRound(now: Date(timeIntervalSince1970: 1_000))
        #expect(try NoteFactsStore(fileURL: file).lastRound == Date(timeIntervalSince1970: 1_000))
    }

    @Test(arguments: ["", "-wal", "-shm"])
    func testDeleteAllLeavesNoFiles(suffix: String) throws {
        let store = try NoteFactsStore(fileURL: file)
        try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(1))
        store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: file.path + suffix), Comment(rawValue: suffix))
    }

    @Test func testFileIsOwnerOnly() throws {
        let store = try NoteFactsStore(fileURL: file)
        try store.add(candidate("Cycles to work."), noteID: "a", noteTitle: "A", noteModified: date(1))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}
