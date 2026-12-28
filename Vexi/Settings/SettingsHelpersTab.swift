import AppKit
import SwiftUI

// The Helpers tab of Settings.
struct SettingsHelpersTab: View {
    @Bindable var model: SettingsModel
    @Bindable var reminders: Reminders
    @Bindable var weather: WeatherReporter
    @Bindable var triage: MailTriageRunner
    let tasks: TaskRunner
    let openScriptsFolder: () -> Void
    @State var confirmingDeleteReminders = false
    @State var weatherPlace = ""

    var body: some View {
        Form {
            calendarMailSection
            fileHelpSection
            tasksSection
            remindersSection
            healthSection
            weatherSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Delete all reminders?", isPresented: $confirmingDeleteReminders) {
            Button("Delete All", role: .destructive) { reminders.deleteAll() }
                .accessibilityIdentifier("VexiRemindersConfirmDeleteAll")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All \(reminders.upcoming.count) reminders are deleted. This can't be undone.")
        }
    }

    // Milestone 10a: the weather in the bubble.
    private var weatherSection: some View {
        Section("Weather") {
            Toggle("Show the weather in the bubble", isOn: $weather.isEnabled)
                .accessibilityIdentifier("VexiWeatherToggle")
            HStack {
                TextField("Town or city", text: $weatherPlace)
                    .accessibilityIdentifier("VexiWeatherPlace")
                    .onSubmit { Task { await weather.setPlace(weatherPlace) } }
                Button("Save") { Task { await weather.setPlace(weatherPlace) } }
                    .disabled(weather.isSavingPlace || weatherPlace.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("VexiWeatherSave")
            }
            if let name = weather.placeName {
                Text("Place: \(name)")
                    .accessibilityIdentifier("VexiWeatherFound")
            }
            if let error = weather.placeError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("VexiWeatherError")
            }
            Text("Off by default. When on, Nissling shows the weather once after 7:00 each day, then every 3 hours. Saving a place sends its name to Open-Meteo once; after that only its coordinates are sent. Nothing about you or your work goes with them, and the weather isn't saved.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // Calendar and mail, answered in chat only (CalendarAndMailScope.md).
    private var calendarMailSection: some View {
        Section("Calendar & Mail") {
            Toggle("Calendar", isOn: $model.isCalendarEnabled)
                .accessibilityIdentifier("VexiCalendarToggle")
            Text("Off by default. When on, you can ask in chat about your calendar (\u{201C}what's on tomorrow?\u{201D}). Nissling reads only each event's title, times, all-day flag and calendar name, at most 10 at a time, from the calendars on this Mac. To include Google, add it in System Settings → Internet Accounts. macOS asks for Calendar access the first time.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Let Nissling add events", isOn: $model.isCalendarWriteEnabled)
                .accessibilityIdentifier("VexiCalendarWriteToggle")
            Text("Off by default. When on, ask in chat (\u{201C}add lunch with Sam on Friday at 1pm\u{201D}) and Nissling shows a draft. Nothing is saved until you say yes, and each event needs its own yes. Nissling never edits, moves or deletes events.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Mail", isOn: $model.isMailEnabled)
                .accessibilityIdentifier("VexiMailToggle")
            Text("Off by default. When on, you can ask in chat about your inbox (\u{201C}any unread mail from Sam?\u{201D}). Nissling reads the sender, subject, date and read state of your \(MailQuery.scanLimit) newest inbox messages, never the message text, and shows at most 10. With Full Disk Access, Nissling reads Mail's own files, read-only, even with Mail closed, and sees nothing newer than Mail's last run; without it, Nissling asks Mail while it's open, and macOS asks once whether Nissling may control Mail. Nissling starts Mail only for typed /sync or the automatic fetch below, hidden, and quits it again. It never sends, replies or drafts.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Fetch mail automatically", isOn: $model.isAutoMailFetchEnabled)
                .disabled(!model.isMailEnabled)
                .accessibilityIdentifier("VexiAutoMailFetchToggle")
            Text("Off by default, and needs Mail on. Asks Mail to check for new mail about 20 seconds after the Mac wakes and every 30 minutes, never while the screen is locked. If Mail is closed, it is launched hidden every 30 minutes, then quit again unless you have shown it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Morning mail triage", isOn: $triage.isEnabled)
                .disabled(!model.isMailEnabled)
                .accessibilityIdentifier("VexiTriageToggle")
            Button("Run now") { triage.runNow() }
                .disabled(!model.isMailEnabled || !triage.isEnabled || triage.isRunning)
                .accessibilityIdentifier("VexiTriageRunNow")
            Text("Off by default, and needs Mail on. At 08:00, or when the Mac next wakes before noon, Nissling reads your newest \(MailTriage.maxMessages) unread emails, including their text, and asks the local model which need you. The text goes to the local model only, never to the internet or a cloud model, and isn't kept. The bubble shows counts and the top sender; tap it for a list.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Save reply drafts", isOn: $model.isTriageDraftsEnabled)
                .disabled(!triage.isEnabled)
                .accessibilityIdentifier("VexiTriageDraftsToggle")
            Toggle("Flag mail that needs you", isOn: $model.isTriageFlagsEnabled)
                .disabled(!triage.isEnabled)
                .accessibilityIdentifier("VexiTriageFlagsToggle")
            Toggle("Add to-dos to Inbox.md", isOn: $model.isTriageTodosEnabled)
                .disabled(!triage.isEnabled)
                .accessibilityIdentifier("VexiTriageTodosToggle")
            Text("Only for mail the model says needs you. Drafts are saved, never sent, and the local model writes them, so read them first. Drafts and flags need Mail open. Nissling never moves or deletes mail.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Calendar and mail stay on this Mac: they never go to a cloud model, aren't remembered and aren't kept in the history.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // Finding and opening files and apps in chat (FullDiskFileAssistantScope.md).
    private var fileHelpSection: some View {
        Section("File and App Help") {
            Toggle("Let Nissling find and open files and apps", isOn: $model.isFileHelpEnabled)
                .accessibilityIdentifier("VexiFileHelpToggle")
            Text("Off by default. When on, ask in chat (\u{201C}where is report.pdf?\u{201D}, \u{201C}where are my screenshots?\u{201D}, \u{201C}open Safari\u{201D}). Nissling searches names only, never what's inside, shows at most 10, and opens something only after you say yes. It never moves, changes, deletes or runs anything.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LabeledContent("Full Disk Access") {
                Text(model.hasFullDiskAccess ? "Granted" : "Not granted")
                    .accessibilityIdentifier("VexiFileHelpAccess")
            }
            Text(model.hasFullDiskAccess
                 ? "Nissling can search the whole disk, but always skips private places: ~/.ssh, ~/.gnupg, ~/.aws, Keychains, Cookies, Mail, Messages, Safari data, password-manager vaults, Time Machine backups, and .env, .pem, .key and .p12 files."
                 : "Without it, Nissling searches only your home folder, the app folders and the folders below, and macOS keeps protected folders such as Mail, Messages and Safari data closed. Grant it in System Settings → Privacy & Security → Full Disk Access; Nissling can't grant it itself. The same private places are always skipped.")
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(model.fileHelpFolders, id: \.self) { path in
                HStack {
                    Text(path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("VexiFileHelpFolder")
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { model.fileHelpFolders.removeAll { $0 == path } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            Button("Add Folder…") { chooseFileHelpFolder() }
                .accessibilityIdentifier("VexiFileHelpAddFolder")
            TextField("Left out of results", text: $model.fileHelpNoiseText)
                .accessibilityIdentifier("VexiFileHelpNoise")
            Text("Results inside these folders are left out, separated by commas. A name matches a whole folder name; \u{201C}*.ext\u{201D} matches a file type. Private places such as keys, Mail and Messages are always skipped, whatever this list says.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("File names and paths stay on this Mac: they never go to a cloud model, aren't remembered and aren't kept in the history.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func chooseFileHelpFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Choose a folder Nissling may search by name without Full Disk Access."
        if panel.runModal() == .OK, let path = panel.url?.standardizedFileURL.path, !model.fileHelpFolders.contains(path) {
            model.fileHelpFolders.append(path)
        }
    }

    // Milestone 11d: Mac health jabs and keep awake.
    private var healthSection: some View {
        Section("Mac Health") {
            Toggle("Tell me when my Mac is struggling", isOn: $model.isHealthEnabled)
                .accessibilityIdentifier("VexiHealthToggle")
            Text("Off by default. Nissling checks: CPU above 85 % for 5 minutes, under 10 GB free disk, battery under 15 % and not charging, critical memory pressure, and a Mac running hot. At most once an hour for each. Quiet time and a hidden Nissling hold them back. Nothing is kept or sent anywhere.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Keep awake: ask in chat, \u{201C}keep my Mac awake for 2 hours\u{201D} or \u{201C}until 6pm\u{201D}, up to 12 hours. " + KeepAwakeLines.lidNote)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // Milestone 11c: running the user's own scripts.
    private var tasksSection: some View {
        Section("Tasks") {
            Toggle("Let Nissling run my scripts", isOn: $model.isTasksEnabled)
                .accessibilityIdentifier("VexiTasksToggle")
            Text("Off by default. When on, say \u{201C}run backup\u{201D} in chat, use /run, or pick one from Run Task in the menu bar. From chat, a task row shows first and nothing starts until you press Run.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LabeledContent("Scripts found") {
                Text(model.taskNames.isEmpty ? "None yet" : model.taskNames.joined(separator: ", "))
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("VexiTasksFound")
            }
            Button("Open Scripts Folder", action: openScriptsFolder)
                .accessibilityIdentifier("VexiTasksOpenFolder")
            Stepper("Stop a script after \(model.taskTimeoutMinutes) minute\(model.taskTimeoutMinutes == 1 ? "" : "s")",
                    value: $model.taskTimeoutMinutes, in: 1...60)
                .accessibilityIdentifier("VexiTasksTimeout")
            if !tasks.runs.isEmpty {
                Text("Last runs")
                ForEach(tasks.runs) { run in
                    LabeledContent(run.taskName) {
                        Text("\(Self.runStatus(run.status)), \(run.startTime.formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("VexiTasksRun")
                }
            }
            Text("Only files in this folder can run, and Nissling asks before it runs a new or changed one. Nissling never writes there.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Scripts start with a basic PATH (/usr/bin, /bin, /usr/sbin, /sbin, Homebrew); set your own if you need more.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("A script runs with Nissling\u{2019}s permissions (see Permissions), so only add scripts you trust.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("A Shortcut\u{2019}s argument must be a file or folder path.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private static func runStatus(_ status: TaskRunner.Status) -> String {
        switch status {
        case .running: "Running"
        case .finished: "Finished"
        case .failed(let code): "Failed (exit \(code))"
        case .timedOut: "Timed out"
        case .stopped: "Stopped"
        case .couldNotStart: "Couldn\u{2019}t start"
        }
    }

    // Milestone 7c: reminders set in chat, soonest first.
    private var remindersSection: some View {
        Section("Reminders (\(reminders.upcoming.count))") {
            if reminders.upcoming.isEmpty {
                Text("None. Ask in the chat: \u{201C}remind me in 20 minutes to check the oven\u{201D} or \u{201C}remind me at 3pm to call Sam\u{201D}.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("VexiRemindersEmpty")
            }
            ForEach(reminders.upcoming) { reminder in
                HStack {
                    VStack(alignment: .leading) {
                        Text(reminder.text).accessibilityIdentifier("VexiReminderText")
                        Text(ReminderParser.describe(reminder.due, now: Date()))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("VexiReminderTime")
                    }
                    Spacer()
                    Button("Delete", systemImage: "minus.circle") { reminders.delete(reminder.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("VexiReminderDelete")
                }
            }
            Button("Delete All…") { confirmingDeleteReminders = true }
                .disabled(reminders.upcoming.isEmpty)
                .accessibilityIdentifier("VexiRemindersDeleteAll")
            Text("Shown in the thought bubble when due, while Nissling is visible; a reminder due while Nissling is hidden or quit shows when it's back. Saved on this Mac only, never sent to a cloud model, and never a memory.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
