import EventKit
import Foundation

// The Mac's calendars through EventKit, including a Google account added under System
// Settings → Internet Accounts. Each call makes its own event store off the main thread,
// so EventKit's callbacks never land on a main-actor closure. Only the scope's fields are
// copied out; notes, attendees, locations and links are never read.
struct EventKitCalendarSource: CalendarSource {
    func ensureAccess() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return true
        case .notDetermined:
            // macOS shows its prompt once; the answer arrives off the main thread.
            return await Self.requestAccess()
        default:
            return false
        }
    }

    func events(from start: Date, to end: Date) async throws -> [CalendarItem] {
        try await Task.detached {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw CalendarMailError.calendarDenied }
            let store = EKEventStore()
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            return store.events(matching: predicate).map { event in
                CalendarItem(title: event.title ?? "", start: event.startDate, end: event.endDate,
                             isAllDay: event.isAllDay, calendarName: event.calendar?.title ?? "")
            }
        }.value
    }

    func writableCalendars() async throws -> CalendarList {
        try await Task.detached {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw CalendarMailError.calendarDenied }
            let store = EKEventStore()
            return Self.list(in: store)
        }.value
    }

    // Writes one new event, only after the user said yes. Never edits, moves or deletes.
    func save(_ draft: EventDraft) async throws -> CalendarChoice {
        try await Task.detached {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw CalendarMailError.calendarDenied }
            let store = EKEventStore()
            let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
            let wanted = draft.calendar?.id ?? store.defaultCalendarForNewEvents?.calendarIdentifier
            guard let target = writable.first(where: { $0.calendarIdentifier == wanted }) else {
                throw CalendarMailError.noCalendar
            }
            let event = EKEvent(eventStore: store)
            event.title = draft.title
            event.startDate = draft.start
            event.endDate = draft.end
            event.calendar = target
            event.location = draft.location
            event.notes = draft.note
            do {
                try store.save(event, span: .thisEvent, commit: true)
            } catch {
                throw CalendarMailError.saveFailed(error.localizedDescription)
            }
            return Self.choice(target)
        }.value
    }

    nonisolated private static func requestAccess() async -> Bool {
        let store = EKEventStore()
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    nonisolated private static func list(in store: EKEventStore) -> CalendarList {
        let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
        return CalendarList(calendars: writable.map(choice), defaultID: store.defaultCalendarForNewEvents?.calendarIdentifier)
    }

    nonisolated private static func choice(_ calendar: EKCalendar) -> CalendarChoice {
        CalendarChoice(id: calendar.calendarIdentifier, name: calendar.title, account: calendar.source?.title ?? "")
    }
}
