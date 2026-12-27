import Foundation
import Testing

struct PersonalityTests {
    @Test(arguments: ["sarcastic", "blunt", "rude", "personal jab", "british"])
    func testCharacterMatchesTheUsersSpecification(trait: String) {
        let prompt = Personality.systemPrompt(personalityEnabled: true).lowercased()
        #expect(prompt.contains(trait), "Missing trait: \(trait)")
    }

    // Milestone 7b: ruder, with swearing allowed, but inside fixed limits.
    @Test(arguments: ["actually shown or told", "Never invent a fault", "appearance", "health", "race", "religion",
                      "sexuality", "gender", "disability", "No slurs", "no threats", "drop the rudeness"])
    func testTheRuderCharacterNamesEachLimit(limit: String) {
        let prompt = Personality.systemPrompt(personalityEnabled: true)
        #expect(prompt.contains(limit), "Missing limit: \(limit)")
    }

    @Test func testTheRuderCharacterKeepsItsLimits() {
        let prompt = Personality.systemPrompt(personalityEnabled: true)
        #expect(prompt.contains("relentlessly sarcastic"))
        #expect(prompt.contains("Swearing is fine"))
        let neutral = Personality.systemPrompt(personalityEnabled: false)
        #expect(!neutral.contains("Swearing"))
    }

    @Test func testTheMildToneSaysNoSwearingAndKeepsEveryLimit() {
        let mild = Personality.systemPrompt(personalityEnabled: true, clean: true)
        #expect(mild.contains("Do not swear."))
        #expect(!mild.contains("Swearing is fine"))
        #expect(mild.contains("relentlessly sarcastic"))
        #expect(mild.contains("Never mock appearance"))
        #expect(Personality.systemPrompt(personalityEnabled: false, clean: true) == Personality.systemPrompt(personalityEnabled: false))
    }

    @Test func testANewInstallStartsMildAndAnExistingUserKeepsRude() {
        let base = ["Nissling", VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument]
        #expect(VexiPreferences.forLaunch(arguments: base).isCleanLanguage == false)
        #expect(VexiPreferences.forLaunch(arguments: base + [VexiPreferences.firstRunArgument]).isCleanLanguage)
    }

    @Test(arguments: [true, false])
    func testTruthAndClarifyingRulesApplyInBothModes(enabled: Bool) {
        let prompt = Personality.systemPrompt(personalityEnabled: enabled)
        #expect(prompt.contains("Always be truthful"))
        #expect(prompt.contains("Never invent"))
        #expect(prompt.contains("95% confident"))
        #expect(prompt.contains("clarifying question"))
        #expect(prompt.contains("You can only talk"))
    }

    @Test func testWithoutAMemoryFolderVexiSaysItForgets() {
        let prompt = Personality.systemPrompt(personalityEnabled: true)
        #expect(prompt.contains("only until Nissling quits"))
        #expect(!prompt.contains(MemoryRecall.heading))
    }

    @Test func testWithMemoryOnlyRecalledFactsAreOffered() {
        let prompt = Personality.systemPrompt(personalityEnabled: true, memory: .available(recalled: ["Prefers tea."]))
        #expect(!prompt.contains("only until Nissling quits"), "It must no longer claim to forget on quit")
        #expect(prompt.contains("never claim to remember anything else"))
        #expect(prompt.hasSuffix(MemoryRecall.heading + "\n- Prefers tea."))
        let empty = Personality.systemPrompt(personalityEnabled: false, memory: .available(recalled: []))
        #expect(empty.contains("Nothing relevant remembered yet."))
    }

    @Test func testSwitchingOffDropsTheSarcasm() {
        let neutral = Personality.systemPrompt(personalityEnabled: false).lowercased()
        #expect(!neutral.contains("sarcastic"))
        #expect(!neutral.contains("rude"))
    }
}
