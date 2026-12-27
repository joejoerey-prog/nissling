import Foundation
import Testing

struct ExclusionListTests {
    @Test func testBuiltInsAreExcludedByDefaultIgnoringCase() {
        let list = ExclusionList()
        #expect(list.isExcluded("com.1password.1password"))
        #expect(list.isExcluded("COM.APPLE.KEYCHAINACCESS"))
        #expect(list.isExcluded("com.apple.systempreferences"))
        #expect(!list.isExcluded("com.apple.TextEdit"))
    }

    @Test func testAddedAppIsExcludedAndListedAfterBuiltIns() {
        var list = ExclusionList()
        list.add("com.example.bank")
        #expect(list.isExcluded("com.example.bank"))
        let apps = list.apps { $0 == "com.example.bank" ? "Bank" : nil }
        #expect(apps.last == ExclusionList.App(bundleID: "com.example.bank", name: "Bank", isBuiltIn: false))
        #expect(apps.filter(\.isBuiltIn).count == ExclusionList.builtIn.count)
    }

    @Test func testUnknownAppNameFallsBackToBundleID() {
        var list = ExclusionList()
        list.add("com.example.unknown")
        #expect((list.apps { _ in nil }.last?.name) == "com.example.unknown")
    }

    @Test func testRemovingAndReaddingABuiltIn() {
        var list = ExclusionList()
        list.remove("com.bitwarden.desktop")
        #expect(!list.isExcluded("com.bitwarden.desktop"))
        #expect(!list.apps { _ in nil }.contains { $0.bundleID == "com.bitwarden.desktop" })
        #expect(list.added.isEmpty, "A built-in is never copied into the user's list")
        list.add("com.bitwarden.desktop")
        #expect(list.isExcluded("com.bitwarden.desktop"))
        #expect(list.removedBuiltIns.isEmpty)
    }

    @Test func testDuplicatesAndEmptyIDsAreIgnored() {
        var list = ExclusionList()
        list.add("com.example.bank")
        list.add("com.example.bank")
        list.add("")
        #expect(list.added == ["com.example.bank"])
        list.remove("com.example.bank")
        #expect(!list.isExcluded("com.example.bank"))
    }

    // Title words (5b): the bank rule and private browser windows.
    @Test func testTitleWordsAndPrivateWindowsAreExcluded() {
        var list = ExclusionList()
        #expect(list.isExcluded(title: "Private Browsing — Safari"))
        #expect(list.isExcluded(title: "New Incognito Tab"))
        #expect(!list.isExcluded(title: "Big Bank – Sign in"))
        list.addTitleWord("big bank")
        #expect(list.isExcluded(title: "Big Bank – Sign in"), "Matching ignores case")
        #expect(!list.isExcluded(title: "Notes.txt"))
    }

    @Test func testTitleWordsAreTrimmedDeduplicatedAndRemovable() {
        var list = ExclusionList()
        list.addTitleWord("  Big Bank ")
        list.addTitleWord("BIG BANK")
        list.addTitleWord("x")
        list.addTitleWord("   ")
        #expect(list.titleWords == ["Big Bank"])
        list.removeTitleWord("Big Bank")
        #expect(list.titleWords.isEmpty)
    }

    @Test func testReasonNamesTheRuleThatMatched() {
        var list = ExclusionList()
        list.addTitleWord("monzo")
        #expect(list.reason(bundleID: "com.1password.1password", title: "Vault") == .app)
        #expect(list.reason(bundleID: "org.mozilla.firefox", title: "News — Private Browsing") == .privateWindow("Private Browsing"))
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Monzo – Home") == .titleWord("monzo"))
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Weather") == nil)
        #expect(list.reason(bundleID: "com.apple.Safari", title: nil) == nil)
    }

    // 5e (R2): private-mode titles in English, French, German, Spanish and Italian, as
    // Firefox (macOS form) and Chromium write them.
    @Test(arguments: [
        "News — Mozilla Firefox — Private Browsing",
        "Actualités — Mozilla Firefox — Navigation privée de Mozilla Firefox",
        "Nachrichten — Mozilla Firefox – Privater Modus",
        "Noticias — Mozilla Firefox — Navegación privada",
        "Notizie — Mozilla Firefox — Navigazione anonima",
        "News (Incognito)",
        "Actualités (Navigation privée)",
        "Nachrichten (anonym)",
        "Noticias (incógnito)",
        "Notizie (In incognito)",
        "News - Personal - Microsoft Edge [InPrivate]",
    ])
    func testPrivateWindowsAreExcludedInFiveLanguages(title: String) {
        let list = ExclusionList()
        #expect(list.isExcluded(title: title), "Must exclude \(title)")
    }

    @Test(arguments: [
        "Private Lessons — Pricing",
        "Anonymous feedback form",
        "Anonymisierte Daten.xlsx",
        "Navigation — Apple Maps",
        "Privacy Policy",
    ])
    func testOrdinaryTitlesWithSimilarWordsAreNotExcluded(title: String) {
        let list = ExclusionList()
        #expect(!list.isExcluded(title: title), "Must not exclude \(title)")
    }

    // Website domains (5g).
    @Test func testDomainsStartEmptyAndNothingIsExcludedByHost() {
        let list = ExclusionList()
        #expect(list.domains.isEmpty, "No domain is excluded by default")
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Home", host: "www.natwest.com") == nil)
    }

    @Test(arguments: ["natwest.com", "www.natwest.com", "secure.online.natwest.com", "WWW.NatWest.COM", "natwest.com."])
    func testADomainCoversItselfAndSubdomains(host: String) {
        var list = ExclusionList()
        list.addDomain("natwest.com")
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Home", host: host) == .domain, Comment(rawValue: host))
    }

    @Test(arguments: ["notnatwest.com", "natwest.com.evil.example", "natwest.co.uk", "example.com"])
    func testADomainDoesNotCoverOtherHosts(host: String) {
        var list = ExclusionList()
        list.addDomain("natwest.com")
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Home", host: host) == nil, Comment(rawValue: host))
    }

    @Test func testADomainExcludesWhateverTheTitleSays() {
        var list = ExclusionList()
        list.addDomain("examplebank.co.uk")
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Welcome", host: "secure.examplebank.co.uk") == .domain)
        #expect(list.reason(bundleID: "com.apple.Safari", title: "Welcome", host: nil) == nil, "Without an address, only the title rules apply")
        #expect(list.reason(bundleID: "com.1password.1password", title: nil, host: "examplebank.co.uk") == .app, "An excluded app still reports the app rule first")
    }

    @Test func testDomainsAreNormalisedFromWhatTheUserTypesOrPastes() {
        #expect(ExclusionList.normalisedDomain("natwest.com") == "natwest.com")
        #expect(ExclusionList.normalisedDomain("  NatWest.com ") == "natwest.com")
        #expect(ExclusionList.normalisedDomain("www.natwest.com") == "natwest.com")
        #expect(ExclusionList.normalisedDomain("https://www.natwest.com/personal?x=1#top") == "natwest.com")
        #expect(ExclusionList.normalisedDomain("http://user@secure.bank.co.uk:8443/login") == "secure.bank.co.uk")
        #expect(ExclusionList.normalisedDomain("natwest.com.") == "natwest.com")
    }

    @Test(arguments: ["", "natwest", "nat west.com", ".com", "natwest..com", "-bank.com", "bank_x.com", "https://"])
    func testBadDomainsAreRefused(bad: String) {
        #expect(ExclusionList.normalisedDomain(bad) == nil, "Must refuse \(bad)")
    }

    @Test func testDomainsAreDeduplicatedAndRemovable() {
        var list = ExclusionList()
        list.addDomain("natwest.com")
        list.addDomain("https://www.NATWEST.com/")
        list.addDomain("not a domain")
        #expect(list.domains == ["natwest.com"])
        list.removeDomain("natwest.com")
        #expect(list.domains.isEmpty)
    }

    @Test func testTheDomainReasonNeverNamesTheDomainOrAddress() {
        #expect(AwarenessDiagnostics.describe(ExclusionList.Reason.domain) == "Excluded: domain rule.")
    }
}
