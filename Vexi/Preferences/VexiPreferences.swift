import CoreGraphics
import Foundation

// Persists the companion's position, opacity, click-through, visibility, animation pause
// chat settings (model and personality), memory, awareness and cloud-model settings.
// The OpenRouter API key is never stored here; it lives in the Keychain.
final class VexiPreferences {
    static let opacityPresets: [Double] = [1.0, 0.85, 0.70, 0.55, 0.40]
    static let defaultOpacity = 1.0

    // UI tests pass these launch arguments so they never read or alter the user's settings.
    static let testPreferencesArgument = "--vexi-test-preferences"
    static let resetPreferencesArgument = "--vexi-reset-preferences"
    static let testSuiteName = "com.joerey.vexi.testing"
    // Test launches never show the first-run look choice unless they pass this too (Milestone 21d).
    // Existing user under test: no reset, a suite that already has settings. New install: reset.
    static let firstRunArgument = "--vexi-first-run"

    private enum Key {
        static let positionX = "companion.position.x"
        static let positionY = "companion.position.y"
        static let opacity = "companion.opacity"
        static let clickThrough = "companion.clickThrough"
        static let hidden = "companion.hidden"
        static let animationPaused = "companion.animationPaused"
        static let wander = "companion.wander"
        static let look = "companion.look"
        static let lookChosen = "companion.lookChosen"
        static let name = "companion.name"
        static let tasksEnabled = "tasks.enabled"
        static let settingsTab = "settings.tab"
        static let tasksTimeoutMinutes = "tasks.timeoutMinutes"
        static let weatherEnabled = "weather.enabled"
        static let healthEnabled = "health.enabled"
        static let weatherPlaceName = "weather.placeName"
        static let weatherLatitude = "weather.latitude"
        static let weatherLongitude = "weather.longitude"
        static let weatherLastAttempt = "weather.lastAttempt"
        static let triageEnabled = "triage.enabled"
        static let triageLastRun = "triage.lastRun"
        static let triageDrafts = "triage.drafts"
        static let triageFlags = "triage.flags"
        static let triageTodos = "triage.todos"
        static let chatModel = "chat.model"
        static let personalityEnabled = "chat.personalityEnabled"
        static let cleanLanguage = "chat.cleanLanguage"
        static let webLookupEnabled = "lookup.enabled"
        static let calendarEnabled = "calendar.enabled"
        static let calendarWriteEnabled = "calendar.writeEnabled"
        static let mailEnabled = "mail.enabled"
        static let autoMailFetch = "mail.autoFetch"
        static let fileHelpEnabled = "files.enabled"
        static let safariHistoryEnabled = "safari.enabled"
        static let appleNotesEnabled = "notes.enabled"
        static let noteFactsEnabled = "notes.facts.enabled"
        static let safariArchiveEnabled = "safari.archive.enabled"
        static let safariArchiveThrough = "safari.archive.through"
        static let fileHelpFolders = "files.folders"
        static let fileHelpNoise = "files.noise"
        static let memoryFolderBookmark = "memory.folderBookmark"
        static let learningEnabled = "memory.learning"
        static let profileEnabled = "profile.enabled"
        static let dailyNotesEnabled = "dailyNotes.enabled"
        static let tidyEnabled = "tidy.enabled"
        static let clipsEnabled = "clips.enabled"
        static let askDailyEnabled = "askDaily.enabled"
        static let askDailyLastAsked = "askDaily.lastAsked"
        static let inboxTriageEnabled = "inboxTriage.enabled"
        static let awarenessEnabled = "awareness.enabled"
        static let excludedApps = "awareness.excludedApps"
        static let removedBuiltInExclusions = "awareness.removedBuiltInExclusions"
        static let windowTitles = "awareness.windowTitles"
        static let screenText = "awareness.screenText"
        static let vision = "awareness.vision"
        static let historyEnabled = "history.enabled"
        static let listening = "listen.enabled"
        static let historyRetention = "history.retentionDays"
        static let historyArchive = "history.archive"
        static let historyArchiveWritten = "history.archiveLastWritten"
        static let visionModel = "awareness.visionModel"
        static let learningModel = "memory.learningModel"
        static let excludedTitleWords = "awareness.excludedTitleWords"
        static let excludedDomains = "awareness.excludedDomains"
        static let commentsEnabled = "comments.enabled"
        static let commentFrequency = "comments.frequency"
        static let cloudEnabled = "cloud.enabled"
        static let cloudConsent = "cloud.consent"
        static let cloudModel = "cloud.model"
        static let cloudModelName = "cloud.modelName"
        static let cloudPricing = "cloud.pricing"
        static let cloudMaxCompletionTokens = "cloud.maxCompletionTokens"
        static let cloudDeniesTraining = "cloud.deniesTraining"
        static let cloudMonthlyCap = "cloud.monthlyCapGBP"
        static let cloudMessageCap = "cloud.messageCapGBP"
        static let cloudRate = "cloud.gbpPerUSD"
        static let cloudSpendMonth = "cloud.spendMonth"
        static let cloudSpendGBP = "cloud.spendGBP"
        static let cloudLastReply = "cloud.lastReplyGBP"
    }

    private let defaults: UserDefaults
    // The defaults domain the settings live in, for export (Milestone 11e).
    private let domainName: String

    init(defaults: UserDefaults, domainName: String = Bundle.main.bundleIdentifier ?? "com.joerey.vexi") {
        self.defaults = defaults
        self.domainName = domainName
        // Memories never go to the cloud (D4). Clear the old switch and consent, even from an imported file.
        ["cloud.memoryConsent", "cloud.sendsMemories"].forEach(defaults.removeObject)
    }

    func exportSettings() throws -> Data {
        try SettingsTransfer.export(from: defaults, domainName: domainName)
    }

    // Returns how many settings were applied.
    func importSettings(from data: Data) throws -> Int {
        SettingsTransfer.apply(try SettingsTransfer.read(data), to: defaults)
    }

    static func forLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) -> VexiPreferences {
        guard arguments.contains(testPreferencesArgument),
              let defaults = UserDefaults(suiteName: testSuiteName) else {
            let real = VexiPreferences(defaults: .standard)
            _ = real.beginLaunchLookCheck(isTestLaunch: false, firstRunRequested: false)
            return real
        }
        // Reset is honoured only for the isolated test suite.
        if arguments.contains(resetPreferencesArgument) {
            defaults.removePersistentDomain(forName: testSuiteName)
        }
        let preferences = VexiPreferences(defaults: defaults, domainName: testSuiteName)
        // Before the look argument below writes anything, so a reset suite still counts as new.
        _ = preferences.beginLaunchLookCheck(isTestLaunch: true, firstRunRequested: arguments.contains(firstRunArgument))
        // The look is set from the launch arguments only for the isolated test suite.
        if let look = CharacterLook.requested(in: arguments) {
            defaults.set(look.rawValue, forKey: Key.look)
        }
        return preferences
    }

    // Milestone 21d: whether this launch shows the first-run look choice. Set by beginLaunchLookCheck.
    private(set) var needsFirstRunLookChoice = false

    // Call once at launch, before anything else writes preferences. Marker `companion.lookChosen`:
    // absent = existing user (never asked), false = new install with the choice pending (ask every
    // launch), true = chosen. A new install is a defaults domain with no entries.
    @discardableResult
    func beginLaunchLookCheck(isTestLaunch: Bool, firstRunRequested: Bool) -> Bool {
        needsFirstRunLookChoice = false
        if isTestLaunch && !firstRunRequested { return false }
        if (defaults.persistentDomain(forName: domainName) ?? [:]).isEmpty {
            defaults.set(false, forKey: Key.lookChosen)
            defaults.set(true, forKey: Key.cleanLanguage)
        }
        needsFirstRunLookChoice = defaults.object(forKey: Key.lookChosen) as? Bool == false
        return needsFirstRunLookChoice
    }

    // The first-run panel and Settings both choose through this.
    func chooseLook(_ look: CharacterLook) {
        characterLook = look
        defaults.set(true, forKey: Key.lookChosen)
        needsFirstRunLookChoice = false
    }

    // Snaps any stored or requested value to the nearest preset; invalid values become opaque.
    static func nearestPreset(to value: Double) -> Double {
        guard value.isFinite else { return defaultOpacity }
        return opacityPresets.min { abs($0 - value) < abs($1 - value) } ?? defaultOpacity
    }

    // Milestone 21: the companion's look. A missing or unknown value is the original egg.
    var characterLook: CharacterLook {
        get { defaults.string(forKey: Key.look).flatMap(CharacterLook.init(rawValue:)) ?? .defaultLook }
        set { defaults.set(newValue.rawValue, forKey: Key.look) }
    }

    // Milestone 21e: the name the user gave the companion. Every read is checked again, so an
    // imported or hand-edited value that breaks the rules is "Vexi". An empty or invalid
    // value written here clears the setting.
    var companionName: String {
        get { CompanionName.resolved(defaults.string(forKey: Key.name)) }
        set {
            if let name = CompanionName.validated(newValue) {
                defaults.set(name, forKey: Key.name)
            } else {
                defaults.removeObject(forKey: Key.name)
            }
        }
    }

    var position: CGPoint? {
        get {
            guard let x = defaults.object(forKey: Key.positionX) as? Double,
                  let y = defaults.object(forKey: Key.positionY) as? Double,
                  x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }
        set {
            if let newValue, newValue.x.isFinite, newValue.y.isFinite {
                defaults.set(Double(newValue.x), forKey: Key.positionX)
                defaults.set(Double(newValue.y), forKey: Key.positionY)
            } else {
                defaults.removeObject(forKey: Key.positionX)
                defaults.removeObject(forKey: Key.positionY)
            }
        }
    }

    var opacity: Double {
        get {
            guard let stored = defaults.object(forKey: Key.opacity) as? Double else { return Self.defaultOpacity }
            return Self.nearestPreset(to: stored)
        }
        set { defaults.set(Self.nearestPreset(to: newValue), forKey: Key.opacity) }
    }

    var isClickThroughEnabled: Bool {
        get { defaults.bool(forKey: Key.clickThrough) }
        set { defaults.set(newValue, forKey: Key.clickThrough) }
    }

    var isHidden: Bool {
        get { defaults.bool(forKey: Key.hidden) }
        set { defaults.set(newValue, forKey: Key.hidden) }
    }

    var isAnimationPaused: Bool {
        get { defaults.bool(forKey: Key.animationPaused) }
        set { defaults.set(newValue, forKey: Key.animationPaused) }
    }

    // Milestone 3b: Vexi walks a little by itself now and then. On by default (L1).
    var isWanderEnabled: Bool {
        get { defaults.object(forKey: Key.wander) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.wander) }
    }

    // The Settings tab last shown, by its label.
    var settingsTab: String? {
        get { defaults.string(forKey: Key.settingsTab) }
        set { defaults.set(newValue, forKey: Key.settingsTab) }
    }

    // Milestone 11c: running the user's own scripts. Off until switched on.
    var isTasksEnabled: Bool {
        get { defaults.bool(forKey: Key.tasksEnabled) }
        set { defaults.set(newValue, forKey: Key.tasksEnabled) }
    }

    // How long a task may run before it is stopped: 5 minutes unless changed, 1 to 60.
    static let defaultTaskTimeoutMinutes = 5
    var taskTimeoutMinutes: Int {
        get { min(max(defaults.object(forKey: Key.tasksTimeoutMinutes) as? Int ?? Self.defaultTaskTimeoutMinutes, 1), 60) }
        set { defaults.set(min(max(newValue, 1), 60), forKey: Key.tasksTimeoutMinutes) }
    }

    // Milestone 11d: Mac health jabs in the bubble. Off until switched on.
    var isHealthEnabled: Bool {
        get { defaults.bool(forKey: Key.healthEnabled) }
        set { defaults.set(newValue, forKey: Key.healthEnabled) }
    }

    // Milestone 10a: the weather in the bubble. Off until switched on (the scope's rule).
    var isWeatherEnabled: Bool {
        get { defaults.bool(forKey: Key.weatherEnabled) }
        set { defaults.set(newValue, forKey: Key.weatherEnabled) }
    }

    // The place, looked up once when saved; nil until one is.
    var weatherPlace: WebLookupClient.GeoLocation? {
        get {
            guard let name = defaults.string(forKey: Key.weatherPlaceName),
                  let latitude = defaults.object(forKey: Key.weatherLatitude) as? Double,
                  let longitude = defaults.object(forKey: Key.weatherLongitude) as? Double,
                  latitude.isFinite, longitude.isFinite else { return nil }
            return WebLookupClient.GeoLocation(name: name, latitude: latitude, longitude: longitude)
        }
        set {
            if let newValue {
                defaults.set(newValue.name, forKey: Key.weatherPlaceName)
                defaults.set(newValue.latitude, forKey: Key.weatherLatitude)
                defaults.set(newValue.longitude, forKey: Key.weatherLongitude)
            } else {
                [Key.weatherPlaceName, Key.weatherLatitude, Key.weatherLongitude].forEach(defaults.removeObject)
            }
        }
    }

    // When the weather was last fetched (or tried), for the 3-hour rule.
    var weatherLastAttempt: Date? {
        get { defaults.object(forKey: Key.weatherLastAttempt) as? Date }
        set { defaults.set(newValue, forKey: Key.weatherLastAttempt) }
    }

    // Milestone 14b: the morning mail triage. Off until switched on.
    var isTriageEnabled: Bool {
        get { defaults.bool(forKey: Key.triageEnabled) }
        set { defaults.set(newValue, forKey: Key.triageEnabled) }
    }

    // Milestone 14c: what the triage may do with mail the model says needs the user. Each off until switched on.
    var isTriageDraftsEnabled: Bool {
        get { defaults.bool(forKey: Key.triageDrafts) }
        set { defaults.set(newValue, forKey: Key.triageDrafts) }
    }

    var isTriageFlagsEnabled: Bool {
        get { defaults.bool(forKey: Key.triageFlags) }
        set { defaults.set(newValue, forKey: Key.triageFlags) }
    }

    var isTriageTodosEnabled: Bool {
        get { defaults.bool(forKey: Key.triageTodos) }
        set { defaults.set(newValue, forKey: Key.triageTodos) }
    }

    // When the triage last started, for the once-a-morning rule.
    var triageLastRun: Date? {
        get { defaults.object(forKey: Key.triageLastRun) as? Date }
        set { defaults.set(newValue, forKey: Key.triageLastRun) }
    }

    // The chosen Ollama model; nil means the first installed model.
    var selectedModel: String? {
        get { defaults.string(forKey: Key.chatModel).flatMap { $0.isEmpty ? nil : $0 } }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Key.chatModel)
            } else {
                defaults.removeObject(forKey: Key.chatModel)
            }
        }
    }

    // On by default; the switch in Settings is an escape hatch.
    var isPersonalityEnabled: Bool {
        get { defaults.object(forKey: Key.personalityEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.personalityEnabled) }
    }

    // The "Mild" tone: sarcastic but no swearing. Off for existing users; a new install starts with it on.
    var isCleanLanguage: Bool {
        get { defaults.object(forKey: Key.cleanLanguage) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.cleanLanguage) }
    }

    // Web lookup; off by default, and only ever switched on by the user.
    var isWebLookupEnabled: Bool {
        get { defaults.bool(forKey: Key.webLookupEnabled) }
        set { defaults.set(newValue, forKey: Key.webLookupEnabled) }
    }

    // Calendar and mail in chat (CalendarAndMailScope.md): three separate switches, all off
    // by default and only ever switched on by the user.
    var isCalendarEnabled: Bool {
        get { defaults.bool(forKey: Key.calendarEnabled) }
        set { defaults.set(newValue, forKey: Key.calendarEnabled) }
    }

    // Let Vexi Add Events: a confirmed draft only, never edits or deletes.
    var isCalendarWriteEnabled: Bool {
        get { defaults.bool(forKey: Key.calendarWriteEnabled) }
        set { defaults.set(newValue, forKey: Key.calendarWriteEnabled) }
    }

    var isMailEnabled: Bool {
        get { defaults.bool(forKey: Key.mailEnabled) }
        set { defaults.set(newValue, forKey: Key.mailEnabled) }
    }

    // Milestone 14f: ask Mail to fetch new mail on a timer; off by default, needs the Mail switch.
    var isAutoMailFetchEnabled: Bool {
        get { defaults.bool(forKey: Key.autoMailFetch) }
        set { defaults.set(newValue, forKey: Key.autoMailFetch) }
    }

    // File and app help in chat (FullDiskFileAssistantScope.md); off by default.
    var isFileHelpEnabled: Bool {
        get { defaults.bool(forKey: Key.fileHelpEnabled) }
        set { defaults.set(newValue, forKey: Key.fileHelpEnabled) }
    }

    // Safari history in chat (Milestone 12a); off by default.
    var isSafariHistoryEnabled: Bool {
        get { defaults.bool(forKey: Key.safariHistoryEnabled) }
        set { defaults.set(newValue, forKey: Key.safariHistoryEnabled) }
    }

    // Apple Notes questions in chat (Milestone 20d); off by default.
    var isAppleNotesEnabled: Bool {
        get { defaults.bool(forKey: Key.appleNotesEnabled) }
        set { defaults.set(newValue, forKey: Key.appleNotesEnabled) }
    }

    // Background fact suggestions from Apple Notes (Milestone 20d stage 2); off by default.
    var isNoteFactsEnabled: Bool {
        get { defaults.bool(forKey: Key.noteFactsEnabled) }
        set { defaults.set(newValue, forKey: Key.noteFactsEnabled) }
    }

    // Safari visits in the history archive (Milestone 12a stage 2); off by default.
    var isSafariArchiveEnabled: Bool {
        get { defaults.bool(forKey: Key.safariArchiveEnabled) }
        set { defaults.set(newValue, forKey: Key.safariArchiveEnabled) }
    }

    // Milestone 12a stage 2: last day key (e.g. "2026-10-27") the Safari archive processed; nil when unset.
    var safariArchiveThrough: String? {
        get { defaults.string(forKey: Key.safariArchiveThrough) }
        set { setOptional(newValue, Key.safariArchiveThrough) }
    }

    // Extra folders searched without Full Disk Access, as paths.
    var fileHelpFolders: [String] {
        get { defaults.stringArray(forKey: Key.fileHelpFolders) ?? [] }
        set { defaults.set(newValue, forKey: Key.fileHelpFolders) }
    }

    // Folders and file types left out of find results (A6); the default list until the user edits it.
    var fileHelpNoise: [String] {
        get { defaults.stringArray(forKey: Key.fileHelpNoise) ?? FileRules.defaultNoise }
        set { defaults.set(newValue, forKey: Key.fileHelpNoise) }
    }

    // Sandbox permission to the memory folder the user chose; nil means memory is off.
    var memoryFolderBookmark: Data? {
        get { defaults.data(forKey: Key.memoryFolderBookmark) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.memoryFolderBookmark)
            } else {
                defaults.removeObject(forKey: Key.memoryFolderBookmark)
            }
        }
    }

    // Learn From Chats; on by default once a memory folder exists.
    var isLearningEnabled: Bool {
        get { defaults.object(forKey: Key.learningEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.learningEnabled) }
    }

    // Profile page in local chat prompts (Milestone 20b); off by default, never sent to the cloud.
    var isProfileEnabled: Bool {
        get { defaults.bool(forKey: Key.profileEnabled) }
        set { defaults.set(newValue, forKey: Key.profileEnabled) }
    }

    // Daily notes in the vault (Milestone 20c F1); off by default, local only.
    var isDailyNotesEnabled: Bool {
        get { defaults.bool(forKey: Key.dailyNotesEnabled) }
        set { defaults.set(newValue, forKey: Key.dailyNotesEnabled) }
    }

    // The daily memory tidy and lint (Milestone 20b stage 2); off by default, local model only.
    // The last run lives in the vault's `.tidy-state.json`, not here.
    var isTidyEnabled: Bool {
        get { defaults.bool(forKey: Key.tidyEnabled) }
        set { defaults.set(newValue, forKey: Key.tidyEnabled) }
    }

    // "Save this page" writes screen text to Vexi/Clips (Milestone 20c F4); off by default.
    var isClipsEnabled: Bool {
        get { defaults.bool(forKey: Key.clipsEnabled) }
        set { defaults.set(newValue, forKey: Key.clipsEnabled) }
    }

    // The once-a-day "anything worth keeping?" bubble (Milestone 20c F3); off by default, no model.
    var isAskDailyEnabled: Bool {
        get { defaults.bool(forKey: Key.askDailyEnabled) }
        set { defaults.set(newValue, forKey: Key.askDailyEnabled) }
    }

    // The local day ("yyyy-MM-dd") the bubble last showed. Never exported (see SettingsTransfer).
    var askDailyLastAsked: String? {
        get { defaults.string(forKey: Key.askDailyLastAsked) }
        set { defaults.set(newValue, forKey: Key.askDailyLastAsked) }
    }

    // Inbox triage at launch (Milestone 20c F2); off by default, local only.
    var isInboxTriageEnabled: Bool {
        get { defaults.bool(forKey: Key.inboxTriageEnabled) }
        set { defaults.set(newValue, forKey: Key.inboxTriageEnabled) }
    }

    // Watch My Work; off by default, and only ever switched on by the user.
    var isAwarenessEnabled: Bool {
        get { defaults.bool(forKey: Key.awarenessEnabled) }
        set { defaults.set(newValue, forKey: Key.awarenessEnabled) }
    }

    // Apps the user added to, or removed from the built-in part of, the exclusion list,
    // plus title words and website domains.
    var exclusions: ExclusionList {
        get {
            ExclusionList(
                added: defaults.stringArray(forKey: Key.excludedApps) ?? [],
                removedBuiltIns: defaults.stringArray(forKey: Key.removedBuiltInExclusions) ?? [],
                titleWords: defaults.stringArray(forKey: Key.excludedTitleWords) ?? [],
                domains: defaults.stringArray(forKey: Key.excludedDomains) ?? []
            )
        }
        set {
            defaults.set(newValue.added, forKey: Key.excludedApps)
            defaults.set(newValue.removedBuiltIns, forKey: Key.removedBuiltInExclusions)
            defaults.set(newValue.titleWords, forKey: Key.excludedTitleWords)
            defaults.set(newValue.domains, forKey: Key.excludedDomains)
        }
    }

    // Unprompted comments (Milestone 7a); off by default.
    var areCommentsEnabled: Bool {
        get { defaults.bool(forKey: Key.commentsEnabled) }
        set { defaults.set(newValue, forKey: Key.commentsEnabled) }
    }

    // Often (the default once comments are on) or Rare.
    var commentFrequency: CommentPlanner.Frequency {
        get { defaults.string(forKey: Key.commentFrequency).flatMap(CommentPlanner.Frequency.init(rawValue:)) ?? .often }
        set { defaults.set(newValue.rawValue, forKey: Key.commentFrequency) }
    }

    // Read Window Titles (awareness level 2); off by default, needs Screen Recording.
    var isWindowTitlesEnabled: Bool {
        get { defaults.bool(forKey: Key.windowTitles) }
        set { defaults.set(newValue, forKey: Key.windowTitles) }
    }

    // Read Text on Screen (awareness level 3, Milestone 5c); off by default.
    var isScreenTextEnabled: Bool {
        get { defaults.bool(forKey: Key.screenText) }
        set { defaults.set(newValue, forKey: Key.screenText) }
    }

    // Use a Vision Model to See Pictures (Milestone 5d); off by default.
    var isVisionEnabled: Bool {
        get { defaults.bool(forKey: Key.vision) }
        set { defaults.set(newValue, forKey: Key.vision) }
    }

    // The chosen local vision model; nil means qwen2.5vl or the first installed vision model.
    var visionModel: String? {
        get { optionalString(Key.visionModel) }
        set { setOptional(newValue, Key.visionModel) }
    }

    // The chosen local model for memory learning; nil means the chat model.
    var learningModel: String? {
        get { optionalString(Key.learningModel) }
        set { setOptional(newValue, Key.learningModel) }
    }

    // Save Old History to My Memory Vault (Milestone 6b); off by default.
    var isHistoryArchiveEnabled: Bool {
        get { defaults.bool(forKey: Key.historyArchive) }
        set { defaults.set(newValue, forKey: Key.historyArchive) }
    }

    // When the archive last wrote a note, for the status line in Settings.
    var historyArchiveLastWritten: Date? {
        get { defaults.object(forKey: Key.historyArchiveWritten) as? Date }
        set { setOptional(newValue, Key.historyArchiveWritten) }
    }

    // Let Vexi Listen When I Press Listen (Milestone 9); off by default.
    var isListeningEnabled: Bool {
        get { defaults.bool(forKey: Key.listening) }
        set { defaults.set(newValue, forKey: Key.listening) }
    }

    // Keep a History (Milestone 6); off by default.
    var isHistoryEnabled: Bool {
        get { defaults.bool(forKey: Key.historyEnabled) }
        set { defaults.set(newValue, forKey: Key.historyEnabled) }
    }

    // Days of history kept: 1, 7 (the default) or 30.
    var historyRetentionDays: Int {
        get {
            let stored = defaults.integer(forKey: Key.historyRetention)
            return History.retentionChoices.contains(stored) ? stored : 7
        }
        set { defaults.set(newValue, forKey: Key.historyRetention) }
    }

    // Cloud chat (Milestone 4c); off by default, and only ever switched on by the user.
    var isCloudEnabled: Bool {
        get { defaults.bool(forKey: Key.cloudEnabled) }
        set { defaults.set(newValue, forKey: Key.cloudEnabled) }
    }

    // Whether the one-time disclosure of what's sent was accepted.
    var hasCloudConsent: Bool {
        get { defaults.bool(forKey: Key.cloudConsent) }
        set { defaults.set(newValue, forKey: Key.cloudConsent) }
    }

    var cloudModel: String? {
        get { optionalString(Key.cloudModel) }
        set { setOptional(newValue, Key.cloudModel) }
    }

    var cloudModelName: String? {
        get { optionalString(Key.cloudModelName) }
        set { setOptional(newValue, Key.cloudModelName) }
    }

    // The chosen model's price when it was picked, so caps can be checked before sending.
    var cloudPricing: CloudPricing? {
        get { defaults.data(forKey: Key.cloudPricing).flatMap { try? JSONDecoder().decode(CloudPricing.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.cloudPricing)
            } else {
                defaults.removeObject(forKey: Key.cloudPricing)
            }
        }
    }

    var cloudMaxCompletionTokens: Int? {
        get { defaults.object(forKey: Key.cloudMaxCompletionTokens) as? Int }
        set { setOptional(newValue, Key.cloudMaxCompletionTokens) }
    }

    // Ask OpenRouter for providers that don't keep or train on prompts; on by default.
    var cloudDeniesTraining: Bool {
        get { defaults.object(forKey: Key.cloudDeniesTraining) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.cloudDeniesTraining) }
    }

    var cloudMonthlyCapGBP: Double? {
        get { positive(Key.cloudMonthlyCap) }
        set { setOptional(newValue, Key.cloudMonthlyCap) }
    }

    var cloudMessageCapGBP: Double? {
        get { positive(Key.cloudMessageCap) }
        set { setOptional(newValue, Key.cloudMessageCap) }
    }

    var cloudGBPPerUSD: Double? {
        get { positive(Key.cloudRate) }
        set { setOptional(newValue, Key.cloudRate) }
    }

    var cloudLedger: CloudLedger {
        get {
            CloudLedger(month: defaults.string(forKey: Key.cloudSpendMonth) ?? "",
                        spentGBP: max(0, defaults.double(forKey: Key.cloudSpendGBP)))
        }
        set {
            defaults.set(newValue.month, forKey: Key.cloudSpendMonth)
            defaults.set(newValue.spentGBP, forKey: Key.cloudSpendGBP)
        }
    }

    var cloudLastReplyGBP: Double? {
        get { defaults.object(forKey: Key.cloudLastReply) as? Double }
        set { setOptional(newValue, Key.cloudLastReply) }
    }

    private func optionalString(_ key: String) -> String? {
        defaults.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func positive(_ key: String) -> Double? {
        guard let value = defaults.object(forKey: key) as? Double, value.isFinite, value > 0 else { return nil }
        return value
    }

    private func setOptional(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
