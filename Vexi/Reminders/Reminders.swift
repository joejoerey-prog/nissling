import Foundation
import Observation

// Milestone 7c: a reminder the user set in chat. Only the time, the text and an id are kept.
struct Reminder: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var due: Date
    let text: String
}

// The list itself, kept free of timers and files so it can be unit tested.
struct ReminderList: Codable, Equatable, Sendable {
    static let maxCount = 50

    private(set) var items: [Reminder] = []

    // Soonest first.
    var upcoming: [Reminder] { items.sorted { $0.due < $1.due } }

    // The soonest one whose time has come, if any.
    func firstDue(now: Date) -> Reminder? {
        upcoming.first { $0.due <= now }
    }

    // False when the list is full.
    @discardableResult
    mutating func add(_ reminder: Reminder) -> Bool {
        guard items.count < Self.maxCount else { return false }
        items.append(reminder)
        return true
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    mutating func removeAll() {
        items.removeAll()
    }

    mutating func snooze(_ id: UUID, until date: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].due = date
    }
}

// The reminders the user set, saved as a small JSON file in Vexi's container so they
// survive quitting (decision C2), and a check every few seconds for one that's due. The
// due one goes to `onDue`, which shows it only while Vexi is visible (C3); until Done or
// Snooze it stays due and is offered again, so a reminder is never lost by being hidden
// or by Vexi quitting. The diagnostics log never gets the text.
@MainActor
@Observable
final class Reminders {
    static let fastArgument = "--vexi-fast-reminders"

    struct Timing: Equatable, Sendable {
        var tick: Duration
        var snooze: TimeInterval
        // Shown later than this after it was due counts as missed.
        var lateAfter: TimeInterval
        // Delays are divided by this (UI tests: minutes become seconds).
        var delayDivisor: Double

        static let standard = Timing(tick: .seconds(15), snooze: 10 * 60, lateAfter: 120, delayDivisor: 1)
        static let fast = Timing(tick: .seconds(1), snooze: 10, lateAfter: 120, delayDivisor: 60)
    }

    private(set) var list = ReminderList()
    @ObservationIgnored var onDue: ((Reminder, _ late: Bool) -> Void)?
    @ObservationIgnored var note: ((String) -> Void)?
    @ObservationIgnored let timing: Timing
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    // Set at load, before `note` is wired, so it is sent by start().
    @ObservationIgnored private var pendingNote: String?
    // False when a damaged file could not be moved aside, so save() must not write over it.
    @ObservationIgnored private var canSave = true

    init(fileURL: URL?, timing: Timing = .standard) {
        self.fileURL = fileURL
        self.timing = timing
        load()
    }

    // The real file, or none for UI tests, which start empty and keep reminders in memory.
    static func defaultFileURL(arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        guard !arguments.contains(VexiPreferences.testPreferencesArgument),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return AppFolder.url(in: support).appending(path: "reminders.json")
    }

    static func timing(arguments: [String] = ProcessInfo.processInfo.arguments) -> Timing {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(fastArgument) ? .fast : .standard
    }

    var upcoming: [Reminder] { list.upcoming }

    func start() {
        if let line = pendingNote {
            note?(line)
            pendingNote = nil
        }
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.deliver()
                try? await Task.sleep(for: self?.timing.tick ?? .seconds(15))
            }
        }
    }

    // Offers the soonest due reminder now, for example when Vexi is shown again.
    func deliver(now: Date = Date()) {
        guard let reminder = list.firstDue(now: now) else { return }
        onDue?(reminder, now.timeIntervalSince(reminder.due) > timing.lateAfter)
    }

    // From the chat. False when the list is full.
    func add(due: Date, text: String, now: Date = Date()) -> Reminder? {
        let scaled = timing.delayDivisor == 1 ? due : now.addingTimeInterval(due.timeIntervalSince(now) / timing.delayDivisor)
        let reminder = Reminder(id: UUID(), due: scaled, text: text)
        guard list.add(reminder) else {
            note?("Reminder: not set, the list is full.")
            return nil
        }
        save()
        note?("Reminder: set for \(ReminderParser.clock(scaled)).")
        return reminder
    }

    func done(_ id: UUID) {
        list.remove(id)
        save()
        note?("Reminder: done.")
    }

    func snooze(_ id: UUID, now: Date = Date()) {
        list.snooze(id, until: now.addingTimeInterval(timing.snooze))
        save()
        note?("Reminder: snoozed until \(ReminderParser.clock(now.addingTimeInterval(timing.snooze))).")
    }

    func delete(_ id: UUID) {
        list.remove(id)
        save()
        note?("Reminder: deleted.")
    }

    func deleteAll() {
        list.removeAll()
        save()
        note?("Reminders: all deleted.")
    }

    private func load() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(ReminderList.self, from: data) {
            list = saved
            return
        }
        // Damaged: keep the bytes under a new name so the next save() can't overwrite them.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let damaged = fileURL.deletingLastPathComponent()
            .appending(path: "reminders-damaged-\(formatter.string(from: Date())).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: damaged)
            pendingNote = "Reminders: the saved file couldn't be read, so it was moved aside."
        } catch {
            canSave = false
            pendingNote = "Reminders: the saved file couldn't be read or moved, so nothing will be saved over it."
        }
    }

    private func save() {
        guard let fileURL, canSave else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: fileURL, options: .atomic)
        } catch {
            note?("Reminders: couldn't be saved (\(type(of: error))).")
        }
    }
}
