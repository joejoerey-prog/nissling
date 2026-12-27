import Foundation

// Milestone 4c: a cloud model, chosen from OpenRouter's public list. Prices are USD per
// token, as OpenRouter gives them.
struct CloudModel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let pricing: CloudPricing
    let contextLength: Int?
    let maxCompletionTokens: Int?
}

struct CloudPricing: Equatable, Sendable, Codable {
    let promptUSDPerToken: Double
    let completionUSDPerToken: Double
    // A flat charge per request, which most models don't have.
    let requestUSD: Double
}

// What a streamed cloud reply produces: OpenRouter accepted the request, a piece of
// text, and the usage report that comes just before the end.
enum CloudEvent: Equatable, Sendable {
    case accepted
    case text(String)
    case usage(costUSD: Double?, promptTokens: Int, completionTokens: Int)
}

enum CloudError: Error, Equatable, Sendable {
    case noKey
    case badKey
    case noCredit
    case forbidden(String)
    case rateLimited
    case modelUnavailable(String)
    case timedOut
    case offline
    case cancelled
    case invalidReply
    case server(String)
    case badResponse(status: Int)
    case wrongHost

    // Plain wording shown in the chat. Vexi never switches model on its own after one.
    var userMessage: String {
        switch self {
        case .noKey: "There's no OpenRouter key saved. Add one in Settings, or use the local model."
        case .badKey: "OpenRouter rejected the API key. Check it in Settings."
        case .noCredit: "OpenRouter says the account or key has no credit left."
        case .forbidden(let message): "OpenRouter refused the request: \(message)"
        case .rateLimited: "OpenRouter is rate-limiting requests. Wait a moment, then try again."
        case .modelUnavailable(let message): "The cloud model isn't available right now: \(message)"
        case .timedOut: "The cloud model took too long to answer."
        case .offline: "I can't reach OpenRouter. Check the internet connection."
        case .cancelled: "Stopped."
        case .invalidReply: "OpenRouter sent a reply I couldn't read."
        case .server(let message): "OpenRouter reported an error: \(message)"
        case .badResponse(let status): "OpenRouter returned an error (HTTP \(status))."
        case .wrongHost: "Nissling refused to contact a host other than openrouter.ai."
        }
    }
}

protocol CloudModelClient: Sendable {
    func models(apiKey: String?) async throws -> [CloudModel]
    func streamReply(apiKey: String, model: String, messages: [ChatMessage],
                     maxTokens: Int, denyTraining: Bool) -> AsyncThrowingStream<CloudEvent, Error>
}

// Talks to OpenRouter's OpenAI-style API with URLSession only. Requests go only to
// openrouter.ai; message content and the key are never logged.
struct OpenRouterClient: CloudModelClient {
    // The only host Milestone 4c may contact.
    static let host = "openrouter.ai"
    static let baseURL = URL(string: "https://openrouter.ai/api/v1/")!

    let session: URLSession
    let replyTimeout: TimeInterval

    init(session: URLSession = RestrictedSession.make(allowedHosts: [OpenRouterClient.host]), replyTimeout: TimeInterval = 120) {
        self.session = session
        self.replyTimeout = replyTimeout
    }

    func models(apiKey: String?) async throws -> [CloudModel] {
        do {
            var request = try Self.checked(URLRequest(url: Self.baseURL.appending(path: "models")))
            request.timeoutInterval = 15
            if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
            let (data, response) = try await session.data(for: request)
            try Self.check(response, body: data)
            return try Self.parseModels(data)
        } catch {
            throw Self.map(error)
        }
    }

    func streamReply(apiKey: String, model: String, messages: [ChatMessage],
                     maxTokens: Int, denyTraining: Bool) -> AsyncThrowingStream<CloudEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try chatRequest(apiKey: apiKey, model: model, messages: messages,
                                                  maxTokens: maxTokens, denyTraining: denyTraining)
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        try Self.check(response, body: body)
                    }
                    continuation.yield(.accepted)
                    for try await line in bytes.lines {
                        guard let event = try Self.parseStreamLine(line) else { continue }
                        switch event {
                        case .done:
                            continuation.finish()
                            return
                        case .chunk(let text, let usage):
                            if !text.isEmpty { continuation.yield(.text(text)) }
                            if let usage { continuation.yield(usage) }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func chatRequest(apiKey: String, model: String, messages: [ChatMessage],
                     maxTokens: Int, denyTraining: Bool) throws -> URLRequest {
        struct Body: Encodable {
            struct Message: Encodable {
                let role: String
                let content: String
            }
            struct Provider: Encodable {
                let data_collection: String
            }
            let model: String
            let messages: [Message]
            let stream: Bool
            let max_tokens: Int
            let provider: Provider?  // omitted when nil
        }
        var request = try Self.checked(URLRequest(url: Self.baseURL.appending(path: "chat/completions")))
        request.httpMethod = "POST"
        request.timeoutInterval = replyTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Nissling", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONEncoder().encode(Body(
            model: model,
            messages: messages.map { .init(role: $0.role.rawValue, content: $0.content) },
            stream: true,
            max_tokens: maxTokens,
            provider: denyTraining ? .init(data_collection: "deny") : nil
        ))
        return request
    }

    // Every request is checked against the one allowed host before it is sent.
    static func checked(_ request: URLRequest) throws -> URLRequest {
        guard request.url?.scheme == "https", request.url?.host == host else { throw CloudError.wrongHost }
        return request
    }

    static func parseModels(_ data: Data) throws -> [CloudModel] {
        struct List: Decodable {
            struct Model: Decodable {
                struct Pricing: Decodable {
                    let prompt: String?
                    let completion: String?
                    let request: String?
                }
                struct TopProvider: Decodable {
                    let max_completion_tokens: Int?
                }
                let id: String
                let name: String?
                let pricing: Pricing?
                let context_length: Int?
                let top_provider: TopProvider?
            }
            let data: [Model]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw CloudError.invalidReply }
        // Models with no fixed price (OpenRouter marks them with negative values) are
        // left out, because Vexi couldn't check them against the caps.
        return list.data.compactMap { model in
            guard let pricing = model.pricing,
                  let prompt = pricing.prompt.flatMap(Double.init), prompt >= 0, prompt.isFinite,
                  let completion = pricing.completion.flatMap(Double.init), completion >= 0, completion.isFinite
            else { return nil }
            let request = pricing.request.flatMap(Double.init) ?? 0
            guard request >= 0, request.isFinite else { return nil }
            return CloudModel(
                id: model.id,
                name: model.name ?? model.id,
                pricing: CloudPricing(promptUSDPerToken: prompt, completionUSDPerToken: completion, requestUSD: request),
                contextLength: model.context_length,
                maxCompletionTokens: model.top_provider?.max_completion_tokens
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    enum StreamLine: Equatable {
        case chunk(text: String, usage: CloudEvent?)
        case done
    }

    // Parses one line of OpenRouter's server-sent events. Blank lines and comments
    // (": OPENROUTER PROCESSING") are skipped; an error event throws.
    static func parseStreamLine(_ line: String) throws -> StreamLine? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else { return nil }
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable { let content: String? }
                let delta: Delta?
            }
            struct Usage: Decodable {
                let prompt_tokens: Int?
                let completion_tokens: Int?
                let cost: Double?
            }
            struct ErrorBody: Decodable {
                let code: Int?
                let message: String?
            }
            let choices: [Choice]?
            let usage: Usage?
            let error: ErrorBody?
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(payload.utf8)) else {
            throw CloudError.invalidReply
        }
        if let failure = chunk.error {
            throw Self.error(for: failure.code ?? 0, message: failure.message ?? "unknown error")
        }
        let text = chunk.choices?.compactMap { $0.delta?.content }.joined() ?? ""
        let usage = chunk.usage.map {
            CloudEvent.usage(costUSD: $0.cost, promptTokens: $0.prompt_tokens ?? 0, completionTokens: $0.completion_tokens ?? 0)
        }
        return .chunk(text: text, usage: usage)
    }

    // OpenRouter reports failures as {"error": {"code": …, "message": …}}.
    static func check(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw CloudError.invalidReply }
        guard !(200..<300).contains(http.statusCode) else { return }
        // A refused redirect comes back as the 3xx itself (see RestrictedSession).
        if (300..<400).contains(http.statusCode) { throw CloudError.wrongHost }
        struct ErrorBody: Decodable {
            struct Detail: Decodable { let message: String? }
            let error: Detail
        }
        let message = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.error.message
        throw Self.error(for: http.statusCode, message: message)
    }

    static func error(for status: Int, message: String?) -> CloudError {
        switch status {
        case 401: return .badKey
        case 402: return .noCredit
        case 403: return .forbidden(message ?? "forbidden")
        case 408: return .timedOut
        case 429: return .rateLimited
        case 404, 502, 503: return .modelUnavailable(message ?? "no provider available")
        default:
            if let message { return .server(message) }
            return .badResponse(status: status)
        }
    }

    static func map(_ error: Error) -> Error {
        if error is CloudError { return error }
        if error is CancellationError { return CloudError.cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed:
                return CloudError.offline
            case .timedOut:
                return CloudError.timedOut
            case .cancelled:
                return CloudError.cancelled
            default:
                break
            }
        }
        return error
    }
}
