import Foundation
import Testing

struct MemoryIndexTests {
    private let tea = MemoryNote(text: "Prefers tea to coffee.", category: .preference, source: "s")
    private let bike = MemoryNote(text: "Cycles to work most days.", category: .habit, source: "s")
    private let vexi = MemoryNote(text: "Building a desktop companion called Nissling.", category: .project, source: "s")

    private func makeIndex() throws -> MemoryIndex {
        let index = try MemoryIndex(fileURL: nil)
        try index.rebuild(with: [tea, bike, vexi])
        return index
    }

    @Test func testFindsMatchingMemories() throws {
        let index = try makeIndex()
        #expect(index.search(terms: ["tea"], limit: 8) == [tea.id])
        #expect(index.search(terms: ["companion"], limit: 8) == [vexi.id])
        #expect(Set(index.search(terms: ["tea", "work"], limit: 8)) == [tea.id, bike.id])
    }

    @Test func testRivalTermsFromEvidenceFindAnOlderOpposite() throws {
        let veg = MemoryNote(text: "Is vegetarian.", category: .preference, source: "s")
        let index = try MemoryIndex(fileURL: nil)
        try index.rebuild(with: [veg, tea])
        #expect(index.search(terms: MemoryRecall.searchTerms(in: "Eats fish"), limit: 5) == [], "Text alone misses it")
        let terms = MemoryRecall.searchTerms(in: "Eats fish I stopped being vegetarian last month and I eat fish again")
        #expect(index.search(terms: terms, limit: 5) == [veg.id])
    }

    @Test func testMatchesWordBeginningsAndStems() throws {
        let index = try makeIndex()
        #expect(index.search(terms: ["cycl"], limit: 8) == [bike.id], "Prefix match")
        #expect(index.search(terms: ["cycling"], limit: 8) == [bike.id], "Porter stemming")
    }

    @Test func testRespectsTheLimitAndEmptyQueries() throws {
        let index = try makeIndex()
        #expect(index.search(terms: ["tea", "work", "companion"], limit: 2).count == 2)
        #expect(index.search(terms: [], limit: 8) == [])
        #expect(index.search(terms: ["nothingmatches"], limit: 8) == [])
    }

    @Test func testRebuildReplacesTheContents() throws {
        let index = try makeIndex()
        try index.rebuild(with: [bike])
        #expect(index.search(terms: ["tea"], limit: 8) == [])
        #expect(index.search(terms: ["work"], limit: 8) == [bike.id])
    }

    @Test func testFileIndexPersistsAndRebuilds() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "VexiIndexTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "index.sqlite")
        do {
            let index = try MemoryIndex(fileURL: file)
            try index.rebuild(with: [tea])
        }
        let reopened = try MemoryIndex(fileURL: file)
        #expect(reopened.search(terms: ["tea"], limit: 8) == [tea.id])
    }
}
