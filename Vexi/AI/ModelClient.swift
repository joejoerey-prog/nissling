import Foundation

// A clickable label in a chat reply (Safari history list). Never saved or sent to a model.
struct ChatLink: Equatable, Sendable {
    let label: String
    let url: URL
}

// One message in a conversation with a model.
struct ChatMessage: Equatable, Sendable {
    enum Role: String, Sendable {
        case system, user, assistant
    }

    let role: Role
    var content: String
    // Base64-encoded pictures for a vision model (Milestone 5d); sent only to local Ollama.
    var images: [String] = []
    // Calendar and mail (questions, answers and event drafts) stay out of cloud context.
    // Never sent to any model as a field.
    var excludedFromCloud = false
    // Labels in `content` that open an address when clicked; drawn by the chat view only.
    var links: [ChatLink] = []
}

enum ModelClientError: Error, Equatable, Sendable {
    case notRunning
    case noModels
    case timedOut
    case cancelled
    case badResponse(status: Int)
    case server(String)
    case invalidReply

    static let suggestedModel = "qwen2.5:3b"

    // Plain wording shown in the chat when a request fails.
    var userMessage: String {
        switch self {
        case .notRunning: "I can't reach Ollama. Open the Ollama app, then try again."
        case .noModels: "Ollama has no models installed. Install one (for example `ollama pull \(Self.suggestedModel)`), then try again."
        case .timedOut: "The model took too long to answer. Try again, or choose a smaller model in Settings."
        case .cancelled: "Stopped."
        case .badResponse(let status): "Ollama returned an error (HTTP \(status))."
        case .server(let message): "Ollama reported an error: \(message)"
        case .invalidReply: "Ollama sent a reply I couldn't read."
        }
    }
}

// A source of model replies. Milestone 4a uses local Ollama only; 4c adds a cloud client.
protocol ModelClient: Sendable {
    func installedModels() async throws -> [String]
    // Streams the reply in pieces as the model produces them.
    func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error>
    // One complete reply that the model is asked to give as JSON (memory extraction).
    // A temperature (memory learning passes 0) makes repeated calls give the same answer;
    // nil leaves the model's default.
    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String
    // The same, with a context window size (Ollama `num_ctx`) for long prompts such as mail
    // triage. nil leaves the model's default.
    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?, contextSize: Int?) async throws -> String
}

extension ModelClient {
    // Clients that ignore the context size (fakes) get this forward.
    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?, contextSize: Int?) async throws -> String {
        try await completeJSON(model: model, messages: messages, temperature: temperature)
    }

    func completeJSON(model: String, messages: [ChatMessage], contextSize: Int?) async throws -> String {
        try await completeJSON(model: model, messages: messages, temperature: nil, contextSize: contextSize)
    }

    func completeJSON(model: String, messages: [ChatMessage]) async throws -> String {
        try await completeJSON(model: model, messages: messages, temperature: nil)
    }
}
