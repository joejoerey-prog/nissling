import Dispatch
import Foundation
import IOKit.ps

// Milestone 11d: Mac health jabs. Pure rules and fixed lines first, then the readers
// (public APIs only) and a monitor that polls once a minute while the switch is on.
// No history kept, nothing saved, nothing sent to a model.

enum HealthKind: CaseIterable {
    case cpu, disk, battery, memory, heat
}

struct HealthReading {
    var cpuBusy: Double?            // 0...1 over the last interval
    var freeDiskBytes: Int64?
    var batteryPercent: Int?
    var isCharging: Bool?
    var memoryCritical: Bool
    var thermal: ProcessInfo.ThermalState
}

// Thresholds from the scope. One check per minute, so 5 high checks is 5 minutes.
struct HealthRules {
    static let cpuLimit = 0.85
    static let cpuChecksNeeded = 5
    static let diskLimit: Int64 = 10_000_000_000
    static let batteryLimit = 15
    static let repeatGap: TimeInterval = 3600

    private var cpuHighRun = 0
    private var lastFired: [HealthKind: Date] = [:]

    mutating func check(_ reading: HealthReading, now: Date) -> [HealthKind] {
        if let busy = reading.cpuBusy, busy > Self.cpuLimit { cpuHighRun += 1 } else { cpuHighRun = 0 }
        var due: [HealthKind] = []
        if cpuHighRun >= Self.cpuChecksNeeded { due.append(.cpu) }
        if let free = reading.freeDiskBytes, free < Self.diskLimit { due.append(.disk) }
        if let percent = reading.batteryPercent, percent < Self.batteryLimit, reading.isCharging == false {
            due.append(.battery)
        }
        if reading.memoryCritical { due.append(.memory) }
        if reading.thermal == .serious || reading.thermal == .critical { due.append(.heat) }
        return due.filter { kind in
            if let last = lastFired[kind], now.timeIntervalSince(last) < Self.repeatGap { return false }
            lastFired[kind] = now
            return true
        }
    }
}

// A true fact, plus a short rude jab with personality on. Never about the user's health,
// looks or identity. No number is made up: a missing reading gives no line.
enum HealthLines {
    static func line(_ kind: HealthKind, reading: HealthReading, personality: Bool) -> String? {
        let fact: String
        let jab: String
        switch kind {
        case .cpu:
            guard reading.cpuBusy != nil else { return nil }
            fact = "Your CPU has been flat out for 5 minutes."
            jab = "What the hell are you running?"
        case .disk:
            guard let free = reading.freeDiskBytes else { return nil }
            fact = "Only \(free / 1_000_000_000) GB left on your disk."
            jab = "Hoarding again?"
        case .battery:
            guard let percent = reading.batteryPercent else { return nil }
            fact = "Battery is at \(percent)% and not charging."
            jab = "Plug the thing in."
        case .memory:
            guard reading.memoryCritical else { return nil }
            fact = "Memory pressure is critical."
            jab = "Close some of those tabs, you animal."
        case .heat:
            guard reading.thermal == .serious || reading.thermal == .critical else { return nil }
            fact = "Your Mac is running hot."
            jab = "Whatever you are doing, it is cooking the thing."
        }
        return personality ? "\(fact) \(jab)" : fact
    }
}

@MainActor
protocol HealthSource {
    func read() -> HealthReading
}

// UI tests: 5 GB free, everything else calm, so the disk line fires on the first check.
@MainActor
struct FakeHealthSource: HealthSource {
    static let launchArgument = "--vexi-fake-health"
    func read() -> HealthReading {
        HealthReading(cpuBusy: nil, freeDiskBytes: 5_000_000_000, batteryPercent: nil, isCharging: nil,
                      memoryCritical: false, thermal: .nominal)
    }
}

@MainActor
final class SystemHealthSource: HealthSource {
    private var previousTicks: [UInt32]?
    private var memoryCritical = false
    private let pressureSource = DispatchSource.makeMemoryPressureSource(
        eventMask: [.warning, .critical, .normal], queue: .main)

    init() {
        pressureSource.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.memoryCritical = self.pressureSource.data.contains(.critical)
            }
        }
        pressureSource.resume()
    }

    deinit { pressureSource.cancel() }

    func read() -> HealthReading {
        let battery = Self.battery()
        return HealthReading(cpuBusy: cpuBusy(), freeDiskBytes: Self.freeDisk(),
                             batteryPercent: battery?.percent, isCharging: battery?.charging,
                             memoryCritical: memoryCritical, thermal: ProcessInfo.processInfo.thermalState)
    }

    // Busy share between two reads of the CPU tick counters; nil on the first read.
    private func cpuBusy() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { previousTicks = ticks }
        guard let before = previousTicks else { return nil }
        // Order: user, system, idle, nice. Unsigned wrap-around is fine with &-.
        let delta = zip(ticks, before).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return (total - delta[2]) / total
    }

    private static func freeDisk() -> Int64? {
        let values = try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // nil on a Mac without a battery.
    private static func battery() -> (percent: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = (description[kIOPSIsChargingKey] as? Bool) ?? onAC
            return (current * 100 / max, charging)
        }
        return nil
    }
}

@MainActor
final class MacHealthMonitor {
    var onWarning: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?

    private let preferences: VexiPreferences
    private let source: any HealthSource
    private let interval: Duration
    private var rules = HealthRules()
    private var task: Task<Void, Never>?

    init(preferences: VexiPreferences, source: any HealthSource, interval: Duration = .seconds(60)) {
        self.preferences = preferences
        self.source = source
        self.interval = interval
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self, interval] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func tick() {
        guard preferences.isHealthEnabled else { return }
        let reading = source.read()
        for kind in rules.check(reading, now: Date()) {
            guard let line = HealthLines.line(kind, reading: reading, personality: preferences.isPersonalityEnabled)
            else { continue }
            onDiagnostic?("Health: \(kind) warning")
            onWarning?(line)
        }
    }
}
