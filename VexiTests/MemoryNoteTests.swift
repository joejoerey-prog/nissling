import Foundation
import Testing

struct MemoryNoteTests {
    private let created = Date(timeIntervalSince1970: 1_792_500_000)

    @Test func testNoteSurvivesWritingAndReading() throws {
        let note = MemoryNote(text: "Prefers British spelling.", category: .preference, created: created,
                              source: "chat on 21 October 2026")
        let parsed = try #require(MemoryNote.parse(note.markdown()))
        #expect(parsed == note)
        #expect(note.markdown().hasPrefix("---\ntype: vexi-memory\n"))
    }

    @Test func testUsersEditsAreRead() throws {
        let markdown = """
        ---
        type: "vexi-memory"
        id: 3F2A9C1E-1111-2222-3333-444455556666
        category: Habit
        created: 2026-10-21T14:03:00Z
        tags: [extra, added in Obsidian]
        ---

        Runs most mornings
        before work.

        """
        let note = try #require(MemoryNote.parse(markdown))
        #expect(note.text == "Runs most mornings before work.")
        #expect(note.category == .habit)
        #expect(note.updated == note.created, "A missing updated date falls back to created")
    }

    @Test func testNonMemoriesAreIgnored() {
        #expect(MemoryNote.parse("Just a note with no front matter.") == nil)
        #expect(MemoryNote.parse("---\ntype: journal\nid: \(UUID().uuidString)\n---\nToday.") == nil)
        #expect(MemoryNote.parse("---\ntype: vexi-memory\nid: not-a-uuid\n---\nText.") == nil)
        #expect(MemoryNote.parse("---\ntype: vexi-memory\nid: \(UUID().uuidString)\n---\n   \n") == nil)
        #expect(MemoryNote.parse("---\ntype: vexi-memory\nid: \(UUID().uuidString)\nNo closing line.") == nil)
    }

    @Test func testUnknownCategoryBecomesOther() throws {
        let note = try #require(MemoryNote.parse("---\ntype: vexi-memory\nid: \(UUID().uuidString)\ncategory: hobby\n---\nPlays chess."))
        #expect(note.category == .other)
    }

    @Test func testNoteWithoutNewFieldsIsUnchanged() throws {
        let note = MemoryNote(text: "Prefers tea.", category: .preference, created: created, source: "chat")
        #expect(!note.markdown().contains("evidence:"))
        #expect(!note.markdown().contains("superseded_by:"))
        let parsed = try #require(MemoryNote.parse(note.markdown()))
        #expect(parsed.evidence == nil)
        #expect(parsed.supersededBy == nil)
        #expect(parsed.markdown() == note.markdown())
    }

    @Test func testEvidenceAndSupersededBySurviveWritingAndReading() throws {
        let newer = UUID()
        let words = "I said \"call me Joe\": path C:\\temp\\new, not 'Joseph'"
        let note = MemoryNote(text: "Likes to be called Joe.", category: .preference, created: created,
                              source: "chat", evidence: words, supersededBy: newer)
        let parsed = try #require(MemoryNote.parse(note.markdown()))
        #expect(parsed.evidence == words)
        #expect(parsed.supersededBy == newer)
        #expect(parsed == note)
    }

    @Test func testEvidenceNewlinesAreFlattenedAndBackslashEndsSurvive() throws {
        let note = MemoryNote(text: "Fact.", category: .fact, created: created, source: "chat",
                              evidence: "line one\nline two\\")
        let parsed = try #require(MemoryNote.parse(note.markdown()))
        #expect(parsed.evidence == "line one line two\\")
    }

    @Test func testInvalidSupersededByIsNil() throws {
        let note = try #require(MemoryNote.parse("---\ntype: vexi-memory\nid: \(UUID().uuidString)\nsuperseded_by: nope\n---\nText."))
        #expect(note.supersededBy == nil)
    }

    @Test func testFileNamesAreReadableSafeAndUnique() {
        #expect(MemoryNote.fileName(for: "Prefers British spelling.", existing: []) == "Prefers British spelling.md")
        #expect(MemoryNote.fileName(for: "Uses a/b testing: daily?", existing: []) == "Uses a b testing daily.md")
        #expect(MemoryNote.fileName(for: "Prefers tea", existing: ["prefers TEA.md"]) == "Prefers tea 2.md")
        #expect(MemoryNote.fileName(for: "Prefers tea", existing: ["Prefers tea.md", "Prefers tea 2.md"]) == "Prefers tea 3.md")
        #expect(MemoryNote.fileName(for: "...", existing: []) == "Memory.md")
        #expect(MemoryNote.fileName(for: String(repeating: "word ", count: 40), existing: []).count <= 63)
    }

    @Test func testSourceNamesTheChatDate() {
        let date = Date(timeIntervalSince1970: 1_792_584_000)  // 21 October 2026
        #expect(MemoryNote.source(for: date) == "chat on 21 October 2026")
    }
}
