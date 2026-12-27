import Foundation
import Testing

// Milestone 4c: spend maths, GBP caps, the monthly ledger, consent gating, routing and
// the cloud preferences. No network or Keychain is involved.
final class CloudSpendTests {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private let pricing = CloudPricing(promptUSDPerToken: 0.000003, completionUSDPerToken: 0.000015, requestUSD: 0)

    init() {
        suiteName = "com.joerey.vexi.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private var london: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    // MARK: Maths

    @Test func testPromptEstimateIsGenerous() {
        let messages = [ChatMessage(role: .system, content: String(repeating: "a", count: 300)),
                        ChatMessage(role: .user, content: "hi")]
        // 100 + 8 for the first, 1 + 8 for the second.
        #expect(CloudSpend.estimatedPromptTokens(messages) == 117)
        #expect(CloudSpend.estimatedPromptTokens([]) == 0)
    }

    @Test func testWorstCaseUsesPromptReplyLimitAndRequestCharge() {
        let messages = [ChatMessage(role: .user, content: String(repeating: "a", count: 2976))] // 992 + 8 = 1000 tokens
        let worst = CloudSpend.worstCaseUSD(messages: messages, pricing: pricing, replyTokens: 1000)
        #expect(abs((worst) - (1000 * 0.000003 + 1000 * 0.000015)) <= 1e-12)
        let withRequest = CloudPricing(promptUSDPerToken: 0, completionUSDPerToken: 0, requestUSD: 0.01)
        #expect(abs((CloudSpend.worstCaseUSD(messages: messages, pricing: withRequest, replyTokens: 1000)) - (0.01)) <= 1e-12)
    }

    @Test func testReplyLimitNeverExceedsTheModelsOwn() {
        #expect(CloudSpend.replyTokens(for: nil) == CloudSpend.replyTokenLimit)
        let small = CloudModel(id: "m", name: "m", pricing: pricing, contextLength: nil, maxCompletionTokens: 256)
        #expect(CloudSpend.replyTokens(for: small) == 256)
        let big = CloudModel(id: "m", name: "m", pricing: pricing, contextLength: nil, maxCompletionTokens: 100_000)
        #expect(CloudSpend.replyTokens(for: big) == CloudSpend.replyTokenLimit)
    }

    @Test func testConversionUsesTheUsersRate() {
        #expect(abs((CloudSpend.gbp(fromUSD: 1.0, rate: 0.79)) - (0.79)) <= 1e-12)
        #expect(CloudSpend.perMillion(0.000003, rate: 0.8) == 2.4.formatted(.currency(code: "GBP").precision(.fractionLength(2))))
    }

    @Test func testRecordedCostPrefersOpenRoutersFigure() {
        #expect(CloudSpend.costToRecordUSD(reportedUSD: 0.002, worstCaseUSD: 0.05) == 0.002)
        #expect(CloudSpend.costToRecordUSD(reportedUSD: nil, worstCaseUSD: 0.05) == 0.05, "Missing report counts the worst case")
        #expect(CloudSpend.costToRecordUSD(reportedUSD: .nan, worstCaseUSD: 0.05) == 0.05)
        #expect(CloudSpend.costToRecordUSD(reportedUSD: -1, worstCaseUSD: 0.05) == 0)
    }

    @Test func testTypedAmountsAreParsedForAutoSave() {
        #expect(CloudSpend.parseAmount("0.05") == 0.05)
        #expect(CloudSpend.parseAmount(" £5 ") == 5)
        #expect(CloudSpend.parseAmount("0,79") == 0.79)
        #expect(CloudSpend.parseAmount("0") == nil, "Part-way through typing 0.05")
        #expect(CloudSpend.parseAmount("0.") == nil)
        #expect(CloudSpend.parseAmount("-1") == nil)
        #expect(CloudSpend.parseAmount("abc") == nil)
        #expect(CloudSpend.parseAmount("") == nil)
        #expect(CloudSpend.parseAmount("inf") == nil)
    }

    // MARK: Caps

    @Test func testCapsNeedAllThreePositiveValues() {
        #expect(CloudCaps(monthlyGBP: 5, perMessageGBP: 0.05, gbpPerUSD: 0.79) != nil)
        #expect(CloudCaps(monthlyGBP: nil, perMessageGBP: 0.05, gbpPerUSD: 0.79) == nil)
        #expect(CloudCaps(monthlyGBP: 5, perMessageGBP: 0, gbpPerUSD: 0.79) == nil)
        #expect(CloudCaps(monthlyGBP: 5, perMessageGBP: 0.05, gbpPerUSD: -1) == nil)
        #expect(CloudCaps(monthlyGBP: .infinity, perMessageGBP: 0.05, gbpPerUSD: 0.79) == nil)
    }

    @Test func testBothCapsAreEnforcedBeforeSending() throws {
        let caps = try #require(CloudCaps(monthlyGBP: 5, perMessageGBP: 0.05, gbpPerUSD: 0.79))
        #expect(CloudSpend.check(worstCaseGBP: 0.04, spentThisMonthGBP: 1, caps: caps) == .allowed)
        #expect(CloudSpend.check(worstCaseGBP: 0.05, spentThisMonthGBP: 4.95, caps: caps) == .allowed, "Exactly on both caps is allowed")
        #expect(CloudSpend.check(worstCaseGBP: 0.06, spentThisMonthGBP: 0, caps: caps) == .overMessageCap(worstCaseGBP: 0.06))
        #expect(CloudSpend.check(worstCaseGBP: 0.04, spentThisMonthGBP: 4.98, caps: caps) == .overMonthlyCap(worstCaseGBP: 0.04, remainingGBP: 5 - 4.98))
        #expect(CloudSpend.check(worstCaseGBP: 0.01, spentThisMonthGBP: 7, caps: caps) == .overMonthlyCap(worstCaseGBP: 0.01, remainingGBP: 0))
        #expect(CloudSpend.refusal(.allowed) == nil)
        #expect(CloudSpend.refusal(.overMessageCap(worstCaseGBP: 0.06))?.contains("per-message cap") ?? false)
        #expect(CloudSpend.refusal(.overMonthlyCap(worstCaseGBP: 0.04, remainingGBP: 0.02))?.contains("month") ?? false)
    }

    // MARK: Ledger

    @Test func testLedgerAddsWithinAMonthAndResetsOnTheFirst() {
        let october = CloudLedger(month: "2026-10", spentGBP: 0).adding(0.5, at: date(2026, 10, 21), calendar: london)
        #expect(october == CloudLedger(month: "2026-10", spentGBP: 0.5))
        let more = october.adding(0.25, at: date(2026, 10, 31), calendar: london)
        #expect(abs((more.spentGBP) - (0.75)) <= 1e-12)
        let november = more.adding(0.1, at: date(2026, 11, 1), calendar: london)
        #expect(november == CloudLedger(month: "2026-11", spentGBP: 0.1))
        #expect(more.current(at: date(2026, 11, 1), calendar: london).spentGBP == 0)
        #expect(more.adding(-3, at: date(2026, 10, 31), calendar: london) == more, "Negative costs are ignored")
        #expect(CloudLedger.monthKey(for: date(2027, 1, 5), calendar: london) == "2027-01")
    }

    // MARK: Gating and routing

    @Test func testBlockersComeInTheOrderTheUserWouldFixThem() {
        let caps = CloudCaps(monthlyGBP: 5, perMessageGBP: 0.05, gbpPerUSD: 0.79)
        #expect(CloudBlocker.first(hasKey: false, caps: nil, model: nil, pricing: nil) == .noKey)
        #expect(CloudBlocker.first(hasKey: true, caps: nil, model: "m", pricing: pricing) == .noCaps)
        #expect(CloudBlocker.first(hasKey: true, caps: caps, model: nil, pricing: nil) == .noModel)
        #expect(CloudBlocker.first(hasKey: true, caps: caps, model: "m", pricing: nil) == .noModel, "A model with no known price can't be checked")
        #expect(CloudBlocker.first(hasKey: true, caps: caps, model: "m", pricing: pricing) == nil)
    }

    @Test func testLearningAndCommentsAlwaysStayLocal() {
        #expect(ModelRoute.route(for: .chat, cloudInUse: true) == .cloud)
        #expect(ModelRoute.route(for: .chat, cloudInUse: false) == .local)
        #expect(ModelRoute.route(for: .learning, cloudInUse: true) == .local)
        #expect(ModelRoute.route(for: .comment, cloudInUse: true) == .local)
    }

    @MainActor
    private func readyAccount(key: String? = "sk-test") -> (CloudAccount, VexiPreferences, InMemorySecretStore) {
        let preferences = VexiPreferences(defaults: defaults)
        CloudAccount.seedForTests(preferences, expensive: false)
        let secrets = InMemorySecretStore(key)
        return (CloudAccount(preferences: preferences, secrets: secrets), preferences, secrets)
    }

    @MainActor
    @Test func testNothingIsSentBeforeTheDisclosureIsAccepted() {
        let (account, preferences, _) = readyAccount()
        #expect(account.blocker == nil)
        #expect(!account.setEnabled(true), "Turning on needs the disclosure first")
        #expect(!account.isInUse)
        account.acceptDisclosure()
        #expect(account.setEnabled(true))
        #expect(account.isInUse)
        #expect(preferences.isCloudEnabled)
        #expect(preferences.hasCloudConsent)
    }

    @MainActor
    @Test func testCloudCannotTurnOnWithoutAKeyCapsAndModel() {
        let (account, _, _) = readyAccount(key: nil)
        account.acceptDisclosure()
        #expect(account.blocker == .noKey)
        #expect(!account.setEnabled(true))
        #expect(account.saveKey("  sk-test \n"))
        #expect(account.apiKey() == "sk-test", "The key is trimmed before saving")
        account.messageCapGBP = nil
        #expect(account.blocker == .noCaps)
        #expect(!account.setEnabled(true))
        account.messageCapGBP = 0.05
        account.choose(nil)
        #expect(account.blocker == .noModel)
        #expect(!account.setEnabled(true))
        account.choose(FakeCloudClient.cheap)
        #expect(account.setEnabled(true))
        #expect(!account.saveKey("   "), "An empty key isn't saved")
    }

    @MainActor
    @Test func testRemovingTheKeyOrACapTurnsCloudOffAtOnce() {
        let (account, preferences, secrets) = readyAccount()
        account.acceptDisclosure()
        account.setEnabled(true)
        var changes = 0
        account.onChange = { changes += 1 }
        account.removeKey()
        #expect(secrets.read() == nil)
        #expect(!account.isEnabled)
        #expect(!preferences.isCloudEnabled)
        #expect(changes > 0, "The companion's cloud mark is told")

        let (second, _, _) = readyAccount()
        second.acceptDisclosure()
        second.setEnabled(true)
        second.monthlyCapGBP = nil
        #expect(!second.isEnabled)
    }

    @MainActor
    @Test func testSavedSettingIsIgnoredWhenTheKeyHasGone() {
        let preferences = VexiPreferences(defaults: defaults)
        CloudAccount.seedForTests(preferences, expensive: false)
        preferences.hasCloudConsent = true
        preferences.isCloudEnabled = true
        let account = CloudAccount(preferences: preferences, secrets: InMemorySecretStore(nil))
        #expect(!account.isEnabled)
        #expect(!account.isInUse)
        #expect(!preferences.isCloudEnabled)
    }

    @Test func testOldMemorySwitchIsClearedAtStartup() {
        defaults.set(true, forKey: "cloud.memoryConsent")
        defaults.set(true, forKey: "cloud.sendsMemories")
        _ = VexiPreferences(defaults: defaults)
        #expect(defaults.object(forKey: "cloud.memoryConsent") == nil)
        #expect(defaults.object(forKey: "cloud.sendsMemories") == nil)
    }

    @MainActor
    @Test func testSpendIsRecordedInPoundsAndCanBeReset() {
        var now = date(2026, 10, 21)
        let preferences = VexiPreferences(defaults: defaults)
        CloudAccount.seedForTests(preferences, expensive: false)
        let account = CloudAccount(preferences: preferences, secrets: InMemorySecretStore("k"), now: { now })
        account.record(usd: 0.5)
        #expect(abs((account.spentThisMonthGBP) - (0.4)) <= 1e-12, "Seeded rate is 0.8")
        #expect(abs((account.lastReplyGBP ?? 0) - (0.4)) <= 1e-12)
        #expect(abs((preferences.cloudLedger.spentGBP) - (0.4)) <= 1e-12)
        now = date(2026, 11, 2)
        #expect(account.spentThisMonthGBP == 0, "A new month starts at zero")
        account.record(usd: 0.25)
        account.resetSpend()
        #expect(account.spentThisMonthGBP == 0)
        #expect(account.lastReplyGBP == nil)
    }

    @MainActor
    @Test func testRefreshedListUpdatesTheSavedPrice() {
        let (account, preferences, _) = readyAccount()
        let repriced = CloudModel(id: FakeCloudClient.cheap.id, name: "Fake Cheap", pricing: pricing,
                                  contextLength: nil, maxCompletionTokens: 512)
        account.updatePricing(from: [FakeCloudClient.expensive, repriced])
        #expect(account.pricing == pricing)
        #expect(preferences.cloudPricing == pricing)
        #expect((account.chosenModel?.maxCompletionTokens) == 512)
    }

    // MARK: Preferences

    @Test func testCloudPreferencesDefaultOffAndPersist() {
        let first = VexiPreferences(defaults: defaults)
        #expect(!first.isCloudEnabled, "Cloud chat is off until the user turns it on")
        #expect(!first.hasCloudConsent)
        #expect(first.cloudDeniesTraining, "No-training is on by default")
        #expect(first.cloudModel == nil)
        #expect(first.cloudPricing == nil)
        #expect(first.cloudMonthlyCapGBP == nil)
        #expect(first.cloudMessageCapGBP == nil)
        #expect(first.cloudGBPPerUSD == nil)
        #expect(first.cloudLedger.spentGBP == 0)

        first.cloudModel = "a/b"
        first.cloudPricing = pricing
        first.cloudMonthlyCapGBP = 5
        first.cloudGBPPerUSD = 0.79
        first.cloudDeniesTraining = false
        first.cloudLedger = CloudLedger(month: "2026-10", spentGBP: 1.25)
        let second = VexiPreferences(defaults: defaults)
        #expect(second.cloudModel == "a/b")
        #expect(second.cloudPricing == pricing)
        #expect(second.cloudMonthlyCapGBP == 5)
        #expect(second.cloudGBPPerUSD == 0.79)
        #expect(!second.cloudDeniesTraining)
        #expect(second.cloudLedger == CloudLedger(month: "2026-10", spentGBP: 1.25))

        second.cloudMonthlyCapGBP = nil
        second.cloudModel = nil
        #expect(VexiPreferences(defaults: defaults).cloudMonthlyCapGBP == nil)
        #expect(VexiPreferences(defaults: defaults).cloudModel == nil)
    }

    @Test func testInvalidStoredCapsAreIgnored() {
        defaults.set(-5.0, forKey: "cloud.monthlyCapGBP")
        defaults.set(0.0, forKey: "cloud.gbpPerUSD")
        let preferences = VexiPreferences(defaults: defaults)
        #expect(preferences.cloudMonthlyCapGBP == nil)
        #expect(preferences.cloudGBPPerUSD == nil)
    }

    @MainActor
    @Test func testTheAPIKeyIsNeverStoredInPreferences() {
        let preferences = VexiPreferences(defaults: defaults)
        CloudAccount.seedForTests(preferences, expensive: false)
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("cloud.") }
        #expect(!stored.keys.contains { $0.localizedCaseInsensitiveContains("key") })
        #expect(!stored.values.contains { "\($0)".contains("fake-key") })
    }
}
