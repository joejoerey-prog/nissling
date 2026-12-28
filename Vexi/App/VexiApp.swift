import AppKit

@main
enum VexiApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var companion: CompanionWindowController?
    private var menuBar: MenuBarController?
    private var chat: ChatPanelController?
    private var settings: SettingsWindowController?
    private var firstRun: LookFirstRunController?
    private var setupGuide: SetupGuideController?
    private var memory: MemoryStore?
    private var profile: ProfileService?  // kept for Settings to reach (Milestone 20b)
    private var noteFacts: NoteFactsRunner?
    private var tidy: MemoryTidyRunner?  // the daily memory tidy (Milestone 20b stage 2)
    private var askDaily: AskDailyRunner?  // the once-a-day "anything worth keeping?" bubble (Milestone 20c F3)
    private var mailAutoSync: MailAutoSync?
    private var activity: ActivityMonitor?
    private var bubble: ThoughtBubbleController?
    private var comments: CommentEngine?
    private var cloud: CloudAccount?
    private var reminders: Reminders?
    private var weather: WeatherReporter?
    private var triage: MailTriageRunner?
    private var tasks: TaskRunner?
    private var health: MacHealthMonitor?
    private var keepAwake: KeepAwake?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // MARK: Launch, settings, model and lookup
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.editMenuBar()
        // Copies the old sandbox data before anything reads settings; UI tests skip it.
        let migration = ProcessInfo.processInfo.arguments.contains(VexiPreferences.testPreferencesArgument)
            ? nil : OldContainerMigration.run()
        let preferences = VexiPreferences.forLaunch()
        // UI tests select the fake model so they never depend on Ollama.
        let client: any ModelClient = ProcessInfo.processInfo.arguments.contains(FakeModelClient.launchArgument)
            ? FakeModelClient()
            : OllamaClient()
        // Web lookup is present but only used when the user turns it on in Settings.
        let lookup: any LookupService = ProcessInfo.processInfo.arguments.contains(FakeLookupService.launchArgument)
            ? FakeLookupService()
            : WebLookupClient()

        // Cloud chat (Milestone 4c) is off until the user turns it on in Settings. UI tests
        // use a fake OpenRouter and an in-memory key, never the Keychain or the network.
        let arguments = ProcessInfo.processInfo.arguments
        let fakeCloud = arguments.contains(VexiPreferences.testPreferencesArgument)
            && arguments.contains(CloudAccount.fakeCloudArgument)
        if fakeCloud {
            CloudAccount.seedForTests(preferences, expensive: arguments.contains(CloudAccount.fakeExpensiveArgument))
        }
        // MARK: Cloud chat
        let cloudClient: any CloudModelClient = fakeCloud ? FakeCloudClient() : OpenRouterClient()
        let cloud = CloudAccount(preferences: preferences,
                                 secrets: fakeCloud ? InMemorySecretStore("fake-key") : KeychainStore())

        // MARK: Memory, activity, companion and chat session
        let memory = MemoryStore(preferences: preferences)
        let profile = ProfileService(memory: memory, preferences: preferences)
        self.profile = profile
        let sources = ActivityMonitor.sources()
        let activity = ActivityMonitor(preferences: preferences, source: sources.apps, titles: sources.titles,
                                       screenReader: ActivityMonitor.screenReader(),
                                       session: ActivityMonitor.sessionWatcher(),
                                       browsers: ActivityMonitor.browserSource(),
                                       secure: ActivityMonitor.secureInputSource(),
                                       focusedReader: ActivityMonitor.focusedReader())
        if migration == .blocked {
            activity.note("Old settings couldn't be read. Turn on Full Disk Access for Nissling, then relaunch.")
        }
        let companion = CompanionWindowController(preferences: preferences)
        let bubble = ThoughtBubbleController(preferences: preferences)
        let session = ChatSession(client: client, preferences: preferences, memory: memory, profile: profile, lookup: lookup,
                                  cloud: cloud, cloudClient: cloudClient)
        let chat = ChatPanelController(session: session, preferences: preferences)
        // Calendar and mail in chat, off until switched on in Settings. UI tests use made-up
        // ones, so they never read the user's calendar or mail.
        let testing = arguments.contains(VexiPreferences.testPreferencesArgument)
        // Test-only: one note-facts round at launch needs both switches on, so they are set here, before
        // Settings reads them. Only ever on the isolated test settings.
        // The fake notes are needed too, so a test round can never read the real notes.
        let noteFactsNow = testing && arguments.contains(NoteFactsRunner.nowArgument)
            && arguments.contains(FakeAppleNotesSource.launchArgument)
        if noteFactsNow {
            preferences.isAppleNotesEnabled = true
            preferences.isNoteFactsEnabled = true
        }
        // MARK: Calendar, mail, files, Safari history, Apple Notes
        let calendarSource: any CalendarSource = testing && arguments.contains(FakeCalendarSource.launchArgument)
            ? FakeCalendarSource() : EventKitCalendarSource()
        let mailSource: any MailSource = testing && arguments.contains(FakeMailSource.launchArgument)
            ? FakeMailSource(synced: arguments.contains(FakeMailSource.syncedArgument) ? Date().addingTimeInterval(-3 * 3600) : nil) : CombinedMailSource(files: MailFileSource(), fallback: MailAppSource())
        let calendarMail = CalendarMailAssistant(preferences: preferences, calendar: calendarSource, mail: mailSource)
        session.calendarMail = calendarMail
        // File and app help, off until switched on in Settings. UI tests use a made-up disk.
        let fileSource: any FileSource = testing && arguments.contains(FakeFileSource.launchArgument)
            ? FakeFileSource() : SpotlightFileSource()
        let fileHelp = FileHelpAssistant(preferences: preferences, source: fileSource)
        session.fileHelp = fileHelp
        // One Safari reader for chat (12a) and the archive (12a stage 2). UI tests use a made-up history.
        let safariSource: any SafariHistorySource = testing ? FakeSafariHistory.source() : SQLiteSafariHistory()
        // Safari history in chat (12a), off until switched on in Settings. The local model may
        // re-rank the matches; UI tests use a made-up history.
        let safariHistory = SafariHistoryAssistant(
            preferences: preferences,
            source: safariSource,
            rerank: { [weak preferences] prompt in
                guard let model = await Self.localChatModel(client, preferred: preferences?.selectedModel) else { return nil }
                return try? await client.completeJSON(model: model, messages: [ChatMessage(role: .user, content: prompt)])
            })
        session.safariHistory = safariHistory
        // Apple Notes questions (20d), off until switched on in Settings. UI tests use made-up notes
        // and a throwaway index, so they never read or write the user's real ones. The local model
        // writes the answer; nothing here can reach the cloud client.
        let fakeNotes = testing && arguments.contains(FakeAppleNotesSource.launchArgument)
        let notesSource: any AppleNotesSource = fakeNotes ? FakeAppleNotesSource() : SQLiteAppleNotes()
        let notesIndexFile = testing
            ? FileManager.default.temporaryDirectory.appending(path: "VexiUITestNotes-\(UUID().uuidString)/AppleNotesIndex.sqlite")
            : AppleNotesIndex.defaultURL
        let appleNotes = NotesAssistant(
            preferences: preferences, source: notesSource, indexFile: notesIndexFile,
            answer: { [weak preferences] messages in
                guard let model = await Self.localChatModel(client, preferred: preferences?.selectedModel) else { return nil }
                var text = ""
                do {
                    for try await piece in client.streamReply(model: model, messages: messages) { text += piece }
                } catch { return nil }
                return text
            },
            // The learning model if set and installed, else the chat model, as learning does. Local only.
            relatedWords: { [weak preferences] messages in
                guard let installed = try? await client.installedModels() else { return nil }
                let chat = try? ChatSession.chatModel(preferred: preferences?.selectedModel, installed: installed)
                guard let model = MemoryExtractor.learningModel(preferred: preferences?.learningModel, installed: installed, fallback: chat)
                else { return nil }
                return try? await client.completeJSON(model: model, messages: messages, temperature: 0)
            })
        session.appleNotes = appleNotes
        // Running the user's own scripts, off until switched on in Settings. UI tests use a
        // made-up folder. Counts only go to the diagnostics, never names or output.
        // MARK: Tasks, comments, history, reminders, weather
        let fakeTasks = testing && arguments.contains(TaskRunner.fakeLaunchArgument)
        let taskFolder = fakeTasks ? TaskRunner.fakeFolder() : TaskLibrary.folder()
        let taskItems: () -> [TaskItem] = { TaskLibrary.list(in: taskFolder) }
        let tasks = TaskRunner(
            timeoutSeconds: { [weak preferences] in Double(preferences?.taskTimeoutMinutes ?? 5) * 60 },
            approvals: ScriptApprovals(store: testing ? InMemorySecretStore()
                : KeychainStore(service: ScriptApprovals.keychainService, account: "approved")),
            // The made-up UI test scripts are approved without a question.
            confirm: { item, changed in fakeTasks || Self.confirmScript(item, changed: changed) })
        self.tasks = tasks
        session.tasks = tasks
        session.taskItems = taskItems
        tasks.onDiagnostic = { [weak activity] line in activity?.note(line) }
        let comments = CommentEngine(preferences: preferences, activity: activity, client: client, memory: memory)
        // Milestone 6: the diary of your day, off until switched on in Settings.
        let history = History(preferences: preferences, fileURL: History.defaultFileURL())
        history.safariSource = safariSource
        // Milestone 7c: reminders set in chat, saved in Vexi's container.
        let reminders = Reminders(fileURL: Reminders.defaultFileURL(), timing: Reminders.timing())
        // Milestone 10a: the weather in the bubble, off until switched on in Settings.
        let weatherSource: any WeatherSource = arguments.contains(VexiPreferences.testPreferencesArgument)
            && arguments.contains(FakeWeatherSource.launchArgument) ? FakeWeatherSource() : WebLookupClient()
        let weather = WeatherReporter(preferences: preferences, source: weatherSource)
        // Milestone 14b: the morning mail triage, off until switched on in Settings. UI tests use
        // the made-up mail. The model is the local one: `client` is Ollama (or the fake under test),
        // never OpenRouter, even with cloud chat on.
        // Milestone 14c: drafts, flags and to-dos for mail that needs you, each off until switched on.
        // Under the fake mail, Mail itself is never touched, and the ledger is kept in memory.
        // MARK: Mail triage
        let mailWriter: any MailWriting = testing && arguments.contains(FakeMailSource.launchArgument)
            ? FakeMailWriter() : MailAppWriter()
        let triage = MailTriageRunner(preferences: preferences, mail: mailSource, writer: mailWriter,
                                      ledger: MailActionLedger(fileURL: MailActionLedger.defaultFileURL()))
        triage.rank = { [weak preferences] messages in
            guard let model = await Self.localChatModel(client, preferred: preferences?.selectedModel) else { return nil }
            return try? await client.completeJSON(model: model, messages: messages, contextSize: 8192)
        }
        triage.write = { [weak preferences] messages in
            guard let model = await Self.localChatModel(client, preferred: preferences?.selectedModel) else { return nil }
            var text = ""
            do {
                for try await piece in client.streamReply(model: model, messages: messages) { text += piece }
            } catch { return nil }
            // A timeout may end the stream early: half a reply must not become a draft.
            return Task.isCancelled ? nil : text
        }
        triage.saveTodo = { [weak memory] line in
            if case .saved = QuickNote.save(line, vaultRoot: memory?.folder) { return true }
            return false
        }
        triage.eventCount = {
            let start = Calendar.current.startOfDay(for: Date())
            guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start),
                  let items = try? await calendarSource.events(from: start, to: end) else { return nil }
            return items.count
        }
        triage.reminderCount = { [weak reminders] in
            reminders?.upcoming.filter { Calendar.current.isDateInToday($0.due) }.count
        }
        self.triage = triage
        // MARK: Settings, menu bar, and the weather, health and keep-awake wiring
        let settings = SettingsWindowController(preferences: preferences, client: client, memory: memory,
                                                activity: activity, comments: comments, bubble: bubble,
                                                cloud: cloud, cloudClient: cloudClient, history: history,
                                                session: session, reminders: reminders, weather: weather, triage: triage,
                                                fileHelp: fileHelp, appleNotes: appleNotes, tasks: tasks, taskItems: taskItems,
                                                taskFolder: { fakeTasks ? taskFolder : TaskLibrary.createFolder() },
                                                noteFacts: { [weak self] in self?.noteFacts },
                                                profile: { [weak self] in self?.profile },
                                                tidy: { [weak self] in self?.tidy })
        let menuBar = MenuBarController(companion: companion)
        menuBar.memory = memory
        menuBar.activity = activity
        menuBar.comments = comments
        menuBar.cloud = cloud
        menuBar.reminders = reminders
        menuBar.tasksEnabled = { [weak preferences] in preferences?.isTasksEnabled ?? false }
        menuBar.taskItems = taskItems
        menuBar.onRunTask = { [weak tasks, weak session, weak bubble] item in
            // The menu click is the choice. A refusal (too many, already running) is said in the bubble.
            switch tasks?.start(item, argument: nil) {
            case .failure(.tooMany): bubble?.show(TaskLines.tooMany, kind: .notice)
            case .failure(.alreadyRunning): bubble?.show(TaskLines.alreadyRunning(item.name), kind: .notice)
            default: break
            }
            session?.onStateChange?()
        }
        menuBar.onOpenScriptsFolder = { NSWorkspace.shared.open(fakeTasks ? taskFolder : TaskLibrary.createFolder()) }
        self.cloud = cloud
        self.reminders = reminders
        self.weather = weather
        // Shown only while Vexi is visible and free: not hidden or locked, chat closed,
        // no bubble up, not quiet. Otherwise it waits for the next minute's check.
        weather.canShow = { [weak companion, weak chat, weak bubble, weak comments] in
            guard companion?.window?.isVisible == true, !WeatherReporter.isScreenLocked,
                  chat?.isOpen != true, bubble?.isVisible != true else { return false }
            return (comments?.quietUntil ?? .distantPast) <= Date()
        }
        weather.show = { [weak bubble] line in bubble?.show(line, kind: .notice) }
        // The triage follows the weather's rule, and also waits while watching is paused.
        triage.canShow = { [weak weather, weak activity] in
            weather?.canShow() == true && activity?.isPaused != true
        }
        triage.show = { [weak bubble] line in bubble?.show(line, kind: .notice) }
        triage.activity = { [weak activity] line in activity?.note(line) }
        // Milestone 11d: Mac health jabs, off until switched on in Settings. They follow the
        // weather's rule (visible, free, not quiet); a warning that can't show is dropped.
        let fakeHealth = testing && arguments.contains(FakeHealthSource.launchArgument)
        let health = MacHealthMonitor(preferences: preferences,
                                      source: fakeHealth ? FakeHealthSource() : SystemHealthSource(),
                                      interval: fakeHealth ? .seconds(2) : .seconds(60))
        health.onDiagnostic = { [weak activity] line in activity?.note(line) }
        health.onWarning = { [weak bubble, weak weather] line in
            guard weather?.canShow() == true else { return }
            bubble?.show(line, kind: .comment)
        }
        self.health = health
        // Keep awake from chat; the bubble says when it ends.
        let keepAwake = KeepAwake()
        keepAwake.onDiagnostic = { [weak activity] line in activity?.note(line) }
        keepAwake.onEnded = { [weak bubble] in bubble?.show(KeepAwakeLines.ended, kind: .notice) }
        self.keepAwake = keepAwake
        session.keepAwake = keepAwake
        menuBar.keepAwake = keepAwake
        weather.activity = { [weak activity] line in activity?.note(line) }
        self.comments = comments
        self.memory = memory
        self.activity = activity
        self.bubble = bubble
        self.companion = companion
        self.chat = chat
        self.settings = settings
        settings.onLookChange = { [weak companion] look in companion?.setLook(look) }
        settings.onNameChange = { [weak companion, weak session] in
            companion?.setName()
            session?.refreshCompanionName()
        }
        self.menuBar = menuBar

        // MARK: Companion, bubble and chat callbacks
        session.onStateChange = { [weak companion, weak session] in
            guard let session else { return }
            companion?.setMood(session.mood)
            companion?.setListening(session.isListening)
            // Chatting keeps Vexi awake (Milestone 3b).
            companion?.noteActivity()
        }
        // Finished: the thinking mood ends, and with the chat closed the bubble says how it went.
        tasks.onFinish = { [weak bubble, weak chat, weak session] run in
            session?.onStateChange?()
            // A run with a chat row shows its ending there; one started from the menu always gets the bubble.
            let shownInChat = chat?.isOpen == true && session?.hasTaskRow(for: run.id) == true
            guard !shownInChat, let line = TaskLines.bubble(name: run.taskName, status: run.status) else { return }
            bubble?.show(line, kind: .notice)
        }
        companion.isChatOpen = { [weak chat] in chat?.isOpen ?? false }
        companion.isBubbleShowing = { [weak bubble] in bubble?.isVisible ?? false }
        bubble.onShown = { [weak companion] in companion?.talk() }
        companion.onClick = { [weak companion, weak chat, weak bubble, weak session] in
            guard let companion, let frame = companion.window?.frame else { return }
            bubble?.hide()
            // Milestone 7d: with a missed comment, the click opens the chat with it.
            if let missed = companion.missedComment {
                companion.setMissedComment(nil)
                // Comments can draw on memories, so they stay out of cloud chat history (D4).
                session?.addVexiMessage(missed, excludedFromCloud: true)
                chat?.open(beside: frame)
                return
            }
            chat?.toggle(beside: frame)
        }
        bubble.onMissedComment = { [weak companion] text in companion?.setMissedComment(text) }
        companion.onHide = { [weak chat, weak bubble, weak activity] in
            chat?.close()
            bubble?.hide()
            activity?.setCompanionVisible(false)
        }
        companion.onShow = { [weak activity, weak reminders] in
            activity?.setCompanionVisible(true)
            // A reminder held while Vexi was hidden shows now (decision C3).
            reminders?.deliver()
        }
        menuBar.onTalkToVexi = { [weak companion, weak chat, weak bubble] in
            guard let companion else { return }
            companion.showCompanion()
            companion.noteActivity()
            bubble?.hide()
            if let frame = companion.window?.frame { chat?.open(beside: frame) }
        }
        if let window = companion.window { bubble.attach(to: window) }
        bubble.onOpen = { [weak companion, weak chat, weak session, weak triage] text, kind in
            guard let companion else { return }
            if kind == .comment || kind.isReminder { session?.addVexiMessage(text, excludedFromCloud: true) }
            // The morning mail bubble opens the chat with the ranked list, kept out of the cloud and memory.
            if let triage, let list = triage.lastList, text == triage.lastBubble {
                session?.addVexiMessage(list, excludedFromCloud: true)
            }
            // The daily question opens the chat with a quick note started, and adds no message (20c F3).
            // An unsent draft is kept.
            if kind == .ask, let session { session.draft = AskDaily.draftAfterClick(current: session.draft) }
            companion.showCompanion()
            if let frame = companion.window?.frame { chat?.open(beside: frame) }
        }
        activity.onWatchingChange = { [weak companion, weak activity] in
            companion?.setWatching(activity?.isWatching ?? false, eyesShut: activity?.isOnExcluded ?? false,
                                   passwordPaused: activity?.isPasswordPaused ?? false)
        }
        activity.onNotice = { [weak bubble] text in bubble?.show(text, kind: .notice) }
        // A jab gets a squash-and-hop just before it shows (Milestone 3b).
        comments.show = { [weak bubble, weak companion] text, kind in
            guard kind == .jab, let companion else {
                bubble?.show(text, kind: .comment)
                return
            }
            companion.react(.hop)
            Task { @MainActor [weak bubble] in
                try? await Task.sleep(for: .milliseconds(250))
                bubble?.show(text, kind: .comment)
            }
        }
        comments.isChatOpen = { [weak chat] in chat?.isOpen ?? false }
        comments.isReplyRunning = { [weak session] in session?.isAwaitingReply ?? false }
        activity.history = history
        // Milestone 9: press-to-listen; UI tests use a canned transcript, never the microphone.
        session.listener = arguments.contains(VexiPreferences.testPreferencesArgument)
            && arguments.contains(FakeSpeechListener.launchArgument) ? FakeSpeechListener() : AppleSpeechListener()
        menuBar.canListen = { [weak session] in session?.listenSwitch ?? false }
        menuBar.onListen = { [weak companion, weak chat, weak bubble, weak session] in
            guard let companion, let session else { return }
            companion.showCompanion()
            companion.noteActivity()
            bubble?.hide()
            if let frame = companion.window?.frame { chat?.open(beside: frame) }
            session.startListening()
        }
        session.history = history
        comments.history = history
        history.note = { [weak activity] line in activity?.note(line) }
        // Milestone 6b: the archive writes to the memory vault's Vexi/History folder.
        history.vaultRoot = { [weak memory] in memory?.folder }
        history.prune()
        bubble.onLessLikeThis = { [weak comments] text in comments?.lessLikeThis(text) }
        menuBar.onOpenSettings = { [weak settings] in settings?.present() }
        menuBar.onOpenSettingsTab = { [weak settings] in settings?.present(tab: $0) }
        menuBar.onOpenSetupGuide = { [weak self] in self?.showSetupGuide(client: client) }
        session.onDiagnostic = { [weak activity] line in activity?.note(line) }
        calendarMail.onDiagnostic = { [weak activity] line in activity?.note(line) }
        fileHelp.onDiagnostic = { [weak activity] line in activity?.note(line) }
        safariHistory.onDiagnostic = { [weak activity] line in activity?.note(line) }
        appleNotes.onDiagnostic = { [weak activity] line in activity?.note(line) }
        // MARK: Note facts
        // Fact suggestions from notes (20d stage 2): a background loop, off until switched on. Not run
        // under UI tests unless asked, and then on a throwaway store. The announcement comes next step.
        let noteFactsFile = testing
            ? FileManager.default.temporaryDirectory.appending(path: "VexiUITestNoteFacts-\(UUID().uuidString)/NoteFacts.sqlite")
            : NoteFactsStore.defaultURL
        if !testing || noteFactsNow, let noteFactsStore = try? NoteFactsStore(fileURL: noteFactsFile) {
            let runner = NoteFactsRunner(
                preferences: preferences, notes: appleNotes, store: noteFactsStore, memory: .init(isActive: { memory.isActive }, notes: { memory.notes },
                              rivals: { memory.rivals(for: $0) }),
                client: client,
                isAway: { [weak activity] in activity?.isAway == true || WeatherReporter.isScreenLocked })
            runner.onDiagnostic = { [weak activity] line in activity?.note(line) }
            runner.onStoreDeleted = { [weak session] in session?.refreshNoteSuggestions() }
            session.noteFactsStore = noteFactsStore
            // One fixed line, shown like the weather: only while Vexi is visible and free (not hidden,
            // locked, chat open or busy). With the chat open the rows appear there instead.
            runner.onNewSuggestions = { [weak bubble, weak weather, weak session] count in
                session?.refreshNoteSuggestions()
                guard weather?.canShow() == true else { return }
                bubble?.show(NoteFacts.bubbleLine(count: count), kind: .notice)
            }
            runner.start(runNow: noteFactsNow)
            self.noteFacts = runner
        }
        // MARK: Memory tidy
        // The daily tidy and lint (20b stage 2): a wake-up every 10 minutes that does nothing until the
        // switch is on, the Mac is plugged in and unlocked, Ollama answers and a day has passed. It gets
        // the local model client only, never the cloud client. Not run under UI tests unless asked.
        let tidyNow = testing && arguments.contains(MemoryTidyRunner.nowArgument)
        if !testing || tidyNow {
            let runner = MemoryTidyRunner(
                memory: memory, preferences: preferences, client: client,
                isEnabled: { preferences.isTidyEnabled },
                isAway: { [weak activity] in activity?.isAway == true || WeatherReporter.isScreenLocked },
                rebuildProfile: { if preferences.isProfileEnabled { try? profile.rebuild() } })
            runner.onDiagnostic = { [weak activity] line in activity?.note(line) }
            runner.start()
            if tidyNow { runner.startTidyNow() }
            self.tidy = runner
        }
        // MARK: Daily question
        // Once a day from 18:00, while you are at the Mac, one fixed bubble asks what to keep (20c F3).
        // No model and no cloud client. Not run under UI tests unless asked; the test flag makes it
        // 19:00 now and wake every 2 seconds, and everything else is the real rule.
        let askNow = testing && arguments.contains(AskDailyRunner.nowArgument)
        if !testing || askNow {
            let runner = AskDailyRunner(
                isEnabled: { preferences.isAskDailyEnabled },
                isMemoryActive: { memory.isActive },
                isAway: { [weak activity] in activity?.isAway == true || WeatherReporter.isScreenLocked },
                lastAsked: { preferences.askDailyLastAsked },
                setLastAsked: { preferences.askDailyLastAsked = $0 },
                show: { [weak bubble] line in bubble?.show(line, kind: .ask) ?? false },
                now: { askNow ? (Calendar.current.date(bySettingHour: 19, minute: 0, second: 0, of: Date()) ?? Date()) : Date() },
                interval: askNow ? 2 : AskDailyRunner.wakeInterval)
            runner.start()
            self.askDaily = runner
        }
        session.readScreen = { [weak activity] cloudInUse in
            guard let activity else { return .failure(.notWatching) }
            return await activity.readScreen(for: .question, cloudInUse: cloudInUse)
        }
        session.readFocused = { [weak activity] cloudInUse in
            guard let activity else { return .failure(.notWatching) }
            return await activity.readFocused(cloudInUse: cloudInUse)
        }
        session.readClip = { [weak activity] in
            guard let activity else { return .failure(.notWatching) }
            // No model sees a clip, so cloud chat doesn't block it (F4 decision D5).
            return await activity.readScreen(for: .clip, cloudInUse: false)
        }
        session.readQRCode = { [weak activity] in
            guard let activity else { return .failure(.notWatching) }
            return await activity.readScreen(for: .qrCode, cloudInUse: false)
        }
        session.quickNoteFolder = { [weak memory] in memory?.folder }
        // MARK: Daily note, inbox triage, mail fetch
        // Daily note (20c F1). Calendar titles only when the Calendar switch is on and access was granted
        // before; this never asks macOS for anything.
        let writeDaily: (Date) async -> DailyNote.Outcome = { [weak memory, weak preferences] day in
            guard let preferences, preferences.isDailyNotesEnabled else { return .off }
            let root = memory?.folder
            if let root, DailyNote.exists(day: day, vaultRoot: root) { return .exists }
            var events: [CalendarItem] = []
            if preferences.isCalendarEnabled {
                let start = Calendar.current.startOfDay(for: day)
                if let end = Calendar.current.date(byAdding: .day, value: 1, to: start) {
                    // A calendar error writes nothing: an empty note would never be replaced.
                    do { events = try await calendarSource.events(from: start, to: end) } catch { return .calendarUnavailable }
                }
            }
            return DailyNote.write(day: day, vaultRoot: root, enabled: preferences.isDailyNotesEnabled, events: events)
        }
        session.writeDailyNote = writeDaily
        // At launch: yesterday's note, if there isn't one. No timer.
        Task { @MainActor [weak activity] in
            if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) {
                _ = await writeDaily(yesterday)
            }
            // After yesterday's note, so that note is written from the lines as they were, before this run adds the done mark.
            let triage = InboxTriageRunner.run(enabled: preferences.isInboxTriageEnabled, vaultRoot: memory.folder,
                                               addReminder: { reminders.add(due: $0, text: $1) != nil })
            if triage.failed { activity?.note("Inbox triage: failed, Inbox.md could not be written.") }
        }
        // "/sync" under the fake mail does nothing and reports Mail open, so no test touches Mail.
        if testing && arguments.contains(FakeMailSource.launchArgument) {
            session.fetchMail = { _ in .alreadyOpen }
        } else {
            let fetcher = MailFetcher()
            session.fetchMail = { try await fetcher.fetch(onStart: $0) }
        }
        // Automatic fetch (14f): never touches Mail under test fakes or test preferences.
        let autoFetch: () async throws -> Void = testing || arguments.contains(FakeMailSource.launchArgument)
            ? { } : { _ = try await MailFetcher().fetch() }
        let autoSync = MailAutoSync(
            preferences: preferences,
            isAway: { [weak activity] in activity?.isAway == true || WeatherReporter.isScreenLocked },
            isManualSyncing: { [weak session] in session?.isSyncingNow == true },
            fetch: autoFetch)
        autoSync.onDiagnostic = { [weak activity] line in activity?.note(line) }
        session.isAutoFetching = { [weak autoSync] in autoSync?.isBusy == true }
        autoSync.start()
        mailAutoSync = autoSync
        session.runMailNow = { [weak triage] () -> MailTriageRunner.RunRefusal? in
            guard let triage else { return .off }
            return triage.runNow()
        }
        activity.onScreenRead = { [weak companion] in companion?.flashScreenRead() }
        cloud.onChange = { [weak companion, weak cloud] in
            companion?.setUsesCloud(cloud?.isInUse ?? false)
        }
        companion.setUsesCloud(cloud.isInUse)

        // MARK: Reminders
        session.reminders = reminders
        reminders.note = { [weak activity] line in activity?.note(line) }
        // A due reminder shows only while Vexi is visible, and isn't repeated while it's up.
        // With the chat open it's added there too, once.
        var announced = Set<UUID>()
        reminders.onDue = { [weak bubble, weak companion, weak chat, weak session, weak preferences] reminder, late in
            guard let bubble, companion?.window?.isVisible == true, !bubble.isShowingReminder else { return }
            let text = ReminderLines.due(text: reminder.text, dueAt: reminder.due, late: late,
                                         personality: preferences?.isPersonalityEnabled ?? true, jab: reminder.id.hashValue)
            bubble.show(text, kind: .reminder(reminder.id))
            if chat?.isOpen == true, !announced.contains(reminder.id) {
                announced.insert(reminder.id)
                session?.addVexiMessage(text, excludedFromCloud: true)
            }
        }
        bubble.onReminderDone = { [weak reminders] id in reminders?.done(id) }
        bubble.onReminderSnooze = { [weak reminders] id in reminders?.snooze(id) }

        companion.restoreOnLaunch()
        if preferences.needsFirstRunLookChoice {
            let firstRun = LookFirstRunController(preferences: preferences)
            firstRun.onChoose = { [weak companion] look in companion?.setLook(look) }
            // Release on the next turn: the close can run inside the SwiftUI button action, which must return first.
            firstRun.onClose = { [weak self] in
                Task { @MainActor in
                    self?.firstRun = nil
                    self?.showSetupGuide(client: client)
                }
            }
            self.firstRun = firstRun
            firstRun.show()
        }
        reminders.start()
        health.start()
    }

    // Cancel is first, so a stray Return never approves a script.
    private static func confirmScript(_ item: TaskItem, changed: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = changed ? "This script changed since you approved it" : "Run this script for the first time?"
        alert.informativeText = "\(item.url.path)\n\nIt runs with Nissling's permissions. Approve it only if you know what it does."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Approve and Run")
        alert.window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    // One guide window at a time: the menu item brings an open one to the front.
    private func showSetupGuide(client: any ModelClient) {
        if let setupGuide { setupGuide.show(); return }
        let guide = SetupGuideController(client: client)
        guide.onClose = { [weak self] in Task { @MainActor in self?.setupGuide = nil } }
        guide.onStartChat = { [weak self] in self?.menuBar?.onTalkToVexi?() }
        setupGuide = guide
        guide.show()
    }

    // The installed local model Vexi chats with: the user's pick if installed, else the first. Nil if none.
    private static func localChatModel(_ client: any ModelClient, preferred: String?) async -> String? {
        guard let installed = try? await client.installedModels() else { return nil }
        return try? ChatSession.chatModel(preferred: preferred, installed: installed)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Scripts still running when Vexi quits are stopped.
        mailAutoSync?.stop()
        tidy?.stop()
        askDaily?.stop()
        tasks?.stopAll()
        keepAwake?.releaseAll()
    }

    // Vexi shows no menu bar, but text boxes only get ⌘Z, ⌘X, ⌘C, ⌘V and ⌘A through an Edit menu.
    private static func editMenuBar() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let bar = NSMenu()
        bar.addItem(NSMenuItem())  // the app menu slot
        bar.addItem(item)
        return bar
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        companion?.showCompanion()
        return true
    }
}
