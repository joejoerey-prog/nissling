import CoreGraphics
import XCTest

// Milestone 12a: asking about Safari's history in chat. The fake history (launch argument)
// replaces the real file. Never say yes to an open: that would start a real browser.
final class VexiMilestone12aUITests: XCTestCase {
    private let launchArgs = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-fake-safari-history"]

    @MainActor
    func testSafariRecallListsAndAsksBeforeOpening() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        // Switch off: Safari passes the message on (here to file help, also off), no list.
        send("find that youtube video about swift", in: app)
        XCTAssertTrue(waitForReply(containing: "File and app help is off", in: app), "Off must pass the message on")
        XCTAssertFalse(replies(in: app).contains { $0.contains("from Safari") }, "Off must not list anything")

        turnSafariOn(in: app)
        send("find that youtube video about swift", in: app)
        XCTAssertTrue(waitForReply(containing: "Swift concurrency explained", in: app), "The list must show the visit")
        XCTAssertTrue(replies(in: app).contains { $0.contains("Found") && $0.contains("from Safari") })
        // The title is a link; only checked for, never clicked (it would open a real browser).
        XCTAssertTrue(app.links.matching(NSPredicate(format: "label CONTAINS 'Swift concurrency explained'")).firstMatch
            .waitForExistence(timeout: 5), "The title must be a link")

        send("open 1", in: app)
        XCTAssertTrue(waitForReply(containing: "Say yes.", in: app), "Open must ask first")
        send("no", in: app)
        XCTAssertTrue(waitForReply(containing: "Left it", in: app), "No must leave it")
    }

    @MainActor
    func testSafariRecallDropsExcludedAndSecret() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        turnSafariOn(in: app)
        send("which websites did I visit today", in: app)
        XCTAssertTrue(waitForReply(containing: "from Safari", in: app))
        XCTAssertFalse(replies(in: app).contains { $0.contains("Account page") }, "A secret-token address must be dropped")
    }

    @MainActor
    func testSafariRecallWithCloudOnStaysLocal() throws {
        continueAfterFailure = false
        let app = launch(launchArgs + ["--vexi-fake-cloud"])
        defer { app.terminate() }

        // Cloud on (disclosure first), then Safari on.
        let settings = openSettings(in: app, tab: "Chat")
        let cloudToggle = toggle("VexiCloudToggle", in: settings)
        cloudToggle.click()
        let accept = settings.sheets.buttons["VexiCloudAcceptDisclosure"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Cloud must show the disclosure first")
        accept.click()
        XCTAssertTrue(waitUntil { cloudToggle.value as? Int == 1 })
        app.typeKey("w", modifierFlags: .command)
        turnSafariOn(in: app)

        send("find that youtube video about swift", in: app)
        XCTAssertTrue(waitForReply(containing: "Swift concurrency explained", in: app), "The list must still come")
        XCTAssertFalse(replies(in: app).contains { $0.contains("Fake cloud reply") }, "The cloud must not answer this")
    }

    @MainActor
    func testSafariArchiveWritesPastDaysAndDeletes() throws {
        continueAfterFailure = false
        let app = launch(launchArgs + ["--vexi-test-history-folder", "--vexi-test-memory-folder"])
        defer { app.terminate() }

        var settings = openSettings(in: app, tab: "Privacy")
        let archiveToggle = toggle("safariArchiveToggle", in: settings)
        XCTAssertTrue(archiveToggle.waitForExistence(timeout: 5))
        XCTAssertFalse(archiveToggle.isEnabled, "Needs Safari History and the archive on first")
        app.typeKey("w", modifierFlags: .command)

        turnSafariOn(in: app)
        settings = openSettings(in: app, tab: "Watching")
        toggle("VexiHistoryToggle", in: settings).click()
        let historyArchive = toggle("VexiHistoryArchiveToggle", in: settings)
        XCTAssertTrue(waitUntil { historyArchive.isEnabled }, "History on and a vault: the archive can be switched on")
        historyArchive.click()
        XCTAssertTrue(waitUntil { historyArchive.value as? Int == 1 })

        showSettingsTab("Privacy", in: app)
        XCTAssertTrue(waitUntil { archiveToggle.isEnabled }, "Both prerequisites on: the Safari archive can be switched on")
        archiveToggle.click()

        // Whole past days with a kept fake visit (the excluded and token ones are dropped).
        // Computed from the same offsets, so a run near midnight still agrees; the app's clock
        // is a moment later than ours, which could only matter in the last seconds of a day.
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let earliest = calendar.date(byAdding: .day, value: -30, to: today)!
        let keptMinutesAgo: [Double] = [5, 30, 90, 120, 1450, 1480, 2880, 4320, 5760, 8640, 12960, 17280, 57600]
        let days = Set(keptMinutesAgo.map { calendar.startOfDay(for: Date().addingTimeInterval(-$0 * 60)) }
            .filter { $0 >= earliest && $0 < today })
        let expected = days.count
        let status = settings.staticTexts["safariArchiveStatus"]
        XCTAssertTrue(waitUntil(timeout: 15) { status.exists && self.label(of: status).hasPrefix("\(expected) Safari day") },
                      "Expected \(expected) Safari days archived, saw: \(status.exists ? self.label(of: status) : "no status")")

        // Notes on disk: the throwaway vault is VexiTestMemory in Application Support.
        let home = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
        let folder = home.appending(path: "Library/Application Support/VexiTestMemory/Nissling/History/Safari", directoryHint: .isDirectory)
        func note(daysAgo: Int) -> URL {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: today)!
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            return folder.appending(path: String(format: "%04d-%02d-%02d.md", parts.year!, parts.month!, parts.day!))
        }
        for daysAgo in [3, 4, 6, 9, 12] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: note(daysAgo: daysAgo).path), "Note for \(daysAgo) days ago")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: note(daysAgo: 0).path), "Today is never archived")
        XCTAssertFalse(FileManager.default.fileExists(atPath: note(daysAgo: 40).path), "40 days is beyond the limit")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertEqual(names.filter { $0.hasSuffix(".md") }.count, expected)
        for name in names where name.hasSuffix(".md") {
            let text = (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? ""
            for banned in ["http", "token", "example-excluded"] {
                XCTAssertFalse(text.contains(banned), "\(name) must not hold \(banned)")
            }
        }

        // Delete archive (Watching) also bins the Safari notes, even with no 6b notes at all.
        showSettingsTab("Watching", in: app)
        let delete = settings.buttons["VexiHistoryDeleteArchive"]
        XCTAssertTrue(waitUntil { delete.isEnabled }, "Delete archive must be available with only Safari notes")
        delete.click()
        let confirm = settings.sheets.buttons["VexiHistoryConfirmDeleteArchive"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete archive must ask first")
        confirm.click()
        showSettingsTab("Privacy", in: app)
        XCTAssertTrue(waitUntil { self.label(of: settings.staticTexts["safariArchiveStatus"]).contains("No Safari days archived yet.") },
                      "Deleting the archive must empty the Safari archive")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertTrue(left.filter { $0.hasSuffix(".md") }.isEmpty, "The Safari notes must be gone")
    }

    // MARK: - Helpers

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @MainActor
    private func turnSafariOn(in app: XCUIApplication) {
        let settings = openSettings(in: app, tab: "Privacy")
        let safari = toggle("safariHistoryToggle", in: settings)
        XCTAssertTrue(safari.waitForExistence(timeout: 5))
        safari.click()
        XCTAssertTrue(waitUntil { safari.value as? Int == 1 }, "Safari History must switch on")
        app.typeKey("w", modifierFlags: .command)
    }

    @MainActor
    private func replies(in app: XCUIApplication) -> [String] {
        app.staticTexts.matching(identifier: "VexiChatReply").allElementsBoundByIndex.map { label(of: $0) }
    }

    @MainActor
    private func waitForReply(containing text: String, in app: XCUIApplication) -> Bool {
        waitUntil(timeout: 10) { self.replies(in: app).contains { $0.contains(text) } }
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let dismiss = app.buttons["VexiBubbleDismiss"].firstMatch
        if dismiss.exists, dismiss.isHittable { dismiss.click() }
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
        input.click()
        input.typeText(text + "\r")
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    @MainActor
    private func toggle(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        let checkbox = window.checkBoxes[identifier]
        return checkbox.waitForExistence(timeout: 2) ? checkbox : window.switches[identifier]
    }

    @MainActor
    private func label(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
