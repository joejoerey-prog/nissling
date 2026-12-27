import Foundation

// A short, in-memory record of what Vexi's awareness decided and why, shown in Settings
// to help diagnose problems such as "why wasn't my bank page excluded?". It never holds
// window titles: only their length, the app, and which rule applied. Cleared on quit.
struct AwarenessDiagnostics: Equatable, Sendable {
    static let maxLines = 100

    struct Line: Identifiable, Equatable, Sendable {
        let id: UUID
        let time: Date
        let text: String
    }

    // What Vexi learnt about the window title this time.
    enum TitleState: Equatable, Sendable {
        case off
        case notAllowed
        case unavailable
        case read(characters: Int)
    }

    private(set) var lines: [Line] = []
    // The last front-window description logged, so title polling only adds a line when
    // something changes.
    private var lastSignature: String?

    mutating func add(_ text: String, at time: Date) {
        lines.append(Line(id: UUID(), time: time, text: text))
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    mutating func clear() {
        lines.removeAll()
        lastSignature = nil
    }

    // Logs one line for the front window: the app (or "an excluded app"), what happened
    // to its title, and whether and why it's excluded. Repeats are skipped.
    mutating func front(app: String, bundleID: String, title: TitleState,
                        reason: ExclusionList.Reason?, at time: Date) {
        let who = reason == .app ? "an excluded app" : "\(app) (\(bundleID))"
        let text = "Front: \(who). \(Self.describe(title)) \(Self.describe(reason))"
        guard text != lastSignature else { return }
        lastSignature = text
        add(text, at: time)
    }

    static func describe(_ title: TitleState) -> String {
        switch title {
        case .off: "Titles: off."
        case .notAllowed: "Titles: not read, Screen Recording isn't allowed."
        case .unavailable: "Titles: none in the window list."
        case .read(let characters): "Titles: read (\(characters) characters)."
        }
    }

    static func describe(_ reason: ExclusionList.Reason?) -> String {
        switch reason {
        case nil: "Not excluded."
        case .app: "Excluded: the app is on the excluded list."
        case .titleWord(let word): "Excluded: the title contains your word \u{201C}\(word)\u{201D}."
        case .privateWindow(let marker): "Excluded: the title says \u{201C}\(marker)\u{201D}."
        case .domain: "Excluded: domain rule."
        }
    }

    // The whole log as plain text, oldest first, for copying.
    func text(formatter: (Date) -> String) -> String {
        lines.map { "\(formatter($0.time))  \($0.text)" }.joined(separator: "\n")
    }
}
