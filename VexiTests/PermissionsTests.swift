import EventKit
import Foundation
import Testing

struct PermissionsTests {
    private let allGranted = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, PermissionStatus.granted) })

    private func row(_ permission: Permission, _ statuses: [Permission: PermissionStatus],
                     on: Set<PermissionFeature>) -> PermissionRow {
        PermissionsReport.rows(statuses: statuses, enabled: on).first { $0.permission == permission }!
    }

    @Test func testWarnsOnlyWhenGrantedAndEveryUserIsOff() {
        #expect(row(.screenRecording, allGranted, on: []).showsWarning)
        #expect(!row(.screenRecording, allGranted, on: [.vision]).showsWarning, "One user on is enough")
        var statuses = allGranted
        statuses[.screenRecording] = .notGranted
        #expect(!row(.screenRecording, statuses, on: []).showsWarning)
        statuses[.screenRecording] = .unknown
        #expect(!row(.screenRecording, statuses, on: []).showsWarning)
    }

    @Test func testListedFeaturesMatchTheSwitches() {
        let screen = row(.screenRecording, allGranted, on: [.windowTitles, .vision, .mail])
        #expect(screen.features.count == 4, "Three Nissling features plus your scripts")
        #expect(screen.inUse == ["window titles", "pictures for a vision model"])
        #expect(row(.automation, allGranted, on: [.mail]).inUse == ["mail in chat"])
        #expect(row(.microphone, allGranted, on: [.listening]).inUse == ["press to listen"])
    }

    @Test func testMissingStatusIsUnknownAndEveryPermissionHasARow() {
        let rows = PermissionsReport.rows(statuses: [:], enabled: [])
        #expect(rows.map(\.permission) == Permission.allCases)
        #expect(rows.allSatisfy { $0.status == .unknown && !$0.showsWarning })
    }

    @Test func testPaneURLs() {
        let expected: [Permission: String] = [
            .screenRecording: "Privacy_ScreenCapture", .microphone: "Privacy_Microphone",
            .speechRecognition: "Privacy_SpeechRecognition", .calendars: "Privacy_Calendars",
            .automation: "Privacy_Automation", .fullDiskAccess: "Privacy_AllFiles"]
        for r in PermissionsReport.rows(statuses: allGranted, enabled: []) {
            #expect(r.paneURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?\(expected[r.permission]!)")
        }
    }

    @Test func testCalendarStatusMapping() {
        #expect(PermissionStatus.calendar(.fullAccess) == .granted)
        #expect(PermissionStatus.calendar(.writeOnly) == .granted)
        #expect(PermissionStatus.calendar(.notDetermined) == .notAsked)
        #expect(PermissionStatus.calendar(.denied) == .notGranted)
        #expect(PermissionStatus.calendar(.restricted) == .notGranted)
    }

    @Test func testFakeReaderMatchesTheUITestScript() {
        let s = FakePermissionReader().statuses(automation: .granted, fullDiskAccess: false)
        #expect(s[.screenRecording] == .granted)
        #expect(s[.microphone] == .notAsked)
        #expect(s[.automation] == .unknown)
        #expect(s[.fullDiskAccess] == .granted)
    }

    // Review fix 12/11/2026: without the hardened runtime another process running as the
    // user could inject code into Vexi and use its permissions.
    @Test func testAppConfigurationsUseHardenedRuntime() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let project = try String(contentsOf: root.appending(path: "Vexi.xcodeproj/project.pbxproj"), encoding: .utf8)
        let appConfigurations = project.split(separator: "\n").filter { $0.contains("PRODUCT_BUNDLE_IDENTIFIER = com.joerey.vexi;") }
        #expect(appConfigurations.count == 2, "Debug and Release app configurations")
        for line in appConfigurations {
            #expect(line.contains("ENABLE_HARDENED_RUNTIME = YES;"), "Hardened runtime missing: \(line.prefix(40))")
        }
    }
}
