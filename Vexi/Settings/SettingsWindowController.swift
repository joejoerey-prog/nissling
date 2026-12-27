import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Settings for the chat (Ollama model, cloud model, personality), Vexi's memory (folder,
// learning, review and deletion) and awareness (Watch My Work, what Vexi sees, excluded apps).
// Opacity and Click-Through stay in the menu-bar menu.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let model: SettingsModel
    private let activity: ActivityMonitor
    private let cloud: CloudAccount
    private let cloudModels: CloudModelList
    private let history: History
    private let fileHelp: FileHelpAssistant
    private let appleNotes: NotesAssistant
    private let taskItems: () -> [TaskItem]
    private let permissionReader: any PermissionReader
    private let preferences: VexiPreferences
    private var tabs: SettingsTabViewController?
    // Milestone 21d: AppDelegate switches the live companion when the look changes.
    var onLookChange: ((CharacterLook) -> Void)? {
        get { model.onLookChange }
        set { model.onLookChange = newValue }
    }

    // Milestone 21e: AppDelegate refreshes the companion and the chat when the name changes.
    var onNameChange: (() -> Void)? {
        get { model.onNameChange }
        set { model.onNameChange = newValue }
    }

    init(preferences: VexiPreferences, client: any ModelClient, memory: MemoryStore,
         activity: ActivityMonitor, comments: CommentEngine, bubble: ThoughtBubbleController,
         cloud: CloudAccount, cloudClient: any CloudModelClient, history: History, session: ChatSession,
         reminders: Reminders, weather: WeatherReporter, triage: MailTriageRunner, fileHelp: FileHelpAssistant, appleNotes: NotesAssistant,
         tasks: TaskRunner, taskItems: @escaping () -> [TaskItem], taskFolder: @escaping () -> URL,
         noteFacts: @escaping () -> NoteFactsRunner? = { nil },
         profile: @escaping () -> ProfileService? = { nil },
         tidy: @escaping () -> MemoryTidyRunner? = { nil }) {
        model = SettingsModel(preferences: preferences, client: client)
        self.fileHelp = fileHelp
        self.appleNotes = appleNotes
        self.taskItems = taskItems
        let arguments = ProcessInfo.processInfo.arguments
        permissionReader = arguments.contains(VexiPreferences.testPreferencesArgument)
            && arguments.contains(FakePermissionReader.launchArgument) ? FakePermissionReader() : SystemPermissionReader()
        self.activity = activity
        self.cloud = cloud
        cloudModels = CloudModelList(account: cloud, client: cloudClient)
        self.history = history
        self.preferences = preferences
        let tabs = SettingsTabViewController()
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: SettingsView(
                tab: tab, model: model, memory: memory, activity: activity, comments: comments,
                cloud: cloud, history: history, session: session, reminders: reminders, weather: weather, triage: triage,
                cloudModels: cloudModels, notes: appleNotes, noteFacts: noteFacts, profile: profile, tidy: tidy, tasks: tasks, openScriptsFolder: { NSWorkspace.shared.open(taskFolder()) },
                showTestBubble: { [weak bubble] in bubble?.show(SettingsView.testBubbleText, kind: .comment) }
            ))
            // The window keeps one size across tabs; each form scrolls inside it.
            host.sizingOptions = []
            let item = NSTabViewItem(viewController: host)
            item.label = tab.rawValue
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.rawValue)
            tabs.addTabViewItem(item)
        }
        tabs.onSelect = { [weak preferences] tab in preferences?.settingsTab = tab.rawValue }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.contentViewController = tabs
        window.setContentSize(NSSize(width: 520, height: 620))
        window.isReleasedWhenClosed = false
        // The title follows the tab; this fixed id is how UI tests and assistive tools find it.
        window.setAccessibilityIdentifier("Nissling Settings")
        window.contentMinSize = NSSize(width: 440, height: 420)
        self.tabs = tabs
        tabs.select(SettingsTab(rawValue: preferences.settingsTab ?? "") ?? .general)
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { nil }

    // Settings is an ordinary window, so it brings Vexi forward like any settings window.
    func present(tab: SettingsTab) {
        tabs?.select(tab)
        present()
    }

    func present() {
        NSApp.activate()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        activity.refreshTitlePermission()
        // The memory folder may have changed since the archive last looked (Milestone 6b).
        history.prune()
        // The menu can change this while Settings is closed.
        model.reloadWander()
        // The first-run panel can change the look while Settings is closed.
        model.reloadLook()
        // Full Disk Access is granted in System Settings, so it's checked again each time.
        model.hasFullDiskAccess = fileHelp.hasFullDiskAccess
        model.taskNames = taskItems().map(\.name)
        // The same goes for the other permissions; reading them never asks.
        activity.refreshBrowserAccess()
        model.permissionStatuses = permissionReader.statuses(
            automation: Self.automationStatus(activity.browserAccess.values), fullDiskAccess: model.hasFullDiskAccess)
        Task { await model.refreshModels() }
        // OpenRouter's list is fetched only once a key is saved; before that nothing is sent.
        if cloud.hasKey { Task { await cloudModels.refresh() } }
    }

    // shortcut: browsers only; Mail's Automation consent isn't read, so it shows through the
    // browsers or as Unknown. Upgrade if a per-app list is wanted.
    static func automationStatus(_ access: some Collection<BrowserAccess>) -> PermissionStatus {
        if access.contains(.allowed) { return .granted }
        if access.contains(.refused) { return .notGranted }
        if access.contains(.notAsked) { return .notAsked }
        return .unknown
    }
}

// The Settings tabs, in toolbar order. The raw value is the label, and is what's remembered.
enum SettingsTab: String, CaseIterable {
    case general = "General"
    case chat = "Chat"
    case memory = "Memory"
    case watching = "Watching"
    case helpers = "Helpers"
    case privacy = "Privacy"
    case advanced = "Advanced"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .chat: "bubble.left.and.bubble.right"
        case .memory: "brain"
        case .watching: "eye"
        case .helpers: "wrench.and.screwdriver"
        case .privacy: "lock"
        case .advanced: "slider.horizontal.3"
        }
    }
}

// Toolbar tabs; the window title reads "Vexi Settings — <Tab>".
@MainActor
private final class SettingsTabViewController: NSTabViewController {
    var onSelect: ((SettingsTab) -> Void)?

    func select(_ tab: SettingsTab) {
        selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
        updateTitle()
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        updateTitle()
        if let label = tabViewItem?.label, let tab = SettingsTab(rawValue: label) { onSelect?(tab) }
    }

    private func updateTitle() {
        let label = tabViewItems.indices.contains(selectedTabViewItemIndex)
            ? tabViewItems[selectedTabViewItemIndex].label : ""
        view.window?.title = "Nissling Settings — \(label)"
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateTitle()
    }
}

// OpenRouter's model list for the picker, loaded only when Settings opens with a key
// saved, or when Refresh is pressed. There's no polling.
@MainActor
@Observable
final class CloudModelList {
    private(set) var models: [CloudModel] = []
    private(set) var loadError: String?
    private(set) var isLoading = false

    @ObservationIgnored private let account: CloudAccount
    @ObservationIgnored private let client: any CloudModelClient

    init(account: CloudAccount, client: any CloudModelClient) {
        self.account = account
        self.client = client
    }

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            models = try await client.models(apiKey: account.apiKey())
            loadError = models.isEmpty ? "OpenRouter listed no models with a fixed price." : nil
            account.updatePricing(from: models)
        } catch {
            loadError = (OpenRouterClient.map(error) as? CloudError)?.userMessage ?? error.localizedDescription
        }
    }

    func filtered(_ search: String) -> [CloudModel] {
        guard !search.isEmpty else { return models }
        return models.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
        }
    }
}

@MainActor
@Observable
final class SettingsModel {
    private(set) var installedModels: [String] = []
    private(set) var loadError: String?
    private(set) var isLoading = false
    // Open at Login, as macOS reports it; macOS keeps this setting, not Vexi.
    private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var loginItemError: String?

    var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (build \(build))"
    }

    func setOpensAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = "macOS didn't allow that: \(error.localizedDescription)"
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    var selectedModel: String {
        didSet { preferences.selectedModel = selectedModel.isEmpty ? nil : selectedModel }
    }

    var isPersonalityEnabled: Bool {
        didSet { preferences.isPersonalityEnabled = isPersonalityEnabled }
    }

    var isCleanLanguage: Bool {
        didSet { preferences.isCleanLanguage = isCleanLanguage }
    }

    var isWebLookupEnabled: Bool {
        didSet { preferences.isWebLookupEnabled = isWebLookupEnabled }
    }

    // Calendar and mail in chat; each off by default.
    var isCalendarEnabled: Bool {
        didSet { preferences.isCalendarEnabled = isCalendarEnabled }
    }

    var isCalendarWriteEnabled: Bool {
        didSet { preferences.isCalendarWriteEnabled = isCalendarWriteEnabled }
    }

    var isTriageDraftsEnabled: Bool {
        didSet { preferences.isTriageDraftsEnabled = isTriageDraftsEnabled }
    }
    var isTriageFlagsEnabled: Bool {
        didSet { preferences.isTriageFlagsEnabled = isTriageFlagsEnabled }
    }
    var isTriageTodosEnabled: Bool {
        didSet { preferences.isTriageTodosEnabled = isTriageTodosEnabled }
    }
    var isMailEnabled: Bool {
        didSet { preferences.isMailEnabled = isMailEnabled }
    }
    var isAutoMailFetchEnabled: Bool {
        didSet { preferences.isAutoMailFetchEnabled = isAutoMailFetchEnabled }
    }

    // File and app help; off by default.
    var isFileHelpEnabled: Bool {
        didSet { preferences.isFileHelpEnabled = isFileHelpEnabled }
    }

    // Safari history in chat; off by default.
    var isSafariHistoryEnabled: Bool {
        didSet { preferences.isSafariHistoryEnabled = isSafariHistoryEnabled }
    }

    // Apple Notes in chat (20d); off by default.
    var isAppleNotesEnabled: Bool {
        didSet { preferences.isAppleNotesEnabled = isAppleNotesEnabled }
    }

    // Fact suggestions from notes (20d stage 2); off by default, needs Apple Notes search.
    var isNoteFactsEnabled: Bool {
        didSet { preferences.isNoteFactsEnabled = isNoteFactsEnabled }
    }

    // Profile page in local chat prompts (20b); off by default.
    var isProfileEnabled: Bool {
        didSet { preferences.isProfileEnabled = isProfileEnabled }
    }

    // Daily notes in the vault (20c F1); off by default.
    var isDailyNotesEnabled: Bool {
        didSet { preferences.isDailyNotesEnabled = isDailyNotesEnabled }
    }

    // The daily memory tidy and lint (20b stage 2); off by default.
    var isTidyEnabled: Bool {
        didSet { preferences.isTidyEnabled = isTidyEnabled }
    }

    // The once-a-day "anything worth keeping?" bubble (20c F3); off by default.
    var isAskDailyEnabled: Bool {
        didSet { preferences.isAskDailyEnabled = isAskDailyEnabled }
    }

    // "Save this page" (20c F4); off by default.
    var isClipsEnabled: Bool {
        didSet { preferences.isClipsEnabled = isClipsEnabled }
    }

    // Inbox triage at launch (20c F2); off by default.
    var isInboxTriageEnabled: Bool {
        didSet { preferences.isInboxTriageEnabled = isInboxTriageEnabled }
    }

    var fileHelpFolders: [String] {
        didSet { preferences.fileHelpFolders = fileHelpFolders }
    }

    // The noise list as typed, comma-separated; the saved list is its trimmed parts.
    var fileHelpNoiseText: String {
        didSet { preferences.fileHelpNoise = fileHelpNoiseText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }

    // Mac health jabs (Milestone 11d); off by default.
    var isHealthEnabled: Bool {
        didSet { preferences.isHealthEnabled = isHealthEnabled }
    }

    // Running your own scripts (Milestone 11c); off by default.
    var isTasksEnabled: Bool {
        didSet { preferences.isTasksEnabled = isTasksEnabled }
    }

    var taskTimeoutMinutes: Int {
        didSet { preferences.taskTimeoutMinutes = taskTimeoutMinutes }
    }

    // The scripts found, read each time Settings opens.
    var taskNames: [String] = []

    var hasFullDiskAccess = false
    var permissionStatuses: [Permission: PermissionStatus] = [:]

    // Milestone 3b: the same switch as Let Vexi Wander in the menu.
    var isWanderEnabled: Bool {
        didSet { preferences.isWanderEnabled = isWanderEnabled }
    }

    private(set) var characterLook: CharacterLook
    @ObservationIgnored var onLookChange: ((CharacterLook) -> Void)?

    func chooseLook(_ look: CharacterLook) {
        preferences.chooseLook(look)
        characterLook = look
        onLookChange?(look)
    }

    // The name box (Milestone 21e). The draft is what the user is typing; the saved name is
    // always a valid one. A draft that breaks the rules is not saved and shows a message.
    var companionNameDraft = ""
    private(set) var companionNameProblem: String?
    @ObservationIgnored var onNameChange: (() -> Void)?

    func commitCompanionName() {
        let trimmed = companionNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            companionNameProblem = nil
            preferences.companionName = ""
        } else if CompanionName.validated(trimmed) != nil {
            companionNameProblem = nil
            preferences.companionName = trimmed
        } else {
            companionNameProblem = "Use 1 to \(CompanionName.maxLength) characters with no line breaks."
            return
        }
        companionNameDraft = preferences.companionName == CompanionName.defaultName ? "" : preferences.companionName
        onNameChange?()
    }

    func reloadLook() {
        if characterLook != preferences.characterLook { characterLook = preferences.characterLook }
    }

    func reloadWander() {
        if isWanderEnabled != preferences.isWanderEnabled { isWanderEnabled = preferences.isWanderEnabled }
    }

    // The local vision model (5d); "" means automatic.
    var visionModel: String {
        didSet { preferences.visionModel = visionModel.isEmpty ? nil : visionModel }
    }

    // The local model for memory learning; "" means the chat model.
    var learningModel: String {
        didSet { preferences.learningModel = learningModel.isEmpty ? nil : learningModel }
    }

    // The model "Automatic" would use now, if any.
    var automaticVisionModel: String? {
        ScreenText.visionModel(preferred: nil, installed: installedModels)
    }

    // The last line from Export or Import Settings (11e).
    var settingsFileStatus = ""

    func exportSettingsFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Nissling Settings.plist"
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try preferences.exportSettings().write(to: url, options: .atomic)
            settingsFileStatus = SettingsTransfer.exportedLine
        } catch {
            settingsFileStatus = "Couldn't write the settings file."
        }
    }

    func importSettingsFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let count = try SettingsTransfer.read(data).count
            let alert = NSAlert()
            alert.messageText = "Import settings?"
            alert.informativeText = SettingsTransfer.confirmLine(count: count)
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            settingsFileStatus = SettingsTransfer.importedLine(count: try preferences.importSettings(from: data))
        } catch let error as SettingsTransfer.TransferError {
            settingsFileStatus = SettingsTransfer.errorLine(error)
        } catch {
            settingsFileStatus = "Couldn't read that file."
        }
    }

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let client: any ModelClient

    init(preferences: VexiPreferences, client: any ModelClient) {
        self.preferences = preferences
        self.client = client
        selectedModel = preferences.selectedModel ?? ""
        isPersonalityEnabled = preferences.isPersonalityEnabled
        isCleanLanguage = preferences.isCleanLanguage
        isWebLookupEnabled = preferences.isWebLookupEnabled
        isCalendarEnabled = preferences.isCalendarEnabled
        isCalendarWriteEnabled = preferences.isCalendarWriteEnabled
        isMailEnabled = preferences.isMailEnabled
        isAutoMailFetchEnabled = preferences.isAutoMailFetchEnabled
        isTriageDraftsEnabled = preferences.isTriageDraftsEnabled
        isTriageFlagsEnabled = preferences.isTriageFlagsEnabled
        isTriageTodosEnabled = preferences.isTriageTodosEnabled
        isFileHelpEnabled = preferences.isFileHelpEnabled
        isSafariHistoryEnabled = preferences.isSafariHistoryEnabled
        isAppleNotesEnabled = preferences.isAppleNotesEnabled
        isNoteFactsEnabled = preferences.isNoteFactsEnabled
        isProfileEnabled = preferences.isProfileEnabled
        isDailyNotesEnabled = preferences.isDailyNotesEnabled
        isTidyEnabled = preferences.isTidyEnabled
        isAskDailyEnabled = preferences.isAskDailyEnabled
        isClipsEnabled = preferences.isClipsEnabled
        isInboxTriageEnabled = preferences.isInboxTriageEnabled
        isTasksEnabled = preferences.isTasksEnabled
        isHealthEnabled = preferences.isHealthEnabled
        taskTimeoutMinutes = preferences.taskTimeoutMinutes
        fileHelpFolders = preferences.fileHelpFolders
        fileHelpNoiseText = preferences.fileHelpNoise.joined(separator: ", ")
        isWanderEnabled = preferences.isWanderEnabled
        characterLook = preferences.characterLook
        companionNameDraft = preferences.companionName == CompanionName.defaultName ? "" : preferences.companionName
        visionModel = preferences.visionModel ?? ""
        learningModel = preferences.learningModel ?? ""
    }

    // Loads the list only when Settings opens or Refresh is pressed; there's no polling.
    func refreshModels() async {
        isLoading = true
        defer { isLoading = false }
        do {
            installedModels = try await client.installedModels()
            loadError = installedModels.isEmpty ? ModelClientError.noModels.userMessage : nil
        } catch {
            installedModels = []
            loadError = (OllamaClient.map(error) as? ModelClientError)?.userMessage ?? error.localizedDescription
        }
    }
}

private struct SettingsView: View {
    static let testBubbleText = "This is a test bubble. Real comments come later, so enjoy the silence."

    let tab: SettingsTab
    let model: SettingsModel
    let memory: MemoryStore
    let activity: ActivityMonitor
    let comments: CommentEngine
    let cloud: CloudAccount
    let history: History
    let session: ChatSession
    let reminders: Reminders
    let weather: WeatherReporter
    let triage: MailTriageRunner
    let cloudModels: CloudModelList
    let notes: NotesAssistant
    let noteFacts: () -> NoteFactsRunner?
    let profile: () -> ProfileService?
    let tidy: () -> MemoryTidyRunner?
    let tasks: TaskRunner
    let openScriptsFolder: () -> Void
    let showTestBubble: () -> Void

    var body: some View {
        switch tab {
        case .general: SettingsGeneralTab(model: model)
        case .chat: SettingsChatTab(model: model, memory: memory, cloud: cloud, session: session, cloudModels: cloudModels)
        case .memory: SettingsMemoryTab(model: model, memory: memory, profile: profile, tidy: tidy)
        case .watching: SettingsWatchingTab(model: model, memory: memory, activity: activity, comments: comments, history: history, showTestBubble: showTestBubble)
        case .helpers: SettingsHelpersTab(model: model, reminders: reminders, weather: weather, triage: triage, tasks: tasks, openScriptsFolder: openScriptsFolder)
        case .privacy: SettingsPrivacyTab(model: model, activity: activity, history: history, session: session, notes: notes, noteFacts: noteFacts)
        case .advanced: SettingsAdvancedTab(model: model, activity: activity)
        }
    }
}

// Critique fix 2 (08/12/2026): a long caption shows a one-line summary, with the full text behind Details.
struct SettingNote: View {
    let summary: String
    let details: String
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary)
            // A button, not a DisclosureGroup: in a Form the group's triangle has no accessibility action.
            Button(isExpanded ? "Hide details" : "Details") { isExpanded.toggle() }
                .buttonStyle(.link)
                .foregroundStyle(.tint) // The caption's grey would hide that this is a link.
                .accessibilityIdentifier("VexiSettingDetails")
            if isExpanded {
                Text(details).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
