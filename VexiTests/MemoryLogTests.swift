import Foundation
import Testing

final class MemoryLogTests {
    private var folder: URL!
    private var logURL: URL!
    private let stamp = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "VexiMemoryLogTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        logURL = folder.appending(path: "Nissling/Log.md")
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
        folder = nil
        logURL = nil
    }

    private func makeLog() -> MemoryLog {
        let fixed = stamp
        return MemoryLog(fileURL: logURL, now: { fixed })
    }

    @Test func testAppendAndReadBack() throws {
        let log = makeLog()
        try log.append(summary: "Saved fact: likes tea", before: nil)

        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect(text.hasPrefix("# Nissling log"))
        #expect(text.contains(" — Saved fact: likes tea <!-- id:"))

        let entries = log.entries()
        #expect(entries.count == 1)
        #expect((entries.first?.summary) == "Saved fact: likes tea")
        #expect((entries.first?.date) == stamp)
        #expect((entries.first?.before) == nil)
    }

    @Test func testBeforeTextRoundTripsWithBackticksAndFenceLines() throws {
        let log = makeLog()
        let before = "Lives in `Leeds`.\n~~~~\n  ~~~~ indented\n ~~~~\n- not an entry <!-- id:00000000-0000-0000-0000-000000000000 -->\n\nLast line"
        try log.append(summary: "Edited note", before: before)
        try log.append(summary: "After it", before: nil)

        let entries = log.entries()
        #expect(entries.count == 2)
        #expect(entries[0].before == before)
        #expect(entries[1].summary == "After it")
        #expect(entries[1].before == nil)
    }

    @Test func testSummaryIsOneLineAndCapped() throws {
        let log = makeLog()
        try log.append(summary: "one\ntwo\nthree", before: nil)
        try log.append(summary: String(repeating: "a", count: 250), before: nil)

        let entries = log.entries()
        #expect(entries[0].summary == "one two three")
        #expect(entries[1].summary.count == 200)
    }

    @Test func testUnknownLinesAreIgnored() throws {
        let id = "11111111-2222-3333-4444-555555555555"
        let text = """
        # Nissling log

        some note a person wrote
        - not a real entry
        - nope — bad date <!-- id:\(id) -->
        - 2027-01-15T08:00:00.000Z — Kept <!-- id:\(id) -->
        - 2027-01-15T08:00:00.000Z — no id here
        random line

        """
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: logURL)

        let entries = makeLog().entries()
        #expect(entries.count == 1)
        #expect((entries.first?.summary) == "Kept")
        #expect((entries.first?.id) == UUID(uuidString: id))
    }

    @Test func testLastEntryWithBeforePicksNewestWithBefore() throws {
        let log = makeLog()
        #expect(log.lastEntryWithBefore() == nil)

        try log.append(summary: "first", before: "old one")
        try log.append(summary: "second", before: nil)
        try log.append(summary: "third", before: "old three")
        try log.append(summary: "fourth", before: nil)

        let last = log.lastEntryWithBefore()
        #expect((last?.summary) == "third")
        #expect((last?.before) == "old three")
    }

    @Test func testMissingFileGivesEmptyEntries() {
        let log = makeLog()
        #expect(!FileManager.default.fileExists(atPath: logURL.path))
        #expect(log.entries() == [])
        #expect(log.lastEntryWithBefore() == nil)
    }

    @Test func testTwoAppendsKeepBoth() throws {
        let log = makeLog()
        try log.append(summary: "one", before: "text one")
        try log.append(summary: "two", before: "text two")

        let entries = log.entries()
        #expect(entries.map(\.summary) == ["one", "two"])
        #expect(entries.map(\.before) == ["text one", "text two"])
        let text = try String(contentsOf: logURL, encoding: .utf8)
        #expect((text.components(separatedBy: "# Nissling log").count - 1) == 1, "The heading is written once")
    }

    @Test func testPlantedLinksAreNeverReadOrWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "vexi-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let secret = folder.appending(path: "secret.txt")
        try "- private line\n".write(to: secret, atomically: true, encoding: .utf8)
        func planted(_ name: String) throws -> URL {
            let link = folder.appending(path: name)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
            return link
        }
        let log = MemoryLog(fileURL: try planted("Log.md"))
        #expect(throws: PlantedLinkError.self) { try log.append(summary: "x", before: nil) }
        #expect(log.entries().isEmpty)
        let profile = ProfileStore(fileURL: try planted("Profile.md"), stateURL: folder.appending(path: "state.json"))
        #expect(profile.promptText() == "")
        #expect(throws: PlantedLinkError.self) { try profile.rebuild(with: []) }
        #expect(try String(contentsOf: secret, encoding: .utf8) == "- private line\n")
    }
}
