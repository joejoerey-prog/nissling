import AppKit
import Observation

// Milestone 7a: Vexi's occasional unprompted comments in the thought bubble. While
// watching with comments on, it checks every 30 seconds whether CommentPlanner allows a
// comment; if so, it asks the local model once for a jab or, now and then, a suggestion
// (7b) about the recent activity and shows any reply in the bubble. Off by default.
@MainActor
@Observable
final class CommentEngine {
    static let fastCommentsArgument = "--vexi-fast-comments"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            preferences.areCommentsEnabled = isEnabled
            activity.note(isEnabled ? "Comments: on (\(frequency.rawValue))." : "Comments: off.")
            restart()
        }
    }

    var frequency: CommentPlanner.Frequency {
        didSet {
            guard frequency != oldValue else { return }
            preferences.commentFrequency = frequency
            activity.note("Comments: frequency \(frequency.rawValue).")
            drawGap()
        }
    }

    private(set) var quietUntil: Date?

    // Set by the app delegate.
    // The comment and its kind; a jab gets a hop first (Milestone 3b).
    @ObservationIgnored var show: ((String, CommentPlanner.Kind) -> Void)?
    @ObservationIgnored var isChatOpen: () -> Bool = { false }
    @ObservationIgnored var isReplyRunning: () -> Bool = { false }
    // The diary, for today's summary (Milestone 6); set by the app delegate.
    @ObservationIgnored var history: History?

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let activity: ActivityMonitor
    @ObservationIgnored private let client: any ModelClient
    @ObservationIgnored private let memory: MemoryStore?
    @ObservationIgnored private let timing: CommentPlanner.Timing
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var lastComment: Date?
    @ObservationIgnored private var gap: TimeInterval = 0
    @ObservationIgnored private var lastBlocker: String?
    // "Less like this", for the current session only.
    @ObservationIgnored private var disliked: [String] = []

    init(preferences: VexiPreferences, activity: ActivityMonitor, client: any ModelClient, memory: MemoryStore?,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.preferences = preferences
        self.activity = activity
        self.client = client
        self.memory = memory
        timing = arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(Self.fastCommentsArgument)
            ? .fast : .standard
        isEnabled = preferences.areCommentsEnabled
        frequency = preferences.commentFrequency
        drawGap()
        restart()
    }

    func quiet(for duration: TimeInterval) {
        quietUntil = Date().addingTimeInterval(duration)
        activity.note("Comments: quiet until \(quietUntil!.formatted(date: .abbreviated, time: .shortened)).")
    }

    func quietUntilTomorrow() {
        let calendar = Calendar.current
        quietUntil = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
        activity.note("Comments: quiet until tomorrow.")
    }

    func stopBeingQuiet() {
        quietUntil = nil
        activity.note("Comments: no longer quiet.")
    }

    func lessLikeThis(_ comment: String) {
        disliked.append(comment)
        if disliked.count > 5 { disliked.removeFirst() }
        activity.note("Comments: noted \u{201C}less like this\u{201D} for this session.")
    }

    // Asks the local vision model for the comment, giving up after 60 seconds. nil means
    // fall back to the text-only request on the chat model; the log says why.
    private func visionComment(_ messages: [ChatMessage], installed: [String]) async -> String? {
        guard let model = ScreenText.visionModel(preferred: preferences.visionModel, installed: installed) else {
            activity.note("Comment: no vision model installed, so text only.")
            return nil
        }
        let client = client
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await client.completeJSON(model: model, messages: messages) }
                group.addTask {
                    try await Task.sleep(for: ScreenText.visionCommentTimeout)
                    throw CancellationError()
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw CancellationError() }
                return first
            }
        } catch {
            activity.note("Comment: the vision model failed or took over 60 seconds, so text only.")
            return nil
        }
    }

    private func drawGap() {
        gap = frequency.gap * timing.gapScale
    }

    private func restart() {
        tickTask?.cancel()
        tickTask = nil
        guard isEnabled else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let tick = self?.timing.tick else { return }
                try? await Task.sleep(for: tick)
                guard !Task.isCancelled else { return }
                self?.check()
            }
        }
    }

    private func check() {
        guard isEnabled, requestTask == nil else { return }
        let now = Date()
        activity.checkSecureInput()
        let situation = CommentPlanner.Situation(
            isWatching: activity.isWatching,
            isAway: activity.isAway,
            isPasswordPaused: activity.isPasswordPaused,
            isOnExcluded: activity.isOnExcluded,
            isChatOpen: isChatOpen(),
            isReplyRunning: isReplyRunning(),
            isFullScreen: activity.isFrontFullScreen(),
            quietUntil: quietUntil,
            lastComment: lastComment,
            watchingSince: activity.watchingSince,
            gap: gap
        )
        let reason: CommentPlanner.Reason
        switch CommentPlanner.decide(situation, entries: activity.log.entries, now: now, timing: timing) {
        case .failure(let blocked):
            // Log only changes, so the diagnostics aren't filled with one line every tick.
            if blocked.reason != lastBlocker { activity.note("Comment: waiting, \(blocked.reason).") }
            lastBlocker = blocked.reason
            return
        case .success(let allowed):
            reason = allowed
        }
        lastBlocker = nil
        // Milestone 7d: when hopping is the reason, the request says how much, truthfully.
        let hops = reason == .hopping ? CommentPlanner.hops(activity.log.entries, now: now, timing: timing) : nil
        let kind = CommentPlanner.Kind.pick()
        let summary = activity.log.summary(now: now)
        let memories = (memory?.isActive == true ? memory?.relevant(to: summary) : nil)?.map(\.text) ?? []
        let personality = preferences.isPersonalityEnabled
        let companionName = preferences.companionName
        let look = preferences.characterLook
        requestTask = Task { [weak self] in
            guard let self else { return }
            // With Read Text on Screen on, glance at the front window once first (5c). If
            // it's unchanged since the last comment, the picture isn't sent again (5e).
            var screen: ScreenRead?
            if activity.isScreenTextEnabled, case .success(let read) = await activity.readScreen(for: .comment) {
                screen = read.picture != nil && activity.isUnchangedSinceLastComment(read) ? read.withoutPicture : read
            }
            let today = history?.todaySummary()
            let messages = CommentPlanner.messages(kind: kind, summary: summary, memories: memories, disliked: disliked,
                                                   personalityEnabled: personality, screen: screen, today: today,
                                                   hops: hops, companionName: companionName,
                                                   look: look, clean: preferences.isCleanLanguage)
            // With a picture (5d), the vision model is asked first, with the text-only request
            // as the fallback. The picture lives only in this request.
            let vision = screen?.picture.map { picture in
                ScreenText.attachPicture(picture, to: CommentPlanner.messages(
                    kind: kind, summary: summary, memories: memories, disliked: disliked,
                    personalityEnabled: personality, screen: screen, withPicture: true, today: today, hops: hops,
                    companionName: companionName, look: look, clean: preferences.isCleanLanguage))
            }
            activity.note("Comment: asking the model for \(kind.label) (\(reason.rawValue))"
                + (screen == nil ? "." : vision == nil ? ", with screen text." : ", with screen text and a picture."))
            await request(messages, vision: vision, kind: kind)
        }
    }

    private func request(_ messages: [ChatMessage], vision: [ChatMessage]? = nil, kind: CommentPlanner.Kind) async {
        defer { requestTask = nil }
        lastComment = Date()
        drawGap()
        do {
            let installed = try await client.installedModels()
            guard let model = preferences.selectedModel.flatMap({ installed.contains($0) ? $0 : nil }) ?? installed.first else {
                activity.note("Comment: no model installed.")
                return
            }
            var json: String?
            if let vision {
                json = await visionComment(vision, installed: installed)
            }
            if json == nil {
                json = try await client.completeJSON(model: model, messages: messages)
            }
            guard let json else { return }
            // Things may have changed while the model was thinking.
            guard isEnabled, activity.isWatching, !activity.isAway, !activity.isPasswordPaused, !activity.isOnExcluded, !isChatOpen() else {
                activity.note("Comment: dropped, things changed while the model was answering.")
                return
            }
            guard let comment = CommentPlanner.parse(json) else {
                activity.note("Comment: the model had nothing worth saying (or an unusable reply).")
                return
            }
            activity.note("Comment: shown (\(kind.rawValue)).")
            show?(comment, kind)
        } catch {
            let message = (OllamaClient.map(error) as? ModelClientError)?.userMessage ?? error.localizedDescription
            activity.note("Comment: model request failed. \(message)")
        }
    }
}
