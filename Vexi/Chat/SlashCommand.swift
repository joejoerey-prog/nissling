import Foundation

// Slash commands typed at the start of the chat box (Milestone 11a). Pure: it only reads the
// draft. Anything without a leading "/" is normal chat.
enum SlashCommand {
    struct Entry: Equatable {
        let name: String
        let summary: String
    }

    static let all = [Entry(name: "search", summary: "Find apps and files"),
                      Entry(name: "run", summary: "Run one of your scripts"),
                      Entry(name: "note", summary: "Save a note to Inbox.md"),
                      Entry(name: "ask", summary: "Ask about your Apple Notes"),
                      Entry(name: "mail", summary: "Check your mail now"),
                      Entry(name: "sync", summary: "Fetch new mail (starts Mail if closed)"),
                      Entry(name: "daily", summary: "Write today's daily note"),
                      Entry(name: "summarise", summary: "Summarise what you have open"),
                      Entry(name: "clip", summary: "Save this page to your vault")]

    enum Mode: Equatable {
        // "/" or a start of a command with no space yet, such as "/se" or "/search".
        case menu(String)
        // "/search " and the rest, trimmed; empty until something is typed.
        case search(String)
        // "/run " and the rest, trimmed (Milestone 11c).
        case run(String)
        // "/note " and the rest, trimmed (Milestone 11e).
        case note(String)
        // "/ask " or "/notes " and the rest, trimmed (Milestone 20d): posted as a chat question, not run in the box.
        case notes(String)
        // Exactly "/mail" (any case, trailing spaces allowed): runs the mail check at once (Milestone 14c).
        case mail
        // Exactly "/sync" (any case, trailing spaces allowed): asks an open Mail to fetch new mail.
        case sync
        // Exactly "/daily": writes today's daily note at once (Milestone 20c F1).
        case daily
        // Exactly "/summarise": sends "summarise this" as a chat question.
        case summarise
        // Exactly "/clip": sends "save this page" (Milestone 20c F4).
        case clip
    }

    // "/search" with no space stays a menu, so Enter or Tab fills in "/search " first. "/mail" is the
    // exception: it runs at once, so Enter has nothing to fill in.
    // Anything else after "/" ("/invoice", "/tax return") is a search for it, so a slash
    // draft never reaches the model.
    static func parse(_ draft: String) -> Mode? {
        guard draft.hasPrefix("/") else { return nil }
        let body = draft.dropFirst()
        guard let space = body.firstIndex(of: " ") else {
            let word = String(body).lowercased()
            if word == "mail" { return .mail }
            if word == "sync" { return .sync }
            if word == "daily" { return .daily }
            if word == "clip" { return .clip }
            if word == "summarise" || word == "summerise" || word == "summarize" { return .summarise }
            // "/notes" is not in the menu; Enter fills "/ask " rather than searching files for "notes".
            if word == "notes" { return .menu("ask") }
            return matches(word).isEmpty ? .search(String(body)) : .menu(word)
        }
        let rest = String(body[body.index(after: space)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let word = body[..<space].lowercased()
        if word == "search" { return .search(rest) }
        if word == "run" { return .run(rest) }
        if word == "note" { return .note(rest) }
        if word == "notes" || word == "ask" { return .notes(rest) }
        if word == "mail", rest.isEmpty { return .mail }
        if word == "sync", rest.isEmpty { return .sync }
        if word == "daily", rest.isEmpty { return .daily }
        if word == "clip", rest.isEmpty { return .clip }
        if ["summarise", "summerise", "summarize"].contains(word), rest.isEmpty { return .summarise }
        return .search(String(body).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func matches(_ prefix: String) -> [Entry] {
        all.filter { $0.name.hasPrefix(prefix.lowercased()) }
    }
}
