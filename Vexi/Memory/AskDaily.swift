import Foundation

// Milestone 20c F3, step 1: the pure rule for "ask once a day what to keep". No I/O, no timer, no
// bubble, no preferences, no model call. The runner (step 3) passes in the clock and the state and
// shows the bubble only when this says yes. Decisions D3 and D7 of `Documentation/Milestone20cF3BuildPlan.md`.
enum AskDaily {
    // D7: a fixed local time, no picker.
    static let hour = 18

    // The one bubble line. A fixed string: it never reaches a model.
    static let line = "Anything worth keeping from today?"

    // What the chat box holds after a click on the bubble: a started quick note, but an unsent draft
    // the user was already typing is kept, never overwritten.
    static func draftAfterClick(current: String) -> String {
        current.isEmpty ? "note: " : current
    }

    // The local date as "yyyy-MM-dd", the value stored as `askDaily.lastAsked` (D6).
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    // D3: ask when the switch is on, memory has a reachable folder, it is 18:00 or later, today has not
    // been asked yet and Joe is at the Mac. Away at 18:00 means a later wake-up the same day asks. The day
    // key comes from `now`, so after midnight it is a new day, before 18:00, and the missed day is lost.
    static func shouldAsk(now: Date, lastAskedDay: String?, away: Bool, enabled: Bool, memoryActive: Bool,
                          calendar: Calendar = .current) -> Bool {
        guard enabled, memoryActive, !away else { return false }
        guard calendar.component(.hour, from: now) >= hour else { return false }
        return lastAskedDay != dayKey(now, calendar: calendar)
    }
}
