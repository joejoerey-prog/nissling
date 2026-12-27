import Foundation
import Testing

// The migration copies from a made-up old container in a temporary folder, never the real one.
final class OldContainerMigrationTests {
    private var home: URL!
    private var defaults: UserDefaults!
    private let suite = "OldContainerMigrationTests"

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    deinit {
        // Restore access first, in case a test made the old container unreadable.
        let old = home.appending(path: "Library/Containers/com.joerey.vexi/Data")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }

    private func makeOldContainer() throws -> URL {
        let data = home.appending(path: "Library/Containers/com.joerey.vexi/Data", directoryHint: .isDirectory)
        let prefs = data.appending(path: "Library/Preferences", directoryHint: .isDirectory)
        let support = data.appending(path: "Library/Application Support/Nissling", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: prefs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let saved: [String: Any] = ["cloud.caps": 5, "lastSeen": "old"]
        let plist = try PropertyListSerialization.data(fromPropertyList: saved, format: .xml, options: 0)
        try plist.write(to: prefs.appending(path: "com.joerey.vexi.plist"))
        try Data("reminder".utf8).write(to: support.appending(path: "reminders.json"))
        return data
    }

    @Test func testCopiesMissingSettingsAndFilesAndKeepsWhatIsThere() throws {
        _ = try makeOldContainer()
        defaults.set("new", forKey: "lastSeen")

        #expect(OldContainerMigration.run(home: home, defaults: defaults) == .done)

        #expect(defaults.integer(forKey: "cloud.caps") == 5, "A missing setting is copied")
        #expect(defaults.string(forKey: "lastSeen") == "new", "A setting already present is kept")
        let copied = home.appending(path: "Library/Application Support/Nissling/reminders.json")
        #expect(try String(contentsOf: copied, encoding: .utf8) == "reminder")
        #expect(defaults.bool(forKey: OldContainerMigration.doneKey))
    }

    @Test func testANewInstallWithNoOldContainerSavesNothing() {
        #expect(OldContainerMigration.run(home: home, defaults: defaults) == .done)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true, "A new install must keep empty settings")
    }

    @Test func testRunsOnlyOnce() throws {
        _ = try makeOldContainer()
        _ = OldContainerMigration.run(home: home, defaults: defaults)
        let copied = home.appending(path: "Library/Application Support/Nissling/reminders.json")
        try FileManager.default.removeItem(at: copied)

        _ = OldContainerMigration.run(home: home, defaults: defaults)

        #expect(!FileManager.default.fileExists(atPath: copied.path), "A finished migration does not run again")
    }

    @Test func testNoOldContainerIsDone() {
        #expect(OldContainerMigration.run(home: home, defaults: defaults) == .done)
    }

    @Test func testUnreadableOldContainerIsBlockedAndTriedAgain() throws {
        let data = try makeOldContainer()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: data.path)

        #expect(OldContainerMigration.run(home: home, defaults: defaults) == .blocked)
        #expect(!defaults.bool(forKey: OldContainerMigration.doneKey), "Nothing is marked done when it failed")
    }
}
