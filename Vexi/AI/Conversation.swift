import Foundation

// The chat history for the current run of Vexi. Kept in memory only: it is never
// written to disk and is lost when Vexi quits (persistent memory is Milestone 4b).
struct Conversation: Equatable, Sendable {
    // How much recent history is sent to the model with each request.
    static let maxContextMessages = 20
    static let maxContextCharacters = 24_000

    private(set) var messages: [ChatMessage] = []

    mutating func addUserMessage(_ text: String) {
        messages.append(ChatMessage(role: .user, content: text))
    }

    // Something Vexi said on its own, such as a thought-bubble comment the user opened.
    // Calendar and mail lines are marked so they never go to a cloud model.
    mutating func addAssistantMessage(_ text: String, excludedFromCloud: Bool = false, links: [ChatLink] = []) {
        guard !text.isEmpty else { return }
        messages.append(ChatMessage(role: .assistant, content: text, excludedFromCloud: excludedFromCloud, links: links))
    }

    // Marks the latest message of a role as calendar or mail, kept out of cloud context.
    mutating func excludeLastMessageFromCloud(role: ChatMessage.Role) {
        guard let index = messages.lastIndex(where: { $0.role == role }) else { return }
        messages[index].excludedFromCloud = true
    }

    // Marks the reply before `position` and the user message it answers, so neither reaches the cloud
    // after learning saved a fact from them. A notice (such as "left out of the cloud") can sit between
    // the two, so the user message is the last one before the reply, not simply the one before it.
    mutating func excludeExchange(endingAt position: Int) {
        guard position >= 2, position <= messages.count,
              let user = messages[..<(position - 1)].lastIndex(where: { $0.role == .user }) else { return }
        messages[user].excludedFromCloud = true
        messages[position - 1].excludedFromCloud = true
    }

    // Whether anything in the chat is kept out of cloud context.
    var hasCloudExcludedMessages: Bool {
        messages.contains(where: \.excludedFromCloud)
    }

    // Starts an empty assistant message that streamed pieces are appended to.
    mutating func startReply() {
        messages.append(ChatMessage(role: .assistant, content: ""))
    }

    mutating func appendToReply(_ text: String) {
        guard let last = messages.indices.last, messages[last].role == .assistant else { return }
        messages[last].content += text
    }

    // Drops the assistant message if nothing arrived, for example after an error.
    mutating func endReply() {
        if let last = messages.last, last.role == .assistant, last.content.isEmpty {
            messages.removeLast()
        }
    }

    mutating func clear() {
        messages.removeAll()
    }

    // The system prompt followed by the most recent non-empty messages that fit the
    // budget. The newest message is always included, and the history sent never starts
    // with an assistant message. For the cloud, calendar and mail messages are left out.
    func contextMessages(systemPrompt: String, forCloud: Bool = false) -> [ChatMessage] {
        var recent: [ChatMessage] = []
        var characters = 0
        for message in messages.reversed() where !message.content.isEmpty && !(forCloud && message.excludedFromCloud) {
            let full = recent.count == Self.maxContextMessages
                || characters + message.content.count > Self.maxContextCharacters
            if !recent.isEmpty && full { break }
            recent.insert(message, at: 0)
            characters += message.content.count
        }
        while recent.count > 1, recent.first?.role == .assistant {
            recent.removeFirst()
        }
        return [ChatMessage(role: .system, content: systemPrompt)] + recent
    }
}
