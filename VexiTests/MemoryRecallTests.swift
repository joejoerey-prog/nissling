import Foundation
import Testing

struct MemoryRecallTests {
    private func note(_ text: String) -> MemoryNote {
        MemoryNote(text: text, category: .fact, source: "s")
    }

    @Test func testSearchTermsDropFillerWords() {
        #expect(MemoryRecall.searchTerms(in: "What do you know about my tea habits, Nissling?") == ["tea", "habits"])
        #expect(MemoryRecall.searchTerms(in: "Tea, TEA and tea!") == ["tea"])
        #expect(MemoryRecall.searchTerms(in: "\"quotes\" OR * NEAR(x)") == ["quotes", "near"], "Only plain words survive")
        #expect(MemoryRecall.searchTerms(in: (1...30).map { "word\($0)" }.joined(separator: " ")).count == MemoryRecall.maxSearchTerms)
    }

    @Test func testSearchHitsOnlyWhenMessageHadSearchTerms() {
        let a = note("A"), b = note("B"), c = note("C")
        #expect(MemoryRecall.select(searchHits: [c], recent: [a, b, c], hasSearchTerms: true).map(\.text) == ["C"])
    }

    @Test func testSearchTermsButNoHitsReturnsNothing() {
        let a = note("A"), b = note("B")
        #expect(MemoryRecall.select(searchHits: [], recent: [a, b], hasSearchTerms: true).isEmpty)
    }

    @Test func testNoSearchTermsFallsBackToRecentWithoutRepeats() {
        let a = note("A"), b = note("B")
        #expect(MemoryRecall.select(searchHits: [], recent: [a, b], hasSearchTerms: false).map(\.text) == ["A", "B"])
        #expect(MemoryRecall.searchTerms(in: "What do you know about me?").isEmpty)
    }

    @Test func testBudgetLimitsCountAndLength() {
        let many = (1...20).map { note("Fact \($0)") }
        #expect(MemoryRecall.select(searchHits: [], recent: many, hasSearchTerms: false).count == MemoryRecall.maxMemories)
        #expect(MemoryRecall.select(searchHits: many, recent: [], hasSearchTerms: true).count == MemoryRecall.maxMemories)
        let long = (1...5).map { _ in note(String(repeating: "x", count: 600)) }
        #expect(MemoryRecall.select(searchHits: [], recent: long, hasSearchTerms: false).count == 3)
    }

    @Test func testPromptSectionIsTruthful() {
        #expect(MemoryRecall.promptSection(for: ["Prefers tea."]) == (MemoryRecall.heading + "\n- Prefers tea."))
        #expect(MemoryRecall.promptSection(for: []).contains("Nothing relevant remembered yet."))
        #expect(MemoryRecall.heading.contains("never invent"))
    }
}
