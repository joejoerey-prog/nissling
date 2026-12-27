import AppKit

// The real disk: Spotlight first (names only), and a time-boxed folder walk only when
// Spotlight can't start or finds nothing, such as on a volume it doesn't index. Search
// runs only when asked; nothing is indexed or watched in the background.
struct SpotlightFileSource: FileSource {
    static let timeout: Duration = .seconds(5)

    var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    // macOS lets only apps with Full Disk Access open these files. The system one first: the
    // per-user one doesn't exist on every Mac (macOS 27.2). Each is opened and closed at once;
    // nothing is read from it.
    static func accessProbes(home: URL) -> [String] {
        ["/Library/Application Support/com.apple.TCC/TCC.db",
         home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path]
    }

    var hasFullDiskAccess: Bool {
        Self.accessProbes(home: home).contains { path in
            let descriptor = Darwin.open(path, O_RDONLY)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }

    // NSMetadataQuery throws on an AND with one subpredicate, so one word gets a plain predicate.
    static func predicate(words: [String]) -> NSPredicate {
        let parts = words.map { NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\($0)*") }
        return parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    func search(words: [String], in roots: [URL], noise: [String]) async -> [FoundItem] {
        guard !words.isEmpty else { return [] }
        var hits = await SpotlightRun().run(predicate: Self.predicate(words: words), roots: roots) ?? []
        // A newer search replaced this one: skip the slow folder walk too.
        guard !Task.isCancelled else { return [] }
        if hits.isEmpty {
            // A child task, so a newer "/search" keystroke cancels the walk too.
            async let walked = Self.walk(words: words, roots: roots, home: home, noise: noise)
            hits = await walked
        }
        return hits.map(Self.item)
    }

    // Used on a day in the interval, by `kMDItemUsedDates` (one entry per day used). No folder walk.
    func used(in interval: DateInterval, roots: [URL]) async -> [FoundItem] {
        let range = FileRules.usedDayRange(for: interval)
        let predicate = NSPredicate(format: "%K >= %@ AND %K < %@", "kMDItemUsedDates", range.start as NSDate,
                                    "kMDItemUsedDates", range.end as NSDate)
        let hits = await SpotlightRun().run(predicate: predicate, roots: roots) ?? []
        return hits.map(Self.item)
    }

    // One raw hit: the path and the dates Spotlight gave (nil from the folder walk).
    struct Hit: Sendable {
        let url: URL
        var modified: Date? = nil
        var lastUsed: Date? = nil
    }

    func usualFolder(_ place: FileQuery.Place) -> URL? {
        let location = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let folder = FileRules.usualFolder(place, home: home, screenshotLocation: location)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    func open(_ url: URL) async -> Bool {
        await MainActor.run { NSWorkspace.shared.open(url) }
    }

    func reveal(_ url: URL) async {
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func copyPath(_ url: URL) async {
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
    }

    private static func item(_ hit: Hit) -> FoundItem {
        let values = try? hit.url.resourceValues(forKeys: [.isApplicationKey, .isDirectoryKey, .isPackageKey,
                                                           .contentModificationDateKey])
        // A package such as a .pages or .numbers document is a file to the user, not a folder.
        let folder = values?.isDirectory == true && values?.isPackage != true
        let kind: FoundItem.Kind = values?.isApplication == true ? .app : (folder ? .folder : .file)
        return FoundItem(url: hit.url, kind: kind, modified: hit.modified ?? values?.contentModificationDate, lastUsed: hit.lastUsed)
    }

    // Skips hidden files, package contents, excluded and noise folders, and stops after the
    // time limit or the scan limit.
    private static func walk(words: [String], roots: [URL], home: URL, noise: [String]) -> [Hit] {
        let deadline = ContinuousClock.now + timeout
        var found: [Hit] = []
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = walker.nextObject() as? URL {
                if found.count >= FileRules.scanLimit || ContinuousClock.now > deadline || Task.isCancelled { return found }
                if FileRules.isExcluded(url, home: home) || FileRules.isNoiseName(url.lastPathComponent, noise: noise) {
                    walker.skipDescendants()
                } else if FileRules.matches(url.lastPathComponent, words: words) {
                    found.append(Hit(url: url))
                }
            }
        }
        return found
    }
}

// One Spotlight query. Apple's docs say NSMetadataQuery runs on the main thread, and the
// chat sends one message at a time, so only one query runs at once.
@MainActor
private final class SpotlightRun: NSObject {
    private let query = NSMetadataQuery()
    private var continuation: CheckedContinuation<[SpotlightFileSource.Hit]?, Never>?
    private var started = false

    // The hits found, or nil when Spotlight couldn't start.
    func run(predicate: NSPredicate, roots: [URL]) async -> [SpotlightFileSource.Hit]? {
        query.predicate = predicate
        let wholeDisk = roots.map(\.path) == ["/"]
        query.searchScopes = wholeDisk ? [NSMetadataQueryLocalComputerScope] : roots
        NotificationCenter.default.addObserver(self, selector: #selector(gathered),
                                               name: .NSMetadataQueryDidFinishGathering, object: query)
        // A cancelled search stops the query at once; the caller throws the hits away.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                started = query.start()
                guard started else { return finish() }
                if Task.isCancelled { return finish() }
                Task { [weak self] in
                    try? await Task.sleep(for: SpotlightFileSource.timeout)
                    self?.finish()
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish() }
        }
    }

    // Arrives from NotificationCenter; the results are read back on the main actor.
    @objc nonisolated private func gathered(_ notification: Notification) {
        Task { @MainActor in self.finish() }
    }

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        query.stop()
        NotificationCenter.default.removeObserver(self)
        guard started else { return continuation.resume(returning: nil) }
        let count = min(query.resultCount, FileRules.scanLimit)
        let hits = (0..<count).compactMap { index -> SpotlightFileSource.Hit? in
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return nil }
            return SpotlightFileSource.Hit(url: URL(fileURLWithPath: path),
                                           modified: item.value(forAttribute: NSMetadataItemContentModificationDateKey) as? Date,
                                           lastUsed: item.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date)
        }
        continuation.resume(returning: hits)
    }
}
