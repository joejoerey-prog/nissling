import Foundation
import Testing

// Parent suite for every test that uses the shared VexiTestMemory folder in Application Support
// (MemoryStore's test mode has a fixed folder). .serialized runs everything nested here one test
// at a time, so these suites cannot race on that folder even when tests run in parallel.
@Suite(.serialized)
enum VexiTestMemoryFolder {}

extension VexiTestMemoryFolder {
@MainActor
final class MemoryStoreTests {
    private let defaults: UserDefaults
    private let suiteName = "VexiMemoryStoreTests-\(UUID().uuidString)"

    // The store's test mode uses a folder inside Application Support, so tests find it there.
    private nonisolated var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
        try? FileManager.default.removeItem(at: testRoot)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func makeStore() -> MemoryStore {
        MemoryStore(preferences: VexiPreferences(defaults: defaults), arguments: [
            MemoryStore.testFolderArgument,
            VexiPreferences.testPreferencesArgument,
            VexiPreferences.resetPreferencesArgument,
        ])
    }

    private func candidate(_ text: String) -> MemoryExtractor.Candidate {
        MemoryExtractor.Candidate(text: text, category: .preference, evidence: text, updating: nil, isSensitive: false)
    }

    @Test func testReadFailureWithFolderStillThereKeepsMemoryOnAndRecovers() throws {
        let store = makeStore()
        #expect(store.save(candidate("Prefers tea.")) != nil)
        #expect(store.notes.count == 1)

        // Memories becomes a file: load() throws, but the chosen folder is still reachable.
        let memories = testRoot.appending(path: "Nissling/Memories", directoryHint: .isDirectory)
        let parked = testRoot.appending(path: "Nissling/Memories-parked", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: memories, to: parked)
        try Data("sync placeholder".utf8).write(to: memories)

        _ = store.relevant(to: "tea")
        #expect(store.isActive)
        #expect(store.notes.count == 1)
        #expect(store.problem == MemoryStore.readFailedMessage)

        try FileManager.default.removeItem(at: memories)
        try FileManager.default.moveItem(at: parked, to: memories)

        _ = store.relevant(to: "tea")
        #expect(store.isActive)
        #expect(store.notes.count == 1)
        #expect(store.problem == nil)
    }

    @Test func testMissingFolderStillSwitchesMemoryOff() throws {
        let store = makeStore()
        #expect(store.save(candidate("Prefers tea.")) != nil)
        try FileManager.default.removeItem(at: testRoot)

        _ = store.relevant(to: "tea")
        #expect(!store.isActive)
        #expect(store.notes.isEmpty)
        #expect(store.problem == MemoryStore.missingFolderMessage)
    }

    @Test func testLearningShowsOffWithNoFolderAndKeepsTheStoredChoice() {
        let preferences = VexiPreferences(defaults: defaults)
        let store = MemoryStore(preferences: preferences, arguments: [])
        #expect(!store.isActive)
        #expect(store.isLearningEnabled)
        #expect(!store.isLearningActive)
        #expect(preferences.isLearningEnabled)
    }

    @Test func testLearningFollowsTheStoredChoiceWithAFolder() {
        let store = makeStore()
        #expect(store.isActive)
        #expect(store.isLearningActive)
        store.isLearningEnabled = false
        #expect(!store.isLearningActive)
        #expect(!VexiPreferences(defaults: defaults).isLearningEnabled)
    }
}
}
