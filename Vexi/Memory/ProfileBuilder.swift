import Foundation

// One line of the user's profile, and the note it came from.
struct ProfileLine: Equatable, Sendable {
    let text: String
    let noteID: UUID
}

// Builds a short profile of stable facts from the user's own memory notes. Pure: no model, no I/O.
enum ProfileBuilder {
    static let maxCharacters = 1200

    private static let categories: Set<MemoryNote.Category> = [.fact, .person, .preference]
    private static let marker = " <!-- n:"

    // Newest first. The cap counts only the visible "- text" bullets and their newlines; the source comments are free.
    static func build(from notes: [MemoryNote]) -> [ProfileLine] {
        let usable = notes.filter {
            categories.contains($0.category) && $0.supersededBy == nil
                // Legacy notes with no evidence line pass; blank evidence does not.
                && ($0.evidence.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true)
                && !SecretFilter.containsSecret($0.text)
        }
        let sorted = usable.sorted {
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            if $0.created != $1.created { return $0.created > $1.created }
            return $0.id.uuidString < $1.id.uuidString
        }
        var seen = Set<String>(), lines: [ProfileLine] = [], used = 0
        for note in sorted {
            let key = String(note.text.lowercased().unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || CharacterSet.whitespaces.contains($0)
            }.map(Character.init))
            guard seen.insert(key).inserted else { continue }
            let cost = "- ".count + note.text.count + (lines.isEmpty ? 0 : 1)
            if used + cost > maxCharacters { break }
            used += cost
            lines.append(ProfileLine(text: note.text, noteID: note.id))
        }
        return lines
    }

    static func render(_ lines: [ProfileLine]) -> String {
        lines.map { "- \($0.text)\(marker)\($0.noteID.uuidString) -->" }.joined(separator: "\n")
    }

    // A bullet without a valid comment still parses, with no note id (the user may have edited it).
    static func parse(_ line: String) -> (text: String, noteID: UUID?)? {
        var body = line.trimmingCharacters(in: .whitespaces)
        guard body.hasPrefix("- ") else { return nil }
        body = String(body.dropFirst(2))
        var id: UUID?
        if let r = body.range(of: marker, options: .backwards), body.hasSuffix("-->") {
            let raw = body[r.upperBound...].dropLast(3).trimmingCharacters(in: .whitespaces)
            if let parsed = UUID(uuidString: raw) {
                id = parsed
                body = String(body[..<r.lowerBound])
            }
        }
        let text = body.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (text, id)
    }
}
