import AppKit

// Milestone 5e (R1): whether the user is away, so no comment or screen read happens on a
// locked screen or a sleeping Mac. Each cause is tracked on its own; the user is away
// while any of them holds. An unlock or a return to the session means the user is back,
// so it clears every cause, in case a matching "ended" notification was missed.
struct AwayState: Equatable, Sendable {
    enum Cause: String, CaseIterable, Sendable {
        case locked = "screen locked"
        case screensaver = "screensaver"
        case displaySleep = "display asleep"
        case sleep = "Mac asleep"
        case otherUser = "another user"
    }

    enum Event: Equatable, Sendable {
        case began(Cause)
        case ended(Cause)
    }

    private(set) var causes: Set<Cause> = []

    // macOS's own lock screen and screensaver come to the front around a lock. They're
    // not something the user is working in, so they're never recorded as an app; the
    // app the user left stays current, and is recorded again on coming back.
    static let systemScreenBundleIDs: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]

    static func isSystemScreen(_ bundleID: String) -> Bool {
        systemScreenBundleIDs.contains(bundleID)
    }

    var isAway: Bool { !causes.isEmpty }

    // The cause to name in the log: the first that holds, in a fixed order.
    var reason: String? { Cause.allCases.first(where: causes.contains)?.rawValue }

    // Applies an event; true if being away started or stopped.
    @discardableResult
    mutating func apply(_ event: Event) -> Bool {
        let wasAway = isAway
        switch event {
        case .began(let cause):
            causes.insert(cause)
        case .ended(let cause) where cause == .locked || cause == .otherUser:
            causes.removeAll()
        case .ended(let cause):
            causes.remove(cause)
        }
        return isAway != wasAway
    }
}

// Reports lock, sleep and session events until stopped.
@MainActor
protocol SessionWatcher: AnyObject {
    func start(_ onEvent: @escaping @MainActor (AwayState.Event) -> Void)
    func stop()
}

// NSWorkspace notifications for sleep, display sleep and fast user switching, and the
// distributed notifications macOS posts when the screen locks or the screensaver runs.
// The distributed ones are public to observe but not formally documented; without them
// the NSWorkspace ones still apply. Event-driven, no polling.
@MainActor
final class WorkspaceSessionWatcher: SessionWatcher {
    private static let workspaceEvents: [(NSNotification.Name, AwayState.Event)] = [
        (NSWorkspace.willSleepNotification, .began(.sleep)),
        (NSWorkspace.didWakeNotification, .ended(.sleep)),
        (NSWorkspace.screensDidSleepNotification, .began(.displaySleep)),
        (NSWorkspace.screensDidWakeNotification, .ended(.displaySleep)),
        (NSWorkspace.sessionDidResignActiveNotification, .began(.otherUser)),
        (NSWorkspace.sessionDidBecomeActiveNotification, .ended(.otherUser)),
    ]
    private static let distributedEvents: [(NSNotification.Name, AwayState.Event)] = [
        (NSNotification.Name("com.apple.screenIsLocked"), .began(.locked)),
        (NSNotification.Name("com.apple.screenIsUnlocked"), .ended(.locked)),
        (NSNotification.Name("com.apple.screensaver.didstart"), .began(.screensaver)),
        (NSNotification.Name("com.apple.screensaver.didstop"), .ended(.screensaver)),
    ]

    private var workspaceObservers: [Any] = []
    private var distributedObservers: [Any] = []

    func start(_ onEvent: @escaping @MainActor (AwayState.Event) -> Void) {
        guard workspaceObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = Self.workspaceEvents.map { name, event in
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onEvent(event) }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        distributedObservers = Self.distributedEvents.map { name, event in
            distributed.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onEvent(event) }
            }
        }
    }

    func stop() {
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        distributedObservers.forEach(DistributedNotificationCenter.default().removeObserver)
        workspaceObservers = []
        distributedObservers = []
    }
}

// For UI tests: the screen "locks" a few seconds after watching starts and "unlocks" a
// few seconds later.
@MainActor
final class ScriptedSessionWatcher: SessionWatcher {
    static let launchArgument = "--vexi-fake-session"
    static let lockAfter: Duration = .seconds(3)
    static let unlockAfter: Duration = .seconds(8)

    private var task: Task<Void, Never>?

    func start(_ onEvent: @escaping @MainActor (AwayState.Event) -> Void) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: Self.lockAfter)
            guard !Task.isCancelled else { return }
            onEvent(.began(.locked))
            try? await Task.sleep(for: Self.unlockAfter)
            guard !Task.isCancelled else { return }
            onEvent(.ended(.locked))
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
