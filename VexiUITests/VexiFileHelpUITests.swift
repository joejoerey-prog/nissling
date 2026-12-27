import CoreGraphics
import XCTest

// File and app help in chat. The fake disk is made up and only records opens, so these
// tests never search or open the user's real files.
final class VexiFileHelpUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-files"]

    @MainActor
    func testSwitchIsOffByDefaultAndSaysSo() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        XCTAssertEqual(toggle("VexiFileHelpToggle", in: settings).value as? Int, 0, "File help must start off")
        XCTAssertEqual(settings.staticTexts["VexiFileHelpAccess"].value as? String, "Not granted")
        app.typeKey("w", modifierFlags: .command)

        send("where is my tax file?", in: app)
        XCTAssertTrue(reply(containing: "File and app help is off", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testSearchShowsTheFakeAndHidesPrivateItems() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn()
        defer { app.terminate() }

        send("where is my tax file?", in: app)
        XCTAssertTrue(reply(containing: "Tax Return 2025.pdf", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(reply(containing: "tax.pem", in: app).exists, ".pem files must be excluded")
        XCTAssertFalse(reply(containing: "passwords", in: app).exists, "The secret filter must hide the path")
    }

    @MainActor
    func testOpenHappensOnlyAfterYes() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn()
        defer { app.terminate() }

        send("open Safari", in: app)
        XCTAssertTrue(reply(containing: "Open Safari", in: app).waitForExistence(timeout: 10), "Nissling must ask first")
        XCTAssertFalse(reply(containing: "Opened Safari", in: app).exists, "Nothing opens on the request itself")

        let input = app.textFields["VexiChatInput"]
        input.click()
        input.typeText("yes\r")
        XCTAssertTrue(reply(containing: "Opened Safari", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testSlashSearchOpensTheFirstResultOnReturn() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn()
        defer { app.terminate() }

        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click()
        input.typeText("/search saf")
        // SwiftUI folds a lone row into the list, so wait for the row's Open button.
        XCTAssertTrue(app.buttons["VexiSlashOpen"].waitForExistence(timeout: 10), "The live list must show a result")
        input.typeText("\r")
        let status = app.staticTexts["VexiSlashStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue((status.value as? String ?? status.label).contains("Opened Safari"))
        let sent = app.staticTexts.matching(NSPredicate(format: "identifier == 'VexiChatUserMessage' AND (label CONTAINS '/search' OR value CONTAINS '/search')"))
        XCTAssertEqual(sent.count, 0, "A slash search must never be sent as chat")
    }

    @MainActor
    func testWhatFilesDidIOpenListsAndAsksBeforeOpening() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn(extraArguments: ["--vexi-fake-cloud"])
        defer { app.terminate() }
        let followUp = "That was today. Give me a date for another day."

        send("what files did I open?", in: app)
        XCTAssertTrue(reply(containing: "Files you opened today:", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(reply(containing: "Budget 2026.xlsx", in: app).exists, "A file used today must be listed")
        XCTAssertTrue(reply(containing: followUp, in: app).waitForExistence(timeout: 10))
        for hidden in ["node_modules", "Safari.app", "aws", "Tax Return"] {
            XCTAssertFalse(allReplies(in: app).contains { $0.contains(hidden) }, "\(hidden) must not be listed: \(allReplies(in: app))")
        }

        send("open 1", in: app)
        XCTAssertTrue(reply(containing: "Say \u{201C}yes\u{201D} to open it", in: app).waitForExistence(timeout: 10), "Nissling must ask first")
        send("no", in: app)
        XCTAssertTrue(reply(containing: "Left it. Nothing was opened.", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(allReplies(in: app).contains { $0.hasPrefix("Opened ") }, "Nothing may open without a yes")

        send("what files did I open yesterday?", in: app)
        XCTAssertTrue(reply(containing: "Tax Return 2025.pdf", in: app).waitForExistence(timeout: 10))
        // The chat shows only the latest replies, so check the list is the last one: no follow-up after it.
        XCTAssertTrue(allReplies(in: app).last?.contains("Tax Return 2025.pdf") == true, "A named day needs no follow-up line")

        // Cloud chat on: the list is still fixed text and the cloud never answers it.
        let settings = openSettings(in: app, tab: "Chat")
        toggle("VexiCloudToggle", in: settings).click()
        let accept = settings.sheets.buttons["VexiCloudAcceptDisclosure"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Cloud must show the disclosure first")
        accept.click()
        app.typeKey("w", modifierFlags: .command)
        send("what files did I open?", in: app)
        XCTAssertTrue(waitUntilTrue { self.allReplies(in: app).last == followUp }, "The fixed list must come again: \(allReplies(in: app))")
        XCTAssertTrue(reply(containing: "Files you opened today:", in: app).exists)
        XCTAssertFalse(allReplies(in: app).contains { $0.contains("Fake cloud reply") }, "The cloud must not answer this")
    }

    // MARK: Helpers

    @MainActor
    private func allReplies(in app: XCUIApplication) -> [String] {
        app.staticTexts.matching(identifier: "VexiChatReply").allElementsBoundByIndex.map { $0.label.isEmpty ? ($0.value as? String ?? "") : $0.label }
    }

    private func waitUntilTrue(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    @MainActor
    private func launch(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = freshLaunch + extraArguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @MainActor
    private func launchWithSwitchOn(extraArguments: [String] = []) -> XCUIApplication {
        let app = launch(extraArguments: extraArguments)
        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiFileHelpToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)
        return app
    }

    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        input.click()
        input.typeText(text + "\r")
    }

    @MainActor
    private func reply(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'VexiChatReply' AND (label CONTAINS %@ OR value CONTAINS %@)", text, text)).firstMatch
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
}
