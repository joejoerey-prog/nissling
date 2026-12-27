import Foundation
import Testing

// Milestone 14c: the ledger keeps hashes and dates only, and forgets after 30 days.
final class MailActionLedgerTests {
    private var file: URL!

    init() throws {
        file = FileManager.default.temporaryDirectory.appending(path: "MailActionLedgerTests-\(UUID().uuidString)/ledger.json")
    }

    deinit {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    @Test func testASecondInstanceOnTheSameFileSeesTheRecord() {
        let first = MailActionLedger(fileURL: file)
        #expect(!first.isDone(.draft, messageID: "a@b.c"))
        first.record(.draft, messageID: "a@b.c")
        let second = MailActionLedger(fileURL: file)
        #expect(second.isDone(.draft, messageID: "a@b.c"))
        #expect(!second.isDone(.flag, messageID: "a@b.c"), "Each kind is separate")
        #expect(!second.isDone(.draft, messageID: "other@b.c"))
    }

    @Test func testOldEntriesArePrunedOnLoad() {
        let now = Date()
        let first = MailActionLedger(fileURL: file)
        first.record(.flag, messageID: "old", now: now.addingTimeInterval(-31 * 86_400))
        first.record(.flag, messageID: "new", now: now.addingTimeInterval(-29 * 86_400))
        let second = MailActionLedger(fileURL: file, now: now)
        #expect(!second.isDone(.flag, messageID: "old"))
        #expect(second.isDone(.flag, messageID: "new"))
    }

    @Test func testTheFileHoldsNoRawIDOrKind() throws {
        MailActionLedger(fileURL: file).record(.todo, messageID: "secret-id.123@mail.example.com")
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!text.contains("secret-id"))
        #expect(!text.contains("mail.example.com"))
        #expect(!text.contains("todo"))
        #expect(text.contains("hash"))
    }

    @Test func testNilFileKeepsRecordsInMemoryOnly() {
        let ledger = MailActionLedger(fileURL: nil)
        ledger.record(.draft, messageID: "x")
        #expect(ledger.isDone(.draft, messageID: "x"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func testRecordingTwiceKeepsOneEntry() throws {
        let ledger = MailActionLedger(fileURL: file)
        ledger.record(.draft, messageID: "x")
        ledger.record(.draft, messageID: "x")
        let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [Any]
        #expect((entries?.count) == 1)
    }
}
