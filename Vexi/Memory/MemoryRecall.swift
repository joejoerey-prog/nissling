import Foundation

// Chooses which memories go into the system prompt for a reply: full-text search hits
// for the message, or the most recently updated memories when it has no search words,
// within a budget.
enum MemoryRecall {
    static let maxMemories = 8
    static let maxCharacters = 2_000
    static let maxSearchTerms = 12

    static let heading = "What you know about the user (from memory; may be out of date — never invent beyond this):"

    static let stopWords: Set<String> = [
        "the", "and", "you", "your", "are", "was", "were", "for", "with", "that", "this", "what", "who",
        "how", "why", "when", "where", "which", "about", "have", "has", "had", "not", "but", "can",
        "could", "would", "should", "will", "just", "know", "tell", "me", "my", "mine", "its", "it's",
        "there", "their", "them", "they", "then", "than", "from", "into", "out", "all", "any", "some",
        "get", "got", "did", "does", "doing", "done", "too", "very", "really", "please", "thanks",
        "vexi", "nissling", "hello", "hey",
    ]

    // Plain words of three or more letters, without common filler words. Only letters
    // and digits survive, so the terms are safe to put in a search query.
    static func searchTerms(in message: String) -> [String] {
        var terms: [String] = []
        for word in message.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let term = String(word)
            guard term.count >= 3, !stopWords.contains(term), !terms.contains(term) else { continue }
            terms.append(term)
            if terms.count == maxSearchTerms { break }
        }
        return terms
    }

    // Search hits in rank order, within budget. Recent memories only when the message had
    // no search words at all (e.g. "what do you know about me?"), never as padding.
    static func select(searchHits: [MemoryNote], recent: [MemoryNote], hasSearchTerms: Bool) -> [MemoryNote] {
        var chosen: [MemoryNote] = []
        var characters = 0
        for note in searchHits + (hasSearchTerms ? [] : recent) where !chosen.contains(where: { $0.id == note.id }) {
            guard chosen.count < maxMemories, characters + note.text.count <= maxCharacters else { break }
            chosen.append(note)
            characters += note.text.count
        }
        return chosen
    }

    static func promptSection(for facts: [String]) -> String {
        let lines = facts.isEmpty ? "(Nothing relevant remembered yet.)" : facts.map { "- \($0)" }.joined(separator: "\n")
        return heading + "\n" + lines
    }
}
