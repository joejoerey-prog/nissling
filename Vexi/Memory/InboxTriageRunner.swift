import Foundation

// Milestone 20c F2: runs InboxTriage once over Vexi/Inbox.md. Fully synchronous between the first read and
// the final write, so nothing else on the main actor can touch the file in between. Line text is never logged.
// Reminders go to Vexi's own list through `addReminder` (true when added); Apple Reminders is never used.
@MainActor
enum InboxTriageRunner {
    struct Result: Equatable {
        var notes = 0
        var reminders = 0
        var skipped = 0  // planned but failed (list full or write error); stays pending for the next run
        var didRun = false
        var failed = false  // a write or the final mark failed; nothing is lost, the next run retries
    }

    static func run(enabled: Bool, vaultRoot: URL?, now: Date = Date(), calendar: Calendar = .current,
                    addReminder: (Date, String) -> Bool) -> Result {
        var result = Result()
        guard enabled, let vaultRoot else { return result }
        let folder = AppFolder.url(in: vaultRoot)
        let inboxURL = folder.appending(path: "Inbox.md")
        let notesFolder = folder.appending(path: "Notes", directoryHint: .isDirectory)
        guard !inboxURL.isSymbolicLink, let inbox = try? String(contentsOf: inboxURL, encoding: .utf8) else { return result }
        result.didRun = true
        // Check up front so no reminder or note is made that could not then be marked (that would repeat next run).
        guard FileManager.default.isWritableFile(atPath: inboxURL.path),
              FileManager.default.isWritableFile(atPath: folder.path) else {
            result.failed = true
            return result
        }
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: notesFolder.path)) ?? []
        var done = Set<Int>()
        var listFull = false  // after the first refusal, no more reminders are tried this run
        // No plan cap: the cap counts successes, so failed lines do not use up the 20.
        for item in InboxTriage.plan(inbox: inbox, existingNames: Set(existing), now: now, calendar: calendar, limit: nil) {
            if result.notes + result.reminders >= InboxTriage.maxPerRun { break }
            switch item.action {
            case .reminder(let due, let text):
                if listFull { result.skipped += 1; continue }
                if addReminder(due, text) {
                    result.reminders += 1
                    done.insert(item.lineIndex)
                } else {
                    listFull = true
                    result.skipped += 1
                }
            case .note(let fileName, let body):
                do {
                    try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
                    try Data(body.utf8).write(to: notesFolder.appending(path: fileName), options: .withoutOverwriting)
                    result.notes += 1
                    done.insert(item.lineIndex)
                } catch {
                    result.skipped += 1
                }
            }
        }
        guard !done.isEmpty else { return result }
        // Fresh read: each handled line is found again by its text (first unused match), so a line shifted
        // by an edit above is still marked in the right place. An edited or removed line stays pending.
        let original = inbox.components(separatedBy: "\n")
        do {
            if inboxURL.isSymbolicLink { throw PlantedLinkError() }
            let fresh = try String(contentsOf: inboxURL, encoding: .utf8)
            let freshLines = fresh.components(separatedBy: "\n")
            var safe = Set<Int>()
            for i in done.sorted() where i < original.count {
                if let j = freshLines.indices.first(where: { !safe.contains($0) && freshLines[$0] == original[i] }) { safe.insert(j) }
            }
            result.skipped += done.count - safe.count
            if !safe.isEmpty {
                try Data(InboxTriage.marked(inbox: fresh, lineIndexes: safe).utf8).write(to: inboxURL, options: .atomic)
            }
        } catch {
            result.failed = true
        }
        var parts: [String] = []
        if result.notes > 0 { parts.append("\(result.notes) note\(result.notes == 1 ? "" : "s")") }
        if result.reminders > 0 { parts.append("\(result.reminders) reminder\(result.reminders == 1 ? "" : "s")") }
        let summary = result.failed
            ? "Inbox triage: " + parts.joined(separator: ", ") + " made but could not mark the lines."
            : "Inbox triage: " + (result.skipped > 0 ? parts + ["\(result.skipped) left for later"] : parts).joined(separator: ", ") + "."
        // before: nil, so Undo (lastEntryWithBefore) skips this entry. A failed log write is ignored.
        try? MemoryLog(fileURL: folder.appending(path: "Log.md")).append(summary: summary, before: nil)
        return result
    }
}
