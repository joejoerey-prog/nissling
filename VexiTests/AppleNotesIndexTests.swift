import Foundation
import SQLite3
import Testing

final class AppleNotesIndexTests {
    private var root: URL!
    private var file: URL { root.appending(path: "Index/AppleNotesIndex.sqlite") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "AppleNotesIndexTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func note(_ id: String, _ title: String, _ text: String, _ seconds: Double = 1000) -> AppleNote {
        AppleNote(id: id, title: title, text: text, modified: Date(timeIntervalSinceReferenceDate: seconds))
    }

    private func result(_ notes: [AppleNote], locked: Int = 0, deleted: Int = 0, unreadable: Int = 0) -> AppleNotesResult {
        AppleNotesResult(notes: notes, lockedSkipped: locked, deletedSkipped: deleted, badData: unreadable)
    }

    private func ids(_ index: AppleNotesIndex, _ words: [String]) -> [String] {
        index.search(words: words, limit: 10).map(\.id)
    }

    private func permissions(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? -1
    }

    // MARK: Refresh

    @Test func testRefreshAddsChangesRemovesAndLeavesUnchanged() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Boiler", "service in March"), note("b", "Starter", "feed the sourdough")]))
        #expect(index.counts.indexed == 2)
        #expect(ids(index, ["boiler"]) == ["a"])

        // a changes (new date, new text), b is unchanged, c is new.
        try index.refresh(from: result([note("a", "Boiler", "service in April", 2000), note("b", "Starter", "feed the sourdough"),
                                        note("c", "Garden", "plant beans")]))
        #expect(index.counts.indexed == 3)
        #expect(ids(index, ["april"]) == ["a"])
        #expect(ids(index, ["march"]) == [], "The old text is gone")
        #expect(ids(index, ["sourdough"]) == ["b"])
        #expect((index.search(words: ["april"], limit: 5).first?.modified) == Date(timeIntervalSinceReferenceDate: 2000))

        // b is gone from the result.
        try index.refresh(from: result([note("a", "Boiler", "service in April", 2000), note("c", "Garden", "plant beans")]))
        #expect(index.counts.indexed == 2)
        #expect(ids(index, ["sourdough"]) == [])
    }

    @Test func testUnchangedNoteIsLeftUntouched() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "One", "alpha text")]))
        // Same id and date but different text: treated as unchanged, so the old text stays.
        try index.refresh(from: result([note("a", "One", "beta text")]))
        #expect(ids(index, ["alpha"]) == ["a"])
        #expect(ids(index, ["beta"]) == [])
    }

    @Test func testSecretLinesAreRemovedAndTheNoteStaysSearchable() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Wifi", "router at home\nthe password is hunter2\nswordfish9\nkeep this line"),
                                        note("b", "Ideas", "paint the shed")]))
        #expect(index.counts.indexed == 2)
        #expect(index.counts.secretLinesRemoved == 1)
        #expect(index.counts.secretSkipped == 0)
        #expect(ids(index, ["router"]) == ["a"])
        #expect(ids(index, ["keep"]) == ["a"])
        let excerpt = try #require(index.search(words: ["router"], limit: 1).first).excerpt
        #expect(excerpt == "router at home\nkeep this line")
    }

    @Test(arguments: ["hunter2", "password", "swordfish9"])
    func testRemovedSecretWordsCannotBeSearched(word: String) throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Wifi", "router at home\nthe password is hunter2\nswordfish9\nkeep this line"),
                                        note("b", "Ideas", "paint the shed")]))
        #expect(ids(index, [word]) == [], Comment(rawValue: word))
    }

    @Test func testNoteThatStillTripsAfterRemovalIsLeftOutWhole() throws {
        let index = try AppleNotesIndex(fileURL: file)
        // Three lines make "one time code": no single line or pair trips, the whole text does.
        try index.refresh(from: result([note("a", "Codes", "one\ntime\ncode"), note("b", "Fine", "plain note")]))
        #expect(index.counts.indexed == 1)
        #expect(index.counts.secretSkipped == 1)
        #expect(index.counts.secretLinesRemoved == 0)
        #expect(ids(index, ["time"]) == [])
    }

    @Test func testTrippingTitleBecomesUntitled() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "my api key", "first line\nsecond line")]))
        let hit = try #require(index.search(words: ["second"], limit: 1).first)
        #expect(hit.title == "Untitled note")
        #expect(ids(index, ["api"]) == [])
        // The title repeats a removed first line: it must not bring it back.
        try index.refresh(from: result([note("b", "Password is hunter2", "Password is hunter2\nnext\nafter next")]))
        #expect(ids(index, ["hunter2"]) == [])
        #expect((index.search(words: ["after"], limit: 1).first?.title) == "Untitled note")
    }

    @Test func testIndexFromOldVersionIsRebuiltInFull() throws {
        do {
            let index = try AppleNotesIndex(fileURL: file)
            try index.refresh(from: result([note("a", "One", "alpha")]))
        }
        // Simulate an index built by the old code: a stale version and an uncleaned row.
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE stats SET value = 1 WHERE key = 'version'", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE notes SET text = 'alpha the password is hunter2'", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let index = try AppleNotesIndex(fileURL: file)
        #expect(ids(index, ["hunter2"]) == ["a"], "Old row is in place before the refresh")
        try index.refresh(from: result([note("a", "One", "alpha\nthe password is hunter2")]))
        #expect(ids(index, ["hunter2"]) == [])
        #expect(ids(index, ["alpha"]) == ["a"])
        #expect(index.counts.secretLinesRemoved == 1)
    }

    @Test func testRemovingSecretsRules() {
        func clean(_ text: String) -> String { AppleNotesIndex.removingSecrets(text).text }
        // Secret line and the next line go.
        #expect(clean("a\npassword\nhunter2\nb") == "a\nb")
        // A blank line between does not protect the next non-blank line.
        #expect(clean("a\npassword\n\nhunter2\nb") == "a\n\nb")
        // A phrase split over two lines.
        #expect(clean("a\naccount\nnumber\nb\nc") == "a\nb\nc")
        // A card number split over two lines.
        #expect(clean("a\n4111 1111\n1111 1111\nb\nc") == "a\nb\nc")
        // Several secrets.
        #expect(clean("one\nmy pin number\n1234\nmid\nthe passcode\n9999\nend") == "one\nmid\nend")
        // A secret on the last line has no next line to take.
        #expect(clean("a\npassword") == "a")
        // No secret: unchanged, removed false.
        let plain = "Boiler service\n\nin March\r\nthe end "
        #expect(AppleNotesIndex.removingSecrets(plain).text == plain)
        #expect(!AppleNotesIndex.removingSecrets(plain).removed)
        #expect(AppleNotesIndex.removingSecrets("password").removed)
    }

    @Test func testEmptyResultDoesNotWipeTheIndex() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Keep", "keep me")]))
        #expect { try index.refresh(from: result([], locked: 5)) } throws: { ($0 as? AppleNotesIndex.IndexError) == .wouldEmptyIndex }
        #expect(ids(index, ["keep"]) == ["a"])
        #expect(index.counts.lockedSkipped == 0, "Counts unchanged by the refused refresh")
        // An empty result into an empty index is fine.
        let fresh = try AppleNotesIndex(fileURL: root.appending(path: "other.sqlite"))
        #expect(throws: Never.self) { try fresh.refresh(from: result([], locked: 2)) }
        #expect(fresh.counts.lockedSkipped == 2)
    }

    @Test func testCountsSurviveReopen() throws {
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        do {
            let index = try AppleNotesIndex(fileURL: file)
            try index.refresh(from: result([note("a", "One", "text"), note("b", "Two", "one\ntime\ncode"), note("c", "Three", "the password is x")],
                                           locked: 3, deleted: 4, unreadable: 5), now: when)
        }
        let counts = try AppleNotesIndex(fileURL: file).counts
        #expect(counts == AppleNotesIndex.Counts(indexed: 2, secretLinesRemoved: 1, secretSkipped: 1, lockedSkipped: 3,
                                                      deletedSkipped: 4, unreadableSkipped: 5, badData: 5, lastRefresh: when))
    }

    @Test func testStatsKeysHoldTheUnreadableSplitAndNoText() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: AppleNotesResult(notes: [note("a", "One", "text")], emptyText: 1, badData: 2, noFolder: 3, noIdentifier: 4))
        #expect(index.counts.unreadableSkipped == 10)
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "SELECT key, value FROM stats", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var values: [String: Double] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            values[String(cString: sqlite3_column_text(statement, 0))] = sqlite3_column_double(statement, 1)
        }
        #expect([values["emptyText"], values["badData"], values["noFolder"], values["noIdentifier"], values["unreadable"]] == [1, 2, 3, 4, 10])
    }


    // MARK: Search

    @Test func testSearchIsBestMatchFirstAndRespectsLimit() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([
            note("weak", "Misc", "a long note about many things with one mention of boiler somewhere in the middle of it all"),
            note("strong", "Boiler boiler", "boiler"),
            note("none", "Other", "nothing relevant"),
        ]))
        #expect(ids(index, ["boiler"]) == ["strong", "weak"])
        #expect(index.search(words: ["boiler"], limit: 1).count == 1)
        #expect(Set(ids(index, ["boiler", "relevant"])) == ["strong", "weak", "none"], "Words are OR-joined")
    }

    @Test func testStemmingAndPrefix() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Bike", "I like cycling to work")]))
        #expect(ids(index, ["cycles"]) == ["a"])
        #expect(ids(index, ["cycl"]) == ["a"])
    }

    @Test(arguments: [["\""], ["\"hello\""], ["NEAR"], ["NEAR(a b)"], ["title:x"], ["a OR"], ["*"], ["("], [""], ["-"], []] as [[String]])
    func testOddCharactersDoNotThrow(words: [String]) throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Quote", "he said \"hello\" near the door")]))
        #expect(throws: Never.self, "\(words)") { index.search(words: words, limit: 5) }
    }

    @Test func testOddCharactersStillFindTheNote() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Quote", "he said \"hello\" near the door")]))
        #expect(ids(index, ["\"hello\""]) == ["a"])
        #expect(ids(index, ["NEAR"]) == ["a"], "NEAR is just a word")
        #expect(ids(index, ["nothingmatches"]) == [])
    }

    @Test func testExcerptOfShortNoteIsWholeNote() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "Short", "Just a short note about boilers.")]))
        #expect((index.search(words: ["boilers"], limit: 1).first?.excerpt) == "Just a short note about boilers.")
    }

    @Test func testExcerptIsBoundedAndCutOnWordBoundaries() throws {
        let filler = (0..<2000).map { "word\($0)" }.joined(separator: " ")
        let text = filler + " needle " + filler
        let excerpt = AppleNotesIndex.excerpt(of: text, around: ["needle"])
        #expect(excerpt.count <= AppleNotesIndex.excerptLength)
        #expect(excerpt.count > AppleNotesIndex.excerptLength - 40)
        #expect(excerpt.contains("needle"))
        let wholeWords = Set(text.split(separator: " ").map(String.init))
        for word in excerpt.split(separator: " ") { #expect(wholeWords.contains(String(word)), "Cut word: \(word)") }

        let head = AppleNotesIndex.excerpt(of: "needle " + filler, around: ["needle"])
        #expect(head.hasPrefix("needle"))
        let tail = AppleNotesIndex.excerpt(of: filler + " needle", around: ["needle"])
        #expect(tail.hasSuffix("needle"))
        // No literal match: starts at the top of the note.
        #expect(AppleNotesIndex.excerpt(of: filler, around: ["zzz"]).hasPrefix("word0 "))
    }

    // MARK: Delete and permissions

    @Test func testDeleteAllLeavesNoFilesAndCounts() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "One", "text")], locked: 2))
        index.deleteAll()
        #expect(index.search(words: ["text"], limit: 5) == [])
        #expect(try AppleNotesIndex(fileURL: file).counts == AppleNotesIndex.Counts(), "Saved counts are gone")
    }

    @Test(arguments: ["", "-wal", "-shm"])
    func testDeleteAllRemovesTheDatabaseFile(suffix: String) throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "One", "text")], locked: 2))
        index.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: file.path + suffix), Comment(rawValue: suffix))
    }

    @Test func testFileIsOwnerOnly() throws {
        let index = try AppleNotesIndex(fileURL: file)
        try index.refresh(from: result([note("a", "One", "text")]))
        #expect(try permissions(file) == 0o600)
    }
}
