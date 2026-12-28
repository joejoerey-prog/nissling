import Foundation
import Testing

// Stands in for Ollama: every request through a session using this protocol gets the
// handler's response, so no real network or server is involved.
private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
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
final class OllamaClientTests {
    private var client: OllamaClient!

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        client = OllamaClient(session: URLSession(configuration: configuration))
    }

    deinit {
        StubURLProtocol.handler = nil
        client = nil
    }

    private func respond(status: Int, body: String) {
        StubURLProtocol.handler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private func fail(with code: URLError.Code) {
        StubURLProtocol.handler = { _ in throw URLError(code) }
    }

    private func collectReply() async throws -> String {
        var reply = ""
        for try await piece in client.streamReply(model: "m", messages: [ChatMessage(role: .user, content: "hi")]) {
            reply += piece
        }
        return reply
    }

    @Test func testChatRequestTargetsLocalOllamaAndStreams() throws {
        let request = try client.chatRequest(model: "llama3.2", messages: [
            ChatMessage(role: .system, content: "be Nissling"),
            ChatMessage(role: .user, content: "hello"),
        ])
        #expect((request.url?.absoluteString) == "http://localhost:11434/api/chat")
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 120)
        let httpBody1 = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody1) as? [String: Any])
        #expect((body["model"] as? String) == "llama3.2")
        #expect((body["stream"] as? Bool) == true)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "be Nissling"], ["role": "user", "content": "hello"]])
    }

    @Test func testJSONRequestIsOneReplyInJSONFormat() throws {
        let request = try client.jsonRequest(model: "llama3.2:3b", messages: [ChatMessage(role: .user, content: "x")])
        #expect((request.url?.absoluteString) == "http://localhost:11434/api/chat")
        let httpBody2 = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody2) as? [String: Any])
        #expect((body["stream"] as? Bool) == false)
        #expect((body["format"] as? String) == "json")
        let httpBody3 = try #require(client.chatRequest(model: "m", messages: []).httpBody)
        let streamed = try #require(JSONSerialization.jsonObject(with: httpBody3) as? [String: Any])
        #expect(streamed["format"] == nil, "Ordinary chat requests don't ask for JSON")
    }

    @Test func testTemperatureIsSentOnlyWhenSet() throws {
        let message = [ChatMessage(role: .user, content: "x")]
        let httpBody4 = try #require(client.jsonRequest(model: "m", messages: message, temperature: 0).httpBody)
        let with = try #require(JSONSerialization.jsonObject(with: httpBody4) as? [String: Any])
        #expect(((with["options"] as? [String: Any])?["temperature"] as? Double) == 0)
        let httpBody5 = try #require(client.jsonRequest(model: "m", messages: message).httpBody)
        let without = try #require(JSONSerialization.jsonObject(with: httpBody5) as? [String: Any])
        #expect(without["options"] == nil)
    }

    @Test func testContextSizeIsSentOnlyWhenSet() throws {
        let message = [ChatMessage(role: .user, content: "x")]
        func options(_ request: URLRequest) throws -> [String: Any]? {
            let httpBody6 = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: httpBody6) as? [String: Any])
            return body["options"] as? [String: Any]
        }
        let httpBody7 = try #require(client.jsonRequest(model: "m", messages: message, contextSize: 8192).httpBody)
        let raw = try #require(String(data: httpBody7, encoding: .utf8))
        #expect(raw.contains("\"num_ctx\":8192"))
        #expect((try options(client.chatRequest(model: "m", messages: message))?["num_ctx"] as? Int) == OllamaClient.chatContextSize)
        let tempOnly = try options(client.jsonRequest(model: "m", messages: message, temperature: 0))
        #expect((tempOnly?["temperature"] as? Double) == 0)
        #expect((tempOnly?["num_ctx"]) == nil)
    }

    @Test func testWorstCaseChatPromptFitsTheChatContext() {
        // Worst case history section: HistoryQuery.maxLines lines. A line is two time stamps, the app
        // name and a title cut to HistoryQuery.maxTitleCharacters, so 120 characters is assumed per line,
        // plus 2,000 for the totals block.
        let history = HistoryQuery.maxLines * 120 + 2_000
        // Personality.systemPrompt is about 3,300 characters today; 4,000 leaves headroom.
        let systemPrompt = 4_000
        let characters = Conversation.maxContextCharacters + MemoryRecall.maxCharacters
            + ProfileBuilder.maxCharacters + ScreenText.maxCharacters + history + systemPrompt
        let tokens = characters / 3 + 2_048  // 3 characters per token is conservative; 2,048 reserved for the reply
        #expect(tokens <= OllamaClient.chatContextSize)
    }

    @Test func testCompleteJSONReturnsTheMessageContent() async throws {
        respond(status: 200, body: #"{"message":{"role":"assistant","content":"{\"memories\": []}"},"done":true}"#)
        let content = try await client.completeJSON(model: "m", messages: [ChatMessage(role: .user, content: "x")])
        #expect(content == #"{"memories": []}"#)
        #expect { try OllamaClient.parseCompletion(Data("nope".utf8)) } throws: { ($0 as? ModelClientError) == .invalidReply }
    }

    @Test func testParsesStreamedLines() throws {
        #expect(try OllamaClient.parseChatLine(#"{"message":{"role":"assistant","content":"Hi"},"done":false}"#) == .init(content: "Hi", done: false))
        #expect(try OllamaClient.parseChatLine(#"{"done":true,"total_duration":5}"#) == .init(content: "", done: true))
        #expect(try OllamaClient.parseChatLine("   ") == nil)
    }

    @Test func testStreamedErrorLineAndMalformedLineThrow() {
        #expect { try OllamaClient.parseChatLine(#"{"error":"out of memory"}"#) } throws: { ($0 as? ModelClientError) == .server("out of memory") }
        #expect { try OllamaClient.parseChatLine("not json") } throws: { ($0 as? ModelClientError) == .invalidReply }
    }

    @Test func testInstalledModelsAreSortedNames() async throws {
        respond(status: 200, body: #"{"models":[{"name":"qwen3:8b","size":1},{"name":"llama3.2:latest","size":2}]}"#)
        let models = try await client.installedModels()
        #expect(models == ["llama3.2:latest", "qwen3:8b"])
    }

    @Test func testCloudHostedModelsAreNotListed() async throws {
        respond(status: 200, body: #"{"models":[{"name":"qwen3:8b"},{"name":"a","remote_host":"https://ollama.com"},{"name":"b","remote_model":"b"},{"name":"gpt-oss:120b-cloud"},{"name":"kimi:cloud"}]}"#)
        let models = try await client.installedModels()
        #expect(models == ["qwen3:8b"])
    }

    @Test func testStreamReplyJoinsPiecesUntilDone() async throws {
        respond(status: 200, body: """
        {"message":{"role":"assistant","content":"Oh, "},"done":false}
        {"message":{"role":"assistant","content":"it's you."},"done":false}
        {"done":true}
        {"message":{"role":"assistant","content":" ignored after done"},"done":false}
        """)
        let reply = try await collectReply()
        #expect(reply == "Oh, it's you.")
    }

    @Test func testOllamaNotRunningIsReportedPlainly() async {
        fail(with: .cannotConnectToHost)
        do {
            _ = try await client.installedModels()
            Issue.record("Expected notRunning")
        } catch {
            #expect((error as? ModelClientError) == .notRunning)
        }
        do {
            _ = try await collectReply()
            Issue.record("Expected notRunning")
        } catch {
            #expect((error as? ModelClientError) == .notRunning)
        }
    }

    @Test func testTimeoutIsReported() async {
        fail(with: .timedOut)
        do {
            _ = try await collectReply()
            Issue.record("Expected timedOut")
        } catch {
            #expect((error as? ModelClientError) == .timedOut)
        }
    }

    @Test func testServerErrorBodyIsReported() async {
        respond(status: 404, body: #"{"error":"model 'm' not found"}"#)
        do {
            _ = try await collectReply()
            Issue.record("Expected a server error")
        } catch {
            #expect((error as? ModelClientError) == .server("model 'm' not found"))
        }
    }

    @Test func testBareHTTPErrorKeepsStatus() async {
        respond(status: 500, body: "")
        do {
            _ = try await client.installedModels()
            Issue.record("Expected a bad response")
        } catch {
            #expect((error as? ModelClientError) == .badResponse(status: 500))
        }
    }

    @Test func testEveryFailureHasAMessage() {
        let failures: [ModelClientError] = [.notRunning, .noModels, .timedOut, .cancelled,
                                            .badResponse(status: 500), .server("x"), .invalidReply]
        #expect(failures.allSatisfy { !$0.userMessage.isEmpty })
        #expect(ModelClientError.notRunning.userMessage.contains("Ollama"))
    }

    // Milestone 5d: a picture goes only with the message that carries it.
    @Test func testPicturesAreSentAsBase64ImagesOnlyWhenPresent() throws {
        var withPicture = ChatMessage(role: .user, content: "look")
        withPicture.images = ["AAAA"]
        let request = try client.chatRequest(model: "qwen2.5vl", messages: [
            ChatMessage(role: .system, content: "be Nissling"), withPicture,
        ])
        let httpBody8 = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: httpBody8) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages[0]["images"] == nil, "No images key on a message without a picture")
        #expect((messages[1]["images"] as? [String]) == ["AAAA"])
        #expect((request.url?.host) == "localhost", "Pictures only ever go to local Ollama")
    }

    @Test func testPictureRequestUnloadsTheVisionModelAfterReply() throws {
        var withPicture = ChatMessage(role: .user, content: "look")
        withPicture.images = ["AAAA"]
        let httpBody9 = try #require(client.chatRequest(model: "qwen2.5vl", messages: [withPicture]).httpBody)
        let raw = try #require(String(data: httpBody9, encoding: .utf8))
        #expect(raw.contains("\"keep_alive\":\"0\""))
    }

    @Test func testTextOnlyRequestsHaveNoKeepAlive() throws {
        let message = [ChatMessage(role: .user, content: "x")]
        let httpBody10 = try #require(client.chatRequest(model: "m", messages: message).httpBody)
        let chat = try #require(JSONSerialization.jsonObject(with: httpBody10) as? [String: Any])
        #expect(chat["keep_alive"] == nil)
        let httpBody11 = try #require(client.jsonRequest(model: "m", messages: message).httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: httpBody11) as? [String: Any])
        #expect(json["keep_alive"] == nil)
    }
}
