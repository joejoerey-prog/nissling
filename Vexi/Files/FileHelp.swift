import Foundation

// File and app help in chat (Documentation/FullDiskFileAssistantScope.md): find files and
// folders by name (never their contents), suggest the usual folder for a kind of file, and
// open what the user names after a yes. Paths stay in the chat: never logged, never sent
// to a cloud model, never remembered.

// One search result. Its full path is shown only in the chat.
struct FoundItem: Equatable, Sendable {
    enum Kind: String, Sendable { case app, folder, file }

    let url: URL
    let kind: Kind
    // Spotlight's dates, or the folder walk's modified date; nil when unknown.
    var modified: Date? = nil
    var lastUsed: Date? = nil

    var name: String { url.lastPathComponent }
    // "Safari", not "Safari.app".
    // "Invoice.pdf.app" keeps ".app", and nothing that reorders or breaks the text is shown.
    var displayName: String {
        let short = url.deletingPathExtension()
        let shown = kind == .app && short.pathExtension.isEmpty ? short.lastPathComponent : name
        return String(String.UnicodeScalarView(shown.unicodeScalars.filter {
            !$0.properties.isBidiControl && ![.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }))
    }
}

// The disk. The app uses Spotlight, with a folder walk as fallback; tests use the fake.
protocol FileSource: Sendable {
    var home: URL { get }
    var hasFullDiskAccess: Bool { get }
    // Items under the roots whose names contain the words. Exclusions are applied after.
    // `noise` names folders the folder walk never enters (the user's noise list).
    func search(words: [String], in roots: [URL], noise: [String]) async -> [FoundItem]
    // Items Spotlight says were used on a day inside the interval (`kMDItemUsedDates`), with
    // `lastUsed` and `modified` filled. Exclusions are applied after, as for `search`.
    func used(in interval: DateInterval, roots: [URL]) async -> [FoundItem]
    // The usual folder for a place, if it exists.
    func usualFolder(_ place: FileQuery.Place) -> URL?
    // macOS's own open; true when it worked.
    func open(_ url: URL) async -> Bool
    // Show in Finder, and copy the full path. Neither changes anything.
    func reveal(_ url: URL) async
    func copyPath(_ url: URL) async
}

// Reads a chat message as a file request, with fixed rules and never the model.
enum FileQuery {
    enum Place: String, Equatable, Sendable {
        case screenshots, downloads, documents, desktop, pictures, music, movies, applications, iCloud
    }

    // "pdf", "photos" and so on: matched by extension or item kind (FileRules.matchesKind).
    enum KindWord: String, Equatable, Sendable { case pdf, photo, video, spreadsheet, document, folder, app }
    enum TimeWord: Equatable, Sendable { case today, yesterday, thisWeek, lastWeek, thisMonth }

    struct Filter: Equatable, Sendable {
        var kind: KindWord? = nil
        var time: TimeWord? = nil
        var isEmpty: Bool { kind == nil && time == nil }
    }

    enum Request: Equatable, Sendable {
        case find(String, Filter = Filter())
        case suggest(Place)
        case open(String, Filter = Filter())
        // "open 2": the second item of the last list.
        case openNumber(Int)
        // "show 2" in Finder, "copy 2" the path: no yes needed, nothing changes.
        case show(Int)
        case copy(Int)
        // "show more": items 11 to 30 of the last list.
        case showMore
        // A kind or time word but no name left, such as "find pdfs from today".
        case needName
    }

    enum Reply: Equatable, Sendable { case yes, no, other }

    static let placeWords: [String: Place] = [
        "screenshot": .screenshots, "screenshots": .screenshots, "screen shots": .screenshots,
        "download": .downloads, "downloads": .downloads, "documents": .documents, "docs": .documents,
        "desktop": .desktop, "pictures": .pictures, "photos": .pictures, "music": .music, "songs": .music,
        "movies": .movies, "videos": .movies, "apps": .applications, "applications": .applications,
        "icloud": .iCloud, "icloud drive": .iCloud,
    ]
    // A "where is" or "find" message counts only with one of these, or a name like "report.pdf",
    // so "where is London?" stays ordinary chat.
    static let fileWords: Set<String> = ["file", "files", "folder", "folders", "app", "application", "document"]
    static let findLeads = [["search", "for"], ["look", "for"], ["where", "is"], ["where's"], ["wheres"],
                            ["where", "are"], ["where", "do", "i", "keep"], ["where", "do"], ["find"], ["locate"]]
    static let openLeads = [["open"], ["launch"]]
    static let kindWords: [String: KindWord] = [
        "pdf": .pdf, "pdfs": .pdf, "photo": .photo, "photos": .photo, "image": .photo, "images": .photo,
        "video": .video, "videos": .video, "spreadsheet": .spreadsheet, "spreadsheets": .spreadsheet,
        "document": .document, "documents": .document, "folder": .folder, "folders": .folder,
        "app": .app, "apps": .app,
    ]
    private static let timePhrases: [([String], TimeWord)] = [
        (["today"], .today), (["yesterday"], .yesterday), (["this", "week"], .thisWeek),
        (["last", "week"], .lastWeek), (["this", "month"], .thisMonth),
    ]
    private static let timeLeads: Set<String> = ["from", "since", "modified"]
    private static let polite: Set<String> = ["can", "could", "would", "will", "you", "please", "vexi", "nissling", "hey", "oi"]
    private static let leadingFillers: Set<String> = ["my", "the", "a", "an", "me", "file", "files", "folder", "folders",
                                                      "app", "application", "called", "named"]
    private static let trailingFillers: Set<String> = ["file", "files", "folder", "folders", "app", "application", "on",
                                                       "my", "mac", "computer", "disk", "kept", "stored", "saved", "go", "is", "are"]

    static func parse(_ message: String) -> Request? {
        var words = ReminderParser.normalise(message).split(separator: " ").map(String.init)
        while let first = words.first, polite.contains(first) { words.removeFirst() }
        if let lead = openLeads.first(where: { words.starts(with: $0) }) {
            let rest = Array(words.dropFirst(lead.count))
            if let number = number(rest) { return .openNumber(number) }
            let target = clean(rest)
            guard !target.isEmpty else { return nil }
            // A name made only of kind or time words ("open downloads") keeps today's meaning.
            let (name, filter) = extract(rest)
            return name.isEmpty ? .open(target) : .open(name, filter)
        }
        if let verb = words.first, verb == "show" || verb == "copy" {
            var rest = Array(words.dropFirst())
            if verb == "show", rest == ["more"] { return .showMore }
            if verb == "copy", rest.first == "path" { rest.removeFirst() }
            guard let number = number(rest) else { return nil }
            return verb == "show" ? .show(number) : .copy(number)
        }
        guard let lead = findLeads.first(where: { words.starts(with: $0) }) else { return nil }
        let rest = Array(words.dropFirst(lead.count))
        let target = clean(rest)
        guard !target.isEmpty else { return nil }
        if let place = placeWords[target] { return .suggest(place) }
        let (name, filter) = extract(rest)
        // A kind word ("tax pdf") makes it a file request; a time word alone doesn't.
        let fileLike = rest.contains(where: fileWords.contains) || rest.contains(where: looksLikeFileName) || filter.kind != nil
        guard fileLike else { return nil }
        return name.isEmpty ? .needName : .find(name, filter)
    }

    private static let openedFileWords: Set<String> = [
        "file", "files", "document", "documents", "doc", "docs", "pdf", "pdfs", "spreadsheet", "spreadsheets",
        "photo", "photos", "picture", "pictures", "image", "images",
    ]
    private static let openedUseWords: Set<String> = ["open", "opened", "used", "use", "edit", "edited"]
    private static let openedUsePhrases = [["worked", "on"], ["looked", "at"]]

    // "what files did I open on Monday?": a file word and a use word. A message that starts
    // with "open" is an open-by-name request, left to `parse`.
    static func isOpenedQuestion(_ message: String) -> Bool {
        var words = ReminderParser.normalise(message).replacingOccurrences(of: ",", with: "")
            .split(separator: " ").map(String.init)
        while let first = words.first, polite.contains(first) { words.removeFirst() }
        guard words.first != "open", words.contains(where: openedFileWords.contains) else { return false }
        return words.contains(where: openedUseWords.contains)
            || openedUsePhrases.contains { phrase in words.indices.contains { words.dropFirst($0).starts(with: phrase) } }
    }

    // Takes the kind and time words out of the name.
    private static func extract(_ words: [String]) -> (name: String, filter: Filter) {
        var filter = Filter()
        var kept: [String] = []
        var index = 0
        while index < words.count {
            let lead = timeLeads.contains(words[index]) ? 1 : 0
            if let match = timePhrases.first(where: { words.dropFirst(index + lead).starts(with: $0.0) }) {
                filter.time = match.1
                index += lead + match.0.count
            } else if let kind = kindWords[words[index]] {
                filter.kind = filter.kind ?? kind
                index += 1
            } else {
                kept.append(words[index])
                index += 1
            }
        }
        return (clean(kept), filter)
    }

    static func reply(_ message: String) -> Reply {
        let lower = ReminderParser.normalise(message).replacingOccurrences(of: ",", with: "")
        let yes: Set<String> = ["yes", "y", "yep", "yeah", "yes please", "ok", "okay", "sure", "do it", "go ahead",
                                "open it", "yes open it", "confirm"]
        let no: Set<String> = ["no", "nope", "cancel", "never mind", "nevermind", "don't", "dont", "stop", "no thanks",
                               "leave it", "forget it"]
        if yes.contains(lower) { return .yes }
        return no.contains(lower) ? .no : .other
    }

    // "2", "number 2" or "no. 2".
    private static func number(_ words: [String]) -> Int? {
        let digits = words.count == 2 && ["number", "no", "no."].contains(words[0]) ? words[1] : (words.count == 1 ? words[0] : "")
        guard let value = Int(digits), value > 0 else { return nil }
        return value
    }

    private static func clean(_ words: [String]) -> String {
        var words = words
        while let first = words.first, leadingFillers.contains(first) { words.removeFirst() }
        while let last = words.last, trailingFillers.contains(last) { words.removeLast() }
        return words.joined(separator: " ")
    }

    // "report.pdf" or "Vexi.app": a dot followed by a short extension.
    private static func looksLikeFileName(_ word: String) -> Bool {
        guard let dot = word.lastIndex(of: "."), dot != word.startIndex else { return false }
        let ext = word[word.index(after: dot)...]
        return (1...5).contains(ext.count) && ext.allSatisfy(\.isLetter)
    }
}

// Where Vexi looks, what it never shows, and how matches are ordered.
enum FileRules {
    static let maxResults = 10
    // Kept in the last list, for "show more" and "open 14".
    static let maxKept = 30
    static let defaultNoise = ["node_modules", ".git", "DerivedData", "Pods", ".build", "vendor"]
    // Folders that are really one file: nothing inside them is shown.
    static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "photoslibrary", "xcodeproj", "xcworkspace", "pages", "numbers",
        "key", "rtfd", "xcassets",
    ]
    static let kindExtensions: [FileQuery.KindWord: Set<String>] = [
        .pdf: ["pdf"], .photo: ["jpg", "jpeg", "png", "heic", "gif", "tif", "tiff", "webp", "dng"],
        .video: ["mov", "mp4", "m4v", "avi", "mkv"], .spreadsheet: ["xlsx", "xls", "numbers", "csv"],
        .document: ["doc", "docx", "pages", "rtf", "txt", "md", "pdf", "odt"],
    ]
    // Raw matches read before exclusion and ranking.
    static let scanLimit = 500
    // Searched even without Full Disk Access, so "open Safari" works.
    static let appFolders = ["/Applications", "/System/Applications"]

    // Relative to the home folder, matched with everything inside.
    static let excludedHomeFolders = [
        ".ssh", ".gnupg", ".aws", "Library/Keychains", "Library/Cookies", "Library/Mail", "Library/Messages",
        "Library/Safari", "Library/Containers/com.apple.mail", "Library/Containers/com.apple.Safari",
    ]
    // Keys and certificates, password-manager vaults and Time Machine backups.
    static let excludedExtensions: Set<String> = [
        "pem", "key", "p12", "kdbx", "kdb", "opvault", "agilekeychain", "1pux", "keychain", "keychain-db",
        "backup", "backupbundle", "sparsebundle",
    ]
    static let excludedComponents: Set<String> = [".env", "backups.backupdb", ".timemachine", ".mobilebackups"]
    // Any part of the path containing one of these: password-manager vault folders.
    static let excludedWords = ["1password", "agilebits", "bitwarden", "keepass", "lastpass", "dashlane", "enpass"]

    static func isExcluded(_ url: URL, home: URL) -> Bool {
        let path = url.standardizedFileURL.path.lowercased()
        let homePath = home.standardizedFileURL.path.lowercased()
        for folder in excludedHomeFolders {
            let root = homePath + "/" + folder.lowercased()
            if path == root || path.hasPrefix(root + "/") { return true }
        }
        let components = path.split(separator: "/").map(String.init)
        if components.count >= 2, components[0] == "volumes", components[1].hasPrefix("backups of ") { return true }
        return components.contains { part in
            if excludedComponents.contains(part) || part.hasPrefix(".env.") { return true }
            if excludedWords.contains(where: part.contains) { return true }
            guard let dot = part.lastIndex(of: "."), dot != part.startIndex else { return false }
            return excludedExtensions.contains(String(part[part.index(after: dot)...]))
        }
    }

    // The whole disk with Full Disk Access; otherwise home, the app folders and the user's folders.
    static func roots(fullDiskAccess: Bool, home: URL, extra: [String]) -> [URL] {
        if fullDiskAccess { return [URL(fileURLWithPath: "/", isDirectory: true)] }
        var seen = Set<String>()
        return ([home.standardizedFileURL.path] + appFolders + extra)
            .filter { seen.insert($0).inserted }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func isUnder(_ url: URL, roots: [URL]) -> Bool {
        let path = url.standardizedFileURL.path
        return roots.contains { root in
            let rootPath = root.standardizedFileURL.path
            return rootPath == "/" || path == rootPath || path.hasPrefix(rootPath + "/")
        }
    }

    // Lowercased words, without Spotlight's wildcards.
    static func words(_ query: String) -> [String] {
        query.lowercased().filter { !"*?\\\"".contains($0) }.split(separator: " ").map(String.init)
    }

    // Every word appears in the name, ignoring case and accents.
    static func matches(_ name: String, words: [String]) -> Bool {
        let folded = fold(name)
        return !words.isEmpty && words.allSatisfy { folded.contains(fold($0)) }
    }

    // shortcut: kind is matched by extension after Spotlight's 500-hit read, so a common name can crowd out the wanted kind; filter in the Spotlight predicate if that shows up.
    static func matchesKind(_ item: FoundItem, _ kind: FileQuery.KindWord) -> Bool {
        switch kind {
        case .folder: return item.kind == .folder
        case .app: return item.kind == .app
        default: return item.kind == .file && kindExtensions[kind]?.contains(item.url.pathExtension.lowercased()) == true
        }
    }

    // Weeks start on Monday.
    static func range(_ time: FileQuery.TimeWord, now: Date, calendar: Calendar) -> DateInterval {
        var calendar = calendar
        calendar.firstWeekday = 2
        let day = calendar.startOfDay(for: now)
        let fallback = DateInterval(start: day, duration: 86_400)
        let week = calendar.dateInterval(of: .weekOfYear, for: now) ?? fallback
        switch time {
        case .today: return calendar.dateInterval(of: .day, for: now) ?? fallback
        case .yesterday: return DateInterval(start: calendar.date(byAdding: .day, value: -1, to: day) ?? day, end: day)
        case .thisWeek: return week
        case .lastWeek: return DateInterval(start: calendar.date(byAdding: .weekOfYear, value: -1, to: week.start) ?? week.start, end: week.start)
        case .thisMonth: return calendar.dateInterval(of: .month, for: now) ?? fallback
        }
    }

    // An entry matches a whole path component, or `*.ext` a component's extension.
    static func isNoiseName(_ name: String, noise: [String]) -> Bool {
        let lower = name.lowercased()
        return noise.contains { entry in
            let entry = entry.trimmingCharacters(in: .whitespaces).lowercased()
            if entry.hasPrefix("*.") { return (lower as NSString).pathExtension == entry.dropFirst(2) }
            return !entry.isEmpty && lower == entry
        }
    }

    static func isNoise(_ url: URL, noise: [String]) -> Bool {
        !noise.isEmpty && url.standardizedFileURL.pathComponents.contains { isNoiseName($0, noise: noise) }
    }

    // Hidden items (below the search root), package contents, and ~/Library apart from cloud drives.
    static func isHiddenOrPackaged(_ url: URL, home: URL, roots: [URL]) -> Bool {
        let url = url.standardizedFileURL
        let components = url.pathComponents
        let rootCount = roots.filter { isUnder(url, roots: [$0]) }.map { $0.standardizedFileURL.pathComponents.count }.max() ?? 1
        if components.dropFirst(rootCount).contains(where: { $0.hasPrefix(".") }) { return true }
        if components.dropLast().contains(where: { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) { return true }
        let library = home.standardizedFileURL.path + "/Library"
        // iCloud Drive, and Google Drive, Dropbox and OneDrive (CloudStorage), are the user's files.
        let kept = ["Mobile Documents", "CloudStorage"].map { library + "/" + $0 }
        return url.path.hasPrefix(library + "/") && !kept.contains { url.path == $0 || url.path.hasPrefix($0 + "/") }
    }

    // Matching, not excluded, not secret-looking and under a root: exact names first, then
    // names starting with the query, then the rest, most recently used first, then shorter paths.
    static func select(_ items: [FoundItem], query: String, home: URL, roots: [URL],
                       filter: FileQuery.Filter = FileQuery.Filter(), noise: [String] = [],
                       now: Date = Date(), calendar: Calendar = .current) -> [FoundItem] {
        let words = words(query)
        let window = filter.time.map { range($0, now: now, calendar: calendar) }
        var seen = Set<String>()
        let kept = items.filter { item in
            guard matches(item.name, words: words), isUnder(item.url, roots: roots), !isExcluded(item.url, home: home),
                  !isHiddenOrPackaged(item.url, home: home, roots: roots), !isNoise(item.url, noise: noise),
                  !SecretFilter.containsSecret(item.url.path) else { return false }
            if let kind = filter.kind, !matchesKind(item, kind) { return false }
            if let window, !(item.modified.map { $0 >= window.start && $0 < window.end } ?? false) { return false }
            return seen.insert(item.url.standardizedFileURL.path).inserted
        }
        let wanted = fold(query)
        func score(_ item: FoundItem) -> Int {
            let name = fold(item.name)
            if name == wanted || fold(item.url.deletingPathExtension().lastPathComponent) == wanted { return 0 }
            return name.hasPrefix(wanted) ? 1 : 2
        }
        return kept.sorted { a, b in
            if score(a) != score(b) { return score(a) < score(b) }
            let (dateA, dateB) = (a.lastUsed ?? a.modified, b.lastUsed ?? b.modified)
            if dateA != dateB {
                guard let dateA else { return false }
                guard let dateB else { return true }
                return dateA > dateB
            }
            return (a.url.path.count, a.url.path) < (b.url.path.count, b.url.path)
        }
    }

    // Files only, newest last-used first, no repeats; file help's exclusions, noise and secret filter apply.
    static func openedFiles(_ items: [FoundItem], home: URL, roots: [URL], noise: [String]) -> [FoundItem] {
        var seen = Set<String>()
        let kept = items.filter { item in
            item.kind == .file && !isExcluded(item.url, home: home) && !isNoise(item.url, noise: noise)
                && !isHiddenOrPackaged(item.url, home: home, roots: roots) && !SecretFilter.containsSecret(item.url.path)
                && seen.insert(item.url.standardizedFileURL.path).inserted
        }
        return kept.sorted { a, b in
            guard let dateA = a.lastUsed else { return false }
            guard let dateB = b.lastUsed else { return true }
            return dateA > dateB
        }
    }

    // Files macOS runs (or that lead somewhere else) when opened.
    static let programExtensions: Set<String> = [
        "command", "terminal", "tool", "sh", "zsh", "bash", "py", "rb", "pl", "scpt", "scptd", "applescript", "jar",
        "pkg", "mpkg", "workflow", "action", "prefpane", "saver", "qlgenerator", "plugin", "fileloc", "inetloc",
        "mobileconfig",
    ]

    // "app", "program" or "link" for something chat and /search show in Finder rather than open;
    // nil for documents, folders and apps in the Applications folders.
    static func program(_ url: URL, home: URL) -> String? {
        let path = url.standardizedFileURL.path
        let type = url.pathExtension.lowercased()
        let appFolders = ["/Applications/", "/System/Applications/", "/System/Library/CoreServices/",
                          home.appending(path: "Applications").path + "/"]
        if type == "app", appFolders.contains(where: path.hasPrefix) { return nil }
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isRegularFileKey])
        if values?.isSymbolicLink == true || values?.isAliasFile == true { return "link" }
        if type == "app" { return "app" }
        if programExtensions.contains(type) { return "program" }
        // With no extension, macOS hands an executable to Terminal.
        if type.isEmpty, values?.isRegularFile == true, FileManager.default.isExecutableFile(atPath: path) { return "program" }
        return nil
    }

    // Spotlight's used days are midnights in UTC, so a local calendar day is matched by its
    // year, month and day, not by instant: from the UTC midnight of the first local day to the
    // UTC midnight after the last one (the interval's end is exclusive).
    // shortcut: assumes used days are stored at 00:00 UTC (seen in the spike, GMT only); check under BST.
    static func usedDayRange(for interval: DateInterval, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let first = usedDayStamp(for: interval.start, calendar: calendar)
        let lastLocal = max(interval.start, interval.end.addingTimeInterval(-1))
        let last = usedDayStamp(for: lastLocal, calendar: calendar)
        return (first, last.addingTimeInterval(86_400))
    }

    // The UTC midnight carrying the local date of `date`.
    static func usedDayStamp(for date: Date, calendar: Calendar = .current) -> Date {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return utc.date(from: parts) ?? date
    }

    // The one item "open <name>" means: an exact name, apps first, else the shortest path.
    // The user still sees it and says yes before anything opens.
    static func bestMatch(_ ranked: [FoundItem], name: String) -> FoundItem? {
        let wanted = fold(name)
        let exact = ranked.filter { fold($0.name) == wanted || fold($0.url.deletingPathExtension().lastPathComponent) == wanted }
        return exact.first { $0.kind == .app } ?? exact.first
    }

    // The screenshot folder follows macOS's own setting (`defaults read com.apple.screencapture location`).
    static func usualFolder(_ place: FileQuery.Place, home: URL, screenshotLocation: String?) -> URL {
        switch place {
        case .screenshots:
            guard let location = screenshotLocation?.trimmingCharacters(in: .whitespaces), !location.isEmpty else {
                return home.appending(path: "Desktop", directoryHint: .isDirectory)
            }
            let expanded = location.hasPrefix("~") ? home.path + location.dropFirst() : location
            return URL(fileURLWithPath: expanded, isDirectory: true)
        case .downloads: return home.appending(path: "Downloads", directoryHint: .isDirectory)
        case .documents: return home.appending(path: "Documents", directoryHint: .isDirectory)
        case .desktop: return home.appending(path: "Desktop", directoryHint: .isDirectory)
        case .pictures: return home.appending(path: "Pictures", directoryHint: .isDirectory)
        case .music: return home.appending(path: "Music", directoryHint: .isDirectory)
        case .movies: return home.appending(path: "Movies", directoryHint: .isDirectory)
        case .applications: return URL(fileURLWithPath: "/Applications", isDirectory: true)
        case .iCloud: return home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

// The fixed lines for file help: no model, so nothing is invented.
enum FileHelpLines {
    static let off = "File and app help is off. Turn it on in Settings → File and App Help, then ask again."
    static let cloudRefusal = "Your file names and folders never go to the cloud model, not even the question. Use Local Model in the menu to ask me that."
    static let droppedSwitchOff = "File and app help was switched off, so I didn't open anything."
    static let needName = "Give me part of the name too, for example \u{201C}find tax pdf\u{201D}."
    static let wholeList = "That was the whole list."
    static let leftIt = "Left it. Nothing was opened."
    static let notFullDisk = "(Without Full Disk Access I looked only in your home folder, the app folders and the folders added in Settings, and macOS keeps folders such as Mail, Messages and Safari data closed.)"

    static func found(_ items: [FoundItem], query: String, filter: FileQuery.Filter = FileQuery.Filter(), home: URL,
                      fullDiskAccess: Bool, personality: Bool) -> String {
        var text: String
        if items.isEmpty, !filter.isEmpty {
            // Say what was asked, so "no invoice PDFs last week" doesn't read as "no invoices at all".
            text = "I found no \(nothingWhat(filter)) matching \u{201C}\(query)\u{201D}\(nothingWhen(filter))."
            if personality { text += " Try without the filter before you blame me." }
        } else if items.isEmpty {
            text = personality ? "Nothing called \u{201C}\(query)\u{201D} anywhere I'm allowed to look. Are you sure it exists?"
                : "I found nothing called \u{201C}\(query)\u{201D}."
        } else {
            text = "Found \(items.count) matching \u{201C}\(query)\u{201D}:\n" + list(items, home: home)
            if items.count > FileRules.maxResults {
                text += "\n…and \(items.count - FileRules.maxResults) more. Say \u{201C}show more\u{201D} to see them."
            }
            text += "\nSay \u{201C}open 1\u{201D} to open the first."
        }
        return fullDiskAccess ? text : text + "\n" + notFullDisk
    }

    // "Files you opened on Tuesday 27/10/2026:", "today", or "between 19/10/2026 and 25/10/2026".
    static func opened(_ items: [FoundItem], interval: DateInterval, note: HistoryQuery.DateNote?, home: URL,
                       fullDiskAccess: Bool, personality: Bool, calendar: Calendar = .current, now: Date = Date()) -> String {
        let when = openedWhen(interval, note: note, calendar: calendar, now: now)
        var text: String
        if items.isEmpty {
            text = "I found no files you opened \(when)."
            if personality { text += " Either you did nothing, or Spotlight didn't notice. I only know what it logged." }
        } else {
            text = "Files you opened \(when):\n" + list(items, home: home) { item in
                guard let used = item.lastUsed, used >= interval.start, used < interval.end else { return "" }
                return ", " + timeText(used, calendar: calendar)
            }
            if items.count > FileRules.maxResults {
                text += "\n…and \(items.count - FileRules.maxResults) more. Say \u{201C}show more\u{201D} to see them."
            }
            text += "\nSay \u{201C}open 1\u{201D} to open the first."
        }
        return fullDiskAccess ? text : text + "\n" + notFullDisk
    }

    private static func openedWhen(_ interval: DateInterval, note: HistoryQuery.DateNote?, calendar: Calendar, now: Date) -> String {
        let first = interval.start
        let last = max(first, interval.end.addingTimeInterval(-1))
        func text(_ date: Date, _ format: String) -> String {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "en_GB")
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        guard calendar.isDate(first, inSameDayAs: last) else {
            return "between \(text(first, "dd/MM/yyyy")) and \(text(last, "dd/MM/yyyy"))"
        }
        if note == .today || calendar.isDate(first, inSameDayAs: now) { return "today" }
        return "on " + text(first, "EEEE dd/MM/yyyy")
    }

    private static func timeText(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func nothingWhat(_ filter: FileQuery.Filter) -> String {
        switch filter.kind {
        case .pdf: "PDFs"
        case .photo: "photos"
        case .video: "videos"
        case .spreadsheet: "spreadsheets"
        case .document: "documents"
        case .folder: "folders"
        case .app: "apps"
        case nil: "files"
        }
    }

    private static func nothingWhen(_ filter: FileQuery.Filter) -> String {
        switch filter.time {
        case .today: " changed today"
        case .yesterday: " changed yesterday"
        case .thisWeek: " changed this week"
        case .lastWeek: " changed last week"
        case .thisMonth: " changed this month"
        case nil: ""
        }
    }

    static func notExact(_ items: [FoundItem], query: String, home: URL) -> String {
        "Nothing is called exactly \u{201C}\(query)\u{201D}. Close ones:\n" + list(items, home: home)
            + "\nSay \u{201C}open 2\u{201D} to open the second, for example."
    }

    static func noNumber(_ number: Int) -> String {
        "There's no number \(number) in my last list. Ask me to find it first."
    }

    // Items 11 up to the kept limit, with their own numbers so "open 14" works.
    static func more(_ items: [FoundItem], total: Int, home: URL) -> String {
        var text = list(items, home: home, from: FileRules.maxResults)
        if total > FileRules.maxKept { text += "\n…and \(total - FileRules.maxKept) more. Add more of the name to narrow it down." }
        return text + "\nSay \u{201C}open 11\u{201D} to open the first of these, for example."
    }

    static func showed(_ item: FoundItem) -> String { "Showed \(item.displayName) in Finder." }
    static func copied(_ item: FoundItem) -> String { "Copied the path of \(item.displayName)." }

    // DD/MM/YYYY, always.
    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter.string(from: date)
    }

    static func confirm(_ item: FoundItem, home: URL) -> String {
        let what = "\(item.displayName) (\(label(item, home: home)), in \(folder(of: item, home: home))\(modifiedSuffix(item)))"
        return FileRules.program(item.url, home: home) == nil
            ? "Open \(what)? Say \u{201C}yes\u{201D} to open it, or anything else to leave it."
            : "I won't open \(what) from here. Say \u{201C}yes\u{201D} to show it in Finder, or anything else to leave it."
    }

    static func label(_ item: FoundItem, home: URL) -> String {
        FileRules.program(item.url, home: home) ?? item.kind.rawValue
    }

    static func shownInstead(_ item: FoundItem) -> String {
        "I don't open apps, programs or links from here, so I showed \(item.displayName) in Finder."
    }

    static func opened(_ item: FoundItem) -> String { "Opened \(item.displayName)." }

    static func openFailed(_ item: FoundItem) -> String {
        "macOS couldn't open \(item.displayName). Nothing else was done."
    }

    static func suggestion(_ place: FileQuery.Place, folder: URL?, home: URL) -> String {
        let what = switch place {
        case .screenshots: "Your screenshots go to"
        case .applications: "Apps live in"
        case .iCloud: "iCloud Drive is"
        default: "Your \(place.rawValue) are usually in"
        }
        guard let folder else { return "The usual folder for your \(place.rawValue) isn't there, so I don't know." }
        return "\(what) \(tilde(folder.path, home: home))."
    }

    // Up to ten lines, numbered from `from + 1`.
    private static func list(_ items: [FoundItem], home: URL, from: Int = 0, suffix: (FoundItem) -> String = modifiedSuffix) -> String {
        items.dropFirst(from).prefix(from == 0 ? FileRules.maxResults : FileRules.maxKept - from).enumerated()
            .map { "\($0.offset + from + 1). \($0.element.displayName) (\(label($0.element, home: home))) in \(folder(of: $0.element, home: home))\(suffix($0.element))" }
            .joined(separator: "\n")
    }

    private static func modifiedSuffix(_ item: FoundItem) -> String {
        item.modified.map { ", \(dateText($0))" } ?? ""
    }

    private static func folder(of item: FoundItem, home: URL) -> String {
        tilde(item.url.deletingLastPathComponent().standardizedFileURL.path, home: home)
    }

    // "~/Documents" rather than "/Users/name/Documents".
    static func tilde(_ path: String, home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        return path.hasPrefix(homePath + "/") ? "~" + path.dropFirst(homePath.count) : path
    }
}
