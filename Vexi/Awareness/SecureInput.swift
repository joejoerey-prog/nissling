import Carbon.HIToolbox
import Foundation

// Milestone 11b: while macOS secure keyboard entry is on (for example while the user types
// in a password field), Vexi reads no window text, takes no picture and makes no comment,
// and holds its eyes shut. It is not "away": no diary entry is written.
// shortcut: some apps (Terminal's Secure Keyboard Entry) leave it on for a long time, so
// watching stays paused while it is on; Settings says why.
struct PasswordPause: Equatable, Sendable {
    private(set) var isOn = false

    // Applies a fresh reading; true if the pause started or stopped.
    @discardableResult
    mutating func update(_ secureInputOn: Bool) -> Bool {
        guard secureInputOn != isOn else { return false }
        isOn = secureInputOn
        return true
    }

    static let startedLine = "Password field: paused."
    static let endedLine = "Password field: resumed."
}

@MainActor
protocol SecureInputSource: AnyObject {
    var isOn: Bool { get }
    // Watching started or stopped; only the scripted source cares.
    func watchingChanged(_ watching: Bool)
}

extension SecureInputSource {
    func watchingChanged(_ watching: Bool) {}
}

// IsSecureEventInputEnabled is public and cheap; there's no notification for it.
@MainActor
final class CarbonSecureInputSource: SecureInputSource {
    var isOn: Bool { IsSecureEventInputEnabled() }
}

// For UI tests: secure input "turns on" 3 seconds after watching starts and "off" 8 seconds later.
@MainActor
final class ScriptedSecureInputSource: SecureInputSource {
    static let launchArgument = "--vexi-fake-secure-input"
    static let onAfter: TimeInterval = 3
    static let offAfter: TimeInterval = 11

    private var started: Date?

    var isOn: Bool {
        guard let started else { return false }
        let elapsed = Date().timeIntervalSince(started)
        return elapsed >= Self.onAfter && elapsed < Self.offAfter
    }

    func watchingChanged(_ watching: Bool) {
        started = watching ? Date() : nil
    }
}
