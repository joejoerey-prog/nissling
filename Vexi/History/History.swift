import Foundation
import Observation

// Milestone 6: Vexi's diary of your day, shared by watching (which writes finished
// stretches), the chat (history questions), comments (today's summary) and Settings
// (search, review, delete). Off by default. Kept in Vexi's own container and never sent
// to a cloud model; old entries are deleted after the retention limit. With the archive on
// (Milestone 6b), each whole day is first written as a note in the memory vault's
// Vexi/History folder, and only deleted from here after that write is verified.
@MainActor
@Observable
final class History {
    static let testFolderArgument = "--vexi-test-history-folder"
    // UI tests: seeds days 10, 9 and 3 days ago with a few stretches, so the archive has
    // something to write (Milestone 6b), and sets "Keep for" to 30 days so the launch
    // clean-up doesn't delete them before the test switches the archive on.
    static let seedOldArgument = "--vexi-seed-old-history"
    nonisolated static let retentionChoices = [1, 7, 30]
    static let pruneInterval: Duration = .seconds(60 * 60)

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            preferences.isHistoryEnabled = isEnabled
            note?(isEnabled ? "History: on." : "History: off; what's stored stays until it's deleted or expires.")
            refresh()
        }
    }

    var retentionDays: Int {
        didSet {
            guard retentionDays != oldValue else { return }
            preferences.historyRetentionDays = retentionDays
            prune()
        }
    }

    // Save Old History to My Memory Vault (6b); off by default.
    var isArchiveEnabled: Bool {
        didSet {
            guard isArchiveEnabled != oldValue else { return }
            preferences.isHistoryArchiveEnabled = isArchiveEnabled
            note?(isArchiveEnabled ? "History archive: on." : "History archive: off; notes already written stay in the vault.")
            prune()
        }
    }

    // Save Safari visits in the archive too (12a stage 2); off by default. It only works
    // while Safari history (Settings → Privacy) and the archive above are also on.
    var isSafariArchiveEnabled: Bool {
        didSet {
            guard isSafariArchiveEnabled != oldValue else { return }
            preferences.isSafariArchiveEnabled = isSafariArchiveEnabled
            note?(isSafariArchiveEnabled ? "Safari archive: on." : "Safari archive: off; notes already written stay in the vault.")
            if isSafariArchiveEnabled {
                // A fresh first run: the last 30 days again. Existing notes are never overwritten.
                preferences.safariArchiveThrough = nil
                Task { await archiveSafariDays() }
            }
            refresh()
        }
    }

    // Why the archive couldn't do its job, for Settings; nil when all is well.
    private(set) var archiveProblem: String?
    private(set) var archivedDays = 0
    private(set) var archiveLastWritten: Date?
    // After "Archive now": how many notes it wrote and how many were already there.
    private(set) var archiveNowResult: String?

    private(set) var safariArchiveProblem: String?
    private(set) var safariArchivedDays = 0

    // Today's entries, newest first, for Settings; refreshed after each change.
    private(set) var today: [HistoryEntry] = []
    private(set) var count = 0
    private(set) var problem: String?

    // A line for the diagnostics log; never an app name or title.
    @ObservationIgnored var note: ((String) -> Void)?
    @ObservationIgnored let fileURL: URL?
    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let store: HistoryStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pruneTask: Task<Void, Never>?
    // The memory vault's root folder, if one is chosen; set by the app delegate (6b).
    @ObservationIgnored var vaultRoot: () -> URL? = { nil }
    // Moves a note to the Bin; unit tests replace it.
    @ObservationIgnored var moveToBin: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    @ObservationIgnored private var archive: HistoryArchive?
    // Reads Safari's visits; set by the app delegate. nil means no Safari archiving.
    @ObservationIgnored var safariSource: (any SafariHistorySource)?
    @ObservationIgnored private var safariArchive: SafariArchive?
    @ObservationIgnored private var isArchivingSafari = false
    @ObservationIgnored private let calendar: Calendar

    init(preferences: VexiPreferences, fileURL: URL?, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.preferences = preferences
        self.fileURL = fileURL
        self.now = now
        self.calendar = calendar
        isEnabled = preferences.isHistoryEnabled
        if ProcessInfo.processInfo.arguments.contains(VexiPreferences.testPreferencesArgument),
           ProcessInfo.processInfo.arguments.contains(Self.seedOldArgument) {
            preferences.historyRetentionDays = 30
        }
        isArchiveEnabled = preferences.isHistoryArchiveEnabled
        isSafariArchiveEnabled = preferences.isSafariArchiveEnabled
        archiveLastWritten = preferences.historyArchiveLastWritten
        retentionDays = preferences.historyRetentionDays
        var opened: HistoryStore?
        do {
            opened = try HistoryStore(fileURL: fileURL)
        } catch {
            problem = "Nissling couldn't open its history file, so nothing is being kept."
        }
        store = opened
        if ProcessInfo.processInfo.arguments.contains(VexiPreferences.testPreferencesArgument),
           ProcessInfo.processInfo.arguments.contains(Self.seedOldArgument) {
            seedOldDays()
        }
        prune()
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pruneInterval)
                self?.prune()
            }
        }
    }

    private func seedOldDays() {
        guard let store else { return }
        let today = calendar.startOfDay(for: now())
        for (daysAgo, rows) in [(10, [("Lightroom Classic", "Smith wedding – Develop"), ("Safari", "Big Bank")]),
                                (9, [("Xcode", "Vexi.xcodeproj")]),
                                (3, [("Mail", "Re: Smith wedding quote")])] {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
            for (offset, row) in rows.enumerated() {
                let start = day.addingTimeInterval(TimeInterval(9 * 3600 + offset * 1800))
                try? store.add(HistoryEntry(appName: row.0, title: row.1, start: start,
                                            end: start.addingTimeInterval(20 * 60), kind: .app))
            }
        }
    }

    // Where the diary lives: Vexi's own Application Support folder (inside its sandbox
    // container), or a throwaway folder for UI tests.
    static func defaultFileURL(arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let testing = arguments.contains(testFolderArgument) && arguments.contains(VexiPreferences.testPreferencesArgument)
        let folder = support.appending(path: testing ? "VexiTestHistory" : AppFolder.name(in: support, suffix: " History"), directoryHint: .isDirectory)
        if testing, arguments.contains(VexiPreferences.resetPreferencesArgument) {
            try? FileManager.default.removeItem(at: folder)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "History.sqlite")
    }

    // A finished stretch from watching. Nothing is written while history is off.
    func record(_ entry: ActivityLog.Entry, end: Date) {
        guard isEnabled, let store, end > entry.start else { return }
        do {
            try store.add(HistoryEntry(entry, end: end))
        } catch {
            note?("History: couldn't save an entry.")
        }
        refresh()
    }

    func entries(in interval: DateInterval) -> [HistoryEntry] {
        store?.entries(in: interval) ?? []
    }

    func search(_ text: String) -> [HistoryEntry] {
        store?.search(text) ?? []
    }

    func todaySummary() -> String? {
        guard isEnabled else { return nil }
        let start = calendar.startOfDay(for: now())
        return HistoryQuery.todaySummary(entries(in: DateInterval(start: start, end: now())), now: now())
    }

    func delete(_ entry: HistoryEntry) {
        try? store?.delete(entry.id)
        refresh()
    }

    func forgetToday() {
        try? store?.deleteStarted(from: calendar.startOfDay(for: now()))
        note?("History: today forgotten.")
        refresh()
    }

    func forgetEverything() {
        try? store?.deleteAll()
        note?("History: everything forgotten.")
        refresh()
    }

    // Deletes entries older than the retention limit; runs at launch and hourly. With the
    // archive on, only whole days leave, and only after their note is safely in the vault.
    func prune() {
        let cutoff = calendar.date(byAdding: .day, value: -retentionDays, to: now()) ?? now()
        if isArchiveEnabled {
            archiveExpiredDays(before: cutoff)
        } else {
            archiveProblem = nil
            try? store?.deleteStarted(before: cutoff)
        }
        refresh()
        if canArchiveSafari { Task { await archiveSafariDays() } }
    }

    // MARK: - The archive (Milestone 6b)

    // Days whose whole length is older than the cutoff are written to the vault, one note
    // each, and each is deleted from the diary only after its note has been verified.
    // The first failure stops everything: nothing is deleted unarchived.
    private func archiveExpiredDays(before cutoff: Date) {
        guard let store else { return }
        guard let archive = openArchive() else { return }
        let boundary = calendar.startOfDay(for: cutoff)
        let old = store.entries(in: DateInterval(start: .distantPast, end: boundary), limit: 100_000)
            .filter { $0.start < boundary }
        for (day, entries) in groupedByDay(old) {
            do {
                let result = try archive.write(day: day, entries: entries, calendar: calendar)
                for entry in entries { try store.delete(entry.id) }
                if result == .written { noteWritten(day, count: entries.count) }
            } catch {
                archiveProblem = Self.message(for: error)
                note?("History archive: couldn't write a day, so nothing more was deleted.")
                return
            }
        }
        archiveProblem = nil
    }

    // Writes a note for every complete past day still in the diary that has none yet. It
    // never deletes anything: those days leave the diary on the normal schedule.
    func archiveNow() {
        guard isArchiveEnabled, let store, let archive = openArchive() else { return }
        let today = calendar.startOfDay(for: now())
        let past = store.entries(in: DateInterval(start: .distantPast, end: today), limit: 100_000)
            .filter { $0.start < today }
        var written = 0
        var alreadyThere = 0
        for (day, entries) in groupedByDay(past) {
            do {
                switch try archive.write(day: day, entries: entries, calendar: calendar) {
                case .written:
                    written += 1
                    noteWritten(day, count: entries.count)
                case .alreadyThere:
                    alreadyThere += 1
                }
            } catch {
                archiveProblem = Self.message(for: error)
                archiveNowResult = nil
                return
            }
        }
        archiveProblem = nil
        archiveNowResult = written == 0 && alreadyThere == 0 ? "There are no complete past days in the diary to archive."
            : "Wrote \(written) note\(written == 1 ? "" : "s"); \(alreadyThere) already existed and were left alone."
        refresh()
    }

    // Moves Vexi's history notes to the Bin. Nothing else in the vault is touched.
    func deleteArchive() {
        guard let archive = openArchive() else { return }
        archive.moveToBin = moveToBin
        do {
            try archive.trashAll()
            archiveProblem = nil
            archiveNowResult = nil
            note?("History archive: notes moved to the Bin.")
        } catch {
            archiveProblem = "Nissling couldn't move the history notes to the Bin."
        }
        // Deleted days are not written again: safariArchiveThrough stays where it is.
        if let safari = openSafariArchive(readOnly: true) {
            safari.moveToBin = moveToBin
            do {
                try safari.trashAll()
            } catch {
                archiveProblem = "Nissling couldn't move the Safari notes to the Bin."
            }
        }
        refresh()
    }

    // Days still in the diary plus archived days not in it. A day in both (after Archive
    // now, until it expires) comes from the diary, so nothing is counted twice.
    func allEntries(in interval: DateInterval) -> [HistoryEntry] {
        let diary = entries(in: interval)
        lastArchiveHits = 0
        guard isArchiveEnabled, let archive = openArchive(readOnly: true) else { return diary }
        let diaryDays = Set(diary.map { HistoryArchive.dayKey($0.start, calendar: calendar) })
        let archived = archive.entries(in: interval)
            .filter { !diaryDays.contains(HistoryArchive.dayKey($0.start, calendar: calendar)) }
        lastArchiveHits = archived.count
        return (diary + archived).sorted { $0.start < $1.start }
    }

    // The same for a word search: matching titles in the diary and the archive.
    func allSearch(_ text: String, in interval: DateInterval) -> [HistoryEntry] {
        let diary = store?.search(text, in: interval, limit: 500) ?? []
        lastArchiveHits = 0
        guard isArchiveEnabled, let archive = openArchive(readOnly: true) else { return diary.sorted { $0.start < $1.start } }
        let diaryDays = Set(entries(in: interval).map { HistoryArchive.dayKey($0.start, calendar: calendar) })
        let archived = archive.search(text, in: interval)
            .filter { !diaryDays.contains(HistoryArchive.dayKey($0.start, calendar: calendar)) }
        lastArchiveHits = archived.count
        return (diary + archived).sorted { $0.start < $1.start }
    }

    // Entries added from the archive by the last allEntries or allSearch, for the log.
    @ObservationIgnored private(set) var lastArchiveHits = 0

    // Everything a history question needs: the prompt section and how many stretches were
    // found (and how many of them came from the archive). Word questions search titles
    // across the diary and the archive; the rest list the stretches of the time asked about.
    func answer(_ resolved: HistoryQuery.Resolved, now: Date) -> (section: String, found: Int, fromArchive: Int) {
        let searching = !resolved.searchTerms.isEmpty || resolved.isEmailTopic
        guard searching else {
            let entries = allEntries(in: resolved.interval)
            let safari = safariRows(in: resolved.interval, terms: [])
            return (HistoryQuery.promptSection(entries, interval: resolved.interval, now: now, calendar: calendar)
                        + safariText(safari),
                    entries.count + safari.count, lastArchiveHits + safari.count)
        }
        let interval = resolved.isDefault ? HistoryQuery.allTime(now: now, calendar: calendar) : resolved.interval
        var entries = resolved.searchTerms.isEmpty
            ? allEntries(in: interval) : allSearch(resolved.searchTerms.joined(separator: " "), in: interval)
        if resolved.isEmailTopic { entries = entries.filter { HistoryQuery.isMailApp($0.appName) } }
        let section = HistoryQuery.searchPromptSection(entries, interval: interval, terms: resolved.searchTerms,
                                                       isEmailTopic: resolved.isEmailTopic,
                                                       isAnyTime: resolved.isDefault, calendar: calendar)
        let safari = resolved.isEmailTopic ? [] : safariRows(in: interval, terms: resolved.searchTerms)
        return (section + safariText(safari), entries.count + safari.count, lastArchiveHits + safari.count)
    }

    // Archived Safari visits for the time asked about (the newest 50), when both archive
    // switches are on.
    private func safariRows(in interval: DateInterval, terms: [String]) -> [SafariArchiveRow] {
        guard isArchiveEnabled, isSafariArchiveEnabled, let safari = openSafariArchive(readOnly: true) else { return [] }
        let rows = terms.isEmpty ? safari.rows(in: interval, calendar: calendar)
            : safari.search(terms, in: interval, calendar: calendar)
        return Array(rows.suffix(50))
    }

    private func safariText(_ rows: [SafariArchiveRow]) -> String {
        rows.isEmpty ? "" : "\n\n" + HistoryQuery.safariSection(rows, calendar: calendar)
    }

    // The status line in Settings.
    var archiveStatus: String {
        if let archiveProblem { return archiveProblem }
        guard archivedDays > 0 else { return "No days archived yet." }
        let days = "\(archivedDays) day\(archivedDays == 1 ? "" : "s") archived in your History folder"
        guard let written = archiveLastWritten else { return days }
        let sameDay = calendar.isDate(written, inSameDayAs: now())
        let when = written.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened)
        return days + ", last written \(sameDay ? "" : "on ")\(when)" + (sameDay ? " today" : "")
    }

    // MARK: - Safari visits in the archive (Milestone 12a stage 2)

    // Safari visits are archived only while Safari history, the archive and its own switch
    // are all on and a source is set.
    var canArchiveSafari: Bool {
        preferences.isSafariHistoryEnabled && isArchiveEnabled && isSafariArchiveEnabled && safariSource != nil
    }

    // Writes a note for each whole day from the last run (at most 30 days back) up to
    // yesterday, oldest first. The first failure stops the run without moving the saved day
    // on, so that day is tried again next time.
    func archiveSafariDays() async {
        guard canArchiveSafari, !isArchivingSafari, let source = safariSource, let archive = openSafariArchive() else { return }
        isArchivingSafari = true
        defer {
            isArchivingSafari = false
            refresh()
        }
        let today = calendar.startOfDay(for: now())
        let earliest = calendar.date(byAdding: .day, value: -30, to: today) ?? today
        var day = earliest
        if let key = preferences.safariArchiveThrough, let through = HistoryArchive.date(fromKey: key, calendar: calendar),
           let next = calendar.date(byAdding: .day, value: 1, to: through) {
            day = max(next, earliest)
        }
        var written = 0
        while day < today {
            guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { return }
            let interval = DateInterval(start: day, end: end)
            let read = await Task.detached { Result { try source.visits(in: interval) } }.value
            guard canArchiveSafari else { return }
            let visits: [SafariVisit]
            switch read {
            case .success(let found): visits = found
            case .failure(let error):
                switch error as? SafariHistoryError {
                case .noAccess?: safariArchiveProblem = "Turn on Full Disk Access for Nissling to archive Safari visits."
                case .missing?: safariArchiveProblem = "Safari's history file wasn't found."
                default: safariArchiveProblem = "Nissling couldn't read Safari's history, so nothing more was archived."
                }
                note?("Safari archive: couldn't read Safari's history, so nothing more was archived.")
                return
            }
            let rows = SafariArchive.rows(for: visits, excludedDomains: preferences.exclusions.domains)
            if !rows.isEmpty {
                do {
                    if try archive.write(day: day, rows: rows, calendar: calendar) == .written { written += 1 }
                } catch {
                    safariArchiveProblem = Self.message(for: error)
                    note?("Safari archive: couldn't write a day, so nothing more was archived.")
                    return
                }
            }
            preferences.safariArchiveThrough = HistoryArchive.dayKey(day, calendar: calendar)
            day = end
        }
        safariArchiveProblem = nil
        if written > 0 { note?("Safari archive: wrote \(written) note\(written == 1 ? "" : "s").") }
    }

    // The status line for Safari in Settings.
    var safariArchiveStatus: String {
        if let safariArchiveProblem { return safariArchiveProblem }
        guard safariArchivedDays > 0 else { return "No Safari days archived yet." }
        return "\(safariArchivedDays) Safari day\(safariArchivedDays == 1 ? "" : "s") archived in your History/Safari folder"
    }

    // The Safari notes folder inside the history folder, or nil with safariArchiveProblem set.
    private func openSafariArchive(readOnly: Bool = false) -> SafariArchive? {
        guard let root = vaultRoot() else {
            if !readOnly { safariArchiveProblem = "Choose a memory folder first (Settings → Memory)." }
            return nil
        }
        let vault = MemoryVault(root: root)
        guard vault.isReachable else {
            if !readOnly { safariArchiveProblem = "Nissling can't find your memory folder, so Safari visits aren't being archived." }
            return nil
        }
        let folder = vault.historyFolder.appending(path: "Safari", directoryHint: .isDirectory)
        if let safariArchive, safariArchive.folder == folder {
            safariArchive.moveToBin = moveToBin
            return safariArchive
        }
        let opened = SafariArchive(folder: folder)
        opened.moveToBin = moveToBin
        safariArchive = opened
        return opened
    }

    // The archive in the memory vault's Vexi/History folder, or nil with archiveProblem set.
    private func openArchive(readOnly: Bool = false) -> HistoryArchive? {
        guard let root = vaultRoot() else {
            if !readOnly { archiveProblem = "Choose a memory folder first (Settings → Memory)." }
            return nil
        }
        let vault = MemoryVault(root: root)
        guard vault.isReachable else {
            if !readOnly { archiveProblem = "Nissling can't find your memory folder, so history is being kept here for now." }
            return nil
        }
        if let archive, archive.folder == vault.historyFolder { return archive }
        let indexURL = fileURL?.deletingLastPathComponent().appending(path: "History-archive-index.sqlite")
        let opened = HistoryArchive(folder: vault.historyFolder, indexFileURL: indexURL)
        opened.moveToBin = moveToBin
        archive = opened
        return opened
    }

    private func groupedByDay(_ entries: [HistoryEntry]) -> [(day: Date, entries: [HistoryEntry])] {
        Dictionary(grouping: entries) { calendar.startOfDay(for: $0.start) }
            .map { (day: $0.key, entries: $0.value.sorted { $0.start < $1.start }) }
            .sorted { $0.day < $1.day }
    }

    private func noteWritten(_ day: Date, count: Int) {
        archiveLastWritten = now()
        preferences.historyArchiveLastWritten = archiveLastWritten
        note?("History archive: wrote \(HistoryArchive.dayKey(day, calendar: calendar)) (\(count) entries).")
    }

    private static func message(for error: Error) -> String {
        switch error as? HistoryArchive.ArchiveError {
        case .cannotCreateFolder?: "Nissling couldn't create the History folder in your memory folder, so history is being kept here for now."
        case .cannotWrite?: "Nissling couldn't write a history note to your memory folder, so history is being kept here for now."
        case .verifyFailed?: "A history note didn't read back correctly, so Nissling kept that day here instead of deleting it."
        case .existingNoteIsEmpty(let name)?: "The note \(name) already exists but holds no history, so Nissling kept that day. Move the note aside and it will be written again."
        case nil: "Nissling couldn't archive its history, so nothing was deleted."
        }
    }

    var sizeText: String {
        guard let path = fileURL?.path(percentEncoded: false),
              let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int else { return "empty" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func refresh() {
        let start = calendar.startOfDay(for: now())
        today = entries(in: DateInterval(start: start, end: now().addingTimeInterval(1))).reversed()
        count = store?.count ?? 0
        archivedDays = isArchiveEnabled ? (openArchive(readOnly: true)?.refresh(calendar: calendar) ?? 0) : 0
        // Counted even with the Safari switch off: its notes stay, and Delete archive must reach them.
        safariArchivedDays = isArchiveEnabled ? (openSafariArchive(readOnly: true)?.noteNames().count ?? 0) : 0
    }
}
