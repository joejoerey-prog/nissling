import CoreGraphics
import XCTest

// Milestone 21d: the look picker. Every launch uses the isolated test preferences. A test
// launch shows the first-run panel only with --vexi-first-run, so the other UI tests never
// see it. Mood and the tail wag are not exposed through accessibility, so they are not
// checked here.
final class VexiLookPickerUITests: XCTestCase {
    private let base = ["--vexi-test-preferences"]
    private let reset = ["--vexi-test-preferences", "--vexi-reset-preferences"]
    private let firstRun = "--vexi-first-run"
    private let labels = ["egg": "Nissling, a translucent glass companion",
                          "dachshund": "Nissling, a brown dachshund companion",
                          "cat": "Nissling, a black and white cat companion"]

    // MARK: - First-run panel

    @MainActor
    func testTheSetupGuideFollowsTheFirstRunPanel() throws {
        let app = launch(reset + [firstRun, "--vexi-fake-model"])
        defer { app.terminate() }
        let panel = app.windows["VexiLookFirstRun"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        panel.buttons[XCUIIdentifierCloseWindow].click()
        let guide = app.windows["VexiSetupGuide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 10), "The guide must follow the look panel")
        let ready = guide.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Ready'")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 5))
    }

    @MainActor
    func testANewInstallShowsTheFirstRunPanelWithThreeTiles() throws {
        continueAfterFailure = false
        let app = launch(reset + [firstRun])
        defer { app.terminate() }
        let panel = app.windows["VexiLookFirstRun"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "A new install must show the look panel")
        for look in labels.keys {
            XCTAssertTrue(tile("VexiLookChoice-\(look)", in: app).waitForExistence(timeout: 5), "Missing tile: \(look)")
        }
        let firstTile = tile("VexiLookChoice-\(labels.keys.first!)", in: app)
        XCTAssertTrue(waitUntil { firstTile.isHittable }, "The panel must be in front")
        attach(panel.screenshot(), named: "21d-first-run-panel")
    }

    @MainActor
    func testChoosingEachLookInThePanelAppliesItAndPersists() throws {
        continueAfterFailure = false
        for look in ["dachshund", "cat", "egg"] {
            var app = launch(reset + [firstRun])
            let panel = app.windows["VexiLookFirstRun"]
            XCTAssertTrue(panel.waitForExistence(timeout: 10))
            tile("VexiLookChoice-\(look)", in: app).click()
            XCTAssertTrue(waitUntil { !panel.exists }, "The panel must close after a choice")
            XCTAssertTrue(waitForLabel(labels[look]!, in: app), "\(look) must show without a relaunch")
            app.terminate()

            // Choice made: no panel, and the look stays.
            app = launch(base + [firstRun])
            XCTAssertTrue(waitForLabel(labels[look]!, in: app), "\(look) must persist")
            XCTAssertFalse(app.windows["VexiLookFirstRun"].waitForExistence(timeout: 2), "No panel after a choice")
            app.terminate()
        }
    }

    @MainActor
    func testClosingThePanelWithoutAChoiceKeepsTheEggAndAsksAgain() throws {
        continueAfterFailure = false
        var app = launch(reset + [firstRun])
        let panel = app.windows["VexiLookFirstRun"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        panel.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(waitUntil { !panel.exists }, "The close button must close the panel")
        XCTAssertTrue(waitForLabel(labels["egg"]!, in: app), "The egg must stay")
        app.terminate()

        app = launch(base + [firstRun])
        defer { app.terminate() }
        XCTAssertTrue(app.windows["VexiLookFirstRun"].waitForExistence(timeout: 10), "The panel must come back")
        XCTAssertTrue(waitForLabel(labels["egg"]!, in: app))
    }

    @MainActor
    func testAnExistingUserIsNotAsked() throws {
        continueAfterFailure = false
        // An existing user is a suite with settings and no marker. A launch without
        // --vexi-first-run never writes the marker, and --vexi-look egg writes a setting.
        var app = launch(reset + ["--vexi-look", "egg"])
        XCTAssertTrue(waitForLabel(labels["egg"]!, in: app))
        app.terminate()

        app = launch(base + [firstRun])
        defer { app.terminate() }
        XCTAssertTrue(waitForLabel(labels["egg"]!, in: app))
        XCTAssertFalse(app.windows["VexiLookFirstRun"].waitForExistence(timeout: 3), "An existing user must see no panel")
    }

    // MARK: - Settings

    @MainActor
    func testSettingsHasACheckForUpdatesButton() throws {
        let app = launch(reset)
        defer { app.terminate() }
        let settings = openSettings(in: app, tab: "General")
        XCTAssertTrue(settings.buttons["VexiSettingsCheckForUpdates"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSettingsSwitchesEachLookLiveAndTheChoiceSurvivesARestart() throws {
        continueAfterFailure = false
        var app = launch(reset)
        let settings = openSettings(in: app, tab: "General")
        for look in ["cat", "dachshund", "egg", "cat"] {
            tile("VexiSettingsLook-\(look)", in: settings).click()
            XCTAssertTrue(waitForLabel(labels[look]!, in: app), "\(look) must show live")
            if look == "dachshund" { attach(settings.screenshot(), named: "21d-settings-look-picker") }
        }
        app.terminate()

        app = launch(base)
        defer { app.terminate() }
        XCTAssertTrue(waitForLabel(labels["cat"]!, in: app), "The cat must survive a restart")
    }

    // Milestone 21e: the name box in Settings → General.
    @MainActor
    func testSettingsRenamesTheCompanionRejectsABadNameAndTheNameSurvivesARestart() throws {
        continueAfterFailure = false
        var app = launch(reset + ["--vexi-look", "cat"])
        let settings = openSettings(in: app, tab: "General")
        let field = settings.textFields["VexiSettingsName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The Name box must be in General")

        // Too long: not saved, a message shows, the companion keeps its name.
        field.click()
        field.typeText(String(repeating: "x", count: 21) + "\r")
        XCTAssertTrue(settings.staticTexts["VexiSettingsNameProblem"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(labels["cat"]!, in: app), "A bad name must not change the companion")

        // A good name shows on the companion at once.
        field.doubleClick()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Tom\r")
        XCTAssertTrue(waitForLabel("Tom, a black and white cat companion", in: app), "The new name must show live")
        attach(settings.screenshot(), named: "21e-settings-name")
        app.terminate()

        app = launch(base)
        XCTAssertTrue(waitForLabel("Tom, a black and white cat companion", in: app), "The name must survive a restart")

        // Empty goes back to Vexi.
        let again = openSettings(in: app, tab: "General")
        let box = again.textFields["VexiSettingsName"]
        box.click()
        box.typeKey("a", modifierFlags: .command)
        box.typeKey(.delete, modifierFlags: [])
        box.typeText("\r")
        XCTAssertTrue(waitForLabel(labels["cat"]!, in: app), "An empty name must go back to Nissling")
        app.terminate()
    }

    @MainActor
    func testAfterASwitchBadgePositionDragOpacityAndBubbleStillWork() throws {
        continueAfterFailure = false
        let app = launch(reset + ["--vexi-fake-model", "--vexi-fake-activity"])
        defer { app.terminate() }
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertEqual(companion.value as? String, "Opacity 100%, click-through off")
        let before = companion.frame

        // Watching badge on, then switch the look in Settings.
        let settings = openSettings(in: app, tab: "Watching")
        let toggle = settings.checkBoxes["VexiAwarenessToggle"].exists
            ? settings.checkBoxes["VexiAwarenessToggle"] : settings.switches["VexiAwarenessToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, watching your work" })
        showSettingsTab("General", in: app)
        tile("VexiSettingsLook-cat", in: settings).click()
        XCTAssertTrue(waitForLabel(labels["cat"]!, in: app))

        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, watching your work" }, "The badge must survive the switch")
        XCTAssertEqual(companion.frame.minX, before.minX, accuracy: 1, "The position must be kept")
        XCTAssertEqual(companion.frame.minY, before.minY, accuracy: 1, "The position must be kept")

        // The test bubble still shows (talk and wag path).
        showSettingsTab("Watching", in: app)
        settings.buttons["VexiAwarenessTestBubble"].click()
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil { bubble.exists && bubble.label.hasPrefix("This is a test bubble.") },
                      "The test bubble must show after a switch")
        app.buttons["VexiBubbleDismiss"].firstMatch.click()
        XCTAssertTrue(waitUntil { !bubble.exists })
        app.typeKey("w", modifierFlags: .command)

        // Opacity from the menu bar changes the value.
        chooseOpacity("55%", in: app)
        XCTAssertTrue(waitUntil { companion.value as? String == "Opacity 55%, click-through off" },
                      "Opacity must still change after a switch")

        // A drag still moves the window.
        let start = companion.frame
        let screen = CGDisplayBounds(CGMainDisplayID())
        let dx: CGFloat = start.midX > screen.midX ? -150 : 150
        let from = companion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        from.click(forDuration: 0.3, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)))
        XCTAssertTrue(waitUntil { abs(companion.frame.minX - start.minX) > 50 }, "Dragging must still move the companion")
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

    // The look's own label sits on the drawing inside the companion.
    @MainActor
    private func waitForLabel(_ label: String, in app: XCUIApplication) -> Bool {
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        return waitUntil(timeout: 10) { match.exists }
    }

    @MainActor
    private func tile(_ identifier: String, in scope: XCUIElement) -> XCUIElement {
        scope.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Only the one window is captured, never the screen.
    @MainActor
    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return condition()
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    // Same sideways route into the submenu as the Milestone 2 test.
    @MainActor
    private func chooseOpacity(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let parent = app.menuItems["Opacity"]
        let item = app.menuItems[title]
        XCTAssertTrue(parent.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(parent)
        parent.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        let parentFrame = parent.frame
        parent.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: item.frame.midX - parentFrame.minX, dy: parentFrame.midY - parentFrame.minY)).hover()
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
}
