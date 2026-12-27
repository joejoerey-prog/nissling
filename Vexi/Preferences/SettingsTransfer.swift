import Foundation

// Settings export and import (Milestone 11e). Only Vexi's own preferences move.
// Memories, history and reminders are files, and the OpenRouter key is in the
// Keychain, so none of them can be in a defaults dump.
enum SettingsTransfer {
    enum TransferError: Error, Equatable {
        case notVexiFile
        case unsupportedVersion
        case damaged
    }

    static let versionKey = "vexi.export.version"
    static let dateKey = "vexi.export.date"
    static let currentVersion = 1

    // Fixed lines for the Settings screen.
    static let exportedLine = "Settings exported."
    static func confirmLine(count: Int) -> String {
        "Replace your Nissling settings with the \(count) in this file? Your memories, history, reminders and OpenRouter key aren't touched."
    }
    static func importedLine(count: Int) -> String {
        "Imported \(count) settings. Quit and reopen Nissling to apply them."
    }
    static func errorLine(_ error: TransferError) -> String {
        switch error {
        case .notVexiFile: return "That isn't a Nissling settings file."
        case .unsupportedVersion: return "That file is from a newer Nissling."
        case .damaged: return "That file is damaged."
        }
    }

    // Runtime state or machine-specific data, not settings. Literals because
    // VexiPreferences.Key is private.
    private static let deniedKeys: Set<String> = [
        "memory.folderBookmark",   // security-scoped bookmark, valid only on this Mac
        "cloud.spendMonth",        // spend counters
        "cloud.spendGBP",
        "cloud.lastReplyGBP",
        "weather.lastAttempt",     // last-attempt time
        "triage.lastRun",
        "askDaily.lastAsked",      // the day the daily question last showed (20c F3, decision D6)
        "history.archiveLastWritten",
        "safari.archive.through",  // last Safari day archived on this Mac
        "companion.position.x",    // window position, may be off-screen elsewhere
        "companion.position.y",
        "companion.lookChosen",    // first-run choice marker, per-Mac state
        "settings.tab",            // last-viewed Settings tab
        "cloud.consent",           // disclosure acceptance: the user accepts it again on this Mac
    ]

    private enum Kind { case bool, int, double, string, strings, data }

    // The only keys an import may write, with the value type VexiPreferences reads for each.
    // A new setting must be added here to travel in an export.
    private static let allowedKeys: [String: Kind] = {
        var m: [String: Kind] = [:]
        for k in ["companion.clickThrough", "companion.hidden", "companion.animationPaused", "companion.wander",
                  "tasks.enabled", "weather.enabled", "health.enabled", "triage.enabled", "triage.drafts",
                  "triage.flags", "triage.todos", "chat.personalityEnabled", "chat.cleanLanguage", "lookup.enabled", "calendar.enabled",
                  "calendar.writeEnabled", "mail.enabled", "mail.autoFetch", "files.enabled", "safari.enabled",
                  "notes.enabled", "notes.facts.enabled", "safari.archive.enabled", "memory.learning",
                  "profile.enabled", "dailyNotes.enabled", "tidy.enabled", "askDaily.enabled", "clips.enabled", "inboxTriage.enabled", "awareness.enabled",
                  "awareness.windowTitles", "awareness.screenText", "awareness.vision", "history.enabled",
                  "listen.enabled", "history.archive", "comments.enabled", "cloud.enabled",
                  "cloud.deniesTraining"] { m[k] = .bool }
        for k in ["companion.opacity", "weather.latitude", "weather.longitude", "cloud.monthlyCapGBP",
                  "cloud.messageCapGBP", "cloud.gbpPerUSD"] { m[k] = .double }
        for k in ["tasks.timeoutMinutes", "history.retentionDays", "cloud.maxCompletionTokens"] { m[k] = .int }
        for k in ["companion.name", "weather.placeName", "chat.model", "awareness.visionModel", "memory.learningModel",
                  "comments.frequency", "cloud.model", "cloud.modelName"] { m[k] = .string }
        for k in ["files.folders", "files.noise", "awareness.excludedApps", "awareness.removedBuiltInExclusions",
                  "awareness.excludedTitleWords", "awareness.excludedDomains"] { m[k] = .strings }
        m["cloud.pricing"] = .data
        return m
    }()

    // Strict on numbers: a plist 1 is not a Bool, and 1.5 is not an Int.
    private static func matches(_ value: Any, _ kind: Kind) -> Bool {
        if let n = value as? NSNumber {
            let isBool = CFGetTypeID(n) == CFBooleanGetTypeID()
            switch kind {
            case .bool: return isBool
            case .int: return !isBool && !CFNumberIsFloatType(n)
            case .double: return !isBool
            default: return false
            }
        }
        switch kind {
        case .string: return value is String
        case .strings: return value is [String]
        case .data: return value is Data
        default: return false
        }
    }

    static func isDenied(_ key: String) -> Bool {
        deniedKeys.contains(key)
            || key.localizedCaseInsensitiveContains("bookmark")
            || key.hasPrefix("NS") || key.hasPrefix("Apple") || key.hasPrefix("com.apple")
            || key == versionKey || key == dateKey
    }

    static func export(from defaults: UserDefaults, domainName: String) throws -> Data {
        var out = (defaults.persistentDomain(forName: domainName) ?? [:]).filter { !isDenied($0.key) }
        out[versionKey] = currentVersion
        out[dateKey] = Date()
        return try PropertyListSerialization.data(fromPropertyList: out, format: .xml, options: 0)
    }

    static func read(_ data: Data) throws -> [String: Any] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else { throw TransferError.damaged }
        guard let version = dict[versionKey] as? Int else { throw TransferError.notVexiFile }
        guard version == currentVersion else { throw TransferError.unsupportedVersion }
        return dict.filter { !isDenied($0.key) }
    }

    @discardableResult
    static func apply(_ settings: [String: Any], to defaults: UserDefaults) -> Int {
        var count = 0
        for (key, value) in settings {
            guard !isDenied(key), let kind = allowedKeys[key], matches(value, kind) else { continue }
            defaults.set(value, forKey: key)
            count += 1
        }
        return count
    }
}
