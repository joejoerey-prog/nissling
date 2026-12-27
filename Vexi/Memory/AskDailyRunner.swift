import Foundation

// Milestone 20c F3, step 3: the wake-up that shows the daily question. It has no model client and no
// cloud client: the bubble line is fixed and the answer is a plain `note:` the user types. Everything
// it needs is injected, so tests need no Mac state. The day is recorded only when the bubble really
// showed (a due reminder or a hidden companion makes `show` return false, and the next wake-up retries).
@MainActor
final class AskDailyRunner {
    nonisolated static let wakeInterval: TimeInterval = 600
    nonisolated static let nowArgument = "--vexi-ask-now"

    private let isEnabled: @MainActor () -> Bool
    private let isMemoryActive: @MainActor () -> Bool
    private let isAway: @MainActor () -> Bool
    private let lastAsked: @MainActor () -> String?
    private let setLastAsked: @MainActor (String) -> Void
    private let show: @MainActor (String) -> Bool
    private let now: @MainActor () -> Date
    private let calendar: Calendar
    private let interval: TimeInterval
    private var task: Task<Void, Never>?

    init(isEnabled: @escaping @MainActor () -> Bool,
         isMemoryActive: @escaping @MainActor () -> Bool,
         isAway: @escaping @MainActor () -> Bool = { false },
         lastAsked: @escaping @MainActor () -> String?,
         setLastAsked: @escaping @MainActor (String) -> Void,
         show: @escaping @MainActor (String) -> Bool,
         now: @escaping @MainActor () -> Date = { Date() },
         calendar: Calendar = .current,
         interval: TimeInterval = AskDailyRunner.wakeInterval) {
        self.isEnabled = isEnabled
        self.isMemoryActive = isMemoryActive
        self.isAway = isAway
        self.lastAsked = lastAsked
        self.setLastAsked = setLastAsked
        self.show = show
        self.now = now
        self.calendar = calendar
        self.interval = interval
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            self?.tick()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self?.interval ?? Self.wakeInterval))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    // One wake-up. Returns whether the question showed, for tests.
    @discardableResult
    func tick() -> Bool {
        let moment = now()
        guard AskDaily.shouldAsk(now: moment, lastAskedDay: lastAsked(), away: isAway(), enabled: isEnabled(),
                                 memoryActive: isMemoryActive(), calendar: calendar) else { return false }
        guard show(AskDaily.line) else { return false }
        setLastAsked(AskDaily.dayKey(moment, calendar: calendar))
        return true
    }
}
