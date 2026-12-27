import CoreGraphics
import XCTest

// Milestone 20b Stage 1: the profile page. When on, the local fake model appends a probe to
// its reply, and so does the fake cloud client if the profile ever reaches it (it must not).
final class VexiMilestone20bUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-test-memory-folder", "--vexi-fake-cloud"]
    private let probe = "[profile in prompt]"

    @MainActor
    func testProfileSwitchIsOffByDefaultAndLocalReplyHasNoProbe() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("hello", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Fake reply to: hello") }, "The local model must answer")
        XCTAssertFalse(label(of: reply).contains(probe), "No profile may reach the prompt while the switch is off")
    }

    @MainActor
    func testProfileReachesLocalChatButNeverTheCloud() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("fact Prefers tea", in: app)
        XCTAssertTrue(notice("Remembered: Prefers tea", in: app).waitForExistence(timeout: 10), "A memory must exist first")

        let settings = openSettings(in: app, tab: "Memory")
        let profileToggle = toggle("VexiProfileToggle", in: settings)
        XCTAssertTrue(profileToggle.waitForExistence(timeout: 5))
        profileToggle.click()
        XCTAssertTrue(waitUntil { profileToggle.value as? Int == 1 }, "The profile switch must turn on")
        let rebuild = settings.buttons["VexiProfileRebuildButton"].firstMatch
        XCTAssertTrue(rebuild.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { rebuild.isEnabled }, "Rebuild must be usable once the profile is on")
        rebuild.click()
        let status = settings.staticTexts["VexiProfileStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { self.label(of: status) == "Profile rebuilt." }, "The profile must rebuild")
        app.typeKey("w", modifierFlags: .command)

        send("hello", in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { self.latestReplyText(in: app).contains("Fake reply to: hello") }, "The local model must answer")
        XCTAssertTrue(latestReplyText(in: app).contains(probe), "The profile must reach the local prompt")

        turnCloudOn(in: app)
        send("hi cloud", in: app)
        XCTAssertTrue(app.staticTexts["VexiChatCloudLabel"].waitForExistence(timeout: 5), "The chat must show the cloud model")
        XCTAssertTrue(waitUntil(timeout: 10) { self.latestReplyText(in: app).contains("Fake cloud reply to: hi cloud") },
                      "The cloud model must answer")
        XCTAssertFalse(latestReplyText(in: app).contains(probe), "The profile must never reach the cloud")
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

    @discardableResult
    @MainActor
    private func turnCloudOn(in app: XCUIApplication, closeSettings: Bool = true) -> XCUIElement {
        let settings = openSettings(in: app, tab: "Chat")
        let cloudToggle = toggle("VexiCloudToggle", in: settings)
        cloudToggle.click()
        let accept = disclosureButton("VexiCloudAcceptDisclosure", title: "I Understand, Turn On", in: settings)
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Turning cloud on must show the disclosure first")
        accept.click()
        XCTAssertTrue(waitUntil { cloudToggle.value as? Int == 1 }, "Accepting must turn cloud chat on")
        if closeSettings { app.typeKey("w", modifierFlags: .command) }
        return settings
    }

    // Query the sheet's button: the Touch Bar can hold an unclickable copy.
    @MainActor
    private func disclosureButton(_ identifier: String, title: String, in settings: XCUIElement) -> XCUIElement {
        let byID = settings.sheets.buttons[identifier].firstMatch
        return byID.waitForExistence(timeout: 2) ? byID : settings.sheets.buttons[title].firstMatch
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Opens the chat by clicking Vexi if it isn't open, then sends a message.
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            // The companion can be rebuilt after Settings closes; wait for it and look it up fresh.
            XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 5), "Companion must be there")
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
        // The input can be rebuilt after it appears; wait again before clicking.
        XCTAssertTrue(input.waitForExistence(timeout: 5), "The chat input must still be there")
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
    private func notice(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    // The chat can hold several replies; read only the last one.
    @MainActor
    private func latestReplyText(in app: XCUIApplication) -> String {
        let replies = app.staticTexts.matching(identifier: "VexiChatReply")
        let count = replies.count
        return count == 0 ? "" : label(of: replies.element(boundBy: count - 1))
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
