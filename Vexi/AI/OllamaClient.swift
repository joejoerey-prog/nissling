import Foundation

// Talks to the Ollama app's local HTTP API. Requests go only to this Mac (127.0.0.1, so a
// program listening on the other "localhost" address, ::1, gets nothing); message
// content is never logged.
struct OllamaClient: ModelClient {
    static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!
    // Without num_ctx Ollama uses a 2048/4096 window and silently cuts long prompts; Vexi's prompt budget needs about 16k.
    static let chatContextSize = 16_384

    let baseURL: URL
    let session: URLSession
    // The longest gap allowed while waiting for the next piece of a reply, which
    // includes Ollama loading a model the first time.
    let replyTimeout: TimeInterval

    init(baseURL: URL = Self.defaultBaseURL, session: URLSession? = nil, replyTimeout: TimeInterval = 120) {
        self.baseURL = baseURL
        // A 3xx from a refused redirect is not 2xx, so check() already reports it as badResponse.
        self.session = session ?? RestrictedSession.make(allowedHosts: [baseURL.host ?? "127.0.0.1"])
        self.replyTimeout = replyTimeout
    }

    func installedModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appending(path: "api/tags"))
        request.timeoutInterval = 5
        do {
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: String(decoding: data, as: UTF8.self))
            return try Self.parseModelList(data)
        } catch {
            throw Self.map(error)
        }
    }

    func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: chatRequest(model: model, messages: messages))
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines { body += line }
                        try Self.check(response, body: body)
                    }
                    for try await line in bytes.lines {
                        guard let chunk = try Self.parseChatLine(line) else { continue }
                        if !chunk.content.isEmpty { continuation.yield(chunk.content) }
                        if chunk.done { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        try await completeJSON(model: model, messages: messages, temperature: temperature, contextSize: nil)
    }

    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?, contextSize: Int?) async throws -> String {
        do {
            let (data, response) = try await session.data(for: jsonRequest(model: model, messages: messages, temperature: temperature, contextSize: contextSize))
            try Self.check(response, body: String(decoding: data, as: UTF8.self))
            return try Self.parseCompletion(data)
        } catch {
            throw Self.map(error)
        }
    }

    func chatRequest(model: String, messages: [ChatMessage]) throws -> URLRequest {
        try request(model: model, messages: messages, stream: true, format: nil, temperature: nil, contextSize: Self.chatContextSize)
    }

    // A single, non-streamed reply constrained to JSON by Ollama's `format` option.
    func jsonRequest(model: String, messages: [ChatMessage], temperature: Double? = nil, contextSize: Int? = nil) throws -> URLRequest {
        try request(model: model, messages: messages, stream: false, format: "json", temperature: temperature, contextSize: contextSize)
    }

    private func request(model: String, messages: [ChatMessage], stream: Bool, format: String?, temperature: Double?, contextSize: Int?) throws -> URLRequest {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
                let images: [String]?  // omitted when nil
            }
            let model: String
            let messages: [Message]
            let stream: Bool
            let format: String?  // omitted when nil
            let keep_alive: String?  // omitted when nil
            struct Options: Encodable {
                let temperature: Double?  // omitted when nil
                let num_ctx: Int?  // omitted when nil
            }
            let options: Options?  // omitted when nil
        }
        var request = URLRequest(url: baseURL.appending(path: "api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = replyTimeout
        request.httpBody = try JSONEncoder().encode(Body(
            model: model,
            messages: messages.map {
                .init(role: $0.role.rawValue, content: $0.content, images: $0.images.isEmpty ? nil : $0.images)
            },
            stream: stream,
            format: format,
            // A picture request is the vision model, about 6 GB; unload it after use so it does not sit beside the chat model.
            keep_alive: messages.contains { !$0.images.isEmpty } ? "0" : nil,
            options: temperature == nil && contextSize == nil ? nil : .init(temperature: temperature, num_ctx: contextSize)
        ))
        return request
    }

    static func parseCompletion(_ data: Data) throws -> String {
        struct Reply: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw ModelClientError.invalidReply
        }
        return reply.message.content
    }

    static func parseModelList(_ data: Data) throws -> [String] {
        struct Tags: Decodable {
            struct Model: Decodable {
                let name: String
                let remote_host: String?
                let remote_model: String?
                // Ollama forwards these to its cloud service, so they are not local.
                var isRemote: Bool {
                    remote_host?.isEmpty == false || remote_model?.isEmpty == false
                        || name.hasSuffix("-cloud") || name.hasSuffix(":cloud")
                }
            }
            let models: [Model]
        }
        guard let tags = try? JSONDecoder().decode(Tags.self, from: data) else {
            throw ModelClientError.invalidReply
        }
        return tags.models.filter { !$0.isRemote }.map(\.name).sorted()
    }

    struct ChatChunk: Equatable {
        let content: String
        let done: Bool
    }

    // Parses one line of Ollama's newline-delimited JSON stream. Blank lines are skipped.
    static func parseChatLine(_ line: String) throws -> ChatChunk? {
        struct Line: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let done: Bool?
            let error: String?
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let decoded = try? JSONDecoder().decode(Line.self, from: Data(trimmed.utf8)) else {
            throw ModelClientError.invalidReply
        }
        if let error = decoded.error { throw ModelClientError.server(error) }
        return ChatChunk(content: decoded.message?.content ?? "", done: decoded.done ?? false)
    }

    // Ollama reports failures as {"error": "..."}; anything else non-2xx is a bare status.
    static func check(_ response: URLResponse, body: String) throws {
        guard let http = response as? HTTPURLResponse else { throw ModelClientError.invalidReply }
        guard !(200..<300).contains(http.statusCode) else { return }
        struct ErrorBody: Decodable { let error: String }
        if let message = try? JSONDecoder().decode(ErrorBody.self, from: Data(body.utf8)).error {
            throw ModelClientError.server(message)
        }
        throw ModelClientError.badResponse(status: http.statusCode)
    }

    static func map(_ error: Error) -> Error {
        if error is ModelClientError { return error }
        if error is CancellationError { return ModelClientError.cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return ModelClientError.notRunning
            case .timedOut:
                return ModelClientError.timedOut
            case .cancelled:
                return ModelClientError.cancelled
            default:
                break
            }
        }
        return error
    }
}
