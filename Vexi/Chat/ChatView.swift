import AppKit
import SwiftUI

// The glass chat panel's contents: the conversation, any error, and the text field.
struct ChatView: View {
    @Bindable var session: ChatSession
    var onClose: () -> Void
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            header
            messages
            slashList
            inputRow
            if let status = session.slashStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("VexiSlashStatus")
            }
        }
        .padding(12)
        .frame(width: ChatPanelController.size.width, height: ChatPanelController.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.35), lineWidth: 1)
        )
        .onAppear { inputFocused = true }
        .onChange(of: session.focusRequest) { inputFocused = true }
    }

    private var header: some View {
        HStack {
            Text(session.companionName).font(.headline)
            if let label = session.cloudLabel {
                // Shown whenever the next reply would go to the cloud.
                Label(label, systemImage: "cloud.fill")
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiChatCloudLabel")
            }
            Spacer()
            Button("Clear conversation", systemImage: "trash") { session.clear() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Clear conversation")
                .accessibilityIdentifier("VexiChatClear")
            Button("Close", systemImage: "xmark") { onClose() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Close")
                .accessibilityIdentifier("VexiChatClose")
        }
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(session.taskRows.filter { $0.afterMessageCount == 0 }) { row in
                        TaskRowView(session: session, row: row)
                    }
                    // A notice made before any message (an accepted note fact in an empty chat).
                    ForEach(session.notices.filter { $0.afterMessageCount == 0 }) { notice in
                        noticeRow(notice)
                    }
                    ForEach(Array(session.conversation.messages.enumerated()), id: \.offset) { index, message in
                        bubble(for: message)
                        ForEach(session.notices.filter { $0.afterMessageCount == index + 1 }) { notice in
                            noticeRow(notice)
                        }
                        ForEach(session.taskRows.filter { $0.afterMessageCount == index + 1 }) { row in
                            TaskRowView(session: session, row: row)
                        }
                    }
                    ForEach(session.noteSuggestions) { suggestion in
                        noteSuggestionRow(suggestion)
                    }
                    if let problem = session.noteSuggestionsProblem {
                        Text(problem)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("VexiNoteFactProblem")
                    }
                    if session.isListening {
                        Label("Listening… press Stop when you're done (2 minutes at most).", systemImage: "mic.fill")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("VexiChatListening")
                    }
                    if let status = session.lookupStatus {
                        Text(status)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("VexiChatLookup")
                    } else if session.isAwaitingReply, session.conversation.messages.last?.role != .assistant {
                        Text("Thinking…")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("VexiChatThinking")
                    }
                    if let error = session.errorMessage {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("VexiChatError")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
            }
            .onChange(of: session.conversation) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.errorMessage) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.noteSuggestions) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.notices) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.taskRows) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: session.lookupStatus) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    // Links only where a reply carries them; every other message stays plain text.
    private func messageText(_ message: ChatMessage) -> Text {
        guard !message.links.isEmpty else { return Text(message.content) }
        var text = AttributedString(message.content)
        var from = text.startIndex
        for link in message.links {
            guard let range = text[from...].range(of: link.label) else { continue }
            text[range].link = link.url
            from = range.upperBound
        }
        return Text(text)
    }

    private func bubble(for message: ChatMessage) -> some View {
        let isUser = message.role == .user
        return HStack {
            if isUser { Spacer(minLength: 32) }
            messageText(message)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isUser ? Color.accentColor.opacity(0.25) : Color.white.opacity(0.35),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityIdentifier(isUser ? "VexiChatUserMessage" : "VexiChatReply")
            if !isUser { Spacer(minLength: 32) }
        }
    }

    // Memory lines: what Vexi remembered (with Undo), and "Remember this?" questions.
    @ViewBuilder
    private func noticeRow(_ notice: MemoryNotice) -> some View {
        let text = notice.candidate.text
        switch notice.state {
        case .remembered:
            HStack(spacing: 6) {
                Image(systemName: "brain")
                Text("Remembered: \(text)")
                    .accessibilityIdentifier("VexiMemoryNotice")
                Spacer(minLength: 4)
                Button("Undo") { session.undo(notice) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("VexiMemoryUndo")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        case .forgotten:
            Text("Forgotten: \(text)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("VexiMemoryNotice")
        case .asking:
            VStack(alignment: .leading, spacing: 4) {
                Text("Remember this? “\(text)”")
                    .accessibilityIdentifier("VexiMemoryNotice")
                HStack {
                    Button("Yes") { session.answer(notice, remember: true) }
                        .accessibilityIdentifier("VexiMemoryYes")
                    Button("No") { session.answer(notice, remember: false) }
                        .accessibilityIdentifier("VexiMemoryNo")
                }
            }
            .font(.callout)
            .padding(8)
            .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .declined:
            Text("Not remembered: \(text)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("VexiMemoryNotice")
        }
    }

    // A fact suggested from a note (20d stage 2): same look as the "Remember this?" question.
    private func noteSuggestionRow(_ suggestion: NoteFactsStore.Suggestion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Remember this? “\(suggestion.text)”")
                .accessibilityIdentifier("VexiNoteFactText")
            let origin = Text(NoteFacts.origin(title: suggestion.noteTitle, modified: suggestion.noteModified))
            Group {
                if let url = NotesLines.noteURL(suggestion.noteID) {
                    Link(destination: url) { origin }
                } else {
                    origin
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("VexiNoteFactSource")
            if let old = session.replacedText(for: suggestion) {
                Text("Replaces: \(old)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiNoteFactReplaces")
            }
            HStack {
                Button("Yes") { session.acceptNoteSuggestion(suggestion) }
                    .accessibilityIdentifier("VexiNoteFactYes")
                Button("No") { session.declineNoteSuggestion(suggestion) }
                    .accessibilityIdentifier("VexiNoteFactNo")
            }
        }
        .font(.callout)
        .padding(8)
        .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            TextField("Talk to \(session.companionName)…", text: $session.draft)
                .textFieldStyle(.roundedBorder)
                .focused($inputFocused)
                .onSubmit { session.send() }
                .onKeyPress(phases: .down) { handleSlashKey($0) }
                .accessibilityIdentifier("VexiChatInput")
            // Milestone 9: press to listen, press again to stop. Shown only with the switch on.
            if session.listenAvailable {
                Button(session.isListening ? "Stop Listening" : "Listen",
                       systemImage: session.isListening ? "stop.circle.fill" : "mic.fill") { session.toggleListening() }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(session.isListening ? .red : .primary)
                    .disabled(session.isAwaitingReply)
                    .help(session.isListening ? "Stop listening" : "Listen: speak and I'll type it here")
                    .accessibilityIdentifier("VexiChatListen")
            }
            if session.isAwaitingReply {
                Button("Stop") { session.stop() }
                    .accessibilityIdentifier("VexiChatStop")
            } else {
                Button("Send") { session.send() }
                    .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("VexiChatSend")
            }
        }
    }

    // Slash mode only; in normal chat every key is left alone.
    private func handleSlashKey(_ press: KeyPress) -> KeyPress.Result {
        guard let mode = SlashCommand.parse(session.draft) else { return .ignored }
        if press.key == .upArrow { session.moveSlashSelection(-1); return .handled }
        if press.key == .downArrow { session.moveSlashSelection(1); return .handled }
        if press.key == .escape { session.cancelSlash(); return .handled }
        if press.key == .tab, case .menu(let prefix) = mode {
            let entries = SlashCommand.matches(prefix)
            if entries.indices.contains(session.slashSelection) { session.pickSlashCommand(entries[session.slashSelection]) }
            return .handled
        }
        guard case .search = mode else { return .ignored }
        if press.key == .return, press.modifiers.contains(.command) { session.runSlash(.reveal); return .handled }
        if press.modifiers == [.command, .shift], press.characters.lowercased() == "c" {
            session.runSlash(.copy)
            return .handled
        }
        return .ignored
    }

    // The commands for "/", or the "/search" results, just above the input row.
    @ViewBuilder
    private var slashList: some View {
        switch SlashCommand.parse(session.draft) {
        case .menu(let prefix):
            slashBox {
                ForEach(Array(SlashCommand.matches(prefix).enumerated()), id: \.offset) { index, entry in
                    Button { session.pickSlashCommand(entry) } label: {
                        HStack {
                            Text("/\(entry.name)").bold()
                            Text(entry.summary).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                    .background(selection(index))
                    .accessibilityIdentifier("VexiSlashCommand")
                }
            }
        case .run:
            if let notice = session.slashNotice {
                slashBox { Text(notice).foregroundStyle(.secondary) }
            } else if !session.slashTasks.isEmpty {
                slashBox {
                    ForEach(Array(session.slashTasks.enumerated()), id: \.offset) { index, name in
                        HStack(spacing: 6) {
                            Image(systemName: "terminal").frame(width: 16)
                            Text(name).lineLimit(1)
                            Spacer(minLength: 4)
                            Button("Run\u{2026}") { session.pickSlashTask(name) }
                                .accessibilityIdentifier("VexiSlashRunTask")
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .padding(4)
                        .background(selection(index))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("VexiSlashTaskRow")
                    }
                }
            }
        case .mail, .sync, .daily, .summarise, .clip, .notes:
            EmptyView()
        case .note:
            slashBox { Text("Return saves this to Inbox.md").foregroundStyle(.secondary) }
        case .search:
            if let notice = session.slashNotice {
                slashBox { Text(notice).foregroundStyle(.secondary) }
            } else if !session.slashResults.isEmpty {
                slashBox {
                    ForEach(Array(session.slashResults.enumerated()), id: \.offset) { index, item in
                        slashRow(item, index: index)
                    }
                }
            }
        case nil:
            EmptyView()
        }
    }

    private func slashBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2, content: content)
            .font(.callout)
            .padding(6)
            .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("VexiSlashList")
    }

    private func slashRow(_ item: FoundItem, index: Int) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 16, height: 16)
            Text(item.displayName).lineLimit(1).truncationMode(.middle)
            if let warning = FileRules.program(item.url, home: FileManager.default.homeDirectoryForCurrentUser) {
                Text(warning).font(.caption).bold()
            }
            Text(session.slashFolder(item))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            Button("Open") { session.runSlash(.open, on: item) }
                .accessibilityIdentifier("VexiSlashOpen")
            Button("Finder") { session.runSlash(.reveal, on: item) }
                .accessibilityIdentifier("VexiSlashFinder")
            Button("Copy") { session.runSlash(.copy, on: item) }
                .accessibilityIdentifier("VexiSlashCopy")
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .padding(4)
        .background(selection(index))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("VexiSlashRow")
    }

    private func selection(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(index == session.slashSelection ? Color.accentColor.opacity(0.25) : Color.clear)
    }
}

// A script Vexi was asked to run (Milestone 11c): Run and Cancel first, then live status,
// Stop, and the output in a box. Memory only; the output goes nowhere else.
private struct TaskRowView: View {
    // The output box, opened with a plain button: a disclosure arrow didn't respond to clicks in this panel.
    @State private var isOutputOpen = false
    @Bindable var session: ChatSession
    let row: TaskRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "terminal")
                Text(row.name).bold().accessibilityIdentifier("VexiTaskName")
                if let argument = row.argument {
                    Text(argument).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .accessibilityIdentifier("VexiTaskArgument")
                }
            }
            switch row.state {
            case .asking:
                HStack {
                    Button("Run") { session.runTask(row) }.accessibilityIdentifier("VexiTaskRun")
                    Button("Cancel") { session.cancelTask(row) }.accessibilityIdentifier("VexiTaskCancel")
                }
            case .cancelled:
                Text("Cancelled.").foregroundStyle(.secondary).accessibilityIdentifier("VexiTaskStatus")
            case .refused(let line):
                Text(line).foregroundStyle(.secondary).accessibilityIdentifier("VexiTaskStatus")
            case .started(let id):
                if let run = session.tasks?.run(id) {
                    runStatus(run)
                } else {
                    // Older than the last 20 runs.
                    Text("Finished running.").foregroundStyle(.secondary).accessibilityIdentifier("VexiTaskStatus")
                }
            }
        }
        .font(.callout)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("VexiTaskRow")
    }

    @ViewBuilder
    private func runStatus(_ run: TaskRunner.TaskRun) -> some View {
        HStack {
            if run.isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Running\u{2026} \(max(0, Int(context.date.timeIntervalSince(run.startTime)))) s")
                }
                .accessibilityIdentifier("VexiTaskStatus")
                Spacer()
                Button("Stop") { session.tasks?.stop(run.id) }.accessibilityIdentifier("VexiTaskStop")
            } else {
                Text(Self.statusText(run.status)).accessibilityIdentifier("VexiTaskStatus")
            }
        }
        if case .failed = run.status, !run.stderrTail.isEmpty {
            Text(run.stderrTail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .textSelection(.enabled)
                .accessibilityIdentifier("VexiTaskStderr")
        }
        Button(isOutputOpen ? "Hide Output" : "Show Output") { isOutputOpen.toggle() }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("VexiTaskOutput")
        if isOutputOpen {
            VStack(alignment: .leading, spacing: 4) {
                if run.totalBytes > TaskRunner.maxOutputBytes {
                    Text("(showing the last 64 KB)").font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(run.output.isEmpty ? "(no output)" : run.output)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("VexiTaskOutputText")
                }
                .frame(maxHeight: 150)
                Button("Copy Output") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(run.output, forType: .string)
                }
                .accessibilityIdentifier("VexiTaskCopyOutput")
            }
        }
    }

    private static func statusText(_ status: TaskRunner.Status) -> String {
        switch status {
        case .running: "Running\u{2026}"
        case .finished: "Finished"
        case .failed(let code): "Failed (exit \(code))"
        case .timedOut: "Timed out"
        case .stopped: "Stopped"
        case .couldNotStart(let message): "Couldn\u{2019}t start: \(message)"
        }
    }
}
