import Foundation
import Observation

// Milestone 4c spending safeguards: GBP caps, the worst-case cost of a message, and the
// month's spend. All money is converted from USD with a rate the user sets, so there's
// no exchange-rate network call.
struct CloudCaps: Equatable, Sendable {
    let monthlyGBP: Double
    let perMessageGBP: Double
    let gbpPerUSD: Double

    // nil unless all three are set to positive, finite numbers.
    init?(monthlyGBP: Double?, perMessageGBP: Double?, gbpPerUSD: Double?) {
        guard let monthlyGBP, let perMessageGBP, let gbpPerUSD,
              [monthlyGBP, perMessageGBP, gbpPerUSD].allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        self.monthlyGBP = monthlyGBP
        self.perMessageGBP = perMessageGBP
        self.gbpPerUSD = gbpPerUSD
    }
}

enum CloudSpend {
    // Every cloud request sets this reply limit, so the worst case is real.
    static let replyTokenLimit = 1024

    enum Decision: Equatable {
        case allowed
        case overMessageCap(worstCaseGBP: Double)
        case overMonthlyCap(worstCaseGBP: Double, remainingGBP: Double)
    }

    // A deliberately high guess at the prompt's size: about three characters per token,
    // plus a little for each message's framing. Real tokenisers usually give fewer.
    static func estimatedPromptTokens(_ messages: [ChatMessage]) -> Int {
        var total = 0
        for message in messages {
            let characters = Double(message.content.count)
            total += Int((characters / 3).rounded(.up)) + 8
        }
        return total
    }

    static func replyTokens(for model: CloudModel?) -> Int {
        guard let limit = model?.maxCompletionTokens, limit > 0 else { return replyTokenLimit }
        return min(replyTokenLimit, limit)
    }

    static func worstCaseUSD(messages: [ChatMessage], pricing: CloudPricing, replyTokens: Int) -> Double {
        Double(estimatedPromptTokens(messages)) * pricing.promptUSDPerToken
            + Double(replyTokens) * pricing.completionUSDPerToken
            + pricing.requestUSD
    }

    static func gbp(fromUSD usd: Double, rate: Double) -> Double {
        usd * rate
    }

    // Rounding slack, a millionth of a penny, so a message exactly on a cap isn't refused.
    static let tolerance = 1e-8

    // Refuses a message whose worst case would pass either cap.
    static func check(worstCaseGBP: Double, spentThisMonthGBP: Double, caps: CloudCaps) -> Decision {
        if worstCaseGBP > caps.perMessageGBP + tolerance { return .overMessageCap(worstCaseGBP: worstCaseGBP) }
        let remaining = max(0, caps.monthlyGBP - spentThisMonthGBP)
        if worstCaseGBP > remaining + tolerance { return .overMonthlyCap(worstCaseGBP: worstCaseGBP, remainingGBP: remaining) }
        return .allowed
    }

    static func refusal(_ decision: Decision) -> String? {
        switch decision {
        case .allowed:
            return nil
        case .overMessageCap(let worst):
            return "Not sent: this message could cost up to \(pounds(worst)), over your per-message cap. Raise the cap in Settings, start a shorter conversation, or use the local model."
        case .overMonthlyCap(let worst, let remaining):
            return "Not sent: this message could cost up to \(pounds(worst)), and only \(pounds(remaining)) is left of this month's cap. Raise the cap in Settings or use the local model."
        }
    }

    // The cost to count after a reply: OpenRouter's figure when it reports one (never
    // less than zero), otherwise the worst case.
    static func costToRecordUSD(reportedUSD: Double?, worstCaseUSD: Double) -> Double {
        guard let reportedUSD, reportedUSD.isFinite else { return worstCaseUSD }
        return max(0, reportedUSD)
    }

    // A typed amount such as "0.05", "£5" or "0,79": positive and finite, or nil.
    static func parseAmount(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        cleaned = cleaned.replacingOccurrences(of: "£", with: "").replacingOccurrences(of: "$", with: "")
        cleaned = cleaned.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite, value > 0 else { return nil }
        return value
    }

    static func pounds(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "under £0.01" }
        return value.formatted(.currency(code: "GBP").precision(.fractionLength(2)))
    }

    // Price per million tokens, for the model picker.
    static func perMillion(_ usdPerToken: Double, rate: Double?) -> String {
        let usd = usdPerToken * 1_000_000
        guard let rate else { return usd.formatted(.currency(code: "USD").precision(.fractionLength(2))) }
        return gbp(fromUSD: usd, rate: rate).formatted(.currency(code: "GBP").precision(.fractionLength(2)))
    }
}

// The month's spend in GBP, reset when a new calendar month starts.
struct CloudLedger: Equatable, Sendable {
    var month: String
    var spentGBP: Double

    static func monthKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    // This month's view of the ledger: a stored total from an earlier month counts as nothing.
    func current(at date: Date, calendar: Calendar = .current) -> CloudLedger {
        let now = Self.monthKey(for: date, calendar: calendar)
        return month == now ? self : CloudLedger(month: now, spentGBP: 0)
    }

    func adding(_ gbp: Double, at date: Date, calendar: Calendar = .current) -> CloudLedger {
        var ledger = current(at: date, calendar: calendar)
        if gbp.isFinite, gbp > 0 { ledger.spentGBP += gbp }
        return ledger
    }
}

// What stops cloud chat being turned on or used, in the order the user would fix it.
enum CloudBlocker: Equatable, Sendable {
    case noKey
    case noCaps
    case noModel

    var message: String {
        switch self {
        case .noKey: "Add your OpenRouter API key first."
        case .noCaps: "Set the exchange rate and both spending caps first."
        case .noModel: "Choose a cloud model first."
        }
    }

    static func first(hasKey: Bool, caps: CloudCaps?, model: String?, pricing: CloudPricing?) -> CloudBlocker? {
        if !hasKey { return .noKey }
        if caps == nil { return .noCaps }
        if model?.isEmpty ?? true || pricing == nil { return .noModel }
        return nil
    }
}

// Which model each job uses. Only chat may go to the cloud; learning and comments
// always stay on the local model (the user's decision, 21 October 2026).
enum ModelRoute: Equatable, Sendable {
    enum Job { case chat, learning, comment }

    case local
    case cloud

    static func route(for job: Job, cloudInUse: Bool) -> ModelRoute {
        job == .chat && cloudInUse ? .cloud : .local
    }
}

// The cloud settings, the API key's presence and the month's spend, shared by Settings,
// the chat, the menu and the companion's cloud mark. Cloud chat is off by default and
// is used only after the disclosure is accepted, with a key, caps and a priced model.
@MainActor
@Observable
final class CloudAccount {
    static let fakeCloudArgument = "--vexi-fake-cloud"
    static let fakeExpensiveArgument = "--vexi-fake-cloud-expensive"

    private(set) var isEnabled: Bool
    private(set) var hasConsent: Bool
    private(set) var hasKey: Bool
    private(set) var model: String?
    private(set) var modelName: String?
    private(set) var pricing: CloudPricing?
    private(set) var maxCompletionTokens: Int?
    private(set) var ledger: CloudLedger
    private(set) var lastReplyGBP: Double?

    var deniesTraining: Bool {
        didSet { preferences.cloudDeniesTraining = deniesTraining }
    }

    var monthlyCapGBP: Double? {
        didSet { preferences.cloudMonthlyCapGBP = monthlyCapGBP; turnOffIfBlocked() }
    }

    var messageCapGBP: Double? {
        didSet { preferences.cloudMessageCapGBP = messageCapGBP; turnOffIfBlocked() }
    }

    var gbpPerUSD: Double? {
        didSet { preferences.cloudGBPPerUSD = gbpPerUSD; turnOffIfBlocked() }
    }

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let now: () -> Date

    init(preferences: VexiPreferences, secrets: any SecretStore, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences
        self.secrets = secrets
        self.now = now
        isEnabled = preferences.isCloudEnabled
        hasConsent = preferences.hasCloudConsent
        hasKey = secrets.read() != nil
        model = preferences.cloudModel
        modelName = preferences.cloudModelName
        pricing = preferences.cloudPricing
        maxCompletionTokens = preferences.cloudMaxCompletionTokens
        ledger = preferences.cloudLedger.current(at: now())
        lastReplyGBP = preferences.cloudLastReplyGBP
        deniesTraining = preferences.cloudDeniesTraining
        monthlyCapGBP = preferences.cloudMonthlyCapGBP
        messageCapGBP = preferences.cloudMessageCapGBP
        gbpPerUSD = preferences.cloudGBPPerUSD
        // A setting saved before the key was removed elsewhere never sends anything.
        turnOffIfBlocked()
    }

    var caps: CloudCaps? {
        CloudCaps(monthlyGBP: monthlyCapGBP, perMessageGBP: messageCapGBP, gbpPerUSD: gbpPerUSD)
    }

    var blocker: CloudBlocker? {
        CloudBlocker.first(hasKey: hasKey, caps: caps, model: model, pricing: pricing)
    }

    // True when the next chat reply goes to the cloud.
    var isInUse: Bool {
        isEnabled && hasConsent && blocker == nil
    }

    var spentThisMonthGBP: Double {
        ledger.current(at: now()).spentGBP
    }

    var displayModel: String {
        modelName ?? model ?? "none"
    }

    // Turning on needs the disclosure accepted first (the view shows it) and nothing blocking.
    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        if enabled, !hasConsent || blocker != nil { return false }
        guard isEnabled != enabled else { return true }
        isEnabled = enabled
        preferences.isCloudEnabled = enabled
        onChange?()
        return true
    }

    func acceptDisclosure() {
        hasConsent = true
        preferences.hasCloudConsent = true
    }

    func apiKey() -> String? {
        secrets.read()
    }

    @discardableResult
    func saveKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, secrets.save(trimmed) else { return false }
        hasKey = true
        onChange?()
        return true
    }

    // Removing the key turns cloud chat off at once.
    func removeKey() {
        secrets.delete()
        hasKey = secrets.read() != nil
        turnOffIfBlocked()
        onChange?()
    }

    func choose(_ cloudModel: CloudModel?) {
        model = cloudModel?.id
        modelName = cloudModel?.name
        pricing = cloudModel?.pricing
        maxCompletionTokens = cloudModel?.maxCompletionTokens
        preferences.cloudModel = model
        preferences.cloudModelName = modelName
        preferences.cloudPricing = pricing
        preferences.cloudMaxCompletionTokens = maxCompletionTokens
        turnOffIfBlocked()
        onChange?()
    }

    // Keeps the saved price current when the model list is refreshed.
    func updatePricing(from models: [CloudModel]) {
        guard let model, let match = models.first(where: { $0.id == model }) else { return }
        choose(match)
    }

    var chosenModel: CloudModel? {
        guard let model, let pricing else { return nil }
        return CloudModel(id: model, name: displayModel, pricing: pricing, contextLength: nil,
                          maxCompletionTokens: maxCompletionTokens)
    }

    func record(usd: Double) {
        guard let rate = gbpPerUSD else { return }
        let gbp = CloudSpend.gbp(fromUSD: usd, rate: rate)
        ledger = ledger.adding(gbp, at: now())
        lastReplyGBP = gbp
        preferences.cloudLedger = ledger
        preferences.cloudLastReplyGBP = gbp
    }

    func resetSpend() {
        ledger = CloudLedger(month: CloudLedger.monthKey(for: now()), spentGBP: 0)
        lastReplyGBP = nil
        preferences.cloudLedger = ledger
        preferences.cloudLastReplyGBP = nil
    }

    private func turnOffIfBlocked() {
        guard isEnabled, blocker != nil || !hasConsent else { return }
        isEnabled = false
        preferences.isCloudEnabled = false
        onChange?()
    }

    // UI tests: a ready-to-enable setup in the isolated test preferences, with a fake key
    // in memory. The disclosure still has to be accepted in Settings.
    static func seedForTests(_ preferences: VexiPreferences, expensive: Bool) {
        let model = expensive ? FakeCloudClient.expensive : FakeCloudClient.cheap
        preferences.cloudModel = model.id
        preferences.cloudModelName = model.name
        preferences.cloudPricing = model.pricing
        preferences.cloudMaxCompletionTokens = model.maxCompletionTokens
        preferences.cloudGBPPerUSD = 0.8
        preferences.cloudMonthlyCapGBP = 5
        preferences.cloudMessageCapGBP = 0.05
    }
}
