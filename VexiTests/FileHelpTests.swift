import Foundation
import Testing

// File and app help in chat (FullDiskFileAssistantScope.md): the switch, the parser, name
// matching, the 10-result cap, the exclusions, the secret filter on paths, the usual-folder
// rules, the cloud refusal and open-on-yes. Everything runs on the fake disk.
final class FileHelpTests {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private let home = URL(fileURLWithPath: "/Users/fake", isDirectory: true)

    init() {
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    @MainActor
    private func makeAssistant(_ source: FakeFileSource = FakeFileSource(), enabled: Bool = true) -> FileHelpAssistant {
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isFileHelpEnabled = enabled
        preferences.isPersonalityEnabled = false
        return FileHelpAssistant(preferences: preferences, source: source)
    }

    // MARK: Switch and cloud

    @MainActor
    @Test func testSwitchIsOffByDefaultAndGivesTheOffLine() async {
        #expect(!VexiPreferences(defaults: defaults).isFileHelpEnabled, "File help must start off")
        let fake = FakeFileSource()
        let outcome = await makeAssistant(fake, enabled: false).handle("where is my tax file?", cloudInUse: false)
        #expect(outcome.lines == [FileHelpLines.off])
        #expect(outcome.handled && outcome.privateMessage)
        let searches = await fake.searches
        #expect(searches == 0, "Nothing is searched with the switch off")
    }

    // "show more", "show 2" and "copy 2" with no list go to the model, even with the switch off.
    @MainActor
    @Test func testShowAndCopyWithoutAListAreOrdinaryChat() async {
        for enabled in [false, true] {
            let assistant = makeAssistant(enabled: enabled)
            for message in ["show more", "show 2", "copy 2"] {
                let outcome = await assistant.handle(message, cloudInUse: false)
                #expect(outcome == .notMine, "\(message), switch \(enabled)")
            }
        }
    }

    @MainActor
    @Test func testCloudChatIsRefusedAndNothingIsSearched() async {
        let fake = FakeFileSource()
        let outcome = await makeAssistant(fake).handle("where is my tax file?", cloudInUse: true)
        #expect(outcome.lines == [FileHelpLines.cloudRefusal])
        #expect(outcome.privateMessage, "The question itself stays out of the cloud")
        let searches = await fake.searches
        #expect(searches == 0)
    }

    // MARK: Parsing

    @Test func testParserReadsFindSuggestAndOpen() {
        #expect(FileQuery.parse("Where is my report.pdf?") == .find("report.pdf"))
        #expect(FileQuery.parse("can you find the vexi folder") == .find("vexi", FileQuery.Filter(kind: .folder)))
        #expect(FileQuery.parse("find a file called tax return") == .find("tax return"))
        #expect(FileQuery.parse("where are my screenshots?") == .suggest(.screenshots))
        #expect(FileQuery.parse("where do my downloads go") == .suggest(.downloads))
        #expect(FileQuery.parse("open Safari") == .open("safari"))
        #expect(FileQuery.parse("please open the vexi folder") == .open("vexi", FileQuery.Filter(kind: .folder)))
        #expect(FileQuery.parse("open 2") == .openNumber(2))
        #expect(FileQuery.parse("open number 3") == .openNumber(3))
    }

    @Test func testOrdinaryChatIsNotAFileRequest() {
        #expect(FileQuery.parse("where is London?") == nil, "No file word, no file name: ordinary chat")
        #expect(FileQuery.parse("find me a good recipe") == nil)
        #expect(FileQuery.parse("what's the weather?") == nil)
        #expect(FileQuery.parse("open") == nil)
    }

    // MARK: Matching and ranking

    @Test func testMatchingNeedsEveryWordIgnoringCaseAndAccents() {
        #expect(FileRules.matches("Tax Return 2025.pdf", words: ["tax", "return"]))
        #expect(FileRules.matches("Résumé.docx", words: ["resume"]))
        #expect(!FileRules.matches("Tax notes.txt", words: ["tax", "return"]))
        #expect(!FileRules.matches("anything", words: []))
        #expect(FileRules.words("my*file?") == ["myfile"], "Spotlight wildcards are removed")
    }

    @Test func testExactNamesComeFirstAndAppsWinAnOpen() {
        let roots = [URL(fileURLWithPath: "/", isDirectory: true)]
        let items = [FakeFileSource.item("/Users/fake/Notes about Safari.txt"),
                     FakeFileSource.item("/Users/fake/Old/Safari", .folder),
                     FakeFileSource.item("/Applications/Safari.app", .app)]
        let ranked = FileRules.select(items, query: "safari", home: home, roots: roots)
        #expect((ranked.last?.name) == "Notes about Safari.txt", "A partial match ranks below exact ones")
        #expect((FileRules.bestMatch(ranked, name: "safari")?.kind) == .app)
        #expect(FileRules.bestMatch([items[0]], name: "safari") == nil, "No exact name means no single pick")
    }

    @MainActor
    @Test func testResultsAreCappedAtTen() async {
        let many = (1...15).map { FakeFileSource.item("/Users/fake/Docs/plan \($0).txt") }
        let outcome = await makeAssistant(FakeFileSource(items: many)).handle("find the plan file", cloudInUse: false)
        let text = outcome.lines.joined()
        #expect(text.contains("10. plan"), "Ten are listed")
        #expect(!text.contains("11. plan"), "No more than ten")
        #expect(text.contains("…and 5 more."))
    }

    // MARK: Exclusions, secrets and roots

    @Test(arguments: [
            "/Users/fake/.ssh/id_rsa", "/Users/fake/.gnupg/pubring.kbx", "/Users/fake/.aws/credentials",
            "/Users/fake/Library/Keychains/login.keychain-db", "/Users/fake/Library/Cookies/x.binarycookies",
            "/Users/fake/Library/Mail/V10/inbox", "/Users/fake/Library/Messages/chat.db", "/Users/fake/Library/Safari/History.db",
            "/Users/fake/Projects/app/.env", "/Users/fake/Projects/app/.env.local", "/Users/fake/certs/server.pem",
            "/Users/fake/certs/server.key", "/Users/fake/certs/me.p12", "/Users/fake/Vaults/home.kdbx",
            "/Users/fake/Library/Group Containers/2BUA8C4S2C.com.1password/data", "/Volumes/Backups of Mac/x",
            "/Volumes/Disk/Backups.backupdb/Mac/file.txt",
    ])
    func testExcludedPathsAreNeverShown(path: String) {
        #expect(FileRules.isExcluded(URL(fileURLWithPath: path), home: home), Comment(rawValue: path))
    }

    @Test func testOrdinaryPathsAreShown() {
        #expect(!FileRules.isExcluded(URL(fileURLWithPath: "/Users/fake/Documents/report.pdf"), home: home))
        #expect(!FileRules.isExcluded(URL(fileURLWithPath: "/Users/fake/Library/Mailboxes.txt"), home: home), "Only the Mail folder itself, not a name that starts the same")
    }

    @MainActor
    @Test func testFakeSearchHidesExcludedSecretAndOutOfReachItems() async {
        let outcome = await makeAssistant().handle("where is my tax file?", cloudInUse: false)
        let text = outcome.lines.joined()
        #expect(text.contains("Tax Return 2025.pdf") && text.contains("tax notes.txt"))
        #expect(!text.contains("tax-credentials"), "~/.aws is excluded")
        #expect(!text.contains("tax.pem"), ".pem is excluded")
        #expect(!text.contains("passwords"), "The secret filter hides the path")
        #expect(!text.contains("Backups.backupdb"), "Outside the roots without Full Disk Access, and Time Machine")
        #expect(text.contains(FileHelpLines.notFullDisk), "Says what it couldn't reach")
        #expect(text.contains("in ~/Documents"), "The folder is shown with ~")
    }

    @Test func testRootsWithAndWithoutFullDiskAccess() {
        #expect(FileRules.roots(fullDiskAccess: true, home: home, extra: []).map(\.path) == ["/"])
        let limited = FileRules.roots(fullDiskAccess: false, home: home, extra: ["/Volumes/Work", "/Applications"])
        #expect(limited.map(\.path) == ["/Users/fake", "/Applications", "/System/Applications", "/Volumes/Work"])
        #expect(FileRules.isUnder(URL(fileURLWithPath: "/Volumes/Work/a.txt"), roots: limited))
        #expect(!FileRules.isUnder(URL(fileURLWithPath: "/Volumes/Other/a.txt"), roots: limited))
        #expect(!FileRules.isUnder(URL(fileURLWithPath: "/Users/fakeother/a.txt"), roots: limited))
    }

    @Test func testSpotlightPredicateForOneWordIsNotCompound() {
        #expect(!(SpotlightFileSource.predicate(words: ["employment"]) is NSCompoundPredicate), "A one-word AND makes NSMetadataQuery throw")
        let two = SpotlightFileSource.predicate(words: ["tax", "return"]) as? NSCompoundPredicate
        #expect((two?.subpredicates.count) == 2)
    }

    // The per-user TCC.db is missing on macOS 27.2, so the system one must be tried first.
    @Test func testFullDiskAccessProbesTheSystemFileFirst() {
        #expect(SpotlightFileSource.accessProbes(home: home) == [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Users/fake/Library/Application Support/com.apple.TCC/TCC.db",
        ])
    }

    // MARK: Suggestions

    @Test func testUsualFolderRules() {
        #expect(FileRules.usualFolder(.screenshots, home: home, screenshotLocation: nil).path == "/Users/fake/Desktop")
        #expect(FileRules.usualFolder(.screenshots, home: home, screenshotLocation: "~/Pictures/Shots").path == "/Users/fake/Pictures/Shots", "macOS's own screenshot setting wins")
        #expect(FileRules.usualFolder(.downloads, home: home, screenshotLocation: nil).path == "/Users/fake/Downloads")
        #expect(FileRules.usualFolder(.applications, home: home, screenshotLocation: nil).path == "/Applications")
    }

    @MainActor
    @Test func testSuggestionIsAFixedLine() async {
        let outcome = await makeAssistant().handle("where are my screenshots?", cloudInUse: false)
        #expect(outcome.lines == ["Your screenshots go to ~/Desktop."])
        #expect(FileHelpLines.suggestion(.music, folder: nil, home: home) == "The usual folder for your music isn't there, so I don't know.")
    }

    // MARK: Open on yes

    @MainActor
    @Test func testNothingOpensWithoutAYesAndASecondYesOpensNothing() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        let ask = await assistant.handle("open Safari", cloudInUse: false)
        #expect(ask.lines.joined().hasPrefix("Open Safari (app, in /Applications)?"))
        #expect(assistant.pendingOpen != nil)
        var opened = await fake.opened
        #expect(opened.isEmpty, "Asking opens nothing")

        let yes = await assistant.handleOpenReply("yes")
        #expect(yes.lines == ["Opened Safari."])
        opened = await fake.opened
        #expect(opened == [URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)])

        let again = await assistant.handleOpenReply("yes")
        #expect(again == .notMine, "A second yes isn't an open")
        opened = await fake.opened
        #expect(opened.count == 1)
    }

    @MainActor
    @Test func testNoOrAnotherMessageDropsTheOpen() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        _ = await assistant.handle("open Safari", cloudInUse: false)
        let no = await assistant.handleOpenReply("no")
        #expect(no.lines == [FileHelpLines.leftIt])
        #expect(no.handled)

        _ = await assistant.handle("open Safari", cloudInUse: false)
        let other = await assistant.handleOpenReply("tell me a joke")
        #expect(!other.handled, "The chat carries on with the new message")
        #expect(assistant.pendingOpen == nil)
        let opened = await fake.opened
        #expect(opened.isEmpty)
    }

    @MainActor
    @Test func testOpenByNumberUsesTheLastListAndStillNeedsAYes() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        let missing = await assistant.handle("open 1", cloudInUse: false)
        #expect(missing.lines == [FileHelpLines.noNumber(1)])

        _ = await assistant.handle("where is my tax file?", cloudInUse: false)
        let ask = await assistant.handle("open 1", cloudInUse: false)
        #expect(ask.lines.joined().hasPrefix("Open "))
        var opened = await fake.opened
        #expect(opened.isEmpty)
        _ = await assistant.handleOpenReply("yes")
        opened = await fake.opened
        #expect(opened.count == 1)
    }

    @MainActor
    @Test func testSwitchingOffDropsAWaitingOpen() async {
        let fake = FakeFileSource()
        let preferences = VexiPreferences(defaults: defaults)
        preferences.isFileHelpEnabled = true
        let assistant = FileHelpAssistant(preferences: preferences, source: fake)
        _ = await assistant.handle("open Safari", cloudInUse: false)
        preferences.isFileHelpEnabled = false
        let outcome = await assistant.handleOpenReply("yes")
        #expect(outcome.lines == [FileHelpLines.droppedSwitchOff])
        let opened = await fake.opened
        #expect(opened.isEmpty)
    }

    // MARK: 11a additions

    private func at(_ path: String, modified: Date? = nil, lastUsed: Date? = nil, _ kind: FoundItem.Kind = .file) -> FoundItem {
        var item = FakeFileSource.item(path, kind)
        item.modified = modified
        item.lastUsed = lastUsed
        return item
    }

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    // Monday to Sunday week containing Wednesday 21 October 2026, noon.
    private var now: Date { gregorian.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12))! }

    private func day(_ d: Int, month: Int = 10) -> Date {
        gregorian.date(from: DateComponents(year: 2026, month: month, day: d, hour: 12))!
    }

    @Test func testParserReadsKindAndTimeWords() {
        typealias F = FileQuery.Filter
        #expect(FileQuery.parse("find tax pdf") == .find("tax", F(kind: .pdf)))
        #expect(FileQuery.parse("find tax from yesterday") == nil, "A time word alone is not a file request")
        #expect(FileQuery.parse("find tax file from yesterday") == .find("tax", F(time: .yesterday)))
        #expect(FileQuery.parse("find my holiday photos since last week") == .find("holiday", F(kind: .photo, time: .lastWeek)))
        #expect(FileQuery.parse("where is the budget spreadsheet modified this month") == .find("budget", F(kind: .spreadsheet, time: .thisMonth)))
        #expect(FileQuery.parse("find pdfs from today") == .needName)
        #expect(FileQuery.parse("find my photos") == .suggest(.pictures), "A place alone still suggests the folder")
        #expect(FileQuery.parse("where are my downloads") == .suggest(.downloads))
        #expect(FileQuery.parse("find out the weather") == nil)
        #expect(FileQuery.parse("open safari app") == .open("safari", F(kind: .app)))
        #expect(FileQuery.parse("open downloads") == .open("downloads"), "Only kind or time words: today's meaning")
    }

    @Test func testParserReadsShowCopyAndShowMore() {
        #expect(FileQuery.parse("show 2") == .show(2))
        #expect(FileQuery.parse("show number 3") == .show(3))
        #expect(FileQuery.parse("copy 2") == .copy(2))
        #expect(FileQuery.parse("copy path 4") == .copy(4))
        #expect(FileQuery.parse("show more") == .showMore)
        #expect(FileQuery.parse("show me a joke") == nil)
        #expect(FileQuery.parse("copy") == nil)
    }

    @Test func testKindMatchesByExtensionOrItemKind() {
        let pdf = at("/Users/fake/a.PDF"), png = at("/Users/fake/b.png"), mov = at("/Users/fake/c.mov")
        let sheet = at("/Users/fake/d.xlsx"), doc = at("/Users/fake/e.docx")
        let folder = at("/Users/fake/f", .folder), app = at("/Applications/g.app", .app)
        #expect(FileRules.matchesKind(pdf, .pdf) && FileRules.matchesKind(pdf, .document))
        #expect(FileRules.matchesKind(png, .photo) && !FileRules.matchesKind(png, .pdf))
        #expect(FileRules.matchesKind(mov, .video) && FileRules.matchesKind(sheet, .spreadsheet))
        #expect(FileRules.matchesKind(doc, .document))
        #expect(FileRules.matchesKind(folder, .folder) && !FileRules.matchesKind(folder, .app))
        #expect(FileRules.matchesKind(app, .app) && !FileRules.matchesKind(app, .folder))
        let roots = [URL(fileURLWithPath: "/", isDirectory: true)]
        let named = [at("/Users/fake/x a.PDF"), at("/Users/fake/x b.png"), at("/Users/fake/x e.docx")]
        let kept = FileRules.select(named, query: "x", home: home, roots: roots, filter: FileQuery.Filter(kind: .pdf))
        #expect(kept.map(\.name) == ["x a.PDF"])
    }

    @Test func testDateRangesForEachTimeWord() {
        let cal = gregorian
        let today = FileRules.range(.today, now: now, calendar: cal)
        #expect(today.start == day(21).addingTimeInterval(-12 * 3600))
        #expect(today.contains(day(21)) && !today.contains(day(20)))
        let yesterday = FileRules.range(.yesterday, now: now, calendar: cal)
        #expect(yesterday.contains(day(20)) && !yesterday.contains(day(21)) && !yesterday.contains(day(19)))
        let week = FileRules.range(.thisWeek, now: now, calendar: cal)
        #expect(week.contains(day(19)), "Monday 19th starts the week")
        #expect(!week.contains(day(18)), "Sunday 18th is last week")
        #expect(week.contains(day(25)) && !week.contains(day(26)))
        let last = FileRules.range(.lastWeek, now: now, calendar: cal)
        #expect(last.contains(day(12)) && last.contains(day(18)) && !last.contains(day(19)) && !last.contains(day(11)))
        let month = FileRules.range(.thisMonth, now: now, calendar: cal)
        #expect(month.contains(day(1)) && month.contains(day(31)) && !month.contains(day(30, month: 9)) && !month.contains(day(1, month: 11)))
    }

    @Test func testTimeFilterDropsOlderAndUndatedItems() {
        let roots = [URL(fileURLWithPath: "/", isDirectory: true)]
        let items = [at("/Users/fake/plan new.txt", modified: day(20)), at("/Users/fake/plan old.txt", modified: day(10)),
                     at("/Users/fake/plan none.txt")]
        let kept = FileRules.select(items, query: "plan", home: home, roots: roots, filter: FileQuery.Filter(time: .yesterday),
                                    now: now, calendar: gregorian)
        #expect(kept.map(\.name) == ["plan new.txt"])
    }

    @Test func testRecencyOrdersWithinATierAndNilIsLast() {
        let roots = [URL(fileURLWithPath: "/", isDirectory: true)]
        let items = [at("/Users/fake/a/plan one.txt"), at("/Users/fake/plan two.txt", modified: day(1)),
                     at("/Users/fake/b/plan three.txt", modified: day(1), lastUsed: day(15)),
                     at("/Users/fake/plan", modified: day(1), .folder)]
        let ranked = FileRules.select(items, query: "plan", home: home, roots: roots).map(\.name)
        #expect(ranked == ["plan", "plan three.txt", "plan two.txt", "plan one.txt"], "Exact first; then last-used beats modified; undated last")
    }

    @Test func testNoiseListMatchesWholeComponentsAndExtensions() {
        let roots = [URL(fileURLWithPath: "/", isDirectory: true)]
        let items = [at("/Users/fake/app/node_modules/pkg/readme x.md"), at("/Users/fake/Node_Modules2/readme x.md"),
                     at("/Users/fake/proj/Thing.xcodeproj.bak/readme x.md"), at("/Users/fake/stuff/readme x.tmp"),
                     at("/Users/fake/stuff/readme x.md")]
        let kept = FileRules.select(items, query: "readme x", home: home, roots: roots, noise: ["NODE_MODULES", "*.tmp"])
        let expected: Set<String> = ["/Users/fake/stuff/readme x.md", "/Users/fake/Node_Modules2/readme x.md",
                                     "/Users/fake/proj/Thing.xcodeproj.bak/readme x.md"]
        #expect(Set(kept.map(\.url.path)) == expected)
        #expect(FileRules.isNoiseName("DerivedData", noise: FileRules.defaultNoise))
        #expect(!FileRules.isNoiseName("DerivedData2", noise: FileRules.defaultNoise))
        #expect(VexiPreferences(defaults: defaults).fileHelpNoise == FileRules.defaultNoise)
    }

    @Test func testHiddenAndPackageContentsAreDroppedButAppsStay() {
        let roots = FileRules.roots(fullDiskAccess: false, home: home, extra: [])
        let items = [at("/Users/fake/.config/note hit.txt"), at("/Users/fake/Docs/.cache/note hit.txt"),
                     at("/Applications/Tool.app/Contents/note hit.txt"), at("/Users/fake/Pics/Old.photoslibrary/note hit.jpg"),
                     at("/Users/fake/Docs/note hit.txt"), at("/Applications/note hit.app", .app)]
        let kept = FileRules.select(items, query: "note hit", home: home, roots: roots).map(\.url.path)
        #expect(Set(kept) == ["/Users/fake/Docs/note hit.txt", "/Applications/note hit.app"])
        // A root that is itself inside a hidden folder is still searched.
        let hiddenRoot = [URL(fileURLWithPath: "/Users/fake/.config", isDirectory: true)]
        #expect(FileRules.select([items[0]], query: "note hit", home: home, roots: hiddenRoot).count == 1)
    }

    @Test func testLibraryIsDroppedExceptCloudDrives() {
        let roots = FileRules.roots(fullDiskAccess: false, home: home, extra: [])
        let drive = "/Users/fake/Library/CloudStorage/GoogleDrive-me@example.com/My Drive/paper.txt"
        let items = [at("/Users/fake/Library/Application Support/Foo/paper.txt"),
                     at("/Users/fake/Library/Mobile Documents/com~apple~CloudDocs/paper.txt"),
                     at(drive),
                     at("/Users/fake/Library/CloudStorageOld/paper.txt"),
                     at("/Users/fake/Documents/paper.txt")]
        let kept = FileRules.select(items, query: "paper", home: home, roots: roots).map(\.url.path)
        #expect(Set(kept) == ["/Users/fake/Library/Mobile Documents/com~apple~CloudDocs/paper.txt", drive,
                                   "/Users/fake/Documents/paper.txt"])
    }

    // An empty result with a filter says what was asked, so it doesn't read as "none at all".
    @Test func testNothingFoundNamesTheFilters() {
        let filter = FileQuery.Filter(kind: .pdf, time: .lastWeek)
        let line = FileHelpLines.found([], query: "invoice", filter: filter, home: home, fullDiskAccess: true,
                                       personality: false)
        #expect(line == "I found no PDFs matching \u{201C}invoice\u{201D} changed last week.")
        let plain = FileHelpLines.found([], query: "invoice", home: home, fullDiskAccess: true, personality: false)
        #expect(plain == "I found nothing called \u{201C}invoice\u{201D}.")
    }

    @MainActor
    @Test func testResultLinesCarryTheModifiedDateAsDDMMYYYY() async {
        let items = [at("/Users/fake/Docs/budget.txt", modified: day(3)), at("/Users/fake/Docs/budget old.txt")]
        let outcome = await makeAssistant(FakeFileSource(items: items)).handle("find the budget file", cloudInUse: false)
        let text = outcome.lines.joined()
        #expect(text.contains("in ~/Docs, 03/10/2026"), Comment(rawValue: text))
        #expect(text.contains("budget old.txt (file) in ~/Docs\n"), "No date when unknown")
        #expect(FileHelpLines.dateText(day(3, month: 1)) == "03/01/2026")
        let confirm = FileHelpLines.confirm(items[0], home: home)
        #expect(confirm.contains("in ~/Docs, 03/10/2026)?"), Comment(rawValue: confirm))
    }

    @MainActor
    @Test func testShowAndCopyActOnTheLastListWithoutAYes() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        let none = await assistant.handle("show 1", cloudInUse: false)
        #expect(none == .notMine, "With no list, \"show 1\" is ordinary chat")
        _ = await assistant.handle("where is my tax file?", cloudInUse: false)
        let shown = await assistant.handle("show 2", cloudInUse: false)
        #expect(shown.lines.joined().hasPrefix("Showed ") && shown.privateMessage)
        let copied = await assistant.handle("copy path 1", cloudInUse: false)
        #expect(copied.lines.joined().hasPrefix("Copied the path of "))
        let revealed = await fake.revealed, copiedURLs = await fake.copied
        #expect(revealed.count == 1)
        #expect(copiedURLs.count == 1)
        #expect(assistant.pendingOpen == nil, "Neither waits for a yes")
        let bad = await assistant.handle("copy 9", cloudInUse: false)
        #expect(bad.lines == [FileHelpLines.noNumber(9)])
        let cloud = await assistant.handle("show 1", cloudInUse: true)
        #expect(cloud.lines == [FileHelpLines.cloudRefusal])
    }

    @MainActor
    @Test func testShowMoreListsItemsElevenToThirtyWithTheirNumbers() async {
        let many = (1...45).map { FakeFileSource.item("/Users/fake/Docs/plan \($0).txt") }
        let assistant = makeAssistant(FakeFileSource(items: many))
        let before = await assistant.handle("show more", cloudInUse: false)
        #expect(before == .notMine, "With no list, \"show more\" is ordinary chat")
        let first = await assistant.handle("find the plan file", cloudInUse: false)
        #expect(!first.lines.joined().contains("11. plan"))
        let more = await assistant.handle("show more", cloudInUse: false).lines.joined()
        #expect(more.contains("11. plan") && more.contains("30. plan"))
        #expect(!(more.contains("10. plan") || more.contains("31. plan")))
        #expect(more.contains("…and 15 more."))
        let ask = await assistant.handle("open 14", cloudInUse: false)
        #expect(ask.lines.joined().hasPrefix("Open "))
        let short = makeAssistant(FakeFileSource(items: Array(many.prefix(5))))
        _ = await short.handle("find the plan file", cloudInUse: false)
        let whole = await short.handle("show more", cloudInUse: false)
        #expect(whole.lines == [FileHelpLines.wholeList])
    }

    @MainActor
    @Test func testKindFilterThroughChatAndEmptyNameLine() async {
        let items = [FakeFileSource.item("/Users/fake/Docs/tax return.pdf"), FakeFileSource.item("/Users/fake/Docs/tax notes.txt")]
        let assistant = makeAssistant(FakeFileSource(items: items))
        let text = await assistant.handle("find tax pdf", cloudInUse: false).lines.joined()
        #expect(text.contains("tax return.pdf") && !text.contains("tax notes"))
        let fake = FakeFileSource(items: items)
        let ask = await makeAssistant(fake).handle("find pdfs from today", cloudInUse: false)
        #expect(ask.lines == [FileHelpLines.needName])
        let searches = await fake.searches
        #expect(searches == 0, "No name, no search")
    }

    // MARK: Slash commands (11a)

    @Test func testSlashParse() {
        // "/search" with no space stays a menu, so Enter fills in "/search " first.
        #expect(SlashCommand.parse("/") == .menu(""))
        #expect(SlashCommand.parse("/se") == .menu("se"))
        #expect(SlashCommand.parse("/search") == .menu("search"))
        #expect(SlashCommand.parse("/search saf") == .search("saf"))
        #expect(SlashCommand.parse("/search  ") == .search(""))
        #expect(SlashCommand.parse("/search  saf  ") == .search("saf"))
        #expect(SlashCommand.parse("hello") == nil)
        // A word that isn't a command is a search, never chat for the model.
        #expect(SlashCommand.parse("/invoice") == .search("invoice"))
        #expect(SlashCommand.parse("/tax return ") == .search("tax return"))
        // /run (11c): a menu until the space, then the name; other words still search.
        #expect(SlashCommand.parse("/run") == .menu("run"))
        #expect(SlashCommand.parse("/r") == .menu("r"))
        #expect(SlashCommand.parse("/run ") == .run(""))
        #expect(SlashCommand.parse("/run  back  ") == .run("back"))
        #expect(SlashCommand.parse("/running late") == .search("running late"))
        // /note (11e): the rest is the note.
        #expect(SlashCommand.parse("/note") == .menu("note"))
        #expect(SlashCommand.parse("/note  buy milk ") == .note("buy milk"))
        #expect(SlashCommand.parse("/note ") == .note(""))
        #expect(SlashCommand.parse("/notes for later") == .notes("for later"))
        #expect(SlashCommand.parse("/notes") == .menu("ask"))
        #expect(SlashCommand.parse("/ask cloud") == .notes("cloud"))
        #expect(SlashCommand.parse("/ask") == .menu("ask"))
        #expect(SlashCommand.parse("/a") == .menu("a"))
        #expect(SlashCommand.matches("a").map(\.name) == ["ask"])
        #expect(!SlashCommand.all.contains { $0.name == "notes" })
        #expect(SlashCommand.parse("/notesy x") == .search("notesy x"))
        // /mail runs at once: exact word only, any case, trailing spaces allowed (Milestone 14c).
        #expect(SlashCommand.parse("/mail") == .mail)
        #expect(SlashCommand.parse("/MAIL") == .mail)
        #expect(SlashCommand.parse("/mail ") == .mail)
        #expect(SlashCommand.parse("/ma") == .menu("ma"))
        #expect(SlashCommand.parse("/mail foo") == .search("mail foo"))
        #expect(SlashCommand.parse("/mailbox") == .search("mailbox"))
        #expect(SlashCommand.matches("ma").map(\.name) == ["mail"])
        // /sync runs at once too, and "/s" keeps search first.
        #expect(SlashCommand.parse("/sync") == .sync)
        #expect(SlashCommand.parse("/SYNC") == .sync)
        #expect(SlashCommand.parse("/sync ") == .sync)
        #expect(SlashCommand.parse("/sy") == .menu("sy"))
        #expect(SlashCommand.parse("/sync foo") == .search("sync foo"))
        #expect(SlashCommand.matches("s").map(\.name) == ["search", "sync", "summarise"])
        #expect(SlashCommand.parse("/summarise") == .summarise)
        #expect(SlashCommand.parse("/Summerise ") == .summarise)
        #expect(SlashCommand.parse("/summarise tax") == .search("summarise tax"))
        #expect(SlashCommand.matches("sy").map(\.name) == ["sync"])
        #expect(SlashCommand.parse("a /search b") == nil)
        #expect(SlashCommand.parse("") == nil)
    }

    @MainActor
    @Test func testLiveSearchPutsAppsFirst() async {
        let items = [FakeFileSource.item("/Users/fake/Documents/Safari"),
                     FakeFileSource.item("/Applications/Safari Browser.app", .app)]
        let shown = await makeAssistant(FakeFileSource(items: items)).liveSearch("safari")
        #expect(shown.map(\.displayName) == ["Safari Browser", "Safari"])
    }

    @MainActor
    @Test func testSlashActionsNeedNoYes() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        let safari = FakeFileSource.item("/Applications/Safari.app", .app)
        let opened = await assistant.openNow(safari)
        let showed = await assistant.revealNow(safari)
        let copied = await assistant.copyNow(safari)
        #expect([opened, showed, copied] == [FileHelpLines.opened(safari), FileHelpLines.showed(safari), FileHelpLines.copied(safari)])
        let urls = [safari.url]
        let (o, r, c) = (await fake.opened, await fake.revealed, await fake.copied)
        #expect(o == urls)
        #expect(r == urls)
        #expect(c == urls)
        #expect(assistant.pendingOpen == nil)
    }

    @MainActor
    @Test func testLiveSearchWithSwitchOffDoesNotSearch() async {
        let fake = FakeFileSource()
        let shown = await makeAssistant(fake, enabled: false).liveSearch("safari")
        #expect(shown.isEmpty)
        let searches = await fake.searches
        #expect(searches == 0)
    }

    // MARK: Files opened (FilesOpenedScope.md)

    // Wednesday 28/10/2026, 12:00, in the machine's calendar (what the assistant uses).
    private var wednesday: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 12)) ?? Date()
    }

    @Test(arguments: ["what files did I open on Monday?", "which documents did I use yesterday", "what did I edit this morning, any files?",
                        "which pdfs have I worked on today", "which photos have I looked at today", "what spreadsheets did I open"])
    func testOpenedQuestionNeedsAFileWordAndAUseWord(message: String) {
        #expect(FileQuery.isOpenedQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["what did I do on Monday", "open 2", "open report.pdf", "find the tax pdf", "which websites did I open",
                        "what files are in Downloads"])
    func testOtherQuestionsAreNotOpenedQuestions(message: String) {
        #expect(!FileQuery.isOpenedQuestion(message), Comment(rawValue: message))
    }

    @Test func testOpenedFilesFiltersAndOrders() {
        let old = Date(timeIntervalSince1970: 1_000), new = Date(timeIntervalSince1970: 2_000)
        func item(_ path: String, _ kind: FoundItem.Kind = .file, _ used: Date? = nil) -> FoundItem {
            FoundItem(url: URL(fileURLWithPath: path, isDirectory: kind != .file), kind: kind, lastUsed: used)
        }
        let roots = FileRules.roots(fullDiskAccess: false, home: home, extra: [])
        let result = FileRules.openedFiles([
            item("/Users/fake/Documents/a.pdf", .file, old), item("/Users/fake/Documents/b.pdf", .file, new),
            item("/Users/fake/Documents/b.pdf", .file, new), item("/Users/fake/Projects/vexi", .folder, new),
            item("/Applications/Safari.app", .app, new), item("/Users/fake/.aws/c.txt", .file, new),
            item("/Users/fake/Projects/node_modules/x/y.md", .file, new), item("/Users/fake/Documents/.hidden.txt", .file, new),
            item("/Users/fake/Documents/Thing.pages/Contents/x.xml", .file, new), item("/Users/fake/Documents/none.txt"),
        ], home: home, roots: roots, noise: FileRules.defaultNoise)
        #expect(result.map(\.name) == ["b.pdf", "a.pdf", "none.txt"])
    }

    @Test func testOpenedLinesHeadingsTimesAndNothingFound() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        func date(_ day: Int, _ hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: 5)) ?? Date() }
        let tuesday = DateInterval(start: date(27, 0).addingTimeInterval(-300), duration: 86_400)
        let inside = FoundItem(url: URL(fileURLWithPath: "/Users/fake/Documents/a.pdf"), kind: .file, lastUsed: date(27, 15))
        let older = FoundItem(url: URL(fileURLWithPath: "/Users/fake/Documents/b.pdf"), kind: .file, lastUsed: date(28, 8))
        let text = FileHelpLines.opened([inside, older], interval: tuesday, note: nil, home: home, fullDiskAccess: true,
                                        personality: false, calendar: calendar, now: date(28, 12))
        #expect(text == """
            Files you opened on Tuesday 27/10/2026:
            1. a.pdf (file) in ~/Documents, 15:05
            2. b.pdf (file) in ~/Documents
            Say \u{201C}open 1\u{201D} to open the first.
            """)
        let range = DateInterval(start: date(19, 0).addingTimeInterval(-300), end: date(26, 0).addingTimeInterval(-300))
        #expect(FileHelpLines.opened([], interval: range, note: nil, home: home, fullDiskAccess: true, personality: false,
                                           calendar: calendar, now: date(28, 12)).hasPrefix("I found no files you opened between 19/10/2026 and 25/10/2026."))
        #expect(FileHelpLines.opened([], interval: tuesday, note: .today, home: home, fullDiskAccess: false, personality: false,
                                            calendar: calendar, now: date(27, 12)) == ("I found no files you opened today.\n" + FileHelpLines.notFullDisk))
        #expect(FileHelpLines.opened([], interval: tuesday, note: nil, home: home, fullDiskAccess: true, personality: true,
                                           calendar: calendar, now: date(28, 12)).contains("Spotlight"))
    }

    @Test func testUsedDayRangeMatchesLocalCalendarDaysAgainstUTCMidnights() {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        func at(_ calendar: Calendar, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)) ?? Date()
        }
        // BST: 15 July in London starts at 14 July 23:00 UTC, yet its used day is 15 July 00:00 UTC.
        let summer = DateInterval(start: at(london, 7, 15), end: at(london, 7, 16))
        #expect(summer.start == at(utc, 7, 14, 23))
        let day = FileRules.usedDayRange(for: summer, calendar: london)
        #expect(day.start == at(utc, 7, 15))
        #expect(day.end == at(utc, 7, 16))
        // Winter (GMT) and a week: 19 to 25 October inclusive.
        let week = DateInterval(start: at(london, 10, 19), end: at(london, 10, 26))
        let range = FileRules.usedDayRange(for: week, calendar: london)
        #expect(range.start == at(utc, 10, 19))
        #expect(range.end == at(utc, 10, 26))
        // Today so far (end clipped to now) still covers the one day.
        let sofar = DateInterval(start: at(london, 7, 15), end: at(london, 7, 15, 9))
        #expect(FileRules.usedDayRange(for: sofar, calendar: london).end == at(utc, 7, 16))
    }

    @MainActor
    @Test func testOpenedTodayListsFilesWithTimesAndTheTodayLine() async {
        let assistant = makeAssistant(FakeFileSource(now: wednesday))
        let outcome = await assistant.handleOpened("what files did I open?", cloudInUse: true, now: wednesday)
        #expect(outcome.handled && outcome.privateMessage)
        #expect(outcome.lines.count == 2)
        #expect(outcome.lines[0].hasPrefix("Files you opened today:\n1. Budget 2026.xlsx (file) in ~/Documents, 09:00\n2. holiday.png"), Comment(rawValue: outcome.lines[0]))
        #expect(!(outcome.lines[0].contains("(app)") || outcome.lines[0].contains("(folder)") || outcome.lines[0].contains(".aws") || outcome.lines[0].contains("node_modules")))
        #expect(outcome.lines[1] == HistoryQuery.followUpLine(.today))
    }

    @MainActor
    @Test func testOpenedBareWeekdayUsesTheOneBeforeTodayAndSaysSo() async {
        let assistant = makeAssistant(FakeFileSource(now: wednesday))
        let outcome = await assistant.handleOpened("what files did I open on Tuesday?", cloudInUse: false, now: wednesday)
        #expect(outcome.lines[0].hasPrefix("Files you opened on Tuesday 27/10/2026:\n1. holiday.png (file) in ~/Pictures\n2. Tax Return 2025.pdf (file) in ~/Documents, 15:00"), Comment(rawValue: outcome.lines[0]))
        #expect(outcome.lines.count == 2)
        #expect(outcome.lines[1].hasPrefix("That was Tuesday 27/10/2026."))
    }

    @MainActor
    @Test func testOpenedYesterdayHasNoFollowUpLine() async {
        let outcome = await makeAssistant(FakeFileSource(now: wednesday)).handleOpened("which documents did I use yesterday", cloudInUse: false, now: wednesday)
        #expect(outcome.lines.count == 1)
        #expect(outcome.lines[0].hasPrefix("Files you opened on Tuesday 27/10/2026:"))
    }

    @MainActor
    @Test func testOpenedWithSwitchOffOrOtherMessagesIsNotMine() async {
        let fake = FakeFileSource(now: wednesday)
        let off = await makeAssistant(fake, enabled: false).handleOpened("what files did I open yesterday", cloudInUse: false, now: wednesday)
        #expect(off == .notMine)
        let other = await makeAssistant(fake).handleOpened("what did I do yesterday", cloudInUse: false, now: wednesday)
        #expect(other == .notMine)
    }

    @MainActor
    @Test func testOpenedListWorksWithOpenShowAndCopyNumbers() async {
        let fake = FakeFileSource(now: wednesday)
        let assistant = makeAssistant(fake)
        _ = await assistant.handleOpened("what files did I open yesterday", cloudInUse: false, now: wednesday)
        let ask = await assistant.handle("open 1", cloudInUse: false)
        #expect((assistant.pendingOpen?.name) == "holiday.png")
        #expect(ask.lines[0].hasPrefix("Open holiday.png"))
        let opened = await fake.opened
        #expect(opened.isEmpty, "Nothing opens before a yes")
        _ = await assistant.handleOpenReply("yes")
        let afterYes = await fake.opened
        #expect(afterYes.map(\.lastPathComponent) == ["holiday.png"])
        _ = await assistant.handle("show 2", cloudInUse: false)
        _ = await assistant.handle("copy 2", cloudInUse: false)
        let (revealed, copied) = (await fake.revealed, await fake.copied)
        #expect(revealed.map(\.lastPathComponent) == ["Tax Return 2025.pdf"])
        #expect(copied.map(\.lastPathComponent) == ["Tax Return 2025.pdf"])
    }

    @MainActor
    @Test func testOpenedWithAnUnclearDateAsksWhichDay() async {
        let outcome = await makeAssistant(FakeFileSource(now: wednesday)).handleOpened("what files did I open on 31/02/2026", cloudInUse: false, now: wednesday)
        #expect(outcome.handled)
        #expect(outcome.lines[0].hasPrefix("I'm not sure which date you mean"), Comment(rawValue: outcome.lines.first ?? ""))
    }

    // MARK: Programs and links (never opened from chat or /search)

    @Test func testProgramsAndLinksAreRecognised() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vexi-prog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, mode: Int = 0o644) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try "x".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            return url
        }
        let home = URL(fileURLWithPath: "/Users/fake")
        let document = try file("notes.pdf", mode: 0o755)
        #expect(FileRules.program(document, home: home) == nil)
        #expect(FileRules.program(try file("Invoice March", mode: 0o755), home: home) == "program")
        #expect(FileRules.program(try file("run.command"), home: home) == "program")
        let link = folder.appendingPathComponent("Report.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: document)
        #expect(FileRules.program(link, home: home) == "link")
        #expect(FileRules.program(URL(fileURLWithPath: "/Users/fake/Downloads/Invoice.pdf.app"), home: home) == "app")
        #expect(FileRules.program(URL(fileURLWithPath: "/Applications/Safari.app"), home: home) == nil)
    }

    @Test func testShownNameCannotHideTheExtension() {
        #expect(FakeFileSource.item("/Users/fake/Downloads/Invoice.pdf.app", .app).displayName == "Invoice.pdf.app")
        #expect(FakeFileSource.item("/Applications/Safari.app", .app).displayName == "Safari")
        #expect(FakeFileSource.item("/Users/fake/a\u{202E}fdp.command").displayName == "afdp.command")
    }

    @MainActor
    @Test func testSearchRevealsAProgramInsteadOfOpeningIt() async {
        let fake = FakeFileSource()
        let assistant = makeAssistant(fake)
        _ = await assistant.openNow(FakeFileSource.item("/Users/fake/Downloads/Invoice.pdf.app", .app))
        let opened = await fake.opened
        let revealed = await fake.revealed
        #expect(opened.isEmpty)
        #expect(revealed.count == 1)
    }
}
