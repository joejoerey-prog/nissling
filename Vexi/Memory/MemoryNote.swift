import Foundation

// One remembered fact, stored as a Markdown note whose front matter Obsidian shows as
// Properties. The note on disk is the source of truth: the user may edit or delete it.
struct MemoryNote: Equatable, Identifiable, Sendable {
    enum Category: String, CaseIterable, Sendable {
        case preference, fact, project, person, habit, other
    }

    static let noteType = "vexi-memory"
    static let maxTextLength = 200

    let id: UUID
    var text: String
    var category: Category
    let created: Date
    var updated: Date
    var source: String
    // The user's exact words behind the fact, and the note that replaced this one.
    var evidence: String?
    var supersededBy: UUID?

    init(id: UUID = UUID(), text: String, category: Category, created: Date = .now,
         updated: Date? = nil, source: String, evidence: String? = nil, supersededBy: UUID? = nil) {
        // Whole seconds, as the note's ISO 8601 dates store, so a note reads back unchanged.
        let created = Date(timeIntervalSince1970: created.timeIntervalSince1970.rounded(.down))
        self.id = id
        self.text = text
        self.category = category
        self.created = created
        self.updated = updated.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) } ?? created
        self.source = source
        self.evidence = evidence
        self.supersededBy = supersededBy
    }

    // For example "chat on 21 October 2026".
    static func source(for date: Date) -> String {
        "chat on " + date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_GB")))
    }

    func markdown() -> String {
        // Written only when set, so a note without them is unchanged on disk.
        var extra = ""
        if let evidence {
            let flat = evidence.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .components(separatedBy: .newlines).joined(separator: " ")
            extra += "evidence: \"\(flat)\"\n"
        }
        if let supersededBy { extra += "superseded_by: \(supersededBy.uuidString)\n" }
        return """
        ---
        type: \(Self.noteType)
        id: \(id.uuidString)
        category: \(category.rawValue)
        created: \(created.formatted(.iso8601))
        updated: \(updated.formatted(.iso8601))
        source: \(source)
        \(extra)---
        \(text)

        """
    }

    // Undoes the escaping of `evidence`: a backslash makes the next character literal.
    private static func unescape(_ value: String) -> String {
        var out = "", escaped = false
        for ch in value {
            if escaped || ch != "\\" { out.append(ch); escaped = false } else { escaped = true }
        }
        return out
    }

    // Reads a note, tolerating the user's edits. Anything that isn't a Vexi memory
    // (no front matter, another type, no valid id, or an empty body) is ignored.
    static func parse(_ markdown: String) -> MemoryNote? {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return nil }

        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            fields[key] = value
        }
        guard fields["type"] == noteType,
              let idText = fields["id"], let id = UUID(uuidString: idText) else { return nil }

        let text = lines[(end + 1)...]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !text.isEmpty else { return nil }

        let created = fields["created"].flatMap(parseDate) ?? Date(timeIntervalSince1970: 0)
        return MemoryNote(
            id: id,
            text: text,
            category: Category(rawValue: fields["category"]?.lowercased() ?? "") ?? .other,
            created: created,
            updated: fields["updated"].flatMap(parseDate) ?? created,
            source: fields["source"] ?? "",
            evidence: fields["evidence"].map(unescape),
            supersededBy: fields["superseded_by"].flatMap { UUID(uuidString: $0) }
        )
    }

    private static func parseDate(_ text: String) -> Date? {
        try? Date(text, strategy: .iso8601)
    }

    // A readable file name from the fact, made unique against existing names (compared
    // without case, as the Mac's file system does).
    static func fileName(for text: String, existing: Set<String>) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")
            .union(.newlines)
            .union(.controlCharacters)
        let space: Unicode.Scalar = " "
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.map { forbidden.contains($0) ? space : $0 }))
        var title = cleaned.split(separator: " ").joined(separator: " ")
        title = String(title.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if title.isEmpty { title = "Memory" }

        let taken = Set(existing.map { $0.lowercased() })
        var name = title + ".md"
        var number = 2
        while taken.contains(name.lowercased()) {
            name = "\(title) \(number).md"
            number += 1
        }
        return name
    }
}
