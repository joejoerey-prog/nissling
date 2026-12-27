import AppKit

// Milestone 14f: asks Mail to fetch new mail by itself, the same single call as "/sync". It runs
// once about 20 seconds after the Mac wakes, then every 30 minutes while awake, never within
// 10 minutes of the last run, and never while the screen is locked or a typed "/sync" runs.
// A closed Mail is started hidden and quit again by MailFetcher. Logs fixed strings only.
@MainActor
final class MailAutoSync {
    static let wakeDelay: TimeInterval = 20
    static let interval: TimeInterval = 30 * 60
    static let minGap: TimeInterval = 10 * 60
    // Extra wake-delay waits while the screen is locked, about 5 minutes in all.
    static let maxWakeWaits = 15

    var onDiagnostic: ((String) -> Void)?
    private(set) var lastRun: Date?
    private(set) var isBusy = false

    private let preferences: VexiPreferences
    private let isAway: () -> Bool
    private let isManualSyncing: () -> Bool
    private let fetch: () async throws -> Void
    private let sleep: (TimeInterval) async throws -> Void
    private let now: () -> Date
    private var loop: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    init(preferences: VexiPreferences, isAway: @escaping () -> Bool, isManualSyncing: @escaping () -> Bool,
         fetch: @escaping () async throws -> Void,
         // SuspendingClock stops while the Mac sleeps, so a 30 minute wait can't expire mid-sleep.
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0), clock: SuspendingClock()) },
         now: @escaping () -> Date = Date.init) {
        self.preferences = preferences
        self.isAway = isAway
        self.isManualSyncing = isManualSyncing
        self.fetch = fetch
        self.sleep = sleep
        self.now = now
    }

    static func shouldRun(enabled: Bool, mailEnabled: Bool, away: Bool, manualSyncing: Bool, busy: Bool,
                          lastRun: Date?, now: Date) -> Bool {
        guard enabled, mailEnabled, !away, !manualSyncing, !busy else { return false }
        return lastRun.map { now.timeIntervalSince($0) >= minGap } ?? true
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.runLoop() }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.wake() }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        wakeTask?.cancel()
        wakeTask = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    // One attempt after the wake delay (waiting on while the screen is locked, up to maxWakeWaits); a newer wake replaces a pending one.
    @discardableResult
    func wake() -> Task<Void, Never> {
        wakeTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            do { try await self.sleep(Self.wakeDelay) } catch { return }
            var waits = 0
            while self.isAway(), waits < Self.maxWakeWaits {
                waits += 1
                do { try await self.sleep(Self.wakeDelay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self.attempt()
        }
        wakeTask = task
        return task
    }

    // Attempts every interval until cancelled (or the sleep throws).
    func runLoop() async {
        while !Task.isCancelled {
            do { try await sleep(Self.interval) } catch { return }
            guard !Task.isCancelled else { return }
            await attempt()
        }
    }

    func attempt() async {
        let moment = now()
        guard Self.shouldRun(enabled: preferences.isAutoMailFetchEnabled, mailEnabled: preferences.isMailEnabled,
                             away: isAway(), manualSyncing: isManualSyncing(), busy: isBusy,
                             lastRun: lastRun, now: moment) else { return }
        isBusy = true
        // Set on every allowed attempt, even on error, so a failing fetch can't retry faster than minGap.
        lastRun = moment
        do {
            try await fetch()
            onDiagnostic?("Mail auto fetch: asked.")
        } catch {
            onDiagnostic?("Mail auto fetch: failed.")
        }
        isBusy = false
    }
}
