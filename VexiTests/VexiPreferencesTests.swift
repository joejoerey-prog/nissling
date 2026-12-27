import CoreGraphics
import Foundation
import Testing

// Parent suite for every test that uses the shared VexiPreferences.testSuiteName defaults domain
// (VexiPreferencesTests and CharacterLookTests). .serialized only orders tests inside one suite
// tree, so nesting both suites here is what stops them racing on that domain.
@Suite(.serialized)
enum VexiTestDefaultsDomain {}

extension VexiTestDefaultsDomain {
final class VexiPreferencesTests {
    private var suiteName = ""
    private var defaults: UserDefaults!

    init() {
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    @Test func testDefaultsForFirstLaunch() {
        let preferences = VexiPreferences(defaults: defaults)
        #expect(preferences.position == nil)
        #expect(preferences.opacity == 1.0)
        #expect(!preferences.isClickThroughEnabled)
        #expect(!preferences.isHidden)
        #expect(!preferences.isAnimationPaused)
        #expect(preferences.isWanderEnabled, "Wander is on by default (Milestone 3b, L1)")
        #expect(!preferences.isWeatherEnabled, "The weather is off until switched on (Milestone 10a)")
        #expect(preferences.weatherPlace == nil)
        #expect(preferences.selectedModel == nil)
        #expect(preferences.isPersonalityEnabled, "Personality is on by default")
        #expect(preferences.memoryFolderBookmark == nil, "Memory is off until a folder is chosen")
        #expect(preferences.isLearningEnabled)
        #expect(!preferences.isAwarenessEnabled, "Watching is off until the user turns it on")
        #expect(preferences.exclusions == ExclusionList())
        #expect(!preferences.isWindowTitlesEnabled, "Window titles are off until the user turns them on")
        #expect(!preferences.areCommentsEnabled, "Comments are off until the user turns them on")
        #expect(preferences.commentFrequency == .often, "Often once comments are switched on")
    }

    @Test func testAwarenessSettingsPersist() {
        let first = VexiPreferences(defaults: defaults)
        first.isAwarenessEnabled = true
        var exclusions = ExclusionList()
        exclusions.add("com.example.bank")
        exclusions.remove("com.apple.systempreferences")
        exclusions.addTitleWord("Big Bank")
        exclusions.addDomain("natwest.com")
        first.exclusions = exclusions
        first.isWindowTitlesEnabled = true
        first.areCommentsEnabled = true
        first.commentFrequency = .rare
        let second = VexiPreferences(defaults: defaults)
        #expect(second.isAwarenessEnabled)
        #expect(second.exclusions == exclusions)
        #expect(second.exclusions.isExcluded("com.example.bank"))
        #expect(!second.exclusions.isExcluded("com.apple.systempreferences"))
        #expect(second.exclusions.isExcluded(title: "Big Bank – Sign in"))
        #expect(second.exclusions.domains == ["natwest.com"])
        #expect(second.isWindowTitlesEnabled)
        #expect(second.areCommentsEnabled)
        #expect(second.commentFrequency == .rare)
    }

    @Test func testValuesPersistAcrossInstances() {
        let first = VexiPreferences(defaults: defaults)
        first.position = CGPoint(x: 123.5, y: 456)
        first.opacity = 0.55
        first.isClickThroughEnabled = true
        first.isHidden = true
        first.isAnimationPaused = true
        first.selectedModel = "llama3.2:latest"
        first.isPersonalityEnabled = false
        first.memoryFolderBookmark = Data([1, 2, 3])
        first.isLearningEnabled = false

        let second = VexiPreferences(defaults: defaults)
        #expect(second.position == CGPoint(x: 123.5, y: 456))
        #expect(second.opacity == 0.55)
        #expect(second.isClickThroughEnabled)
        #expect(second.isHidden)
        #expect(second.isAnimationPaused)
        #expect(second.selectedModel == "llama3.2:latest")
        #expect(!second.isPersonalityEnabled)
        #expect(second.memoryFolderBookmark == Data([1, 2, 3]))
        #expect(!second.isLearningEnabled)
        second.memoryFolderBookmark = nil
        #expect(VexiPreferences(defaults: defaults).memoryFolderBookmark == nil)
    }

    @Test func testWeatherPlacePersistsAndClears() {
        let place = WebLookupClient.GeoLocation(name: "Leeds, England", latitude: 53.8, longitude: -1.55)
        VexiPreferences(defaults: defaults).weatherPlace = place
        #expect(VexiPreferences(defaults: defaults).weatherPlace == place)
        VexiPreferences(defaults: defaults).weatherPlace = nil
        #expect(VexiPreferences(defaults: defaults).weatherPlace == nil)
    }

    @Test func testWanderSwitchPersists() {
        VexiPreferences(defaults: defaults).isWanderEnabled = false
        #expect(!VexiPreferences(defaults: defaults).isWanderEnabled)
        VexiPreferences(defaults: defaults).isWanderEnabled = true
        #expect(VexiPreferences(defaults: defaults).isWanderEnabled)
    }

    @Test func testEmptyModelChoiceMeansAutomatic() {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.selectedModel = "llama3.2:latest"
        preferences.selectedModel = ""
        #expect(preferences.selectedModel == nil)
    }

    @Test func testClearingPositionRemovesIt() {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.position = CGPoint(x: 1, y: 2)
        preferences.position = nil
        #expect(preferences.position == nil)
    }

    @Test func testIncompleteOrNonFinitePositionIsIgnored() {
        defaults.set(10.0, forKey: "companion.position.x")
        #expect(VexiPreferences(defaults: defaults).position == nil)
        defaults.set(Double.infinity, forKey: "companion.position.y")
        #expect(VexiPreferences(defaults: defaults).position == nil)
    }

    @Test func testOpacitySnapsToPresets() {
        #expect(VexiPreferences.nearestPreset(to: 0.9) == 0.85)
        #expect(VexiPreferences.nearestPreset(to: 0.0) == 0.40)
        #expect(VexiPreferences.nearestPreset(to: 7) == 1.0)
        #expect(VexiPreferences.nearestPreset(to: .nan) == 1.0)
    }

    @Test func testStoredOutOfRangeOpacityNeverMakesVexiInvisible() {
        defaults.set(0.0, forKey: "companion.opacity")
        #expect(VexiPreferences(defaults: defaults).opacity == 0.40)
    }

    @Test func testPresetsStayWithinVisibleRange() {
        #expect(VexiPreferences.opacityPresets == [1.0, 0.85, 0.70, 0.55, 0.40])
        #expect(VexiPreferences.opacityPresets.allSatisfy { $0 >= 0.40 && $0 <= 1.0 })
    }

    @Test func testResetArgumentClearsOnlyTheTestSuite() throws {
        let suite = VexiPreferences.testSuiteName
        let testDefaults = try #require(UserDefaults(suiteName: suite))
        defer { testDefaults.removePersistentDomain(forName: suite) }
        testDefaults.set(true, forKey: "companion.hidden")

        let kept = VexiPreferences.forLaunch(arguments: [VexiPreferences.testPreferencesArgument])
        #expect(kept.isHidden)

        let reset = VexiPreferences.forLaunch(arguments: [VexiPreferences.testPreferencesArgument,
                                                          VexiPreferences.resetPreferencesArgument])
        #expect(!reset.isHidden)
    }
}
}
