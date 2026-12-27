@preconcurrency import AVFoundation
import Foundation
import Speech
import Testing

// Milestone 9: press-to-listen rules. No microphone or speech recogniser is used here.
struct ListenTests {
    @Test func testTranscriptGoesAfterWhatWasTyped() {
        #expect(ListenRules.draft(before: "", committed: "", partial: "hello") == "hello")
        #expect(ListenRules.draft(before: "Note:", committed: "buy milk", partial: "and eggs") == "Note: buy milk and eggs")
        #expect(ListenRules.draft(before: "  ", committed: "first part", partial: "") == "first part")
        #expect(ListenRules.draft(before: "typed", committed: "", partial: "") == "typed", "Nothing heard yet leaves the text field as it was")
    }

    @Test func testListeningIsCappedAndSplitBeforeApplesLimit() {
        #expect(ListenRules.maxDuration == .seconds(120), "2 minutes at most (decision L2)")
        #expect(ListenRules.segmentLength < 60, "A new recognition task starts before Apple's one-minute limit")
    }

    @Test func testEveryFailureIsExplainedPlainly() {
        let all: [ListenError] = [.microphoneNotAllowed, .speechNotAllowed, .noOnDeviceRecognition, .unavailable, .audioFailed]
        #expect(all.allSatisfy { !$0.message.isEmpty })
        #expect(ListenError.noOnDeviceRecognition.message.contains("won't send your voice"), "Nissling refuses rather than using Apple's servers")
        #expect(ListenError.microphoneNotAllowed.message.contains("Microphone"))
    }

    @Test func testListeningSwitchDefaultsOffAndPersists() throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VexiPreferences(defaults: defaults)
        #expect(!first.isListeningEnabled, "Listening is off until the user turns it on")
        first.isListeningEnabled = true
        #expect(VexiPreferences(defaults: defaults).isListeningEnabled)
    }

    @Test func testUsageStringsAndEntitlementArePresent() throws {
        // The app's Info.plist and entitlements, read from the source tree.
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let plist = try String(contentsOf: root.appending(path: "Vexi/Resources/Info.plist"), encoding: .utf8)
        #expect(plist.contains("NSMicrophoneUsageDescription"))
        #expect(plist.contains("NSSpeechRecognitionUsageDescription"))
        let entitlements = try String(contentsOf: root.appending(path: "Vexi/Resources/Vexi.entitlements"), encoding: .utf8)
        #expect(entitlements.contains("com.apple.security.device.audio-input"))
        // The sandbox was removed on approval for file and app help (26 October 2026).
        #expect(!entitlements.contains("com.apple.security.app-sandbox"), "Nissling is no longer sandboxed")
    }

    // Added 22 October 2026 after the build 32 crash: macOS calls these handlers on its own
    // threads, so each is called here from a background queue and must work there. These
    // tests can't reproduce the crash itself: Swift adds its main-thread check only to
    // handlers passed into Apple's older APIs (such as the real permission request), which
    // a unit test can't call without macOS prompts. The real-app check covers that.

    @Test func testPermissionReplyFromABackgroundThreadIsAccepted() async {
        let status = await AppleSpeechListener.speechStatus { reply in
            // Handed to another thread on purpose, as macOS's permission service does.
            nonisolated(unsafe) let reply = reply
            DispatchQueue.global().async { reply(.authorized) }
        }
        #expect(status == .authorized)
    }

    @Test(.timeLimit(.minutes(1)))
    func testSpeechResultsFromABackgroundThreadAreAccepted() async {
        let handler = AppleSpeechListener.resultHandler(for: nil, request: ObjectIdentifier(NSObject()))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                #expect(!Thread.isMainThread, "handler ran off the main thread")
                handler(nil, nil)
                done.resume()
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func testMicrophoneAudioFromABackgroundThreadIsAccepted() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        let feed = BufferFeed()
        feed.setRequest(SFSpeechAudioBufferRecognitionRequest())
        // Handed to another thread on purpose, as the audio engine does.
        nonisolated(unsafe) let block = AppleSpeechListener.tapBlock(feed: feed)
        nonisolated(unsafe) let audio = buffer
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                block(audio, AVAudioTime(hostTime: 0))
                done.resume()
            }
        }
    }
}
