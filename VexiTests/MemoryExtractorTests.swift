import Foundation
import Testing

struct MemoryExtractorTests {
    private let tea = MemoryNote(text: "Prefers tea.", category: .preference, source: "s")
    private let city = MemoryNote(text: "Lives in Leeds.", category: .fact, source: "s")

    @Test func testLearningModelPrefersTheChosenInstalledModel() {
        #expect(MemoryExtractor.learningModel(preferred: "phi4-mini:latest", installed: ["a", "phi4-mini:latest"], fallback: "a") == "phi4-mini:latest")
        #expect(MemoryExtractor.learningModel(preferred: "phi4-mini:latest", installed: ["phi4-mini:latest"], fallback: nil) == "phi4-mini:latest")
    }

    @Test func testLearningModelFallsBackWhenNoneIsChosenOrItIsMissing() {
        #expect(MemoryExtractor.learningModel(preferred: "gone", installed: ["a"], fallback: "a") == "a")
        #expect(MemoryExtractor.learningModel(preferred: nil, installed: ["a"], fallback: "a") == "a")
        #expect(MemoryExtractor.learningModel(preferred: "gone", installed: [], fallback: "a") == "a")
        #expect(MemoryExtractor.learningModel(preferred: nil, installed: ["a"], fallback: nil) == nil)
    }

    // One item in the model's JSON shape.
    private func item(_ text: String, _ category: String? = "fact", evidence: String? = nil, sensitive: Bool? = nil) -> String {
        var fields = ["\"text\": \"\(text)\""]
        if let category { fields.append("\"category\": \"\(category)\"") }
        if let evidence { fields.append("\"evidence\": \"\(evidence)\"") }
        if let sensitive { fields.append("\"sensitive\": \(sensitive)") }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    private func parse(_ items: String..., said: String, existing: [MemoryNote] = []) -> [MemoryExtractor.Candidate] {
        MemoryExtractor.parse(#"{"memories": [\#(items.joined(separator: ","))]}"#, userMessage: said, existing: existing)
    }

    @Test func testRequestCarriesTheExchangeAndNoExistingMemories() {
        let messages = MemoryExtractor.messages(userMessage: "I moved to York", reply: "Brave.")
        #expect((messages.first?.role) == .system)
        #expect(messages[0].content.contains("Only include things the user said"))
        #expect(messages[0].content.contains("Reply with JSON only"))
        let content = messages[1].content
        #expect(content.contains("User said: I moved to York"))
        #expect(content.contains("Assistant replied (context only, never a source of facts): Brave."))
        #expect(!content.contains("Existing memories"))
    }

    @Test func testRealFactWithTrueEvidencePassesAndKeepsIt() {
        let said = "I always prefer British spelling, even in code comments."
        let candidates = parse(item("Prefers British spelling.", "preference", evidence: "I always prefer British spelling"), said: said)
        #expect(candidates == [
            .init(text: "Prefers British spelling.", category: .preference, evidence: "I always prefer British spelling",
                  updating: nil, isSensitive: false),
        ])
    }

    @Test func testLongEvidenceIsCutForStorage() {
        let said = String(repeating: "tea ", count: 100)
        let candidates = parse(item("Likes tea.", "preference", evidence: said.trimmingCharacters(in: .whitespaces)), said: said)
        #expect((candidates.first?.evidence.count) == 300)
    }

    @Test func testJunkFromTheVaultIsRefused() {
        #expect(parse(item("Notes test 3", "fact", evidence: "Notes test 3"), said: "Notes test 3") == [])
        #expect(parse(item("Today's task: upload TikTok reels", "project", evidence: "upload TikTok reels"),
                             said: "I need to upload TikTok reels") == [], "one-day task")
        #expect(parse(item("Was unable to recall activities from yesterday", "fact"),
                             said: "what did I do yesterday") == [], "no evidence")
        #expect(parse(item("Values Nissling's Gaia repo functionality", "project", evidence: "Gaia repo"),
                             said: "Does the Gaia repo work in Nissling") == [], "about Nissling")
        #expect(parse(item("Owns a boat.", "fact", evidence: "I own a boat"),
                             said: "What should I do this weekend") == [], "evidence only in the reply")
        #expect(parse(item("Owns a drone.", "other", evidence: "I own a drone"), said: "I own a drone") == [], "category other")
        #expect(parse(item("Owns a drone.", nil, evidence: "I own a drone"), said: "I own a drone") == [], "no category")
        #expect(parse(item("Owns a drone.", "gadget", evidence: "I own a drone"), said: "I own a drone") == [], "unknown category")
        #expect(parse(item("Does not engage in metal detecting", "habit", evidence: "I like walks"),
                             said: "I like walks and detecting is fine") == [], "negated text, plain evidence")
        #expect(parse(item("Does not enjoy walks", "habit", evidence: "I don't enjoy walks"),
                             said: "I don't enjoy walks").map(\.text) == ["Does not enjoy walks"], "negated evidence passes")
    }

    @Test func testMalformedOrInvalidOutputIsDiscarded() {
        #expect(MemoryExtractor.parse("not json", userMessage: "x", existing: []) == [])
        #expect(MemoryExtractor.parse(#"{"memories": []}"#, userMessage: "x", existing: []) == [])
        #expect(MemoryExtractor.parse(#"{"something": "else"}"#, userMessage: "x", existing: []) == [])
        let said = "ok Password is hunter2 and \(String(repeating: "x", count: 201))"
        #expect(parse(item("ok", evidence: "ok"),
                             item(String(repeating: "x", count: 201), evidence: "ok"),
                             item("Password is hunter2.", evidence: "Password is hunter2"),
                             #"{"text": "Likes tea."}"#, said: said) == [])
    }

    @Test func testDuplicatesAreSkipped() {
        let said = "prefers TEA, owns a bike"
        let candidates = parse(item("prefers TEA", evidence: "prefers TEA"),
                               item("Owns a bike.", evidence: "owns a bike"),
                               item("Owns a bike!", evidence: "owns a bike"), said: said, existing: [tea])
        #expect(candidates.map(\.text) == ["Owns a bike."])
    }

    @Test func testSensitiveTopicsAreFlaggedByModelOrKeyword() {
        let said = "check-up next month, a broken wrist, car loan, got married last year, hiking"
        // Two at a time: parse keeps at most maxFactsPerMessage.
        let first = parse(item("Has a check-up soon.", evidence: "check-up next month", sensitive: true),
                          item("Was diagnosed with a broken wrist.", evidence: "a broken wrist", sensitive: false), said: said).map(\.isSensitive)
        let second = parse(item("Is paying off a car loan.", evidence: "car loan"),
                           item("Got married last year.", evidence: "got married last year"), said: said).map(\.isSensitive)
        let third = parse(item("Likes hiking.", evidence: "hiking"), said: said).map(\.isSensitive)
        #expect(first + second + third == [true, true, true, true, false])
    }

    @Test func testSensitiveKeywordsMatchWordBeginningsOnly() {
        #expect(MemoryExtractor.isSensitiveTopic("Sees the GP monthly"))
        #expect(MemoryExtractor.isSensitiveTopic("Takes medication daily"))
        #expect(!MemoryExtractor.isSensitiveTopic("Uses GPS on runs"))
        #expect(!MemoryExtractor.isSensitiveTopic("Reads Midwife Crisis novels"), "'wife' must start a word")
    }

    // Added 21 October 2026: only lasting facts about the person, never moments.
    @Test func testMomentsAreNotRemembered() {
        let said = "Safari windows, chat windows, Apple Store page, apple.com, on screen, Xcode, Safari for work, two displays"
        let candidates = parse(item("Displays Safari windows.", evidence: "Safari windows"),
                               item("Displays chat windows", evidence: "chat windows"),
                               item("Is looking at the Apple Store page.", evidence: "Apple Store page"),
                               item("Has apple.com open in the address bar.", evidence: "apple.com"),
                               item("Asked about what's on screen.", evidence: "on screen"),
                               item("Is currently using Xcode.", evidence: "Xcode"),
                               item("Uses Safari for work.", evidence: "Safari for work"),
                               item("Has two displays at home.", evidence: "two displays"), said: said)
        #expect(candidates.map(\.text) == ["Uses Safari for work.", "Has two displays at home."])
    }

    @Test func testPromptAsksForImportantLastingFactsOnly() {
        #expect(MemoryExtractor.systemPrompt.contains("Never include what the user is looking at"))
        #expect(MemoryExtractor.systemPrompt.contains("When in doubt, leave it out."))
    }

    @Test func testOnlyTheFirstTwoValidFactsAreKept() {
        let said = "I own a bike, a boat, a drone and a kayak"
        let four = parse(item("Owns a bike.", evidence: "a bike"), item("Owns a boat.", evidence: "a boat"),
                         item("Owns a drone.", evidence: "a drone"), item("Owns a kayak.", evidence: "a kayak"), said: said)
        #expect(MemoryExtractor.maxFactsPerMessage == 2)
        #expect(four.map(\.text) == ["Owns a bike.", "Owns a boat."])
        let skipped = parse(item("Owns a van.", evidence: "a van"), item("Owns a bike.", "other", evidence: "a bike"),
                            item("Owns a boat.", evidence: "a boat"), item("Owns a drone.", evidence: "a drone"),
                            item("Owns a kayak.", evidence: "a kayak"), said: said)
        #expect(skipped.map(\.text) == ["Owns a boat.", "Owns a drone."], "invalid items don't use up the limit")
    }

    @Test func testPromptLimitsFactsAndForbidsInferredPreferences() {
        #expect(MemoryExtractor.systemPrompt.contains("Return at most two facts"))
        #expect(MemoryExtractor.systemPrompt.contains("never a restatement of another fact"))
        #expect(MemoryExtractor.systemPrompt.contains("Never infer a preference from a plain statement"))
        #expect(MemoryExtractor.systemPrompt.contains("Prefers Glasgow"))
    }

    @Test func testParseReviewDecisions() {
        let rivals = [tea, city]
        #expect(MemoryExtractor.parseReview("{\"decision\":\"same\"}", rivals: rivals) == .same)
        #expect(MemoryExtractor.parseReview("{\"decision\":\"new\"}", rivals: rivals) == .new)
        #expect(MemoryExtractor.parseReview("{\"decision\":\"reject\"}", rivals: rivals) == .reject)
        #expect(MemoryExtractor.parseReview("{\"decision\":\"changed\",\"id\":\"\(city.id.uuidString)\"}", rivals: rivals) == .changed(city.id))
    }

    @Test func testParseReviewFailsSafe() {
        let rivals = [tea]
        #expect(MemoryExtractor.parseReview("{\"decision\":\"changed\",\"id\":\"\(UUID().uuidString)\"}", rivals: rivals) == .reject, "An id that isn't a rival")
        #expect(MemoryExtractor.parseReview("{\"decision\":\"changed\"}", rivals: rivals) == .reject)
        #expect(MemoryExtractor.parseReview("{\"decision\":\"maybe\"}", rivals: rivals) == .reject)
        #expect(MemoryExtractor.parseReview("not json", rivals: rivals) == .reject)
    }

    @Test func testReviewMessagesCarryMarkerAndRivals() {
        let candidate = MemoryExtractor.Candidate(text: "Prefers coffee.", category: .preference, evidence: "coffee",
                                                  updating: nil, isSensitive: false)
        let messages = MemoryExtractor.reviewMessages(candidate: candidate, rivals: [tea])
        #expect(messages[0].content.contains(MemoryExtractor.reviewMarker))
        #expect(messages[0].content.contains(tea.id.uuidString))
        #expect(messages[0].content.contains("Prefers tea."))
        #expect(messages[1].content.contains("Prefers coffee."))
    }
}
