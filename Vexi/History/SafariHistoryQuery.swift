import Foundation

// Milestone 12a: which chat messages ask about Safari history, what they search for, and
// how the rows are filtered and ordered. Pure, so it can be unit tested widely. Dates and
// search words come from HistoryQuery.resolve, so the date words are the same everywhere.
enum SafariHistoryQuery {
    enum Request: Equatable {
        case search(interval: DateInterval, words: [String])
        // The date can't be read; Vexi asks (HistoryQuery's question).
        case unclear(String)
        // "open 2", "copy 2", "show more": only meant right after a Safari list.
        case open(Int)
        case copy(Int)
        case showMore
    }

    static let webWords = ["safari", "site", "sites", "website", "websites", "web page", "web pages", "webpage",
                           "webpages", "page", "pages", "video", "videos", "youtube", "browsing", "browser history",
                           "link", "links"]
    static let recallWords = ["find", "what was", "which", "when did i", "look at", "looked at", "visited", "visit",
                              "watched", "watch", "read", "saw", "seen", "view", "viewed", "opened"]
    // Plain "what is a web page?" is not a recall, unless it also speaks of the past.
    private static let definitionalStarts = ["what is", "what's a", "what's an", "what are", "how do", "how does", "how to",
                                             "what does"]
    private static let pastWords = ["visited", "watched", "saw", "seen", "looked at", "did i", "i read", "viewed", "opened"]
    // Words that are not a site's name: dropped from the search words.
    static let genericWords: Set<String> = [
        "safari", "site", "sites", "website", "websites", "web", "page", "pages", "webpage", "webpages", "video", "videos",
        "link", "links", "browsing", "browser", "history", "find", "watched", "watch", "visited", "visit", "looked",
        "look", "saw", "seen", "read", "view", "viewed", "opened", "that", "the", "about", "on",
    ]
    // "report.pdf" is a file name, not a website.
    private static let fileExtensions: Set<String> = [
        "pdf", "txt", "doc", "docx", "xls", "xlsx", "csv", "png", "jpg", "jpeg", "gif", "heic", "mov", "mp4", "mp3", "zip",
        "md", "swift", "app", "key", "pages", "numbers", "rtf", "json", "xml", "html", "dmg",
    ]

    static func isQuestion(_ message: String) -> Bool {
        let lower = HistoryQuery.normalised(message)
        let padded = " " + lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "-" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".-")) }.joined(separator: " ") + " "
        func has(_ phrase: String) -> Bool { padded.contains(" \(phrase) ") }
        if definitionalStarts.contains(where: { lower.hasPrefix($0 + " ") }), !pastWords.contains(where: has) { return false }
        let web = webWords.contains(where: has) || !hosts(in: lower).isEmpty
        return web && recallWords.contains(where: has)
    }

    // "open 2", "copy 2" and "show more" reuse the file help parser; a question comes first.
    static func parse(_ message: String, now: Date, calendar: Calendar = .current) -> Request? {
        guard isQuestion(message) else {
            switch FileQuery.parse(message) {
            case .openNumber(let number): return .open(number)
            case .copy(let number): return .copy(number)
            case .showMore: return .showMore
            default: return nil
            }
        }
        switch HistoryQuery.resolve(message, now: now, calendar: calendar) {
        case .unclear(let question):
            return .unclear(question)
        case .ready(let resolved):
            let words = searchWords(message, terms: resolved.searchTerms)
            // No date words: everything when there is something to search for, else today.
            let interval = resolved.isDefault && !words.isEmpty ? HistoryQuery.allTime(now: now, calendar: calendar) : resolved.interval
            return .search(interval: interval, words: words)
        }
    }

    // The day Vexi assumed, to say back after a list. A search with words and no date looked at
    // all time, so it gets no "today" note.
    static func dateNote(_ message: String, now: Date, calendar: Calendar = .current) -> HistoryQuery.DateNote? {
        guard case .ready(let resolved) = HistoryQuery.resolve(message, now: now, calendar: calendar),
              let note = resolved.dateNote else { return nil }
        if note == .today, !searchWords(message, terms: resolved.searchTerms).isEmpty { return nil }
        return note
    }

    // Site words stay ("youtube", "bbc"); a dotted host ("bbc.co.uk") stays as one word.
    static func searchWords(_ message: String, terms: [String]) -> [String] {
        let found = hosts(in: HistoryQuery.normalised(message))
        let pieces = Set(found.flatMap { $0.split(separator: ".").map(String.init) })
        return terms.filter { !genericWords.contains($0) && !pieces.contains($0) } + found
    }

    // Dotted names such as "bbc.co.uk", leaving out file names and dates; no leading "www.".
    private static func hosts(in lower: String) -> [String] {
        var seen = Set<String>()
        return lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "-" })
            .compactMap { token -> String? in
                let text = token.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
                guard let domain = ExclusionList.normalisedDomain(text),
                      let last = domain.split(separator: ".").last, last.count >= 2, last.allSatisfy(\.isLetter),
                      !fileExtensions.contains(String(last)) else { return nil }
                return domain
            }
            .filter { seen.insert($0).inserted }
    }

    static let maxKept = 200

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // Every word in the title or address; excluded sites and addresses with secrets dropped;
    // repeats of the same title on the same site (or same address, if untitled) kept once, the newest;
    // the same address twice in a row too; newest first, at most 200.
    static func matches(_ visits: [SafariVisit], words: [String], excludedDomains: [String]) -> [SafariVisit] {
        let wanted = words.map(folded)
        var kept: [SafariVisit] = []
        var seen = Set<String>()
        for visit in visits.sorted(by: { $0.time > $1.time }) {
            guard !excludedDomains.contains(where: { ExclusionList.host(visit.host, isOn: $0) }),
                  !SecretFilter.containsSecret(visit.url) else { continue }
            let haystack = folded(visit.title + " " + visit.url)
            guard wanted.allSatisfy({ haystack.contains($0) }) else { continue }
            if kept.last?.url == visit.url { continue }
            let title = folded(visit.title.trimmingCharacters(in: .whitespacesAndNewlines))
            guard seen.insert(title.isEmpty ? visit.url : title + "\u{0}" + visit.host).inserted else { continue }
            kept.append(visit)
            if kept.count == maxKept { break }
        }
        return kept
    }

    // MARK: Re-ranking by the local model

    static let rerankLimit = 30

    // Titles and sites only, never the whole address. The answer's numbers start at 1.
    static func rerankPrompt(words: [String], candidates: [SafariVisit]) -> String {
        let lines = candidates.prefix(rerankLimit).enumerated().map { "\($0.offset + 1). \($0.element.title.isEmpty ? "(no title)" : $0.element.title) (\($0.element.host))" }
        return """
        The user is looking for a web page they visited. Their words: \(words.isEmpty ? "(none)" : words.joined(separator: " ")). \
        Here are candidates, numbered:
        \(lines.joined(separator: "\n"))
        Put the candidates in order, best match for the user's words first. Answer with JSON only, like \
        {"order":[3,1,2]}, using each number once.
        """
    }

    // The 0-based order the model chose, or nil if the answer isn't valid: a number out of range
    // or repeated. Numbers it left out follow in their original order.
    static func parseRerank(_ json: String, count: Int) -> [Int]? {
        guard count > 0, let start = json.firstIndex(of: "{"), let end = json.lastIndex(of: "}"), start < end,
              let data = String(json[start...end]).data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let numbers = object["order"] as? [Int], !numbers.isEmpty else { return nil }
        var seen = Set<Int>()
        for number in numbers where !(1...count).contains(number) || !seen.insert(number).inserted { return nil }
        return numbers.map { $0 - 1 } + (0..<count).filter { !seen.contains($0 + 1) }
    }
}

// Fixed text for Safari history in chat.
enum SafariHistoryLines {
    static let off = "Safari History is off. Turn it on in Settings → Privacy."
    static let noAccess = "I can't read Safari's history without Full Disk Access. Turn it on for Nissling in System Settings → Privacy & Security → Full Disk Access, then ask again. Yes, macOS makes you do it by hand."
    static let missing = "I couldn't find Safari's history file. Either Safari has never run here or someone wiped it, and I'm not guessing which."
    static let unreadable = "Safari's history file wouldn't open. I won't guess why. Try again in a moment."
    static let noMore = "That was the whole list."
    static let leftIt = "Left it. Nothing was opened."
    static let opened = "Opened it in your browser."
    static let openFailed = "macOS wouldn't open that address. Nothing happened."

    static func nothing(words: [String], interval: DateInterval, calendar: Calendar = .current) -> String {
        let what = words.isEmpty ? "any pages" : "pages matching \u{201C}\(words.joined(separator: " "))\u{201D}"
        return "I found no \(what) \(span(interval, calendar: calendar)). Safari doesn't record private windows, and I can't find what it never kept."
    }

    // "1. Title (site), 27/10/2026 17:03", from `start` (0-based) for up to `count`.
    static func list(_ visits: [SafariVisit], from start: Int = 0, count: Int = 10, timeZone: TimeZone = .current) -> String {
        let end = min(visits.count, start + count)
        let rows = (start..<end).map { "\($0 + 1). \(label(visits[$0])) (\(visits[$0].host)), \(stamp(visits[$0].time, timeZone))" }
        let more = end < visits.count
        return "Found \(visits.count) from Safari. Here are \(start + 1) to \(end):\n" + rows.joined(separator: "\n")
            + (more ? "\nSay \u{201C}open 2\u{201D}, \u{201C}copy 2\u{201D} or \u{201C}show more\u{201D}."
                : "\nSay \u{201C}open 2\u{201D} or \u{201C}copy 2\u{201D}.")
    }

    static func confirmOpen(_ visit: SafariVisit) -> String {
        "Open \(label(visit)) (\(visit.host))? Say yes."
    }

    static func copied(_ visit: SafariVisit) -> String {
        "Copied the address of \(label(visit)) (\(visit.host))."
    }

    static func noNumber(_ number: Int, of count: Int) -> String {
        "There's no number \(number) in that list. It only goes up to \(count)."
    }

    // The title, or the site if the page had none; long titles are cut.
    // One link per row of `list`, with the exact label text the row shows; rows with a bad address stay plain.
    static func links(_ visits: [SafariVisit], from start: Int = 0, count: Int = 10) -> [ChatLink] {
        visits[start..<min(visits.count, start + count)].compactMap { visit in
            URL(string: visit.url).map { ChatLink(label: label(visit), url: $0) }
        }
    }

    private static func label(_ visit: SafariVisit) -> String {
        let title = visit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return visit.host }
        return title.count > 70 ? String(title.prefix(69)) + "…" : title
    }

    private static func stamp(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter.string(from: date)
    }

    private static func span(_ interval: DateInterval, calendar: Calendar) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_GB")
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        day.dateFormat = "dd/MM/yyyy"
        // The whole recorded past (HistoryQuery.allTime) is ten years.
        if interval.duration > 5 * 365 * 86_400 { return "in your Safari history" }
        let last = interval.end.addingTimeInterval(-1)
        if calendar.isDate(interval.start, inSameDayAs: last) { return "on \(day.string(from: interval.start))" }
        return "between \(day.string(from: interval.start)) and \(day.string(from: last))"
    }
}
