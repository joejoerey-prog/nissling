import Foundation

// Calendar and mail, answered in chat only (scope: Documentation/CalendarAndMailScope.md).
// Vexi reads the Mac's own calendars through EventKit and the inbox through Mail's
// AppleScript dictionary. Nothing goes over the network, to a cloud model, to memory or
// to the history. The only write is a new calendar event the user confirmed in chat.
// Message text is read only for mail triage (Milestone 14b), for the local model only.

// One calendar event, with only the fields the scope allows: no notes, attendees,
// locations or meeting links.
struct CalendarItem: Equatable, Sendable {
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarName: String
}

// A calendar Vexi may add events to. The id tells apart two calendars with one name.
struct CalendarChoice: Equatable, Sendable {
    let id: String
    let name: String
    // The account it belongs to ("iCloud", "Google"), shown only when two names clash.
    let account: String
}

// The writable calendars and the one macOS uses for new events.
struct CalendarList: Equatable, Sendable {
    let calendars: [CalendarChoice]
    let defaultID: String?

    var defaultCalendar: CalendarChoice? { calendars.first { $0.id == defaultID } }

    // The calendar the user named: an exact name first, then a single partial match.
    func named(_ name: String) -> CalendarChoice? {
        let wanted = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return nil }
        if let exact = calendars.first(where: { $0.name.lowercased() == wanted }) { return exact }
        let partial = calendars.filter { $0.name.lowercased().contains(wanted) }
        return partial.count == 1 ? partial[0] : nil
    }

    // "Work", or "Work (Google)" when another calendar has the same name.
    func label(for choice: CalendarChoice) -> String {
        let clashes = calendars.filter { $0.name.caseInsensitiveCompare(choice.name) == .orderedSame }.count > 1
        return clashes && !choice.account.isEmpty ? "\(choice.name) (\(choice.account))" : choice.name
    }
}

// One inbox message header: sender, subject, date and read state. The body lives in MailBody.
struct MailItem: Equatable, Sendable {
    let senderName: String
    let senderAddress: String
    let subject: String
    let date: Date
    let isRead: Bool

    // Mail gives the sender as "Sam Jones <sam@example.com>" or just the address.
    static func splitSender(_ sender: String) -> (name: String, address: String) {
        let trimmed = sender.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close else {
            return (trimmed, trimmed)
        }
        let address = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        var name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
        return (name.isEmpty ? address : name, address)
    }
}

// A new event the user asked for. Nothing is saved until they confirm the draft.
struct EventDraft: Equatable, Sendable {
    static let defaultDuration: TimeInterval = 3600

    var title: String
    var start: Date
    var duration: TimeInterval = defaultDuration
    // The chosen calendar; nil means the default one.
    var calendar: CalendarChoice?
    var usesDefaultCalendar: Bool { calendar == nil }
    // Only when the user gives them.
    var location: String?
    var note: String?

    var end: Date { start.addingTimeInterval(duration) }
}

// An unread message with its text, read only for triage and only for the local model.
// Never attachments.
struct MailBody: Equatable, Sendable {
    let item: MailItem
    let body: String
    // A newsletter or automated message, when the source can tell.
    var isBulk: Bool = false
    // The Message-ID without brackets (as Mail's `message id`), for drafts and flags. "" when unknown.
    var messageID: String = ""
}

// One inbox message's place, date and read state, read before anything heavier.
struct MailEntry: Equatable, Sendable {
    let index: Int
    let date: Date
    let isRead: Bool

    // Newest first (a tie keeps the lower position), optionally unread only, at most `limit`.
    static func newest(_ entries: [MailEntry], limit: Int, unreadOnly: Bool) -> [MailEntry] {
        let pool = unreadOnly ? entries.filter { !$0.isRead } : entries
        let sorted = pool.sorted { $0.date != $1.date ? $0.date > $1.date : $0.index < $1.index }
        return Array(sorted.prefix(max(0, limit)))
    }
}

enum CalendarMailError: Error, Equatable, Sendable {
    case calendarDenied
    case noCalendar
    case saveFailed(String)
    case mailRefused
    case mailNotRunning
    case mailTimedOut
    case mailFailed(Int)
    // Mail's own files could not be read, and Mail is closed so it could not be asked.
    case mailFilesNoAccess
    case mailFilesChanged
    // The message a draft or flag was for is no longer in any mailbox.
    case mailMessageNotFound
}

// The Mac's calendars. The app uses EventKit; UI and unit tests use the fake.
protocol CalendarSource: Sendable {
    // Asks macOS for full access the first time; false when it's refused.
    func ensureAccess() async -> Bool
    func events(from start: Date, to end: Date) async throws -> [CalendarItem]
    func writableCalendars() async throws -> CalendarList
    // Saves a confirmed draft and returns the calendar it went to.
    func save(_ draft: EventDraft) async throws -> CalendarChoice
}

// The inbox. The app uses Mail; UI and unit tests use the fake.
protocol MailSource: Sendable {
    // The newest `limit` inbox messages across all accounts, in any order.
    func recentMessages(limit: Int) async throws -> [MailItem]
    // The newest `limit` unread messages across all accounts, with their text, newest first.
    func unreadMessages(limit: Int) async throws -> [MailBody]
    // The newest of the newest MailQuery.scanLimit inbox messages, read or not, with its text, from a sender when one is
    // named. For "summarise the latest mail" only.
    func newestMessage(from sender: String?) async throws -> MailBody?
    // When Mail last wrote its data, for sources that read Mail's files while it is closed.
    func lastSynced() async -> Date?
}

extension MailSource {
    func lastSynced() async -> Date? { nil }
}
