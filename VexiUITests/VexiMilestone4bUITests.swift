import CoreGraphics
import XCTest

// Milestone 4b: persistent memory, with the fake model and a test memory folder inside
// Vexi's own container, so the tests never touch the user's folder or need Ollama.
// The fake model remembers messages starting "fact " and asks first about "sensitive ".
// No colon is typed: XCUITest's typeText can drop it.
final class VexiMilestone4bUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-test-memory-folder"]
    private let persistedLaunch = ["--vexi-test-preferences", "--vexi-fake-model", "--vexi-test-memory-folder"]

    @MainActor
    func testFactIsRememberedVisiblyAndCanBeUndone() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("fact Prefers tea", in: app)
        XCTAssertTrue(notice("Remembered: Prefers tea", in: app).waitForExistence(timeout: 10),
                      "A learnt fact must be shown as remembered")
        app.buttons["VexiMemoryUndo"].firstMatch.click()
        XCTAssertTrue(notice("Forgotten: Prefers tea", in: app).waitForExistence(timeout: 5), "Undo must forget it")

        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Memory", in: app)
        XCTAssertTrue(settings.staticTexts["VexiMemoryEmpty"].waitForExistence(timeout: 5),
                      "An undone memory must not be listed")
    }

    @MainActor
    func testSensitiveFactIsAskedFirst() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("sensitive Sees a doctor monthly", in: app)
        XCTAssertTrue(notice("Remember this?", in: app).waitForExistence(timeout: 10),
                      "A sensitive fact must be asked about, not saved")
        XCTAssertFalse(notice("Remembered: Sees a doctor monthly", in: app).exists)
        app.buttons["VexiMemoryNo"].firstMatch.click()
        XCTAssertTrue(notice("Not remembered: Sees a doctor monthly", in: app).waitForExistence(timeout: 5))

        send("sensitive Sees a doctor monthly", in: app)
        let yes = app.buttons["VexiMemoryYes"].firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 10))
        yes.click()
        XCTAssertTrue(notice("Remembered: Sees a doctor monthly", in: app).waitForExistence(timeout: 5),
                      "Yes must save it")
    }

    @MainActor
    func testMemoriesSurviveRelaunchAndCanBeForgotten() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("fact Prefers tea", in: app)
        XCTAssertTrue(notice("Remembered: Prefers tea", in: app).waitForExistence(timeout: 10))
        app.typeKey(.escape, modifierFlags: [])
        chooseMenuItem("Quit Nissling", in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))

        app.launchArguments = persistedLaunch
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10))
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Memory", in: app)
        let item = settings.staticTexts.matching(identifier: "VexiMemoryItem").firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "The memory must still be there after relaunch")
        XCTAssertTrue(label(of: item).contains("Prefers tea"))

        settings.buttons["VexiMemoryForgetAll"].click()
        // Query the sheet's button by id: the Touch Bar holds an unclickable copy.
        let confirm = settings.sheets.buttons["VexiMemoryConfirmForget"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Forget Everything must ask for confirmation")
        confirm.click()
        XCTAssertTrue(settings.staticTexts["VexiMemoryEmpty"].waitForExistence(timeout: 5),
                      "Forget Everything must empty the list")
    }

    @MainActor
    func testLearningSwitchedOffSavesNothing() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        chooseMenuItem("Learn From Chats", in: app)
        send("fact Prefers tea", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "The chat itself must still work")
        XCTAssertFalse(notice("Remembered", in: app).waitForExistence(timeout: 3),
                       "Nothing may be remembered while learning is off")
    }

    // A private line earlier in the chat (File and App Help off) must not stop later facts being learnt.
    @MainActor
    func testFactIsStillLearntAfterAPrivateLine() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        send("where is my tax file?", in: app)
        XCTAssertTrue(notice("File and app help is off", in: app).waitForExistence(timeout: 10))
        send("fact Prefers tea", in: app)
        XCTAssertTrue(notice("Remembered: Prefers tea", in: app).waitForExistence(timeout: 10),
                      "A private line earlier in the chat must not block learning")
    }

    // MARK: - Helpers

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10),
                      "Companion must appear")
        return app
    }

    // Opens the chat by clicking Vexi if it isn't open, then sends a message.
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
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
    private func notice(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    @MainActor
    private func label(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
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
