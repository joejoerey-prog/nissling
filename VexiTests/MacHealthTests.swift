import Foundation
import Testing

// Milestone 11d, Mac health: the pure rules, the fixed lines and the monitor's switch.
// No test reads real hardware.
struct MacHealthTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(cpu: Double? = 0.1, disk: Int64? = 100_000_000_000, battery: Int? = 80,
                         charging: Bool? = false, memory: Bool = false,
                         thermal: ProcessInfo.ThermalState = .nominal) -> HealthReading {
        HealthReading(cpuBusy: cpu, freeDiskBytes: disk, batteryPercent: battery, isCharging: charging,
                      memoryCritical: memory, thermal: thermal)
    }

    @Test func testDiskThreshold() {
        var rules = HealthRules()
        #expect(rules.check(reading(disk: 10_000_000_000), now: start) == [])
        #expect(rules.check(reading(disk: 9_999_999_999), now: start) == [.disk])
    }

    @Test func testBatteryThresholdAndCharging() {
        var rules = HealthRules()
        #expect(rules.check(reading(battery: 15), now: start) == [])
        #expect(rules.check(reading(battery: 14, charging: true), now: start) == [])
        #expect(rules.check(reading(battery: 14, charging: false), now: start) == [.battery])
    }

    @Test func testMemoryAndHeat() {
        var rules = HealthRules()
        #expect(rules.check(reading(thermal: .fair), now: start) == [])
        #expect(rules.check(reading(memory: true, thermal: .serious), now: start) == [.memory, .heat])
        var other = HealthRules()
        #expect(other.check(reading(thermal: .critical), now: start) == [.heat])
    }

    @Test func testCPUNeedsFiveInARowAndResets() {
        var rules = HealthRules()
        for minute in 0..<4 {
            #expect(rules.check(reading(cpu: 0.9), now: start.addingTimeInterval(Double(minute) * 60)) == [])
        }
        #expect(rules.check(reading(cpu: 0.85), now: start.addingTimeInterval(240)) == [], "0.85 is not above")
        for minute in 5..<9 {
            #expect(rules.check(reading(cpu: 0.9), now: start.addingTimeInterval(Double(minute) * 60)) == [])
        }
        #expect(rules.check(reading(cpu: 0.9), now: start.addingTimeInterval(540)) == [.cpu])
    }

    @Test func testOncePerKindPerHour() {
        var rules = HealthRules()
        let low = reading(disk: 1_000_000_000)
        #expect(rules.check(low, now: start) == [.disk])
        #expect(rules.check(low, now: start.addingTimeInterval(59 * 60)) == [])
        #expect(rules.check(low, now: start.addingTimeInterval(61 * 60)) == [.disk])
    }

    @Test func testNilReadingsNeverFireOrMakeLines() {
        var rules = HealthRules()
        let empty = reading(cpu: nil, disk: nil, battery: nil, charging: nil)
        #expect(rules.check(empty, now: start) == [])
    }

    @Test(arguments: HealthKind.allCases)
    func testNilReadingsMakeNoLine(kind: HealthKind) {
        let empty = reading(cpu: nil, disk: nil, battery: nil, charging: nil)
        #expect(HealthLines.line(kind, reading: empty, personality: true) == nil)
    }

    @Test func testLinesUseTheRealRoundedNumber() {
        let disk = HealthLines.line(.disk, reading: reading(disk: 7_900_000_000), personality: false)
        #expect(disk == "Only 7 GB left on your disk.")
        let battery = HealthLines.line(.battery, reading: reading(battery: 12), personality: false)
        #expect(battery == "Battery is at 12% and not charging.")
    }

    @Test func testPersonalityAddsAJab() {
        let low = reading(disk: 7_000_000_000)
        let plain = HealthLines.line(.disk, reading: low, personality: false)!
        let rude = HealthLines.line(.disk, reading: low, personality: true)!
        #expect(rude.hasPrefix(plain))
        #expect(rude.count > plain.count)
    }

    private struct StubSource: HealthSource {
        func read() -> HealthReading { FakeHealthSource().read() }
    }

    @MainActor
    @Test func testMonitorStaysQuietWhileOffThenWarnsWhenOn() async throws {
        let suite = "com.joerey.vexi.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = VexiPreferences(defaults: defaults)
        let monitor = MacHealthMonitor(preferences: preferences, source: StubSource(), interval: .milliseconds(20))
        var lines: [String] = []
        var notes: [String] = []
        monitor.onWarning = { lines.append($0) }
        monitor.onDiagnostic = { notes.append($0) }
        monitor.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(lines.isEmpty, "off by default")
        preferences.isHealthEnabled = true
        try await Task.sleep(for: .milliseconds(150))
        monitor.stop()
        #expect(lines.count == 1, "once per hour")
        #expect(lines[0].contains("5 GB"))
        #expect(notes == ["Health: disk warning"])
    }
}
