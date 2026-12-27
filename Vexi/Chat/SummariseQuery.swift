import Foundation

// Summarise scope (1 December 2026): a chat message asking Vexi to summarise the selected text, the file in
// focus, or a mail. Pure, so it can be tested. "Summarise my screen" is not here: ScreenText takes that first.
enum SummariseQuery {
    enum Target: Equatable, Sendable {
        // The text selected in the front app, else the file open in its front window.
        case focused
        // The newest unread mail, from a sender when one is named.
        case mail(from: String?)
    }

    // A longer message is pasted text for the model to summarise, not a request about the screen or mail.
    static let maxLength = 120

    private static let verbs: Set<String> = ["summarise", "summarize", "summary", "summaries", "tldr", "tl;dr", "sum"]
    // Words that may surround the verb in a request for the focus. Any other word means the user means something else
    // ("summarise this book"), so the model answers it.
    private static let filler: Set<String> = [
        "up", "this", "that", "it", "the", "selected", "selection", "highlighted", "text", "file", "document", "doc", "pdf",
        "please", "can", "could", "you", "vexi", "nissling", "me", "for", "a", "an", "of", "to", "quick", "quickly", "short", "brief",
        "briefly", "what", "i", "have", "ve", "i've", "i'm", "am", "looking", "at", "just", "now", "give", "make", "my", "in", "open", "front", "here", "hey",
    ]
    private static let fromStops: Set<String> = ["today", "yesterday", "this", "in", "on", "lately", "recently", "please"]

    static func parse(_ message: String) -> Target? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength, !trimmed.contains("\n") else { return nil }
        let words = CalendarMailText.words(ReminderParser.normalise(ScreenText.normalised(trimmed)))
        guard words.contains(where: verbs.contains) else { return nil }
        if words.contains(where: MailQuery.mailWords.contains) {
            guard !words.contains(where: MailQuery.writeWords.contains) else { return nil }
            let original = CalendarMailText.words(trimmed.replacingOccurrences(of: "\u{2019}", with: "'"), keepCase: true)
            if let index = original.firstIndex(where: { $0.lowercased() == "from" }) {
                let name = original[(index + 1)...].prefix { !fromStops.contains($0.lowercased()) }.joined(separator: " ")
                if !name.isEmpty { return .mail(from: name) }
            }
            return .mail(from: nil)
        }
        let rest = words.filter { !verbs.contains($0) && !filler.contains($0) }
        return rest.isEmpty ? .focused : nil
    }
}
