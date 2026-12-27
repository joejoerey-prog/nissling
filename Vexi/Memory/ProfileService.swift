import Foundation

// Ties the profile page (Vexi/Profile.md) to the memory vault and the chat prompt.
// Local only: no timers, no model calls, no network. The text it returns goes to local
// chat prompts only; ChatSession's cloud prompt has no way to ask for it.
@MainActor
final class ProfileService {
    private let memory: MemoryStore
    private let preferences: VexiPreferences

    init(memory: MemoryStore, preferences: VexiPreferences) {
        self.memory = memory
        self.preferences = preferences
    }

    private var vexiFolder: URL? {
        memory.folder.map { AppFolder.url(in: $0) }
    }

    // The profile page, for Settings to open. Nil while there is no memory folder.
    var fileURL: URL? { vexiFolder?.appending(path: "Profile.md") }

    private var logURL: URL? { vexiFolder?.appending(path: "Log.md") }

    // True when the log holds a profile change that can be undone.
    var canUndo: Bool { logURL.flatMap { MemoryLog(fileURL: $0).lastEntryWithBefore() } != nil }

    private var store: ProfileStore? {
        guard let folder = vexiFolder, let logURL else { return nil }
        let log = MemoryLog(fileURL: logURL)
        return ProfileStore(
            fileURL: folder.appending(path: "Profile.md"),
            stateURL: folder.appending(path: ".profile-state.json"),
            log: { summary, before in try log.append(summary: summary, before: before) })
    }

    func rebuild() throws {
        try store?.rebuild(with: ProfileBuilder.build(from: memory.notes))
    }

    func undoLast() throws {
        guard let store, let logURL,
              let before = MemoryLog(fileURL: logURL).lastEntryWithBefore()?.before
        else { return }
        try store.restore(before)
    }

    // Empty unless the switch is on, memory is active and its folder is reachable.
    // The store drops secret-looking lines.
    func promptText() -> String {
        guard preferences.isProfileEnabled, memory.isActive, let store else { return "" }
        return store.promptText()
    }
}
