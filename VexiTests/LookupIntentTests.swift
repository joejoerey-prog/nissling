import Foundation
import Testing

// The lookup intent parser and the host allow-list. These decide when Vexi looks
// something up, so a careless match would make it browse by surprise.
struct LookupIntentTests {
    @Test func testFactsQuestionsParse() {
        #expect(LookupIntent.parse("what is Swift?") == LookupRequest(kind: .facts, query: "Swift"))
        #expect(LookupIntent.parse("tell me about the Eiffel Tower") == LookupRequest(kind: .facts, query: "the Eiffel Tower"))
        #expect(LookupIntent.parse("define recursion.") == LookupRequest(kind: .facts, query: "recursion"))
        #expect(LookupIntent.parse("who was Ada Lovelace") == LookupRequest(kind: .facts, query: "Ada Lovelace"))
    }

    @Test func testWeatherQuestionsParse() {
        #expect(LookupIntent.parse("what's the weather in Leeds?") == LookupRequest(kind: .weather, query: "Leeds"))
        #expect(LookupIntent.parse("weather for Paris") == LookupRequest(kind: .weather, query: "Paris"))
        #expect(LookupIntent.parse("London weather") == LookupRequest(kind: .weather, query: "London"))
    }

    @Test func testTechNewsParses() {
        #expect((LookupIntent.parse("show me the tech news")?.kind) == .techNews)
        #expect((LookupIntent.parse("hacker news")?.kind) == .techNews)
        #expect((LookupIntent.parse("hn")?.kind) == .techNews)
    }

    @Test func testNonLookupMessagesReturnNil() {
        #expect(LookupIntent.parse("hello there") == nil)
        #expect(LookupIntent.parse("") == nil)
        #expect(LookupIntent.parse("how are you feeling today") == nil)
        #expect(LookupIntent.parse("what is") == nil)  // no topic
    }

    @Test func testHostMatchesKind() {
        #expect(LookupRequest(kind: .facts, query: "x").host == "en.wikipedia.org")
        #expect(LookupRequest(kind: .weather, query: "x").host == "api.open-meteo.com")
        #expect(LookupRequest(kind: .techNews, query: "").host == "hacker-news.firebaseio.com")
    }

    @Test func testAllowListIsClosed() {
        #expect(LookupHosts.allowed.contains("en.wikipedia.org"))
        #expect(LookupHosts.allowed.contains("geocoding-api.open-meteo.com"))
        #expect(!LookupHosts.allowed.contains("example.com"))
        #expect(!LookupHosts.allowed.contains("evil.test"))
    }

    @Test func testFailureMessageIsTruthful() {
        let request = LookupRequest(kind: .facts, query: "x")
        #expect(LookupIntent.failureMessage(for: request, error: LookupError.notFound)
            .contains("make something up") == true)
        #expect(LookupIntent.failureMessage(for: request, error: LookupError.offline)
            .contains("won't invent") == true)
    }

    // Forecast questions (23 October 2026): words about when aren't part of the place,
    // and a question with no place is left for the saved weather place.
    @Test func testForecastQuestionsFindThePlace() {
        #expect(LookupIntent.parse("what's the forecast for tomorrow in Leeds?") == LookupRequest(kind: .weather, query: "Leeds"))
        #expect(LookupIntent.parse("weather in New York this weekend") == LookupRequest(kind: .weather, query: "New York"))
        #expect(LookupIntent.parse("Leeds forecast for the next few days") == LookupRequest(kind: .weather, query: "Leeds"))
        #expect(LookupIntent.parse("what's the forecast for tomorrow?") == nil, "No place named")
        #expect(LookupIntent.asksAboutWeather("what's the forecast for tomorrow?"))
        #expect(!LookupIntent.asksAboutWeather("what is Swift?"))
    }
}
