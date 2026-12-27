import AppKit
import SwiftUI

// The Memory tab of Settings.
struct SettingsMemoryTab: View {
    @Bindable var model: SettingsModel
    @Bindable var memory: MemoryStore
    let profile: () -> ProfileService?
    let tidy: () -> MemoryTidyRunner?
    @State var search = ""
    @State var profileStatus: String?
    @State var confirmingForget = false

    var body: some View {
        Form {
            memorySection
            profileSection
            tidySection
            askDailySection
            clipsSection
            if memory.isActive {
                rememberedSection
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Forget everything?", isPresented: $confirmingForget) {
            Button("Forget Everything", role: .destructive) { memory.forgetEverything() }
                .accessibilityIdentifier("VexiMemoryConfirmForget")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All \(memory.notes.count) memory notes will move to the Bin. You can restore them from there.")
        }
    }

    private var memorySection: some View {
        Section("Memory") {
            LabeledContent("Folder") {
                Text(memory.folder?.path(percentEncoded: false) ?? "Not chosen")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("VexiMemoryFolder")
            }
            if let problem = memory.problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("VexiMemoryProblem")
            }
            if memory.isSyncedFolder {
                Text("This folder syncs (iCloud Drive or similar), so your memories leave this Mac by that route. Nissling itself sends nothing.")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("VexiMemorySyncWarning")
            }
            if !memory.isActive {
                Text("Memory is off until you choose a folder, such as your Obsidian vault. Nissling writes only inside a Nissling subfolder there.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Choose Folder…") { chooseFolder() }
                    .accessibilityIdentifier("VexiMemoryChooseFolder")
                Button("Open Folder") { memory.openFolder() }
                    .disabled(!memory.isActive)
                    .accessibilityIdentifier("VexiMemoryOpenFolder")
            }
            // Critique fix 4: with no folder, one line says why, and the whole group is visibly dimmed.
            if !memory.isActive {
                Text("Choose a folder first to turn these on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiMemoryLearningNeedsFolder")
            }
            Group {
                Toggle("Learn from chats", isOn: Binding(
                    get: { memory.isLearningActive },
                    set: { memory.isLearningEnabled = $0 }
                ))
                    .accessibilityIdentifier("VexiMemoryLearning")
                Toggle("Write daily notes", isOn: $model.isDailyNotesEnabled)
                    .accessibilityIdentifier("VexiDailyNotesToggle")
                Text("One note a day in the Daily folder with your calendar titles and note: lines. Local only. Never changes a note that exists.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Triage inbox at launch", isOn: $model.isInboxTriageEnabled)
                    .accessibilityIdentifier("VexiInboxTriageToggle")
                Text("Turns lines in Inbox.md into notes or reminders once at launch. Nothing is deleted.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .disabled(!memory.isActive)
            .opacity(memory.isActive ? 1 : 0.45)
        }
    }

    private var profileSection: some View {
        let service = profile()
        let fileURL = service?.fileURL
        let fileExists = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let canUse = model.isProfileEnabled && memory.isActive && service != nil
        return Section("Profile page") {
            Toggle("Keep a short profile of me", isOn: $model.isProfileEnabled)
                .accessibilityIdentifier("VexiProfileToggle")
            Text("A page of up to 800 characters, in Profile.md, added to local chat only. Never sent to a cloud model. Your edits are kept.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Button("Rebuild profile") { runProfile("Profile rebuilt.") { try $0.rebuild() } }
                    .disabled(!canUse)
                    .accessibilityIdentifier("VexiProfileRebuildButton")
                Button("Open profile file") { if let fileURL { NSWorkspace.shared.open(fileURL) } }
                    .disabled(!fileExists)
                    .accessibilityIdentifier("VexiProfileOpenButton")
                Button("Undo last change") { undoProfile() }
                    .disabled(!canUse)
                    .accessibilityIdentifier("VexiProfileUndoButton")
            }
            if let profileStatus {
                Text(profileStatus)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiProfileStatus")
            }
        }
    }

    // The daily tidy and lint (20b stage 2). Local model only; the runner is not observable, so the
    // status line is read again every second, as the Notes facts line is.
    private var tidySection: some View {
        let runner = tidy()
        return Section("Memory tidy") {
            Toggle("Tidy my memory daily", isOn: $model.isTidyEnabled)
                .disabled(!memory.isActive)
                .accessibilityIdentifier("VexiTidyToggle")
            Text("Once a day, while you are at your Mac and it is plugged in, Nissling merges exact duplicate memories into Memories/Old and lists contradictions, possible duplicates and thin notes in Lint.md. A local model checks the pairs. Nothing is deleted or sent to a cloud model.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if model.isTidyEnabled, memory.isActive, let runner {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let lintExists = runner.lintURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                    VStack(alignment: .leading) {
                        Text(MemoryTidyRunner.statusLine(runner.status))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("VexiTidyStatus")
                        HStack {
                            Button("Tidy now") { runner.startTidyNow() }
                                .disabled(runner.isRunning)
                                .accessibilityIdentifier("VexiTidyNowButton")
                            Button("Open lint file") { if let url = runner.lintURL { NSWorkspace.shared.open(url) } }
                                .disabled(!lintExists)
                                .accessibilityIdentifier("VexiTidyOpenLintButton")
                        }
                    }
                }
            }
        }
    }

    // The once-a-day question (20c F3). No model, no cloud: a fixed bubble, and your typed answer goes
    // to Vexi/Inbox.md as a quick note.
    private var askDailySection: some View {
        Section("Daily question") {
            Toggle("Ask once a day what to keep", isOn: $model.isAskDailyEnabled)
                .disabled(!memory.isActive)
                .accessibilityIdentifier("VexiAskDailyToggle")
            Text("Around 18:00, while you are at your Mac, Nissling asks \"\(AskDaily.line)\" once. Click the bubble to type a note for Inbox.md. Ignoring it counts as the day's answer. Nothing goes to a model.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // "Save this page" (20c F4): the one case where screen text is written to disk, and only on request.
    private var clipsSection: some View {
        Section("Save this page") {
            Toggle("Save screen text to my vault", isOn: $model.isClipsEnabled)
                .disabled(!memory.isActive)
                .accessibilityIdentifier("VexiClipsToggle")
            Text("When you ask (\"save this page\", \"save my screen\" or /clip), Nissling writes the visible text of the front window to the Clips folder. It needs \"Read text on screen\" under Watching. Lines that look secret are left out, but not every secret is caught. A web address on screen is saved too. Safari private windows cannot be detected.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func runProfile(_ success: String, _ work: (ProfileService) throws -> Void) {
        guard let service = profile() else { return }
        do {
            try work(service)
            profileStatus = success
        } catch {
            profileStatus = error.localizedDescription
        }
    }

    private func undoProfile() {
        guard profile()?.canUndo == true else {
            profileStatus = "Nothing to undo."
            return
        }
        runProfile("Undone.") { try $0.undoLast() }
    }

    private var rememberedSection: some View {
        Section("Remembered (\(memory.notes.count))") {
            TextField("Search memories", text: $search)
                .accessibilityIdentifier("VexiMemorySearch")
            let shown = memory.notes.filter {
                search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)
            }
            if shown.isEmpty {
                Text(memory.notes.isEmpty ? "Nothing remembered yet." : "No memories match.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiMemoryEmpty")
            }
            ForEach(shown) { note in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text)
                            .accessibilityIdentifier("VexiMemoryItem")
                        Text("\(note.category.rawValue) · \(note.updated.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show in Finder", systemImage: "folder") { memory.showInFinder(note.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Show in Finder")
                    Button("Delete", systemImage: "trash") { memory.delete(note.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Move to the Bin")
                        .accessibilityIdentifier("VexiMemoryDelete")
                }
            }
            Button("Forget Everything…", role: .destructive) { confirmingForget = true }
                .disabled(memory.notes.isEmpty)
                .accessibilityIdentifier("VexiMemoryForgetAll")
        }
    }

    // The standard folder picker; the sandbox grants Vexi access to what's chosen.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose a folder for Nissling's memory, such as your Obsidian vault. Nissling writes only inside a Nissling subfolder."
        if panel.runModal() == .OK, let url = panel.url {
            memory.chooseFolder(url)
        }
    }
}
