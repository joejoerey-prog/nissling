import Foundation

// "Remember that …" while memory has no folder (launch, 07/12/2026). Without a folder nothing can be saved,
// so the chat says so instead of a model reply that sounds like it was saved. Pure, so it can be tested.
enum RememberRequest {
    static let memoryOffLine = "I didn't save that. Memory is off until you choose a folder, such as your Obsidian vault, in Settings → Memory."
    // A folder is chosen but "Learn from chats" is off, so nothing from the chat is saved.
    static let learningOffLine = "I didn't save that. Learn from chats is off in Settings → Memory."

    private static let leading: Set<String> = ["please", "nissling", "vexi", "hey", "can", "could", "you"]
    // "Remember when …", "remember what …": a question or a story, not a fact to keep.
    private static let notAFact: Set<String> = ["when", "what", "who", "where", "why", "how", "if", "whether", "me"]

    static func isRequest(_ message: String) -> Bool {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("?") else { return false }
        let words = trimmed.lowercased()
            .split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "\u{2019}" })
            .map(String.init)
            .drop(while: leading.contains)
        guard words.first == "remember", let next = words.dropFirst().first else { return false }
        return !notAFact.contains(next)
    }
}
