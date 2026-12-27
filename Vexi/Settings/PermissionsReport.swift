import AVFoundation
import CoreGraphics
import EventKit
import Foundation
import Speech

// Milestone 11b: what macOS lets Vexi do, and which Vexi features use it. Reading a status
// never asks; Vexi can't revoke a permission, only point at the System Settings pane.
enum Permission: CaseIterable, Sendable {
    case screenRecording, microphone, speechRecognition, calendars, automation, fullDiskAccess

    var name: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .microphone: "Microphone"
        case .speechRecognition: "Speech Recognition"
        case .calendars: "Calendars"
        case .automation: "Automation"
        case .fullDiskAccess: "Full Disk Access"
        }
    }

    // A task is a script running with Vexi's permissions, so any of them may be used.
    var features: [PermissionFeature] {
        base + [.tasks]
    }

    private var base: [PermissionFeature] {
        switch self {
        case .screenRecording: [.windowTitles, .screenText, .vision]
        case .microphone, .speechRecognition: [.listening]
        case .calendars: [.calendar]
        case .automation: [.excludedWebsites, .mail]
        case .fullDiskAccess: [.fileHelp, .mail, .notes]
        }
    }

    private var pane: String {
        switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        case .speechRecognition: "Privacy_SpeechRecognition"
        case .calendars: "Privacy_Calendars"
        case .automation: "Privacy_Automation"
        case .fullDiskAccess: "Privacy_AllFiles"
        }
    }

    var paneURL: URL { URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")! }
}

// The switches that make Vexi use a permission.
enum PermissionFeature: Hashable, Sendable {
    case windowTitles, screenText, vision, listening, calendar, mail, excludedWebsites, fileHelp, tasks, notes

    var name: String {
        switch self {
        case .windowTitles: "window titles"
        case .screenText: "reading text on screen"
        case .vision: "pictures for a vision model"
        case .listening: "press to listen"
        case .calendar: "calendar in chat"
        case .mail: "mail in chat"
        case .excludedWebsites: "excluded websites"
        case .fileHelp: "file and app help"
        case .tasks: "your scripts"
        case .notes: "Apple Notes search"
        }
    }
}

enum PermissionStatus: Equatable, Sendable {
    case granted, notGranted, notAsked, unknown

    var label: String {
        switch self {
        case .granted: "Granted"
        case .notGranted: "Not granted"
        case .notAsked: "Not asked yet"
        case .unknown: "Unknown"
        }
    }

    // macOS 14 and later: full and write-only both count as granted.
    static func calendar(_ status: EKAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .fullAccess, .writeOnly: .granted
        case .notDetermined: .notAsked
        default: .notGranted
        }
    }

    static func capture(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .notGranted
        }
    }

    static func speech(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .notGranted
        }
    }
}

struct PermissionRow: Equatable, Sendable {
    let permission: Permission
    let status: PermissionStatus
    let features: [String]       // every Vexi feature that uses it
    let inUse: [String]          // the ones switched on now
    // Granted, but every feature that uses it is off.
    let showsWarning: Bool

    var name: String { permission.name }
    var paneURL: URL { permission.paneURL }
}

enum PermissionsReport {
    static let unusedWarning = "Granted but nothing in Nissling uses it now. You can turn it off in System Settings."

    static func rows(statuses: [Permission: PermissionStatus], enabled: Set<PermissionFeature>) -> [PermissionRow] {
        Permission.allCases.map { permission in
            let status = statuses[permission] ?? .unknown
            let inUse = permission.features.filter(enabled.contains).map(\.name)
            return PermissionRow(permission: permission, status: status, features: permission.features.map(\.name),
                                 inUse: inUse, showsWarning: status == .granted && inUse.isEmpty)
        }
    }
}

// Reads the statuses without ever prompting. Automation and Full Disk Access come from
// Vexi's own checks, passed in; the fake ignores them so tests never see real permissions.
protocol PermissionReader: Sendable {
    func statuses(automation: PermissionStatus, fullDiskAccess: Bool) -> [Permission: PermissionStatus]
}

struct SystemPermissionReader: PermissionReader {
    func statuses(automation: PermissionStatus, fullDiskAccess: Bool) -> [Permission: PermissionStatus] {
        [.screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .notGranted,
         .microphone: .capture(AVCaptureDevice.authorizationStatus(for: .audio)),
         .speechRecognition: .speech(SFSpeechRecognizer.authorizationStatus()),
         .calendars: .calendar(EKEventStore.authorizationStatus(for: .event)),
         .automation: automation,
         .fullDiskAccess: fullDiskAccess ? .granted : .notGranted]
    }
}

struct FakePermissionReader: PermissionReader {
    static let launchArgument = "--vexi-fake-permissions"

    func statuses(automation: PermissionStatus, fullDiskAccess: Bool) -> [Permission: PermissionStatus] {
        [.screenRecording: .granted, .microphone: .notAsked, .speechRecognition: .notAsked,
         .calendars: .granted, .automation: .unknown, .fullDiskAccess: .granted]
    }
}
