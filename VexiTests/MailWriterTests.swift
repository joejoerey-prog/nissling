import Foundation
import Testing

// Milestone 14c: the Mail writer's script is fixed text with no way to send, delete or move,
// and nothing runs while Mail is closed. No test here talks to Mail.
struct MailWriterTests {
    private let source = MailAppWriter.scriptSource

    private func hasWord(_ word: String) -> Bool {
        source.range(of: "\\b\(word)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    @Test(arguments: ["send", "delete", "move", "forward", "redirect", "bounce"])
    func testScriptCannotUseWord(word: String) {
        #expect(!hasWord(word), "The script must not use '\(word)'")
    }

    @Test func testScriptCannotReplyToAllOrOpenWindow() {
        #expect(!source.lowercased().contains("reply to all"))
        #expect(!source.lowercased().contains("with reply to all"))
        #expect(source.contains("opening window false"), "The reply is never opened on screen")
    }

    @Test func testScriptHoldsNoInterpolationOfInputs() {
        #expect(!source.contains("\\("))
        // The ID and the body are only ever handler parameters.
        #expect(source.contains("on saveReplyDraft(theID, theBody)"))
        #expect(source.contains("on flagMessage(theID)"))
        #expect(!source.contains("hunter2"))
    }

    @Test func testEveryMailCallHasATimeout() {
        let tells = source.components(separatedBy: "tell application id").count - 1
        let timeouts = source.components(separatedBy: "with timeout of").count - 1
        #expect(tells > 0)
        #expect(tells == timeouts)
    }

    @Test func testScriptCompiles() {
        var error: NSDictionary?
        #expect(NSAppleScript(source: source) != nil)
        let compiled = NSAppleScript(source: source)!.compileAndReturnError(&error)
        #expect(compiled, "\(String(describing: error))")
    }

    // MARK: the fetcher (/sync)

    @Test(arguments: ["send", "delete", "move", "reply"])
    func testFetchScriptCannotUseWord(word: String) {
        let fetch = MailFetcher.scriptSource
        #expect(fetch.range(of: "\\b\(word)\\b", options: [.regularExpression, .caseInsensitive]) == nil, Comment(rawValue: word))
    }

    @Test func testFetchScriptCompilesAndIsFixedText() {
        let fetch = MailFetcher.scriptSource
        var error: NSDictionary?
        let compiled = NSAppleScript(source: fetch)!.compileAndReturnError(&error)
        #expect(compiled, "\(String(describing: error))")
        #expect(fetch.contains("check for new mail"))
        #expect(fetch.contains("with timeout of 15 seconds"))
        #expect(!fetch.contains("\\("))
    }

    // A fetcher with every side effect recorded; `running` is what the fake Mail reports.
    private func fetcher(_ calls: Calls, running: @escaping @Sendable () -> Bool,
                         performFails: Int = 0, leaveOpen: @escaping @Sendable () -> Bool = { false }) -> MailFetcher {
        let fails = Counter(performFails)
        return MailFetcher(isMailRunning: { running() },
                           perform: { if fails.next() { throw CalendarMailError.mailFailed(1) }; calls.add("ran") },
                           startHidden: { calls.add("start") },
                           leaveOpen: { leaveOpen() },
                           quit: { calls.add("quit") },
                           wait: { calls.add("wait \(Int($0))") })
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(_ left: Int) { self.left = left }
        // True while failures remain.
        func next() -> Bool { lock.lock(); defer { lock.unlock() }; if left > 0 { left -= 1; return true }; return false }
    }

    @Test func testClosedMailIsStartedFetchedWaitedAndQuitOnce() async throws {
        let calls = Calls()
        let started = Calls()
        let outcome = try await fetcher(calls, running: { calls.all.contains("start") })
            .fetch(onStart: { started.add("s") })
        #expect(outcome == .startedAndQuit)
        #expect(calls.all == ["start", "ran", "wait 30", "quit"])
        #expect(started.all == ["s"])
    }

    @Test func testOpenMailIsNeverStartedOrQuit() async throws {
        let calls = Calls()
        let started = Calls()
        let outcome = try await fetcher(calls, running: { true }).fetch(onStart: { started.add("s") })
        #expect(outcome == .alreadyOpen)
        #expect(calls.all == ["ran"])
        #expect(started.all.isEmpty)
    }

    @Test func testMailTheUserShowedDuringTheWaitIsLeftOpen() async throws {
        let calls = Calls()
        let outcome = try await fetcher(calls, running: { calls.all.contains("start") }, leaveOpen: { true }).fetch()
        #expect(outcome == .startedLeftOpen)
        #expect(calls.all == ["start", "ran", "wait 30"])
    }

    @Test func testMailThatNeverAnswersThrowsAndIsQuit() async {
        let calls = Calls()
        do {
            _ = try await fetcher(calls, running: { calls.all.contains("start") }, performFails: 1000).fetch()
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailFailed(1)) }
        #expect(calls.all.first == "start")
        #expect(calls.all.last == "quit")
        #expect(!calls.all.contains("ran"))
        #expect(!calls.all.contains("wait 30"))
    }

    @Test func testMailThatNeverStartsThrowsMailNotRunning() async {
        let calls = Calls()
        do {
            _ = try await fetcher(calls, running: { false }).fetch()
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailNotRunning) }
        #expect(!calls.all.contains("ran"))
    }

    @Test func testFetchRetriesWhenTheFirstAttemptFails() async throws {
        let calls = Calls()
        let outcome = try await fetcher(calls, running: { calls.all.contains("start") }, performFails: 2).fetch()
        #expect(outcome == .startedAndQuit)
        #expect(calls.all == ["start", "wait 1", "wait 1", "ran", "wait 30", "quit"])
    }

    @Test func testSyncLinesAreFixed() {
        #expect(MailTriage.syncOffLine == "Turn on Mail in Settings first.")
        #expect(MailTriage.syncDoneLine == "Asked Mail to fetch new mail.")
        #expect(MailTriage.syncStartingLine == "Starting Mail to fetch. About a minute.")
        #expect(MailTriage.syncClosedAgainLine == "Mail fetched and closed again. Try /mail.")
        #expect(MailTriage.syncKeptOpenLine == "Asked Mail to fetch. You've got it open, so I left it.")
        #expect(MailTriage.syncStartFailedLine == "Couldn't start Mail, so nothing synced.")
        #expect(MailTriage.syncBusyLine == "Still syncing. Wait a moment.")
    }

    // MARK: the guard

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    @Test func testMailClosedThrowsWithoutRunningAScript() async {
        let calls = Calls()
        let writer = MailAppWriter(isMailRunning: { false }, perform: { handler, _ in calls.add(handler) })
        do {
            try await writer.saveReplyDraft(messageID: "a@b.c", body: "Hi")
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailNotRunning) }
        do {
            try await writer.flag(messageID: "a@b.c")
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailNotRunning) }
        #expect(calls.all.isEmpty)
    }

    @Test func testEmptyIDRunsNothing() async {
        let calls = Calls()
        let writer = MailAppWriter(isMailRunning: { true }, perform: { handler, _ in calls.add(handler) })
        do {
            try await writer.flag(messageID: "")
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailMessageNotFound) }
        #expect(calls.all.isEmpty)
    }

    @Test func testOpenMailCallsTheRightHandlerWithTheInputsAsParameters() async throws {
        let seen = Calls()
        let writer = MailAppWriter(isMailRunning: { true }, perform: { handler, arguments in
            seen.add(handler + "|" + arguments.joined(separator: "|"))
        })
        try await writer.saveReplyDraft(messageID: "a@b.c", body: "Line one\nLine two")
        try await writer.flag(messageID: "a@b.c")
        #expect(seen.all == ["savereplydraft|a@b.c|Line one\rLine two", "flagmessage|a@b.c"])
    }

    // MARK: the shared script queue

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private(set) var maxRunning = 0
        private(set) var onMain = false
        func enter() {
            lock.lock(); defer { lock.unlock() }
            running += 1; maxRunning = max(maxRunning, running)
            if Thread.isMainThread { onMain = true }
        }
        func leave() { lock.lock(); running -= 1; lock.unlock() }
    }

    @Test func testMailScriptsRunOneAtATimeOffTheMainThread() async throws {
        let gate = Gate()
        let work: @Sendable () throws -> Int = { gate.enter(); Thread.sleep(forTimeInterval: 0.1); gate.leave(); return 1 }
        async let a = MailScriptQueue.run(work)
        async let b = MailScriptQueue.run(work)
        let total = try await a + b
        #expect(total == 2)
        #expect(gate.maxRunning == 1)
        #expect(!gate.onMain)
    }

    // MARK: the fake and the error line

    @Test func testFakeWriterRecordsAndCanFail() async throws {
        let fake = FakeMailWriter()
        try await fake.saveReplyDraft(messageID: "x", body: "Body")
        try await fake.flag(messageID: "y")
        let drafts = await fake.drafts
        let flagged = await fake.flagged
        #expect(drafts.map(\.messageID) == ["x"])
        #expect(drafts.map(\.body) == ["Body"])
        #expect(flagged == ["y"])
        do {
            try await FakeMailWriter(error: .mailRefused).flag(messageID: "z")
            Issue.record("Should throw")
        } catch { #expect((error as? CalendarMailError) == .mailRefused) }
    }

    @Test func testNotFoundHasALine() {
        #expect(CalendarMailLines.line(for: CalendarMailError.mailMessageNotFound) == CalendarMailLines.mailMessageNotFound)
    }
}
