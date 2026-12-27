import Foundation

// A stand-in lookup selected by the UI tests' launch argument, so the tests never hit
// the network. It returns canned facts, and fails when the query contains "fail" so the
// failure path can be checked.
struct FakeLookupService: LookupService {
    static let launchArgument = "--vexi-fake-lookup"
    static let factsText = "Fake lookup: this is canned reference text for the UI test."

    func fetch(_ request: LookupRequest) async throws -> LookupGrounding {
        if request.query.lowercased().contains("fail") { throw LookupError.offline }
        let text: String
        switch request.kind {
        case .facts: text = Self.factsText
        case .weather: text = "Weather in \(request.query): 12°C, partly cloudy.\nForecast:\n• Tomorrow (Saturday): rain, 6 to 11°C, 80% chance of rain."
        case .techNews: text = "Top Hacker News stories right now:\n• A fake story (example.com)"
        }
        return LookupGrounding(source: request.source, host: request.host, text: text)
    }
}
