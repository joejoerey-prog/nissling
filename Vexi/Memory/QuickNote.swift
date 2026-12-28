import Foundation

// Milestone 11e: "note: ..." in chat appends one line to Vexi/Inbox.md in the memory vault.
// Not a memory: not learnt from, not indexed, never sent to the cloud. Note text is never logged.
enum QuickNote {
    enum Outcome: Equatable {
        case saved(String)
        case empty
        case secret
        case noVault
        case failed
    }

    // Note text after a "note" or "quick note" prefix, colon optional ("" if nothing follows), else nil.
    // Quote marks around the whole message are ignored.
    static func parse(_ message: String) -> String? {
        let spaced = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = spaced.unicodeScalars.first.map(quotes.contains) ?? false
        let trimmed = quoted ? spaced.trimmingCharacters(in: quotesAndSpaces) : spaced
        guard let match = trimmed.range(of: #"^(quick\s+)?note(\s*:|\s+|$)"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(trimmed[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let quotes = CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}\u{00AB}\u{00BB}")
    private static let quotesAndSpaces = CharacterSet.whitespacesAndNewlines.union(quotes)

    static func save(_ text: String, vaultRoot: URL?, now: Date = Date(),
                     calendar: Calendar = .current) -> Outcome {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if flat.isEmpty { return .empty }
        if SecretFilter.containsSecret(flat) { return .secret }
        guard let vaultRoot else { return .noVault }

        let parts = calendar.dateComponents([.day, .month, .year, .hour, .minute], from: now)
        let stamp = String(format: "%02d/%02d/%04d %02d:%02d", parts.day ?? 0, parts.month ?? 0,
                           parts.year ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        let line = "- \(stamp) \(flat)\n"

        let folder = AppFolder.url(in: vaultRoot)
        let file = folder.appending(path: "Inbox.md")
        if file.isSymbolicLink { return .failed }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: file.path) {
                try Data("# Inbox\n\n".utf8).write(to: file)
            }
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            var out = Data()
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data("\n".utf8) { out.append(Data("\n".utf8)) }
            }
            out.append(Data(line.utf8))
            try handle.seekToEnd()
            try handle.write(contentsOf: out)
            return .saved(flat)
        } catch {
            return .failed
        }
    }

    static func reply(for outcome: Outcome) -> String {
        switch outcome {
        case .saved(let text): return "Noted in Inbox.md: \(text)"
        case .empty: return "Note what? Put something after \"note\"."
        case .secret: return "That looks like a password or key. I'm not writing that down."
        case .noVault: return "No memory folder set, so there's nowhere to put notes. Pick one in Settings → Memory."
        case .failed: return "Couldn't write to Inbox.md. Check the memory folder still exists."
        }
    }
}
