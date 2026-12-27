import Foundation
import Testing

// Stands in for OpenRouter: every request through a session using this protocol gets the
// handler's response and is recorded, so no real network, key or money is involved.
private final class OpenRouterStubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    // When set, any request not already for this host is answered with a 302 to it.
    nonisolated(unsafe) static var redirectTo: URL?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        if let target = Self.redirectTo, request.url?.host != target.host {
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            // If the delegate refuses the redirect, the loader needs the 3xx as the final result.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// Serialized: the suite's tests share the URL stub's static handler.
@Suite(.serialized)
final class OpenRouterClientTests {
    private var client: OpenRouterClient!

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OpenRouterStubProtocol.self]
        client = OpenRouterClient(session: URLSession(configuration: configuration))
        OpenRouterStubProtocol.requests = []
    }

    deinit {
        OpenRouterStubProtocol.handler = nil
        OpenRouterStubProtocol.redirectTo = nil
        OpenRouterStubProtocol.requests = []
        client = nil
    }

    private func respond(status: Int, body: String) {
        OpenRouterStubProtocol.handler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private func fail(with code: URLError.Code) {
        OpenRouterStubProtocol.handler = { _ in throw URLError(code) }
    }

    private func collect() async throws -> [CloudEvent] {
        var events: [CloudEvent] = []
        for try await event in client.streamReply(apiKey: "sk-test", model: "m", messages: [ChatMessage(role: .user, content: "hi")],
                                                  maxTokens: 100, denyTraining: true) {
            events.append(event)
        }
        return events
    }

    private func expect(_ expected: CloudError, status: Int, body: String = "",
                        sourceLocation: SourceLocation = #_sourceLocation) async {
        respond(status: status, body: body)
        do {
            _ = try await collect()
            Issue.record("Expected \(expected)", sourceLocation: sourceLocation)
        } catch {
            #expect(error as? CloudError == expected, sourceLocation: sourceLocation)
        }
    }

    // MARK: Requests

    @Test func testChatRequestTargetsOpenRouterWithKeyLimitAndNoTraining() throws {
        let request = try client.chatRequest(apiKey: "sk-test", model: "anthropic/claude", messages: [
            ChatMessage(role: .system, content: "be Nissling"),
            ChatMessage(role: .user, content: "hello"),
        ], maxTokens: 1024, denyTraining: true)
        #expect((request.url?.absoluteString) == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.timeoutInterval == 120)
        let httpBody1 = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody1) as? [String: Any])
        #expect((body["model"] as? String) == "anthropic/claude")
        #expect((body["stream"] as? Bool) == true)
        #expect((body["max_tokens"] as? Int) == 1024, "A reply limit is always set, so the worst case is real")
        #expect(((body["provider"] as? [String: String])?["data_collection"]) == "deny")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "be Nissling"], ["role": "user", "content": "hello"]])
    }

    @Test func testTrainingPreferenceIsOmittedWhenTheUserAllowsIt() throws {
        let request = try client.chatRequest(apiKey: "k", model: "m", messages: [], maxTokens: 10, denyTraining: false)
        let httpBody2 = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody2) as? [String: Any])
        #expect(body["provider"] == nil)
    }

    @Test func testOnlyOpenRouterIsEverContacted() async throws {
        respond(status: 200, body: #"{"data":[]}"#)
        _ = try await client.models(apiKey: "k")
        respond(status: 200, body: "data: [DONE]\n")
        _ = try await collect()
        #expect(OpenRouterStubProtocol.requests.count == 2)
        #expect(OpenRouterStubProtocol.requests.allSatisfy { $0.url?.host == "openrouter.ai" && $0.url?.scheme == "https" })
        #expect { try OpenRouterClient.checked(URLRequest(url: URL(string: "https://example.com/api")!)) } throws: { ($0 as? CloudError) == .wrongHost }
        #expect { try OpenRouterClient.checked(URLRequest(url: URL(string: "http://openrouter.ai/api")!)) } throws: { ($0 as? CloudError) == .wrongHost }
    }

    // MARK: Models

    @Test func testModelListParsesPricesAndSkipsUnpricedModels() async throws {
        respond(status: 200, body: """
        {"data":[
          {"id":"z/zeta","name":"Zeta","pricing":{"prompt":"0.000003","completion":"0.000015","request":"0"},
           "context_length":200000,"top_provider":{"max_completion_tokens":8192}},
          {"id":"a/alpha","name":"Alpha","pricing":{"prompt":"0","completion":"0"}},
          {"id":"openrouter/auto","name":"Auto","pricing":{"prompt":"-1","completion":"-1"}},
          {"id":"x/none","name":"No price"}
        ]}
        """)
        let models = try await client.models(apiKey: nil)
        #expect(models.map(\.id) == ["a/alpha", "z/zeta"], "Sorted by name; unpriced models left out")
        let zeta = try #require(models.last)
        #expect(zeta.pricing == CloudPricing(promptUSDPerToken: 0.000003, completionUSDPerToken: 0.000015, requestUSD: 0))
        #expect(zeta.maxCompletionTokens == 8192)
        #expect(zeta.contextLength == 200000)
        #expect((OpenRouterStubProtocol.requests.first?.value(forHTTPHeaderField: "Authorization")) == nil, "No key is sent when none is saved")
    }

    // MARK: Streaming

    @Test func testStreamYieldsAcceptedTextAndUsage() async throws {
        respond(status: 200, body: """
        : OPENROUTER PROCESSING

        data: {"id":"g","choices":[{"index":0,"delta":{"role":"assistant","content":"Oh, "}}]}

        data: {"id":"g","choices":[{"index":0,"delta":{"content":"it's you."},"finish_reason":"stop"}]}

        data: {"id":"g","choices":[{"index":0,"delta":{"content":""},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":4,"total_tokens":16,"cost":0.00021}}

        data: [DONE]

        data: {"id":"g","choices":[{"delta":{"content":"ignored after done"}}]}
        """)
        let events = try await collect()
        #expect(events == [
            .accepted,
            .text("Oh, "),
            .text("it's you."),
            .usage(costUSD: 0.00021, promptTokens: 12, completionTokens: 4),
        ])
    }

    @Test func testStreamLineParsing() throws {
        #expect(try OpenRouterClient.parseStreamLine(": OPENROUTER PROCESSING") == nil)
        #expect(try OpenRouterClient.parseStreamLine("   ") == nil)
        #expect(try OpenRouterClient.parseStreamLine("data: [DONE]") == .done)
        #expect { try OpenRouterClient.parseStreamLine("data: not json") } throws: { ($0 as? CloudError) == .invalidReply }
    }

    @Test func testMidStreamErrorIsReported() async {
        respond(status: 200, body: """
        data: {"id":"g","choices":[{"delta":{"content":"Par"}}]}
        data: {"id":"g","error":{"code":502,"message":"Provider disconnected"},"choices":[{"delta":{"content":""},"finish_reason":"error"}]}
        """)
        do {
            _ = try await collect()
            Issue.record("Expected an error")
        } catch {
            #expect((error as? CloudError) == .modelUnavailable("Provider disconnected"))
        }
    }

    // MARK: Errors

    @Test func testHTTPErrorsAreMappedPlainly() async {
        await expect(.badKey, status: 401, body: #"{"error":{"code":401,"message":"No auth credentials found"}}"#)
        await expect(.noCredit, status: 402, body: #"{"error":{"code":402,"message":"Insufficient credits"}}"#)
        await expect(.forbidden("Flagged"), status: 403, body: #"{"error":{"code":403,"message":"Flagged"}}"#)
        await expect(.rateLimited, status: 429)
        await expect(.modelUnavailable("No endpoints found"), status: 503, body: #"{"error":{"code":503,"message":"No endpoints found"}}"#)
        await expect(.server("Bad things"), status: 500, body: #"{"error":{"code":500,"message":"Bad things"}}"#)
        await expect(.badResponse(status: 500), status: 500)
    }

    @Test(arguments: [(URLError.Code.notConnectedToInternet, CloudError.offline),
                      (.cannotFindHost, .offline), (.timedOut, .timedOut), (.cancelled, .cancelled)])
    func testOfflineTimeoutAndCancelAreReported(code: URLError.Code, expected: CloudError) async {
        fail(with: code)
        do {
            _ = try await collect()
            Issue.record("Expected \(expected)")
        } catch {
            #expect((error as? CloudError) == expected)
        }
    }

    @Test func testCancellationErrorMapsToCancelled() {
        #expect((OpenRouterClient.map(CancellationError()) as? CloudError) == .cancelled)
    }

    @Test func testEveryFailureHasAMessage() {
        let failures: [CloudError] = [.noKey, .badKey, .noCredit, .forbidden("x"), .rateLimited, .modelUnavailable("x"),
                                      .timedOut, .offline, .cancelled, .invalidReply, .server("x"),
                                      .badResponse(status: 500), .wrongHost]
        #expect(failures.allSatisfy { !$0.userMessage.isEmpty })
        #expect(CloudError.badKey.userMessage.contains("OpenRouter"))
    }

    // MARK: Restricted session (redirects, cache, cookies)

    @Test func testRestrictedSessionKeepsNoCacheOrCookies() {
        let configuration = RestrictedSession.configuration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
    }

    @Test func testRedirectToAnotherHostIsRefusedForOpenRouter() async {
        OpenRouterStubProtocol.redirectTo = URL(string: "https://evil.example/steal")!
        client = OpenRouterClient(session: RestrictedSession.make(allowedHosts: [OpenRouterClient.host],
                                                                  protocolClasses: [OpenRouterStubProtocol.self]),
                                replyTimeout: 5)
        do {
            _ = try await collect()
            Issue.record("Expected wrongHost")
        } catch {
            #expect((error as? CloudError) == .wrongHost)
        }
        #expect(!OpenRouterStubProtocol.requests.contains { $0.url?.host == "evil.example" })
    }

    @Test func testRedirectToAnotherHostIsRefusedForLookup() async {
        OpenRouterStubProtocol.redirectTo = URL(string: "https://evil.example/steal")!
        let lookup = WebLookupClient(session: RestrictedSession.make(allowedHosts: LookupHosts.allowed,
                                                                     protocolClasses: [OpenRouterStubProtocol.self]),
                                   timeout: 5)
        do {
            _ = try await lookup.fetch(LookupRequest(kind: .facts, query: "Swift"))
            Issue.record("Expected hostNotAllowed")
        } catch {
            #expect((error as? LookupError) == .hostNotAllowed("evil.example"))
        }
        #expect(!OpenRouterStubProtocol.requests.contains { $0.url?.host == "evil.example" })
    }
}
