import Foundation
import Testing

// Milestone 6b: the history archive in the memory vault. Everything runs against a
// throwaway vault folder and an in-memory diary; nothing touches the user's vault or Bin.
final class HistoryArchiveTests {
    private var teardownBlocks: [() -> Void] = []

    private func addTeardownBlock(_ block: @escaping () -> Void) { teardownBlocks.append(block) }

    deinit { teardownBlocks.forEach { $0() } }

    private let calendar = Calendar.current

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // Friday 23 October 2026, midday.
    private var now: Date { date(2026, 10, 23) }

    private func entry(_ app: String, _ title: String?, _ start: Date, minutes: Double = 20,
                       kind: HistoryEntry.Kind = .app) -> HistoryEntry {
        HistoryEntry(appName: app, title: title, start: start, end: start.addingTimeInterval(minutes * 60), kind: kind)
    }

    private func logEntry(_ app: String, _ title: String?, _ start: Date, excluded: Bool = false) -> ActivityLog.Entry {
        var log = ActivityLog()
        log.record(appName: app, bundleID: "com.example.\(app)", title: title, isExcluded: excluded, at: start)
        return log.entries[0]
    }

    private func makeVault() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "VexiVault-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func historyNotes(in root: URL) -> [String] {
        let folder = MemoryVault(root: root).historyFolder
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func dayKey(_ daysAgo: Int) -> String {
        HistoryArchive.dayKey(calendar.date(byAdding: .day, value: -daysAgo, to: date(2026, 10, 23))!, calendar: calendar)
    }

    private final class Trash {
        var urls: [URL] = []
    }

    // A diary with archiving off, a chosen vault and a recording Bin.
    @MainActor
    private func makeHistory(retention: Int = 30, vault: URL?, trash: Trash = Trash()) throws -> History {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let preferences = VexiPreferences(defaults: defaults)
        preferences.historyRetentionDays = retention
        let current = now
        let history = History(preferences: preferences, fileURL: nil, now: { current }, calendar: calendar)
        history.vaultRoot = { vault }
        history.moveToBin = { url in
            trash.urls.append(url)
            try FileManager.default.removeItem(at: url)
        }
        history.isEnabled = true
        return history
    }

    @MainActor
    private func add(_ history: History, _ app: String, _ title: String?, daysAgo: Int, hour: Int = 9, excluded: Bool = false) {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: date(2026, 10, 23, hour))!
        history.record(logEntry(app, title, day, excluded: excluded), end: day.addingTimeInterval(20 * 60))
    }

    private var wide: DateInterval { DateInterval(start: date(2020, 1, 1), end: date(2027, 1, 1)) }

    // MARK: The note

    @Test func testNoteFormatAndEscapingRoundTrip() {
        let day = date(2026, 9, 3)
        let entries = [
            entry("Xcode", "Vexi.xcodeproj", date(2026, 9, 3, 9, 12), minutes: 88),
            entry("Safari", "Plans | notes [[Secret]] #tag <b>\\done", date(2026, 9, 3, 10, 52), minutes: 60),
            entry("Notes", "two\nlines", date(2026, 9, 3, 12, 0), minutes: 5),
        ]
        let note = HistoryArchive.markdown(day: day, entries: entries, calendar: calendar)
        #expect(note.hasPrefix("---\ndate: 2026-09-03\nsource: Vexi history\n---\n# "))
        #expect(note.contains("3 September 2026"))
        #expect(note.contains("| 09:12–10:40 | Xcode | Vexi.xcodeproj |"))
        #expect(note.contains("## Totals"))
        #expect(note.contains("- Xcode: 1 h 28 min"))

        let parsed = HistoryArchive.parse(note, calendar: calendar)
        #expect(parsed.map(\.appName) == ["Xcode", "Safari", "Notes"])
        #expect(parsed.map(\.title) == ["Vexi.xcodeproj", "Plans | notes [[Secret]] #tag <b>\\done", "two lines"], "Pipes, links, tags, HTML, backslashes and newlines all survive")
        #expect(parsed.map(\.start) == entries.map(\.start))
        #expect(parsed.map(\.end) == entries.map(\.end))
    }

    @Test func testEscapingStopsLinksTagsAndBrokenTables() {
        let note = HistoryArchive.markdown(day: date(2026, 9, 3), entries: [
            entry("Safari", "[[Secret]] #tag a|b <i>", date(2026, 9, 3, 9)),
        ], calendar: calendar)
        #expect(note.contains(##"\[\[Secret\]\] \#tag a\|b \<i>"##))
        #expect(!note.contains("[[Secret"), "No unescaped link")
        let rows = note.split(separator: "\n").filter { $0.contains("Secret") }
        #expect(rows.count == 1)
        #expect(HistoryArchive.splitRow(String(rows[0])).count == 3, "The pipe in a title doesn't add a cell")
    }

    @Test func testExcludedAndAwayEntriesHaveNoNamesOrTitles() {
        let entries = [
            entry("1Password", "Vault", date(2026, 9, 3, 10), kind: .excluded),
            entry("Anything", "Secret", date(2026, 9, 3, 11), kind: .away),
        ]
        let note = HistoryArchive.markdown(day: date(2026, 9, 3), entries: entries, calendar: calendar)
        #expect(note.contains("| An excluded app |  |"))
        #expect(note.contains("| Away |  |"))
        let parsed = HistoryArchive.parse(note, calendar: calendar)
        #expect(parsed.map(\.kind) == [.excluded, .away])
        #expect(parsed.map(\.appName) == [ActivityLog.excludedName, ActivityLog.awayName])
    }

    @Test(arguments: ["1Password", "Vault", "Anything", "Secret"])
    func testExcludedAndAwayNotesLeakNoNames(secret: String) {
        let entries = [
            entry("1Password", "Vault", date(2026, 9, 3, 10), kind: .excluded),
            entry("Anything", "Secret", date(2026, 9, 3, 11), kind: .away),
        ]
        let note = HistoryArchive.markdown(day: date(2026, 9, 3), entries: entries, calendar: calendar)
        #expect(!note.contains(secret), Comment(rawValue: secret))
    }

    @Test func testAStretchOverMidnightKeepsItsEnd() {
        let late = entry("Xcode", "Late", date(2026, 9, 3, 23, 50), minutes: 20)
        let parsed = HistoryArchive.parse(HistoryArchive.markdown(day: date(2026, 9, 3), entries: [late], calendar: calendar), calendar: calendar)
        #expect((parsed.first?.end) == late.end, "23:50–00:10 reads back as ending the next day")
    }

    @Test func testDateNamedFilesAreVexisNotes() {
        #expect(HistoryArchive.isDayNoteName("2026-09-03.md"))
    }

    @Test(arguments: ["README.md", "2026-9-3.md", "2026-09-03.txt", "notes 2026-09-03.md", ".2026-09-03.md.tmp"])
    func testNonDateNamedFilesAreNotVexisNotes(name: String) {
        #expect(!HistoryArchive.isDayNoteName(name), Comment(rawValue: name))
    }

    // MARK: Whole days, archive then delete

    @MainActor
    @Test func testOnlyWholeDaysPastTheLimitAreArchivedAndThenDeleted() throws {
        let daysAgo = [0, 1, 2, 6, 7, 8, 29, 30, 31, 35]
        for retention in [1, 7, 30] {
            let root = try makeVault()
            let history = try makeHistory(retention: retention, vault: root)
            for days in daysAgo { add(history, "App\(days)", "Window \(days)", daysAgo: days) }
            history.isArchiveEnabled = true

            let expectedArchived = daysAgo.filter { $0 > retention }
            #expect(historyNotes(in: root) == expectedArchived.map { dayKey($0) + ".md" }.sorted(), "Keep for \(retention): the day holding the cutoff stays in the diary")
            let remaining = history.entries(in: wide).map(\.appName).sorted()
            #expect(remaining == daysAgo.filter { $0 <= retention }.map { "App\($0)" }.sorted())
            #expect(history.archiveProblem == nil)
            #expect(history.archivedDays == expectedArchived.count)
        }
    }

    @MainActor
    @Test func testNothingIsWrittenWhileTheArchiveIsOff() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Old", "Window", daysAgo: 20)
        add(history, "Recent", "Window", daysAgo: 2)
        history.prune()
        #expect(!FileManager.default.fileExists(atPath: MemoryVault(root: root).historyFolder.path), "With the archive off, history behaves as in Milestone 6 and the vault is untouched")
        #expect(history.entries(in: wide).map(\.appName) == ["Recent"], "Old entries are simply deleted, as before")
    }

    @MainActor
    @Test func testNothingIsDeletedWhenTheVaultCantBeUsed() throws {
        // No vault chosen.
        var history = try makeHistory(retention: 7, vault: nil)
        add(history, "Old", "Window", daysAgo: 20)
        history.isArchiveEnabled = true
        #expect(history.entries(in: wide).count == 1)
        #expect(history.archiveProblem?.contains("Choose a memory folder") == true)

        // A vault that has gone.
        history = try makeHistory(retention: 7, vault: URL(fileURLWithPath: "/nonexistent-vexi-vault-\(UUID().uuidString)"))
        add(history, "Old", "Window", daysAgo: 20)
        history.isArchiveEnabled = true
        #expect(history.entries(in: wide).count == 1)
        #expect(history.archiveProblem?.contains("can't find your memory folder") == true)

        // A vault where Vexi/History can't be created: "Vexi" is a file.
        let root = try makeVault()
        try Data("not a folder".utf8).write(to: root.appending(path: "Nissling"))
        history = try makeHistory(retention: 7, vault: root)
        add(history, "Old", "Window", daysAgo: 20)
        history.isArchiveEnabled = true
        #expect(history.entries(in: wide).count == 1, "A failed write deletes nothing")
        #expect(history.archiveProblem?.contains("couldn't create") == true)
    }

    @MainActor
    @Test func testTheFirstFailureStopsTheRest() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Oldest", "Window", daysAgo: 12)
        add(history, "Older", "Window", daysAgo: 10)
        // The older day's note exists but is empty, so that day can't count as archived.
        let folder = MemoryVault(root: root).historyFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("nothing here".utf8).write(to: folder.appending(path: dayKey(12) + ".md"))
        history.isArchiveEnabled = true
        #expect(history.entries(in: wide).map(\.appName).sorted() == ["Older", "Oldest"], "Nothing after the first failure is deleted either")
        #expect(history.archiveProblem?.contains("already exists but holds no history") == true)
    }

    @MainActor
    @Test func testAnExistingNoteIsNeverOverwritten() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Xcode", "Window", daysAgo: 12)
        let folder = MemoryVault(root: root).historyFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: dayKey(12) + ".md")
        let mine = HistoryArchive.markdown(day: calendar.date(byAdding: .day, value: -12, to: date(2026, 10, 23))!,
                                           entries: [entry("Edited by hand", "Window", date(2026, 10, 11, 9))],
                                           calendar: calendar) + "\nMy own comment.\n"
        try Data(mine.utf8).write(to: url)
        history.isArchiveEnabled = true
        #expect(try String(contentsOf: url, encoding: .utf8) == mine, "Left exactly as it was")
        #expect(history.entries(in: wide).isEmpty, "The day is just deleted from the diary")
        #expect(history.archiveProblem == nil)
    }

    @MainActor
    @Test func testArchiveNowWritesCompletePastDaysAndKeepsTheDiary() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 30, vault: root)
        add(history, "Xcode", "Window", daysAgo: 3)
        add(history, "Safari", "Window", daysAgo: 1)
        add(history, "Today", "Window", daysAgo: 0)
        history.isArchiveEnabled = true
        #expect(historyNotes(in: root).isEmpty, "Nothing has expired yet")

        history.archiveNow()
        #expect(historyNotes(in: root) == [dayKey(3) + ".md", dayKey(1) + ".md"].sorted(), "Today isn't complete, so it isn't written")
        #expect(history.entries(in: wide).count == 3, "Archive now deletes nothing from the diary")
        #expect(history.archiveNowResult == "Wrote 2 notes; 0 already existed and were left alone.")
        #expect(history.archivedDays == 2)

        history.archiveNow()
        #expect(history.archiveNowResult == "Wrote 0 notes; 2 already existed and were left alone.")
        #expect(history.archiveStatus.hasPrefix("2 days archived in your History folder"))
    }

    // MARK: Asking about archived days

    @MainActor
    @Test func testArchivedDaysAreAnsweredFromTheArchiveWithoutDoubleCounting() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Xcode", "Vexi.xcodeproj", daysAgo: 12)
        add(history, "Safari", "Apple", daysAgo: 5)
        history.isArchiveEnabled = true
        #expect(history.entries(in: wide).map(\.appName) == ["Safari"], "The old day left the diary")

        let archivedDay = calendar.date(byAdding: .day, value: -12, to: calendar.startOfDay(for: now))!
        let day = history.allEntries(in: DateInterval(start: archivedDay, end: archivedDay.addingTimeInterval(86_400)))
        #expect(day.map(\.appName) == ["Xcode"])
        #expect(day.first?.duration == Double(20 * 60))
        #expect(history.lastArchiveHits == 1)

        history.archiveNow()  // writes the Safari day too, which also stays in the diary
        let both = history.allEntries(in: wide)
        #expect(both.map(\.appName) == ["Xcode", "Safari"], "A day in the diary and the archive is counted once")
    }

    @MainActor
    @Test func testWordSearchSpansTheDiaryAndTheArchive() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Lightroom Classic", "Smith wedding – Develop", daysAgo: 20)
        add(history, "Mail", "Re: Smith wedding quote", daysAgo: 2)
        add(history, "Xcode", "Vexi.xcodeproj", daysAgo: 20, hour: 11)
        history.isArchiveEnabled = true

        let all = history.allSearch("smith wedding", in: wide)
        #expect(all.map(\.appName) == ["Lightroom Classic", "Mail"], "One from the archive, one from the diary")
        let recent = history.allSearch("smith wedding", in: DateInterval(start: date(2026, 10, 20), end: now))
        #expect(recent.map(\.appName) == ["Mail"], "The time asked about narrows it")
        #expect(history.allSearch("lightroom", in: wide).count == 1)
        #expect(history.allSearch("nothing like this", in: wide).isEmpty)
    }

    @MainActor
    @Test func testTheAnswerReportsHowManyCameFromTheArchive() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Lightroom Classic", "Smith wedding – Develop", daysAgo: 20)
        history.isArchiveEnabled = true
        let resolved = HistoryQuery.Resolved(interval: wide, isDefault: true, searchTerms: ["smith", "wedding"], isEmailTopic: false)
        let answer = history.answer(resolved, now: now)
        #expect(answer.found == 1)
        #expect(answer.fromArchive == 1)
        #expect(answer.section.contains("Smith wedding – Develop"))
        #expect(answer.section.contains("app names and window titles"))
    }

    @MainActor
    @Test func testWithTheArchiveOffTheArchiveIsNotConsulted() throws {
        let root = try makeVault()
        let history = try makeHistory(retention: 7, vault: root)
        add(history, "Xcode", "Window", daysAgo: 20)
        history.isArchiveEnabled = true
        history.isArchiveEnabled = false
        #expect(history.allEntries(in: wide).isEmpty, "Notes already written aren't used while the switch is off")
        #expect(historyNotes(in: root).count == 1, "…but they stay in the vault")
    }

    // MARK: Deleting and separation from memory

    @MainActor
    @Test func testDeleteArchiveMovesOnlyDayNotesToTheBin() throws {
        let root = try makeVault()
        let trash = Trash()
        let history = try makeHistory(retention: 7, vault: root, trash: trash)
        add(history, "Xcode", "Window", daysAgo: 12)
        add(history, "Safari", "Window", daysAgo: 11)
        history.isArchiveEnabled = true
        let folder = MemoryVault(root: root).historyFolder
        try Data("mine".utf8).write(to: folder.appending(path: "README.md"))
        try Data("mine".utf8).write(to: folder.appending(path: "ideas.txt"))
        let memory = MemoryVault(root: root).memoriesFolder
        try FileManager.default.createDirectory(at: memory, withIntermediateDirectories: true)
        try Data("a memory".utf8).write(to: memory.appending(path: "Prefers tea.md"))

        history.deleteArchive()
        #expect(trash.urls.map(\.lastPathComponent).sorted() == [dayKey(12) + ".md", dayKey(11) + ".md"].sorted())
        #expect(historyNotes(in: root) == ["README.md", "ideas.txt"], "Other files in the folder stay")
        #expect(FileManager.default.fileExists(atPath: memory.appending(path: "Prefers tea.md").path), "Memory notes are untouched")
        #expect(history.archivedDays == 0)
        #expect(history.allEntries(in: wide).isEmpty)
    }

    @Test func testArchiveNotesAreNotMemories() throws {
        let root = try makeVault()
        let vault = MemoryVault(root: root)
        try vault.prepare()
        let note = MemoryNote(text: "Prefers tea.", category: .preference, source: "s")
        try vault.write(note)
        let archive = HistoryArchive(folder: vault.historyFolder, indexFileURL: nil)
        try archive.write(day: date(2026, 9, 3), entries: [entry("Xcode", "Window", date(2026, 9, 3, 9))], calendar: calendar)

        let loaded = try MemoryVault(root: root).load()
        #expect(loaded.notes.map(\.text) == ["Prefers tea."], "History notes never appear as memories")
        var movedToBin: [URL] = []
        let fresh = MemoryVault(root: root)
        fresh.moveToBin = { movedToBin.append($0) }
        _ = try fresh.load()
        try fresh.trashAll()
        #expect(movedToBin.count == 1, "Forgetting memories doesn't touch the archive")
        #expect(archive.noteNames() == [HistoryArchive.dayKey(date(2026, 9, 3), calendar: calendar) + ".md"])
        #expect(vault.historyFolder.path.hasSuffix("Nissling/History"))
        #expect(!vault.historyFolder.path.contains("Memories"))
    }

    @Test func testTheIndexPicksUpEditsToNotes() throws {
        let root = try makeVault()
        let archive = HistoryArchive(folder: MemoryVault(root: root).historyFolder, indexFileURL: nil)
        try archive.write(day: date(2026, 9, 3), entries: [entry("Xcode", "Nissling", date(2026, 9, 3, 9))], calendar: calendar)
        #expect(archive.search("nissling", in: nil).count == 1)

        let url = archive.noteURL(forDayKey: "2026-09-03")
        var text = try String(contentsOf: url, encoding: .utf8)
        text = text.replacingOccurrences(of: "\n## Totals", with: "| 14:00–14:30 | Safari | Added in Obsidian |\n\n## Totals")
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        #expect(archive.search("obsidian", in: nil).map(\.appName) == ["Safari"], "An edit in Obsidian is searchable")
    }

    @Test func testAWriteIsCreatedOnceAndNeverReplaced() throws {
        let root = try makeVault()
        let archive = HistoryArchive(folder: MemoryVault(root: root).historyFolder, indexFileURL: nil)
        let first = [entry("Xcode", "First", date(2026, 9, 3, 9))]
        #expect(try archive.write(day: date(2026, 9, 3), entries: first, calendar: calendar) == .written)
        let url = archive.noteURL(forDayKey: "2026-09-03")
        let before = try String(contentsOf: url, encoding: .utf8)
        #expect(try archive.write(day: date(2026, 9, 3), entries: [entry("Safari", "Second", date(2026, 9, 3, 9))],
                                         calendar: calendar) == .alreadyThere)
        #expect(try String(contentsOf: url, encoding: .utf8) == before)
        #expect(archive.noteNames().count == 1, "No stray temporary files are left")
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: archive.folder.path).contains { $0.hasSuffix(".tmp") }))
    }

    @Test func testTheArchiveSwitchDefaultsOffAndPersists() throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VexiPreferences(defaults: defaults)
        #expect(!first.isHistoryArchiveEnabled, "The archive is off until the user turns it on")
        #expect(first.historyArchiveLastWritten == nil)
        first.isHistoryArchiveEnabled = true
        #expect(VexiPreferences(defaults: defaults).isHistoryArchiveEnabled)
    }

    // MARK: Dates in UK order

    private func resolved(_ message: String, now: Date? = nil) -> HistoryQuery.Resolved? {
        if case .ready(let found) = HistoryQuery.resolve(message, now: now ?? self.now, calendar: calendar) { return found }
        return nil
    }

    private func isUnclear(_ message: String, now: Date? = nil) -> Bool {
        if case .unclear = HistoryQuery.resolve(message, now: now ?? self.now, calendar: calendar) { return true }
        return false
    }

    private func wholeDay(_ year: Int, _ month: Int, _ day: Int) -> DateInterval {
        DateInterval(start: date(year, month, day, 0), end: date(year, month, day + 1, 0))
    }

    @Test(arguments: ["what was I doing on 3 September", "what was I doing on the 3rd of September",
                      "what was i doing on 3rd september", "what was i doing on september 3rd", "what was i doing on 3 sept",
                      "what was i doing on 3/9", "what was i doing on 03/09/2026", "what was i doing on 3 September 2026"])
    func testNamedAndNumberedDatesAreReadDayFirst(message: String) {
        let sep3 = wholeDay(2026, 9, 3)
        #expect((resolved(message)?.interval) == sep3, Comment(rawValue: message))
        #expect((resolved(message)?.isDefault) == false, Comment(rawValue: message))
    }

    @Test func testTwoAndFourDigitYearsAreRead() {
        #expect((resolved("what was i doing on 3/9/25")?.interval) == wholeDay(2025, 9, 3), "A two-digit year")
        #expect((resolved("what was i doing on 3 september 2025")?.interval) == wholeDay(2025, 9, 3))
    }

    @Test func testADateAndATimeCombine() {
        #expect((resolved("what was i doing on 3 september in the morning")?.interval) == DateInterval(start: date(2026, 9, 3, 6), end: date(2026, 9, 3, 12)))
        #expect((resolved("what was i doing at 3pm on 3/9")?.interval) == DateInterval(start: date(2026, 9, 3, 14, 30), end: date(2026, 9, 3, 15, 30)))
        #expect((resolved("what was i doing on 3 september at 15:00")?.interval) == DateInterval(start: date(2026, 9, 3, 14, 30), end: date(2026, 9, 3, 15, 30)))
    }

    @Test func testADateWithNoYearIsTheMostRecentOneNotInTheFuture() {
        // Today is 23 October 2026.
        #expect((resolved("what was i doing on 23 october")?.interval) == DateInterval(start: date(2026, 10, 23, 0), end: now), "Today counts, clipped to now")
        #expect((resolved("what was i doing on 24 october")?.interval) == wholeDay(2025, 10, 24), "Tomorrow is last year's")
        let january = date(2027, 1, 5)
        #expect((resolved("what was i doing on 31 december", now: january)?.interval) == wholeDay(2026, 12, 31), "Year rollover")
        #expect((resolved("what was i doing on 3 september", now: january)?.interval) == wholeDay(2026, 9, 3))
        #expect((resolved("what was i doing on 29 february", now: date(2027, 3, 5))?.interval) == wholeDay(2024, 2, 29), "The most recent leap day")
    }

    @Test func testUnclearDatesAskWhichDayYouMean() {
        if case .unclear(let question) = HistoryQuery.resolve("what was i doing on 9/13", now: now, calendar: calendar) {
            #expect(question.contains("day first"))
            #expect(question.contains("Which day do you mean?"))
        } else {
            Issue.record("Expected a question")
        }
    }

    @Test(arguments: ["what was i doing on 31/9", "what was i doing on 31 september", "what was i doing on 9/13",
                        "what was i doing on 0/5", "what was i doing on 3 september 2027", "what was i doing on 32 october",
                        "what was i doing on 29 february 2027"])
    func testUnreadableDatesAreUnclear(message: String) {
        #expect(isUnclear(message), Comment(rawValue: message))
    }

    @Test func testDateNotes() {
        let friday16 = date(2026, 10, 16, 0)
        #expect((resolved("what did i do friday")?.dateNote) == .weekday(friday16))
        #expect((resolved("what did i do on friday")?.dateNote) == .weekday(friday16))
        #expect((resolved("what did i do last tuesday")?.dateNote) == nil)
        #expect((resolved("what did i do yesterday")?.dateNote) == nil)
        #expect((resolved("what did i do on 3/10")?.dateNote) == nil)
        #expect((resolved("what did i do today")?.dateNote) == nil)
        #expect((resolved("what did i do")?.dateNote) == .today)
        #expect(HistoryQuery.followUpLine(.weekday(friday16), calendar: calendar) == "That was Friday 16/10/2026. If you meant another Friday, give me the date.")
        #expect(HistoryQuery.followUpLine(.today, calendar: calendar) == "That was today. Give me a date for another day.")
    }

    @Test func testWeekdaysWeeksAndMonths() {
        // Friday 23 October 2026.
        #expect((resolved("what did i do last tuesday")?.interval) == wholeDay(2026, 10, 20))
        #expect((resolved("what did i do last friday")?.interval) == wholeDay(2026, 10, 16), "Last Friday is before today")
        #expect((resolved("what did i do on friday")?.interval) == wholeDay(2026, 10, 16), "On Friday means the one before today")
        #expect((resolved("what did i do friday")?.interval) == wholeDay(2026, 10, 16), "A bare weekday means the one before today")
        #expect((resolved("what did i do on monday")?.interval) == wholeDay(2026, 10, 19))
        #expect((resolved("what did i do last week")?.interval) == DateInterval(start: date(2026, 10, 12, 0), end: date(2026, 10, 19, 0)), "Weeks run Monday to Sunday")
        #expect((resolved("what did i do this week")?.interval) == DateInterval(start: date(2026, 10, 19, 0), end: now))
        #expect((resolved("what did i do last month")?.interval) == DateInterval(start: date(2026, 9, 1, 0), end: date(2026, 10, 1, 0)))
        #expect((resolved("what did i do in october")?.interval) == DateInterval(start: date(2026, 10, 1, 0), end: now), "This month, clipped")
        #expect((resolved("what did i do in september")?.interval) == DateInterval(start: date(2026, 9, 1, 0), end: date(2026, 10, 1, 0)))
        #expect((resolved("what did i do in november")?.interval) == DateInterval(start: date(2025, 11, 1, 0), end: date(2025, 12, 1, 0)), "A month still to come is last year's")
        #expect((resolved("which emails did i read in october 2025")?.interval) == DateInterval(start: date(2025, 10, 1, 0), end: date(2025, 11, 1, 0)))
        #expect(isUnclear("what did i do in december 2027"), "A month in the future")
    }

    @Test func testTheOldQuestionsStillMeanWhatTheyDid() {
        #expect((resolved("what was i doing")?.isDefault) == true)
        #expect((resolved("what was i doing")?.interval) == DateInterval(start: date(2026, 10, 23, 0), end: now))
        #expect((resolved("what was i doing yesterday")?.isDefault) == false)
        let evening = date(2026, 10, 23, 17, 30)
        #expect((resolved("what was i doing at 3pm", now: evening)?.interval) == DateInterval(start: date(2026, 10, 23, 14, 30), end: date(2026, 10, 23, 15, 30)))
        let future = resolved("what was i doing at 3pm")?.interval
        #expect((future?.duration) == 0, "3pm hasn't happened yet at midday, so nothing is clipped in")
        #expect(HistoryQuery.interval(for: "what did i do yesterday", now: now, calendar: calendar) == wholeDay(2026, 10, 22))
    }

    // MARK: Words

    @Test func testSearchTermsComeFromWhatsLeftOfTheQuestion() {
        #expect((resolved("when did I have the Smith wedding open?")?.searchTerms) == ["smith", "wedding"])
        #expect((resolved("how long was I in Xcode today?")?.searchTerms) == ["xcode"])
        #expect((resolved("how long was I in Mail yesterday")?.searchTerms) == ["mail"], "Mail is an app name, so it's a term")
        #expect((resolved("when did I last open the Smith wedding folder on 3 september")?.searchTerms) == ["smith", "wedding", "folder"])
        #expect((resolved("what was I doing yesterday")?.searchTerms) == [])
        #expect((resolved("what was i doing at 3pm on 3/9")?.searchTerms) == [], "Times and dates aren't words to look for")
        #expect((resolved("what did i do last tuesday afternoon")?.searchTerms) == [])
        #expect((resolved("when did i have lightroom open in october")?.searchTerms) == ["lightroom"])
    }

    @Test func testWordQuestionsWithNoDateLookEverywhere() {
        let smith = resolved("when did I have the Smith wedding open?")
        #expect((smith?.isDefault) == true, "No date means any time recorded")
        #expect(HistoryQuery.allTime(now: now, calendar: calendar).end == now)
        #expect(HistoryQuery.allTime(now: now, calendar: calendar).start < date(2017, 1, 1))
    }

    @Test func testEmailQuestionsAreAboutSubjectsNotSenders() {
        #expect((resolved("which emails did I read in october")?.searchTerms) == [])
        #expect((resolved("how long was I in Xcode today")?.isEmailTopic) == false)
        #expect(!HistoryQuery.isMailApp("Xcode"))
    }

    @Test(arguments: ["which emails did I read in October?", "who sent that email I read in october", "who emailed me last week"])
    func testEmailQuestionsAreEmailTopics(message: String) {
        #expect(HistoryQuery.isQuestion(message), Comment(rawValue: message))
        #expect((resolved(message)?.isEmailTopic) == true, Comment(rawValue: message))
    }

    @Test(arguments: ["Mail", "Canary Mail", "Microsoft Outlook", "Spark", "Thunderbird"])
    func testMailAppsAreRecognised(app: String) {
        #expect(HistoryQuery.isMailApp(app), Comment(rawValue: app))
    }

    @Test(arguments: ["when did I have the Smith wedding open?", "when did I last open the Smith wedding folder",
                        "which websites did I visit in october", "what did I read yesterday", "who sent that email"])
    func testNewQuestionPhrasesAreRecognised(message: String) {
        #expect(HistoryQuery.isQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["what is Swift", "who sent the first email in history", "when did the war end", "hello"])
    func testOtherPhrasesAreNotHistoryQuestions(message: String) {
        #expect(!HistoryQuery.isQuestion(message), Comment(rawValue: message))
    }

    @Test func testTheSearchPromptSaysTitlesOnlyAndNeverClaimsSenders() {
        let entries = [
            entry("Mail", "Re: Smith wedding quote", date(2026, 10, 3, 10), minutes: 5),
            entry("Mail", "Re: Smith wedding quote", date(2026, 10, 5, 16), minutes: 4),
            entry("Mail", "Invoice 42", date(2026, 10, 9, 9), minutes: 2),
        ]
        let interval = DateInterval(start: date(2026, 10, 1, 0), end: now)
        let section = HistoryQuery.searchPromptSection(entries, interval: interval, terms: [], isEmailTopic: true,
                                                       isAnyTime: false, calendar: calendar)
        #expect(section.contains("only recorded app names and window titles"))
        #expect(section.contains("can't tell who sent them"))
        #expect(section.contains("Mail, \u{201C}Re: Smith wedding quote\u{201D}: 2 stretches, 9 min"))
        #expect(section.contains("Mail, \u{201C}Invoice 42\u{201D}: 1 stretch, 2 min"))
        #expect(section.contains("Answer only from these lines."))

        let none = HistoryQuery.searchPromptSection([], interval: interval, terms: ["smith"], isEmailTopic: false,
                                                    isAnyTime: true, calendar: calendar)
        #expect(none.contains("no matching window"))
        #expect(none.contains("don't guess") || none.contains("guess"))
    }

    @Test func testTimelinesOverSeveralDaysCarryDates() {
        let interval = DateInterval(start: date(2026, 10, 12, 0), end: date(2026, 10, 19, 0))
        let section = HistoryQuery.promptSection([entry("Xcode", "Window", date(2026, 10, 14, 9))], interval: interval,
                                                 now: now, calendar: calendar)
        #expect(section.contains("Wed 14 Oct 09:00–09:20: Xcode"), "A week's lines say which day")
        let single = HistoryQuery.promptSection([entry("Xcode", "Window", date(2026, 10, 14, 9))],
                                                interval: DateInterval(start: date(2026, 10, 14, 0), end: date(2026, 10, 15, 0)),
                                                now: now, calendar: calendar)
        #expect(single.contains("- 09:00–09:20: Xcode"), "One day's lines are unchanged")
    }

    // MARK: Safari visits in the archive (Milestone 12a stage 2)

    private struct FakeSafari: SafariHistorySource {
        var visits: [SafariVisit] = []
        var error: SafariHistoryError?

        func visits(in interval: DateInterval) throws -> [SafariVisit] {
            if let error { throw error }
            return visits.filter { $0.time >= interval.start && $0.time < interval.end }
        }
    }

    private final class Clock: @unchecked Sendable {
        var value: Date
        init(_ value: Date) { self.value = value }
    }

    private func visit(_ title: String, host: String = "example.com", daysAgo: Int, hour: Int = 10,
                       url: String? = nil) -> SafariVisit {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: date(2026, 10, 23, hour))!
        return SafariVisit(url: url ?? "https://\(host)/page", title: title, host: host, time: day)
    }

    private struct SafariSetup {
        let history: History
        let preferences: VexiPreferences
        let clock: Clock
        let trash: Trash
        let root: URL
    }

    // A diary with the archive and Safari history on, a fake Safari and a movable clock.
    // The Safari archive switch is left off: tests turn it on when they want a run.
    @MainActor
    private func makeSafari(_ visits: [SafariVisit], error: SafariHistoryError? = nil) throws -> SafariSetup {
        let root = try makeVault()
        let trash = Trash()
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isSafariHistoryEnabled = true
        let clock = Clock(now)
        let history = History(preferences: preferences, fileURL: nil, now: { clock.value }, calendar: calendar)
        history.vaultRoot = { root }
        history.moveToBin = { url in
            trash.urls.append(url)
            try FileManager.default.removeItem(at: url)
        }
        history.safariSource = FakeSafari(visits: visits, error: error)
        history.isArchiveEnabled = true
        return SafariSetup(history: history, preferences: preferences, clock: clock, trash: trash, root: root)
    }

    private func safariNotes(in root: URL) -> [String] {
        let folder = MemoryVault(root: root).historyFolder.appending(path: "Safari", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    @MainActor
    @Test func testSafariNothingIsWrittenWhileAnySwitchIsOff() async throws {
        let visits = [visit("Apple", daysAgo: 2)]
        // Safari archive switch off.
        var setup = try makeSafari(visits)
        await setup.history.archiveSafariDays()
        #expect(!setup.history.canArchiveSafari)
        #expect(safariNotes(in: setup.root).isEmpty)
        // Safari history off.
        setup = try makeSafari(visits)
        setup.history.isSafariArchiveEnabled = true
        setup.preferences.isSafariHistoryEnabled = false
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root).isEmpty)
        // 6b archive off.
        setup = try makeSafari(visits)
        setup.history.isSafariArchiveEnabled = true
        setup.history.isArchiveEnabled = false
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root).isEmpty)
        // No source.
        setup = try makeSafari(visits)
        setup.history.isSafariArchiveEnabled = true
        setup.history.safariSource = nil
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root).isEmpty)
    }

    @MainActor
    @Test func testSafariFirstRunWritesTheLast30WholeDaysAndSavesThrough() async throws {
        let setup = try makeSafari([visit("Today", daysAgo: 0), visit("Yesterday", daysAgo: 1), visit("Month", daysAgo: 29),
                                    visit("Too old", daysAgo: 31)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root) == [dayKey(29) + ".md", dayKey(1) + ".md"].sorted())
        #expect(setup.preferences.safariArchiveThrough == dayKey(1))
        #expect(setup.history.safariArchivedDays == 2)
        #expect(setup.history.safariArchiveStatus == "2 Safari days archived in your History/Safari folder")
        #expect(setup.history.safariArchiveProblem == nil)
    }

    @MainActor
    @Test func testSafariSecondRunWritesOnlyTheNewDay() async throws {
        let setup = try makeSafari([visit("Old", daysAgo: 1), visit("Next", daysAgo: 0)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root) == [dayKey(1) + ".md"])
        setup.clock.value = calendar.date(byAdding: .day, value: 1, to: now)!
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root) == [dayKey(1) + ".md", dayKey(0) + ".md"])
        #expect(setup.preferences.safariArchiveThrough == dayKey(0))
    }

    @MainActor
    @Test func testSafariSwitchOffAndOnRerunsButNeverOverwrites() async throws {
        let setup = try makeSafari([visit("First", daysAgo: 3)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        let url = MemoryVault(root: setup.root).historyFolder.appending(path: "Safari").appending(path: dayKey(3) + ".md")
        let original = try String(contentsOf: url, encoding: .utf8)
        try Data((original + "| 11:11 | My own line | mine.example |\n").utf8).write(to: url)
        setup.history.isSafariArchiveEnabled = false
        setup.history.isSafariArchiveEnabled = true
        #expect(setup.preferences.safariArchiveThrough == nil, "Turning it on starts a fresh first run")
        await setup.history.archiveSafariDays()
        #expect(setup.preferences.safariArchiveThrough == dayKey(1))
        #expect(try String(contentsOf: url, encoding: .utf8).contains("My own line"), "The note is left alone")
        #expect(safariNotes(in: setup.root) == [dayKey(3) + ".md"])
    }

    @MainActor
    @Test func testSafariNotesStillCountedWithTheSafariSwitchOff() async throws {
        let setup = try makeSafari([visit("Kept", daysAgo: 3)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        setup.history.isSafariArchiveEnabled = false
        #expect(setup.history.safariArchivedDays == 1, "Delete archive must still reach notes left in the vault")
    }

    @MainActor
    @Test func testSafariAfterDeleteArchiveOldDaysAreNotWrittenAgain() async throws {
        let setup = try makeSafari([visit("Gone", daysAgo: 3)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        setup.history.deleteArchive()
        #expect(setup.trash.urls.map(\.lastPathComponent) == [dayKey(3) + ".md"])
        #expect(safariNotes(in: setup.root).isEmpty)
        #expect(setup.history.safariArchivedDays == 0)
        setup.clock.value = calendar.date(byAdding: .day, value: 1, to: now)!
        await setup.history.archiveSafariDays()
        #expect(safariNotes(in: setup.root).isEmpty, "Deleted days are not written again")
    }

    @MainActor
    @Test func testSafariAThrowingSourceStopsTheRunAndKeepsThrough() async throws {
        let setup = try makeSafari([], error: .noAccess)
        setup.history.isSafariArchiveEnabled = true
        setup.preferences.safariArchiveThrough = dayKey(5)
        var notes: [String] = []
        setup.history.note = { notes.append($0) }
        await setup.history.archiveSafariDays()
        #expect(setup.preferences.safariArchiveThrough == dayKey(5))
        #expect(setup.history.safariArchiveProblem == "Turn on Full Disk Access for Nissling to archive Safari visits.")
        #expect(setup.history.safariArchiveStatus == setup.history.safariArchiveProblem)
        #expect(notes.contains { $0.hasPrefix("Safari archive:") })
    }

    @MainActor
    @Test func testSafariExcludedAndSecretVisitsAreNotInTheNote() async throws {
        let setup = try makeSafari([
            visit("Kept page", host: "news.example.org", daysAgo: 2),
            visit("Big Bank", host: "bank.example.com", daysAgo: 2),
            visit("Reset your password", host: "site.example.net", daysAgo: 2),
        ])
        var exclusions = ExclusionList()
        exclusions.domains = ["bank.example.com"]
        setup.preferences.exclusions = exclusions
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        let url = MemoryVault(root: setup.root).historyFolder.appending(path: "Safari").appending(path: dayKey(2) + ".md")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("Kept page"))
        #expect(!text.contains("Big Bank"))
        #expect(!text.contains("bank.example.com"))
        #expect(!text.contains("password"))
        #expect(!text.contains("https://"), "Never the full address")
    }

    @MainActor
    @Test func testSafariAnswerIncludesTheSafariSectionAndCountsIt() async throws {
        let setup = try makeSafari([visit("Cake recipe", host: "food.example.com", daysAgo: 4)])
        setup.history.isSafariArchiveEnabled = true
        await setup.history.archiveSafariDays()
        let day = calendar.date(byAdding: .day, value: -4, to: calendar.startOfDay(for: now))!
        let interval = DateInterval(start: day, end: day.addingTimeInterval(86_400))
        let plain = setup.history.answer(HistoryQuery.Resolved(interval: interval, isDefault: false, searchTerms: [],
                                                                isEmailTopic: false), now: now)
        #expect(plain.section.contains("Safari pages visited"))
        #expect(plain.section.contains("Cake recipe (food.example.com)"))
        #expect(plain.found == 1)
        #expect(plain.fromArchive == 1)

        let word = setup.history.answer(HistoryQuery.Resolved(interval: wide, isDefault: true, searchTerms: ["cake"],
                                                               isEmailTopic: false), now: now)
        #expect(word.section.contains("Cake recipe (food.example.com)"))
        #expect(word.found == 1)

        let email = setup.history.answer(HistoryQuery.Resolved(interval: wide, isDefault: true, searchTerms: [],
                                                                isEmailTopic: true), now: now)
        #expect(!email.section.contains("Cake recipe"))
        #expect(email.found == 0)

        setup.history.isSafariArchiveEnabled = false
        let off = setup.history.answer(HistoryQuery.Resolved(interval: interval, isDefault: false, searchTerms: [],
                                                              isEmailTopic: false), now: now)
        #expect(!off.section.contains("Cake recipe"))
    }
}
