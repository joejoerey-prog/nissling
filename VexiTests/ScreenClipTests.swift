import Foundation
import Testing

// Milestone 20c F4, step 1: the phrases, the file name and the writer.
struct ScreenClipTests {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }()

    private func save(_ root: URL?, title: String? = "A page", truncated: Bool = false) -> ScreenClip.Outcome {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 5))!
        return ScreenClip.save(text: "first line\nsecond line", appName: "Safari", windowTitle: title,
                               droppedLines: 1, truncated: truncated, vaultRoot: root, now: now, calendar: calendar)
    }

    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func contents(_ root: URL, _ name: String) throws -> String {
        try String(contentsOf: root.appending(path: "Nissling/Clips/\(name)"), encoding: .utf8)
    }

    @Test(arguments: ["save this page", "Save my screen.", "  SAVE THIS PAGE!  "])
    func testPhrasesMatch(_ message: String) {
        #expect(ScreenClip.isRequest(message))
    }

    @Test(arguments: ["note: save this page", "how do I save this page", "save this page to my desktop",
                      "save this", "summarise this page"])
    func testNearMissesDoNot(_ message: String) {
        #expect(!ScreenClip.isRequest(message))
    }

    @Test func testWritesTheNoteAndReportsCounts() throws {
        let root = try tempRoot()
        let outcome = save(root)
        let name = "03-12-2026 0905 A page.md"
        #expect(outcome == .saved(file: name, characters: 22, droppedLines: 1, truncated: false))
        let note = try contents(root, name)
        #expect(note.hasPrefix("# A page\n\nSafari, 03/12/2026 09:05\n"))
        #expect(note.contains("first line\nsecond line"))
        #expect(!note.contains("cut at the length limit"))
        #expect(!ScreenClip.reply(for: outcome).contains("first line"))
    }

    @Test func testNeverOverwrites() throws {
        let root = try tempRoot()
        _ = save(root)
        let first = root.appending(path: "Nissling/Clips/03-12-2026 0905 A page.md")
        try "edited by me".write(to: first, atomically: true, encoding: .utf8)
        #expect(save(root) == .saved(file: "03-12-2026 0905 A page 2.md", characters: 22, droppedLines: 1, truncated: false))
        #expect(try String(contentsOf: first, encoding: .utf8) == "edited by me")
    }

    @Test func testSaysWhenCut() throws {
        let root = try tempRoot()
        let outcome = save(root, truncated: true)
        #expect(ScreenClip.reply(for: outcome).contains("cut it"))
        #expect(try contents(root, "03-12-2026 0905 A page.md").contains("cut at the length limit"))
    }

    @Test(arguments: [nil, "", "///", ActivityLog.hiddenTitle, "password: hunter2"] as [String?])
    func testUnsafeOrEmptyTitleIsUntitled(_ title: String?) {
        #expect(ScreenClip.title(from: title) == "Untitled clip")
    }

    @Test func testTitleLosesPathCharactersAndIsCapped() {
        #expect(ScreenClip.title(from: "../a/b: c\\d") == ".. a b c d")
        #expect(ScreenClip.title(from: String(repeating: "x", count: 200)).count == ScreenClip.maxTitleLength)
    }

    @Test func testNothingWrittenWithoutAFolder() {
        #expect(save(nil) == .noVault)
    }
}

// Step 2: the read purpose, the cut flag and the switch.
struct ScreenClipSettingsTests {
    @Test func testClipTakesNoPictureAndKeepsTheLongLimit() {
        #expect(!ScreenText.Purpose.clip.takesPicture)
        #expect(!ScreenText.Purpose.qrCode.takesPicture)
        #expect(ScreenText.Purpose.comment.takesPicture)
        #expect(ScreenText.Purpose.question.takesPicture)
        #expect(ScreenText.Purpose.clip.maxCharacters == FocusedContent.maxCharacters)
        #expect(ScreenText.Purpose.comment.maxCharacters == ScreenText.maxCharacters)
    }

    @Test func testCleaningSaysWhenItCut() {
        #expect(!ScreenText.clean(["one", "two"]).truncated)
        #expect(ScreenText.clean(["one", "two"], limit: 4).truncated)
        #expect(ScreenText.clean(["a long first line"], limit: 4).truncated)
    }

    @Test func testSwitchIsOffByDefaultAndTravelsInAnExport() throws {
        let name = "VexiClips-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!VexiPreferences(defaults: defaults).isClipsEnabled)
        VexiPreferences(defaults: defaults).isClipsEnabled = true
        #expect(defaults.bool(forKey: "clips.enabled"))
        let data = try SettingsTransfer.export(from: defaults, domainName: name)
        let exported = try #require(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let other = "VexiClips-\(UUID().uuidString)"
        let target = try #require(UserDefaults(suiteName: other))
        defer { target.removePersistentDomain(forName: other) }
        SettingsTransfer.apply(exported, to: target)
        #expect(VexiPreferences(defaults: target).isClipsEnabled)
    }
}

struct ScreenClipSlashTests {
    @Test func testClipCommand() {
        #expect(SlashCommand.parse("/clip") == .clip)
        #expect(SlashCommand.parse("/clip ") == .clip)
        #expect(SlashCommand.matches("cl").map(\.name) == ["clip"])
    }
}
