import Foundation

// Milestone 11c: reads "run backup" and "run resize-photos ~/Desktop/shoot" with fixed rules.
// Pure parsing. Whether tasks are switched on is the caller's call, so with the switch off
// "run a marathon" stays an ordinary chat message.
enum TaskQuery {
    enum Request: Equatable {
        case run(name: String, argument: String?)
        // "run" plus words that match no task; the caller lists the real names.
        case unknown(String)
    }

    private static let polite: Set<String> = ["can", "could", "would", "will", "you", "please", "vexi", "nissling", "hey", "oi"]

    static func parse(_ message: String, names: [String]) -> Request? {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!?".contains(last) { text.removeLast() }
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, polite.contains(first.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            words.removeFirst()
        }
        if let last = words.last, last.lowercased() == "please" { words.removeLast() }
        guard words.first?.lowercased() == "run", words.count > 1 else { return nil }
        let rest = Array(words.dropFirst())
        let keys = Dictionary(names.map { (TaskLibrary.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        for count in stride(from: rest.count, through: 1, by: -1) {
            if let name = keys[TaskLibrary.key(rest.prefix(count).joined(separator: " "))] {
                let argument = rest.dropFirst(count).joined(separator: " ")
                return .run(name: name, argument: argument.isEmpty ? nil : argument)
            }
        }
        return .unknown(rest.prefix(3).joined(separator: " "))
    }
}

// Fixed lines for chat and the bubble. Never script output, and the bubble line is only
// the task's name and how it ended.
enum TaskLines {
    static let off = "Tasks are off. Turn them on in Settings \u{2192} Tasks."
    static let none = "There's nothing in your scripts folder yet. Settings \u{2192} Tasks \u{2192} Open Scripts Folder."
    static let tooMany = "Three scripts are already running. Wait for one to finish."
    static let gone = "That script isn't in your scripts folder any more."

    static func unknown(_ typed: String, names: [String]) -> String {
        guard !names.isEmpty else { return none }
        return "I've no task called \u{201C}\(typed)\u{201D}. Yours: \(names.joined(separator: ", "))."
    }

    static func alreadyRunning(_ name: String) -> String { "\(name) is already running." }

    // nil while it still runs.
    static func bubble(name: String, status: TaskRunner.Status) -> String? {
        switch status {
        case .running: nil
        case .finished: "\(name) finished."
        case .failed(let code): "\(name) failed (exit \(code))."
        case .timedOut: "\(name) timed out."
        case .stopped: "\(name) was stopped."
        case .couldNotStart: "\(name) couldn't start."
        }
    }
}
