import Foundation

// Web lookup, phase 1. Vexi can answer a few factual questions from keyless public
// APIs — Wikipedia (facts), Open-Meteo (weather) and Hacker News (tech news). It is off
// by default (see VexiPreferences.isWebLookupEnabled), runs only on a direct question,
// contacts only the hosts in LookupHosts.allowed, and sends only the user's query.
enum LookupKind: String, Sendable, CaseIterable {
    case facts
    case weather
    case techNews

    // The human name of the source, shown to the user and told to the model.
    var source: String {
        switch self {
        case .facts: "Wikipedia"
        case .weather: "Open-Meteo"
        case .techNews: "Hacker News"
        }
    }

    // The host shown while the lookup runs ("Looking up… <host>").
    var host: String {
        switch self {
        case .facts: "en.wikipedia.org"
        case .weather: "api.open-meteo.com"
        case .techNews: "hacker-news.firebaseio.com"
        }
    }
}

// A resolved lookup: what to fetch and what to show as the host.
struct LookupRequest: Equatable, Sendable {
    let kind: LookupKind
    let query: String
    // A saved weather place (10a) used when a weather question names none.
    var place: WebLookupClient.GeoLocation? = nil

    var host: String { kind.host }
    var source: String { kind.source }
}

// The facts a lookup returned. Passed to the model so it answers from real data.
struct LookupGrounding: Equatable, Sendable {
    let source: String
    let host: String
    let text: String
}

enum LookupError: Error, Equatable, Sendable {
    case offline
    case timedOut
    case notFound
    case badResponse(status: Int)
    case hostNotAllowed(String)
    case invalidReply
}

// A source of web-lookup facts. The app uses WebLookupClient; UI tests use the fake.
protocol LookupService: Sendable {
    func fetch(_ request: LookupRequest) async throws -> LookupGrounding
}

// The only hosts a lookup may ever contact. WebLookupClient refuses every other host
// before a request is made, so Vexi can never reach a site that isn't listed here.
enum LookupHosts {
    static let allowed: Set<String> = [
        "en.wikipedia.org",
        "api.open-meteo.com",
        "geocoding-api.open-meteo.com",
        "hacker-news.firebaseio.com",
    ]
}

// Turns a chat message into a lookup, or nil when it isn't one. Deliberately simple:
// a few clear patterns, so Vexi never looks something up by surprise.
enum LookupIntent {
    static func parse(_ message: String) -> LookupRequest? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard !lower.isEmpty else { return nil }

        // Tech news first: the most specific pattern.
        if lower.contains("hacker news") || lower.contains("tech news") || lower == "hn" || lower.hasPrefix("hn ") {
            return LookupRequest(kind: .techNews, query: "")
        }
        // Weather.
        if lower.contains("weather") || lower.contains("forecast") {
            let place = place(in: text)
            return place.isEmpty ? nil : LookupRequest(kind: .weather, query: place)
        }
        // Facts.
        for opener in ["what is ", "what are ", "what's ", "who is ", "who was ", "who's ", "tell me about ", "define "] {
            guard lower.hasPrefix(opener) else { continue }
            let topic = String(text.dropFirst(opener.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
            return topic.isEmpty ? nil : LookupRequest(kind: .facts, query: topic)
        }
        return nil
    }

    // A weather or forecast question, with or without a place.
    static func asksAboutWeather(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("weather") || lower.contains("forecast")
    }

    // Words about when, never part of a place: "the forecast for tomorrow in Leeds".
    static let timeWords: Set<String> = ["today", "tomorrow", "tonight", "this", "week", "weekend", "next", "few",
                                         "days", "the", "morning", "afternoon", "evening"]

    // The place in a weather question: after the last "in"/"for"/"at" that's followed by
    // more than words about when, else the leftover words, with words about when taken out.
    static func place(in text: String) -> String {
        let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
        let lower = cleaned.lowercased()
        func withoutTimeWords(_ words: String) -> String {
            words.split(separator: " ").map(String.init).filter { !timeWords.contains($0.lowercased()) }
                .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        let markers = [" in ", " for ", " at "].flatMap { marker in lower.ranges(of: marker) }
            .sorted { $0.lowerBound > $1.lowerBound }
        for marker in markers {
            let place = withoutTimeWords(String(cleaned[marker.upperBound...]))
            if !place.isEmpty { return place }
        }
        // No place after a marker: drop the markers and what follows them, then the
        // question words.
        let before = markers.last.map { String(cleaned[..<$0.lowerBound]) } ?? cleaned
        let stop: Set<String> = ["weather", "forecast", "the", "what's", "what", "is", "like", "give", "me", "a"]
        return withoutTimeWords(before.split(separator: " ").filter { !stop.contains($0.lowercased()) }
            .joined(separator: " "))
    }

    // A truthful, personality-free line for when a lookup fails: Vexi never invents.
    static func failureMessage(for request: LookupRequest, error: Error) -> String {
        if case LookupError.notFound = error {
            return "I couldn't find anything on \(request.source) for that, and I'm not going to make something up."
        }
        return "I couldn't reach \(request.host) just now, so I've got nothing — and I won't invent it."
    }
}
