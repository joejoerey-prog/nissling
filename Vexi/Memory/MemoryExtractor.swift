import Foundation

// Asks the local model, after each finished reply, which lasting facts the user stated
// about themselves, and checks the answer strictly before anything is saved.
enum MemoryExtractor {
    // The model chosen for learning if it's still installed, otherwise the fallback.
    static func learningModel(preferred: String?, installed: [String], fallback: String?) -> String? {
        if let preferred, installed.contains(preferred) { return preferred }
        return fallback
    }

    struct Candidate: Equatable, Sendable {
        let text: String
        let category: MemoryNote.Category
        // The user's exact words behind the fact, checked against their message.
        let evidence: String
        // The existing memory this replaces, set by the rival check.
        var updating: UUID?
        // Health, money or relationships: the user is asked before it's saved.
        let isSensitive: Bool
    }

    static let maxEvidenceLength = 300
    // One sentence used to yield up to four notes, some invented; only the first valid two are kept.
    static let maxFactsPerMessage = 2

    static let systemPrompt = """
    You pick out lasting facts about the user from one chat exchange, for a long-term memory that helps an assistant understand them better over time.
    Rules:
    - Only include things the user said or clearly confirmed about themselves that are important and will still matter weeks from now: preferences, facts about them, their work and projects, goals, people in their life and habits.
    - Every item needs "evidence": the user's exact words from their message, copied character for character. No exact words, no item.
    - The assistant's reply is context only. Never take a fact from it.
    - Never include what the user is looking at, doing or has open right now: apps, windows, websites, screen contents, the chat itself, or what they asked the assistant. Those are moments, not facts about the person.
    - Never include the assistant's jokes, guesses, descriptions or opinions, or anything the user didn't actually say.
    - Never include a "does not" fact the user didn't state in those words.
    - Never include one-day tasks or reminders, tests, anything about Nissling or the chat, or vague filler. Bad examples: "Today's task: upload reels", "Notes test 3", "Was unable to recall yesterday", "Saves documents".
    - Return at most two facts, the main ones. One fact per idea, and never a restatement of another fact in the same reply.
    - Never infer a preference from a plain statement. "I live in Glasgow" is a fact about where they live, not "Prefers Glasgow".
    - Most exchanges have nothing worth remembering. When in doubt, leave it out.
    - Never include passwords, keys, codes, or card or bank details.
    - Write each fact as one short sentence about the user without saying "the user", for example "Prefers British spelling."
    - Category is one of preference, fact, project, person, habit. If none fits, don't save it.
    - Mark "sensitive": true for anything about health, money or relationships.
    - If there is nothing worth remembering, return {"memories": []}.
    Reply with JSON only, in this shape:
    {"memories": [{"text": "...", "category": "preference|fact|project|person|habit", "evidence": "...", "sensitive": false}]}
    """

    // The reply is labelled context so recalled memories and the model's own words can't
    // feed back in as facts.
    static func messages(userMessage: String, reply: String) -> [ChatMessage] {
        let content = """
        User said: \(userMessage)

        Assistant replied (context only, never a source of facts): \(reply)
        """
        return [ChatMessage(role: .system, content: systemPrompt), ChatMessage(role: .user, content: content)]
    }

    // The rival check: before a fact is saved, the model says whether it's already known,
    // replaces one of the listed notes, is unrelated, or isn't worth keeping.
    enum Review: Equatable {
        case same, changed(UUID), new, reject
    }

    static let reviewMarker = "[vexi-memory-review]"

    static func reviewMessages(candidate: Candidate, rivals: [MemoryNote]) -> [ChatMessage] {
        let list = rivals.map { "- id \($0.id.uuidString): \($0.text)" }.joined(separator: "\n")
        let system = """
        \(reviewMarker) You compare a new fact about the user with their existing memories.
        Decide one:
        - "same": the new fact is already known, in other words.
        - "changed": the new fact replaces one existing memory, including when it contradicts it. Give that memory's "id".
        - "new": the new fact is unrelated to all of them.
        - "reject": the new fact is not worth keeping.
        Reply with JSON only: {"decision": "same|changed|new|reject", "id": "..."}
        Existing memories:
        \(list)
        """
        return [ChatMessage(role: .system, content: system),
                ChatMessage(role: .user, content: "New fact: \(candidate.text)")]
    }

    // Anything unexpected is .reject, so a bad answer never saves or replaces a memory.
    static func parseReview(_ json: String, rivals: [MemoryNote]) -> Review {
        struct Payload: Decodable {
            let decision: String?
            let id: String?
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(json.utf8)) else { return .reject }
        switch payload.decision?.lowercased() {
        case "same": return .same
        case "new": return .new
        case "changed":
            guard let id = payload.id.flatMap({ UUID(uuidString: $0) }),
                  rivals.contains(where: { $0.id == id }) else { return .reject }
            return .changed(id)
        default: return .reject
        }
    }

    // Keeps only valid, new, secret-free facts the user's own words prove. Anything
    // malformed is discarded.
    static func parse(_ json: String, userMessage: String, existing: [MemoryNote]) -> [Candidate] {
        struct Payload: Decodable {
            struct Item: Decodable {
                let action: String?
                let text: String?
                let category: String?
                let evidence: String?
                let sensitive: Bool?
            }
            let memories: [Item]?
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(json.utf8)) else { return [] }

        let said = " " + normalised(userMessage) + " "
        var seen = Set(existing.map { normalised($0.text) })
        var candidates: [Candidate] = []
        for item in payload.memories ?? [] {
            // "update" isn't an action here: the rival check decides replacements.
            guard item.action?.lowercased() != "update" else { continue }
            let text = (item.text ?? "")
                .split(whereSeparator: \.isNewline)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let evidence = (item.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let proof = normalised(evidence)
            guard (3...MemoryNote.maxTextLength).contains(text.count),
                  !proof.isEmpty, said.contains(" " + proof + " "),
                  let category = item.category.flatMap({ MemoryNote.Category(rawValue: $0.lowercased()) }),
                  category != .other,
                  !SecretFilter.containsSecret(text), !SecretFilter.containsSecret(evidence),
                  !isMomentary(text), !isOffTopic(text),
                  !isNegated(text) || isNegated(evidence) else { continue }

            let key = normalised(text)
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            candidates.append(Candidate(
                text: text,
                category: category,
                evidence: String(evidence.prefix(maxEvidenceLength)),
                updating: nil,
                isSensitive: (item.sensitive ?? false) || isSensitiveTopic(text)
            ))
            if candidates.count == maxFactsPerMessage { break }
        }
        return candidates
    }

    // Backs up the model's own "sensitive" flag. Entries ending in a space match whole
    // words; the rest match word beginnings (so "diagnos" covers "diagnosed").
    static let sensitiveKeywords = [
        // Health
        "doctor", "gp ", "nhs", "diagnos", "illness", "medication", "medicine", "prescription", "therapy",
        "therapist", "counsell", "depress", "anxiety", "mental health", "pregnan", "surgery", "hospital",
        "disease", "cancer", "diabetes", "adhd", "autis", "allerg", "disabilit", "symptom",
        // Money
        "salary", "debt", "loan", "mortgage", "income", "savings", "overdraft", "bankrupt", "pay rise",
        "wage", "credit score", "bank balance", "pension", "benefits",
        // Relationships
        "girlfriend", "boyfriend", "wife", "husband", "partner", "divorce", "dating", "married", "marriage",
        "break up", "breakup", "separated", "affair", "fiance", "fiancé", "crush",
    ]

    static func isSensitiveTopic(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let padded = " " + words.joined(separator: " ") + " "
        return sensitiveKeywords.contains { padded.contains(" " + $0) }
    }

    // Backs up the prompt's rule against saving moments: what's on screen, which windows
    // are open, what the user is doing right now or asked the assistant. Matched as whole
    // words or phrases, so a real preference like "Uses Safari for work" still passes.
    static let momentaryPhrases = [
        "on screen", "on the screen", "on my screen", "screen shows", "chat window", "chat windows", "window",
        "windows open", "is viewing", "is looking at", "looking at", "currently", "right now", "at the moment",
        "has open", "opened", "is visiting", "visited", "asked vexi", "asked nissling", "asked the assistant",
        "asked about", "address bar",
    ]

    static func isMomentary(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let padded = " " + words.joined(separator: " ") + " "
        // "Displays …" as the first word describes the screen ("Displays Safari windows."),
        // while "Has two displays" is a real fact.
        if padded.hasPrefix(" displays ") || padded.hasPrefix(" shows ") { return true }
        return momentaryPhrases.contains { padded.contains(" " + $0 + " ") }
    }

    // Backs up the prompt's rule against one-day tasks, tests and talk about Vexi or the
    // chat. Same whole-word matching as isMomentary.
    static let offTopicPhrases = [
        "today", "tomorrow", "tonight", "this week", "next week", "reminder", "remind", "vexi", "nissling",
        "assistant", "notes test", "test note",
    ]

    static func isOffTopic(_ text: String) -> Bool {
        let padded = " " + normalised(text) + " "
        return offTopicPhrases.contains { padded.contains(" " + $0 + " ") }
    }

    // "Does not …" facts must be in the user's words, so negation in the text needs it in the evidence.
    static func isNegated(_ text: String) -> Bool {
        let padded = " " + normalised(text) + " "
        return [" not ", " never ", " doesn t ", " don t ", " didn t ", " isn t "].contains { padded.contains($0) }
    }

    // Case, punctuation and spacing are ignored when spotting duplicates.
    static func normalised(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}
