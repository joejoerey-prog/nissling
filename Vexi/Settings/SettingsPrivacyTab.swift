import AppKit
import SwiftUI

// The Privacy tab of Settings.
struct SettingsPrivacyTab: View {
    @Bindable var model: SettingsModel
    @Bindable var activity: ActivityMonitor
    @Bindable var history: History
    @Bindable var session: ChatSession
    let notes: NotesAssistant
    let noteFacts: () -> NoteFactsRunner?
    @State var builtInToRemove: ExclusionList.App?
    @State var newTitleWord = ""
    @State var newDomain = ""
    @State var confirmingDeleteNotesIndex = false
    @State var notesState = NotesAssistant.IndexState()
    @State var notesBusy = false

    var body: some View {
        Form {
            excludedSection
            titleWordsSection
            websitesSection
            safariHistorySection
            appleNotesSection
            permissionsSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Delete the notes index?", isPresented: $confirmingDeleteNotesIndex) {
            Button("Delete Index", role: .destructive) { deleteNotesIndex() }
                .accessibilityIdentifier("appleNotesConfirmDeleteIndex")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nissling's private copy of your notes is deleted from this Mac. Your notes in Apple Notes are not touched. Nissling reads them again on your next note question or Refresh.")
        }
        .alert("Watch \(builtInToRemove?.name ?? "this app")?", isPresented: Binding(
            get: { builtInToRemove != nil }, set: { if !$0 { builtInToRemove = nil } }
        )) {
            Button("Remove from List", role: .destructive) {
                if let app = builtInToRemove { activity.exclusions.remove(app.bundleID) }
            }
            .accessibilityIdentifier("VexiAwarenessConfirmRemoveExclusion")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It's excluded by default because it may show private information. Nissling will see when it's in front.")
        }
    }

    // Milestone 12a: asking about Safari's history in chat.
    private var safariHistorySection: some View {
        Section("Safari History") {
            Toggle("Let Nissling search Safari's history", isOn: $model.isSafariHistoryEnabled)
                .accessibilityIdentifier("safariHistoryToggle")
            Text("Nissling reads Safari's history only when you ask in chat, on this Mac only. It never goes to the cloud, and excluded websites are left out. Needs Full Disk Access.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LabeledContent("Full Disk Access") {
                Text(model.hasFullDiskAccess ? "Granted" : "Not granted")
                    .accessibilityIdentifier("safariHistoryAccess")
            }
            if !model.hasFullDiskAccess {
                Button("Open Full Disk Access") { NSWorkspace.shared.open(Permission.fullDiskAccess.paneURL) }
            }
            // Milestone 12a stage 2: Safari visits in the history archive.
            let archiveBlocked = !model.isSafariHistoryEnabled || !history.isArchiveEnabled
            Toggle("Add Safari visits to the history archive", isOn: $history.isSafariArchiveEnabled)
                .disabled(archiveBlocked && !history.isSafariArchiveEnabled)
                .accessibilityIdentifier("safariArchiveToggle")
            if archiveBlocked && !history.isSafariArchiveEnabled {
                Text("Turn on Safari History above and the history archive (Settings → Watching → History) first.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text("Each finished day's Safari pages are saved as a note in the History/Safari folder: time, page title and site only, never the full address. The first time, the last 30 days are saved. Excluded websites are left out.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if history.isSafariArchiveEnabled {
                LabeledContent("Safari archive") {
                    Text(history.safariArchiveStatus)
                        .foregroundStyle(history.safariArchiveProblem == nil ? Color.secondary : Color.orange)
                        .accessibilityIdentifier("safariArchiveStatus")
                }
            }
        }
    }

    // Milestone 20d: asking about Apple Notes in chat. The index file is only opened while this is on.
    private var appleNotesSection: some View {
        Section("Apple Notes") {
            Toggle("Let Nissling search Apple Notes", isOn: $model.isAppleNotesEnabled)
                .accessibilityIdentifier("appleNotesToggle")
                .onChange(of: model.isAppleNotesEnabled) { _, on in
                    if on {
                        refreshNotes()
                    } else {
                        deleteNotesIndex()
                        // Off means the suggestions go too (saved memories stay), and the facts switch with them.
                        noteFacts()?.deleteStore()
                        model.isNoteFactsEnabled = false
                    }
                }
            Text("Nissling reads a copy of your notes into a private index that stays in memory until you quit. It needs Full Disk Access and works with Notes closed. Note text never goes to the cloud.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LabeledContent("Full Disk Access") {
                Text(model.hasFullDiskAccess ? "Granted" : "Not granted")
                    .accessibilityIdentifier("appleNotesAccess")
            }
            if !model.hasFullDiskAccess {
                Button("Open Full Disk Access") { NSWorkspace.shared.open(Permission.fullDiskAccess.paneURL) }
            }
            if model.isAppleNotesEnabled {
                LabeledContent("Index") {
                    Text(notesStatusText)
                        .foregroundStyle(notesState.failure == nil ? Color.secondary : Color.orange)
                        .accessibilityIdentifier("appleNotesStatus")
                }
                .task { if !notesBusy { notesState = await notes.indexState() } }
                HStack {
                    Button("Refresh") { refreshNotes() }
                        .disabled(notesBusy)
                        .accessibilityIdentifier("appleNotesRefresh")
                    Button("Delete Index…", role: .destructive) { confirmingDeleteNotesIndex = true }
                        .disabled(notesBusy)
                        .accessibilityIdentifier("appleNotesDeleteIndex")
                }
            }
            Toggle("Suggest facts from my notes", isOn: $model.isNoteFactsEnabled)
                .disabled(!model.isAppleNotesEnabled)
                .accessibilityIdentifier("noteFactsToggle")
            Text("Nissling checks your notes in the background using a local model, and nothing is saved without your yes.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if model.isNoteFactsEnabled, let runner = noteFacts() {
                // The runner is not observable, so the line is read again every few seconds.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let status = runner.currentStatus()
                    HStack {
                        Text(NoteFactsRunner.statusLine(status))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("noteFactsStatus")
                        Spacer()
                        Button("Check All Notes") { Task { await runner.checkAllNotes() } }
                            .disabled(runner.isRunning || status.waiting > 0)
                            .accessibilityIdentifier("noteFactsCheckAll")
                    }
                }
            }
        }
    }

    private var notesStatusText: String {
        if notesBusy { return "Reading your notes…" }
        var lines = [NotesAssistant.statusLine(notesState.counts)]
        if let failure = notesState.failure {
            lines.insert(NotesLines.refreshFailed(failure, usingOld: notesState.counts.indexed > 0), at: 0)
        }
        return lines.joined(separator: "\n")
    }

    private func refreshNotes() {
        guard !notesBusy else { return }
        notesBusy = true
        Task {
            notesState = await notes.refreshIndex()
            notesBusy = false
        }
    }

    private func deleteNotesIndex() {
        notes.deleteIndex()
        notesState = NotesAssistant.IndexState()
    }

    private var excludedSection: some View {
        Section("Excluded Apps") {
            ForEach(activity.exclusions.apps(named: Self.appName)) { app in
                HStack {
                    Text(app.name).accessibilityIdentifier("VexiAwarenessExcludedApp")
                    if app.isBuiltIn {
                        Text("built-in").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") {
                        if app.isBuiltIn { builtInToRemove = app } else { activity.exclusions.remove(app.bundleID) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Let Nissling see this app")
                    .accessibilityIdentifier("VexiAwarenessRemoveExclusion")
                }
            }
            Button("Add App…") { chooseExcludedApp() }
                .accessibilityIdentifier("VexiAwarenessAddExclusion")
            Text("Nissling records only \"an excluded app\" while one of these is in front.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var titleWordsSection: some View {
        Section("Excluded Title Words") {
            ForEach(activity.exclusions.titleWords, id: \.self) { word in
                HStack {
                    Text(word).accessibilityIdentifier("VexiAwarenessTitleWord")
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { activity.exclusions.removeTitleWord(word) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("VexiAwarenessRemoveTitleWord")
                }
            }
            HStack {
                TextField("A word, such as your bank's name", text: $newTitleWord)
                    .onSubmit(addTitleWord)
                    .accessibilityIdentifier("VexiAwarenessTitleWordField")
                Button("Add", action: addTitleWord)
                    .disabled(newTitleWord.trimmingCharacters(in: .whitespaces).count < 2)
                    .accessibilityIdentifier("VexiAwarenessAddTitleWord")
            }
            SettingNote(summary: "A window whose title contains one of these words counts as excluded.", details: "With window titles on, a window whose title contains one of these counts as excluded. So does a private window whose browser says so in its title, in English, French, German, Spanish or Italian (Firefox and Edge do; Chrome-based browsers may); Safari doesn't, so Nissling can't tell its private windows apart. Use Pause Watching for those.")
        }
    }

    // Milestone 5g: domains whose tabs count as excluded, and which browsers Vexi may ask.
    private var websitesSection: some View {
        Section("Excluded Websites") {
            ForEach(activity.exclusions.domains, id: \.self) { domain in
                HStack {
                    Text(domain).accessibilityIdentifier("VexiAwarenessDomain")
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { activity.exclusions.removeDomain(domain) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("VexiAwarenessRemoveDomain")
                }
            }
            HStack {
                TextField("A domain, such as natwest.com", text: $newDomain)
                    .onSubmit(addDomain)
                    .accessibilityIdentifier("VexiAwarenessDomainField")
                Button("Add", action: addDomain)
                    .disabled(ExclusionList.normalisedDomain(newDomain) == nil)
                    .accessibilityIdentifier("VexiAwarenessAddDomain")
            }
            ForEach(activity.installedBrowsers) { browser in
                let access = activity.browserAccess[browser.bundleID]
                LabeledContent(browser.name) {
                    HStack {
                        Text(Self.browserStatus(access))
                            .foregroundStyle(access == .allowed ? Color.secondary : Color.orange)
                            .accessibilityIdentifier("VexiAwarenessBrowserStatus")
                        if access == .notAsked {
                            Button("Allow…") { Task { await activity.requestBrowserAccess(browser) } }
                                .accessibilityIdentifier("VexiAwarenessAllowBrowser")
                        }
                    }
                }
            }
            if activity.browserAccess.values.contains(.refused) {
                Button("Open Automation Settings") { Self.openAutomationSettings() }
                    .accessibilityIdentifier("VexiAwarenessOpenAutomation")
            }
            SettingNote(summary: "A browser tab on one of these sites counts as excluded. The address is never saved.", details: "When a browser here is in front, Nissling asks it for the front tab's address and counts a tab on one of these domains, or below it, as excluded, whatever its title says. Only the address is asked for, nothing runs in the page, and the address is never saved or logged. macOS asks once per browser; until you allow it, that browser uses title words only. Safari, Brave, Chrome and Arc are supported.")
        }
        .onAppear { activity.refreshBrowserAccess() }
    }

    // Milestone 11b: what macOS has allowed, checked each time Settings opens.
    private var permissionsSection: some View {
        var enabled = Set<PermissionFeature>()
        if activity.isTitlesEnabled { enabled.insert(.windowTitles) }
        if activity.isScreenTextEnabled { enabled.insert(.screenText) }
        if activity.isVisionEnabled { enabled.insert(.vision) }
        if session.listenSwitch { enabled.insert(.listening) }
        if model.isCalendarEnabled || model.isCalendarWriteEnabled { enabled.insert(.calendar) }
        if model.isMailEnabled { enabled.insert(.mail) }
        if !activity.exclusions.domains.isEmpty { enabled.insert(.excludedWebsites) }
        if model.isFileHelpEnabled { enabled.insert(.fileHelp) }
        if model.isTasksEnabled { enabled.insert(.tasks) }
        if model.isAppleNotesEnabled { enabled.insert(.notes) }
        return Section("Permissions") {
            ForEach(PermissionsReport.rows(statuses: model.permissionStatuses, enabled: enabled), id: \.permission) { row in
                let id = row.name.replacingOccurrences(of: " ", with: "")
                LabeledContent(row.name) {
                    Text(row.status.label)
                        .foregroundStyle(row.status == .granted ? Color.secondary : Color.orange)
                        .accessibilityIdentifier("VexiPermissionStatus-\(id)")
                }
                Text("Used by: \(row.features.joined(separator: ", ")).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if row.showsWarning {
                    Text(PermissionsReport.unusedWarning)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("VexiPermissionWarning-\(id)")
                }
                Button("Open System Settings") { NSWorkspace.shared.open(row.paneURL) }
                    .accessibilityIdentifier("VexiPermissionOpen-\(id)")
            }
            Text("Nissling can't turn a permission off itself; do that in System Settings. Scripts run by Nissling get the same permissions.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("While you type in a password field, Nissling stops watching until you finish. Some apps, such as Terminal with Secure Keyboard Entry, keep this on for a long time.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private static func browserStatus(_ access: BrowserAccess?) -> String {
        switch access {
        case .allowed: "Allowed"
        case .refused: "Refused: title words only"
        case .notAsked: "Not asked yet"
        case .notRunning: "Open it to check"
        case .unknown, nil: "Unknown"
        }
    }

    private static func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    private func addDomain() {
        guard ExclusionList.normalisedDomain(newDomain) != nil else { return }
        activity.exclusions.addDomain(newDomain)
        newDomain = ""
    }

    private func addTitleWord() {
        activity.exclusions.addTitleWord(newTitleWord)
        newTitleWord = ""
    }

    // The installed app's name, if it can be found.
    private static func appName(_ bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) }
            .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
    }

    private func chooseExcludedApp() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Exclude"
        panel.message = "Choose an app Nissling should never watch."
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
            activity.exclusions.add(id)
        }
    }
}
