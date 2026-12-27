import AppKit
import CoreGraphics
import XCTest

final class VexiMilestone2UITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences"]
    private let persistedLaunch = ["--vexi-test-preferences"]

    @MainActor
    func testDragIsBoundedToVisibleScreenAndPositionPersists() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        defer { app.terminate() }

        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Companion must appear on a fresh launch")
        let visible = try visibleFrameInAccessibilityCoordinates()
        let start = panel.frame

        // Drag the body towards the top-left corner; the panel must stop at the edges.
        drag(panel, toScreenPoint: CGPoint(x: visible.minX + 10, y: visible.minY + 10))
        let topLeft = panel.frame
        XCTAssertLessThan(topLeft.minX, start.minX - 50, "Dragging must move Nissling")
        assertInside(topLeft, visible)
        XCTAssertEqual(topLeft.minX, visible.minX, accuracy: 1)
        XCTAssertEqual(topLeft.minY, visible.minY, accuracy: 1)

        // Drag towards the bottom-right corner.
        drag(panel, toScreenPoint: CGPoint(x: visible.maxX - 10, y: visible.maxY - 10))
        assertInside(panel.frame, visible)

        // Leave Vexi somewhere distinctive, then confirm it returns there after relaunch.
        drag(panel, toScreenPoint: CGPoint(x: visible.midX, y: visible.midY))
        let saved = panel.frame
        assertInside(saved, visible)
        chooseMenuItem("Quit Nissling", in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))

        app.launchArguments = persistedLaunch
        app.launch()
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10))
        let restored = app.dialogs.firstMatch.frame
        XCTAssertEqual(restored.minX, saved.minX, accuracy: 1, "Position must persist across relaunch")
        XCTAssertEqual(restored.minY, saved.minY, accuracy: 1, "Position must persist across relaunch")
    }

    @MainActor
    func testOpacityAndClickThroughPersistAndClickThroughRecovers() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        defer { app.terminate() }

        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 5))
        XCTAssertEqual(companion.value as? String, "Opacity 100%, click-through off")

        chooseMenuItem("55%", inSubmenu: "Opacity", in: app)
        waitForValue("Opacity 55%, click-through off", of: companion)

        chooseMenuItem("Click-Through", in: app)
        waitForValue("Opacity 55%, click-through on", of: companion)

        // With click-through on, dragging must not move Vexi.
        let visible = try visibleFrameInAccessibilityCoordinates()
        let before = panel.frame
        drag(panel, toScreenPoint: CGPoint(x: visible.midX, y: visible.midY))
        XCTAssertEqual(panel.frame.minX, before.minX, accuracy: 1, "Click-through must ignore drags")
        XCTAssertEqual(panel.frame.minY, before.minY, accuracy: 1, "Click-through must ignore drags")

        // Both settings survive a relaunch.
        chooseMenuItem("Quit Nissling", in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = persistedLaunch
        app.launch()
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10))
        let relaunched = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(relaunched.waitForExistence(timeout: 5))
        XCTAssertEqual(relaunched.value as? String, "Opacity 55%, click-through on")

        // Show always restores interaction, and dragging works again.
        chooseMenuItem("Show Nissling", in: app)
        waitForValue("Opacity 55%, click-through off", of: relaunched)
        XCTAssertEqual(app.dialogs.count, 1, "Show must not create duplicate panels")
        let stranded = app.dialogs.firstMatch.frame
        drag(app.dialogs.firstMatch, toScreenPoint: CGPoint(x: visible.minX + 10, y: visible.minY + 10))
        XCTAssertLessThan(app.dialogs.firstMatch.frame.minX, stranded.minX - 50,
                          "Nissling must be draggable once click-through is off")

        // The menu toggle also switches click-through back off directly.
        chooseMenuItem("Click-Through", in: app)
        waitForValue("Opacity 55%, click-through on", of: relaunched)
        chooseMenuItem("Click-Through", in: app)
        waitForValue("Opacity 55%, click-through off", of: relaunched)
    }

    // MARK: - Helpers

    // The main display's visible frame, converted to the top-left origin XCUITest uses.
    @MainActor
    private func visibleFrameInAccessibilityCoordinates() throws -> CGRect {
        let primary = try XCTUnwrap(NSScreen.screens.first, "No display available")
        let main = try XCTUnwrap(NSScreen.main, "No main display available")
        let visible = main.visibleFrame
        return CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY,
                      width: visible.width, height: visible.height)
    }

    @MainActor
    private func assertInside(_ frame: CGRect, _ visible: CGRect,
                              file: StaticString = #filePath, line: UInt = #line) {
        let tolerance: CGFloat = 1
        XCTAssertGreaterThanOrEqual(frame.minX, visible.minX - tolerance, "Left edge escaped", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minY, visible.minY - tolerance, "Top edge escaped", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxX, visible.maxX + tolerance, "Right edge escaped", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxY, visible.maxY + tolerance, "Bottom edge escaped", file: file, line: line)
    }

    // Drags from the centre of the character body so the pointer lands on the drawing.
    // Vexi only accepts mouse events once the pointer is over its silhouette, so hover
    // there first and give the pointer monitor a moment, as a person's approach would.
    @MainActor
    private func drag(_ panel: XCUIElement, toScreenPoint target: CGPoint) {
        let frame = panel.frame
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.hover()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let end = start.withOffset(CGVector(dx: target.x - frame.midX, dy: target.y - frame.midY))
        start.click(forDuration: 0.3, thenDragTo: end)
    }

    @MainActor
    private func waitForValue(_ value: String, of element: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, element.value as? String != value {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(element.value as? String, value, file: file, line: line)
    }

    @MainActor
    private func chooseMenuItem(_ title: String, inSubmenu submenu: String? = nil, in app: XCUIApplication) {
        openStatusMenu(in: app)
        let item = app.menuItems[title]
        if let submenu {
            let parent = app.menuItems[submenu]
            XCTAssertTrue(parent.waitForExistence(timeout: 3))
            waitForMenuLayout(parent)
            parent.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            waitForMenuLayout(item)
            // Move sideways into the open submenu along the parent's row, then down to the
            // item, as a person would. A diagonal jump across the main menu closes the submenu.
            let parentFrame = parent.frame
            let itemFrame = item.frame
            parent.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: itemFrame.midX - parentFrame.minX,
                dy: parentFrame.midY - parentFrame.minY
            )).hover()
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        } else {
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            waitForMenuLayout(item)
        }
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    // Copied from the Stage 1 harness: closed status menus expose zero-sized model items.
    @MainActor
    private func waitForMenuLayout(_ item: XCUIElement) {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let frame = item.frame
            if frame.width > 0 && frame.height > 0 { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let frame = item.frame
        XCTAssertTrue(frame.width > 0 && frame.height > 0, "Menu item must have a rendered frame")
    }

    // Copied from the Stage 1 harness's bounded reveal helper; keep the two in step.
    @MainActor
    private func openStatusMenu(in app: XCUIApplication) {
        let statusItem = app.statusItems["Nissling"].firstMatch
        let screen = CGDisplayBounds(CGMainDisplayID())
        let dock = XCUIApplication(bundleIdentifier: "com.apple.dock")
        let anchor = dock.descendants(matching: .other).firstMatch
        guard anchor.waitForExistence(timeout: 5) else {
            XCTFail("Cannot find the Dock container for menu-bar reveal")
            return
        }
        let deadline = Date().addingTimeInterval(5)
        var horizontalOffset: CGFloat = 300
        var revealed = false
        while Date() < deadline {
            let target = CGPoint(x: screen.minX + horizontalOffset, y: screen.minY)
            let anchorFrame = anchor.frame
            guard target.x.isFinite, target.y.isFinite,
                  !anchorFrame.isEmpty, !anchorFrame.isInfinite, !anchorFrame.isNull,
                  anchorFrame.origin.x.isFinite, anchorFrame.origin.y.isFinite,
                  anchorFrame.width.isFinite, anchorFrame.height.isFinite else {
                XCTFail("Cannot resolve a finite Dock container anchor for menu-bar reveal")
                return
            }
            anchor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: target.x - anchorFrame.minX,
                dy: target.y - anchorFrame.minY
            )).hover()
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0,
               statusItem.waitForExistence(timeout: min(0.5, remaining)) {
                revealed = true
                break
            }
            horizontalOffset = horizontalOffset == 300 ? 320 : 300
        }
        guard revealed else {
            XCTFail("Nissling status item must remain accessible after bounded reveal retries")
            return
        }
        statusItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
}
