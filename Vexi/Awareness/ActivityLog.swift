import Foundation

// What Vexi has seen while watching: which app was in front, its window title when
// titles are on, and when. Kept in memory only, for the last 30 minutes; it is never
// written to disk.
struct ActivityLog: Equatable, Sendable {
    static let window: TimeInterval = 30 * 60
    static let excludedName = "An excluded app"
    static let awayName = "Away (screen locked)"
    static let hiddenTitle = "(hidden)"
    static let maxTitleLength = 120

    struct Entry: Identifiable, Equatable, Sendable {
        let id: UUID
        // The app's name, or "An excluded app" with no bundle id.
        let appName: String
        let bundleID: String?
        // The front window's cleaned title; nil when titles are off or unavailable.
        let title: String?
        let start: Date
        // Time away from the Mac (Milestone 5e): the screen locked or the Mac asleep.
        var isAway = false

        var isExcluded: Bool { bundleID == nil && !isAway }
    }

    private(set) var entries: [Entry] = []

    // Records the app now in front and, optionally, its window title. Repeats of what's
    // already in front are ignored; an excluded app or window is recorded without its
    // name, bundle id or title. Returns true when this moves onto an excluded app or
    // window from something that wasn't excluded (or from nothing).
    @discardableResult
    mutating func record(appName: String, bundleID: String, title: String? = nil, isExcluded: Bool, at date: Date) -> Bool {
        let name = isExcluded ? Self.excludedName : appName
        let id: String? = isExcluded ? nil : bundleID
        let shownTitle = isExcluded ? nil : title.flatMap(Self.cleanTitle)
        let previous = entries.last
        if let last = previous, last.appName == name, last.bundleID == id, last.title == shownTitle { return false }
        entries.append(Entry(id: UUID(), appName: name, bundleID: id, title: shownTitle, start: date))
        trim(now: date)
        return isExcluded && previous?.isExcluded != true
    }

    // Records that the user went away, so the time doesn't count towards the app that
    // was in front. A repeat while already away is ignored.
    mutating func recordAway(at date: Date) {
        guard entries.last?.isAway != true else { return }
        entries.append(Entry(id: UUID(), appName: Self.awayName, bundleID: nil, title: nil, start: date, isAway: true))
        trim(now: date)
    }

    // Trims the title, hides one that looks like it holds a secret (the same checks as
    // memory), and shortens a long one. An empty title becomes nil.
    static func cleanTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if SecretFilter.containsSecret(trimmed) { return hiddenTitle }
        guard trimmed.count > maxTitleLength else { return trimmed }
        return String(trimmed.prefix(maxTitleLength - 1)) + "…"
    }

    // Drops entries that ended more than 30 minutes ago. The newest entry is still in
    // front, so it always stays.
    mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        while entries.count > 1, entries[1].start < cutoff {
            entries.removeFirst()
        }
    }

    mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    mutating func clear() {
        entries.removeAll()
    }

    // How long an entry was (or has been) in front.
    func duration(of entry: Entry, now: Date) -> TimeInterval {
        guard let index = entries.firstIndex(of: entry) else { return 0 }
        let end = entries.indices.contains(index + 1) ? entries[index + 1].start : now
        return max(0, end.timeIntervalSince(entry.start))
    }
}
