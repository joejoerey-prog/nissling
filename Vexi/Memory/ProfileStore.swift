import CryptoKit
import Foundation

/// The file side of the profile page (Vexi/Profile.md). "Your edits win."
///
/// Merge rules for `rebuild(with:)`:
/// 1. A bullet in the current file is Vexi's if the hash of its visible text is in the
///    sidecar's generatedHashes; otherwise it is the user's (edited or added) and is kept
///    verbatim, in file order. Bullets starting "pin:" are always the user's.
/// 2. A note ID that was in the last written file but is missing now was deleted by the
///    user: it is never added again.
/// 3. New generated lines go after the user's lines. Skip one whose note ID the user already
///    has, whose normalised text equals a user line, or that was dismissed (rule 2).
/// 4. Visible text stays within ProfileBuilder.maxCharacters. User lines come first and are
///    never dropped, even if they alone pass the cap. Generated lines follow in order until
///    one would not fit.
/// 5. Layout: "# Profile", blank, one HTML comment line, blank, bullets. Written atomically.
/// The sidecar is disposable: missing or broken, every existing line counts as the user's.
/// Only fileURL and stateURL are ever touched.
struct ProfileStore: Sendable {
    let fileURL: URL
    let stateURL: URL
    let log: @Sendable (_ summary: String, _ before: String?) throws -> Void

    init(fileURL: URL, stateURL: URL,
         log: @escaping @Sendable (_ summary: String, _ before: String?) throws -> Void = { _, _ in }) {
        self.fileURL = fileURL
        self.stateURL = stateURL
        self.log = log
    }

    private struct State: Codable {
        var lastIDs: [String]
        var generatedHashes: [String]
        var dismissed: [String]

        init(lastIDs: [String], generatedHashes: [String], dismissed: [String]) {
            self.lastIDs = lastIDs
            self.generatedHashes = generatedHashes
            self.dismissed = dismissed
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // An old sidecar's "lastWritten" page text is ignored: it is not kept any more.
            lastIDs = try c.decodeIfPresent([String].self, forKey: .lastIDs) ?? []
            generatedHashes = try c.decode([String].self, forKey: .generatedHashes)
            dismissed = try c.decodeIfPresent([String].self, forKey: .dismissed) ?? []
        }
    }

    private struct Bullet {
        let raw: String
        let text: String
        let noteID: UUID?
    }

    private static let header = """
        # Profile

        <!-- Nissling keeps this page short. Edit any line and Nissling keeps your version. Start a line with 'pin:' to always keep it. -->

        """

    // MARK: Public

    func rebuild(with generated: [ProfileLine]) throws {
        if fileURL.isSymbolicLink { throw PlantedLinkError() }
        let before = readFile()
        let state = readState()
        let current = Self.bullets(in: before ?? "")
        let known = Set(state?.generatedHashes ?? [])

        let user = current.filter { $0.text.hasPrefix("pin:") || !known.contains(Self.hash($0.text)) }
        let currentIDs = Set(current.compactMap(\.noteID))
        let deleted = Set((state?.lastIDs ?? []).compactMap { UUID(uuidString: $0) })
            .subtracting(currentIDs)
        let dismissedIDs = Set(state?.dismissed ?? []).union(deleted.map(\.uuidString))
        let dismissed = Set(dismissedIDs.compactMap { UUID(uuidString: $0) })
        let userIDs = Set(user.compactMap(\.noteID))
        let userTexts = Set(user.map { Self.normalise($0.text) })

        var lines = user.map(\.raw)
        var texts = user.map(\.text)
        var added: [String] = []
        var seen = userTexts
        for line in generated {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.normalise(text)
            if text.isEmpty || userIDs.contains(line.noteID) || dismissed.contains(line.noteID)
                || seen.contains(key) { continue }
            if Self.visibleLength(texts + [text]) > ProfileBuilder.maxCharacters { break }
            texts.append(text)
            seen.insert(key)
            lines.append("- \(text) <!-- n:\(line.noteID.uuidString) -->")
            added.append(text)
        }

        let body = Self.header + lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try log("Profile rebuilt: \(user.count) yours, \(added.count) from Nissling", Self.loggable(before))
        try write(body, hashes: added.map(Self.hash), dismissed: dismissedIDs.sorted())
    }

    func promptText() -> String {
        guard let file = readFile(limit: Self.readLimit) else { return "" }
        // Secret-looking lines go first, so a later cut can't hide one.
        var seen = Set<String>()  // first occurrence wins, so a pin stays and its Vexi twin goes
        let lines = Self.bullets(in: file, bulletsOnly: false).filter { !SecretFilter.containsSecret($0.text) }
            .filter { seen.insert(Self.normalise($0.text)).inserted }
        var out: [String] = []
        for line in lines {
            var text = line.text
            if Self.visibleLength(out + [text]) > ProfileBuilder.maxCharacters {
                if out.isEmpty {  // one huge line: cut it so the page is not lost
                    text = String(text.prefix(ProfileBuilder.maxCharacters - 2))
                    out.append(text)
                }
                break
            }
            out.append(text)
        }
        return out.map { "- \($0)" }.joined(separator: "\n")
    }

    func restore(_ text: String) throws {
        if fileURL.isSymbolicLink { throw PlantedLinkError() }
        let before = readFile()
        let kept = Set(readState()?.generatedHashes ?? [])
        let now = Set(Self.bullets(in: text).map { Self.hash($0.text) })
        try log("Profile restored", Self.loggable(before))
        try write(text, hashes: Array(kept.intersection(now)), dismissed: readState()?.dismissed ?? [])
    }

    // MARK: Files

    private static let readLimit = 4096

    // With a limit, only the first bytes are read (a cut multi-byte character is dropped).
    private func readFile(limit: Int? = nil) -> String? {
        if fileURL.isSymbolicLink { return nil }
        guard let limit else { return try? String(contentsOf: fileURL, encoding: .utf8) }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: limit) else { return nil }
        while !data.isEmpty, String(data: data, encoding: .utf8) == nil { data.removeLast() }
        return String(decoding: data, as: UTF8.self)
    }

    // What the log keeps of the old page: never a line that looks like a secret. A missing
    // file logs as empty text, so the first build can be undone.
    private static func loggable(_ before: String?) -> String {
        // Only the visible text is checked: the "<!-- n:UUID -->" comment looks like a key token.
        (before ?? "").components(separatedBy: "\n").filter { !SecretFilter.containsSecret(visibleText($0)) }.joined(separator: "\n")
    }

    private static func visibleText(_ line: String) -> String {
        guard let open = line.range(of: "<!--"), line.hasSuffix("-->") else { return line }
        return String(line[..<open.lowerBound])
    }

    private func readState() -> State? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    private func write(_ text: String, hashes: [String], dismissed: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
        try fm.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(State(lastIDs: Self.bullets(in: text).compactMap { $0.noteID?.uuidString }, generatedHashes: hashes, dismissed: dismissed))
        try data.write(to: stateURL, options: .atomic)
    }

    // MARK: Parsing

    /// Bullets from the page. With bulletsOnly false, any line that is not a heading,
    /// blank or HTML comment counts (used on read, for pasted files).
    private static func bullets(in text: String, bulletsOnly: Bool = true) -> [Bullet] {
        var result: [Bullet] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("<!--") { continue }
            if bulletsOnly && !line.hasPrefix("- ") { continue }
            var body = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
            var id: UUID?
            if body.hasSuffix("-->"), let open = body.range(of: "<!--", options: .backwards) {
                let comment = body[open.upperBound...].dropLast(3).trimmingCharacters(in: .whitespaces)
                if comment.hasPrefix("n:") { id = UUID(uuidString: String(comment.dropFirst(2))) }
                body = String(body[..<open.lowerBound])
            }
            body = body.trimmingCharacters(in: .whitespaces)
            if !body.isEmpty { result.append(Bullet(raw: line, text: body, noteID: id)) }
        }
        return result
    }

    /// Length of the visible page: "- text" lines joined by newlines.
    private static func visibleLength(_ texts: [String]) -> Int {
        texts.reduce(0) { $0 + $1.count + 2 } + max(0, texts.count - 1)
    }

    private static func normalise(_ text: String) -> String {
        var key = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A user's "pin:" line and Vexi's line for the same fact must match, so the pin prefix goes.
        if key.hasPrefix("pin:") { key = String(key.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        return key.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.trimmingCharacters(in: .whitespaces).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}
