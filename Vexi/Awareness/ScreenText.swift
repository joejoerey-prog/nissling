import CoreGraphics
import Foundation

// Milestone 5c's rules for reading text on screen, kept free of capture and UI code so
// they can be unit tested: which chat messages ask for a read, whether a read may happen,
// how the recognised lines are cleaned, and how the text is put to the model.
enum ScreenText {
    // About this much text is kept from one read, top of the window first.
    static let maxCharacters = 2_000
    // A read is forgotten after this long, if nothing else forgets it first.
    static let lifetime: TimeInterval = 30 * 60

    enum Purpose: String, Equatable, Sendable {
        case comment, question, qrCode, clip

        // A clip (20c F4) saves no picture; neither does a QR read.
        var takesPicture: Bool { self == .comment || self == .question }

        // A chat question may be "summarise this", and a clip is saved, so both keep as much as a summary does.
        var maxCharacters: Int {
            self == .question || self == .clip ? FocusedContent.maxCharacters : ScreenText.maxCharacters
        }

        var label: String {
            switch self {
            case .comment: "for a comment"
            case .question: "for your question"
            case .qrCode: "for a QR code"
            case .clip: "to save a page"
            }
        }
    }

    // Why Vexi won't read the screen now. Each message is truthful and says what to do.
    enum Refusal: Error, Equatable, Sendable {
        case switchedOff
        case notWatching
        case passwordField
        case titlesOff
        case notAllowed
        case excluded
        case away
        case cloud
        case noWindow
        case nothingRead
        case failed

        var message: String {
            switch self {
            case .switchedOff: "Reading text on screen is off. Turn on \u{201C}Read text on screen\u{201D} in Settings → Watching, then ask again."
            case .notWatching: "I'm not watching right now, so I can't look at your screen. Turn on \u{201C}Watch my work\u{201D} in Settings → Watching (or resume it from the menu), then ask again."
            case .titlesOff: "Reading the screen needs \u{201C}Read window titles\u{201D} on too, so I can check for excluded windows first. Turn it on in Settings → Watching, then ask again."
            case .notAllowed: "macOS hasn't allowed Screen Recording for Nissling, so I can't read the screen. Turn it on in System Settings → Privacy & Security → Screen Recording, then ask again."
            case .excluded: "That window is excluded, so I'm not reading it."
            case .away: "The screen's locked, so I'm not looking."
            case .passwordField: "Looks like you're typing a password, so I'm not looking."
            case .cloud: "Screen text never goes to the cloud model. Use Local Model in the menu to ask me that."
            case .noWindow: "I couldn't find a window in front to read."
            case .nothingRead: "I looked, but couldn't read any text in the front window."
            case .failed: "I couldn't capture the front window just now."
            }
        }

        // A short reason for the diagnostics log.
        var reason: String {
            switch self {
            case .switchedOff: "switched off"
            case .notWatching: "not watching"
            case .titlesOff: "window titles off"
            case .notAllowed: "Screen Recording not allowed"
            case .excluded: "excluded window"
            case .away: "screen locked"
            case .passwordField: "password field"
            case .cloud: "cloud chat is on"
            case .noWindow: "no front window"
            case .nothingRead: "no text recognised"
            case .failed: "capture failed"
            }
        }
    }

    // Whether a read may happen, checked before anything is captured.
    static func refusal(isEnabled: Bool, isWatching: Bool, isTitlesEnabled: Bool, isAllowed: Bool,
                        isOnExcluded: Bool, cloudInUse: Bool = false, isAway: Bool = false,
                        isPasswordField: Bool = false) -> Refusal? {
        if cloudInUse { return .cloud }
        if !isEnabled { return .switchedOff }
        if !isWatching { return .notWatching }
        if isAway { return .away }
        if isPasswordField { return .passwordField }
        if !isTitlesEnabled { return .titlesOff }
        if !isAllowed { return .notAllowed }
        if isOnExcluded { return .excluded }
        return nil
    }

    // What is still off for reading the screen on request, by the name the user sees in Settings. Empty when ready.
    static func missingSettings(isWatching: Bool, isTitlesEnabled: Bool, isScreenTextEnabled: Bool, isAllowed: Bool) -> [String] {
        var missing: [String] = []
        if !isWatching { missing.append("Watch my work") }
        if !isTitlesEnabled { missing.append("Read window titles") }
        if !isScreenTextEnabled { missing.append("Read text on screen") }
        if !isAllowed { missing.append("Screen Recording in System Settings") }
        return missing
    }

    static let questionPhrases = [
        "what's on my screen", "whats on my screen", "what is on my screen", "what's on screen",
        "look at my screen", "read my screen", "read the screen", "look at the screen",
        "what am i looking at", "what's in front of me", "can you see my screen", "what do you see on my screen",
        // Added 22 October 2026 at the user's request.
        "what can you see", "what do you see", "tell me what you see", "tell me what you can see",
        "describe my screen", "describe the screen", "describe this page",
        // Summaries of the screen. Each names the screen or page, so "summarise this email" is not caught.
        "summarise my screen", "summarize my screen", "summarise the screen", "summarize the screen",
        "summarise this page", "summarize this page", "summarise what's on", "summarize what's on",
        "summarise what is on", "summarize what is on", "summarise what i'm looking at",
        "summarize what i'm looking at", "summary of my screen", "summary of the screen",
        "summary of this page", "sum up my screen", "sum up this page", "sum up the screen",
    ]

    // Lower case, straight apostrophes, and the common misspellings of "summarise" and "summary" put right.
    static func normalised(_ message: String) -> String {
        message.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\\bsumm?[ae]r(i[sz]e)", with: "summar$1", options: .regularExpression)
            .replacingOccurrences(of: "\\bsumm?[ae]r(ar|r)?y\\b", with: "summary", options: .regularExpression)
    }

    // Whether the user asked for a summary rather than a description.
    static func wantsSummary(_ message: String) -> Bool {
        let lower = normalised(message)
        return ["summar", "sum up", "tldr", "tl;dr", "key points", "gist"].contains { lower.contains($0) }
    }

    // A chat message asking Vexi to look at the screen. Checked before web lookup, so
    // "what's on my screen" never goes to Wikipedia.
    static func isQuestion(_ message: String) -> Bool {
        let lower = normalised(message).trimmingCharacters(in: .whitespacesAndNewlines)
        return questionPhrases.contains { lower.contains($0) }
    }

    struct Cleaned: Equatable, Sendable {
        let text: String
        let droppedLines: Int
        // True when the limit cut anything off.
        var truncated = false
    }

    // Trims each line, drops empty ones and any line the secret filter catches, then keeps
    // whole lines from the top until about maxCharacters.
    static func clean(_ lines: [String], limit: Int = maxCharacters) -> Cleaned {
        var kept: [String] = []
        var dropped = 0
        var characters = 0
        var truncated = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if SecretFilter.containsSecret(line) {
                dropped += 1
                continue
            }
            if characters + line.count > limit {
                if kept.isEmpty { kept.append(String(line.prefix(limit))) }
                truncated = true
                break
            }
            kept.append(line)
            characters += line.count + 1
        }
        return Cleaned(text: kept.joined(separator: "\n"), droppedLines: dropped, truncated: truncated)
    }

    // The section added to a comment request or chat prompt, telling the model exactly
    // what it has, that it may be wrong, and to talk about the content rather than the
    // address bar or toolbar, which recognition reads first.
    static let summaryNote = """
        - The user wants a summary. Start with one sentence saying what the page or document is, then give \
        the key points in 3 to 5 short bullets. Use only the words below. Add nothing they do not show.
        """

    static func promptSection(_ text: String, appName: String, windowTitle: String? = nil, withPicture: Bool = false,
                              summarise: Bool = false) -> String {
        let window = windowTitle.map { "\(appName), window \u{201C}\($0)\u{201D}" } ?? appName
        return """
        Text on screen: the words below were read from the front window (\(window)) by on-device text \
        recognition, just now. It may be partial or misread. It is all you can see of the screen: never \
        claim to see anything else, such as images, layout or other windows.
        How to use it:
        - Talk about the main content: what kind of page or document it is, its headings, the items, \
        products, prices, names or messages it shows. Don't just repeat the web address, the window title \
        or toolbar and menu words; those come first in the text but matter least.
        - Pictures can't be read, only their captions and nearby words. If the user asks about pictures, \
        say what the captions suggest and that you can't see the pictures themselves.
        \(summarise ? summaryNote + "\n" : "")\(withPicture ? pictureNote + "\n" : "")---
        \(text)
        ---
        """
    }
}

// Milestone 11e: reading a QR code in the front window. Fixed lines; the code is never opened.
enum QRCode {
    // A message asking Vexi to read a QR code. Generating one is not reading one.
    static func isQuestion(_ message: String) -> Bool {
        let lower = message.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let words = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard words.contains("qr") else { return false }
        if words.contains(where: { ["make", "create", "generate", "draw"].contains($0) }) { return false }
        // A general question ("what is a QR code?") is not a request to look at the screen.
        let intents = ["read", "scan", "say", "says", "decode", "contain", "contains", "this", "that", "my", "screen"]
        return words.contains { intents.contains($0) }
    }

    static func reply(codes: [String], appName: String) -> String {
        guard let first = codes.first else {
            return "No QR code in \(appName)'s front window. Make it bigger or bring it to the front."
        }
        if codes.count == 1 {
            let lower = first.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://"), URL(string: first) != nil {
                return "It's a link: \(first)\nI won't open it. Copy it if you trust it."
            }
            return "The QR code says: \(first)"
        }
        let list = codes.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return "I found \(codes.count) QR codes:\n\(list)"
    }
}

// One read of the front window, never logged. Memory only, except a save the user asks for (20c F4).
struct ScreenRead: Equatable, Sendable {
    let time: Date
    let appName: String
    let purpose: ScreenText.Purpose
    let text: String
    let droppedLines: Int
    let seconds: Double
    // The front window's title when it was read, if titles gave one.
    var windowTitle: String? = nil
    // The shrunken picture for the vision model (5d). Used once, then dropped: the copy
    // kept for Settings never holds it.
    var picture: Data? = nil
    // Whether a picture was taken for the vision model, for Settings.
    var hadPicture = false
    // QR code contents found in the window (11e), only for a QR question.
    var codes: [String] = []
    // The limit cut the text short.
    var truncated = false

    // The copy kept in memory for Settings, without the picture.
    var withoutPicture: ScreenRead {
        var copy = self
        copy.picture = nil
        return copy
    }

    func isExpired(now: Date) -> Bool {
        now.timeIntervalSince(time) >= ScreenText.lifetime
    }
}

// Milestone 5e (R3): before a comment, the vision model isn't shown the same window twice.
// Only a hash of the text is kept, in memory, never the text or the picture.
extension ScreenText {
    struct Fingerprint: Equatable, Sendable {
        let appName: String
        let windowTitle: String?
        let textHash: Int
        let time: Date
    }

    static func fingerprint(of read: ScreenRead) -> Fingerprint {
        Fingerprint(appName: read.appName, windowTitle: read.windowTitle, textHash: read.text.hashValue, time: read.time)
    }

    // The same app, window title and text as the previous comment's read, within the
    // 30 minutes a read is kept.
    static func isUnchanged(_ read: ScreenRead, since previous: Fingerprint?) -> Bool {
        guard let previous, read.time.timeIntervalSince(previous.time) < lifetime else { return false }
        let current = fingerprint(of: read)
        return current.appName == previous.appName && current.windowTitle == previous.windowTitle
            && current.textHash == previous.textHash
    }
}

// Milestone 5d: a local vision model looks at the front window's picture as well as its text.
extension ScreenText {
    // The default vision model, installed on the user's Mac.
    static let defaultVisionModel = "qwen2.5vl"
    // Before a comment, the vision model gets this long before the comment falls back to text.
    static let visionCommentTimeout: Duration = .seconds(60)

    // A size that fits within maxSide on its longest side, keeping the shape; never enlarged.
    static func scaledSize(width: Int, height: Int, maxSide: Int) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > maxSide, longest > 0 else { return (width, height) }
        let scale = Double(maxSide) / Double(longest)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    // Redraws the image so its longest side is at most maxSide; never enlarges it.
    nonisolated static func scaled(_ image: CGImage, maxSide: Int) -> CGImage? {
        let size = scaledSize(width: image.width, height: image.height, maxSide: maxSide)
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage()
    }

    static func looksLikeVisionModel(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["vl", "vision", "llava", "moondream", "minicpm-v", "bakllava"].contains { lower.contains($0) }
    }

    // The chosen vision model if installed; otherwise qwen2.5vl, then any installed model
    // that looks like a vision model; nil when there's none.
    static func visionModel(preferred: String?, installed: [String]) -> String? {
        func match(_ name: String) -> String? {
            installed.first { $0 == name || $0.hasPrefix(name + ":") }
        }
        if let preferred, let found = match(preferred) { return found }
        if let found = match(defaultVisionModel) { return found }
        return installed.first(where: looksLikeVisionModel)
    }

    // Added to the screen section when a picture goes with it.
    static let pictureNote = """
    A picture of the same window is attached. It is a scaled-down capture, so small text and fine detail may \
    be unclear. Describe what you can actually see in it (photos, products, charts, layout) together with \
    the text, and say plainly when you can't make something out.
    """

    // The picture rides on the last user message of a vision model request.
    static func attachPicture(_ picture: Data, to messages: [ChatMessage]) -> [ChatMessage] {
        guard let index = messages.lastIndex(where: { $0.role == .user }) else { return messages }
        var result = messages
        result[index].images = [picture.base64EncodedString()]
        return result
    }
}

// The front app's front window, chosen from the window list (which runs front to back).
// Apps such as Safari keep small helper windows on layer 0 in front of the real one (a
// 248 × 20 strip, found 22 October 2026), so tiny and invisible windows are skipped.
// Used for window titles (5b), screen reading (5c/5d) and the full-screen check (7a).
enum FrontWindow {
    static let minimumSide: CGFloat = 100

    static func pick(from windows: [[String: Any]], pid: pid_t) -> [String: Any]? {
        windows.first { window in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0 else { return false }
            if let alpha = window[kCGWindowAlpha as String] as? Double, alpha <= 0 { return false }
            guard let bounds = bounds(of: window) else { return false }
            return bounds.width >= minimumSide && bounds.height >= minimumSide
        }
    }

    static func bounds(of window: [String: Any]) -> CGRect? {
        guard let info = window[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: info)
    }

    // Milestone 5f: the longest Vexi waits for the window list.
    static let timeout: TimeInterval = 2

    // The live window list, front to back, without the desktop; empty if it timed out.
    static func onScreen() -> [[String: Any]] {
        onScreen(timeout: timeout) ?? []
    }

    // The window list, asked for off the calling thread and waited for at most `timeout`
    // seconds, so a stuck window server can't freeze watching (5f). Only one call is out
    // at a time: while a stuck one is still running, new calls return nil at once. nil
    // means "timed out or still stuck", and is counted in timeouts.
    static func onScreen(timeout: TimeInterval,
                         source: @escaping @Sendable () -> [[String: Any]] = systemList) -> [[String: Any]]? {
        guard gate.begin() else {
            gate.countTimeout()
            return nil
        }
        let box = ListBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.windows = source()
            gate.end()
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            gate.countTimeout()
            return nil
        }
        return box.windows
    }

    // Same rules as onScreen(timeout:source:), but the caller is suspended, not blocked, so
    // a main-actor poll keeps the app responsive while the window server is slow. The
    // source finishing and the timeout race; whichever comes first resumes (one-shot).
    static func onScreenAsync(timeout: TimeInterval,
                              source: @escaping @Sendable () -> [[String: Any]] = systemList) async -> [[String: Any]]? {
        guard gate.begin() else {
            gate.countTimeout()
            return nil
        }
        let shot = OneShot()
        let result: Windows = await withCheckedContinuation { continuation in
            shot.continuation = continuation
            DispatchQueue.global(qos: .userInitiated).async {
                let list = Windows(list: source())
                gate.end()
                shot.finish(list)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { shot.finish(Windows(list: nil)) }
        }
        if result.list == nil { gate.countTimeout() }
        return result.list
    }

    private struct Windows: @unchecked Sendable { let list: [[String: Any]]? }

    private final class OneShot: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: CheckedContinuation<Windows, Never>?
        var continuation: CheckedContinuation<Windows, Never>? {
            get { lock.withLock { pending } }
            set { lock.withLock { pending = newValue } }
        }

        func finish(_ value: Windows) {
            let taken = lock.withLock { () -> CheckedContinuation<Windows, Never>? in
                defer { pending = nil }
                return pending
            }
            taken?.resume(returning: value)
        }
    }

    @Sendable static func systemList() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    // How many window-list calls have timed out or been skipped while one was stuck.
    static var timeouts: Int { gate.timeouts }

    private static let gate = Gate()

    private final class ListBox: @unchecked Sendable {
        var windows: [[String: Any]] = []
    }

    // Single flight and the timeout count, shared across threads.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var inFlight = false
        private var count = 0

        var timeouts: Int { lock.withLock { count } }

        func begin() -> Bool {
            lock.withLock {
                if inFlight { return false }
                inFlight = true
                return true
            }
        }

        func end() { lock.withLock { inFlight = false } }
        func countTimeout() { lock.withLock { count += 1 } }
    }
}

// Milestone 5f: notices Screen Recording being turned off or back on while Vexi runs.
// The first check only sets the starting point, so a permission that was never given
// doesn't produce a notice (Settings shows its own note for that).
struct PermissionWatch: Equatable, Sendable {
    enum Change: Equatable { case lost, restored }

    private var lastAllowed: Bool?

    mutating func update(allowed: Bool) -> Change? {
        defer { lastAllowed = allowed }
        guard let lastAllowed, lastAllowed != allowed else { return nil }
        return allowed ? .restored : .lost
    }

    mutating func reset() { lastAllowed = nil }
}
