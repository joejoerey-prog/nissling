import Foundation

// Answers file requests in chat and keeps the one item waiting for a "yes" before it opens.
// Every line is fixed text, and the chat keeps those lines (and the question) out of cloud
// context and memory, as it does for calendar and mail.
@MainActor
final class FileHelpAssistant {
    typealias Outcome = CalendarMailAssistant.Outcome

    private(set) var pendingOpen: FoundItem?
    var onDiagnostic: ((String) -> Void)?

    private let preferences: VexiPreferences
    private let source: any FileSource
    // The last list shown, for "open 2". Only in memory, cleared with the chat.
    private var lastResults: [FoundItem] = []
    private var lastTotal = 0

    init(preferences: VexiPreferences, source: any FileSource) {
        self.preferences = preferences
        self.source = source
    }

    var hasFullDiskAccess: Bool { source.hasFullDiskAccess }
    var home: URL { source.home }

    func clear() {
        pendingOpen = nil
        lastResults = []
        lastTotal = 0
    }

    // A reply to a waiting open: "yes" opens it, once; "no" leaves it; anything else drops
    // it and the chat carries on with the message. Runs before every other check.
    func handleOpenReply(_ message: String) async -> Outcome {
        guard let item = pendingOpen else { return .notMine }
        pendingOpen = nil
        guard preferences.isFileHelpEnabled else { return Outcome(lines: [FileHelpLines.droppedSwitchOff]) }
        switch FileQuery.reply(message) {
        case .yes:
            if FileRules.program(item.url, home: home) != nil {
                await source.reveal(item.url)
                return reply(FileHelpLines.shownInstead(item))
            }
            let opened = await source.open(item.url)
            onDiagnostic?(opened ? "File help: 1 item opened after a yes." : "File help: opening failed.")
            return reply(opened ? FileHelpLines.opened(item) : FileHelpLines.openFailed(item))
        case .no:
            onDiagnostic?("File help: open dropped.")
            return reply(FileHelpLines.leftIt)
        case .other:
            onDiagnostic?("File help: open dropped.")
            return Outcome(lines: [FileHelpLines.leftIt])
        }
    }

    // A find, suggest or open request. With cloud chat on, Vexi refuses: no name, path or
    // question goes to the cloud model.
    func handle(_ message: String, cloudInUse: Bool) async -> Outcome {
        guard let request = FileQuery.parse(message) else { return .notMine }
        // "show more", "show 2" and "copy 2" are only file requests after a list; otherwise
        // they're ordinary chat for the model.
        switch request {
        case .show, .copy, .showMore: if lastResults.isEmpty { return .notMine }
        default: break
        }
        guard preferences.isFileHelpEnabled else { return reply(FileHelpLines.off) }
        if cloudInUse {
            onDiagnostic?("File help: refused, cloud chat is on.")
            return reply(FileHelpLines.cloudRefusal)
        }
        let home = source.home
        switch request {
        case .suggest(let place):
            onDiagnostic?("File help: suggested a usual folder.")
            return reply(FileHelpLines.suggestion(place, folder: source.usualFolder(place), home: home))
        case .needName:
            return reply(FileHelpLines.needName)
        case .find(let name, let filter):
            let items = await find(name, filter)
            remember(items)
            // Counts only, never names or paths.
            onDiagnostic?("File help: \(min(items.count, FileRules.maxResults)) of \(items.count) found shown.")
            return reply(FileHelpLines.found(items, query: name, filter: filter, home: home,
                                             fullDiskAccess: source.hasFullDiskAccess,
                                             personality: preferences.isPersonalityEnabled))
        case .openNumber(let number):
            guard lastResults.indices.contains(number - 1) else { return reply(FileHelpLines.noNumber(number)) }
            return ask(lastResults[number - 1])
        case .show(let number):
            guard lastResults.indices.contains(number - 1) else { return reply(FileHelpLines.noNumber(number)) }
            await source.reveal(lastResults[number - 1].url)
            onDiagnostic?("File help: 1 item shown in Finder.")
            return reply(FileHelpLines.showed(lastResults[number - 1]))
        case .copy(let number):
            guard lastResults.indices.contains(number - 1) else { return reply(FileHelpLines.noNumber(number)) }
            await source.copyPath(lastResults[number - 1].url)
            onDiagnostic?("File help: 1 path copied.")
            return reply(FileHelpLines.copied(lastResults[number - 1]))
        case .showMore:
            guard lastResults.count > FileRules.maxResults else { return reply(FileHelpLines.wholeList) }
            onDiagnostic?("File help: more of the list shown.")
            return reply(FileHelpLines.more(lastResults, total: lastTotal, home: home))
        case .open(let name, let filter):
            let items = await find(name, filter)
            if let best = FileRules.bestMatch(items, name: name) { return ask(best) }
            remember(items)
            onDiagnostic?("File help: no exact match, \(min(items.count, FileRules.maxResults)) shown.")
            return reply(items.isEmpty
                ? FileHelpLines.found([], query: name, filter: filter, home: home, fullDiskAccess: source.hasFullDiskAccess,
                                      personality: preferences.isPersonalityEnabled)
                : FileHelpLines.notExact(items, query: name, home: home))
        }
    }

    // "What files did I open on Monday?": Spotlight's used days for the day asked, then file help's
    // list rules, so "open 2", "show 2", "copy 2" and "show more" work. Fixed lines, local, and
    // fine with cloud chat on (nothing leaves the Mac), so `cloudInUse` changes nothing.
    func handleOpened(_ message: String, cloudInUse: Bool, now: Date = Date()) async -> Outcome {
        guard preferences.isFileHelpEnabled, FileQuery.isOpenedQuestion(message) else { return .notMine }
        let resolved: HistoryQuery.Resolved
        switch HistoryQuery.resolve(message, now: now) {
        case .unclear(let question): return reply(question)
        case .ready(let value): resolved = value
        }
        let roots = FileRules.roots(fullDiskAccess: source.hasFullDiskAccess, home: source.home,
                                    extra: preferences.fileHelpFolders)
        let raw = await source.used(in: resolved.interval, roots: roots)
        let items = FileRules.openedFiles(raw, home: source.home, roots: roots, noise: preferences.fileHelpNoise)
        remember(items)
        onDiagnostic?("File help: \(min(items.count, FileRules.maxResults)) of \(items.count) opened files shown.")
        var outcome = reply(FileHelpLines.opened(items, interval: resolved.interval, note: resolved.dateNote, home: source.home,
                                                 fullDiskAccess: source.hasFullDiskAccess,
                                                 personality: preferences.isPersonalityEnabled, now: now))
        if let note = resolved.dateNote { outcome.lines.append(HistoryQuery.followUpLine(note)) }
        return outcome
    }

    // The "/search" list: the same search as "find", with no kind or time words, apps first and
    // then the rest in the usual order, up to 8. Nothing is remembered or said in the chat.
    func liveSearch(_ query: String) async -> [FoundItem] {
        guard preferences.isFileHelpEnabled else { return [] }
        let items = await find(query, FileQuery.Filter())
        guard !Task.isCancelled else { return [] }
        let ordered = items.filter { $0.kind == .app } + items.filter { $0.kind != .app }
        let shown = Array(ordered.prefix(8))
        onDiagnostic?("File help: /search showed \(shown.count).")
        return shown
    }

    // From the "/search" list the key press or click is the choice, so these need no "yes".
    // Each returns the status line.
    func openNow(_ item: FoundItem) async -> String {
        guard preferences.isFileHelpEnabled else { return FileHelpLines.off }
        if FileRules.program(item.url, home: home) != nil {
            await source.reveal(item.url)
            return FileHelpLines.shownInstead(item)
        }
        let opened = await source.open(item.url)
        onDiagnostic?(opened ? "File help: 1 item opened from /search." : "File help: opening failed.")
        return opened ? FileHelpLines.opened(item) : FileHelpLines.openFailed(item)
    }

    func revealNow(_ item: FoundItem) async -> String {
        guard preferences.isFileHelpEnabled else { return FileHelpLines.off }
        await source.reveal(item.url)
        onDiagnostic?("File help: 1 item shown in Finder from /search.")
        return FileHelpLines.showed(item)
    }

    func copyNow(_ item: FoundItem) async -> String {
        guard preferences.isFileHelpEnabled else { return FileHelpLines.off }
        await source.copyPath(item.url)
        onDiagnostic?("File help: 1 path copied from /search.")
        return FileHelpLines.copied(item)
    }

    // Up to 30 kept for "open N", "show N", "copy N" and "show more"; the first list shows 10.
    private func remember(_ items: [FoundItem]) {
        lastResults = Array(items.prefix(FileRules.maxKept))
        lastTotal = items.count
    }

    private func find(_ name: String, _ filter: FileQuery.Filter) async -> [FoundItem] {
        let roots = FileRules.roots(fullDiskAccess: source.hasFullDiskAccess, home: source.home,
                                    extra: preferences.fileHelpFolders)
        let noise = preferences.fileHelpNoise
        let raw = await source.search(words: FileRules.words(name), in: roots, noise: noise)
        return FileRules.select(raw, query: name, home: source.home, roots: roots, filter: filter, noise: noise)
    }

    private func ask(_ item: FoundItem) -> Outcome {
        pendingOpen = item
        onDiagnostic?("File help: open shown, waiting for a yes.")
        return reply(FileHelpLines.confirm(item, home: source.home))
    }

    private func reply(_ line: String) -> Outcome {
        Outcome(lines: [line], handled: true, privateMessage: true)
    }
}
