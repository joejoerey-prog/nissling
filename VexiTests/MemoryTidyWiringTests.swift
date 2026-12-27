import Foundation
import Testing

// Milestone 20b stage 2, step 4: the switch, the export key, the status line and the wake-up loop.
final class MemoryTidyPreferenceTests {
    private var names: [String] = []

    private func suite() -> (UserDefaults, String) {
        let name = "com.joerey.vexi.tests.tidy.\(UUID().uuidString)"
        names.append(name)
        return (UserDefaults(suiteName: name)!, name)
    }

    deinit {
        for n in names { UserDefaults().removePersistentDomain(forName: n) }
        names = []
    }

    @Test func testTidyIsOffByDefaultAndTheSwitchPersists() {
        let (d, _) = suite()
        #expect(!VexiPreferences(defaults: d).isTidyEnabled)
        VexiPreferences(defaults: d).isTidyEnabled = true
        #expect(VexiPreferences(defaults: d).isTidyEnabled)
        #expect(d.bool(forKey: "tidy.enabled"))
    }

    @Test func testTheSwitchTravelsWithSettingsButNoLastRunKeyDoes() throws {
        let (a, an) = suite()
        let (b, _) = suite()
        #expect(!SettingsTransfer.isDenied("tidy.enabled"))
        a.set(true, forKey: "tidy.enabled")
        a.set(Date().timeIntervalSince1970, forKey: "tidy.lastRun")
        _ = SettingsTransfer.apply(try SettingsTransfer.read(SettingsTransfer.export(from: a, domainName: an)), to: b)
        #expect(VexiPreferences(defaults: b).isTidyEnabled)
        #expect(b.object(forKey: "tidy.lastRun") == nil, "the last run stays in .tidy-state.json, never in preferences")
    }
}

@MainActor
final class MemoryTidyStatusLineTests {
    private let utc = TimeZone(identifier: "UTC")!

    @Test func testStatusLineHoldsCountsAndFixedWordsOnly() {
        #expect(MemoryTidyRunner.statusLine(.init(), timeZone: utc) == "No tidy yet · 0 merged · 0 findings")
        var status = MemoryTidyRunner.Status(lastRun: Date(timeIntervalSince1970: 1_800_000_000), merged: 2, findings: 1,
                                             lastStop: .completed)
        #expect(MemoryTidyRunner.statusLine(status, timeZone: utc) == "Last tidy 15/01/2027 08:00 · 2 merged · 1 finding")
        status.lastStop = .callLimit
        #expect(!MemoryTidyRunner.statusLine(status, timeZone: utc).contains("Stopped early"), "a capped run still finished the day's tidy")
        status.lastStop = .onBattery
        #expect(MemoryTidyRunner.statusLine(status, timeZone: utc) == "Last tidy 15/01/2027 08:00 · 2 merged · 1 finding\nStopped early: waiting for mains power.")
    }
}

// The wake-up loop does nothing while the switch is off and runs once it is on.
extension VexiTestMemoryFolder {
@MainActor
final class MemoryTidyLoopTests {
    private var defaults: UserDefaults!
    private let suiteName = "VexiMemoryTidyLoopTests-\(UUID().uuidString)"

    private var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }
    private var vexi: URL { testRoot.appending(path: "Nissling", directoryHint: .isDirectory) }

    init() {
        defaults = UserDefaults(suiteName: suiteName)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: testRoot)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func count(_ folder: String) -> Int {
        let url = vexi.appending(path: "Memories/\(folder)", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasSuffix(".md") }.count
    }

    @Test func testTheLoopDoesNothingWhileTheSwitchIsOffAndRunsOnceItIsOn() async throws {
        let preferences = VexiPreferences(defaults: defaults)
        let memory = MemoryStore(preferences: preferences, arguments: [
            MemoryStore.testFolderArgument, VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
        ])
        for text in ["Likes very strong black tea daily.", "Likes very strong black tea daily!"] {
            #expect(memory.save(.init(text: text, category: .fact, evidence: text, updating: nil, isSensitive: false)) != nil)
        }
        #expect(!preferences.isTidyEnabled)
        // The same closure the app passes: it reads the preference.
        let runner = MemoryTidyRunner(memory: memory, preferences: preferences, client: FakeModelClient(),
                                      isEnabled: { preferences.isTidyEnabled }, isOnBattery: { false }, isAway: { false },
                                      interval: 0.05)
        runner.start()
        try await Task.sleep(for: .milliseconds(500))
        #expect(count("") == 2, "switch off: no merge")
        #expect((try? Data(contentsOf: vexi.appending(path: "Lint.md"))) == nil)
        #expect((try? Data(contentsOf: vexi.appending(path: ".tidy-state.json"))) == nil)
        #expect(runner.status.lastStop == nil)

        preferences.isTidyEnabled = true
        var waited = 0
        while count("") == 2, waited < 100 { try await Task.sleep(for: .milliseconds(50)); waited += 1 }
        runner.stop()
        #expect(count("") == 1, "switch on: the next wake-up tidies")
        #expect(count("Old") == 1)
        #expect(runner.lintURL.flatMap { try? Data(contentsOf: $0) } != nil)
    }
}
}
