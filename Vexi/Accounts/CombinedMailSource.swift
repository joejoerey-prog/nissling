import AppKit
import Foundation

// What CombinedMailSource needs from Mail's own files. MailFileSource is the real one;
// tests use a fake so they never touch ~/Library/Mail.
protocol MailFileReading: Sendable {
    func recentHeaders(limit: Int) throws -> [MailFileHeader]
    func unread(limit: Int) throws -> [MailFileMessage]
    func newest(from sender: String?) throws -> MailFileMessage?
    func lastSynced() -> Date?
}

extension MailFileSource: MailFileReading {}

// Milestone 14b2: reads Mail's files first, so Mail can stay closed, and asks Mail itself
// (the fallback) when the files can't be read. Vexi never starts Mail. Mail text stays local
// and is never logged.
struct CombinedMailSource: MailSource {
    let files: any MailFileReading
    let fallback: any MailSource
    let isMailRunning: @Sendable () async -> Bool

    init(files: any MailFileReading, fallback: any MailSource,
         isMailRunning: @escaping @Sendable () async -> Bool = CombinedMailSource.mailIsRunning) {
        self.files = files
        self.fallback = fallback
        self.isMailRunning = isMailRunning
    }

    static func mailIsRunning() async -> Bool {
        await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty }
    }

    func recentMessages(limit: Int) async throws -> [MailItem] {
        let files = files
        do {
            // SQLite and the folder walk block, so they run off the caller's thread.
            return try await Task.detached { try files.recentHeaders(limit: limit).map(\.item) }.value
        } catch let error as MailFileError {
            return try await viaFallback(after: error) { try await fallback.recentMessages(limit: limit) }
        }
    }

    func unreadMessages(limit: Int) async throws -> [MailBody] {
        let files = files
        do {
            return try await Task.detached {
                try files.unread(limit: limit).map { MailBody(item: $0.header.item, body: $0.body, isBulk: $0.isBulk, messageID: $0.messageID) }
            }.value
        } catch let error as MailFileError {
            return try await viaFallback(after: error) { try await fallback.unreadMessages(limit: limit) }
        }
    }

    func newestMessage(from sender: String?) async throws -> MailBody? {
        let files = files
        do {
            return try await Task.detached {
                try files.newest(from: sender).map {
                    MailBody(item: $0.header.item, body: $0.body, isBulk: $0.isBulk, messageID: $0.messageID)
                }
            }.value
        } catch let error as MailFileError {
            return try await viaFallback(after: error) { try await fallback.newestMessage(from: sender) }
        }
    }

    // Only worth showing with Mail closed, so nil while Mail is open.
    func lastSynced() async -> Date? {
        if await isMailRunning() { return nil }
        let files = files
        return await Task.detached { files.lastSynced() }.value
    }

    private func viaFallback<T>(after error: MailFileError, _ ask: () async throws -> T) async throws -> T {
        do {
            return try await ask()
        } catch CalendarMailError.mailNotRunning {
            switch error {
            case .noAccess: throw CalendarMailError.mailFilesNoAccess
            case .changedFormat, .unreadable: throw CalendarMailError.mailFilesChanged
            case .missing: throw CalendarMailError.mailNotRunning
            }
        }
    }
}
