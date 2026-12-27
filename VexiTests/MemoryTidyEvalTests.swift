import Foundation
import Testing

// A measuring tool, not a gate (Milestone 20b stage 2, step 5): runs one real "Tidy now" against a
// real local Ollama on 220 invented memory notes and prints the time, the merges and the stop
// reason with the prefix VEXI-EVAL. Skipped unless VEXI_TIDY_EVAL=1 and Ollama answers on
// localhost:11434; xcodebuild passes env vars to tests only as TEST_RUNNER_VEXI_TIDY_EVAL=1.
// TEST_RUNNER_VEXI_MEMORY_EVAL_MODEL picks the model (default llama3.2:3b). It uses OllamaClient
// only, never the cloud client. The run is capped at 20 model calls and 90 seconds, so the time
// it prints is the most one daily tidy can take on this Mac.
extension VexiTestMemoryFolder {
@MainActor
final class MemoryTidyEvalTests {
    private var defaults: UserDefaults!
    private let suiteName = "VexiMemoryTidyEvalTests-\(UUID().uuidString)"

    private var testRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "VexiTestMemory", directoryHint: .isDirectory)
    }

    init() {
        defaults = UserDefaults(suiteName: suiteName)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: testRoot)
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    private func count(_ folder: String) -> Int {
        let url = testRoot.appending(path: "Nissling/Memories/\(folder)", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasSuffix(".md") }.count
    }

    // 200 distinct notes that share words (so the index finds neighbours), 10 exact duplicates,
    // 5 contradicting pairs and 5 thin notes: 220 in all.
    private static func notes() -> [String] {
        let activities = ["swimming", "cycling", "climbing", "running", "chess", "baking", "gardening", "painting",
                          "reading", "cooking"]
        let places = ["on Mondays", "on Tuesdays", "on Wednesdays", "on Thursdays", "on Fridays", "on Saturdays",
                      "on Sundays", "before work", "after work", "at the weekend", "in the summer", "in the winter",
                      "with friends", "on my own", "near the river", "at the local club", "early in the morning",
                      "late in the evening", "on holiday", "every other week"]
        var out: [String] = []
        for activity in activities {
            for place in places { out.append("Enjoys \(activity) \(place) most weeks.") }
        }
        for i in 0..<10 { out.append(out[i * 7].dropLast() + "!") }                       // exact duplicates
        for i in 0..<5 {
            out.append("Works from home on day \(i + 1) of the project plan.")
            out.append("Works in the office on day \(i + 1) of the project plan.")
        }
        out += ["Likes tea", "Has a dog", "Plays cello", "Uses Obsidian", "Owns a bike"]  // thin
        return out
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VEXI_TIDY_EVAL"] == "1", "Set TEST_RUNNER_VEXI_TIDY_EVAL=1 to run"))
    func testOneRealTidyOnTwoHundredAndTwentyNotes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let client = OllamaClient()
        let installed: [String]
        do { installed = try await client.installedModels() } catch { try Test.cancel("Ollama is not running") }
        let model = environment["VEXI_MEMORY_EVAL_MODEL"] ?? "llama3.2:3b"
        if !installed.contains(model) { try Test.cancel("\(model) is not installed") }

        let preferences = VexiPreferences(defaults: defaults)
        preferences.learningModel = model
        let memory = MemoryStore(preferences: preferences, arguments: [
            MemoryStore.testFolderArgument, VexiPreferences.testPreferencesArgument, VexiPreferences.resetPreferencesArgument,
        ])
        let texts = Self.notes()
        for text in texts {
            let candidate = MemoryExtractor.Candidate(text: text, category: .fact, evidence: text, updating: nil, isSensitive: false)
            #expect(memory.save(candidate) != nil)
        }
        let before = count("") + count("Old")
        print("VEXI-EVAL tidy: seeded \(before) notes, model \(model)")

        let runner = MemoryTidyRunner(memory: memory, preferences: preferences, client: client,
                                      isEnabled: { true }, isOnBattery: { false }, isAway: { false })
        var diagnostics: [String] = []
        runner.onDiagnostic = { diagnostics.append($0) }
        let started = Date()
        await runner.tidyNow()
        let seconds = Date().timeIntervalSince(started)

        let status = runner.status
        print("VEXI-EVAL tidy: seconds=\(String(format: "%.1f", seconds)) merged=\(status.merged) findings=\(status.findings) "
              + "stop=\(status.lastStop.map { "\($0)" } ?? "none") notesAfter=\(count("") + count("Old"))")
        diagnostics.forEach { print("VEXI-EVAL tidy: diagnostic: \($0)") }
        #expect((count("") + count("Old")) == before, "tidy never deletes")
        #expect(status.merged >= 10, "the 10 exact duplicates are merged without a model")
        #expect(status.lastStop?.countsAsRun == true, "the run finished: \(String(describing: status.lastStop))")
        #expect(seconds < 120, "one tidy must stay under two minutes")
    }
}
}
