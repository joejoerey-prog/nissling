import AVFoundation
import Foundation
import Speech

// Milestone 9: press-to-listen. Vexi listens to the microphone only while you've pressed
// Listen, for at most 2 minutes, and turns speech into text on the Mac. No audio is ever
// written to disk; the transcript goes into the chat's text field for you to send.
enum ListenRules {
    static let maxDuration: Duration = .seconds(120)
    // Apple limits one recognition task to about a minute, so a fresh one starts before then.
    static let segmentLength: TimeInterval = 50

    // The text field while listening: whatever was typed before, then the transcript so far.
    static func draft(before: String, committed: String, partial: String) -> String {
        let spoken = [committed, partial].filter { !$0.isEmpty }.joined(separator: " ")
        let typed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return before }
        return typed.isEmpty ? spoken : typed + " " + spoken
    }
}

enum ListenError: Error, Equatable {
    case microphoneNotAllowed
    case speechNotAllowed
    case noOnDeviceRecognition
    case unavailable
    case audioFailed

    var message: String {
        switch self {
        case .microphoneNotAllowed:
            "macOS hasn't allowed Nissling to use the microphone. Allow it in System Settings → Privacy & Security → Microphone."
        case .speechNotAllowed:
            "macOS hasn't allowed Nissling to use Speech Recognition. Allow it in System Settings → Privacy & Security → Speech Recognition."
        case .noOnDeviceRecognition:
            "This Mac can't recognise British English speech on the device, and Nissling won't send your voice to Apple's servers, so I can't listen."
        case .unavailable:
            "Speech recognition isn't available right now. Try again in a moment."
        case .audioFailed:
            "I couldn't start the microphone."
        }
    }
}

// What a listener reports: the transcript so far (committed text plus the latest guess),
// and when it has stopped for good.
@MainActor
protocol SpeechListener: AnyObject {
    func start(onText: @escaping @MainActor (_ committed: String, _ partial: String) -> Void,
               onStop: @escaping @MainActor (ListenError?) -> Void) async
    func stop()
}

// Apple's speech recogniser, on-device only, fed from the microphone with AVAudioEngine.
@MainActor
final class AppleSpeechListener: SpeechListener {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var rolloverTask: Task<Void, Never>?
    private let feed = BufferFeed()
    private var committed = ""
    private var partial = ""
    private var isRunning = false
    private var onText: (@MainActor (String, String) -> Void)?
    private var onStop: (@MainActor (ListenError?) -> Void)?

    func start(onText: @escaping @MainActor (String, String) -> Void,
               onStop: @escaping @MainActor (ListenError?) -> Void) async {
        guard !isRunning else { return }
        self.onText = onText
        self.onStop = onStop
        if let error = await Self.authorise() {
            finish(error)
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            finish(.unavailable)
            return
        }
        // Never send the user's voice to Apple's servers.
        guard recognizer.supportsOnDeviceRecognition else {
            finish(.noOnDeviceRecognition)
            return
        }
        committed = ""
        partial = ""
        isRunning = true
        startSegment(recognizer)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tapBlock(feed: feed))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            finish(.audioFailed)
            return
        }
        scheduleRollover(recognizer)
    }

    func stop() {
        finish(nil)
    }

    // One recognition task; a new one starts every 50 seconds, keeping what was said.
    private func startSegment(_ recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request
        feed.setRequest(request)
        task = recognizer.recognitionTask(with: request,
                                          resultHandler: Self.resultHandler(for: self, request: ObjectIdentifier(request)))
    }

    private func received(text: String?, isFinal: Bool, failed: Bool, from source: ObjectIdentifier) {
        guard isRunning else { return }
        let isCurrent = request.map(ObjectIdentifier.init) == source
        if let text {
            if isCurrent {
                partial = text
            } else if isFinal {
                // The segment that was just rolled over has given its final words.
                committed = [committed, text].filter { !$0.isEmpty }.joined(separator: " ")
            }
            onText?(committed, isCurrent ? partial : "")
        }
        if failed, isCurrent, partial.isEmpty, committed.isEmpty {
            finish(.unavailable)
        }
    }

    // macOS calls these three handlers on its own threads (the permission reply, speech
    // results, and microphone audio), never the main thread. They're made here, outside the
    // main actor, so Swift doesn't treat them as main-thread-only and stop the app when
    // they arrive (the build 32 crash, 22 October 2026). Results hop to the main actor.

    nonisolated static func resultHandler(for listener: AppleSpeechListener?,
                                          request: ObjectIdentifier) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak listener] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                listener?.received(text: text, isFinal: isFinal, failed: failed, from: request)
            }
        }
    }

    nonisolated static func tapBlock(feed: BufferFeed) -> AVAudioNodeTapBlock {
        { buffer, _ in feed.append(buffer) }
    }

    // Waits for a permission reply that may come on any thread. The reply has the same
    // plain (not Sendable) type as SFSpeechRecognizer.requestAuthorization's handler, so a
    // test can reproduce exactly what macOS does.
    nonisolated static func speechStatus(
        _ ask: (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void
    ) async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            ask { continuation.resume(returning: $0) }
        }
    }

    private func scheduleRollover(_ recognizer: SFSpeechRecognizer) {
        rolloverTask?.cancel()
        rolloverTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ListenRules.segmentLength))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                // Keep the current words, end the old task and carry on in a new one.
                self.committed = [self.committed, self.partial].filter { !$0.isEmpty }.joined(separator: " ")
                self.partial = ""
                self.request?.endAudio()
                self.task?.finish()
                self.startSegment(recognizer)
            }
        }
    }

    // The one place listening ends: engine off, tap removed, task ended, callers told once.
    private func finish(_ error: ListenError?) {
        rolloverTask?.cancel()
        rolloverTask = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        feed.setRequest(nil)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        let wasRunning = isRunning
        isRunning = false
        let stop = onStop
        onStop = nil
        onText = nil
        if wasRunning || error != nil { stop?(error) }
    }

    nonisolated private static func authorise() async -> ListenError? {
        let speech = await speechStatus { reply in SFSpeechRecognizer.requestAuthorization(reply) }
        guard speech == .authorized else { return .speechNotAllowed }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        return microphone ? nil : .microphoneNotAllowed
    }
}

// Hands audio buffers from the audio thread to the current recognition request, which
// the listener swaps on the main thread at each 50-second rollover.
final class BufferFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func setRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock { self.request = request }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { request?.append(buffer) }
    }
}

// For UI tests: a canned transcript, a few words at a time, then waits until stopped.
@MainActor
final class FakeSpeechListener: SpeechListener {
    static let launchArgument = "--vexi-fake-listener"
    static let words = ["Fake", "spoken", "words", "from", "the", "microphone"]
    private var task: Task<Void, Never>?
    private var onStop: (@MainActor (ListenError?) -> Void)?

    func start(onText: @escaping @MainActor (String, String) -> Void,
               onStop: @escaping @MainActor (ListenError?) -> Void) async {
        self.onStop = onStop
        task = Task { [weak self] in
            var said: [String] = []
            for word in Self.words {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, self != nil else { return }
                said.append(word)
                onText(said.joined(separator: " "), "")
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        let stop = onStop
        onStop = nil
        stop?(nil)
    }
}
