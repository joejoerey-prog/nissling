import Foundation
import SQLite3
import Testing

final class SafariHistoryTests {
    private var root: URL!
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    // Tuesday 27 October 2026, 09:05 UTC.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 9, minute: 5))!
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SafariHistoryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func visit(_ title: String, _ url: String, minutesAgo: Double = 0) -> SafariVisit {
        SafariVisit(url: url, title: title, host: SQLiteSafariHistory.host(of: url), time: now.addingTimeInterval(-minutesAgo * 60))
    }

    private func request(_ message: String) -> SafariHistoryQuery.Request? {
        SafariHistoryQuery.parse(message, now: now, calendar: calendar)
    }

    // MARK: Questions

    @Test func testIsQuestionTrue() {
        #expect(SafariHistoryQuery.isQuestion("find that YouTube video about swift"))
        #expect(SafariHistoryQuery.isQuestion("what was that page about tariffs last month"))
        #expect(SafariHistoryQuery.isQuestion("what did I look at on bbc.co.uk yesterday"))
        #expect(SafariHistoryQuery.isQuestion("which websites did I visit today"))
        #expect(SafariHistoryQuery.isQuestion("what websites did I view on Monday"))
        #expect(SafariHistoryQuery.isQuestion("which pages had I opened yesterday"))
        #expect(!SafariHistoryQuery.isQuestion("open the bbc site"), "Bare open is a request, not a recall")
    }

    @Test func testIsQuestionFalse() {
        #expect(!SafariHistoryQuery.isQuestion("what is a web page?"))
        #expect(!SafariHistoryQuery.isQuestion("what's a website"))
        #expect(!SafariHistoryQuery.isQuestion("how do I find a page in Safari"))
        #expect(!SafariHistoryQuery.isQuestion("open 2"))
        #expect(!SafariHistoryQuery.isQuestion("note buy milk"))
        #expect(!SafariHistoryQuery.isQuestion("find report.pdf"))
    }

    @Test func testNumberCommands() {
        #expect(request("open 2") == .open(2))
        #expect(request("copy 3") == .copy(3))
        #expect(request("show more") == .showMore)
        #expect(request("note buy milk") == nil)
    }

    // MARK: Words and dates

    @Test func testSearchWordsKeepSiteNames() {
        guard case .search(_, let words)? = request("find that YouTube video about swift") else { Issue.record(); return }
        #expect(words == ["youtube", "swift"])
    }

    @Test func testDottedHostStaysOneWord() {
        guard case .search(let interval, let words)? = request("what did I look at on bbc.co.uk yesterday") else { Issue.record(); return }
        #expect(words == ["bbc.co.uk"])
        #expect(interval.start == calendar.date(from: DateComponents(year: 2026, month: 10, day: 26)))
    }

    @Test func testNoDateWithWordsMeansAllTime() {
        guard case .search(let interval, _)? = request("find that YouTube video about swift") else { Issue.record(); return }
        #expect(interval == HistoryQuery.allTime(now: now, calendar: calendar))
    }

    @Test func testNoDateNoWordsMeansToday() {
        guard case .search(let interval, let words)? = request("which websites did I visit today") else { Issue.record(); return }
        #expect(words == [])
        #expect(interval.start == calendar.startOfDay(for: now))
    }

    @Test func testWeekdayAndTodayNotes() {
        // Tuesday 27/10/2026: a bare weekday is the one before today, and says so.
        guard case .search(let monday, _)? = request("which websites did I visit on Monday") else { Issue.record(); return }
        #expect(monday.start == calendar.date(from: DateComponents(year: 2026, month: 10, day: 26)))
        let note = SafariHistoryQuery.dateNote("which websites did I visit on Monday", now: now, calendar: calendar)
        #expect(note.map { HistoryQuery.followUpLine($0, calendar: calendar) } == "That was Monday 26/10/2026. If you meant another Monday, give me the date.")
        guard case .search(let tuesday, _)? = request("which websites did I visit tuesday") else { Issue.record(); return }
        #expect(tuesday.start == calendar.date(from: DateComponents(year: 2026, month: 10, day: 20)))
        #expect(SafariHistoryQuery.dateNote("which websites did I visit tuesday", now: now, calendar: calendar)
                        .map { HistoryQuery.followUpLine($0, calendar: calendar) } == "That was Tuesday 20/10/2026. If you meant another Tuesday, give me the date.")
        #expect(SafariHistoryQuery.dateNote("which websites did I visit today", now: now, calendar: calendar) == nil)
        #expect(SafariHistoryQuery.dateNote("which websites did I visit last tuesday", now: now, calendar: calendar) == nil)
        #expect(SafariHistoryQuery.dateNote("which websites did I visit", now: now, calendar: calendar) == .today)
        #expect(SafariHistoryQuery.dateNote("which websites did I visit on youtube", now: now, calendar: calendar) == nil, "Words and no date search all time")
    }

    @Test func testViewIsNotASearchWord() {
        guard case .search(_, let words)? = request("what websites did I view yesterday") else { Issue.record(); return }
        #expect(words == [])
    }

    @Test func testLastMonth() {
        guard case .search(let interval, let words)? = request("what was that page about tariffs last month") else { Issue.record(); return }
        #expect(words == ["tariffs"])
        #expect(interval.start == calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)))
        #expect(interval.end == calendar.date(from: DateComponents(year: 2026, month: 10, day: 1)))
    }

    @Test func testExactDate() {
        guard case .search(let interval, let words)? = request("which video did I watch on 03/09/2026 about cats") else { Issue.record(); return }
        #expect(words == ["cats"])
        #expect(interval.start == calendar.date(from: DateComponents(year: 2026, month: 9, day: 3)))
    }

    @Test func testUnclearDatePassesThrough() {
        guard case .unclear(let question)? = request("which page did I visit on 31/02/2026") else { Issue.record(); return }
        #expect(question.contains("Which day do you mean?"))
    }

    // MARK: Matching

    @Test func testMatchesFoldCaseAndAccents() {
        let visits = [visit("Café crème recipe", "https://recipes.example.org/c"), visit("Other", "https://x.example.org")]
        #expect(SafariHistoryQuery.matches(visits, words: ["cafe", "CREME"], excludedDomains: []).map(\.title) == ["Café crème recipe"])
    }

    @Test func testMatchesWordInAddress() {
        let visits = [visit("Home", "https://www.bbc.co.uk/news")]
        #expect(SafariHistoryQuery.matches(visits, words: ["bbc.co.uk"], excludedDomains: []).count == 1)
        #expect(SafariHistoryQuery.matches(visits, words: ["bbc", "tariffs"], excludedDomains: []).count == 0)
    }

    @Test func testExcludedDomainsDropVisitsAndSubdomains() {
        let visits = [visit("A", "https://example-excluded.com/a"), visit("B", "https://www.example-excluded.com/b"),
                      visit("C", "https://notexample-excluded.com/c")]
        #expect(SafariHistoryQuery.matches(visits, words: [], excludedDomains: ["example-excluded.com"]).map(\.title) == ["C"])
    }

    @Test func testSecretAddressesAreDropped() {
        let visits = [visit("Account", "https://accounts.example.net/home?token=sk-abcdef1234567890ABCDEF"),
                      visit("Fine", "https://example.net/fine")]
        #expect(SafariHistoryQuery.matches(visits, words: [], excludedDomains: []).map(\.title) == ["Fine"])
    }

    @Test func testConsecutiveDuplicatesCollapseToNewest() {
        let visits = [visit("Old", "https://a.example.org", minutesAgo: 30), visit("New", "https://a.example.org", minutesAgo: 10),
                      visit("Other", "https://b.example.org", minutesAgo: 20)]
        // Newest first: New, Other, Old. The repeat isn't consecutive there, so it stays.
        #expect(SafariHistoryQuery.matches(visits, words: [], excludedDomains: []).map(\.title) == ["New", "Other", "Old"])
        let pair = [visit("Old", "https://a.example.org", minutesAgo: 30), visit("New", "https://a.example.org", minutesAgo: 10)]
        #expect(SafariHistoryQuery.matches(pair, words: [], excludedDomains: []).map(\.title) == ["New"])
    }

    @Test func testSameTitleAndHostAnywhereKeepsNewest() {
        let visits = [visit("Talk", "https://www.youtube.com/watch?v=a&t=10s", minutesAgo: 60),
                      visit("Other", "https://www.youtube.com/watch?v=b", minutesAgo: 30),
                      visit("Talk", "https://www.youtube.com/watch?v=a", minutesAgo: 5)]
        let found = SafariHistoryQuery.matches(visits, words: [], excludedDomains: [])
        #expect(found.map(\.title) == ["Talk", "Other"])
        #expect((found.first?.url) == "https://www.youtube.com/watch?v=a")
    }

    @Test func testCapsAtTwoHundredNewestFirst() {
        let visits = (0..<250).map { visit("Page \($0)", "https://example.org/\($0)", minutesAgo: Double($0)) }
        let kept = SafariHistoryQuery.matches(visits.reversed(), words: [], excludedDomains: [])
        #expect(kept.count == 200)
        #expect((kept.first?.title) == "Page 0")
        #expect((kept.last?.title) == "Page 199")
    }

    @Test func testFakeHistoryFeedsTheFilters() {
        let all = FakeSafariHistory(now: now).visits(in: HistoryQuery.allTime(now: now, calendar: calendar))
        #expect(all.count >= 12)
        let shown = SafariHistoryQuery.matches(all, words: [], excludedDomains: ["example-excluded.com"])
        #expect(!shown.contains { $0.host == "example-excluded.com" })
        #expect(!shown.contains { $0.url.contains("sk-abcdef") })
        #expect(SafariHistoryQuery.matches(all, words: ["cafe"], excludedDomains: []).count == 1)
    }

    // MARK: Re-ranking

    @Test func testRerankPromptHasNoAddresses() {
        let prompt = SafariHistoryQuery.rerankPrompt(words: ["swift"], candidates: [visit("Swift talk", "https://youtube.com/watch?v=secretpath")])
        #expect(prompt.contains("1. Swift talk (youtube.com)"))
        #expect(!prompt.contains("secretpath"))
        #expect(prompt.contains("\"order\""))
    }

    @Test func testParseRerankGood() {
        #expect(SafariHistoryQuery.parseRerank(#"{"order":[3,1,2]}"#, count: 3) == [2, 0, 1])
        #expect(SafariHistoryQuery.parseRerank("Here: ```json\n{\"order\":[2]}\n```", count: 3) == [1, 0, 2])
    }

    @Test func testParseRerankBad() {
        #expect(SafariHistoryQuery.parseRerank(#"{"order":[4,1]}"#, count: 3) == nil)
        #expect(SafariHistoryQuery.parseRerank(#"{"order":[1,1]}"#, count: 3) == nil)
        #expect(SafariHistoryQuery.parseRerank(#"{"order":[0]}"#, count: 3) == nil)
        #expect(SafariHistoryQuery.parseRerank(#"{"order":[]}"#, count: 3) == nil)
        #expect(SafariHistoryQuery.parseRerank("no json", count: 3) == nil)
    }

    // MARK: Lines

    @Test func testListLineFormat() {
        let utc = TimeZone(identifier: "UTC")!
        let rows = [visit("Swift talk", "https://www.youtube.com/a"), visit("", "https://www.bbc.co.uk/b", minutesAgo: 5)]
        let text = SafariHistoryLines.list(rows, timeZone: utc)
        #expect(text.contains("1. Swift talk (youtube.com), 27/10/2026 09:05"))
        #expect(text.contains("2. bbc.co.uk (bbc.co.uk), 27/10/2026 09:00"))
        #expect(!text.contains("https://"))
        #expect(!text.contains("show more"))
    }

    @Test func testListOffersShowMoreAndPages() {
        let rows = (0..<25).map { visit("P\($0)", "https://example.org/\($0)", minutesAgo: Double($0)) }
        #expect(SafariHistoryLines.list(rows).contains("show more"))
        let second = SafariHistoryLines.list(rows, from: 10, count: 20)
        #expect(second.contains("11. P10"))
        #expect(second.contains("25. P24"))
    }

    @Test func testLinksFollowRowsAndPages() {
        let rows = (0..<25).map { visit("P\($0)", "https://example.org/\($0)", minutesAgo: Double($0)) }
        let first = SafariHistoryLines.links(rows)
        #expect(first.map(\.label) == (0..<10).map { "P\($0)" })
        #expect(first.map(\.url.absoluteString) == (0..<10).map { "https://example.org/\($0)" })
        let second = SafariHistoryLines.links(rows, from: 10, count: 20)
        #expect((second.first?.label) == "P10")
        #expect((second.last?.url.absoluteString) == "https://example.org/24")
        #expect(second.count == 15)
    }

    @Test func testNothingLineNamesWordsAndSpan() {
        let yesterday = DateInterval(start: calendar.date(from: DateComponents(year: 2026, month: 10, day: 26))!,
                                     end: calendar.date(from: DateComponents(year: 2026, month: 10, day: 27))!)
        let text = SafariHistoryLines.nothing(words: ["bbc.co.uk"], interval: yesterday, calendar: calendar)
        #expect(text.contains("bbc.co.uk"))
        #expect(text.contains("26/10/2026"))
        #expect(SafariHistoryLines.nothing(words: ["x"], interval: HistoryQuery.allTime(now: now, calendar: calendar), calendar: calendar)
            .contains("in your Safari history"))
    }

    @Test func testConfirmLineShowsHostNotAddress() {
        let line = SafariHistoryLines.confirmOpen(visit("Swift talk", "https://www.youtube.com/watch?v=abc"))
        #expect(line == "Open Swift talk (youtube.com)? Say yes.")
    }

    // MARK: SQLite reader

    private func makeDatabase(_ name: String = "History.db") throws -> String {
        let path = root.appending(path: name).path
        var db: OpaquePointer?
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func at(_ minutesAgo: Double) -> Double { now.addingTimeInterval(-minutesAgo * 60).timeIntervalSinceReferenceDate }
        let sql = """
            CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT NOT NULL, domain_expansion TEXT, visit_count INTEGER);
            CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER NOT NULL, visit_time REAL NOT NULL,
                title TEXT, load_successful BOOLEAN NOT NULL DEFAULT 1, redirect_source INTEGER, redirect_destination INTEGER);
            INSERT INTO history_items (id, url) VALUES (1, 'https://www.youtube.com/watch?v=1'), (2, 'https://bbc.co.uk/news'),
                (3, 'https://failed.example.org'), (4, 'https://hop.example.org'), (5, 'https://old.example.org');
            INSERT INTO history_visits (history_item, visit_time, title, load_successful, redirect_destination) VALUES
                (1, \(at(10)), 'Swift talk', 1, NULL),
                (2, \(at(60)), NULL, 1, NULL),
                (3, \(at(20)), 'Failed', 0, NULL),
                (4, \(at(30)), 'Hop', 1, 2),
                (5, \(at(60 * 24 * 30)), 'Old', 1, NULL);
            """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        return path
    }

    @Test func testReaderMapsRowsAndSkipsFailedAndRedirects() throws {
        let reader = SQLiteSafariHistory(path: try makeDatabase())
        let visits = try reader.visits(in: DateInterval(start: now.addingTimeInterval(-86_400), end: now))
        #expect(visits.map(\.title) == ["Swift talk", ""])
        #expect(visits.map(\.host) == ["youtube.com", "bbc.co.uk"])
        #expect(visits[0].url == "https://www.youtube.com/watch?v=1")
        #expect(abs((visits[0].time.timeIntervalSince1970) - (now.addingTimeInterval(-600).timeIntervalSince1970)) <= 0.01)
    }

    @Test func testReaderHonoursInterval() throws {
        let reader = SQLiteSafariHistory(path: try makeDatabase())
        #expect(try reader.visits(in: DateInterval(start: now.addingTimeInterval(-30 * 60), end: now)).count == 1)
        #expect(try reader.visits(in: HistoryQuery.allTime(now: now, calendar: calendar)).count == 3)
    }

    @Test func testReaderMissingFile() {
        let reader = SQLiteSafariHistory(path: root.appending(path: "nope.db").path)
        #expect { try reader.visits(in: DateInterval(start: now.addingTimeInterval(-60), end: now)) } throws: { ($0 as? SafariHistoryError) == .missing }
    }
}
