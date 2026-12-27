import Foundation
import SQLite3

// Milestone 12a: reading Safari's own history file, on demand and read-only. Nothing is
// copied into Vexi's container; the one fallback copy lives in a temporary folder that is
// always deleted. Needs Full Disk Access, which the user grants.
struct SafariVisit: Sendable, Equatable {
    let url: String
    let title: String
    let host: String
    let time: Date
}

protocol SafariHistorySource: Sendable {
    func visits(in interval: DateInterval) throws -> [SafariVisit]
}

enum SafariHistoryError: Error, Equatable {
    case noAccess
    case missing
    case unreadable(String)
}

struct SQLiteSafariHistory: SafariHistorySource {
    static var defaultPath: String { NSHomeDirectory() + "/Library/Safari/History.db" }

    // Redirect hops and failed loads are skipped. The title belongs to the visit, not the item.
    static let sql = """
        SELECT i.url, v.title, v.visit_time FROM history_visits v JOIN history_items i ON i.id = v.history_item \
        WHERE v.visit_time >= ? AND v.visit_time < ? AND v.load_successful != 0 AND v.redirect_destination IS NULL \
        ORDER BY v.visit_time DESC LIMIT 20000
        """

    let path: String

    init(path: String = SQLiteSafariHistory.defaultPath) {
        self.path = path
    }

    private struct Busy: Error {}

    func visits(in interval: DateInterval) throws -> [SafariVisit] {
        do {
            return try read(path, interval)
        } catch is Busy {
            return try readCopy(interval)
        }
    }

    // The plain read-only open. Never immutable=1: that ignores the -wal and returns stale rows.
    private func read(_ file: String, _ interval: DateInterval) throws -> [SafariVisit] {
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(file, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else {
            // Without Full Disk Access macOS answers 23 (authorization denied).
            if opened == SQLITE_AUTH { throw SafariHistoryError.noAccess }
            if opened == SQLITE_BUSY || opened == SQLITE_LOCKED { throw Busy() }
            if opened == SQLITE_CANTOPEN, !FileManager.default.fileExists(atPath: file) { throw SafariHistoryError.missing }
            throw SafariHistoryError.unreadable("open failed (\(opened))")
        }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, Self.sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else {
            if prepared == SQLITE_AUTH { throw SafariHistoryError.noAccess }
            if prepared == SQLITE_BUSY || prepared == SQLITE_LOCKED { throw Busy() }
            throw SafariHistoryError.unreadable("query failed (\(prepared))")
        }
        sqlite3_bind_double(statement, 1, interval.start.timeIntervalSinceReferenceDate)
        sqlite3_bind_double(statement, 2, interval.end.timeIntervalSinceReferenceDate)
        var found: [SafariVisit] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                if step == SQLITE_BUSY || step == SQLITE_LOCKED { throw Busy() }
                throw SafariHistoryError.unreadable("read failed (\(step))")
            }
            let url = text(statement, 0)
            found.append(SafariVisit(url: url, title: text(statement, 1), host: Self.host(of: url),
                                     time: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2))))
        }
        return found
    }

    // The fallback when Safari holds the file: read a copy of the file and its -wal and -shm.
    private func readCopy(_ interval: DateInterval) throws -> [SafariVisit] {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.copyItem(atPath: path + suffix, toPath: folder.appending(path: "History.db" + suffix).path)
            }
        } catch {
            // Cocoa 513 is "no permission": the same missing Full Disk Access.
            if (error as NSError).code == 513 { throw SafariHistoryError.noAccess }
            throw SafariHistoryError.unreadable("copy failed")
        }
        do {
            return try read(folder.appending(path: "History.db").path, interval)
        } catch is Busy {
            throw SafariHistoryError.unreadable("history file busy")
        }
    }

    private func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    // Lower case, without a leading "www.".
    static func host(of url: String) -> String {
        var host = URL(string: url)?.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

// A made-up history for the UI and unit tests (launch argument), so no test reads the real
// file. Some visits must be dropped by the exclusions or the secret filter.
struct FakeSafariHistory: SafariHistorySource {
    static let launchArgument = "--vexi-fake-safari-history"

    let now: Date

    init(now: Date = Date()) {
        self.now = now
    }

    func visits(in interval: DateInterval) -> [SafariVisit] {
        all.filter { interval.contains($0.time) }
    }

    // The fake when the launch argument is there, else the real file.
    static func source(arguments: [String] = ProcessInfo.processInfo.arguments) -> any SafariHistorySource {
        arguments.contains(launchArgument) ? FakeSafariHistory() : SQLiteSafariHistory()
    }

    // Newest first.
    var all: [SafariVisit] {
        func visit(_ minutesAgo: Double, _ title: String, _ url: String) -> SafariVisit {
            SafariVisit(url: url, title: title, host: SQLiteSafariHistory.host(of: url),
                        time: now.addingTimeInterval(-minutesAgo * 60))
        }
        return [
            visit(5, "Swift concurrency explained - YouTube", "https://www.youtube.com/watch?v=swift001"),
            visit(30, "Swift actors in practice - YouTube", "https://www.youtube.com/watch?v=swift002"),
            visit(60, "Tax return deadlines | Example Bank", "https://example-excluded.com/tax/deadlines"),
            visit(90, "Café crème recipe", "https://www.recipes.example.org/cafe-creme"),
            visit(120, "Cats being silly - YouTube", "https://www.youtube.com/watch?v=cats003"),
            visit(180, "Account page", "https://accounts.example.net/home?token=sk-abcdef1234567890ABCDEF"),
            visit(60 * 24 + 10, "Tariffs explained - BBC News", "https://www.bbc.co.uk/news/business-1001"),
            visit(60 * 24 + 40, "Election results - BBC News", "https://www.bbc.co.uk/news/politics-1002"),
            visit(60 * 24 * 2, "Weather for Leeds - BBC Weather", "https://www.bbc.co.uk/weather/2644688"),
            visit(60 * 24 * 3, "Apple Developer Documentation", "https://developer.apple.com/documentation"),
            visit(60 * 24 * 4, "Swift Evolution proposals", "https://github.com/swiftlang/swift-evolution"),
            visit(60 * 24 * 6, "Sourdough starter guide", "https://www.recipes.example.org/sourdough"),
            visit(60 * 24 * 9, "Tariffs and trade - The Guardian", "https://www.theguardian.com/business/tariffs"),
            visit(60 * 24 * 12, "Wikipedia: Safari (web browser)", "https://en.wikipedia.org/wiki/Safari_(web_browser)"),
            visit(60 * 24 * 40, "Old tariffs essay - YouTube", "https://www.youtube.com/watch?v=old004"),
        ]
    }
}
