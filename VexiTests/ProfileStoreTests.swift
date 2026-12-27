import Foundation
import Testing

final class ProfileStoreTests {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("Profile.md") }
    private var state: URL { dir.appendingPathComponent("profile-state.json") }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileStoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store(log: @escaping @Sendable (String, String?) throws -> Void = { _, _ in }) -> ProfileStore {
        ProfileStore(fileURL: file, stateURL: state, log: log)
    }

    private func line(_ text: String, _ id: UUID = UUID()) -> ProfileLine { ProfileLine(text: text, noteID: id) }
    private func read() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    @Test func testFirstBuildWrites() throws {
        let a = line("Likes tea"), b = line("Lives in Leeds")
        try store().rebuild(with: [a, b])
        let text = try read()
        #expect(text.hasPrefix("# Profile\n\n<!-- Nissling keeps this page short."))
        #expect(text.contains("- Likes tea <!-- n:\(a.noteID.uuidString) -->"))
        #expect(text.contains("- Lives in Leeds"))
        #expect(FileManager.default.fileExists(atPath: state.path))
    }

    @Test func testUserEditedLineKept() throws {
        let a = line("Likes tea")
        try store().rebuild(with: [a])
        try read().replacingOccurrences(of: "Likes tea", with: "Loves green tea")
            .write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [a])
        let text = try read()
        #expect(text.contains("Loves green tea"))
        #expect(!text.contains("- Likes tea"))
    }

    @Test func testUserAddedLineKept() throws {
        try store().rebuild(with: [line("Likes tea")])
        try (read() + "- Has a dog called Pip\n").write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [line("Likes tea")])
        #expect(try read().contains("- Has a dog called Pip"))
    }

    @Test func testUserDeletedLineNotReAdded() throws {
        let a = line("Likes tea"), b = line("Lives in Leeds")
        try store().rebuild(with: [a, b])
        let kept = try read().components(separatedBy: "\n").filter { !$0.contains("Likes tea") }.joined(separator: "\n")
        try kept.write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [a, b])
        let text = try read()
        #expect(!text.contains("Likes tea"))
        #expect(text.contains("Lives in Leeds"))
    }

    @Test func testPinKeptEvenOverCap() throws {
        try store().rebuild(with: [])
        let pin = "- pin: " + String(repeating: "x", count: ProfileBuilder.maxCharacters + 50)
        try (read() + pin + "\n").write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [line("Likes tea")])
        let text = try read()
        #expect(text.contains(pin))
        #expect(!text.contains("Likes tea"))
    }

    @Test func testCapHeld() throws {
        let many = (0..<100).map { line("Fact number \($0) about the person") }
        try store().rebuild(with: many)
        let visible = try read().components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
            .map { $0.components(separatedBy: " <!--")[0] }
        #expect(!visible.isEmpty)
        #expect(visible.count < 100)
        #expect(visible.joined(separator: "\n").count <= ProfileBuilder.maxCharacters)
    }

    @Test func testHugePastedFileCutByPromptText() throws {
        let huge = "# Profile\n\n" + (0..<500).map { "- Pasted fact \($0) with some words" }.joined(separator: "\n") + "\n"
        try huge.write(to: file, atomically: true, encoding: .utf8)
        let out = store().promptText()
        #expect(out.count <= ProfileBuilder.maxCharacters)
        #expect(out.hasPrefix("- Pasted fact 0"))
        #expect(out.components(separatedBy: "\n").allSatisfy { $0.hasSuffix("words") })
    }

    @Test func testPromptTextStripsHeadingAndComments() throws {
        let a = line("Likes tea")
        try store().rebuild(with: [a])
        #expect(store().promptText() == "- Likes tea")
    }

    @Test func testMissingSidecarTreatsAllAsUsers() throws {
        let a = line("Likes tea")
        try store().rebuild(with: [a])
        try FileManager.default.removeItem(at: state)
        try store().rebuild(with: [line("Something new")])
        let text = try read()
        #expect(text.contains("Likes tea"))
        #expect(text.contains("Something new"))
    }

    @Test func testBrokenSidecarHandled() throws {
        try store().rebuild(with: [line("Likes tea")])
        try "not json{".write(to: state, atomically: true, encoding: .utf8)
        #expect(throws: Never.self) { try store().rebuild(with: [line("Something new")]) }
        #expect(try read().contains("Likes tea"))
    }

    @Test func testLogCalledWithOldTextBeforeWrite() throws {
        try store().rebuild(with: [line("Likes tea")])
        let old = try read()
        let box = LogBox()
        let atLog = LockedString()
        let f = file
        let s = store(log: { summary, before in
            atLog.value = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
            box.set(summary, before)
        })
        try s.rebuild(with: [line("Likes tea"), line("New thing")])
        #expect(box.before == old)
        #expect(!box.summary.isEmpty)
        #expect(atLog.value == old, "file must be unchanged when log runs")
        #expect(try read() != old)
    }

    @Test func testThrowingLogLeavesPageUnchanged() throws {
        try store().rebuild(with: [line("Likes tea")])
        let old = try read()
        struct Boom: Error {}
        #expect(throws: (any Error).self) { try store(log: { _, _ in throw Boom() }).rebuild(with: [line("Likes tea"), line("New thing")]) }
        #expect(try read() == old)
        #expect(throws: (any Error).self) { try store(log: { _, _ in throw Boom() }).restore("") }
        #expect(try read() == old)
    }

    @Test func testFirstBuildLogsEmptyBeforeAndRestoreEmptiesPage() throws {
        let box = LogBox()
        try store(log: { box.set($0, $1) }).rebuild(with: [line("Likes tea")])
        #expect(box.before == "")
        try store().restore(box.before ?? "")
        #expect(try read() == "")
        #expect(store().promptText() == "")
    }

    @Test func testLogBeforeHasNoSecretLines() throws {
        try "# Profile\n\n- Likes tea\n- Wifi password is hunter2\n".write(to: file, atomically: true, encoding: .utf8)
        let box = LogBox()
        try store(log: { box.set($0, $1) }).rebuild(with: [])
        #expect(try #require(box.before).contains("Likes tea"))
        #expect(!(try #require(box.before).contains("hunter2")))
    }

    @Test func testLogBeforeKeepsUUIDCommentLinesButDropsSecretOnes() throws {
        let keep = "- Likes tea <!-- n:\(UUID().uuidString) -->"
        let drop = "- Wifi password is hunter2 <!-- n:\(UUID().uuidString) -->"
        try "# Profile\n\n\(keep)\n\(drop)\n".write(to: file, atomically: true, encoding: .utf8)
        let box = LogBox()
        try store(log: { box.set($0, $1) }).rebuild(with: [])
        let before = try #require(box.before)
        #expect(before.contains(keep))
        #expect(!before.contains("hunter2"))
    }

    @Test func testSidecarKeepsIDsNotPageText() throws {
        try store().rebuild(with: [line("Likes tea"), line("Hidden secret thing")])
        let json = try String(contentsOf: state, encoding: .utf8)
        #expect(!json.contains("Likes tea"))
        #expect(json.contains("lastIDs"))
    }

    @Test func testSecretLineCannotHideBehindTheCut() throws {
        let big = String(repeating: "x", count: 900)
        try "# Profile\n\n- Wifi password is hunter2 \(big)\n- Likes tea\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(store().promptText() == "- Likes tea")
    }

    @Test func testRestoreRoundTrip() throws {
        try store().rebuild(with: [line("Likes tea")])
        let old = try read()
        try store().rebuild(with: [line("Likes tea"), line("New thing")])
        #expect(try read() != old)
        try store().restore(old)
        #expect(try read() == old)
    }

    @Test func testDeletedLineNeverReturns() throws {
        let a = line("Likes tea"), b = line("Lives in Leeds")
        try store().rebuild(with: [a, b])
        let kept = try read().components(separatedBy: "\n").filter { !$0.contains("Likes tea") }.joined(separator: "\n")
        try kept.write(to: file, atomically: true, encoding: .utf8)
        for _ in 0..<3 {
            try store().rebuild(with: [a, b])
            #expect(!(try read().contains("Likes tea")))
        }
    }

    @Test func testOldSidecarWithoutDismissedKeyDecodes() throws {
        let a = line("Likes tea")
        try store().rebuild(with: [a])
        let old = ##"{"lastWritten":"# Profile\n\n- old","generatedHashes":[]}"##
        try old.write(to: state, atomically: true, encoding: .utf8)
        #expect(throws: Never.self) { try store().rebuild(with: [a]) }
    }

    @Test func testSingleHugeLineCutNotDropped() throws {
        let huge = String(repeating: "y", count: ProfileBuilder.maxCharacters * 2)
        try "# Profile\n\n- \(huge)\n- second\n".write(to: file, atomically: true, encoding: .utf8)
        let out = store().promptText()
        #expect(!out.isEmpty)
        #expect(out.count <= ProfileBuilder.maxCharacters)
    }

    @Test func testPromptTextDropsSecretLookingLine() throws {
        try "# Profile\n\n- Likes tea\n- Wifi password is hunter2\n- Lives in Leeds\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(store().promptText() == "- Likes tea\n- Lives in Leeds")
    }

    @Test func testPromptTextEmptyWhenMissing() {
        #expect(store().promptText() == "")
    }

    @Test func testPinWithSameTextAsGeneratedLineAppearsOnce() throws {
        let phrase = "Owns a MacBook Air with an M4 processor"
        try "# Profile\n\n- pin: \(phrase)\n".write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [line(phrase)])
        let text = try read()
        #expect((text.components(separatedBy: phrase).count - 1) == 1)
        #expect(text.contains("- pin: \(phrase)"))
    }

    @Test func testExistingGeneratedDuplicateDroppedWhenPinAdded() throws {
        let phrase = "Owns a MacBook Air with an M4 processor"
        let a = line(phrase)
        try store().rebuild(with: [a])
        try (read() + "- pin: \(phrase)\n").write(to: file, atomically: true, encoding: .utf8)
        try store().rebuild(with: [a])
        let text = try read()
        #expect((text.components(separatedBy: phrase).count - 1) == 1)
        #expect(text.contains("- pin: \(phrase)"))
    }

    @Test func testPromptTextDropsDuplicateOfPin() throws {
        let phrase = "Owns a MacBook Air with an M4 processor"
        try "# Profile\n\n- pin: \(phrase)\n- \(phrase) <!-- n:\(UUID().uuidString) -->\n".write(to: file, atomically: true, encoding: .utf8)
        let out = store().promptText()
        #expect((out.components(separatedBy: phrase).count - 1) == 1)
    }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var _v = ""
    var value: String {
        get { lock.lock(); defer { lock.unlock() }; return _v }
        set { lock.lock(); defer { lock.unlock() }; _v = newValue }
    }
}

private final class LogBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _summary = ""
    private var _before: String?
    var summary: String { lock.lock(); defer { lock.unlock() }; return _summary }
    var before: String? { lock.lock(); defer { lock.unlock() }; return _before }
    func set(_ s: String, _ b: String?) { lock.lock(); _summary = s; _before = b; lock.unlock() }
}
