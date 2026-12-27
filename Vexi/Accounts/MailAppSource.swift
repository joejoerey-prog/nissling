import AppKit
import CoreServices

// The inbox through Mail's AppleScript dictionary, only after a chat question or the morning
// triage, and only while Mail is already open (Vexi never starts it). Scripts are fixed text with no user
// words in them (only message numbers). Headers are sender, subject, date received and
// read status; the text of a message is read only by unreadMessages, for triage and the
// local model. Attachments are never read. macOS asks once whether Vexi may control Mail.
// Nothing is changed in Mail, and nothing is kept.
struct MailAppSource: MailSource {
    static let bundleID = "com.apple.mail"
    static let timeoutSeconds = 15
    // Reading text is slow (10 messages took 0.5 s, 50 took 25 s), so it goes in small chunks.
    static let bodyChunk = 10
    static let bodyTimeoutSeconds = 60

    func recentMessages(limit: Int) async throws -> [MailItem] {
        try await ensureRunning()
        let count = max(1, limit)
        // The scripts wait for Mail (and for the consent prompt), so they run off the main thread.
        return try await MailScriptQueue.run {
            let picked = MailEntry.newest(try Self.entries(), limit: count, unreadOnly: false)
            return Self.items(from: try Self.fetch(picked, withText: false), expected: picked.map(\.date))
        }
    }

    func unreadMessages(limit: Int) async throws -> [MailBody] {
        try await ensureRunning()
        let count = max(1, limit)
        return try await MailScriptQueue.run {
            let picked = MailEntry.newest(try Self.entries(), limit: count, unreadOnly: true)
            var out: [MailBody] = []
            var start = 0
            while start < picked.count {
                let chunk = Array(picked[start..<min(start + Self.bodyChunk, picked.count)])
                out += Self.bodies(from: try Self.fetch(chunk, withText: true), expected: chunk.map(\.date))
                start += Self.bodyChunk
            }
            return out
        }
    }

    func newestMessage(from sender: String?) async throws -> MailBody? {
        try await ensureRunning()
        return try await MailScriptQueue.run {
            // Headers first (fast), to pick the message; then the text of that one message only.
            let picked = MailEntry.newest(try Self.entries(), limit: MailQuery.scanLimit, unreadOnly: false)
            let headers = Self.items(from: try Self.fetch(picked, withText: false), expected: picked.map(\.date))
            guard let item = headers.filter({ MailQuery.matches($0, sender: sender) }).max(by: { $0.date < $1.date }),
                  let entry = picked.first(where: { $0.date == item.date }) else { return nil }
            return Self.bodies(from: try Self.fetch([entry], withText: true), expected: [entry.date]).first
        }
    }

    private func ensureRunning() async throws {
        let running = await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        }
        guard running else { throw CalendarMailError.mailNotRunning }
    }

    // Mail's unified inbox is not in date order across accounts, so every date is read
    // (fast, even for hundreds) and the newest are picked here.
    nonisolated private static func entries() throws -> [MailEntry] {
        let result = try execute("""
            tell application id "\(bundleID)"
              with timeout of \(timeoutSeconds) seconds
                return {date received of messages of inbox, read status of messages of inbox}
              end timeout
            end tell
            """)
        return entries(from: result)
    }

    // Two parallel lists from the script: dates and read flags, by inbox position.
    nonisolated static func entries(from result: NSAppleEventDescriptor) -> [MailEntry] {
        guard result.numberOfItems == 2, let dates = result.atIndex(1), let reads = result.atIndex(2) else { return [] }
        let count = min(dates.numberOfItems, reads.numberOfItems)
        guard count > 0 else { return [] }
        return (1...count).compactMap { index in
            guard let date = dates.atIndex(index)?.dateValue else { return nil }
            return MailEntry(index: index, date: date, isRead: reads.atIndex(index)?.booleanValue ?? true)
        }
    }

    // The properties of the given inbox positions as parallel lists. A message that moved
    // or vanished since the dates were read comes back empty, so the lists stay aligned.
    nonisolated private static func fetch(_ picked: [MailEntry], withText: Bool) throws -> NSAppleEventDescriptor {
        let numbers = picked.map { String($0.index) }.joined(separator: ", ")
        let text = withText ? "set theTexts to {}\n set theIDs to {}" : ""
        let readText = withText ? "set t to content of m\n set i2 to message id of m" : ""
        let addText = withText ? "set end of theTexts to t\n set end of theIDs to i2" : ""
        let missingText = withText ? "set end of theTexts to \"\"\n set end of theIDs to \"\"" : ""
        let reply = withText ? "{theSenders, theSubjects, theDates, theReads, theTexts, theIDs}"
                             : "{theSenders, theSubjects, theDates, theReads}"
        return try execute("""
            tell application id "\(bundleID)"
              with timeout of \(withText ? bodyTimeoutSeconds : timeoutSeconds) seconds
                set theSenders to {}
                set theSubjects to {}
                set theDates to {}
                set theReads to {}
                \(text)
                repeat with i in {\(numbers)}
                  try
                    set m to message (contents of i) of inbox
                    set a to sender of m
                    set b to subject of m
                    set c to date received of m
                    set d to read status of m
                    \(readText)
                    set end of theSenders to a
                    set end of theSubjects to b
                    set end of theDates to c
                    set end of theReads to d
                    \(addText)
                  on error
                    set end of theSenders to ""
                    set end of theSubjects to ""
                    set end of theDates to missing value
                    set end of theReads to true
                    \(missingText)
                  end try
                end repeat
                return \(reply)
              end timeout
            end tell
            """)
    }

    nonisolated private static func execute(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw CalendarMailError.mailFailed(0) }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let number = error?[NSAppleScript.errorNumber] as? Int { throw mailError(forScriptNumber: number) }
        return result
    }

    // Shared with MailAppWriter.
    nonisolated static func mailError(forScriptNumber number: Int) -> CalendarMailError {
        switch number {
        case Int(errAEEventNotPermitted), Int(errAEPrivilegeError), Int(errAEEventWouldRequireUserConsent): .mailRefused
        case Int(errAETimeout): .mailTimedOut
        case Int(procNotFound): .mailNotRunning
        default: .mailFailed(number)
        }
    }

    // Four parallel lists from the script: senders, subjects, dates and read flags.
    nonisolated static func items(from result: NSAppleEventDescriptor) -> [MailItem] {
        guard result.numberOfItems == 4,
              let senders = result.atIndex(1), let subjects = result.atIndex(2),
              let dates = result.atIndex(3), let reads = result.atIndex(4) else { return [] }
        let count = min(senders.numberOfItems, subjects.numberOfItems, dates.numberOfItems, reads.numberOfItems)
        guard count > 0 else { return [] }
        return (1...count).compactMap { index in
            guard let date = dates.atIndex(index)?.dateValue else { return nil }
            let sender = MailItem.splitSender(senders.atIndex(index)?.stringValue ?? "")
            return MailItem(senderName: sender.name, senderAddress: sender.address,
                            subject: subjects.atIndex(index)?.stringValue ?? "",
                            date: date, isRead: reads.atIndex(index)?.booleanValue ?? true)
        }
    }

    // As items(from:), keeping only messages whose date is one the dates list expected.
    nonisolated static func items(from result: NSAppleEventDescriptor, expected: [Date]) -> [MailItem] {
        let wanted = Set(expected)
        return items(from: result).filter { wanted.contains($0.date) }
    }

    // Six parallel lists: the four above plus the text and the Message-ID. Position k must carry the date
    // that was expected at k; if Mail's order shifted, that message is skipped rather than
    // paired with the wrong text.
    nonisolated static func bodies(from result: NSAppleEventDescriptor, expected: [Date]) -> [MailBody] {
        guard result.numberOfItems == 6,
              let senders = result.atIndex(1), let subjects = result.atIndex(2),
              let dates = result.atIndex(3), let reads = result.atIndex(4), let texts = result.atIndex(5),
              let ids = result.atIndex(6) else { return [] }
        let count = min(senders.numberOfItems, subjects.numberOfItems, dates.numberOfItems,
                        reads.numberOfItems, texts.numberOfItems, ids.numberOfItems, expected.count)
        guard count > 0 else { return [] }
        return (1...count).compactMap { index in
            guard let date = dates.atIndex(index)?.dateValue, date == expected[index - 1] else { return nil }
            let sender = MailItem.splitSender(senders.atIndex(index)?.stringValue ?? "")
            let item = MailItem(senderName: sender.name, senderAddress: sender.address,
                                subject: subjects.atIndex(index)?.stringValue ?? "",
                                date: date, isRead: reads.atIndex(index)?.booleanValue ?? true)
            return MailBody(item: item, body: texts.atIndex(index)?.stringValue ?? "",
                            messageID: ids.atIndex(index)?.stringValue ?? "")
        }
    }
}

// "/sync": asks Mail to fetch new mail. The one call, no parameters, and no way to send,
// delete or move. An open Mail is asked and never quit. A closed Mail is started hidden, by the
// typed command or the 14f timer (MailAutoSync), then quit again, unless the user has shown it by then. The running
// check comes before every script: `tell application` would start a closed Mail.
struct MailFetcher: Sendable {
    static let scriptSource = """
        tell application id "com.apple.mail"
          with timeout of 15 seconds
            check for new mail
          end timeout
        end tell
        """
    static let quitSource = """
        tell application id "com.apple.mail" to quit
        """
    static let startTimeout = 30.0
    // shortcut: Mail gives no "done" signal, so this wait is a guess; raise it if syncs get cut short.
    static let fetchWait = 30.0
    static let poll = 1.0

    enum Outcome: Equatable { case alreadyOpen, startedAndQuit, startedLeftOpen }

    let isMailRunning: @Sendable () async -> Bool
    // Runs the script; replaced in tests so none runs.
    let perform: @Sendable () throws -> Void
    let startHidden: @Sendable () async throws -> Void
    // True when Mail should stay open: it has gone, or the user has shown or is using it.
    let leaveOpen: @Sendable () async -> Bool
    let quit: @Sendable () -> Void
    let wait: @Sendable (Double) async -> Void

    init(isMailRunning: @escaping @Sendable () async -> Bool = CombinedMailSource.mailIsRunning,
         perform: @escaping @Sendable () throws -> Void = MailFetcher.runScript,
         startHidden: @escaping @Sendable () async throws -> Void = MailFetcher.startMailHidden,
         leaveOpen: @escaping @Sendable () async -> Bool = MailFetcher.userHasMail,
         quit: @escaping @Sendable () -> Void = MailFetcher.quitMail,
         wait: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.isMailRunning = isMailRunning
        self.perform = perform
        self.startHidden = startHidden
        self.leaveOpen = leaveOpen
        self.quit = quit
        self.wait = wait
    }

    // `onStart` runs only when Mail was closed and is about to be started.
    func fetch(onStart: @Sendable () -> Void = {}) async throws -> Outcome {
        let perform = perform
        if await isMailRunning() {
            try await MailScriptQueue.run { try perform() }
            return .alreadyOpen
        }
        onStart()
        try await startHidden()
        var asked = false
        var last: Error = CalendarMailError.mailNotRunning
        var waited = 0.0
        // Mail may not answer at once, so the call is retried until it works or the time is up.
        while !asked, waited <= Self.startTimeout, !Task.isCancelled {
            if await isMailRunning() {
                // A stuck try can take the script's whole 15 s, so that counts towards the limit.
                let began = Date()
                do { try await MailScriptQueue.run { try perform() }; asked = true } catch { last = error }
                waited += Date().timeIntervalSince(began)
            }
            if !asked { await wait(Self.poll); waited += Self.poll }
        }
        if asked { await wait(Self.fetchWait) }
        let keep = await leaveOpen()
        if !keep { let quit = quit; try? await MailScriptQueue.run { quit() } }
        guard asked else { throw last }
        return keep ? .startedLeftOpen : .startedAndQuit
    }

    static func runScript() throws {
        try run(scriptSource)
    }

    private static func run(_ source: String) throws {
        guard let script = NSAppleScript(source: source) else { throw CalendarMailError.mailFailed(0) }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let number = error?[NSAppleScript.errorNumber] as? Int { throw MailAppSource.mailError(forScriptNumber: number) }
    }

    static func startMailHidden() async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else {
            throw CalendarMailError.mailNotRunning
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration) }
        catch { throw CalendarMailError.mailNotRunning }
    }

    static func userHasMail() async -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first else { return true }
        return !app.isHidden || app.isActive
    }

    static func quitMail() {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty else { return }
        try? run(quitSource)
    }
}

// Every Mail AppleScript runs here, one at a time and off the main thread: NSAppleScript is not
// safe to run on two threads at once, and a Mail script can take up to 60 seconds.
enum MailScriptQueue {
    private static let queue = DispatchQueue(label: "com.joerey.vexi.mail-scripts")
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}
