import Foundation
import IOKit.pwr_mgt
import Observation

// Milestone 11d: "keep my Mac awake for 2 hours" in chat. Read with fixed rules, never the
// model, reusing the reminders time reader. A power assertion stops idle sleep only: the
// display may still sleep, and a closed lid still sleeps the Mac unless it is in clamshell
// mode. Vexi never uses pmset or admin rights.
enum KeepAwakeQuery {
    static let maxHours = 12

    enum Request: Equatable {
        case start(until: Date, capped: Bool)
        case stop
        case status
        // Asked to keep awake, but no time it can read; the reply asks for one.
        case unclear
    }

    private static let polite = ["", "please", "vexi", "vexi please", "nissling", "nissling please", "can you", "could you", "can you please",
                                 "could you please", "will you", "would you", "vexi can you", "vexi could you", "nissling can you", "nissling could you",
                                 "hey vexi", "hey nissling", "oi", "i want you to", "i need you to"]
    private static let things = ["", "my mac", "the mac", "this mac", "me", "it", "my computer", "the computer",
                                 "my macbook", "my laptop", "my mac awake and"]

    static func parse(_ message: String, now: Date, calendar: Calendar = .current) -> Request? {
        let lower = spelt(message)
        guard lower.contains("awake") || lower.contains("sleep") else { return nil }

        if lower.contains("stop keeping") && lower.contains("awake") { return .stop }
        for phrase in ["let my mac sleep", "let the mac sleep", "let it sleep", "let me sleep"]
        where lower.hasSuffix(phrase) || lower.contains(phrase + " ") { return .stop }
        if lower.contains("keeping") && lower.contains("awake") && (lower.hasPrefix("are you") || lower.hasPrefix("is ")) {
            return .status
        }

        guard let keep = lower.range(of: "keep "),
              polite.contains(lower[..<keep.lowerBound].trimmingCharacters(in: .whitespaces)),
              let awake = lower.range(of: " awake", range: keep.upperBound..<lower.endIndex) ?? lower.range(of: "awake", range: keep.upperBound..<lower.endIndex),
              things.contains(lower[keep.upperBound..<awake.lowerBound].trimmingCharacters(in: .whitespaces))
        else { return nil }

        return timed(String(lower[awake.upperBound...]), now: now, calendar: calendar)
    }

    // A reply to "For how long?": only a bare time counts; anything else goes on as ordinary chat.
    static func parseAnswer(_ message: String, now: Date, calendar: Calendar = .current) -> Request? {
        var rest = spelt(message)
        if !(rest.hasPrefix("for ") || rest.hasPrefix("until ") || rest.hasPrefix("till ")) { rest = "for " + rest }
        let request = timed(rest, now: now, calendar: calendar)
        if case .start = request { return request }
        return nil
    }

    // Lower-cased, with common slips and short forms read as whole units.
    private static func spelt(_ message: String) -> String {
        var text = ReminderParser.normalise(message).replacingOccurrences(of: ",", with: "")
        for (pattern, unit) in [("\\b(minuets?|mins?)\\b", "minutes"), ("\\bhrs?\\b", "hours")] {
            text = text.replacingOccurrences(of: pattern, with: unit, options: .regularExpression)
        }
        return text
    }

    // "for 2 hours" or "until 6pm", read with the reminders time reader and capped.
    private static func timed(_ rest: String, now: Date, calendar: Calendar) -> Request {
        let rest = rest.trimmingCharacters(in: .whitespaces)
        let spec: ReminderParser.Spec?
        if rest.hasPrefix("for ") {
            spec = .parse("in " + rest.dropFirst(4))
        } else if rest.hasPrefix("until ") || rest.hasPrefix("till ") {
            spec = .parse("at " + rest.drop(while: { $0 != " " }).dropFirst())
        } else {
            spec = nil
        }
        guard let spec, let due = spec.date(after: now, calendar: calendar), due > now else { return .unclear }
        let limit = now.addingTimeInterval(TimeInterval(maxHours) * 3600)
        return due > limit ? .start(until: limit, capped: true) : .start(until: due, capped: false)
    }
}

enum KeepAwakeLines {
    static let lidNote = "With the lid closed it only stays awake in clamshell mode: power, an external display and a keyboard or mouse plugged in."
    static let stopped = "Stopped. Your Mac can sleep again."
    static let unclear = "For how long? Say \u{201C}for 2 hours\u{201D} or \u{201C}until 6pm\u{201D}."
    static let ended = "Done keeping your Mac awake. It can sleep again."

    static func started(until: Date, capped: Bool, calendar: Calendar = .current) -> String {
        "Keeping your Mac awake until \(ReminderParser.clock(until, calendar: calendar))."
            + (capped ? " (Capped at \(KeepAwakeQuery.maxHours) hours.)" : "") + " " + lidNote
    }

    static func status(until: Date?, calendar: Calendar = .current) -> String {
        guard let until else { return "No. I'm not keeping your Mac awake." }
        return "Yes, I'm keeping your Mac awake until \(ReminderParser.clock(until, calendar: calendar))."
    }
}

// The real power assertion sits behind this so tests never hold one.
@MainActor protocol PowerAssertion {
    func hold(reason: String) -> UInt32?
    func release(_ id: UInt32)
}

@MainActor struct IOKitPowerAssertion: PowerAssertion {
    func hold(reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    func release(_ id: UInt32) { IOPMAssertionRelease(id) }
}

// Records holds instead of making them (--vexi-fake-keep-awake, and unit tests).
@MainActor final class FakePowerAssertion: PowerAssertion {
    private(set) var active: Set<UInt32> = []
    private(set) var totalHolds = 0

    func hold(reason: String) -> UInt32? {
        totalHolds += 1
        let id = UInt32(totalHolds)
        active.insert(id)
        return id
    }

    func release(_ id: UInt32) { active.remove(id) }
}

@MainActor @Observable
final class KeepAwake {
    static let fakeLaunchArgument = "--vexi-fake-keep-awake"

    private(set) var until: Date?
    @ObservationIgnored var onEnded: (() -> Void)?
    @ObservationIgnored var onDiagnostic: ((String) -> Void)?
    @ObservationIgnored private let assertion: PowerAssertion
    @ObservationIgnored private var holdID: UInt32?
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(assertion: PowerAssertion? = nil) {
        self.assertion = assertion
            ?? (ProcessInfo.processInfo.arguments.contains(Self.fakeLaunchArgument) ? FakePowerAssertion() : IOKitPowerAssertion())
    }

    // A new start replaces the old hold.
    func start(until end: Date) {
        releaseAll()
        guard let id = assertion.hold(reason: "Nissling: keeping your Mac awake") else {
            onDiagnostic?("Keep awake: the power assertion failed")
            return
        }
        holdID = id
        until = end
        onDiagnostic?("Keep awake: on")
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
            self?.timedOut()
        }
    }

    func stop() {
        guard until != nil else { return }
        releaseAll()
        onDiagnostic?("Keep awake: stopped")
    }

    // For stop, replace and app quit: releases the hold and the timer, fires nothing.
    func releaseAll() {
        timer?.cancel()
        timer = nil
        if let holdID { assertion.release(holdID) }
        holdID = nil
        until = nil
    }

    private func timedOut() {
        releaseAll()
        onDiagnostic?("Keep awake: ended")
        onEnded?()
    }
}
