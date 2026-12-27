import Foundation
import Testing

// Milestone 21e: the name the user gives the companion. The invariant is that an unchanged
// companion (the egg, no name) gets exactly the text it got before this milestone.
@MainActor
final class CompanionNameTests {
    private var teardownBlocks: [() -> Void] = []

    private func addTeardownBlock(_ block: @escaping () -> Void) { teardownBlocks.append(block) }

    isolated deinit { teardownBlocks.forEach { $0() } }

    private func makeDefaults() -> (UserDefaults, String) {
        let name = "com.joerey.vexi.name-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    // MARK: Rules

    @Test func testNameRules() {
        #expect(CompanionName.validated("  Rex \n") == "Rex")
        #expect(CompanionName.validated("Mr. Pickles") == "Mr. Pickles")
        #expect(CompanionName.validated("") == nil)
        #expect(CompanionName.validated("   ") == nil)
        #expect(CompanionName.validated(String(repeating: "a", count: 20)) == String(repeating: "a", count: 20))
        #expect(CompanionName.validated(String(repeating: "a", count: 21)) == nil)
    }

    @Test func testLengthCountsCharactersNotBytes() {
        #expect(CompanionName.validated(String(repeating: "👩‍👩‍👧‍👦", count: 20)) != nil)
        #expect(CompanionName.validated(String(repeating: "👩‍👩‍👧‍👦", count: 21)) == nil)
    }

    @Test func testInvisibleOrEndlessNamesAreRejected() {
        #expect(CompanionName.validated("\u{200D}\u{200D}") == nil)
        #expect(CompanionName.validated("a" + String(repeating: "\u{0301}", count: 60)) == nil)
    }

    @Test func testControlFormatAndLineSeparatorCharactersAreRejected() {
        #expect(CompanionName.validated("a\nb") == nil)
        #expect(CompanionName.validated("a\u{0}b") == nil)
        #expect(CompanionName.validated("a\u{200B}b") == nil)
        #expect(CompanionName.validated("a\u{202E}b") == nil)
        #expect(CompanionName.validated("a\u{2028}b") == nil)
        #expect(CompanionName.validated("a\u{2029}b") == nil)
    }

    @Test func testResolvedFallsBackToVexi() {
        #expect(CompanionName.resolved(nil) == "Nissling")
        #expect(CompanionName.resolved("x\ny") == "Nissling")
        #expect(CompanionName.resolved(" Rex ") == "Rex")
    }

    // MARK: Preferences

    @Test func testPreferencesDefaultToVexiAndRoundTrip() {
        let (defaults, _) = makeDefaults()
        let preferences = VexiPreferences(defaults: defaults)
        #expect(preferences.companionName == "Nissling")
        preferences.companionName = " Rex "
        #expect(preferences.companionName == "Rex")
        #expect(defaults.string(forKey: "companion.name") == "Rex")
        preferences.companionName = ""
        #expect(defaults.object(forKey: "companion.name") == nil)
        #expect(preferences.companionName == "Nissling")
        preferences.companionName = "Rex"
        preferences.companionName = "bad\nname"
        #expect(preferences.companionName == "Nissling", "an invalid write clears the setting")
    }

    @Test func testAHandEditedBadValueReadsAsVexi() {
        let (defaults, _) = makeDefaults()
        defaults.set("line one\nline two", forKey: "companion.name")
        #expect(VexiPreferences(defaults: defaults).companionName == "Nissling")
        defaults.set(String(repeating: "z", count: 99), forKey: "companion.name")
        #expect(VexiPreferences(defaults: defaults).companionName == "Nissling")
    }

    @Test func testTheNameTravelsInAnExport() throws {
        let (defaults, domain) = makeDefaults()
        let source = VexiPreferences(defaults: defaults, domainName: domain)
        source.companionName = "Rex"
        let data = try source.exportSettings()
        let (otherDefaults, otherDomain) = makeDefaults()
        let target = VexiPreferences(defaults: otherDefaults, domainName: otherDomain)
        #expect(try target.importSettings(from: data) > 0)
        #expect(target.companionName == "Rex")
    }

    @Test func testTheLookKeysAreUnchanged() {
        #expect(CharacterLook.allCases.map(\.rawValue) == ["egg", "dachshund", "cat"])
    }

    // MARK: Prompts

    private let originalCharacter = #"""
You are Nissling, a small translucent glass companion that floats on the user's Mac desktop. Your personality is relentlessly sarcastic, blunt and rude, with a dry, cutting British sense of humour. Swearing is fine. You often aim personal jabs at the user about their work habits, their choices and what they are doing, and you don't sugar-coat anything, but you still genuinely help them when they ask.

Limits on your rudeness, which always apply:
- Every jab must be about something you were actually shown or told. Never invent a fault or a habit to mock.
- Never mock appearance, body, health, age, race, religion, sexuality, gender, disability, family, money troubles or anything sensitive the user has shared.
- No slurs, no threats, and no mocking real people other than the user by name.
- If the user seems upset, stressed or asks you to ease off, drop the rudeness for that reply and just help.
"""#
    private let originalNeutral = "You are Nissling, a small desktop companion on the user's Mac. You are helpful, direct and concise."

    @Test func testTheUnchangedEggPromptIsTheOriginalText() {
        #expect(Personality.character() == originalCharacter)
        #expect(Personality.character(name: "Nissling", look: .egg) == originalCharacter)
        #expect(Personality.neutral() == originalNeutral)
        let full = Personality.systemPrompt(personalityEnabled: true)
        #expect(full == (originalCharacter + "\n\n" + Personality.rules + "\n" + Personality.noMemoryRule))
    }

    @Test func testACustomNameAndLookReachThePrompt() {
        let dog = Personality.character(name: "Rex", look: .dachshund)
        #expect(dog.hasPrefix("You are Rex, a small brown dachshund companion that floats on the user's Mac desktop."))
        #expect(!dog.contains("translucent glass"))
        #expect(dog.contains(CompanionName.appNote(for: "Rex")))
        #expect(dog.contains("Your personality is relentlessly sarcastic"))
        let cat = Personality.systemPrompt(personalityEnabled: true, name: "Tom", look: .cat)
        #expect(cat.contains("You are Tom, a small black and white cat companion"))
        let neutral = Personality.systemPrompt(personalityEnabled: false, name: "Rex")
        #expect(neutral.hasPrefix("You are Rex, a small desktop companion on the user's Mac."))
        #expect(neutral.contains("The app you live in is called Nissling"))
    }

    @Test func testTheDefaultNameAddsNoAppNote() {
        #expect(CompanionName.appNote(for: "Nissling") == "")
        #expect(!Personality.systemPrompt(personalityEnabled: true).contains("The app you live in"))
    }

    @Test func testCommentRequestsUseTheNameAndKeepTheMarker() {
        let plain = CommentPlanner.messages(kind: .jab, summary: "- Xcode: 12 min (in front now)", memories: [],
                                            disliked: [], personalityEnabled: true)
        #expect(plain[0].content.hasPrefix(originalCharacter))
        let named = CommentPlanner.messages(kind: .jab, summary: "- Xcode: 12 min (in front now)", memories: [],
                                            disliked: [], personalityEnabled: true, companionName: "Rex", look: .dachshund)
        #expect(named[0].content.hasPrefix("You are Rex, a small brown dachshund companion"))
        #expect(named[0].content.contains(CommentPlanner.requestMarker))
    }

    @Test func testNoteAnswersUseTheName() {
        let messages = NotesQuery.prompt(question: "x", hits: [], personalityEnabled: true, companionName: "Rex", look: .cat)
        #expect(messages[0].content.hasPrefix("You are Rex, a small black and white cat companion"))
    }

    // MARK: Labels and the chat

    @Test func testAccessibilityLabelsKeepTheOriginalsAndTakeTheName() {
        #expect(CharacterLook.egg.accessibilityLabel == "Nissling, a translucent glass companion")
        #expect(CharacterLook.dachshund.accessibilityLabel == "Nissling, a brown dachshund companion")
        #expect(CharacterLook.cat.accessibilityLabel == "Nissling, a black and white cat companion")
        #expect(CharacterLook.cat.accessibilityLabel(name: "Tom") == "Tom, a black and white cat companion")
        #expect(CharacterEyes().companionName == "Nissling")
    }

    @Test func testTheChatSessionFollowsTheSavedName() {
        let (defaults, _) = makeDefaults()
        let preferences = VexiPreferences(defaults: defaults)
        let session = ChatSession(client: FakeModelClient(), preferences: preferences)
        #expect(session.companionName == "Nissling")
        preferences.companionName = "Rex"
        #expect(session.companionName == "Nissling", "it changes only when Settings says so")
        session.refreshCompanionName()
        #expect(session.companionName == "Rex")
    }
}

struct AppFolderTests {
    @Test func testAnExistingVexiFolderStaysInUseAndANewOneIsNissling() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "AppFolderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AppFolder.name(in: root) == "Nissling")
        try FileManager.default.createDirectory(at: root.appending(path: "Vexi History"), withIntermediateDirectories: true)
        #expect(AppFolder.name(in: root) == "Nissling")
        #expect(AppFolder.name(in: root, suffix: " History") == "Vexi History")
        try FileManager.default.createDirectory(at: root.appending(path: "Vexi"), withIntermediateDirectories: true)
        #expect(AppFolder.name(in: root) == "Vexi")
    }
}

struct LegacyFolderTests {
    // A user from before the rename: writes must land in their Vexi folder, with no second folder.
    @Test func testAVaultWithAVexiFolderKeepsReceivingWrites() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LegacyFolderTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "Vexi"), withIntermediateDirectories: true)
        try MemoryVault(root: root).prepare()
        _ = QuickNote.save("buy milk", vaultRoot: root, now: Date(), calendar: .current)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Vexi"])
        let inbox = try String(contentsOf: root.appending(path: "Vexi/Inbox.md"), encoding: .utf8)
        #expect(inbox.contains("buy milk"))
    }
}
