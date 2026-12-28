import Foundation

// Milestone 20d: answers questions about Apple Notes from the local index, on demand. A question
// refreshes the index off the main thread, searches it, and has the local model answer from the
// matching excerpts as fenced data. Note text never goes to the cloud, never to a log and is
// never learnt: the chat keeps these lines out of cloud context and memory (privateMessage).
// Diagnostics hold counts only.
@MainActor
final class NotesAssistant {
    typealias Outcome = CalendarMailAssistant.Outcome

    var onDiagnostic: ((String) -> Void)?

    private let preferences: VexiPreferences
    private let source: any AppleNotesSource
    private let holder: IndexHolder
    // Sends the messages to the local model and returns its text, or nil on failure.
    private let answer: ([ChatMessage]) async -> String?
    // Asks the local model for related search words (JSON), or nil on failure. Never the cloud.
    private let relatedWords: ([ChatMessage]) async -> String?
    private let relatedTimeout: Double
    private let answerTimeout: Double

    init(preferences: VexiPreferences, source: any AppleNotesSource, indexFile: URL,
         answer: @escaping ([ChatMessage]) async -> String?,
         relatedWords: @escaping ([ChatMessage]) async -> String? = { _ in nil },
         relatedTimeout: Double = 6, answerTimeout: Double = 30) {
        self.preferences = preferences
        self.source = source
        self.holder = IndexHolder(url: indexFile)
        self.answer = answer
        self.relatedWords = relatedWords
        self.relatedTimeout = relatedTimeout
        self.answerTimeout = answerTimeout
    }

    // The index is built on the first question, never while the switch is off. The chat and
    // Settings both use it, so each whole read, refresh or delete takes the lock.
    private final class IndexHolder: @unchecked Sendable {
        private let url: URL
        private let lock = NSLock()
        private var index: AppleNotesIndex?

        // Versions up to 0.9.0 build 9 left a plain copy of the notes at `url`: remove it.
        init(url: URL) {
            self.url = url
            removeOldFile()
        }

        private func removeOldFile() {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }

        // Removes the index, opened or not, without opening it.
        func delete() {
            lock.withLock {
                index?.deleteAll()
                removeOldFile()
            }
        }

        func use<T>(_ body: (AppleNotesIndex) throws -> T) throws -> T {
            try lock.withLock {
                if let index { return try body(index) }
                let made = try AppleNotesIndex(fileURL: AppleNotesIndex.inMemory)
                index = made
                return try body(made)
            }
        }
    }

    private struct Work: Sendable {
        var failure: NotesLines.Failure?
        var indexed = 0
    }

    // MARK: Settings

    struct IndexState: Sendable {
        var counts = AppleNotesIndex.Counts()
        var failure: NotesLines.Failure?
    }

    // The counts for Settings. Nothing is opened while the switch is off.
    func indexState() async -> IndexState {
        guard preferences.isAppleNotesEnabled else { return IndexState() }
        let holder = self.holder
        return await Task.detached { () -> IndexState in
            var state = IndexState()
            if let counts = try? holder.use({ $0.counts }) { state.counts = counts } else { state.failure = .unreadable }
            return state
        }.value
    }

    // The same read as a chat question, off the main thread. Never starts the Notes app.
    func refreshIndex() async -> IndexState {
        guard preferences.isAppleNotesEnabled else { return IndexState() }
        let source = self.source
        let holder = self.holder
        let state = await Task.detached { () -> IndexState in
            var state = IndexState()
            do {
                try holder.use { index in
                    do { try index.refresh(from: try source.readNotes()) } catch { state.failure = Self.failure(of: error) }
                    state.counts = index.counts
                }
            } catch {
                state.failure = .unreadable
            }
            return state
        }.value
        // Switched off while reading: the index must not come back.
        if !preferences.isAppleNotesEnabled {
            holder.delete()
            return IndexState()
        }
        if state.failure != nil { onDiagnostic?("Apple Notes: could not refresh.") }
        return state
    }

    func deleteIndex() { holder.delete() }

    // Runs `body` on the index through the same lock as a question, off the main thread (20d
    // stage 2 background rounds). Nil while the switch is off or if the index can't be opened.
    func readIndex<T: Sendable>(_ body: @escaping @Sendable (AppleNotesIndex) -> T) async -> T? {
        guard preferences.isAppleNotesEnabled else { return nil }
        let holder = self.holder
        return await Task.detached { try? holder.use(body) }.value
    }

    // "178 notes read · 30 with secret lines removed · 2 left out for secrets · 9 locked skipped · 17 deleted skipped · last read 01/11/2026 14:30"
    static func statusLine(_ counts: AppleNotesIndex.Counts, timeZone: TimeZone = .current) -> String {
        guard counts.indexed > 0 || counts.lastRefresh != nil else { return "Nothing indexed." }
        var parts = ["\(counts.indexed) \(counts.indexed == 1 ? "note" : "notes") read"]
        if counts.secretLinesRemoved > 0 { parts.append("\(counts.secretLinesRemoved) with secret lines removed") }
        if counts.secretSkipped > 0 { parts.append("\(counts.secretSkipped) left out for secrets") }
        parts += ["\(counts.lockedSkipped) locked skipped", "\(counts.deletedSkipped) deleted skipped"]
        if counts.unreadableSkipped > 0 { parts.append("\(counts.unreadableSkipped) unreadable skipped") }
        if let last = counts.lastRefresh {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.timeZone = timeZone
            formatter.dateFormat = "dd/MM/yyyy HH:mm"
            parts.append("last read \(formatter.string(from: last))")
        }
        return parts.joined(separator: " · ")
    }

    func handle(_ message: String, cloudInUse: Bool) async -> Outcome {
        guard let request = NotesQuery.parse(message) else { return .notMine }
        // Off: "/notes" says where the switch is; a natural question passes on to other handling.
        guard preferences.isAppleNotesEnabled else {
            return NotesQuery.isSlash(message) ? reply(NotesLines.off) : .notMine
        }
        // Before any read or search: note text must not be anywhere near a cloud chat.
        if cloudInUse {
            onDiagnostic?("Apple Notes: refused, cloud chat is on.")
            return reply(NotesLines.cloud)
        }
        switch request {
        case .unclear: return reply(NotesLines.ask)
        case .search(let words): return await search(message, words: words)
        }
    }

    private func search(_ message: String, words: [String]) async -> Outcome {
        let source = self.source
        let holder = self.holder
        let work = await Task.detached { () -> Work in
            var work = Work()
            do {
                try holder.use { index in
                    do { try index.refresh(from: try source.readNotes()) } catch { work.failure = Self.failure(of: error) }
                    work.indexed = index.counts.indexed
                }
            } catch {
                work.failure = .unreadable
            }
            return work
        }.value

        // Switched off while reading: the index must not come back, and nothing goes to the model.
        if !preferences.isAppleNotesEnabled {
            holder.delete()
            return reply(NotesLines.off)
        }
        if work.failure != nil { onDiagnostic?("Apple Notes: could not refresh.") }
        guard work.indexed > 0 else {
            return reply(work.failure.map { NotesLines.refreshFailed($0, usingOld: false) } ?? NotesLines.empty)
        }
        // Only the search words go to the related-words model; any failure or delay means the user's words alone.
        let relatedMessages = NotesQuery.relatedPrompt(words: words)
        let relatedJSON = await withTimeout(relatedTimeout) { [self] in await relatedWords(relatedMessages) }
        let related = relatedJSON.map { NotesQuery.parseRelated($0, words: words) } ?? []
        let hits = await Task.detached { () -> [AppleNotesIndex.Hit] in
            (try? holder.use { index in
                let own = index.search(words: words, limit: NotesQuery.maxHits)
                return related.isEmpty ? own : NotesQuery.merge(own, index.search(words: related, limit: NotesQuery.maxHits))
            }) ?? []
        }.value
        if !preferences.isAppleNotesEnabled {
            holder.delete()
            return reply(NotesLines.off)
        }

        var lines = work.failure.map { [NotesLines.refreshFailed($0, usingOld: true)] } ?? []
        guard !hits.isEmpty else {
            onDiagnostic?("Apple Notes: 0 found.")
            return reply(lines + [NotesLines.nothing(words: words)])
        }
        let messages = NotesQuery.prompt(question: message, hits: hits, personalityEnabled: preferences.isPersonalityEnabled,
                                          companionName: preferences.companionName, look: preferences.characterLook,
                                          clean: preferences.isCleanLanguage)
        let text = await withTimeout(answerTimeout) { [self] in await answer(messages) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        onDiagnostic?("Apple Notes: \(hits.count) found, \(related.count) related words, \(text.isEmpty ? "no answer" : "answered").")
        let list = NotesLines.sources(hits, words: words + related)
        lines.append((text.isEmpty ? NotesLines.listHeading : text) + "\n\n" + list)
        return reply(lines, links: NotesLines.links(hits))
    }

    // The result of `body`, or nil if it fails to answer in time. Waits for `body` to honour
    // cancellation, so the model calls must be cancellable (URLSession is).
    private func withTimeout(_ seconds: Double, _ body: @escaping @MainActor @Sendable () async -> String?) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await body() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    nonisolated private static func failure(of error: Error) -> NotesLines.Failure {
        switch error {
        case AppleNotesError.noAccess: return .noAccess
        case AppleNotesError.formatChanged: return .formatChanged
        case AppleNotesError.missing: return .missing
        case AppleNotesIndex.IndexError.wouldEmptyIndex: return .empty
        default: return .unreadable
        }
    }

    private func reply(_ line: String) -> Outcome { reply([line]) }

    private func reply(_ lines: [String], links: [ChatLink] = []) -> Outcome {
        Outcome(lines: lines, handled: true, privateMessage: true, links: links)
    }
}
