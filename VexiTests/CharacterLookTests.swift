import Foundation
import Testing

// Nested under VexiTestDefaultsDomain (see VexiPreferencesTests.swift): two tests use the shared
// VexiPreferences.testSuiteName defaults domain, which VexiPreferencesTests also uses.
extension VexiTestDefaultsDomain {
final class CharacterLookTests {
    private var teardownBlocks: [() -> Void] = []

    private func addTeardownBlock(_ block: @escaping () -> Void) { teardownBlocks.append(block) }

    deinit { teardownBlocks.forEach { $0() } }

    private func makeDefaults() -> UserDefaults {
        let name = "com.joerey.vexi.look-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    @Test func testTheEggIsTheDefault() {
        #expect(CharacterLook.defaultLook == .egg)
        #expect(VexiPreferences(defaults: makeDefaults()).characterLook == .egg)
    }

    @Test func testAnUnknownStoredValueIsTheEgg() {
        let defaults = makeDefaults()
        defaults.set("platypus", forKey: "companion.look")
        #expect(VexiPreferences(defaults: defaults).characterLook == .egg)
    }

    @Test func testTheLookIsStoredAndRead() {
        let preferences = VexiPreferences(defaults: makeDefaults())
        preferences.characterLook = .dachshund
        #expect(preferences.characterLook == .dachshund)
        preferences.characterLook = .cat
        #expect(preferences.characterLook == .cat)
        preferences.characterLook = .egg
        #expect(preferences.characterLook == .egg)
    }

    @Test func testTheLaunchArgumentNeedsAValidLook() {
        #expect(CharacterLook.requested(in: ["Nissling", "--vexi-look", "dachshund"]) == .dachshund)
        #expect(CharacterLook.requested(in: ["Nissling", "--vexi-look", "cat"]) == .cat)
        #expect(CharacterLook.requested(in: ["Nissling", "--vexi-look", "platypus"]) == nil)
        #expect(CharacterLook.requested(in: ["Nissling", "--vexi-look"]) == nil)
        #expect(CharacterLook.requested(in: ["Nissling"]) == nil)
    }

    @Test func testTheLaunchArgumentChangesOnlyTheIsolatedTestSuite() {
        let real = UserDefaults.standard.string(forKey: "companion.look")
        // Without the test argument the request is ignored and the real defaults are not touched.
        let ordinary = VexiPreferences.forLaunch(arguments: ["Nissling", "--vexi-look", "dachshund"])
        #expect(UserDefaults.standard.string(forKey: "companion.look") == real)
        #expect(ordinary.characterLook.rawValue == (real.flatMap(CharacterLook.init(rawValue:))?.rawValue ?? "egg"))
        // With it, the isolated suite takes the look.
        let isolated = VexiPreferences.forLaunch(arguments: [
            "Nissling", VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
            "--vexi-look", "dachshund",
        ])
        #expect(isolated.characterLook == .dachshund)
        let cat = VexiPreferences.forLaunch(arguments: [
            "Nissling", VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
            "--vexi-look", "cat",
        ])
        #expect(cat.characterLook == .cat)
        #expect(UserDefaults.standard.string(forKey: "companion.look") == real)
        UserDefaults(suiteName: VexiPreferences.testSuiteName)?.removePersistentDomain(forName: VexiPreferences.testSuiteName)
    }

    // MARK: Milestone 21d, first-run look choice

    private func check(_ defaults: UserDefaults, name: String) -> (VexiPreferences, Bool) {
        let preferences = VexiPreferences(defaults: defaults, domainName: name)
        return (preferences, preferences.beginLaunchLookCheck(isTestLaunch: false, firstRunRequested: false))
    }

    private func makeSuite() -> (UserDefaults, String) {
        let name = "com.joerey.vexi.look-tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func testInitDoesNotCreateTheDomainAndEmptyPreferencesPrompt() {
        let (defaults, name) = makeSuite()
        _ = VexiPreferences(defaults: defaults, domainName: name)
        #expect((defaults.persistentDomain(forName: name) ?? [:]).isEmpty)
        let (_, prompt) = check(defaults, name: name)
        #expect(prompt)
        #expect((defaults.object(forKey: "companion.lookChosen") as? Bool) == false)
    }

    @Test func testExistingPreferencesNeverPrompt() {
        let (defaults, name) = makeSuite()
        defaults.set(0.85, forKey: "companion.opacity")
        let (preferences, prompt) = check(defaults, name: name)
        #expect(!prompt)
        #expect(preferences.characterLook == .egg)
        #expect(defaults.object(forKey: "companion.lookChosen") == nil)
    }

    @Test func testAPendingChoiceAsksAgainAndATrueMarkerDoesNot() {
        let (defaults, name) = makeSuite()
        #expect(check(defaults, name: name).1)
        #expect(check(defaults, name: name).1)
        defaults.set(true, forKey: "companion.lookChosen")
        #expect(!check(defaults, name: name).1)
    }

    @Test func testChoosingALookSavesItAndStopsThePrompt() {
        let (defaults, name) = makeSuite()
        let (preferences, prompt) = check(defaults, name: name)
        #expect(prompt)
        preferences.chooseLook(.cat)
        #expect(preferences.characterLook == .cat)
        #expect((defaults.object(forKey: "companion.lookChosen") as? Bool) == true)
        #expect(!check(defaults, name: name).1)
    }

    @Test func testTheMarkerIsNotExported() throws {
        let (defaults, name) = makeSuite()
        defaults.set(true, forKey: "companion.lookChosen")
        #expect(SettingsTransfer.isDenied("companion.lookChosen"))
        let raw = try PropertyListSerialization.propertyList(
            from: SettingsTransfer.export(from: defaults, domainName: name), options: [], format: nil) as? [String: Any]
        #expect((raw?["companion.lookChosen"]) == nil)
    }

    @Test func testTestLaunchesPromptOnlyWithTheFirstRunArgument() {
        let base = ["Nissling", VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument]
        #expect(!VexiPreferences.forLaunch(arguments: base).needsFirstRunLookChoice)
        #expect(VexiPreferences.forLaunch(arguments: base + [VexiPreferences.firstRunArgument]).needsFirstRunLookChoice)
        // A look argument does not turn a reset suite into an existing user.
        #expect(VexiPreferences.forLaunch(
            arguments: base + [VexiPreferences.firstRunArgument, "--vexi-look", "cat"]).needsFirstRunLookChoice)
        // Existing user: no reset, suite has settings and no marker.
        let suite = UserDefaults(suiteName: VexiPreferences.testSuiteName)!
        suite.removePersistentDomain(forName: VexiPreferences.testSuiteName)
        suite.set(0.85, forKey: "companion.opacity")
        let existing = ["Nissling", VexiPreferences.testPreferencesArgument, VexiPreferences.firstRunArgument]
        #expect(!VexiPreferences.forLaunch(arguments: existing).needsFirstRunLookChoice)
        UserDefaults(suiteName: VexiPreferences.testSuiteName)?.removePersistentDomain(forName: VexiPreferences.testSuiteName)
    }
}
}
