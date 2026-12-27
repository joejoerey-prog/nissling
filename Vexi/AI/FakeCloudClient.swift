import Foundation

// A stand-in for OpenRouter selected by the UI tests' launch argument, so the tests never
// need a key, the network or money. It offers a cheap and an expensive model, echoes the
// last user message, and reports a tiny cost.
struct FakeCloudClient: CloudModelClient {
    static let cheap = CloudModel(
        id: "fake/cheap", name: "Fake Cheap",
        pricing: CloudPricing(promptUSDPerToken: 0.000_000_1, completionUSDPerToken: 0.000_000_2, requestUSD: 0),
        contextLength: 8192, maxCompletionTokens: 1024
    )
    // Any message's worst case is far over the seeded £0.05 per-message cap.
    static let expensive = CloudModel(
        id: "fake/expensive", name: "Fake Expensive",
        pricing: CloudPricing(promptUSDPerToken: 0.001, completionUSDPerToken: 0.001, requestUSD: 0),
        contextLength: 8192, maxCompletionTokens: 1024
    )
    static let replyPrefix = "Fake cloud reply to: "
    static let reportedCostUSD = 0.0001

    func models(apiKey: String?) async throws -> [CloudModel] {
        [Self.cheap, Self.expensive]
    }

    func streamReply(apiKey: String, model: String, messages: [ChatMessage],
                     maxTokens: Int, denyTraining: Bool) -> AsyncThrowingStream<CloudEvent, Error> {
        let lastUserMessage = messages.last { $0.role == .user }?.content ?? ""
        let probe = messages.contains(where: { $0.content.contains(Personality.profileHeading) || $0.content.contains("[profile in prompt]") })
        let pieces = ["Fake ", "cloud ", "reply ", "to: ", lastUserMessage] + (probe ? [" [profile in prompt]"] : [])
        // Test probe: shows the profile heading reached the cloud (it must never).
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.accepted)
                for piece in pieces {
                    try? await Task.sleep(for: .milliseconds(150))
                    if Task.isCancelled { break }
                    continuation.yield(.text(piece))
                }
                continuation.yield(.usage(costUSD: Self.reportedCostUSD, promptTokens: 10, completionTokens: 5))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
