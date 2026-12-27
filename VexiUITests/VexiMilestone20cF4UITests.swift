import CoreGraphics
import XCTest

// Milestone 20c F4: "/clip" with the switch on writes one note to Vexi/Clips, and takes no picture
// even with the vision model on. Fakes only: no capture, no Ollama.
final class VexiMilestone20cF4UITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-fake-screen-text"]

    @MainActor
    func testTheSwitchIsOffAndDisabledWithoutAMemoryFolder() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Memory")
        let clips = toggle("VexiClipsToggle", in: settings)
        XCTAssertTrue(clips.waitForExistence(timeout: 5))
        XCTAssertEqual(clips.value as? Int, 0, "Off by default")
        XCTAssertFalse(clips.isEnabled, "It needs a memory folder first")
    }

    @MainActor
    func testClipWritesOneFileAndTakesNoPicture() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-test-memory-folder"])
        defer { app.terminate() }
        let before = clipFiles()

        turnVisionOn(in: app)
        showSettingsTab("Memory", in: app)
        let clips = toggle("VexiClipsToggle", in: app.windows["Nissling Settings"])
        XCTAssertTrue(waitUntil { clips.isEnabled })
        clips.click()
        XCTAssertTrue(waitUntil { clips.value as? Int == 1 }, "The switch must turn on")
        app.typeKey("w", modifierFlags: .command)
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        send("/clip", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { self.label(of: reply).contains("Saved to your Clips folder as ") },
                      "The reply: \(label(of: reply))")
        let added = clipFiles().subtracting(before)
        XCTAssertEqual(added.count, 1, "One new clip: \(added)")
        defer { added.forEach { try? FileManager.default.removeItem(at: clipsFolder.appending(path: $0)) } }

        let settings = openSettings(in: app, tab: "Watching")
        XCTAssertTrue(settings.descendants(matching: .any)["VexiScreenReadText"].firstMatch.waitForExistence(timeout: 5),
                      "Last Screen Read must show the clip's read")
        XCTAssertFalse(settings.staticTexts["VexiScreenReadPicture"].exists, "A clip takes no picture")
    }

    // The app isn't sandboxed, so the test folder is under the real Application Support.
    private var clipsFolder: URL {
        URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
            .appending(path: "Library/Application Support/VexiTestMemory/Nissling/Clips")
    }

    private func clipFiles() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: clipsFolder.path)) ?? [])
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

    // Watch My Work, window titles, Read Text on Screen, then the vision model.
    @discardableResult
    @MainActor
    private func turnVisionOn(in app: XCUIApplication) -> XCUIElement {
        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(waitUntil { screen.isEnabled })
        screen.click()
        let vision = toggle("VexiAwarenessVisionToggle", in: settings)
        XCTAssertTrue(waitUntil { vision.isEnabled }, "The vision switch must be available once screen text is on")
        vision.click()
        XCTAssertTrue(waitUntil { vision.value as? Int == 1 })
        return settings
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Waits out any thought bubble, then opens the chat by clicking Vexi if it isn't open
    // and sends a message. It doesn't click the bubble's ×: a notice hides itself after 12
    // seconds (20 with the pointer over it), and a click landing as it hides failed the test
    // (23 October 2026).
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 25) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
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
