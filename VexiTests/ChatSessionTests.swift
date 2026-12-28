import Foundation
import Testing

// Drives the real ChatSession with the fake local model and a cloud client that records
// every request, to check what may and may not reach the cloud (AGENTS.md, "Cloud models").
// Calendar and mail lines are not covered here: they need a CalendarMailAssistant with fake
// sources; the quick note, QR and task intents below use the same excludedFromCloud marking.

private final class CloudRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[ChatMessage]] = []

    func record(_ messages: [ChatMessage]) {
        lock.lock()
        calls.append(messages)
        lock.unlock()
    }

    var all: [[ChatMessage]] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var sentText: [String] { all.flatMap { $0 }.map(\.content) }
}

private struct RecordingCloudClient: CloudModelClient {
    let recorder: CloudRecorder

    func models(apiKey: String?) async throws -> [CloudModel] { [] }

    func streamReply(apiKey: String, model: String, messages: [ChatMessage],
                     maxTokens: Int, denyTraining: Bool) -> AsyncThrowingStream<CloudEvent, Error> {
        recorder.record(messages)
        return AsyncThrowingStream { continuation in
            continuation.yield(.accepted)
            continuation.yield(.text("Cloud says ok."))
            continuation.yield(.usage(costUSD: 0.0001, promptTokens: 1, completionTokens: 1))
            continuation.finish()
        }
    }
}

@MainActor
private final class Seen {
    var screenCloudFlag: Bool?
}

extension VexiTestMemoryFolder {
@MainActor
final class ChatSessionTests {
    private var defaults: UserDefaults!
    private var preferences: VexiPreferences!
    private let suiteName = "VexiChatSessionTests-\(UUID().uuidString)"

    // The memory store's test mode uses a folder inside Application Support.
    private var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }

    init() async throws {
        defaults = UserDefaults(suiteName: suiteName)
        preferences = VexiPreferences(defaults: defaults)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: testRoot)
        defaults.removePersistentDomain(forName: suiteName)
        preferences = nil
        defaults = nil
    }

    private struct Rig {
        let session: ChatSession
        let account: CloudAccount
        let memory: MemoryStore
        let profile: ProfileService
        let recorder: CloudRecorder
    }

    // Cloud chat is ready but off until the test calls enableCloud. Learning is off unless asked for.
    private func makeRig(expensive: Bool = false, learning: Bool = false, client: any ModelClient = FakeModelClient()) -> Rig {
        CloudAccount.seedForTests(preferences, expensive: expensive)
        let account = CloudAccount(preferences: preferences, secrets: InMemorySecretStore("sk-test"))
        account.acceptDisclosure()
        let memory = MemoryStore(preferences: preferences, arguments: [
            MemoryStore.testFolderArgument,
            VexiPreferences.testPreferencesArgument,
            VexiPreferences.resetPreferencesArgument,
        ])
        memory.isLearningEnabled = learning
        let profile = ProfileService(memory: memory, preferences: preferences)
        let recorder = CloudRecorder()
        let session = ChatSession(client: client, preferences: preferences, memory: memory, profile: profile,
                                  cloud: account, cloudClient: RecordingCloudClient(recorder: recorder))
        return Rig(session: session, account: account, memory: memory, profile: profile, recorder: recorder)
    }

    private func enableCloud(_ rig: Rig) {
        #expect(rig.account.setEnabled(true))
        #expect(rig.account.isInUse)
    }

    private func candidate(_ text: String) -> MemoryExtractor.Candidate {
        MemoryExtractor.Candidate(text: text, category: .preference, evidence: text, updating: nil, isSensitive: false)
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                Issue.record("Timed out waiting")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // Sends a chat message and waits for the reply (or the fixed line) to finish.
    private func ask(_ session: ChatSession, _ text: String) async throws {
        session.draft = text
        session.send()
        try await waitUntil { !session.isAwaitingReply }
    }

    // MARK: 1. Recalled memory and the profile never reach the cloud

    @Test func testCloudRequestNeverHoldsARecalledMemoryOrTheProfile() async throws {
        preferences.isProfileEnabled = true
        let rig = makeRig()
        #expect(rig.memory.save(candidate("Likes jasmine tea from Kyoto.")) != nil)
        #expect(rig.memory.save(candidate("Works as a lighthouse keeper.")) != nil)
        try rig.profile.rebuild()
        #expect(rig.profile.promptText().contains("lighthouse"), "The profile must have text for this test to mean anything")

        // Locally, the memory and profile are used, and the reply is marked.
        try await ask(rig.session, "What tea do I like?")
        let localReply = try #require(rig.session.conversation.messages.last)
        #expect(localReply.content.contains("[profile in prompt]"), "The profile reached the local prompt")
        #expect(localReply.excludedFromCloud)

        enableCloud(rig)
        try await ask(rig.session, "Tell me something nice.")
        #expect(rig.recorder.all.count == 1)
        let sent = rig.recorder.sentText
        #expect(sent.contains("Tell me something nice."))
        for text in sent {
            #expect(!text.contains("jasmine"), "A recalled memory reached the cloud")
            #expect(!text.contains("lighthouse"), "The profile reached the cloud")
            #expect(!text.contains(Personality.profileHeading), "The profile heading reached the cloud")
        }
    }

    @Test(arguments: ["summarise my screen", "summarise this"])
    func testScreenAndSummaryPromptsHoldNoMemoryOrProfile(question: String) async throws {
        preferences.isProfileEnabled = true
        let rig = makeRig()
        #expect(rig.memory.save(candidate("Works as a lighthouse keeper.")) != nil)
        try rig.profile.rebuild()
        rig.session.readScreen = { _ in
            .success(ScreenRead(time: Date(), appName: "Claude", purpose: .question, text: "Build succeeded.",
                                droppedLines: 0, seconds: 0.1))
        }
        rig.session.readFocused = { _ in
            .success(.init(source: .selection, appName: "Safari", text: "Sales up 12 percent.", droppedLines: 0))
        }
        try await ask(rig.session, question)
        let reply = try #require(rig.session.conversation.messages.last)
        #expect(!reply.content.contains("[profile in prompt]"), "The profile reached the prompt")
        #expect(reply.excludedFromCloud)
    }

    // MARK: 2. Messages marked excludedFromCloud are left out

    @Test func testMessagesMarkedPrivateAreLeftOutOfTheCloudRequest() async throws {
        let rig = makeRig()
        rig.session.quickNoteFolder = { rig.memory.folder }
        try await ask(rig.session, "note call the dentist about my teeth")
        let ok1 = rig.session.conversation.messages.allSatisfy(\.excludedFromCloud)
        #expect(ok1)

        enableCloud(rig)
        try await ask(rig.session, "hello there")
        #expect(rig.recorder.all.count == 1)
        let sent = rig.recorder.sentText
        #expect(sent.contains("hello there"))
        #expect(!sent.contains { $0.contains("dentist") }, "A marked message reached the cloud")
        #expect(rig.session.conversation.messages.contains { $0.content == CalendarMailLines.cloudStripped }, "The chat says something was left out")
    }

    // MARK: 3. Fixed-rule intents mark their messages

    @Test func testQuickNoteIsMarkedExcludedFromCloud() async throws {
        let rig = makeRig()
        rig.session.quickNoteFolder = { rig.memory.folder }
        try await ask(rig.session, "note buy oat milk")
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.excludedFromCloud) == [true, true])
    }

    // Launch 07/12/2026: with no memory folder, "remember …" says nothing was saved and never reaches a model.
    @Test func testRememberWithNoFolderSaysNothingWasSaved() async throws {
        let client = CountingModelClient()
        let memory = MemoryStore(preferences: preferences, arguments: [])
        #expect(!memory.isActive)
        let session = ChatSession(client: client, preferences: preferences, memory: memory)
        try await ask(session, "remember my favourite colour is green")
        let messages = session.conversation.messages
        #expect(messages.last?.content == RememberRequest.memoryOffLine)
        #expect(messages.map(\.excludedFromCloud) == [true, true])
        #expect(client.replyCalls == 0)
    }

    @Test func testRememberWithAFolderStillReachesTheModel() async throws {
        let client = CountingModelClient()
        let rig = makeRig(learning: true, client: client)
        #expect(rig.memory.isActive)
        try await ask(rig.session, "remember my favourite colour is green")
        #expect(client.replyCalls == 1)
        #expect(!rig.session.conversation.messages.contains { $0.content == RememberRequest.memoryOffLine })
        #expect(!rig.session.conversation.messages.contains { $0.content == RememberRequest.learningOffLine })
    }

    // Finding C, 08/12/2026: a folder but "Learn from chats" off says nothing was saved and never reaches a model.
    @Test func testRememberWithLearningOffSaysNothingWasSaved() async throws {
        let client = CountingModelClient()
        let rig = makeRig(learning: false, client: client)
        #expect(rig.memory.isActive)
        try await ask(rig.session, "remember my favourite colour is green")
        let messages = rig.session.conversation.messages
        #expect(messages.last?.content == RememberRequest.learningOffLine)
        #expect(messages.map(\.excludedFromCloud) == [true, true])
        #expect(client.replyCalls == 0)
    }

    // Milestone 20c F4: on, off, a refused read and a failed write.
    private func clipRead() -> ScreenRead {
        ScreenRead(time: Date(), appName: "Safari", purpose: .clip, text: "clipped words", droppedLines: 0,
                   seconds: 0.1, windowTitle: "A page")
    }

    private func clips(_ root: URL?) -> [String] {
        guard let root else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Nissling/Clips").path)) ?? []
    }

    @Test func testSavePageWritesOneClipEvenWithCloudOn() async throws {
        preferences.isClipsEnabled = true
        let rig = makeRig()
        enableCloud(rig)
        rig.session.quickNoteFolder = { rig.memory.folder }
        rig.session.readClip = { .success(self.clipRead()) }
        try await ask(rig.session, "save this page")
        #expect(clips(rig.memory.folder).count == 1)
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.excludedFromCloud) == [true, true])
        #expect(messages.last?.content.contains("clipped words") == false)
        #expect(rig.recorder.all.isEmpty)
    }

    @Test func testSavePageWithTheSwitchOffReadsAndWritesNothing() async throws {
        preferences.isClipsEnabled = false
        let rig = makeRig()
        rig.session.quickNoteFolder = { rig.memory.folder }
        var reads = 0
        rig.session.readClip = { reads += 1; return .success(self.clipRead()) }
        try await ask(rig.session, "save my screen")
        #expect(reads == 0)
        #expect(clips(rig.memory.folder).isEmpty)
        #expect(rig.session.conversation.messages.last?.content == ScreenClip.offLine)
    }

    @Test func testSwitchTurnedOffDuringTheReadWritesNothing() async throws {
        preferences.isClipsEnabled = true
        let rig = makeRig()
        rig.session.quickNoteFolder = { rig.memory.folder }
        rig.session.readClip = { self.preferences.isClipsEnabled = false; return .success(self.clipRead()) }
        try await ask(rig.session, "save this page")
        #expect(clips(rig.memory.folder).isEmpty)
        #expect(rig.session.conversation.messages.last?.content == ScreenClip.offLine)
    }

    @Test func testRefusedReadWritesNothing() async throws {
        preferences.isClipsEnabled = true
        let rig = makeRig()
        rig.session.quickNoteFolder = { rig.memory.folder }
        rig.session.readClip = { .failure(.excluded) }
        try await ask(rig.session, "save this page")
        #expect(clips(rig.memory.folder).isEmpty)
        #expect(rig.session.conversation.messages.last?.content == ScreenText.Refusal.excluded.message)
    }

    @Test func testFailedWriteSaysSo() async throws {
        preferences.isClipsEnabled = true
        let rig = makeRig()
        // A file where the folder should be, so nothing can be written under it.
        let blocked = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        rig.session.quickNoteFolder = { blocked }
        rig.session.readClip = { .success(self.clipRead()) }
        try await ask(rig.session, "save this page")
        #expect(rig.session.conversation.messages.last?.content == ScreenClip.reply(for: .failed))
    }

    @Test func testQRAnswerIsMarkedExcludedFromCloud() async throws {
        let rig = makeRig()
        rig.session.readQRCode = { .failure(.noWindow) }
        try await ask(rig.session, "read this qr code")
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.excludedFromCloud) == [true, true])
        #expect((messages.last?.content) == ScreenText.Refusal.noWindow.message)
    }

    @Test func testSummaryRefusalIsMarkedExcludedFromCloud() async throws {
        let rig = makeRig()
        rig.session.readFocused = { _ in .failure(.nothingFocused) }
        try await ask(rig.session, "summarise this")
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.excludedFromCloud) == [true, true])
        #expect(messages.last?.content == FocusedContent.Refusal.nothingFocused.message)
    }

    @Test func testSummaryWithNothingSelectedReadsTheScreenInstead() async throws {
        let rig = makeRig()
        rig.session.readFocused = { _ in .failure(.nothingFocused) }
        rig.session.readScreen = { _ in
            .success(ScreenRead(time: Date(), appName: "Canary Mail", purpose: .question, text: "Hi Joe, lunch at one?",
                                droppedLines: 0, seconds: 0.1))
        }
        try await ask(rig.session, "summarise this")
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.last?.content != FocusedContent.Refusal.nothingFocused.message)
    }

    @Test func testSummaryIsRefusedWhileCloudChatIsOn() async throws {
        let rig = makeRig()
        enableCloud(rig)
        let seen = Seen()
        rig.session.readFocused = { cloudInUse in
            seen.screenCloudFlag = cloudInUse
            return .failure(.cloud)
        }
        try await ask(rig.session, "summarise this")
        #expect(seen.screenCloudFlag == true, "The session tells the reader that cloud chat is on")
        #expect(rig.session.conversation.messages.last?.content == FocusedContent.Refusal.cloud.message)
        #expect(rig.recorder.all.isEmpty, "Nothing was sent to the cloud")
    }

    @Test func testSummaryReplyIsMarkedExcludedFromCloud() async throws {
        let rig = makeRig()
        rig.session.readFocused = { _ in
            .success(.init(source: .selection, appName: "Safari", text: "Sales up 12 percent.", droppedLines: 0))
        }
        try await ask(rig.session, "summarise this")
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.excludedFromCloud) == [true, true], "The private text and its reply stay out of the cloud")
    }

    @Test func testTaskRequestIsMarkedExcludedFromCloud() async throws {
        preferences.isTasksEnabled = true
        let rig = makeRig()
        rig.session.tasks = TaskRunner()
        rig.session.taskItems = { [TaskItem(name: "backup", url: URL(fileURLWithPath: "/nonexistent/backup.sh"), kind: .executable)] }
        try await ask(rig.session, "run backup")
        #expect(rig.session.taskRows.count == 1, "The run row is asking for a yes")
        #expect(rig.session.conversation.messages.map(\.excludedFromCloud) == [true])
    }

    // MARK: 4. Screen and history questions are refused while cloud chat is on

    @Test func testScreenQuestionIsRefusedWhileCloudChatIsOn() async throws {
        let rig = makeRig()
        enableCloud(rig)
        let seen = Seen()
        rig.session.readScreen = { cloudInUse in
            seen.screenCloudFlag = cloudInUse
            return .failure(.cloud)
        }
        try await ask(rig.session, "what's on my screen?")
        #expect(seen.screenCloudFlag == true, "The session tells the screen reader that cloud chat is on")
        #expect((rig.session.conversation.messages.last?.content) == ScreenText.Refusal.cloud.message)
        #expect(rig.recorder.all.isEmpty, "Nothing was sent to the cloud")
    }

    @Test func testHistoryQuestionIsRefusedWhileCloudChatIsOn() async throws {
        let rig = makeRig()
        enableCloud(rig)
        rig.session.history = History(preferences: preferences, fileURL: nil)
        try await ask(rig.session, "what did I do today?")
        #expect((rig.session.conversation.messages.last?.content) == HistoryQuery.cloudRefusal)
        #expect(rig.recorder.all.isEmpty, "Nothing was sent to the cloud")
    }

    @Test func testDiaryQuestionAndAnswerStayOutOfTheCloud() async throws {
        preferences.isHistoryEnabled = true
        let rig = makeRig()
        rig.session.history = History(preferences: preferences, fileURL: nil)
        try await ask(rig.session, "what did I do today?")
        let answer = try #require(rig.session.conversation.messages.last { $0.role == .assistant && $0.content != "" })
        let allPrivate = rig.session.conversation.messages.allSatisfy(\.excludedFromCloud)
        #expect(allPrivate, "The diary question and answer are private")

        enableCloud(rig)
        try await ask(rig.session, "hello there")
        let sent = rig.recorder.sentText
        #expect(sent.contains("hello there"))
        #expect(!sent.contains("what did I do today?"), "The diary question reached the cloud")
        #expect(!sent.contains(answer.content), "The diary answer reached the cloud")
    }

    @Test func testRemindersStayOutOfTheCloud() async throws {
        let rig = makeRig()
        rig.session.reminders = Reminders(fileURL: nil)
        try await ask(rig.session, "remind me in 1 hour to call the dentist")
        try await ask(rig.session, "what are my reminders?")
        #expect(rig.session.conversation.messages.count == 4)
        let allPrivate = rig.session.conversation.messages.allSatisfy(\.excludedFromCloud)
        #expect(allPrivate)

        enableCloud(rig)
        try await ask(rig.session, "hello there")
        let sent = rig.recorder.sentText
        #expect(sent.contains("hello there"))
        #expect(!sent.contains { $0.contains("dentist") }, "A reminder reached the cloud")
    }

    // MARK: 5. A spending cap refusal sends nothing

    @Test func testSpendingCapRefusalSendsNothing() async throws {
        // The expensive fake model's worst case is far over the seeded per-message cap.
        let rig = makeRig(expensive: true)
        enableCloud(rig)
        try await ask(rig.session, "hello")
        #expect(rig.recorder.all.isEmpty, "A refused request must not reach the cloud client")
        #expect(rig.session.errorMessage != nil)
    }

    // MARK: 6. Learning marks the exchange

    @Test func testLearningAFactMarksTheUserMessageAndTheReply() async throws {
        let rig = makeRig(learning: true)
        try await ask(rig.session, "fact: I keep a green kayak by the river")
        try await waitUntil { !rig.session.notices.isEmpty }
        let messages = rig.session.conversation.messages
        #expect(messages.map(\.role) == [.user, .assistant])
        #expect(messages.map(\.excludedFromCloud) == [true, true])
    }

    // One learning step after a cloud reply asks Ollama for its model list once, not twice.
    @Test func testLearningAfterACloudReplyListsInstalledModelsOnce() async throws {
        let counter = CountingModelClient()
        let rig = makeRig(learning: true, client: counter)
        rig.session.quickNoteFolder = { rig.memory.folder }
        try await ask(rig.session, "note something private")
        enableCloud(rig)
        let before = counter.listCalls
        try await ask(rig.session, "fact: I keep a green kayak by the river")
        try await waitUntil { !rig.session.notices.isEmpty }
        #expect((counter.listCalls - before) == 1)
    }

    // The "left out of the cloud" notice sits between the user's message and the cloud reply.
    @Test func testLearningAfterACloudReplyStillMarksTheUserMessage() async throws {
        let rig = makeRig(learning: true)
        rig.session.quickNoteFolder = { rig.memory.folder }
        try await ask(rig.session, "note something private")
        enableCloud(rig)
        try await ask(rig.session, "fact: I keep a green kayak by the river")
        try await waitUntil { !rig.session.notices.isEmpty }
        let messages = rig.session.conversation.messages
        #expect(messages.count == 5)
        #expect(messages[2].content == "fact: I keep a green kayak by the river")
        #expect(messages[3].content == CalendarMailLines.cloudStripped)
        #expect(rig.recorder.all.count == 1)
        #expect(messages[2].excludedFromCloud, "The user's message is marked even with the notice in between")
        #expect(messages[4].excludedFromCloud)
    }
}
}

private final class CountingModelClient: ModelClient, @unchecked Sendable {
    private let inner = FakeModelClient()
    private let lock = NSLock()
    private var calls = 0
    private var replies = 0
    var listCalls: Int { lock.withLock { calls } }
    var replyCalls: Int { lock.withLock { replies } }

    func installedModels() async throws -> [String] {
        lock.withLock { calls += 1 }
        return try await inner.installedModels()
    }
    func streamReply(model: String, messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        lock.withLock { replies += 1 }
        return inner.streamReply(model: model, messages: messages)
    }
    func completeJSON(model: String, messages: [ChatMessage], temperature: Double?) async throws -> String {
        try await inner.completeJSON(model: model, messages: messages, temperature: temperature)
    }
}
