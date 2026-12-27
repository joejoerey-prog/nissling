import Foundation

// A stand-in model selected by the UI tests' launch argument, so the tests never need
// Ollama or a real model. It echoes the last user message back in a few pieces. For
// memory extraction, a message starting "fact" yields one ordinary memory and
// "sensitive" one sensitive memory, each followed by ": " or a space (XCUITest's
// typeText can drop the colon); anything else yields none. A comment request always
// gets the same canned comment. A request carrying a picture (Milestone 5d) gets a
// vision reply or comment instead, so tests can tell the vision model was used.
struct FakeModelClient: ModelClient {
    static let launchArgument = "--vexi-fake-model"
    static let modelName = "fake-model"
    static let visionModelName = "fake-vision"

    func installedModels() async throws -> [String] {
        [Self.modelName, Self.visionModelName]
    }

    static let comment = "Fake comment: you've been staring at Xcode for ages."
    static let visionComment = "Fake vision comment: nice picture of your code."

    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        // A thought-bubble comment request (Milestone 7a) always gets the same comment.
        if messages.contains(where: { $0.content.contains(CommentPlanner.requestMarker) }) {
            let hasPicture = messages.contains { !$0.images.isEmpty }
            let data = try JSONSerialization.data(withJSONObject: ["comment": hasPicture ? Self.visionComment : Self.comment])
            return String(decoding: data, as: UTF8.self)
        }
        // Related search words for a notes question (Milestone 20d): the same two every time.
        if messages.contains(where: { $0.content.contains(NotesQuery.relatedMarker) }) {
            return "{\"words\":[\"flour\",\"starter\"]}"
        }
        let prompt = messages.last { $0.role == .user }?.content ?? ""
        // The rival check (Milestone 20a): "changes" in the fact replaces the first listed note.
        if let review = messages.first(where: { $0.content.contains(MemoryExtractor.reviewMarker) }) {
            let id = review.content.components(separatedBy: "- id ").dropFirst().first?.prefix(36)
            if prompt.contains("changes"), let id { return "{\"decision\":\"changed\",\"id\":\"\(id)\"}" }
            return "{\"decision\":\"new\"}"
        }
        // Facts from a note (20d stage 2): only the "Sourdough starter" note gives one, in words taken from it.
        if let note = messages.last(where: { $0.role == .user && $0.content.contains(NoteFacts.fence) }) {
            let fact: [[String: Any]] = note.content.contains("Sourdough starter")
                ? [["text": "Feeds a sourdough starter daily.", "category": "habit",
                    "evidence": "Feed the starter daily", "sensitive": false]]
                : []
            return String(decoding: try JSONSerialization.data(withJSONObject: ["memories": fact]), as: UTF8.self)
        }
        // The morning mail triage (Milestone 14b/14c): the first two messages need the user.
        if prompt.contains(MailTriage.fence) { return "{\"attention\":[1,2]}" }
        let marker = "User said: "
        let said = prompt.components(separatedBy: "\n")
            .first { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) } ?? ""
        var memories: [[String: Any]] = []
        for (keyword, sensitive) in [("fact", false), ("sensitive", true)] {
            guard let prefix = [keyword + ": ", keyword + " "].first(where: { said.lowercased().hasPrefix($0) }) else { continue }
            memories.append([
                "action": "add",
                "text": String(said.dropFirst(prefix.count)),
                "category": sensitive ? "fact" : "preference",
                // Verbatim from the user's message, so the evidence check passes.
                "evidence": String(said.dropFirst(prefix.count)),
                "sensitive": sensitive,
            ])
        }
        let data = try JSONSerialization.data(withJSONObject: ["memories": memories])
        return String(decoding: data, as: UTF8.self)
    }

    func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        let lastUserMessage = messages.last { $0.role == .user }?.content ?? ""
        let hasPicture = messages.contains { !$0.images.isEmpty }
        // A reply draft (Milestone 14c) must not echo the fenced mail.
        if lastUserMessage.contains(MailTriage.fence) {
            return AsyncThrowingStream { continuation in
                continuation.yield("Thanks, that works for me. [your answer]")
                continuation.finish()
            }
        }
        let probe = messages.contains(where: { $0.content.contains(Personality.profileHeading) })
        let pieces = ["Fake ", hasPicture ? "vision reply " : "reply ", "to: ", lastUserMessage] + (probe ? [" [profile in prompt]"] : [])
        // Test probe: shows the profile heading reached this local prompt.
        return AsyncThrowingStream { continuation in
            let task = Task {
                for piece in pieces {
                    try? await Task.sleep(for: .milliseconds(150))
                    if Task.isCancelled { break }
                    continuation.yield(piece)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
