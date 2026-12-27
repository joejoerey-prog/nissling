import CryptoKit
import Foundation

// Milestone 14c: remembers that a draft, flag or to-do was done for a message, so the
// 1-per-message cap survives a restart. Only a SHA-256 hash of "kind:messageID" and the date
// are kept: no sender, subject or text. Entries older than 30 days are dropped on load. A nil
// file means memory only (UI tests).
final class MailActionLedger: @unchecked Sendable {
    enum Kind: String, Sendable {
        case draft, flag, todo
    }

    static let keepDays = 30

    private struct Entry: Codable {
        let hash: String
        let date: Date
    }

    private let fileURL: URL?
    private let lock = NSLock()
    private var entries: [Entry] = []

    init(fileURL: URL?, now: Date = Date()) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            let oldest = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
            entries = saved.filter { $0.date >= oldest }
        }
    }

    // Vexi's Application Support folder, like reminders.json; none for UI tests.
    static func defaultFileURL(arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        guard !arguments.contains(VexiPreferences.testPreferencesArgument),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return AppFolder.url(in: support).appending(path: "mail-actions.json")
    }

    func isDone(_ kind: Kind, messageID: String) -> Bool {
        let hash = Self.hash(kind, messageID)
        lock.lock()
        defer { lock.unlock() }
        return entries.contains { $0.hash == hash }
    }

    func record(_ kind: Kind, messageID: String, now: Date = Date()) {
        let hash = Self.hash(kind, messageID)
        lock.lock()
        defer { lock.unlock() }
        guard !entries.contains(where: { $0.hash == hash }) else { return }
        entries.append(Entry(hash: hash, date: now))
        save()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            // The cap then only holds until quit; nothing else breaks.
        }
    }

    private static func hash(_ kind: Kind, _ messageID: String) -> String {
        SHA256.hash(data: Data("\(kind.rawValue):\(messageID)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
