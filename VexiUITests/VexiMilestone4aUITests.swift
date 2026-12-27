import CoreGraphics
import XCTest

// Milestone 4a: the chat with Vexi, using the fake model so the tests never need Ollama.
final class VexiMilestone4aUITests: XCTestCase {
    private let launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model"]

    @MainActor
    private func launchVexi() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10),
                      "Companion must appear on a fresh launch")
        return app
    }

    @MainActor
    func testClickingVexiOpensChatAndTheModelReplies() throws {
        continueAfterFailure = false
        let app = launchVexi()
        defer { app.terminate() }

        clickVexi(in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "An unmoved click on Nissling must open the chat")

        input.click()
        input.typeText("hello\r")
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "The fake model's reply must appear")
        let replyText = { (reply.value as? String) ?? reply.label }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !replyText().contains("Fake reply to: hello") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(replyText().contains("Fake reply to: hello"), "Streamed pieces must join into one reply")
        XCTAssertTrue(app.staticTexts["VexiChatUserMessage"].exists)

        app.buttons["VexiChatClear"].click()
        XCTAssertTrue(app.staticTexts["VexiChatReply"].waitForNonExistence(timeout: 3), "Clear must empty the chat")
        XCTAssertFalse(app.staticTexts["VexiChatUserMessage"].exists)

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(input.waitForNonExistence(timeout: 3), "Esc must close the chat")
    }

    @MainActor
    func testMenuOpensChatAndSettingsListsModels() throws {
        continueAfterFailure = false
        let app = launchVexi()
        defer { app.terminate() }

        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        app.buttons["VexiChatClose"].click()
        XCTAssertTrue(input.waitForNonExistence(timeout: 3), "The close button must close the chat")

        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings… must open the Settings window")
        showSettingsTab("Chat", in: app)
        let picker = settings.popUpButtons["VexiSettingsModel"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        showSettingsTab("General", in: app)
        XCTAssertTrue(settings.popUpButtons["VexiSettingsPersonality"].exists,
                      "The tone choice must be present")
        showSettingsTab("Chat", in: app)
        picker.click()
        XCTAssertTrue(app.menuItems["fake-model"].waitForExistence(timeout: 5),
                      "Settings must list the installed models")
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor
    func testDraggingVexiDoesNotOpenChat() throws {
        continueAfterFailure = false
        let app = launchVexi()
        defer { app.terminate() }

        let companion = app.groups["VexiCompanion"].firstMatch
        let start = companion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let before = companion.frame
        start.click(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: -120, dy: -80)))
        XCTAssertNotEqual(companion.frame.origin, before.origin, "The drag must move Nissling")
        XCTAssertFalse(app.textFields["VexiChatInput"].waitForExistence(timeout: 2), "A drag must not open the chat")
    }

    // Hovers first so Vexi accepts the click (Milestone 2 pass-through), then clicks the body.
    @MainActor
    private func clickVexi(in app: XCUIApplication) {
        let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        centre.click()
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
}
