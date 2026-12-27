import Foundation
import Testing

@MainActor
final class InboxTriageRunnerTests {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private var root: URL!
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 9))! }
    private var inbox: URL { root.appending(path: "Nissling/Inbox.md") }
    private var notes: URL { root.appending(path: "Nissling/Notes") }
    private var log: URL { root.appending(path: "Nissling/Log.md") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "InboxTriageRunnerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "Nissling"), withIntermediateDirectories: true)
    }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: inbox) }
    private func read() throws -> String { try String(contentsOf: inbox, encoding: .utf8) }
    private func go(enabled: Bool = true, add: @escaping (Date, String) -> Bool = { _, _ in true }) -> InboxTriageRunner.Result {
        InboxTriageRunner.run(enabled: enabled, vaultRoot: root, now: now, calendar: calendar, addReminder: add)
    }
    private func noteFiles() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: notes.path)) ?? []).sorted() }

    @Test func testOffTouchesNothing() throws {
        let text = "# Inbox\n\n- 08/11/2026 10:00 buy milk\n- remind me to call Sam tomorrow at 9am\n"
        try write(text)
        var calls = 0
        #expect(go(enabled: false) { _, _ in calls += 1; return true } == InboxTriageRunner.Result())
        #expect(InboxTriageRunner.run(enabled: true, vaultRoot: nil, now: now, calendar: calendar,
                                             addReminder: { _, _ in calls += 1; return true }) == InboxTriageRunner.Result())
        #expect(calls == 0)
        #expect(try read() == text)
        #expect(noteFiles().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func testMissingInboxDoesNothing() {
        #expect(go() == InboxTriageRunner.Result())
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func testReminderLineIsAddedAndMarked() throws {
        try write("# Inbox\n\n- 08/11/2026 10:00 remind me to call Sam tomorrow at 9am\n")
        var seen: [String] = []
        let result = go { _, text in seen.append(text); return true }
        #expect(result.reminders == 1)
        #expect(seen.count == 1)
        #expect(try read().contains("9am [triaged]"))
    }

    @Test func testFullReminderListLeavesLineAndOthersStillRun() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n- 08/11/2026 10:00 buy milk\n")
        let result = go { _, _ in false }
        #expect(result == InboxTriageRunner.Result(notes: 1, reminders: 0, skipped: 1, didRun: true))
        let lines = try read().components(separatedBy: "\n")
        #expect(!lines[2].hasSuffix("[triaged]"))
        #expect(lines[3].hasSuffix("[triaged]"))
        let entry = try #require(MemoryLog(fileURL: log).entries().last)
        #expect(entry.summary == "Inbox triage: 1 note, 1 left for later.")
    }

    @Test func testNoteLineWritesFileAndClashGetsSuffix() throws {
        try write("# Inbox\n\n- 08/11/2026 10:00 buy milk\n- 08/11/2026 11:00 buy milk\n")
        let result = go()
        #expect(result.notes == 2)
        #expect(noteFiles() == ["08-11-2026-buy-milk-2.md", "08-11-2026-buy-milk.md"])
        #expect(try read().components(separatedBy: "[triaged]").count == 3)
    }

    @Test func testExistingNoteFileIsNeverOverwritten() throws {
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        let existing = notes.appending(path: "08-11-2026-buy-milk.md")
        try Data("mine".utf8).write(to: existing)
        try write("- 08/11/2026 10:00 buy milk\n")
        _ = go()
        #expect(try String(contentsOf: existing, encoding: .utf8) == "mine")
        #expect(noteFiles().count == 2)
    }

    @Test func testSecretLineUntouched() throws {
        let text = "# Inbox\n\n- 08/11/2026 10:00 my password is hunter2 for the bank\n"
        try write(text)
        let result = go()
        #expect((result.notes + result.reminders) == 0)
        #expect(try read() == text)
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func testSecondRunMakesNothingAndLogsNothing() throws {
        try write("- 08/11/2026 10:00 buy milk\n- remind me to call Sam tomorrow at 9am\n")
        _ = go()
        let after = try read()
        let logAfter = try String(contentsOf: log, encoding: .utf8)
        var calls = 0
        let second = go { _, _ in calls += 1; return true }
        #expect((second.notes + second.reminders + second.skipped) == 0)
        #expect(calls == 0)
        #expect(try read() == after)
        #expect(try String(contentsOf: log, encoding: .utf8) == logAfter)
    }

    // A note: line added while the run is busy (here, inside addReminder) survives the write-back.
    @Test func testLineAppendedDuringRunIsNotLost() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n")
        let inboxURL = inbox
        let result = go { _, _ in
            let handle = try! FileHandle(forWritingTo: inboxURL)
            try! handle.seekToEnd()
            try! handle.write(contentsOf: Data("- 09/11/2026 09:00 late arrival\n".utf8))
            try! handle.close()
            return true
        }
        #expect(result.reminders == 1)
        let text = try read()
        #expect(text.contains("late arrival\n"))
        #expect(!text.contains("late arrival [triaged]"))
        #expect(text.contains("9am [triaged]"))
    }

    @Test(.enabled(if: getuid() != 0, "a root user can write to a read-only folder"))
    func testUnwritableInboxMakesNothingAndFails() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n- 08/11/2026 10:00 buy milk\n")
        let folder = root.appending(path: "Nissling").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        var calls = 0
        let result = go { _, _ in calls += 1; return true }
        #expect(result.failed)
        #expect(result.didRun)
        #expect(calls == 0)
        #expect(noteFiles().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test(.enabled(if: getuid() != 0, "a root user can write to a read-only folder"))
    func testFailedWriteBackIsReportedAndLeavesLineUnmarked() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n")
        let folder = root.appending(path: "Nissling").path
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        // Read-only folder after the reminder is made: the atomic write-back cannot create its temp file.
        let result = go { _, _ in
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
            return true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        #expect(result.failed)
        #expect(result.reminders == 1)
        #expect(!(try read().contains("[triaged]")))
        if let text = try? String(contentsOf: log, encoding: .utf8) { #expect(!text.contains("Sam")) }
    }

    // Each planned line is judged alone: the edited first line stays unmarked, the second is still marked.
    @Test func testEditedLineIsNotMarkedButOthersAre() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n- remind me to call Ann tomorrow at 9am\n")
        let inboxURL = inbox
        var calls = 0
        let result = go { _, _ in
            calls += 1
            if calls == 1 {
                try! Data("# Inbox\n\n- remind me to call Bob tomorrow at 9am\n- remind me to call Ann tomorrow at 9am\n".utf8).write(to: inboxURL)
            }
            return true
        }
        #expect(calls == 2)
        #expect(result == InboxTriageRunner.Result(notes: 0, reminders: 2, skipped: 1, didRun: true))
        let lines = try read().components(separatedBy: "\n")
        #expect(!lines[2].hasSuffix("[triaged]"))
        #expect(lines[3].hasSuffix("[triaged]"))
    }

    // A line inserted above while the run is busy: the handled line is still found and marked in its new place.
    @Test func testLineInsertedAboveIsStillMarkedInRightPlace() throws {
        try write("# Inbox\n\n- remind me to call Sam tomorrow at 9am\n")
        let inboxURL = inbox
        let result = go { _, _ in
            try! Data("# Inbox\n\n- new line above\n- remind me to call Sam tomorrow at 9am\n".utf8).write(to: inboxURL)
            return true
        }
        #expect(result == InboxTriageRunner.Result(notes: 0, reminders: 1, skipped: 0, didRun: true))
        let lines = try read().components(separatedBy: "\n")
        #expect(lines[2] == "- new line above")
        #expect(lines[3] == "- remind me to call Sam tomorrow at 9am [triaged]")
    }

    // The list refuses once: no more reminders are tried, but note lines after them still run.
    @Test func testFullListStopsRemindersButNotesStillRun() throws {
        let reminders = (1...21).map { _ in "- remind me to call Sam tomorrow at 9am" }
        try write("# Inbox\n\n" + (reminders + ["- 08/11/2026 10:00 first note", "- 08/11/2026 10:01 second note"]).joined(separator: "\n") + "\n")
        var calls = 0
        let result = go { _, _ in calls += 1; return false }
        #expect(calls == 1)
        #expect(result == InboxTriageRunner.Result(notes: 2, reminders: 0, skipped: 21, didRun: true))
        #expect(noteFiles().count == 2)
    }

    @Test func testLogHasCountsOnlyAndUndoIgnoresIt() throws {
        try write("- 08/11/2026 10:00 secretive plan zebra\n")
        _ = go()
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("Inbox triage: 1 note."))
        #expect(!text.contains("zebra"))
        let memoryLog = MemoryLog(fileURL: log)
        #expect(memoryLog.entries().count == 1)
        #expect(memoryLog.lastEntryWithBefore() == nil)
    }

    @Test func testPreferenceDefaultsOffAndRoundTrips() throws {
        let name = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = VexiPreferences(defaults: defaults)
        #expect(!preferences.isInboxTriageEnabled)
        preferences.isInboxTriageEnabled = true
        #expect(VexiPreferences(defaults: defaults).isInboxTriageEnabled)
    }
}
