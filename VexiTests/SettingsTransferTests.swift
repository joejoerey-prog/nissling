import Foundation
import Testing

final class SettingsTransferTests {
    private var names: [String] = []

    private func suite() -> (UserDefaults, String) {
        let name = "com.joerey.vexi.tests.transfer.\(UUID().uuidString)"
        names.append(name)
        return (UserDefaults(suiteName: name)!, name)
    }

    deinit {
        for n in names { UserDefaults().removePersistentDomain(forName: n) }
        names = []
    }

    private func plist(_ d: [String: Any]) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
    }

    @Test func testExportKeepsSettingsAndMarker() throws {
        let (d, name) = suite()
        d.set(0.55, forKey: "companion.opacity")
        d.set(true, forKey: "cloud.enabled")
        let dict = try SettingsTransfer.read(SettingsTransfer.export(from: d, domainName: name))
        #expect((dict["companion.opacity"] as? Double) == 0.55)
        #expect((dict["cloud.enabled"] as? Bool) == true)
        let raw = try PropertyListSerialization.propertyList(
            from: SettingsTransfer.export(from: d, domainName: name), options: [], format: nil) as? [String: Any]
        #expect((raw?["vexi.export.version"] as? Int) == 1)
        #expect((raw?["vexi.export.date"]) != nil)
    }

    @Test func testExportDropsDeniedKeys() throws {
        let (d, name) = suite()
        d.set(1.0, forKey: "companion.opacity")
        for k in ["memory.folderBookmark", "other.myBookmark", "cloud.spendMonth", "cloud.spendGBP",
                  "cloud.lastReplyGBP", "weather.lastAttempt", "triage.lastRun", "history.archiveLastWritten",
                  "companion.position.x", "settings.tab", "NSWindow Frame", "AppleLanguages", "com.apple.x"] {
            d.set("x", forKey: k)
        }
        let raw = try PropertyListSerialization.propertyList(
            from: SettingsTransfer.export(from: d, domainName: name), options: [], format: nil) as! [String: Any]
        #expect(Set(raw.keys) == ["companion.opacity", "vexi.export.version", "vexi.export.date"])
    }

    @Test func testTriageActionSwitchesAreOffByDefaultAndTravelWithSettings() throws {
        let (a, an) = suite()
        let (b, _) = suite()
        #expect(!VexiPreferences(defaults: a).isTriageDraftsEnabled)
        #expect(!VexiPreferences(defaults: a).isTriageFlagsEnabled)
        #expect(!VexiPreferences(defaults: a).isTriageTodosEnabled)
        for key in ["triage.drafts", "triage.flags", "triage.todos"] {
            #expect(!SettingsTransfer.isDenied(key), "\(key) is a setting, like triage.enabled")
            a.set(true, forKey: key)
        }
        _ = SettingsTransfer.apply(try SettingsTransfer.read(SettingsTransfer.export(from: a, domainName: an)), to: b)
        #expect(VexiPreferences(defaults: b).isTriageDraftsEnabled)
        #expect(VexiPreferences(defaults: b).isTriageFlagsEnabled)
        #expect(VexiPreferences(defaults: b).isTriageTodosEnabled)
    }

    @Test func testRoundTrip() throws {
        let (a, an) = suite()
        let (b, _) = suite()
        a.set(0.4, forKey: "companion.opacity")
        a.set("Leeds", forKey: "weather.placeName")
        a.set(["Mail", "Notes"], forKey: "awareness.excludedApps")
        let n = SettingsTransfer.apply(try SettingsTransfer.read(SettingsTransfer.export(from: a, domainName: an)), to: b)
        #expect(n == 3)
        #expect(b.double(forKey: "companion.opacity") == 0.4)
        #expect(b.string(forKey: "weather.placeName") == "Leeds")
        #expect(b.stringArray(forKey: "awareness.excludedApps") == ["Mail", "Notes"])
    }

    @Test func testRejectsPlistWithoutMarker() {
        #expect { try SettingsTransfer.read(plist(["a": 1])) } throws: { ($0 as? SettingsTransfer.TransferError) == .notVexiFile }
    }

    @Test func testRejectsNewerVersion() {
        #expect { try SettingsTransfer.read(plist(["vexi.export.version": 2])) } throws: { ($0 as? SettingsTransfer.TransferError) == .unsupportedVersion }
    }

    @Test func testRejectsGarbage() {
        #expect { try SettingsTransfer.read(Data("not a plist".utf8)) } throws: { ($0 as? SettingsTransfer.TransferError) == .damaged }
        #expect(throws: (any Error).self) { try SettingsTransfer.read(try! PropertyListSerialization.data(
            fromPropertyList: [1, 2], format: .xml, options: 0)) }
    }

    @Test func testImportSkipsDeniedKeys() throws {
        let (d, _) = suite()
        let file = plist(["vexi.export.version": 1, "memory.folderBookmark": Data([1]),
                          "cloud.spendGBP": 9.0, "AppleLanguages": ["fr"], "companion.opacity": 0.7])
        let settings = try SettingsTransfer.read(file)
        #expect(SettingsTransfer.apply(settings, to: d) == 1)
        #expect(d.object(forKey: "memory.folderBookmark") == nil)
        #expect(d.object(forKey: "cloud.spendGBP") == nil)
        #expect(d.double(forKey: "companion.opacity") == 0.7)
    }

    @Test func testImportDropsUnknownWrongTypeAndConsentKeys() throws {
        let (d, _) = suite()
        let file = plist(["vexi.export.version": 1,
                          "evil.unknown": true,            // not a Vexi key
                          "awareness.screenText": 1,       // Bool key, Int value
                          "tasks.timeoutMinutes": 2.5,     // Int key, Double value
                          "weather.placeName": ["x"],      // String key, array value
                          "cloud.consent": true,           // consent is never imported
                          "cloud.enabled": true])
        let settings = try SettingsTransfer.read(file)
        #expect(SettingsTransfer.apply(settings, to: d) == 1)
        #expect(d.object(forKey: "evil.unknown") == nil)
        #expect(d.object(forKey: "awareness.screenText") == nil)
        #expect(d.object(forKey: "tasks.timeoutMinutes") == nil)
        #expect(d.object(forKey: "weather.placeName") == nil)
        #expect(d.object(forKey: "cloud.consent") == nil)
        #expect((d.object(forKey: "cloud.enabled") as? Bool) == true)
        #expect(!VexiPreferences(defaults: d).hasCloudConsent)
    }

    @Test func testKnownTypesRoundTrip() throws {
        let (a, an) = suite()
        let (b, _) = suite()
        a.set(true, forKey: "mail.enabled")
        a.set(30, forKey: "history.retentionDays")
        a.set("qwen2.5:3b", forKey: "chat.model")
        a.set(Data([1, 2]), forKey: "cloud.pricing")
        a.set(true, forKey: "cloud.consent")
        let n = SettingsTransfer.apply(try SettingsTransfer.read(SettingsTransfer.export(from: a, domainName: an)), to: b)
        #expect(n == 4)
        #expect((b.object(forKey: "mail.enabled") as? Bool) == true)
        #expect((b.object(forKey: "history.retentionDays") as? Int) == 30)
        #expect(b.string(forKey: "chat.model") == "qwen2.5:3b")
        #expect(b.data(forKey: "cloud.pricing") == Data([1, 2]))
        #expect(b.object(forKey: "cloud.consent") == nil)
    }
}
