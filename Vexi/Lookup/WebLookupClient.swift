import Foundation

// Fetches facts from keyless public APIs over HTTPS with URLSession and no third-party
// packages. It contacts only the hosts in LookupHosts.allowed — any other host is
// refused before a request is made — and sends only the user's query, never memory or
// conversation. Nothing is logged.
struct WebLookupClient: LookupService {
    let session: URLSession
    let timeout: TimeInterval
    // How many Hacker News stories to list.
    let storyCount: Int

    static let userAgent = "Nissling/1.0 (macOS desktop companion; +https://github.com/joejoerey-prog/nissling)"

    init(session: URLSession = RestrictedSession.make(allowedHosts: LookupHosts.allowed), timeout: TimeInterval = 10, storyCount: Int = 5) {
        self.session = session
        self.timeout = timeout
        self.storyCount = storyCount
    }

    func fetch(_ request: LookupRequest) async throws -> LookupGrounding {
        switch request.kind {
        case .facts: try await facts(request.query)
        case .weather: try await weather(request.query, saved: request.place)
        case .techNews: try await techNews()
        }
    }

    // MARK: - Requests (each refuses any host not on the allow-list)

    func wikipediaRequest(_ topic: String) throws -> URLRequest {
        let slug = topic.replacingOccurrences(of: " ", with: "_")
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        var components = URLComponents()
        components.scheme = "https"
        components.host = "en.wikipedia.org"
        components.path = "/api/rest_v1/page/summary/\(encoded)"
        return try makeRequest(components)
    }

    func geocodeRequest(_ place: String) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "geocoding-api.open-meteo.com"
        components.path = "/v1/search"
        components.queryItems = [.init(name: "name", value: place), .init(name: "count", value: "1")]
        return try makeRequest(components)
    }

    // Chat lookups also ask for a short daily forecast (today and the next two days); the
    // weather bubble (10a) only needs the current conditions.
    func forecastRequest(latitude: Double, longitude: Double, days: Int = 0) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            .init(name: "latitude", value: String(latitude)),
            .init(name: "longitude", value: String(longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,wind_speed_10m"),
        ]
        if days > 0 {
            components.queryItems? += [
                .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
                .init(name: "forecast_days", value: String(days)),
                .init(name: "timezone", value: "auto"),
            ]
        }
        return try makeRequest(components)
    }

    static let chatForecastDays = 3

    func topStoriesRequest() throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "hacker-news.firebaseio.com"
        components.path = "/v0/topstories.json"
        return try makeRequest(components)
    }

    func storyRequest(_ id: Int) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "hacker-news.firebaseio.com"
        components.path = "/v0/item/\(id).json"
        return try makeRequest(components)
    }

    // Builds the request, or throws if the host isn't on the allow-list.
    func makeRequest(_ components: URLComponents) throws -> URLRequest {
        guard let host = components.host, LookupHosts.allowed.contains(host), let url = components.url else {
            throw LookupError.hostNotAllowed(components.host ?? "unknown")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: - Fetches

    private func facts(_ topic: String) async throws -> LookupGrounding {
        let data = try await data(for: try wikipediaRequest(topic))
        return grounding(.facts, text: try Self.parseWikipedia(data))
    }

    // A saved place (the weather bubble's, when the question names none) skips the
    // geocoding call, so only its coordinates are sent.
    private func weather(_ place: String, saved: GeoLocation?) async throws -> LookupGrounding {
        let location: GeoLocation
        if let saved {
            location = saved
        } else {
            location = try Self.parseGeocode(try await data(for: try geocodeRequest(place)))
        }
        let forecast = try await data(for: try forecastRequest(latitude: location.latitude, longitude: location.longitude,
                                                                 days: Self.chatForecastDays))
        return grounding(.weather, text: try Self.parseForecast(forecast, placeName: location.name))
    }

    private func techNews() async throws -> LookupGrounding {
        let ids = try Self.parseStoryIDs(try await data(for: try topStoriesRequest())).prefix(storyCount)
        var lines: [String] = []
        for id in ids {
            if let line = try? Self.parseStory(try await data(for: try storyRequest(id))) { lines.append("• " + line) }
        }
        guard !lines.isEmpty else { throw LookupError.notFound }
        return grounding(.techNews, text: "Top Hacker News stories right now:\n" + lines.joined(separator: "\n"))
    }

    private func grounding(_ kind: LookupKind, text: String) -> LookupGrounding {
        LookupGrounding(source: kind.source, host: kind.host, text: text)
    }

    // For the weather bubble (Milestone 10a), in WeatherBubble.swift.
    func lookupData(for request: URLRequest) async throws -> Data {
        try await data(for: request)
    }

    private func data(for request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            try Self.check(response)
            return data
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: - Parsing

    static func parseWikipedia(_ data: Data) throws -> String {
        struct Summary: Decodable {
            let title: String?
            let extract: String?
            let type: String?
        }
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data) else { throw LookupError.invalidReply }
        guard let extract = summary.extract, !extract.isEmpty else { throw LookupError.notFound }
        if summary.type == "disambiguation" {
            return "\"\(summary.title ?? "That")\" could mean several things: \(extract)"
        }
        return extract
    }

    struct GeoLocation: Equatable { let name: String; let latitude: Double; let longitude: Double }

    static func parseGeocode(_ data: Data) throws -> GeoLocation {
        struct Reply: Decodable {
            struct Result: Decodable {
                let name: String
                let latitude: Double
                let longitude: Double
                let country: String?
                let admin1: String?
            }
            let results: [Result]?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw LookupError.invalidReply }
        guard let first = reply.results?.first else { throw LookupError.notFound }
        let name = [first.name, first.admin1, first.country].compactMap { $0 }.joined(separator: ", ")
        return GeoLocation(name: name, latitude: first.latitude, longitude: first.longitude)
    }

    static func parseForecast(_ data: Data, placeName: String) throws -> String {
        let current = try parseCurrent(data)
        var parts: [String] = []
        if let temp = current.temperature { parts.append("\(Int(temp.rounded()))°C") }
        if let code = current.code { parts.append(weatherDescription(code)) }
        if let wind = current.wind { parts.append("wind \(Int(wind.rounded())) km/h") }
        guard !parts.isEmpty else { throw LookupError.notFound }
        let now = "Weather in \(placeName): " + parts.joined(separator: ", ") + "."
        let days = parseDaily(data)
        return days.isEmpty ? now : now + "\nForecast:\n" + days.map { "• " + $0 }.joined(separator: "\n")
    }

    // One line per day from Open-Meteo's daily forecast: "Tomorrow (Saturday): rain,
    // 6 to 11°C, 80% chance of rain." Empty when the reply has no daily part.
    static func parseDaily(_ data: Data) -> [String] {
        struct Reply: Decodable {
            struct Daily: Decodable {
                let time: [String]?
                let weather_code: [Int?]?
                let temperature_2m_max: [Double?]?
                let temperature_2m_min: [Double?]?
                let precipitation_probability_max: [Int?]?
            }
            let daily: Daily?
        }
        guard let daily = (try? JSONDecoder().decode(Reply.self, from: data))?.daily, let times = daily.time else {
            return []
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_GB_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_GB")
        weekday.dateFormat = "EEEE"
        return times.enumerated().compactMap { index, time in
            func value<T>(_ list: [T?]?) -> T? { list.flatMap { index < $0.count ? $0[index] : nil } }
            var parts: [String] = []
            if let code = value(daily.weather_code) { parts.append(weatherDescription(code)) }
            if let low = value(daily.temperature_2m_min), let high = value(daily.temperature_2m_max) {
                parts.append("\(Int(low.rounded())) to \(Int(high.rounded()))°C")
            }
            if let rain = value(daily.precipitation_probability_max) { parts.append("\(rain)% chance of rain") }
            guard !parts.isEmpty else { return nil }
            let day = parser.date(from: time).map(weekday.string(from:)) ?? time
            let label = switch index {
            case 0: "Today (\(day))"
            case 1: "Tomorrow (\(day))"
            default: day
            }
            return "\(label): " + parts.joined(separator: ", ") + "."
        }
    }

    // The current conditions; shared by chat lookups and the weather bubble.
    static func parseCurrent(_ data: Data) throws -> WeatherNow {
        struct Reply: Decodable {
            struct Current: Decodable {
                let temperature_2m: Double?
                let weather_code: Int?
                let wind_speed_10m: Double?
            }
            let current: Current?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let current = reply.current else {
            throw LookupError.invalidReply
        }
        return WeatherNow(temperature: current.temperature_2m, code: current.weather_code, wind: current.wind_speed_10m)
    }

    static func parseStoryIDs(_ data: Data) throws -> [Int] {
        guard let ids = try? JSONDecoder().decode([Int].self, from: data) else { throw LookupError.invalidReply }
        return ids
    }

    static func parseStory(_ data: Data) throws -> String {
        struct Item: Decodable { let title: String?; let url: String? }
        guard let item = try? JSONDecoder().decode(Item.self, from: data), let title = item.title else {
            throw LookupError.invalidReply
        }
        if let urlString = item.url, let host = URL(string: urlString)?.host {
            return "\(title) (\(host))"
        }
        return title
    }

    // Open-Meteo WMO weather codes, condensed to plain words.
    static func weatherDescription(_ code: Int) -> String {
        switch code {
        case 0: "clear sky"
        case 1, 2, 3: "partly cloudy"
        case 45, 48: "foggy"
        case 51, 53, 55, 56, 57: "drizzle"
        case 61, 63, 65, 66, 67: "rain"
        case 71, 73, 75, 77: "snow"
        case 80, 81, 82: "rain showers"
        case 85, 86: "snow showers"
        case 95, 96, 99: "thunderstorm"
        default: "mixed conditions"
        }
    }

    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw LookupError.invalidReply }
        if http.statusCode == 404 { throw LookupError.notFound }
        // A refused redirect comes back as the 3xx itself (see RestrictedSession).
        if (300..<400).contains(http.statusCode) {
            let target = http.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0)?.host }
            throw LookupError.hostNotAllowed(target ?? "redirect")
        }
        guard (200..<300).contains(http.statusCode) else { throw LookupError.badResponse(status: http.statusCode) }
    }

    static func map(_ error: Error) -> Error {
        if error is LookupError { return error }
        if error is CancellationError { return CancellationError() }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return LookupError.timedOut
            case .cancelled: return CancellationError()
            default: return LookupError.offline
            }
        }
        return error
    }
}
