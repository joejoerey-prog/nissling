import CoreGraphics
import Foundation
import Observation

// Milestone 10a: the weather in the thought bubble. With the switch on and a place saved,
// Vexi shows one fixed line, built from Open-Meteo's own numbers and words, the first time
// it can after 7:00 each day and then every 3 hours. Only the place name (once, when it's
// saved) and then its coordinates leave the Mac; nothing is saved to memory or history.

// The current conditions, as Open-Meteo gives them.
struct WeatherNow: Equatable, Sendable {
    var temperature: Double?
    var code: Int?
    var wind: Double?
}

protocol WeatherSource: Sendable {
    func place(_ name: String) async throws -> WebLookupClient.GeoLocation
    func current(latitude: Double, longitude: Double) async throws -> WeatherNow
}

// The rules, kept free of UI and network code so they can be unit tested.
enum WeatherBubble {
    static let earliestHour = 7
    static let interval: TimeInterval = 3 * 60 * 60
    // UI tests only (with --vexi-fast-weather): any hour, every few seconds.
    static let fastInterval: TimeInterval = 5

    // Due the first time after the earliest hour each day, then once the interval has
    // passed since the last try.
    static func isDue(now: Date, lastAttempt: Date?, earliestHour: Int = earliestHour,
                      interval: TimeInterval = interval, calendar: Calendar = .current) -> Bool {
        guard calendar.component(.hour, from: now) >= earliestHour else { return false }
        guard let lastAttempt else { return true }
        if !calendar.isDate(lastAttempt, inSameDayAs: now) { return true }
        return now.timeIntervalSince(lastAttempt) >= interval
    }

    // "Leeds: 9°C, rain, wind 20 km/h." plus, with the personality on, a jab chosen from
    // the conditions. Nil when Open-Meteo gave nothing usable.
    static func line(place: String, weather: WeatherNow, personality: Bool, pick: Int = 0) -> String? {
        var parts: [String] = []
        if let temperature = weather.temperature, temperature.isFinite { parts.append("\(Int(temperature.rounded()))°C") }
        if let code = weather.code { parts.append(WebLookupClient.weatherDescription(code)) }
        if let wind = weather.wind, wind.isFinite { parts.append("wind \(Int(wind.rounded())) km/h") }
        guard !parts.isEmpty else { return nil }
        let shortPlace = place.split(separator: ",").first.map(String.init) ?? place
        let facts = "\(shortPlace): " + parts.joined(separator: ", ") + "."
        guard personality else { return facts }
        let jabs = jabs(for: condition(weather))
        return facts + " " + jabs[abs(pick) % jabs.count]
    }

    enum Condition: Equatable {
        case wet, snow, cold, hot, windy, clear, mild
    }

    // Wet or snowy weather first, then the temperature, then the wind.
    static func condition(_ weather: WeatherNow) -> Condition {
        switch weather.code ?? -1 {
        case 51...67, 80...82, 95...99: return .wet
        case 71...77, 85, 86: return .snow
        default: break
        }
        if let temperature = weather.temperature, temperature <= 3 { return .cold }
        if let temperature = weather.temperature, temperature >= 25 { return .hot }
        if let wind = weather.wind, wind >= 40 { return .windy }
        if weather.code == 0 { return .clear }
        return .mild
    }

    static func jabs(for condition: Condition) -> [String] {
        switch condition {
        case .wet: ["Coat, obviously, unless you enjoy being damp.", "Perfect excuse to stay glued to that screen, then."]
        case .snow: ["Snow. Try not to slip on your way to the kettle.", "Wrap up, or don't. I'm not your mum."]
        case .cold: ["Freezing. Wear a jumper, genius.", "Cold enough to make your typing even worse."]
        case .hot: ["Hot. Drink some water before you melt into the chair.", "Too warm to work. Not that that's stopped you."]
        case .windy: ["Windy. Hold on to anything you value, like your attention span.", "Blowy out there. Bin day chaos guaranteed."]
        case .clear: ["Clear skies. You could go outside. Wild idea, I know.", "Lovely out. Shame you'll see it through a window."]
        case .mild: ["Nothing dramatic, so no excuses today.", "Perfectly average weather, much like your to-do list."]
        }
    }
}

// Runs the timer, fetches and shows the line. Settings binds to it for the switch and
// the place.
@MainActor
@Observable
final class WeatherReporter {
    static let fastArgument = "--vexi-fast-weather"

    var isEnabled: Bool {
        didSet {
            preferences.isWeatherEnabled = isEnabled
            activity?("Weather: \(isEnabled ? "on" : "off").")
            restart()
        }
    }
    private(set) var placeName: String?
    private(set) var placeError: String?
    private(set) var isSavingPlace = false

    // Set by the app delegate.
    @ObservationIgnored var canShow: () -> Bool = { false }
    @ObservationIgnored var show: ((String) -> Void)?
    @ObservationIgnored var activity: ((String) -> Void)?

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let source: any WeatherSource
    @ObservationIgnored private let isFast: Bool
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var isFetching = false

    init(preferences: VexiPreferences, source: any WeatherSource,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.preferences = preferences
        self.source = source
        isFast = arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(Self.fastArgument)
        isEnabled = preferences.isWeatherEnabled
        placeName = preferences.weatherPlace?.name
        restart()
    }

    // Looks the place up once and keeps its name and coordinates.
    func setPlace(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSavingPlace = true
        defer { isSavingPlace = false }
        do {
            let found = try await source.place(trimmed)
            preferences.weatherPlace = found
            placeName = found.name
            placeError = nil
            activity?("Weather: place set.")
        } catch {
            placeError = (error as? LookupError) == .notFound
                ? "Open-Meteo doesn't know that place. Try a town or city name."
                : "Couldn't reach Open-Meteo. Check your connection and try again."
        }
    }

    // The screen is locked: checked directly, so it works with watching off.
    static var isScreenLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func restart() {
        tickTask?.cancel()
        tickTask = nil
        guard isEnabled else { return }
        let tick: Duration = isFast ? .seconds(1) : .seconds(60)
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: tick)
            }
        }
    }

    private func check() {
        guard isEnabled, !isFetching, let place = preferences.weatherPlace else { return }
        let now = Date()
        guard WeatherBubble.isDue(now: now, lastAttempt: preferences.weatherLastAttempt,
                                  earliestHour: isFast ? 0 : WeatherBubble.earliestHour,
                                  interval: isFast ? WeatherBubble.fastInterval : WeatherBubble.interval),
              canShow() else { return }
        preferences.weatherLastAttempt = now
        isFetching = true
        let source = source
        Task { [weak self] in
            defer { self?.isFetching = false }
            do {
                let weather = try await source.current(latitude: place.latitude, longitude: place.longitude)
                guard let self, self.isEnabled else { return }
                guard let line = WeatherBubble.line(place: place.name, weather: weather,
                                                    personality: self.preferences.isPersonalityEnabled,
                                                    pick: Int.random(in: 0..<2)) else {
                    self.activity?("Weather: Open-Meteo gave nothing usable.")
                    return
                }
                guard self.canShow() else {
                    self.activity?("Weather: fetched, but not shown (Nissling was busy).")
                    return
                }
                self.show?(line)
                self.activity?("Weather: shown.")
            } catch {
                self?.activity?("Weather: couldn't reach Open-Meteo. Trying again at the next slot.")
            }
        }
    }
}

extension WebLookupClient: WeatherSource {
    func place(_ name: String) async throws -> GeoLocation {
        try Self.parseGeocode(try await lookupData(for: try geocodeRequest(name)))
    }

    func current(latitude: Double, longitude: Double) async throws -> WeatherNow {
        try Self.parseCurrent(try await lookupData(for: try forecastRequest(latitude: latitude, longitude: longitude)))
    }
}

// UI tests only: a canned place and canned rain, never the network.
struct FakeWeatherSource: WeatherSource {
    static let launchArgument = "--vexi-fake-weather"

    func place(_ name: String) async throws -> WebLookupClient.GeoLocation {
        WebLookupClient.GeoLocation(name: "\(name), Fakeshire", latitude: 53.8, longitude: -1.55)
    }

    func current(latitude: Double, longitude: Double) async throws -> WeatherNow {
        WeatherNow(temperature: 9, code: 61, wind: 20)
    }
}
