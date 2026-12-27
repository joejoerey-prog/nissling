import AppKit
import SwiftUI

// The Watching tab of Settings.
struct SettingsWatchingTab: View {
    @Bindable var model: SettingsModel
    @Bindable var memory: MemoryStore
    @Bindable var activity: ActivityMonitor
    @Bindable var comments: CommentEngine
    @Bindable var history: History
    let showTestBubble: () -> Void
    @State var search = ""
    @State var historySearch = ""
    @State var confirmingForgetHistory = false
    @State var confirmingForgetToday = false
    @State var confirmingDeleteArchive = false

    // One line saying whether "summarise my screen" can run now, and what is still off if not.
    @ViewBuilder private var summaryReadiness: some View {
        let missing = ScreenText.missingSettings(isWatching: activity.isEnabled, isTitlesEnabled: activity.isTitlesEnabled,
                                                 isScreenTextEnabled: activity.isScreenTextEnabled,
                                                 isAllowed: !activity.needsTitlePermission)
        Text(missing.isEmpty ? "Ready: you can ask me to read or summarise your screen."
                             : "To read or summarise your screen, still turn on: \(missing.joined(separator: ", ")).")
            .font(.callout)
            .foregroundStyle(missing.isEmpty ? Color.secondary : Color.orange)
            .accessibilityIdentifier("VexiScreenSummaryReadiness")
    }

    var body: some View {
        Form {
            awarenessSection
            commentsSection
            if activity.isScreenTextEnabled {
                screenReadSection
            }
            historySection
            seenSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Forget all history?", isPresented: $confirmingForgetHistory) {
            Button("Forget Everything", role: .destructive) { history.forgetEverything() }
                .accessibilityIdentifier("VexiHistoryConfirmForgetAll")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All \(history.count) history entries are deleted from this Mac. This can't be undone.")
        }
        .alert("Delete the history archive?", isPresented: $confirmingDeleteArchive) {
            Button("Move Notes to the Bin", role: .destructive) { history.deleteArchive() }
                .accessibilityIdentifier("VexiHistoryConfirmDeleteArchive")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nissling's history notes in the History folder and the Safari notes in History/Safari, inside your memory folder, move to the Bin, where you can restore them. Nothing else in your folder is touched.")
        }
        .alert("Forget today's history?", isPresented: $confirmingForgetToday) {
            Button("Forget Today", role: .destructive) { history.forgetToday() }
                .accessibilityIdentifier("VexiHistoryConfirmForgetToday")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything recorded since midnight is deleted. This can't be undone.")
        }
    }

    private var awarenessStatus: String {
        if !activity.isEnabled { return "Off" }
        if activity.isPaused { return "Paused" }
        return activity.isCompanionVisible ? "Watching" : "Stopped while Nissling is hidden"
    }

    private var awarenessSection: some View {
        Section("Awareness") {
            Toggle("Watch my work", isOn: $activity.isEnabled)
                .accessibilityIdentifier("VexiAwarenessToggle")
            LabeledContent("Status") {
                Text(awarenessStatus).accessibilityIdentifier("VexiAwarenessStatus")
            }
            Text(activity.isScreenTextEnabled
                 ? "Nissling sees which app is in front, and reads the front window's words only when it reads the screen (below). No typing. It forgets everything when watching stops. Screen words reach disk only if you ask to save a page."
                 : "Nissling sees only which app is in front: no window contents and no typing. Nothing is saved to disk, and it forgets everything when watching stops.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Read window titles", isOn: $activity.isTitlesEnabled)
                .disabled(!activity.isEnabled)
                .accessibilityIdentifier("VexiAwarenessTitlesToggle")
            Text("Adds the front window's title, such as a document or page name. macOS asks for Screen Recording permission for this, but Nissling reads only titles from the window list, never what's on screen.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if activity.needsTitlePermission {
                Text("macOS hasn't allowed Screen Recording for Nissling yet, so it sees app names only. Allow Nissling in Privacy & Security, then quit and reopen it.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("VexiAwarenessTitlePermission")
                Button("Open Privacy Settings") { activity.openScreenRecordingSettings() }
                    .accessibilityIdentifier("VexiAwarenessOpenScreenRecording")
            }
            Toggle("Read text on screen", isOn: $activity.isScreenTextEnabled)
                .disabled(!activity.isEnabled || !activity.isTitlesEnabled)
                .accessibilityIdentifier("VexiAwarenessScreenTextToggle")
            summaryReadiness
            SettingNote(summary: "Reads the front window’s words on your Mac, only when needed. Never sent to a cloud model.", details: "Nissling takes a picture of the front window, reads the words on it on your Mac, then throws the picture away. It reads only just before a comment or when you ask (\u{201C}what's on my screen?\u{201D}), never excluded windows, and never while paused. The words are used once, kept in memory for at most 30 minutes, and are never logged or sent to a cloud model. They are saved only if you turn on \u{201C}Save screen text to my vault\u{201D} in Memory and ask to save a page. Needs window titles on. Safari's private windows can't be told apart, so pause watching for those.")
            Toggle("Use a vision model to see pictures", isOn: $activity.isVisionEnabled)
                .disabled(!activity.isScreenTextEnabled)
                .accessibilityIdentifier("VexiAwarenessVisionToggle")
            if activity.isVisionEnabled {
                Picker("Vision model", selection: $model.visionModel) {
                    Text("Automatic (\(model.automaticVisionModel ?? "none installed"))").tag("")
                    ForEach(model.installedModels, id: \.self) { name in
                        Text(name).tag(name)
                    }
                    if !model.visionModel.isEmpty, !model.installedModels.contains(model.visionModel) {
                        Text("\(model.visionModel) (not installed)").tag(model.visionModel)
                    }
                }
                .accessibilityIdentifier("VexiAwarenessVisionModel")
            }
            SettingNote(summary: "Shows the front window’s picture to a vision model on your Mac. Never saved or sent to a cloud model.", details: "When on, the picture of the front window is also shown to a vision model in Ollama on your Mac (qwen2.5vl unless you choose another), whenever Nissling reads the screen: for your question and before comments. It can then describe photos, products and charts. The picture is shrunk, kept in memory only for that one request, never saved, logged or sent to a cloud model. Slow: 10–30 seconds, and heavy on a 16 GB Mac. If it fails before a comment, the comment uses text only.")
            Button("Show Test Bubble", action: showTestBubble)
                .accessibilityIdentifier("VexiAwarenessTestBubble")
        }
    }

    private var commentsSection: some View {
        Section("Comments") {
            Toggle("Comment on my work", isOn: $comments.isEnabled)
                .accessibilityIdentifier("VexiCommentsToggle")
            Picker("How often", selection: $comments.frequency) {
                Text("Often (every 5 minutes)").tag(CommentPlanner.Frequency.often)
                Text("Rare (every 20 minutes)").tag(CommentPlanner.Frequency.rare)
            }
            .disabled(!comments.isEnabled)
            .accessibilityIdentifier("VexiCommentsFrequency")
            if let quiet = comments.quietUntil, quiet > Date() {
                LabeledContent("Quiet until") {
                    Text(quiet.formatted(date: .abbreviated, time: .shortened))
                        .accessibilityIdentifier("VexiCommentsQuietUntil")
                }
                Button("Stop Being Quiet") { comments.stopBeingQuiet() }
            }
            SettingNote(summary: "Now and then, advice in the thought bubble from your local model.", details: "Now and then Nissling gives advice or a blunt criticism in the thought bubble, based only on the apps and window titles it has seen and what it remembers about you, using your local model. It needs Watch My Work on, and stays quiet while the chat is open, an excluded window or a full-screen app is in front, or you've asked for quiet in the menu.")
        }
    }

    // The last text Vexi read from the front window, so the user can see exactly what it got.
    private var screenReadSection: some View {
        Section("Last Screen Read") {
            if let read = activity.lastScreenRead {
                LabeledContent("When") {
                    Text("\(read.time.formatted(date: .omitted, time: .shortened)), \(read.appName), \(read.purpose.label)")
                        .accessibilityIdentifier("VexiScreenReadInfo")
                }
                Text(read.text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(12)
                    .accessibilityIdentifier("VexiScreenReadText")
                if read.hadPicture {
                    Text("Picture: shown once to the local vision model, then dropped. It isn't kept or shown here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("VexiScreenReadPicture")
                }
                Text(read.droppedLines == 0 ? "No lines dropped by the secret filter."
                     : "\(read.droppedLines) line\(read.droppedLines == 1 ? "" : "s") dropped by the secret filter.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiScreenReadDropped")
            } else {
                Text("Nothing. Nissling hasn't read the screen, or has forgotten it.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiScreenReadEmpty")
            }
            Button("Clear") { activity.clearScreenRead() }
                .disabled(activity.lastScreenRead == nil)
                .accessibilityIdentifier("VexiScreenReadClear")
        }
    }

    // Milestone 6b: writing each old day to the memory vault before it's deleted.
    @ViewBuilder
    private var archiveControls: some View {
        let unavailable = !memory.isActive ? "Choose a memory folder first (Settings → Memory)."
            : !history.isEnabled ? "Turn on Keep a history first." : nil
        Toggle("Save old history to my memory vault", isOn: $history.isArchiveEnabled)
            .disabled(unavailable != nil && !history.isArchiveEnabled)
            .accessibilityIdentifier("VexiHistoryArchiveToggle")
        if let unavailable {
            Text(unavailable)
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("VexiHistoryArchiveUnavailable")
        }
        SettingNote(summary: "Saves each day of history as a note in your vault before it is deleted. Never sent to a cloud model.", details: "Before Nissling deletes old history, it writes each whole day as a note in the History folder in your memory vault, so you can search it in Obsidian and ask me about it. App names and window titles only. Excluded windows stay \u{201C}an excluded app\u{201D}. Never sent to a cloud model, and not a memory: Nissling never learns from these notes. A day is deleted from here only after its note is safely written, and an existing note is never overwritten. The notes stay until you delete them.")
        if history.isArchiveEnabled {
            Text(history.archiveStatus)
                .font(.callout)
                .foregroundStyle(history.archiveProblem == nil ? Color.secondary : Color.orange)
                .accessibilityIdentifier("VexiHistoryArchiveStatus")
            if let result = history.archiveNowResult {
                Text(result).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiHistoryArchiveNowResult")
            }
            HStack {
                Button("Archive Now") { history.archiveNow() }
                    .accessibilityIdentifier("VexiHistoryArchiveNow")
                Button("Delete Archive…", role: .destructive) { confirmingDeleteArchive = true }
                    .disabled(history.archivedDays == 0 && history.safariArchivedDays == 0)
                    .accessibilityIdentifier("VexiHistoryDeleteArchive")
            }
        }
    }

    // Milestone 6: the diary of what you worked on, with search, review and deletion.
    private var historySection: some View {
        Section("History (\(history.count))") {
            Toggle("Keep a history of what I work on", isOn: $history.isEnabled)
                .accessibilityIdentifier("VexiHistoryToggle")
            Picker("Keep for", selection: $history.retentionDays) {
                ForEach(History.retentionChoices, id: \.self) { days in
                    Text(days == 1 ? "1 day" : "\(days) days").tag(days)
                }
            }
            .accessibilityIdentifier("VexiHistoryRetention")
            SettingNote(summary: "Records which app and window title were in front, on this Mac only. Never sent to a cloud model.", details: "Off by default. While Nissling is watching, it writes down which app and window title were in front, and when, so you can ask things like \u{201C}what was I doing at 3pm?\u{201D}. Excluded apps and windows are kept only as \u{201C}an excluded app\u{201D}, with no name or title. No screen text, pictures or typing. Stored only on this Mac, in Nissling's own folder (not your memory vault), never sent to a cloud model, and deleted after the time above.")
            if let problem = history.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            LabeledContent("Stored") {
                Text(history.sizeText).accessibilityIdentifier("VexiHistorySize")
            }
            archiveControls
            TextField("Search history", text: $historySearch)
                .accessibilityIdentifier("VexiHistorySearch")
            let shown = historySearch.trimmingCharacters(in: .whitespaces).isEmpty
                ? Array(history.today.prefix(50)) : history.search(historySearch)
            if shown.isEmpty {
                Text(historySearch.isEmpty ? "Nothing recorded today." : "Nothing matches.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiHistoryEmpty")
            }
            ForEach(shown) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.appName)
                            .foregroundStyle(entry.kind == .app ? .primary : .secondary)
                            .accessibilityIdentifier("VexiHistoryItem")
                        if let title = entry.title {
                            Text(title)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("VexiHistoryItemTitle")
                        }
                        Text("\(entry.start.formatted(date: historySearch.isEmpty ? .omitted : .abbreviated, time: .shortened)) · \(HistoryQuery.minutes(entry.duration))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete", systemImage: "trash") { history.delete(entry) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Delete this entry")
                        .accessibilityIdentifier("VexiHistoryDelete")
                }
            }
            HStack {
                Button("Forget Today…") { confirmingForgetToday = true }
                    .disabled(history.today.isEmpty)
                    .accessibilityIdentifier("VexiHistoryForgetToday")
                Button("Forget Everything…", role: .destructive) { confirmingForgetHistory = true }
                    .disabled(history.count == 0)
                    .accessibilityIdentifier("VexiHistoryForgetAll")
            }
        }
    }

    private var seenSection: some View {
        Section("What Nissling Sees (\(activity.log.entries.count))") {
            if activity.log.entries.isEmpty {
                Text(activity.isWatching ? "Nothing yet." : "Nothing. Nissling isn't watching.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiAwarenessEmpty")
            }
            // Refreshes the durations once a minute while Settings is open.
            TimelineView(.everyMinute) { _ in
                ForEach(activity.log.entries.reversed()) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.appName)
                                .foregroundStyle(entry.isExcluded || entry.isAway ? .secondary : .primary)
                                .accessibilityIdentifier("VexiAwarenessItem")
                            if let title = entry.title {
                                Text(title)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .accessibilityIdentifier("VexiAwarenessItemTitle")
                            }
                            Text("\(entry.start.formatted(date: .omitted, time: .shortened)) · \(Self.minutes(activity.duration(of: entry)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", systemImage: "xmark.circle") { activity.remove(entry) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Forget this")
                            .accessibilityIdentifier("VexiAwarenessRemove")
                    }
                }
            }
            Button("Clear") { activity.clear() }
                .disabled(activity.log.entries.isEmpty)
                .accessibilityIdentifier("VexiAwarenessClear")
        }
    }

    private static func minutes(_ duration: TimeInterval) -> String {
        let minutes = Int(duration / 60)
        return minutes < 1 ? "under a minute" : "\(minutes) min"
    }
}
