import Foundation
import Testing

// Stands in for the web: every request through a session using this protocol gets the
// handler's response, keyed by URL path, so no real network is involved.
private final class LookupStubURLProtocol: URLProtocol {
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
final class WebLookupClientTests {
    private var client: WebLookupClient!

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LookupStubURLProtocol.self]
        client = WebLookupClient(session: URLSession(configuration: configuration), timeout: 5, storyCount: 2)
    }

    deinit {
        LookupStubURLProtocol.handler = nil
        client = nil
    }

    private func route(_ body: @escaping (String) -> (Int, String)) {
        LookupStubURLProtocol.handler = { request in
            let (status, text) = body(request.url?.path ?? "")
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                    Data(text.utf8))
        }
    }

    // MARK: Requests and the allow-list

    @Test func testRequestsCarryUserAgentAndCorrectHost() throws {
        let wiki = try client.wikipediaRequest("Swift (programming language)")
        #expect((wiki.url?.host) == "en.wikipedia.org")
        #expect(wiki.url?.path.contains("Swift_(programming_language)") ?? false)
        #expect(wiki.value(forHTTPHeaderField: "User-Agent") == WebLookupClient.userAgent)

        #expect((try client.geocodeRequest("Leeds").url?.host) == "geocoding-api.open-meteo.com")
        #expect((try client.forecastRequest(latitude: 1, longitude: 2).url?.host) == "api.open-meteo.com")
        #expect((try client.topStoriesRequest().url?.host) == "hacker-news.firebaseio.com")
    }

    @Test func testMakeRequestRefusesHostNotOnAllowList() {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "example.com"
        components.path = "/"
        #expect { try client.makeRequest(components) } throws: { error in (error as? LookupError) == .hostNotAllowed("example.com") }
    }

    // MARK: Parsing

    @Test func testWikipediaParsing() throws {
        #expect(try WebLookupClient.parseWikipedia(Data("""
        {"title":"Swift","extract":"Swift is a programming language.","type":"standard"}
        """.utf8)) == "Swift is a programming language.")

        #expect { try WebLookupClient.parseWikipedia(Data(#"{"title":"X","extract":""}"#.utf8)) } throws: { ($0 as? LookupError) == .notFound }
        #expect { try WebLookupClient.parseWikipedia(Data("not json".utf8)) } throws: { ($0 as? LookupError) == .invalidReply }
    }

    @Test func testForecastParsing() throws {
        let text = try WebLookupClient.parseForecast(Data("""
        {"current":{"temperature_2m":11.6,"weather_code":3,"wind_speed_10m":14.0}}
        """.utf8), placeName: "Leeds, England, UK")
        #expect(text == "Weather in Leeds, England, UK: 12°C, partly cloudy, wind 14 km/h.")
    }

    @Test func testChatForecastsAskForThreeDaysAndTheBubbleDoesNot() throws {
        let chat = try #require(try client.forecastRequest(latitude: 1, longitude: 2, days: 3).url?.query)
        #expect(chat.contains("forecast_days=3"))
        #expect(chat.contains("daily="))
        let bubble = try #require(try client.forecastRequest(latitude: 1, longitude: 2).url?.query)
        #expect(!bubble.contains("daily="), "The weather bubble only needs the current conditions")
    }

    @Test func testDailyForecastParsing() throws {
        let text = try WebLookupClient.parseForecast(Data("""
        {"current":{"temperature_2m":9.4,"weather_code":61,"wind_speed_10m":19.6},
         "daily":{"time":["2026-10-23","2026-10-24","2026-10-25"],
                  "weather_code":[61,3,0],
                  "temperature_2m_max":[11.2,12.6,14.0],"temperature_2m_min":[6.1,7.4,5.0],
                  "precipitation_probability_max":[80,20,5]}}
        """.utf8), placeName: "Leeds")
        #expect(text == """
        Weather in Leeds: 9°C, rain, wind 20 km/h.
        Forecast:
        • Today (Friday): rain, 6 to 11°C, 80% chance of rain.
        • Tomorrow (Saturday): partly cloudy, 7 to 13°C, 20% chance of rain.
        • Sunday: clear sky, 5 to 14°C, 5% chance of rain.
        """)
        #expect(WebLookupClient.parseDaily(Data(#"{"current":{}}"#.utf8)) == [], "No daily part, no lines")
    }

    @Test func testASavedPlaceSkipsGeocoding() async throws {
        route { path in
            #expect(!path.contains("/v1/search"), "A saved place must not be looked up again")
            return (200, #"{"current":{"temperature_2m":10,"weather_code":61,"wind_speed_10m":9}}"#)
        }
        let saved = WebLookupClient.GeoLocation(name: "Leeds, England", latitude: 53.8, longitude: -1.5)
        let grounding = try await client.fetch(LookupRequest(kind: .weather, query: saved.name, place: saved))
        #expect(grounding.text.hasPrefix("Weather in Leeds, England: 10°C, rain"))
    }

    @Test func testStoryParsing() throws {
        #expect(try WebLookupClient.parseStoryIDs(Data("[1,2,3]".utf8)) == [1, 2, 3])
        #expect(try WebLookupClient.parseStory(Data(#"{"title":"A thing","url":"https://ex.com/p"}"#.utf8)) == "A thing (ex.com)")
    }

    // MARK: Status mapping

    @Test func testStatusMapping() {
        #expect { try WebLookupClient.check(http(404)) } throws: { ($0 as? LookupError) == .notFound }
        #expect { try WebLookupClient.check(http(500)) } throws: { ($0 as? LookupError) == .badResponse(status: 500) }
        #expect(throws: Never.self) { try WebLookupClient.check(http(200)) }
    }

    @Test func testErrorMapping() {
        #expect((WebLookupClient.map(URLError(.timedOut)) as? LookupError) == .timedOut)
        #expect((WebLookupClient.map(URLError(.notConnectedToInternet)) as? LookupError) == .offline)
        #expect(WebLookupClient.map(CancellationError()) is CancellationError)
    }

    // MARK: End to end through the stub

    @Test func testFetchFactsReturnsGrounding() async throws {
        route { _ in (200, #"{"title":"Swift","extract":"A language.","type":"standard"}"#) }
        let grounding = try await client.fetch(LookupRequest(kind: .facts, query: "Swift"))
        #expect(grounding.text == "A language.")
        #expect(grounding.source == "Wikipedia")
        #expect(grounding.host == "en.wikipedia.org")
    }

    @Test func testFetchWeatherGeocodesThenForecasts() async throws {
        route { path in
            if path.contains("/v1/search") {
                return (200, #"{"results":[{"name":"Leeds","latitude":53.8,"longitude":-1.5,"country":"UK"}]}"#)
            }
            return (200, #"{"current":{"temperature_2m":10,"weather_code":61,"wind_speed_10m":9}}"#)
        }
        let grounding = try await client.fetch(LookupRequest(kind: .weather, query: "Leeds"))
        #expect(grounding.text.contains("Leeds"))
        #expect(grounding.text.contains("rain"))
    }

    @Test func testFetchNotFoundPropagates() async {
        route { _ in (404, "") }
        do {
            _ = try await client.fetch(LookupRequest(kind: .facts, query: "Nope"))
            Issue.record("A 404 must surface as notFound")
        } catch {
            #expect((error as? LookupError) == .notFound)
        }
    }

    private func http(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://en.wikipedia.org")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}
