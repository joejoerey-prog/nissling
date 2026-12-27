import AppKit
import Foundation

// Milestone 12a: answers "what was that video I watched" from Safari's history, on demand.
// Every line is fixed text and the chat keeps the question and the lines out of cloud context
// and memory. Diagnostics hold counts only, never titles, sites or addresses.
@MainActor
final class SafariHistoryAssistant {
    typealias Outcome = CalendarMailAssistant.Outcome

    private(set) var pendingOpen: SafariVisit?
    var onDiagnostic: ((String) -> Void)?

    private let preferences: VexiPreferences
    private let source: any SafariHistorySource
    // Sends a prompt to the local model and returns its text, or nil on failure.
    private let rerank: ((String) async -> String?)?
    // The last list, for "open 2" and "show more". Only in memory, cleared with the chat.
    private var lastResults: [SafariVisit] = []
    private var shownCount = 0

    init(preferences: VexiPreferences, source: any SafariHistorySource, rerank: ((String) async -> String?)?) {
        self.preferences = preferences
        self.source = source
        self.rerank = rerank
    }

    func clear() {
        pendingOpen = nil
        lastResults = []
        shownCount = 0
    }

    // A reply to a waiting open: "yes" opens it, once; "no" leaves it; anything else drops it
    // and the chat carries on with the message.
    func handleOpenReply(_ message: String) async -> Outcome {
        guard let visit = pendingOpen else { return .notMine }
        pendingOpen = nil
        guard preferences.isSafariHistoryEnabled else { return Outcome(lines: [SafariHistoryLines.off]) }
        switch FileQuery.reply(message) {
        case .yes:
            let opened = URL(string: visit.url).map { NSWorkspace.shared.open($0) } ?? false
            onDiagnostic?(opened ? "Safari history: 1 address opened after a yes." : "Safari history: opening failed.")
            return reply(opened ? SafariHistoryLines.opened : SafariHistoryLines.openFailed)
        case .no:
            onDiagnostic?("Safari history: open dropped.")
            return reply(SafariHistoryLines.leftIt)
        case .other:
            onDiagnostic?("Safari history: open dropped.")
            return Outcome(lines: [SafariHistoryLines.leftIt])
        }
    }

    func handle(_ message: String, cloudInUse: Bool) async -> Outcome {
        let now = Date()
        guard let request = SafariHistoryQuery.parse(message, now: now) else {
            clear()
            return .notMine
        }
        // Off: the diary answers questions as before, and an old list can't be used.
        guard preferences.isSafariHistoryEnabled else {
            clear()
            return .notMine
        }
        switch request {
        case .open, .copy, .showMore: if lastResults.isEmpty { return .notMine }
        case .search, .unclear: break
        }
        switch request {
        case .unclear(let question):
            return reply(question)
        case .search(let interval, let words):
            return await search(interval: interval, words: words, cloudInUse: cloudInUse,
                                note: SafariHistoryQuery.dateNote(message, now: now))
        case .open(let number):
            guard lastResults.indices.contains(number - 1) else {
                return reply(SafariHistoryLines.noNumber(number, of: lastResults.count))
            }
            pendingOpen = lastResults[number - 1]
            return reply(SafariHistoryLines.confirmOpen(lastResults[number - 1]))
        case .copy(let number):
            guard lastResults.indices.contains(number - 1) else {
                return reply(SafariHistoryLines.noNumber(number, of: lastResults.count))
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lastResults[number - 1].url, forType: .string)
            onDiagnostic?("Safari history: 1 address copied.")
            return reply(SafariHistoryLines.copied(lastResults[number - 1]))
        case .showMore:
            guard shownCount < lastResults.count else { return reply(SafariHistoryLines.noMore) }
            let start = shownCount
            shownCount = min(lastResults.count, start + 10)
            onDiagnostic?("Safari history: \(shownCount - start) more shown.")
            return reply(SafariHistoryLines.list(lastResults, from: start),
                         links: SafariHistoryLines.links(lastResults, from: start))
        }
    }

    private func search(interval: DateInterval, words: [String], cloudInUse: Bool,
                        note: HistoryQuery.DateNote?) async -> Outcome {
        pendingOpen = nil
        let source = self.source
        let read = await Task.detached { Result { try source.visits(in: interval) } }.value
        let visits: [SafariVisit]
        switch read {
        case .success(let found): visits = found
        case .failure(let error):
            lastResults = []
            shownCount = 0
            onDiagnostic?("Safari history: could not read.")
            switch error as? SafariHistoryError {
            case .noAccess?: return reply(SafariHistoryLines.noAccess)
            case .missing?: return reply(SafariHistoryLines.missing)
            default: return reply(SafariHistoryLines.unreadable)
            }
        }
        var found = SafariHistoryQuery.matches(visits, words: words, excludedDomains: preferences.exclusions.domains)
        guard !found.isEmpty else {
            lastResults = []
            shownCount = 0
            onDiagnostic?("Safari history: 0 found.")
            return reply(SafariHistoryLines.nothing(words: words, interval: interval))
        }
        // Never with cloud chat on: the local model re-ranks, and only then (D8).
        if found.count > 10, !cloudInUse, let rerank {
            let head = Array(found.prefix(SafariHistoryQuery.rerankLimit))
            let prompt = SafariHistoryQuery.rerankPrompt(words: words, candidates: head)
            if let text = await rerank(prompt), let order = SafariHistoryQuery.parseRerank(text, count: head.count) {
                found = order.map { head[$0] } + found.dropFirst(head.count)
            }
        }
        lastResults = Array(found.prefix(SafariHistoryQuery.maxKept))
        shownCount = min(10, lastResults.count)
        onDiagnostic?("Safari history: \(found.count) found, \(shownCount) shown.")
        var outcome = reply(SafariHistoryLines.list(lastResults), links: SafariHistoryLines.links(lastResults))
        if let note { outcome.lines.append(HistoryQuery.followUpLine(note)) }
        return outcome
    }

    private func reply(_ line: String, links: [ChatLink] = []) -> Outcome {
        Outcome(lines: [line], handled: true, privateMessage: true, links: links)
    }
}
