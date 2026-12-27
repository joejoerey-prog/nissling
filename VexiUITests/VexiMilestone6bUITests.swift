import CoreGraphics
import XCTest

// Milestone 6b: the history archive in the memory vault. The app seeds a throwaway diary
// with stretches 10, 9 and 3 days ago (--vexi-seed-old-history) and uses a throwaway memory
// folder as the vault, so the tests never touch the user's history or vault.
final class VexiMilestone6bUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-test-history-folder", "--vexi-test-memory-folder", "--vexi-seed-old-history"]

    @MainActor
    func testTheArchiveIsOffByDefaultAndNeedsHistoryOn() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        let archive = toggle("VexiHistoryArchiveToggle", in: settings)
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        XCTAssertEqual(archive.value as? Int, 0, "The archive must start off")
        XCTAssertFalse(archive.isEnabled, "It needs Keep a history on first")
        XCTAssertTrue(settings.staticTexts["VexiHistoryArchiveUnavailable"].exists, "Settings must say why")
        XCTAssertFalse(settings.buttons["VexiHistoryArchiveNow"].exists, "No archive buttons while it's off")
    }

    @MainActor
    func testArchivingAsksAboutOldDaysAndDeletingTheArchive() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiHistoryToggle", in: settings).click()
        let archive = toggle("VexiHistoryArchiveToggle", in: settings)
        XCTAssertTrue(waitUntil { archive.isEnabled }, "With history on and a vault, the archive can be switched on")
        archive.click()

        // The seeded days are all within the 30-day limit, so nothing has expired yet.
        let status = settings.staticTexts["VexiHistoryArchiveStatus"]
        XCTAssertTrue(waitUntil { status.exists && self.label(of: status).contains("No days archived") },
                      "Nothing has expired yet, so nothing is archived")

        // Switching "Keep for" to 7 days makes the 10- and 9-day-old days expire: they're
        // written to the vault and leave the diary.
        let keepFor = settings.popUpButtons["VexiHistoryRetention"]
        XCTAssertTrue(keepFor.waitForExistence(timeout: 5))
        keepFor.click()
        let sevenDays = app.menuItems["7 days"]
        XCTAssertTrue(sevenDays.waitForExistence(timeout: 5), "The Keep for menu must offer 7 days")
        sevenDays.click()
        XCTAssertTrue(waitUntil { self.label(of: status).contains("2 days archived") },
                      "The two expired days must be archived")

        // A dated question is answered from the archive.
        app.typeKey("w", modifierFlags: .command)
        send("what was i doing on \(dayText(daysAgo: 9))", in: app)
        XCTAssertTrue(app.staticTexts["VexiChatReply"].waitForExistence(timeout: 10), "The local model must answer")
        var reopened = openSettings(in: app, tab: "Advanced")
        XCTAssertTrue(waitUntil { self.diagnostics(in: reopened).contains { $0.contains("1 stretch found (1 from the archive)") } },
                      "The answer must come from the archive")
        XCTAssertFalse(diagnostics(in: reopened).contains { $0.contains("Xcode") || $0.contains("Vexi.xcodeproj") },
                       "The log never holds app names or titles")

        // Archive now writes the third day (3 days old, not yet expired), keeping the diary.
        showSettingsTab("Watching", in: app)
        reopened.buttons["VexiHistoryArchiveNow"].click()
        XCTAssertTrue(waitUntil { self.label(of: reopened.staticTexts["VexiHistoryArchiveStatus"]).contains("3 days archived") },
                      "Archive now must write the day that hasn't expired")
        XCTAssertTrue(self.label(of: reopened.staticTexts["VexiHistoryArchiveNowResult"]).contains("Wrote 1 note"))

        // Delete archive asks first, then empties it.
        reopened.buttons["VexiHistoryDeleteArchive"].click()
        let confirm = reopened.sheets.buttons["VexiHistoryConfirmDeleteArchive"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete archive must ask first")
        confirm.click()
        XCTAssertTrue(waitUntil { self.label(of: reopened.staticTexts["VexiHistoryArchiveStatus"]).contains("No days archived") },
                      "Deleting the archive must empty it")

        app.typeKey("w", modifierFlags: .command)
        send("what was i doing on \(dayText(daysAgo: 10))", in: app)
        reopened = openSettings(in: app, tab: "Advanced")
        XCTAssertTrue(waitUntil { self.diagnostics(in: reopened).filter { $0.contains("History question:") }.count >= 2 })
        XCTAssertTrue(diagnostics(in: reopened).contains { $0.contains("0 stretches found") },
                      "After deleting the archive, the old day can't be answered")
    }

    // MARK: - Helpers

    // "13 october", in lower case: XCUITest's typeText can drop shifted characters.
    private func dayText(daysAgo: Int) -> String {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date())!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMMM"
        return formatter.string(from: day).lowercased()
    }

    @MainActor
    private func diagnostics(in settings: XCUIElement) -> [String] {
        settings.staticTexts.matching(identifier: "VexiDiagnosticsLine").allElementsBoundByIndex.map(label(of:))
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Dismisses any thought bubble first, as in the 5c tests, then opens the chat and sends.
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

    // SwiftUI shows a Form toggle as a checkbox or a switch, depending on the style.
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
