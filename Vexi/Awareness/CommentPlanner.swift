import Foundation

// Milestone 7a's rules for Vexi's unprompted comments, kept free of UI and model code so
// they can be unit tested: when a comment is allowed, what the model is asked, and which
// replies are shown.
enum CommentPlanner {
    enum Frequency: String, CaseIterable, Sendable {
        case often, rare

        // The gap between comments: every 5 minutes, or every 20 (the user's choice,
        // 21 October 2026, replacing the earlier random 5–20 and 45–90 minute ranges).
        var gap: TimeInterval {
            switch self {
            case .often: 5 * 60
            case .rare: 20 * 60
            }
        }
    }

    // Milestone 7b: mostly jabs, and now and then a suggestion (1 in 4, decision R2).
    enum Kind: String, CaseIterable, Sendable {
        case jab, suggestion

        static let suggestionChance = 0.25

        // `roll` is a random number in 0..<1, passed in so tests can choose it.
        static func pick(roll: Double = Double.random(in: 0..<1)) -> Kind {
            roll < suggestionChance ? .suggestion : .jab
        }

        var label: String { self == .jab ? "a jab" : "a suggestion" }
    }

    struct Timing: Equatable, Sendable {
        var minSinceSwitch: TimeInterval
        var minSteady: TimeInterval
        var patternWindow: TimeInterval
        var patternSwitches: Int
        var tick: Duration
        // Tests shrink the frequency gaps by this factor.
        var gapScale: Double
        // Milestone 7d: this many different windows within the pattern window is hopping
        // (decision H1), and the current one must have been in front this long.
        var hopWindows = 8
        var minHopDwell: TimeInterval = 15

        static let standard = Timing(minSinceSwitch: 2 * 60, minSteady: 5 * 60, patternWindow: 10 * 60,
                                     patternSwitches: 6, tick: .seconds(30), gapScale: 1)
        // For UI tests: the same rules in seconds rather than minutes.
        static let fast = Timing(minSinceSwitch: 1, minSteady: 2, patternWindow: 10,
                                 patternSwitches: 6, tick: .seconds(1), gapScale: 1.0 / 100, minHopDwell: 0.3)
    }

    // Why a comment is allowed, for the request and the diagnostics (Milestone 7d).
    enum Reason: String, Sendable {
        case settled
        case backAndForth = "back and forth"
        case hopping
    }

    // How much hopping: switches and different windows within the pattern window.
    struct Hops: Equatable, Sendable {
        let switches: Int
        let windows: Int
        let minutes: Int
    }

    struct Situation: Equatable, Sendable {
        var isWatching = false
        var isAway = false
        var isPasswordPaused = false
        var isOnExcluded = false
        var isChatOpen = false
        var isReplyRunning = false
        var isFullScreen = false
        var quietUntil: Date?
        var lastComment: Date?
        var watchingSince: Date?
        var gap: TimeInterval = 0
    }

    // Why a comment can't be made now, or nil if it can.
    static func blocker(_ situation: Situation, entries: [ActivityLog.Entry], now: Date, timing: Timing) -> String? {
        if case .failure(let blocked) = decide(situation, entries: entries, now: now, timing: timing) {
            return blocked.reason
        }
        return nil
    }

    struct Blocked: Error, Equatable {
        let reason: String
    }

    // A comment is allowed when what's in front has settled, when it's flipping between
    // the same two windows, or (7d) when it's hopping between many; otherwise the blocker.
    static func decide(_ situation: Situation, entries: [ActivityLog.Entry], now: Date,
                       timing: Timing) -> Result<Reason, Blocked> {
        if let blocked = stateBlocker(situation, now: now) { return .failure(Blocked(reason: blocked)) }
        guard let last = entries.last else { return .failure(Blocked(reason: "nothing seen yet")) }
        let inFront = now.timeIntervalSince(last.start)
        if inFront >= timing.minSteady { return .success(.settled) }
        if inFront >= timing.minSinceSwitch, isBackAndForth(entries, now: now, timing: timing) {
            return .success(.backAndForth)
        }
        if inFront >= timing.minHopDwell, hops(entries, now: now, timing: timing) != nil { return .success(.hopping) }
        return .failure(Blocked(reason: inFront < timing.minSinceSwitch ? "just switched" : "nothing settled yet"))
    }

    private static func stateBlocker(_ situation: Situation, now: Date) -> String? {
        guard situation.isWatching else { return "not watching" }
        if situation.isAway { return "the screen is locked" }
        if situation.isPasswordPaused { return "a password field is in use" }
        if let quiet = situation.quietUntil, now < quiet { return "quiet for now" }
        if situation.isChatOpen { return "the chat is open" }
        if situation.isReplyRunning { return "a chat reply is running" }
        if situation.isOnExcluded { return "an excluded window is in front" }
        if situation.isFullScreen { return "a full-screen app is in front" }
        let since = situation.lastComment ?? situation.watchingSince ?? now
        if now.timeIntervalSince(since) < situation.gap { return "too soon after the last comment" }
        return nil
    }

    // Hopping (7d): within the pattern window, at least hopWindows different windows (an
    // app and its title, or just the app without titles) that aren't excluded or time
    // away, none of them steady. Nil when that isn't so.
    static func hops(_ entries: [ActivityLog.Entry], now: Date, timing: Timing) -> Hops? {
        let recentIndices = entries.indices.filter { now.timeIntervalSince(entries[$0].start) <= timing.patternWindow }
        let recent = recentIndices.map { entries[$0] }.filter { !$0.isExcluded && !$0.isAway }
        let windows = Set(recent.map { "\($0.appName)|\($0.title ?? "")" }).count
        guard windows >= timing.hopWindows else { return nil }
        for index in recentIndices {
            let end = index + 1 < entries.count ? entries[index + 1].start : now
            if end.timeIntervalSince(entries[index].start) >= timing.minSteady { return nil }
        }
        return Hops(switches: recentIndices.count, windows: windows,
                    minutes: max(1, Int((timing.patternWindow / 60).rounded())))
    }

    // The one true line about hopping that goes with the request.
    static func hoppingLine(_ hops: Hops) -> String {
        "In the last \(hops.minutes) minute\(hops.minutes == 1 ? "" : "s") the user switched \(hops.switches) times "
            + "between \(hops.windows) different apps or pages."
    }

    // Switching between the same two (not excluded) apps or windows, over and over,
    // within the pattern window.
    static func isBackAndForth(_ entries: [ActivityLog.Entry], now: Date, timing: Timing) -> Bool {
        let recent = entries.filter { now.timeIntervalSince($0.start) <= timing.patternWindow }
        guard recent.count >= timing.patternSwitches, recent.allSatisfy({ !$0.isExcluded }) else { return false }
        return Set(recent.map { "\($0.appName)|\($0.title ?? "")" }).count == 2
    }

    static let requestMarker = "Vexi comment request"

    static let noScreenRule = "- You only know the app names, window titles and times listed below, plus the listed memories. You cannot see the screen, the user's code, documents or typing. Never claim otherwise."
    static let screenRule = "- You know the app names, window titles and times listed below, the listed memories, and the text read from the front window listed under \"Text on screen\". You cannot see the screen itself, images or typing. Never claim otherwise."

    // The comment request: what Vexi is, what it can and can't see, the recent activity,
    // relevant memories, any text just read from the front window (Milestone 5c), and
    // comments the user disliked this session.
    static func messages(kind: Kind, summary: String, memories: [String], disliked: [String],
                         personalityEnabled: Bool, screen: ScreenRead? = nil, withPicture: Bool = false,
                         today: String? = nil, hops: Hops? = nil,
                         companionName: String = CompanionName.defaultName, look: CharacterLook = .egg,
                         clean: Bool = false) -> [ChatMessage] {
        let character = personalityEnabled ? Personality.character(name: companionName, look: look, clean: clean)
            : Personality.neutral(name: companionName)
        let system = """
        \(character)

        \(requestMarker). You may make one short, unprompted comment about what the user is doing.
        Rules:
        \(screen == nil ? noScreenRule : screenRule)
        - Never invent faults, facts or events. Only comment on what is listed.
        - If you aren't sure what the user is doing, ask a short question instead of guessing.
        - Never mention excluded apps or windows beyond the fact that something was excluded.
        - One or two sentences, at most 200 characters, in British English.
        - If there is nothing worth saying, return null.
        Reply with JSON only: {"comment": "..."} or {"comment": null}.
        """
        var user = "This time, " + instruction(for: kind, personalityEnabled: personalityEnabled)
        user += "\n\nRecent activity (last 30 minutes, oldest first):\n" + summary
        // Milestone 7d: when hopping is why the comment is allowed, say how much, truthfully.
        if let hops {
            user += "\n\nHopping: " + hoppingLine(hops)
        }
        if !memories.isEmpty {
            user += "\n\nWhat you know about the user:\n" + memories.map { "- " + $0 }.joined(separator: "\n")
        }
        // Milestone 6 (decision H3): today's time per app from the history, without titles.
        if let today {
            user += "\n\nToday so far, from Nissling's history (time per app):\n" + today
        }
        if let screen {
            user += "\n\n" + ScreenText.promptSection(screen.text, appName: screen.appName, windowTitle: screen.windowTitle,
                                                withPicture: withPicture)
        }
        if !disliked.isEmpty {
            user += "\n\nThe user disliked comments like these, so avoid anything similar:\n"
                + disliked.map { "- " + $0 }.joined(separator: "\n")
        }
        return [ChatMessage(role: .system, content: system), ChatMessage(role: .user, content: user)]
    }

    static func instruction(for kind: Kind, personalityEnabled: Bool) -> String {
        switch (kind, personalityEnabled) {
        case (.jab, true):
            "make a sarcastic, rude jab about what the user is doing, based only on the activity listed below."
        case (.jab, false):
            "make a short, honest observation about what the user is doing, based only on the activity listed below."
        case (.suggestion, _):
            "give one concrete, practical suggestion that follows from a specific thing in the activity listed below, and name that thing"
                + (personalityEnabled ? " (you may still be rude about it)" : "")
                + ". If nothing listed supports a useful suggestion, return null rather than generic advice."
        }
    }

    // The comment to show, or nil: anything that isn't the expected JSON, is empty or
    // too long, or trips the secret filter is dropped.
    static func parse(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let comment = object["comment"] as? String else { return nil }
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(trimmed.count), !SecretFilter.containsSecret(trimmed) else { return nil }
        return trimmed
    }
}

extension ActivityLog {
    // A plain-text summary of the last 30 minutes for the comment request. Excluded
    // entries say only that something excluded was in front. Time away (5e) is left out,
    // so it's never commented on; the entry before it still ends when the user left.
    func summary(now: Date) -> String {
        let shown = entries.filter { !$0.isAway }
        guard !shown.isEmpty else { return "- (nothing yet)" }
        return shown.map { entry in
            let minutes = max(1, Int((duration(of: entry, now: now) / 60).rounded()))
            let what = entry.title.map { "\(entry.appName), \u{201C}\($0)\u{201D}" } ?? entry.appName
            let current = entry == entries.last ? " (in front now)" : ""
            return "- \(what): \(minutes) min\(current)"
        }.joined(separator: "\n")
    }
}
