import CoreGraphics
import Foundation
import Testing

// Milestone 5c: the rules for reading text on screen. No capture or recognition happens
// here; ScreenText is pure.
// Serialized: the window-list tests read and compare the global FrontWindow.timeouts counter.
@Suite(.serialized)
struct ScreenTextTests {
    @Test(arguments: ["What's on my screen?", "whats on my screen", "Can you look at my screen please",
                      "read my screen", "What am I looking at?", "what\u{2019}s on my screen"])
    func testChatPhrasesAskForARead(message: String) {
        #expect(ScreenText.isQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["what's the weather in Leeds", "what is Swift", "screen time tips", "hello"])
    func testOtherPhrasesDoNotAskForARead(message: String) {
        #expect(!ScreenText.isQuestion(message), Comment(rawValue: message))
    }

    @Test func testScreenQuestionWouldOtherwiseBeAWebLookup() {
        // Why the screen check must run first: lookup alone would send it to Wikipedia.
        #expect(LookupIntent.parse("what's on my screen") != nil)
        #expect(ScreenText.isQuestion("what's on my screen"))
    }

    @Test func testRefusalsComeBeforeAnyCapture() {
        func refusal(enabled: Bool = true, watching: Bool = true, titles: Bool = true, allowed: Bool = true,
                     excluded: Bool = false, cloud: Bool = false) -> ScreenText.Refusal? {
            ScreenText.refusal(isEnabled: enabled, isWatching: watching, isTitlesEnabled: titles, isAllowed: allowed,
                               isOnExcluded: excluded, cloudInUse: cloud)
        }
        #expect(refusal() == nil)
        #expect(refusal(cloud: true) == .cloud, "Screen text never goes to the cloud")
        #expect(refusal(enabled: false, cloud: true) == .cloud)
        #expect(refusal(enabled: false) == .switchedOff)
        #expect(refusal(watching: false) == .notWatching, "Paused, off or hidden")
        #expect(refusal(titles: false) == .titlesOff)
        #expect(refusal(allowed: false) == .notAllowed)
        #expect(refusal(excluded: true) == .excluded)
    }

    @Test func testEveryRefusalIsExplained() {
        let all: [ScreenText.Refusal] = [.switchedOff, .notWatching, .titlesOff, .notAllowed, .excluded, .cloud,
                                         .noWindow, .nothingRead, .failed]
        #expect(all.allSatisfy { !$0.message.isEmpty && !$0.reason.isEmpty })
        #expect(ScreenText.Refusal.cloud.message.contains("Use Local Model"))
    }

    @Test func testCleaningDropsEmptyAndSecretLines() {
        let cleaned = ScreenText.clean(["  func greet() {  ", "", "Password: hunter2", "   ",
                                        "card 4111 1111 1111 1111", "}"])
        #expect(cleaned.text == "func greet() {\n}")
        #expect(cleaned.droppedLines == 2)
    }

    @Test func testCleaningKeepsWholeLinesFromTheTopUpToTheLimit() {
        let line = String(repeating: "a", count: 999)
        let cleaned = ScreenText.clean([line, line, line])
        #expect(cleaned.text == (line + "\n" + line), "Two lines fit in about 2,000 characters; the third doesn't")
        let long = ScreenText.clean([String(repeating: "b", count: 5_000)])
        #expect(long.text.count == ScreenText.maxCharacters, "A single huge line is cut, not lost")
    }

    @Test func testReadsAreForgottenAfterThirtyMinutes() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let read = ScreenRead(time: start, appName: "Xcode", purpose: .comment, text: "x", droppedLines: 0, seconds: 0.2)
        #expect(!read.isExpired(now: start.addingTimeInterval(29 * 60)))
        #expect(read.isExpired(now: start.addingTimeInterval(30 * 60)))
    }

    @Test func testPromptSectionIsTruthfulAboutWhatVexiHas() {
        let section = ScreenText.promptSection("let x = 1", appName: "Xcode")
        #expect(section.contains("let x = 1"))
        #expect(section.contains("Xcode"))
        #expect(section.contains("may be partial or misread"))
        #expect(section.contains("never claim to see anything else"))
    }

    @Test func testCommentRequestHasScreenTextOnlyWhenRead() {
        let without = CommentPlanner.messages(kind: .suggestion, summary: "- Xcode: 5 min", memories: [], disliked: [],
                                              personalityEnabled: true)
        #expect(without[0].content.contains("You cannot see the screen"))
        #expect(!without[1].content.contains("Text on screen"))

        let read = ScreenRead(time: Date(), appName: "Xcode", purpose: .comment, text: "func greet()", droppedLines: 0, seconds: 0.3)
        let with = CommentPlanner.messages(kind: .suggestion, summary: "- Xcode: 5 min", memories: [], disliked: [],
                                           personalityEnabled: true, screen: read)
        #expect(with[0].content.contains("Text on screen"))
        #expect(with[0].content.contains("You cannot see the screen itself"))
        #expect(with[1].content.contains("func greet()"))
    }

    @Test func testPersonalityRuleAllowsOnlyGivenScreenText() {
        let prompt = Personality.systemPrompt(personalityEnabled: true)
        #expect(prompt.contains("You cannot see the screen, except for any text read from the front window"))
    }

    @Test func testScreenTextSwitchDefaultsOffAndPersists() {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VexiPreferences(defaults: defaults)
        #expect(!first.isScreenTextEnabled, "Reading the screen is off until the user turns it on")
        first.isScreenTextEnabled = true
        #expect(VexiPreferences(defaults: defaults).isScreenTextEnabled)
    }

    // Added 21 October 2026: talk about the content, not the address bar.
    @Test func testPromptSectionPointsAtTheContentAndNamesTheWindow() {
        let section = ScreenText.promptSection("apple.com\nStore\niPhone 18 Pro", appName: "Safari",
                                               windowTitle: "Apple Store Online - Apple (UK)")
        #expect(section.contains("Safari, window \u{201C}Apple Store Online - Apple (UK)\u{201D}"))
        #expect(section.contains("Talk about the main content"))
        #expect(section.contains("Don't just repeat the web address"))
        #expect(section.contains("Pictures can't be read"))
    }

    // MARK: Milestone 5d, pictures for a local vision model

    @Test func testVisionModelIsTheChoiceThenQwenThenAnyVisionModel() {
        let installed = ["llama3.2:3b", "qwen2.5:3b", "qwen2.5vl:latest", "llava:7b"]
        #expect(ScreenText.visionModel(preferred: "llava", installed: installed) == "llava:7b")
        #expect(ScreenText.visionModel(preferred: nil, installed: installed) == "qwen2.5vl:latest")
        #expect(ScreenText.visionModel(preferred: "gone-model", installed: installed) == "qwen2.5vl:latest")
        #expect(ScreenText.visionModel(preferred: nil, installed: ["llama3.2:3b", "moondream:latest"]) == "moondream:latest")
        #expect(ScreenText.visionModel(preferred: nil, installed: ["llama3.2:3b", "qwen2.5:3b"]) == nil, "No vision model installed means text only")
    }

    @Test func testPictureIsShrunkToFitButNeverEnlarged() {
        #expect(ScreenText.scaledSize(width: 2560, height: 1600, maxSide: 1280).width == 1280)
        #expect(ScreenText.scaledSize(width: 2560, height: 1600, maxSide: 1280).height == 800)
        #expect(ScreenText.scaledSize(width: 1000, height: 3000, maxSide: 1280).height == 1280)
        #expect(ScreenText.scaledSize(width: 800, height: 600, maxSide: 1280).width == 800)
    }

    // Added with the OCR downscale: a Retina capture is shrunk before recognition.
    @Test func testScaledRedrawsToTheLongestSideOnlyWhenLarger() throws {
        func image(width: Int, height: Int) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            return try #require(context.makeImage())
        }
        let big = try #require(ScreenText.scaled(try image(width: 2560, height: 1600), maxSide: 2000))
        #expect(big.width == 2000)
        #expect(big.height == 1250)
        let small = try #require(ScreenText.scaled(try image(width: 800, height: 600), maxSide: 2000))
        #expect(small.width == 800)
        #expect(small.height == 600)
    }

    @Test func testPictureRidesOnTheLastUserMessageOnly() {
        let messages = [ChatMessage(role: .system, content: "s"), ChatMessage(role: .user, content: "first"),
                        ChatMessage(role: .assistant, content: "a"), ChatMessage(role: .user, content: "now")]
        let attached = ScreenText.attachPicture(Data([1, 2, 3]), to: messages)
        #expect(attached[3].images == [Data([1, 2, 3]).base64EncodedString()])
        #expect(attached[0...2].allSatisfy { $0.images.isEmpty })
    }

    @Test func testThePictureIsNeverKeptForSettings() {
        let read = ScreenRead(time: Date(), appName: "Safari", purpose: .question, text: "Store", droppedLines: 0,
                              seconds: 0.2, picture: Data([9]), hadPicture: true)
        #expect(read.withoutPicture.picture == nil)
        #expect(read.withoutPicture.hadPicture)
        #expect(read.withoutPicture.text == "Store")
    }

    @Test func testPromptSaysWhenAPictureIsAttached() {
        let with = ScreenText.promptSection("Store", appName: "Safari", withPicture: true)
        #expect(with.contains("A picture of the same window is attached"))
        #expect(with.contains("say plainly when you can't make something out"))
        #expect(!ScreenText.promptSection("Store", appName: "Safari").contains("picture of the same window"))
    }

    @Test func testVisionSwitchDefaultsOffAndPersists() {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = VexiPreferences(defaults: defaults)
        #expect(!first.isVisionEnabled, "The vision model is off until the user turns it on")
        #expect(first.visionModel == nil)
        first.isVisionEnabled = true
        first.visionModel = "llava:7b"
        let second = VexiPreferences(defaults: defaults)
        #expect(second.isVisionEnabled)
        #expect(second.visionModel == "llava:7b")
    }

    @Test func testCloudClientNeverCarriesPictures() throws {
        var withPicture = ChatMessage(role: .user, content: "look")
        withPicture.images = ["AAAA"]
        let request = try OpenRouterClient().chatRequest(apiKey: "k", model: "m", messages: [withPicture],
                                                        maxTokens: 10, denyTraining: true)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(!body.contains("AAAA"), "Pictures must never reach OpenRouter")
        #expect(!body.contains("images"))
    }

    @Test func testMissingSettingsNameEachSwitchStillOff() {
        #expect(ScreenText.missingSettings(isWatching: true, isTitlesEnabled: true, isScreenTextEnabled: true, isAllowed: true).isEmpty)
        #expect(ScreenText.missingSettings(isWatching: false, isTitlesEnabled: false, isScreenTextEnabled: false, isAllowed: false)
            == ["Watch my work", "Read window titles", "Read text on screen", "Screen Recording in System Settings"])
        #expect(ScreenText.missingSettings(isWatching: true, isTitlesEnabled: true, isScreenTextEnabled: false, isAllowed: true)
            == ["Read text on screen"])
    }

    // Added 22 October 2026: more ways of asking, from the user's real test.
    @Test func testVaguePhrasesDoNotAskForARead() {
        #expect(!ScreenText.isQuestion("what is this"), "Vague phrases stay out, at the user's choice")
        #expect(!ScreenText.isQuestion("describe a sunset"))
    }

    @Test(arguments: ["tell me what you can see", "What can you see?", "what do you see", "Tell me what you see",
                        "describe my screen", "Describe the screen please", "describe this page"])
    func testSeeAndDescribePhrasesAskForARead(message: String) {
        #expect(ScreenText.isQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["summarise my screen", "Summarize what's on my screen", "can you summarise this page",
                      "give me a summary of my screen", "sum up the screen", "summarise what I\u{2019}m looking at"])
    func testSummaryPhrasesAskForARead(message: String) {
        #expect(ScreenText.isQuestion(message), Comment(rawValue: message))
        #expect(ScreenText.wantsSummary(message), Comment(rawValue: message))
    }

    @Test func testSummaryIsNotAskedForByADescribeOrCaughtFromOtherThings() {
        #expect(!ScreenText.wantsSummary("what's on my screen"))
        #expect(!ScreenText.isQuestion("summarise this email"))
        #expect(ScreenText.promptSection("x", appName: "Safari", summarise: true).contains("wants a summary"))
        #expect(!ScreenText.promptSection("x", appName: "Safari").contains("wants a summary"))
    }

    // Added 22 October 2026: Safari keeps a 248 × 20 strip in front of its real window.
    @Test func testFrontWindowSkipsTinyAndInvisibleHelperWindows() {
        func window(pid: pid_t, layer: Int = 0, alpha: Double = 1, width: Double, height: Double, number: Int) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowNumber as String: number,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
        }
        let list = [
            window(pid: 7, width: 1710, height: 1074, number: 1),        // another app in front
            window(pid: 42, layer: 25, width: 900, height: 900, number: 2), // not a normal window
            window(pid: 42, width: 248, height: 20, number: 3),          // Safari's helper strip
            window(pid: 42, alpha: 0, width: 800, height: 600, number: 4), // invisible
            window(pid: 42, width: 1710, height: 1074, number: 5),       // the real window
        ]
        #expect((FrontWindow.pick(from: list, pid: 42)?[kCGWindowNumber as String] as? Int) == 5)
        #expect(FrontWindow.pick(from: [window(pid: 42, width: 248, height: 20, number: 3)], pid: 42) == nil)
        #expect((FrontWindow.bounds(of: list[4])?.width) == 1710)
    }

    // 5e (R3): the same app, title and text as the previous comment's read count as unchanged.
    @Test func testUnchangedWindowIsSameAppTitleAndTextWithinThirtyMinutes() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func read(_ text: String, app: String = "Xcode", title: String? = "Vexi.xcodeproj", at offset: TimeInterval = 0) -> ScreenRead {
            ScreenRead(time: start + offset, appName: app, purpose: .comment, text: text, droppedLines: 0, seconds: 0.2,
                       windowTitle: title, picture: Data("p".utf8), hadPicture: true)
        }
        let previous = ScreenText.fingerprint(of: read("func greet()"))
        #expect(ScreenText.isUnchanged(read("func greet()", at: 5 * 60), since: previous))
        #expect(!ScreenText.isUnchanged(read("func greet()", at: 5 * 60), since: nil), "No previous read")
        #expect(!ScreenText.isUnchanged(read("func greet() ", at: 5 * 60), since: previous), "One character differs")
        #expect(!ScreenText.isUnchanged(read("func greet()", title: "Other.swift", at: 5 * 60), since: previous))
        #expect(!ScreenText.isUnchanged(read("func greet()", title: nil, at: 5 * 60), since: previous))
        #expect(!ScreenText.isUnchanged(read("func greet()", app: "TextEdit", at: 5 * 60), since: previous))
        #expect(!ScreenText.isUnchanged(read("func greet()", at: 30 * 60), since: previous), "Older than a kept read")
    }

    @Test func testFingerprintKeepsNoTextOrPicture() {
        let read = ScreenRead(time: Date(), appName: "Xcode", purpose: .comment, text: "secret plan", droppedLines: 0,
                              seconds: 0.2, picture: Data("p".utf8), hadPicture: true)
        let fingerprint = ScreenText.fingerprint(of: read)
        #expect(!String(describing: fingerprint).contains("secret plan"))
        #expect(fingerprint.textHash == "secret plan".hashValue)
    }

    // MARK: Milestone 5f, watching reliability

    @Test func testWindowListGivesUpAfterTheTimeoutAndSkipsWhileStuck() {
        let before = FrontWindow.timeouts
        let started = Date()
        let stuck = FrontWindow.onScreen(timeout: 0.2) {
            Thread.sleep(forTimeInterval: 1.0)
            return []
        }
        #expect(stuck == nil, "A stuck window list must time out")
        #expect(Date().timeIntervalSince(started) < 0.8, "Nissling must not wait for the stuck call")
        #expect(FrontWindow.onScreen(timeout: 0.2) { [] } == nil, "No second call while the first is still stuck")
        #expect((FrontWindow.timeouts - before) >= 2)

        Thread.sleep(forTimeInterval: 1.0)
        let fresh = FrontWindow.onScreen(timeout: 0.5) { [[kCGWindowNumber as String: 9]] }
        #expect((fresh?.first?[kCGWindowNumber as String] as? Int) == 9, "Calls work again once the stuck one ends")
    }

    @MainActor
    @Test func testAsyncWindowListWaitsWithoutBlockingTheMainActor() async {
        let before = FrontWindow.timeouts
        let ticker = Task { @MainActor in
            var ticks = 0
            while !Task.isCancelled {
                ticks += 1
                try? await Task.sleep(for: .milliseconds(20))
            }
            return ticks
        }
        let stuck = await FrontWindow.onScreenAsync(timeout: 0.3) {
            Thread.sleep(forTimeInterval: 1.5)
            return []
        }
        ticker.cancel()
        let ticks = await ticker.value
        #expect(stuck == nil, "A slow window list must time out")
        #expect(ticks > 2, "The main actor kept running during the wait")
        #expect((FrontWindow.timeouts - before) == 1)

        // The slow source finishes later: it must not resume twice, and it frees the gate.
        try? await Task.sleep(for: .seconds(2.0))
        let fresh = await FrontWindow.onScreenAsync(timeout: 0.5) { [[kCGWindowNumber as String: 9]] }
        #expect((fresh?.first?[kCGWindowNumber as String] as? Int) == 9)
    }

    @Test func testPermissionChangesAreReportedOncePerChange() {
        var watch = PermissionWatch()
        #expect(watch.update(allowed: true) == nil, "The first check only sets the starting point")
        #expect(watch.update(allowed: true) == nil)
        #expect(watch.update(allowed: false) == .lost)
        #expect(watch.update(allowed: false) == nil, "Not repeated on every poll")
        #expect(watch.update(allowed: true) == .restored)

        var neverAllowed = PermissionWatch()
        #expect(neverAllowed.update(allowed: false) == nil, "A permission never given makes no notice")
        neverAllowed.reset()
        #expect(neverAllowed.update(allowed: true) == nil)
    }
}
