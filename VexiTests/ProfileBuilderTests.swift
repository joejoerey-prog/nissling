import Foundation
import Testing

struct ProfileBuilderTests {
    private func note(_ text: String, _ category: MemoryNote.Category = .fact, age: Double = 0,
                      evidence: String? = "said so", supersededBy: UUID? = nil) -> MemoryNote {
        let date = Date(timeIntervalSince1970: 1_800_000_000 - age)
        return MemoryNote(text: text, category: category, created: date, source: "s",
                          evidence: evidence, supersededBy: supersededBy)
    }

    @Test func testEmptyInput() {
        #expect(ProfileBuilder.build(from: []).isEmpty)
        #expect(ProfileBuilder.render([]) == "")
    }

    @Test func testCapHeld() {
        let notes = (0..<100).map { note("Fact number \($0) with some padding words", age: Double($0)) }
        let lines = ProfileBuilder.build(from: notes)
        #expect(!lines.isEmpty)
        #expect(lines.count < 100)
        #expect(lines.map { "- " + $0.text }.joined(separator: "\n").count <= ProfileBuilder.maxCharacters)
    }

    @Test func testNewestFirst() {
        let lines = ProfileBuilder.build(from: [note("Old", age: 100), note("New", age: 0), note("Mid", age: 50)])
        #expect(lines.map(\.text) == ["New", "Mid", "Old"])
    }

    @Test func testCategoriesFiltered() {
        let notes = [note("A", .fact), note("B", .person), note("C", .preference),
                     note("D", .project), note("E", .habit), note("F", .other)]
        #expect(Set(ProfileBuilder.build(from: notes).map(\.text)) == ["A", "B", "C"])
    }

    @Test func testSupersededSkipped() {
        #expect(ProfileBuilder.build(from: [note("Old", supersededBy: UUID())]).isEmpty)
    }

    @Test func testNilEvidenceAccepted() {
        #expect(ProfileBuilder.build(from: [note("A", evidence: nil)]).map(\.text) == ["A"])
    }

    @Test func testBlankEvidenceSkipped() {
        #expect(ProfileBuilder.build(from: [note("B", evidence: "  ")]).isEmpty)
    }

    @Test func testSecretSkipped() {
        let secret = "My password is hunter2 and key sk-abcdefghijklmnopqrstuvwxyz123456"
        #expect(SecretFilter.containsSecret(secret), "Test text must trip the filter")
        #expect(ProfileBuilder.build(from: [note(secret)]).isEmpty)
    }

    @Test func testDuplicatesRemoved() {
        let lines = ProfileBuilder.build(from: [note("Likes tea.", age: 0), note("likes TEA", age: 10)])
        #expect(lines.count == 1)
    }

    @Test func testDeterministic() {
        let notes = (0..<10).map { note("Fact \($0)", age: Double($0 % 3)) }
        #expect(ProfileBuilder.build(from: notes) == ProfileBuilder.build(from: notes))
        #expect(ProfileBuilder.build(from: notes) == ProfileBuilder.build(from: notes.reversed()))
    }

    @Test func testRenderParseRoundTrip() {
        let line = ProfileLine(text: "Lives in Leeds", noteID: UUID())
        let parsed = ProfileBuilder.parse(ProfileBuilder.render([line]))
        #expect((parsed?.text) == line.text)
        #expect((parsed?.noteID) == line.noteID)
        #expect(ProfileBuilder.parse("not a bullet") == nil)
        #expect((ProfileBuilder.parse("- plain edit")?.noteID) == nil)
    }
}
