import Foundation
import Testing

// Milestone 10a: when the weather shows, and what it says.
struct WeatherBubbleTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 23) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    @Test func testNothingBeforeSevenThenTheFirstChanceAfter() {
        #expect(!WeatherBubble.isDue(now: at(6, 59), lastAttempt: nil, calendar: calendar))
        #expect(WeatherBubble.isDue(now: at(7, 0), lastAttempt: nil, calendar: calendar))
        #expect(WeatherBubble.isDue(now: at(9, 30), lastAttempt: at(22, day: 22), calendar: calendar), "A new day starts again after 7:00, whenever the last one was")
    }

    @Test func testThenEveryThreeHours() {
        let last = at(8, 0)
        #expect(!WeatherBubble.isDue(now: at(10, 59), lastAttempt: last, calendar: calendar))
        #expect(WeatherBubble.isDue(now: at(11, 0), lastAttempt: last, calendar: calendar))
        #expect(!WeatherBubble.isDue(now: at(6, 0, day: 24), lastAttempt: last, calendar: calendar), "Never before 7:00, even on a new day")
    }

    @Test func testTheLineUsesOpenMeteosNumbersAndWords() {
        let rain = WeatherNow(temperature: 9.4, code: 61, wind: 19.6)
        #expect(WeatherBubble.line(place: "Leeds, England, United Kingdom", weather: rain, personality: false) == "Leeds: 9°C, rain, wind 20 km/h.")
        let rude = WeatherBubble.line(place: "Leeds, England, United Kingdom", weather: rain, personality: true, pick: 0)
        #expect(rude == ("Leeds: 9°C, rain, wind 20 km/h. " + WeatherBubble.jabs(for: .wet)[0]))
        #expect(WeatherBubble.line(place: "Leeds", weather: WeatherNow(), personality: true) == nil, "Nothing usable means no line")
    }

    @Test func testTheJabMatchesTheConditions() {
        #expect(WeatherBubble.condition(WeatherNow(temperature: 9, code: 80, wind: 50)) == .wet, "Rain wins over wind")
        #expect(WeatherBubble.condition(WeatherNow(temperature: -2, code: 73)) == .snow)
        #expect(WeatherBubble.condition(WeatherNow(temperature: 1, code: 2)) == .cold)
        #expect(WeatherBubble.condition(WeatherNow(temperature: 28, code: 0)) == .hot)
        #expect(WeatherBubble.condition(WeatherNow(temperature: 12, code: 3, wind: 45)) == .windy)
        #expect(WeatherBubble.condition(WeatherNow(temperature: 15, code: 0, wind: 5)) == .clear)
        #expect(WeatherBubble.condition(WeatherNow(temperature: 15, code: 3, wind: 5)) == .mild)
        #expect(WeatherBubble.condition(WeatherNow()) == .mild)
    }

    @Test(arguments: [WeatherBubble.Condition.wet, .snow, .cold, .hot, .windy, .clear, .mild])
    func testEveryConditionHasJabs(condition: WeatherBubble.Condition) {
        #expect(!WeatherBubble.jabs(for: condition).isEmpty)
    }

    @Test func testPicksStayInRange() {
        let line = WeatherBubble.line(place: "Leeds", weather: WeatherNow(temperature: 9), personality: true, pick: -7)
        #expect(line != nil)
    }

    @Test func testTheForecastReplyIsParsedOnce() throws {
        let json = #"{"current":{"temperature_2m":9.4,"weather_code":61,"wind_speed_10m":19.6}}"#
        let now = try WebLookupClient.parseCurrent(Data(json.utf8))
        #expect(now == WeatherNow(temperature: 9.4, code: 61, wind: 19.6))
        #expect(try WebLookupClient.parseForecast(Data(json.utf8), placeName: "Leeds") == "Weather in Leeds: 9°C, rain, wind 20 km/h.", "Chat lookups are unchanged")
    }

    @Test func testOnlyAllowedHostsAreUsed() throws {
        let client = WebLookupClient()
        #expect((try client.geocodeRequest("Leeds").url?.host) == "geocoding-api.open-meteo.com")
        #expect((try client.forecastRequest(latitude: 53.8, longitude: -1.55).url?.host) == "api.open-meteo.com")
    }
}
