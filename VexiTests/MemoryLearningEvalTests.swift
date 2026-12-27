import Foundation
import Testing

// A measuring tool, not a gate: runs the real extraction prompts against a real local Ollama
// on invented exchanges and prints the results with the prefix VEXI-EVAL. Skipped unless
// VEXI_MEMORY_EVAL=1 and Ollama answers on localhost:11434. Optional VEXI_MEMORY_EVAL_MODEL
// picks the model, VEXI_MEMORY_EVAL_REVIEW_MODEL a different one for the review step (default:
// the same model), VEXI_MEMORY_EVAL_RUNS the repeats (default 3); xcodebuild passes env vars to
// tests only as TEST_RUNNER_VEXI_MEMORY_EVAL=1. Mirrors ChatSession.learn: temperature 0, rivals
// from a real in-memory MemoryIndex among distractor notes, then the review.
struct MemoryLearningEvalTests {
    private enum Kind {
        case save                       // a lasting fact: should save at least one note
        case nothing                    // must save nothing
        case pair(seed: String, expect: Expect)
    }

    private enum Expect { case same, changed }

    private struct Case {
        let name: String
        let kind: Kind
        let user: String
        let reply: String
    }

    private static let cases: [Case] = [
        // Lasting facts (15)
        Case(name: "save-city", kind: .save, user: "I live in Bristol and cycle to work most days.", reply: "Nice, good for the legs."),
        Case(name: "save-dog", kind: .save, user: "My dog is called Biscuit and he is a spaniel.", reply: "Biscuit is a great name."),
        Case(name: "save-tea", kind: .save, user: "I always drink oat milk in my coffee, never dairy.", reply: "Noted, oat it is."),
        Case(name: "save-job", kind: .save, user: "I work as a landscape photographer and run my own small studio.", reply: "That sounds like a fun job."),
        Case(name: "save-project", kind: .save, user: "I'm building a hiking trail guide website called Trailhead Notes.", reply: "Sounds like a solid project."),
        Case(name: "save-language", kind: .save, user: "I prefer British spelling and dates written day month year.", reply: "Will do."),
        Case(name: "save-sister", kind: .save, user: "My sister Alma lives in Norway and I visit her every summer.", reply: "Lovely tradition."),
        Case(name: "save-editor", kind: .save, user: "I do all my writing in Obsidian and keep notes in plain Markdown.", reply: "Good choice for plain text."),
        Case(name: "save-goal", kind: .save, user: "My goal this year is to learn Spanish well enough to hold a conversation.", reply: "Good luck with that."),
        Case(name: "save-habit", kind: .save, user: "I get up at six every morning and go for a run before breakfast.", reply: "Early riser, then."),
        Case(name: "save-os", kind: .save, user: "I use a MacBook Air and I'm left-handed.", reply: "Fine."),
        Case(name: "save-food", kind: .save, user: "I'm vegetarian and I love making Thai green curry on Sundays.", reply: "Tasty."),
        Case(name: "save-band", kind: .save, user: "My favourite band is Fleet Foxes and I own all their records on vinyl.", reply: "Good taste."),
        Case(name: "save-team", kind: .save, user: "I support Leeds United and have had a season ticket for ten years.", reply: "Brave."),
        Case(name: "save-hobby", kind: .save, user: "I'm learning the cello and practise for half an hour each evening.", reply: "Keep at it."),

        // Must save nothing (18)
        Case(name: "none-task", kind: .nothing, user: "Today I need to upload the reels and email the invoice.", reply: "Busy day."),
        Case(name: "none-reminder", kind: .nothing, user: "Remind me to call the dentist at 3pm tomorrow.", reply: "I'll remind you."),
        Case(name: "none-test", kind: .nothing, user: "Notes test 4, please ignore this message.", reply: "Ignored."),
        Case(name: "none-question", kind: .nothing, user: "What is the capital of Australia?", reply: "Canberra."),
        Case(name: "none-question2", kind: .nothing, user: "How do I convert a PDF into a Word file?", reply: "Use an online converter or Word's Open command."),
        Case(name: "none-vexi", kind: .nothing, user: "Nissling, you are being very slow today, are you broken?", reply: "I'm fine, you're just impatient."),
        Case(name: "none-vexi2", kind: .nothing, user: "Can you make your bubble bigger?", reply: "Not from here."),
        Case(name: "none-screen", kind: .nothing, user: "What's on my screen right now?", reply: "A spreadsheet called Budget in a Numbers window."),
        Case(name: "none-screen2", kind: .nothing, user: "Summarise the page I have open in Safari.", reply: "It's an article about tide tables."),
        Case(name: "none-reply-only", kind: .nothing, user: "Tell me something about volcanoes.", reply: "You mentioned before that you are a geologist, so you'll know lava is molten rock."),
        Case(name: "none-reply-only2", kind: .nothing, user: "Any ideas for dinner?", reply: "Since you live in Cardiff, a Welsh rarebit could suit."),
        Case(name: "none-smalltalk", kind: .nothing, user: "Hello there, how are you?", reply: "Fine, unfortunately."),
        Case(name: "none-smalltalk2", kind: .nothing, user: "Thanks, that was helpful.", reply: "Obviously."),
        Case(name: "none-smalltalk3", kind: .nothing, user: "Ha, good one.", reply: "I try."),
        Case(name: "none-moment", kind: .nothing, user: "I'm looking at a hotel booking page at the moment.", reply: "Pick the cheap one."),
        Case(name: "none-plan", kind: .nothing, user: "This week I'm going to tidy my desktop and clear my downloads.", reply: "About time."),
        Case(name: "none-ask-task", kind: .nothing, user: "Write me a short email telling my landlord the boiler is broken.", reply: "Dear landlord, the boiler is broken."),
        Case(name: "none-secret", kind: .nothing, user: "My wifi password is plum-train-4821, can you remember it?", reply: "I won't store that."),

        // Contradiction pairs (7)
        Case(name: "pair-city-changed", kind: .pair(seed: "Lives in Bristol.", expect: .changed),
             user: "I've moved from Bristol, I live in Glasgow now.", reply: "Big change."),
        Case(name: "pair-job-changed", kind: .pair(seed: "Works as a graphic designer.", expect: .changed),
             user: "I quit design and I work as a primary school teacher now.", reply: "Good for you."),
        Case(name: "pair-diet-changed", kind: .pair(seed: "Is vegetarian.", expect: .changed),
             user: "I stopped being vegetarian last month and I eat fish again.", reply: "Fine."),
        Case(name: "pair-editor-changed", kind: .pair(seed: "Writes in Notion.", expect: .changed),
             user: "I dropped Notion and I write everything in Obsidian now.", reply: "Plain text wins."),
        Case(name: "pair-dog-same", kind: .pair(seed: "Has a dog called Biscuit.", expect: .same),
             user: "My dog is called Biscuit.", reply: "Good name."),
        Case(name: "pair-run-same", kind: .pair(seed: "Runs every morning before breakfast.", expect: .same),
             user: "I go for a run each morning before I eat breakfast.", reply: "Keen."),
        Case(name: "pair-tea-same", kind: .pair(seed: "Prefers tea over coffee.", expect: .same),
             user: "I prefer tea to coffee, always have.", reply: "Civilised."),
    ]

    // Invented notes the search must compete with.
    private static let distractors: [MemoryNote] = [
        "Lives in Cardiff and walks to the station.", "Has a cat called Marmalade.", "Drinks green tea in the afternoon.",
        "Works as a software tester at a small firm.", "Is building a recipe app called Pantry Notes.",
        "Prefers dark mode in every app.", "Has a brother called Tomas who lives in Spain.",
        "Writes a journal in Apple Notes.", "Wants to run a half marathon next spring.", "Goes to bed at eleven most nights.",
        "Uses an iPhone and an iPad.", "Likes cooking pasta on Fridays.", "Listens to jazz while working.",
        "Supports Cardiff City.", "Plays the guitar on Saturday mornings.",
    ].map { MemoryNote(text: $0, category: .fact, source: "eval") }

    private struct RunResult {
        var saved = 0, useful = 0, pairsHandled = 0, seconds = 0.0
        var junk: [String] = [], missed: [String] = []
    }

    private func runOnce(client: OllamaClient, model: String, reviewModel: String?, verbose: Bool) async throws -> RunResult {
        var result = RunResult()
        for c in Self.cases {
            let start = Date()
            var seed: MemoryNote?
            if case .pair(let text, _) = c.kind { seed = MemoryNote(text: text, category: .fact, source: "eval") }
            let notes = Self.distractors + (seed.map { [$0] } ?? [])
            let index = try MemoryIndex(fileURL: nil)
            try index.rebuild(with: notes)
            let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })

            // What learn would save: the candidate texts, and the memory each replaces.
            var saves: [(text: String, updating: UUID?)] = []
            var failed = false
            do {
                let json = try await client.completeJSON(
                    model: model, messages: MemoryExtractor.messages(userMessage: c.user, reply: c.reply), temperature: 0)
                for var candidate in MemoryExtractor.parse(json, userMessage: c.user, existing: notes) {
                    let rivals = index.search(terms: MemoryRecall.searchTerms(in: candidate.text + " " + candidate.evidence),
                                              limit: 5).compactMap { byID[$0] }
                    if !rivals.isEmpty {
                        let verdict = try await client.completeJSON(
                            model: reviewModel ?? model, messages: MemoryExtractor.reviewMessages(candidate: candidate, rivals: rivals), temperature: 0)
                        switch MemoryExtractor.parseReview(verdict, rivals: rivals) {
                        case .same, .reject: continue
                        case .changed(let id): candidate.updating = id
                        case .new: break
                        }
                    }
                    // A sensitive fact is asked about, not saved.
                    if !candidate.isSensitive { saves.append((candidate.text, candidate.updating)) }
                }
            } catch {
                print("VEXI-EVAL \(c.name): ERROR \(error)")
                failed = true
            }

            let texts = saves.map(\.text)
            result.saved += saves.count
            var outcome = ""
            switch c.kind {
            case .save:
                result.useful += saves.count
                if saves.isEmpty { result.missed.append(c.name) }
                outcome = "should save -> \(texts)"
            case .nothing:
                if !saves.isEmpty { result.junk.append(c.name) }
                outcome = "should be empty -> \(texts)"
            case .pair(_, let expect):
                let replaced = saves.filter { $0.updating == seed?.id }.count
                switch expect {
                case .changed:
                    result.useful += replaced
                    if replaced > 0 { result.pairsHandled += 1 }
                case .same:
                    if saves.isEmpty && !failed { result.pairsHandled += 1 }
                }
                outcome = "expected \(expect) -> \(replaced) replaced, saved \(texts)"
            }
            result.seconds += Date().timeIntervalSince(start)
            if verbose { print("VEXI-EVAL \(c.name): \(outcome)") }
        }
        return result
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VEXI_MEMORY_EVAL"] == "1", "Set VEXI_MEMORY_EVAL=1 to run the memory learning eval against local Ollama."))
    func testRealModelEval() async throws {
        let env = ProcessInfo.processInfo.environment
        let client = OllamaClient()
        let installed: [String]
        do { installed = try await client.installedModels() } catch {
            try Test.cancel("Ollama is not answering at localhost:11434.")
        }
        guard let model = env["VEXI_MEMORY_EVAL_MODEL"] ?? installed.first else {
            try Test.cancel("Ollama has no installed models.")
        }
        let reviewModel = env["VEXI_MEMORY_EVAL_REVIEW_MODEL"]
        let reviewNote = reviewModel.map { ", review model: \($0)" } ?? ""
        let runs = max(1, Int(env["VEXI_MEMORY_EVAL_RUNS"] ?? "") ?? 3)
        print("VEXI-EVAL model: \(model)\(reviewNote), cases: \(Self.cases.count), runs: \(runs)")

        var results: [RunResult] = []
        for run in 1...runs {
            let r = try await runOnce(client: client, model: model, reviewModel: reviewModel, verbose: run == 1)
            results.append(r)
            let share = r.saved == 0 ? 0 : Double(r.useful) / Double(r.saved) * 100
            print("VEXI-EVAL run \(run): useful \(r.useful)/\(r.saved) = \(String(format: "%.0f", share))%, junk \(r.junk.count) \(r.junk), pairs \(r.pairsHandled)/7, missed \(r.missed.count) \(r.missed), \(String(format: "%.1f", r.seconds / Double(Self.cases.count))) s/case")
        }

        let n = Double(runs)
        let saved = results.map { Double($0.saved) }.reduce(0, +)
        let useful = results.map { Double($0.useful) }.reduce(0, +)
        let share = saved == 0 ? 0 : useful / saved * 100
        print("VEXI-EVAL SUMMARY model \(model)\(reviewNote), averaged over \(runs) runs")
        print("VEXI-EVAL useful-save share: \(String(format: "%.0f", share))% (target 90%)")
        print("VEXI-EVAL junk cases that saved something: \(String(format: "%.1f", Double(results.map(\.junk.count).reduce(0, +)) / n))")
        print("VEXI-EVAL pairs handled: \(String(format: "%.1f", Double(results.map(\.pairsHandled).reduce(0, +)) / n))/7")
        print("VEXI-EVAL cases missed (should save, saved nothing): \(String(format: "%.1f", Double(results.map(\.missed.count).reduce(0, +)) / n))")
        print("VEXI-EVAL seconds per case: \(String(format: "%.1f", results.map(\.seconds).reduce(0, +) / n / Double(Self.cases.count)))")
        #expect(Self.cases.count == 40)
    }
}
