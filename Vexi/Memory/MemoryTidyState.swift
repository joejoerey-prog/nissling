import Foundation

// Milestone 20b stage 2, step 2: what the daily tidy remembers between runs, and the two files
// it writes. No model call and no timer here. The state is `Vexi/.tidy-state.json` (next to
// `.profile-state.json`); the list for the user is `Vexi/Lint.md`. Neither holds anything but
// note ids, dates and finding types: no note text.
struct MemoryTidyState: Codable, Equatable, Sendable {
    // A finding kept until the user settles it. The stamps are the notes' updated times when it
    // was found, so it drops off the list as soon as a note is edited, merged or removed.
    struct StoredFinding: Codable, Equatable, Sendable {
        let type: String
        let ids: [UUID]
        let stamps: [Int]
        let found: Date

        var findingType: MemoryTidy.FindingType? { MemoryTidy.FindingType(rawValue: type) }
    }

    var lastRun: Date?
    // Keys from `MemoryTidy.Pair.key`: both note ids with their updated stamps.
    var judgedPairs: Set<String> = []
    var openFindings: [StoredFinding] = []

    // MARK: Judged pairs

    func isJudged(_ pair: MemoryTidy.Pair) -> Bool { judgedPairs.contains(pair.key) }

    mutating func markJudged(_ pair: MemoryTidy.Pair) { judgedPairs.insert(pair.key) }

    // MARK: Findings

    private static func stamp(_ note: MemoryNote) -> Int { Int(note.updated.timeIntervalSince1970) }

    // Records a finding against the current notes. The same type on the same notes is kept once,
    // with its first date. False when a note is not among `notes`.
    @discardableResult
    mutating func add(_ finding: MemoryTidy.Finding, notes: [MemoryNote], found: Date) -> Bool {
        let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = finding.ids.compactMap { byID[$0] }
        guard !current.isEmpty, current.count == finding.ids.count else { return false }
        let stored = StoredFinding(type: finding.type.rawValue, ids: finding.ids, stamps: current.map(Self.stamp),
                                   found: Date(timeIntervalSince1970: found.timeIntervalSince1970.rounded(.down)))
        let same = { (other: StoredFinding) in other.type == stored.type && Set(other.ids) == Set(stored.ids) }
        if let index = openFindings.firstIndex(where: same) {
            // Same notes, same type: keep the first date, but follow an edit to the stamps.
            if openFindings[index].stamps != stored.stamps {
                openFindings[index] = StoredFinding(type: stored.type, ids: stored.ids, stamps: stored.stamps,
                                                    found: openFindings[index].found)
            }
        } else {
            openFindings.append(stored)
        }
        return true
    }

    // Drops what no longer holds: a note that is gone, replaced or edited since, a thin-note finding
    // for a note that is not thin under the rule as it is now, and judged-pair keys that name a note
    // in an older state. Runs before `Lint.md` is written, so the file
    // never lists a finding the user has already settled.
    mutating func revalidate(notes: [MemoryNote]) {
        let live = Dictionary(notes.filter { $0.supersededBy == nil }.map { ($0.id, Self.stamp($0)) },
                              uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        openFindings.removeAll { finding in
            guard finding.findingType != nil, finding.ids.count == finding.stamps.count else { return true }
            if zip(finding.ids, finding.stamps).contains(where: { live[$0] != $1 }) { return true }
            // The thin rule can change (it did on 28/11/2026), so a stored thin finding is checked again.
            return finding.findingType == .thinNote && !(finding.ids.compactMap { byID[$0] }.contains(where: MemoryTidy.isThin))
        }
        let liveParts = Set(live.map { "\($0.key.uuidString)@\($0.value)" })
        judgedPairs = judgedPairs.filter { $0.split(separator: "|").allSatisfy { liveParts.contains(String($0)) } }
    }

    // The text of `Lint.md`: newest findings first, one line each. A finding whose file name is
    // not known is left out rather than guessed.
    func lintDocument(fileNames: [UUID: String], timeZone: TimeZone = .current) -> String {
        let ordered = openFindings.sorted {
            if $0.found != $1.found { return $0.found > $1.found }
            let first = $0.type + $0.ids.map(\.uuidString).joined(separator: "|")
            let second = $1.type + $1.ids.map(\.uuidString).joined(separator: "|")
            return first < second
        }
        let lines = ordered.compactMap { stored -> String? in
            guard let type = stored.findingType else { return nil }
            return MemoryTidy.lintLine(MemoryTidy.Finding(type: type, ids: stored.ids), date: stored.found,
                                       fileNames: fileNames, timeZone: timeZone)
        }
        return MemoryTidy.lintDocument(lines: lines)
    }
}

// Reads and writes the two files inside the memory folder's `Vexi` folder. With no folder it
// does nothing: nothing is written about memory that is switched off or unreachable.
struct MemoryTidyStateStore: Sendable {
    let vexiFolder: URL?

    var stateURL: URL? { vexiFolder?.appending(path: ".tidy-state.json") }
    var lintURL: URL? { vexiFolder?.appending(path: "Lint.md") }

    // A missing or unreadable file reads as a fresh state, so a damaged file costs one extra check.
    func load() -> MemoryTidyState {
        guard let stateURL, let data = try? Data(contentsOf: stateURL) else { return MemoryTidyState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(MemoryTidyState.self, from: data)) ?? MemoryTidyState()
    }

    @discardableResult
    func save(_ state: MemoryTidyState) throws -> Bool {
        guard let stateURL else { return false }
        try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
        return true
    }

    // Replaces `Lint.md` whole, atomically. Vexi owns this file; the header line says so.
    @discardableResult
    func writeLint(_ document: String) throws -> Bool {
        guard let lintURL else { return false }
        try FileManager.default.createDirectory(at: lintURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try document.write(to: lintURL, atomically: true, encoding: .utf8)
        return true
    }
}
