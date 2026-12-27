import Foundation

// Milestone 20c F4: "save this page" writes the visible front-window text to a new note in
// Vexi/Clips. Not a memory: not learnt from, not indexed, never sent to the cloud.
enum ScreenClip {
    static let maxTitleLength = 60
    static let untitled = "Untitled clip"
    static let offLine = "Saving pages is off. Turn on \u{201C}Save screen text to my vault\u{201D} in Settings → Memory."

    enum Outcome: Equatable {
        case saved(file: String, characters: Int, droppedLines: Int, truncated: Bool)
        case noVault
        case failed
    }

    // The whole message only, ignoring case and end punctuation, so notes and longer sentences pass by.
    static func isRequest(_ message: String) -> Bool {
        let trimmed = message.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        return trimmed == "save this page" || trimmed == "save my screen"
    }

    // The window title made safe for a file name and a heading.
    static func title(from windowTitle: String?) -> String {
        let raw = windowTitle ?? ""
        guard raw != ActivityLog.hiddenTitle, !SecretFilter.containsSecret(raw) else { return untitled }
        let words = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.newlines)
            .union(.controlCharacters).union(.whitespaces)).filter { !$0.isEmpty }
        let short = String(words.joined(separator: " ").prefix(maxTitleLength))
            .trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? untitled : short
    }

    // `text` is already cleaned by ScreenText.clean, so secret lines are gone. Never overwrites.
    static func save(text: String, appName: String, windowTitle: String?, droppedLines: Int, truncated: Bool,
                     vaultRoot: URL?, now: Date = Date(), calendar: Calendar = .current) -> Outcome {
        guard let vaultRoot else { return .noVault }
        let parts = calendar.dateComponents([.day, .month, .year, .hour, .minute], from: now)
        let day = String(format: "%02d-%02d-%04d", parts.day ?? 0, parts.month ?? 0, parts.year ?? 0)
        let time = String(format: "%02d%02d", parts.hour ?? 0, parts.minute ?? 0)
        let heading = title(from: windowTitle)
        let cut = truncated ? " The text was cut at the length limit." : ""
        let note = """
        # \(heading)

        \(appName), \(day.replacingOccurrences(of: "-", with: "/")) \(time.prefix(2)):\(time.suffix(2))
        Only the text that was visible in the window.\(cut)

        \(text)

        """
        let folder = AppFolder.url(in: vaultRoot).appending(path: "Clips", directoryHint: .isDirectory)
        let base = "\(day) \(time) \(heading)"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for number in 1...100 {
                let name = number == 1 ? "\(base).md" : "\(base) \(number).md"
                do {
                    try Data(note.utf8).write(to: folder.appending(path: name), options: .withoutOverwriting)
                    return .saved(file: name, characters: text.count, droppedLines: droppedLines, truncated: truncated)
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
            }
            return .failed
        } catch {
            return .failed
        }
    }

    // Fixed lines. They never repeat the clipped text.
    static func reply(for outcome: Outcome) -> String {
        switch outcome {
        case .saved(let file, let characters, let dropped, let truncated):
            var line = "Saved to your Clips folder as \(file): \(characters) characters of the visible text."
            if truncated { line += " I cut it at the length limit." }
            if dropped > 0 { line += " I left out \(dropped) line\(dropped == 1 ? "" : "s") that looked secret." }
            return line
        case .noVault: return "No memory folder set, so there's nowhere to save it. Pick one in Settings → Memory."
        case .failed: return "Couldn't write to your Clips folder. Check the memory folder still exists."
        }
    }
}
