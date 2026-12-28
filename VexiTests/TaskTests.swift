import Foundation
import Testing

// Milestone 11c: the task parser, the script library, the commands and the runner, with
// real tiny scripts in a temporary folder.
final class TaskTests {
    private var folder: URL!
    private let home = URL(fileURLWithPath: "/Users/tester")

    init() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VexiTaskTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func script(_ name: String, _ body: String, executable: Bool = true, in dir: URL? = nil) throws -> URL {
        let url = (dir ?? folder).appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url
    }

    // MARK: - Parser

    private let names = ["backup", "resize-photos", "resize", "Clean Up"]

    @Test func testNameAndArgument() {
        #expect(TaskQuery.parse("run backup", names: names) == .run(name: "backup", argument: nil))
        #expect(TaskQuery.parse("Please run backup.", names: names) == .run(name: "backup", argument: nil))
        #expect(TaskQuery.parse("vexi run resize-photos ~/Desktop/Shoot One", names: names) == .run(name: "resize-photos", argument: "~/Desktop/Shoot One"))
    }

    @Test func testLongestMatchAndSeparators() {
        #expect(TaskQuery.parse("run resize photos now", names: names) == .run(name: "resize-photos", argument: "now"))
        #expect(TaskQuery.parse("run resize big.png", names: names) == .run(name: "resize", argument: "big.png"))
        #expect(TaskQuery.parse("run clean-up", names: names) == .run(name: "Clean Up", argument: nil))
    }

    @Test func testUnknownAndChat() {
        #expect(TaskQuery.parse("run a marathon this year", names: names) == .unknown("a marathon this"))
        #expect(TaskQuery.parse("run", names: names) == nil)
        #expect(TaskQuery.parse("please run", names: names) == nil)
        #expect(TaskQuery.parse("how do I run backup", names: names) == nil)
        #expect(TaskQuery.parse("hello there", names: names) == nil)
    }

    // MARK: - Commands

    private func item(_ kind: TaskItem.Kind, _ file: String, shortcut: String? = nil) -> TaskItem {
        TaskItem(name: "t", url: URL(fileURLWithPath: file), kind: kind, shortcutName: shortcut)
    }

    @Test func testCommands() {
        var command = TaskLibrary.command(for: item(.executable, "/s/t.sh"), argument: nil, home: home)
        #expect(command.executable.path == "/s/t.sh")
        #expect(command.arguments == [])
        command = TaskLibrary.command(for: item(.appleScript, "/s/t.scpt"), argument: "x", home: home)
        #expect(command.executable.path == "/usr/bin/osascript")
        #expect(command.arguments == ["/s/t.scpt", "x"])
        command = TaskLibrary.command(for: item(.workflow, "/s/t.workflow"), argument: "x", home: home)
        #expect(command.executable.path == "/usr/bin/automator")
        #expect(command.arguments == ["-i", "x", "/s/t.workflow"])
        command = TaskLibrary.command(for: item(.shortcut, "/s/t.shortcut", shortcut: "My Shortcut"), argument: "x", home: home)
        #expect(command.executable.path == "/usr/bin/shortcuts")
        #expect(command.arguments == ["run", "My Shortcut", "-i", "x"])
    }

    @Test func testArgumentIsOneEntryAndTildeExpands() {
        var command = TaskLibrary.command(for: item(.executable, "/s/t.sh"), argument: "x; touch x", home: home)
        #expect(command.arguments == ["x; touch x"])
        command = TaskLibrary.command(for: item(.executable, "/s/t.sh"), argument: "~/Desktop/a b", home: home)
        #expect(command.arguments == ["/Users/tester/Desktop/a b"])
        command = TaskLibrary.command(for: item(.executable, "/s/t.sh"), argument: "  ", home: home)
        #expect(command.arguments == [])
    }

    @Test func testMatch() {
        let items = [item(.executable, "/s/a")].map { TaskItem(name: "resize-photos", url: $0.url, kind: $0.kind) }
        #expect((TaskLibrary.match("Resize Photos", in: items)?.name) == "resize-photos")
        #expect(TaskLibrary.match("resize", in: items) == nil)
    }

    // MARK: - Library

    @Test func testListing() throws {
        try script("Beta.sh", "#!/bin/sh\n")
        try script("alpha.sh", "#!/bin/sh\n")
        try script(".hidden.sh", "#!/bin/sh\n")
        try script("plain.sh", "#!/bin/sh\n", executable: false)
        try script("one.scpt", "x", executable: false)
        try script("note.shortcut", "\n  Resize It \nmore\n", executable: false)
        try script("empty.shortcut", "\n\n", executable: false)
        let sub = folder.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try script("inner.sh", "#!/bin/sh\n", in: sub)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("w.workflow"), withIntermediateDirectories: true)
        // A link to a file outside the folder is dropped; one inside is kept.
        let outside = try script("outside-\(UUID().uuidString).sh", "#!/bin/sh\n", in: URL(fileURLWithPath: NSTemporaryDirectory()))
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("evil.sh"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.sh"),
                                                   withDestinationURL: folder.appendingPathComponent("alpha.sh"))

        let items = TaskLibrary.list(in: folder)
        #expect(items.map(\.name) == ["alpha", "Beta", "link", "note", "one", "w"])
        #expect((items.first { $0.name == "note" }?.kind) == .shortcut)
        #expect((items.first { $0.name == "note" }?.shortcutName) == "Resize It")
        #expect((items.first { $0.name == "one" }?.kind) == .appleScript)
        #expect((items.first { $0.name == "w" }?.kind) == .workflow)
    }

    // MARK: - Runner

    @MainActor
    private func finish(_ runner: TaskRunner, _ id: UUID, seconds: TimeInterval = 10) async throws -> TaskRunner.TaskRun {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let run = runner.run(id), !run.isRunning { return run }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("task did not end")
        return try #require(runner.run(id))
    }

    @MainActor
    private func started(_ runner: TaskRunner, _ file: String, argument: String? = nil) throws -> UUID {
        let item = TaskItem(name: file, url: folder.appendingPathComponent(file), kind: .executable)
        return try #require(try? runner.start(item, argument: argument).get())
    }

    // MARK: - Approval

    @MainActor
    @Test func testNewOrChangedScriptNeedsApproval() async throws {
        try script("a.sh", "#!/bin/sh\necho one\n")
        var asked: [Bool] = []
        var answer = false
        let runner = TaskRunner(home: folder, confirm: { _, changed in asked.append(changed); return answer })
        let item = TaskItem(name: "a", url: folder.appendingPathComponent("a.sh"), kind: .executable)
        #expect(runner.start(item, argument: nil) == .failure(.notApproved))
        #expect(runner.runs.isEmpty)
        answer = true
        _ = try await finish(runner, try runner.start(item, argument: nil).get())
        _ = try await finish(runner, try runner.start(item, argument: nil).get())
        #expect(asked == [false, false], "An approved, unchanged script is not asked about again")
        try script("a.sh", "#!/bin/sh\necho two\n")
        answer = false
        #expect(runner.start(item, argument: nil) == .failure(.notApproved))
        #expect(asked == [false, false, true])
    }

    @MainActor
    @Test func testScriptSwappedWhileAskingDoesNotRun() throws {
        try script("a.sh", "#!/bin/sh\necho one\n")
        let target = folder.appendingPathComponent("a.sh")
        let runner = TaskRunner(home: folder, confirm: { _, _ in
            try? "#!/bin/sh\necho swapped\n".write(to: target, atomically: false, encoding: .utf8)
            return true
        })
        let item = TaskItem(name: "a", url: target, kind: .executable)
        #expect(runner.start(item, argument: nil) == .failure(.notApproved))
        #expect(runner.runs.isEmpty)
    }

    @Test func testWorkflowFingerprintCoversItsContents() throws {
        let bundle = folder.appendingPathComponent("w.workflow/Contents")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let file = bundle.appendingPathComponent("document.wflow")
        try "one".write(to: file, atomically: true, encoding: .utf8)
        let first = ScriptApprovals.fingerprint(bundle.deletingLastPathComponent())
        try "two".write(to: file, atomically: true, encoding: .utf8)
        #expect(first != nil)
        #expect(ScriptApprovals.fingerprint(bundle.deletingLastPathComponent()) != first)
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("link"), withDestinationURL: folder)
        #expect(ScriptApprovals.fingerprint(bundle.deletingLastPathComponent()) == nil, "A link can point at anything")
    }

    @MainActor
    @Test func testSuccessWithOutput() async throws {
        try script("ok.sh", "#!/bin/sh\necho \"hi $1\"\npwd\n")
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        var finished = 0
        runner.onFinish = { _ in finished += 1 }
        var notes: [String] = []
        runner.onDiagnostic = { notes.append($0) }
        let run = try await finish(runner, try started(runner, "ok.sh", argument: "a; b"))
        #expect(run.status == .finished)
        #expect(run.output.hasPrefix("hi a; b\n"))
        #expect(run.output.contains(folder.resolvingSymlinksInPath().lastPathComponent))
        #expect(run.endTime != nil)
        #expect(finished == 1)
        #expect(!runner.isAnyRunning)
        #expect(notes.count == 1)
        #expect(notes[0].hasPrefix("Task: finished in"))
    }

    @MainActor
    @Test func testFailureKeepsStderrTail() async throws {
        try script("fail.sh", "#!/bin/sh\necho out\nfor i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo \"e$i\" >&2; done\nexit 3\n")
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        let run = try await finish(runner, try started(runner, "fail.sh"))
        #expect(run.status == .failed(exitCode: 3))
        #expect(run.stderrTail.split(separator: "\n").count == 10)
        #expect(run.stderrTail.hasSuffix("e12"))
        #expect(!run.stderrTail.contains("out"))
    }

    @MainActor
    @Test func testOutputCappedTo64KB() async throws {
        try script("big.sh", "#!/bin/sh\nhead -c 200000 /dev/zero | tr '\\0' 'a'\necho END\n")
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        let run = try await finish(runner, try started(runner, "big.sh"))
        #expect(run.outputData.count == TaskRunner.maxOutputBytes)
        #expect(run.totalBytes == 200_004)
        #expect(run.output.hasSuffix("END\n"))
    }

    @MainActor
    @Test func testCouldNotStart() async throws {
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        let item = TaskItem(name: "ghost", url: folder.appendingPathComponent("ghost.sh"), kind: .executable)
        let id = try #require(try? runner.start(item, argument: nil).get())
        guard case .couldNotStart = try #require(runner.run(id)).status else { Issue.record("expected couldNotStart"); return }
        #expect(!runner.isAnyRunning)
    }

    @MainActor
    @Test func testTimeoutKillsTheWholeGroup() async throws {
        let pidFile = folder.appendingPathComponent("child.pid")
        try script("slow.sh", "#!/bin/sh\nsleep 30 &\necho $! > '\(pidFile.path)'\nwait\n")
        let runner = TaskRunner(timeoutSeconds: { 1 }, home: folder, confirm: { _, _ in true })
        let run = try await finish(runner, try started(runner, "slow.sh"))
        #expect(run.status == .timedOut)
        let childPid = try #require(Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        // The child dies a moment after its group is signalled.
        var gone = false
        for _ in 0..<50 where !gone {
            gone = kill(childPid, 0) == -1 && errno == ESRCH
            if !gone { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(gone, "child still alive")
    }

    @MainActor
    @Test func testStopForcesAScriptThatIgnoresTerm() async throws {
        try script("stubborn.sh", "#!/bin/sh\ntrap '' TERM\nwhile true; do sleep 1; done\n")
        let runner = TaskRunner(killGrace: 0.5, home: folder, confirm: { _, _ in true })
        let id = try started(runner, "stubborn.sh")
        try await Task.sleep(for: .milliseconds(300))
        runner.stop(id)
        let run = try await finish(runner, id)
        #expect(run.status == .stopped)
    }

    @MainActor
    @Test func testStopKillsAChildThatIgnoresTermAfterLeaderExits() async throws {
        let pidFile = folder.appendingPathComponent("term-child.pid")
        try script("leader.sh", "#!/bin/sh\ntrap 'exit 0' TERM\nsh -c 'trap \"\" TERM; sleep 30' &\necho $! > '\(pidFile.path)'\nwait\n")
        let runner = TaskRunner(killGrace: 0.5, home: folder, confirm: { _, _ in true })
        let id = try started(runner, "leader.sh")
        try await Task.sleep(for: .milliseconds(500))
        let childPid = try #require(Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(childPid, SIGKILL) }
        runner.stop(id)
        let run = try await finish(runner, id)
        #expect(run.status == .stopped)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(kill(childPid, 0) == -1 && errno == ESRCH, "child survived Stop")
    }

    @MainActor
    @Test func testRefusalsAndRunLimit() async throws {
        for name in ["a.sh", "b.sh", "c.sh", "d.sh"] { try script(name, "#!/bin/sh\nsleep 30\n") }
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        defer { runner.stopAll() }
        let first = try started(runner, "a.sh")
        let again = runner.start(TaskItem(name: "a.sh", url: folder.appendingPathComponent("a.sh"), kind: .executable), argument: nil)
        #expect(again == .failure(.alreadyRunning))
        _ = try started(runner, "b.sh")
        _ = try started(runner, "c.sh")
        let fourth = runner.start(TaskItem(name: "d.sh", url: folder.appendingPathComponent("d.sh"), kind: .executable), argument: nil)
        #expect(fourth == .failure(.tooMany))
        runner.stop(first)
        _ = try await finish(runner, first)
    }

    @MainActor
    @Test func testOnlyTwentyRunsKept() async throws {
        try script("ok.sh", "#!/bin/sh\ntrue\n")
        let runner = TaskRunner(home: folder, confirm: { _, _ in true })
        for _ in 0..<22 { _ = try await finish(runner, try started(runner, "ok.sh")) }
        #expect(runner.runs.count == TaskRunner.maxRuns)
    }

    @Test func testFakeFolder() {
        let names = TaskLibrary.list(in: TaskRunner.fakeFolder()).map(\.name)
        #expect(names == ["fail", "ok", "slow"])
    }

    // MARK: - Lines for chat and the bubble (UI pass)

    @Test func testUnknownLineListsTheRealNames() {
        #expect(TaskLines.unknown("marathon", names: ["backup", "resize-photos"]) == "I've no task called \u{201C}marathon\u{201D}. Yours: backup, resize-photos.")
        #expect(TaskLines.unknown("x", names: []) == TaskLines.none)
        #expect(TaskLines.none.contains("Open Scripts Folder"))
        #expect(TaskLines.off == "Tasks are off. Turn them on in Settings \u{2192} Tasks.")
    }

    @Test func testBubbleLinesNameTheTaskAndNothingElse() {
        #expect(TaskLines.bubble(name: "backup", status: .running) == nil)
        #expect(TaskLines.bubble(name: "backup", status: .finished) == "backup finished.")
        #expect(TaskLines.bubble(name: "backup", status: .failed(exitCode: 3)) == "backup failed (exit 3).")
        #expect(TaskLines.bubble(name: "backup", status: .timedOut) == "backup timed out.")
        #expect(TaskLines.bubble(name: "backup", status: .stopped) == "backup was stopped.")
        // The message from a failed launch never reaches the bubble.
        #expect(TaskLines.bubble(name: "backup", status: .couldNotStart("secret reason")) == "backup couldn't start.")
    }

    @Test func testSlashRunParseIsNotAnArgumentToSearch() {
        #expect(SlashCommand.parse("/run back") == .run("back"))
        #expect(SlashCommand.all.contains { $0.name == "run" })
    }
}
