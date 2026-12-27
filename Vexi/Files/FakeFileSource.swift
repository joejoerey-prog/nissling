import Foundation

// A made-up disk selected by the UI tests' launch argument (only with --vexi-test-preferences)
// and used by the unit tests, so no test ever searches or opens the user's real files. It
// records opens instead of opening. Some items must be hidden by the exclusions, the secret
// filter or the search roots.
actor FakeFileSource: FileSource {
    static let launchArgument = "--vexi-fake-files"

    nonisolated let home = URL(fileURLWithPath: "/Users/fake", isDirectory: true)
    nonisolated let hasFullDiskAccess: Bool
    private(set) var opened: [URL] = []
    private(set) var revealed: [URL] = []
    private(set) var copied: [URL] = []
    private(set) var searches = 0
    private let items: [FoundItem]
    // Items with the days Spotlight would list them as used (UTC midnights, as in the real index).
    private let usedItems: [(item: FoundItem, days: [Date])]

    init(items: [FoundItem] = FakeFileSource.canned, fullDiskAccess: Bool = false, now: Date = Date()) {
        self.items = items
        usedItems = FakeFileSource.cannedUsed(now: now)
        hasFullDiskAccess = fullDiskAccess
    }

    func used(in interval: DateInterval, roots: [URL]) -> [FoundItem] {
        let range = FileRules.usedDayRange(for: interval)
        return usedItems.filter { entry in entry.days.contains { $0 >= range.start && $0 < range.end } }.map(\.item)
    }

    func search(words: [String], in roots: [URL], noise: [String]) -> [FoundItem] {
        searches += 1
        return items.filter { FileRules.matches($0.name, words: words) }
    }

    nonisolated func usualFolder(_ place: FileQuery.Place) -> URL? {
        FileRules.usualFolder(place, home: home, screenshotLocation: nil)
    }

    func open(_ url: URL) -> Bool {
        opened.append(url)
        return true
    }

    func reveal(_ url: URL) { revealed.append(url) }

    func copyPath(_ url: URL) { copied.append(url) }

    static func item(_ path: String, _ kind: FoundItem.Kind = .file) -> FoundItem {
        FoundItem(url: URL(fileURLWithPath: path, isDirectory: kind != .file), kind: kind)
    }

    // Used today, yesterday and 3 days ago; lastUsed is the latest use. Some must be filtered out.
    static func cannedUsed(now: Date, calendar: Calendar = .current) -> [(item: FoundItem, days: [Date])] {
        func day(_ back: Int) -> Date {
            let local = calendar.date(byAdding: .day, value: -back, to: now) ?? now
            return FileRules.usedDayStamp(for: local, calendar: calendar)
        }
        func at(_ back: Int, hour: Int) -> Date {
            let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -back, to: now) ?? now)
            return calendar.date(byAdding: .hour, value: hour, to: start) ?? start
        }
        func entry(_ path: String, _ kind: FoundItem.Kind = .file, used: Date, days: [Int]) -> (item: FoundItem, days: [Date]) {
            (FoundItem(url: URL(fileURLWithPath: path, isDirectory: kind != .file), kind: kind, modified: used, lastUsed: used),
             days.map(day))
        }
        return [
            entry("/Users/fake/Documents/Budget 2026.xlsx", used: at(0, hour: 9), days: [0, 3]),
            entry("/Users/fake/Documents/Tax Return 2025.pdf", used: at(1, hour: 15), days: [1]),
            entry("/Users/fake/Desktop/meeting notes.txt", used: at(3, hour: 11), days: [3]),
            entry("/Users/fake/Pictures/holiday.png", used: at(0, hour: 8), days: [0, 1]),
            entry("/Users/fake/Projects/vexi", .folder, used: at(0, hour: 7), days: [0]),
            entry("/Applications/Safari.app", .app, used: at(0, hour: 6), days: [0]),
            entry("/Users/fake/.aws/notes.txt", used: at(0, hour: 5), days: [0]),
            entry("/Users/fake/Projects/vexi/node_modules/pkg/readme.md", used: at(0, hour: 4), days: [0]),
        ]
    }

    static let canned: [FoundItem] = [
        item("/Applications/Safari.app", .app),
        item("/Users/fake/Documents/Tax Return 2025.pdf"),
        item("/Users/fake/Desktop/tax notes.txt"),
        item("/Users/fake/Projects/vexi", .folder),
        item("/Users/fake/Projects/vexi/.env"),
        item("/Users/fake/.aws/tax-credentials"),
        item("/Users/fake/Documents/tax passwords.txt"),
        item("/Users/fake/Keys/tax.pem"),
        item("/Volumes/Backup/Backups.backupdb/tax.pdf"),
        item("/Users/fake/Pictures/Screenshots", .folder),
    ]
}
