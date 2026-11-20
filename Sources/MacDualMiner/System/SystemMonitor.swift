import Foundation
import Observation
import IOKit
import IOKit.ps
import CoreGraphics
import notify

/// macOS thermal pressure, as `powermetrics` and the kernel report it (OSThermalPressureLevel).
/// ProcessInfo.thermalState lags behind it: during testing it said "fair" while the kernel was at Heavy
/// and holding the GPU at a quarter of its clock.
enum ThermalLevel: Int, Comparable {
    case nominal = 0, moderate, heavy, trapping, sleeping
    static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .nominal: return "Normal"
        case .moderate: return "Moderate"
        case .heavy: return "Heavy – throttling"
        case .trapping: return "Trapping – throttling hard"
        case .sleeping: return "Critical"
        }
    }
}

/// Power draw, battery, thermal pressure and user-idle time.
@MainActor
@Observable
final class SystemMonitor {
    /// Whole-Mac power in watts, smoothed. On laptops this is the battery controller's SystemLoad, which
    /// leaves out power going into the battery; desktops (and laptops without it) use the SMC's PSTR.
    /// nil if neither is readable.
    private(set) var systemWatts: Double?
    /// Typical power while *not* mining, learnt automatically. Used for "extra power over idle".
    private(set) var idleBaselineWatts: Double?
    private(set) var onBattery = false
    private(set) var thermalLevel: ThermalLevel = .nominal
    private(set) var idleSeconds: Double = 0
    /// Hottest chip sensor in °C, nil if this Mac's sensors can't be read.
    private(set) var chipTemperatureC: Double?
    /// Battery temperature in °C (laptops).
    private(set) var batteryTemperatureC: Double?
    private(set) var chipSensorCount = 0
    /// The power adapter and what it's actually delivering (nil on battery or on desktops).
    private(set) var charger: ChargerReading?
    /// Watts the battery is supplying on top of the charger, when the Mac uses more than the charger gives.
    private(set) var batteryCoveringWatts: Double?
    /// Each fan's speed in RPM (empty on fanless Macs or if unreadable).
    private(set) var fanRPMs: [Double] = []
    private(set) var gpuUsage: GPUUsage?
    private(set) var gpuPower: GPUPowerReader.Reading?
    /// How much memory macOS lets the GPU lock, and whether someone raised it with iogpu.wired_limit_mb.
    private(set) var gpuMemoryLimitBytes: Double?
    private(set) var gpuMemoryLimitIsCustom = false

    @ObservationIgnored private let smc = SMCReader()
    @ObservationIgnored private let temperatures = TemperatureSensors()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var notMiningSince: Date? = Date()
    @ObservationIgnored private var thermalToken: Int32 = -1
    @ObservationIgnored private var battery: io_service_t = 0
    @ObservationIgnored private let gpuReader = GPUPowerReader()
    @ObservationIgnored private var lowDeficitSamples = 0
    /// When a power reading last arrived, and how long the battery controller's figure has sat unchanged.
    @ObservationIgnored private var lastPowerReadingAt: Date?
    @ObservationIgnored private var lastTelemetryLoad: Double?
    @ObservationIgnored private var telemetryUnchangedSince: Date?

    var powerSensorAvailable: Bool { systemWatts != nil }

    var thermalLabel: String { thermalLevel.label }

    /// True while macOS is slowing the chip down for heat (Moderate or worse). Hashrates read now aren't
    /// what this Mac can do, so they shouldn't be learned as its benchmark.
    var isThermallyLimited: Bool { thermalLevel >= .moderate }

    init() {
        var token: Int32 = -1
        if notify_register_check("com.apple.system.thermalpressurelevel", &token) == 0 {
            thermalToken = token
        }
        battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    }

    private func readThermalLevel() -> ThermalLevel {
        if thermalToken >= 0 {
            var state: UInt64 = 0
            if notify_get_state(thermalToken, &state) == 0,
               let level = ThermalLevel(rawValue: Int(min(state, 4))) { return level }
        }
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .moderate
        case .serious: return .heavy
        case .critical: return .trapping
        @unknown default: return .nominal
        }
    }

    /// What the Mac itself is using, in watts, from the battery controller's telemetry (laptops):
    /// SystemLoad excludes power going into the battery, so charging doesn't count as mining power.
    private func readTelemetry() -> (load: Double?, powerIn: Double?) {
        guard battery != 0,
              let prop = IORegistryEntryCreateCFProperty(battery, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { return (nil, nil) }
        func watts(_ key: String) -> Double? {      // reported in mW
            guard let mw = (prop[key] as? NSNumber)?.doubleValue else { return nil }
            let w = mw / 1000
            return w > 0 && w < 1000 ? w : nil
        }
        return (watts("SystemLoad"), watts("SystemPowerIn"))
    }

    func start(isMining: @escaping @MainActor () -> Bool,
               interval: @escaping @MainActor () -> Double = { 2 }) {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample(mining: isMining())
                try? await Task.sleep(for: .seconds(interval()))
            }
        }
    }

    private func sample(mining: Bool) {
        thermalLevel = readThermalLevel()
        onBattery = Self.isOnBatteryPower()
        idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if let reading = temperatures?.read() {
            chipTemperatureC = reading.chipC.map { new in chipTemperatureC.map { $0 * 0.5 + new * 0.5 } ?? new }
            batteryTemperatureC = reading.batteryC
            chipSensorCount = reading.chipSensorCount
        }

        charger = onBattery ? nil : ChargerReading.read()
        fanRPMs = (0..<4).compactMap { i in smc?.readFloat("F\(i)Ac").flatMap { $0 >= 0 && $0 < 20_000 ? $0 : nil } }
        gpuUsage = GPUUsage.read()
        if let reading = gpuReader?.read() { gpuPower = reading }
        if let mb = GPUMemoryLimit.customLimitMB() {
            gpuMemoryLimitBytes = Double(mb) * 1_048_576
            gpuMemoryLimitIsCustom = true
        } else {
            gpuMemoryLimitBytes = GPUMemoryLimit.defaultBytes
            gpuMemoryLimitIsCustom = false
        }

        let telemetry = readTelemetry()
        // Smoothed, and only cleared after a few low readings in a row, so the row doesn't flicker.
        if !onBattery, let load = telemetry.load, let powerIn = telemetry.powerIn, load > powerIn + 2 {
            let deficit = load - powerIn
            batteryCoveringWatts = batteryCoveringWatts.map { $0 * 0.7 + deficit * 0.3 } ?? deficit
            lowDeficitSamples = 0
        } else if batteryCoveringWatts != nil {
            lowDeficitSamples += 1
            if lowDeficitSamples >= 3 || onBattery { batteryCoveringWatts = nil; lowDeficitSamples = 0 }
        }
        let pstr = smc?.readFloat("PSTR").flatMap { $0 > 0 && $0 < 1000 ? Double($0) : nil }
        // The battery controller sometimes stops refreshing PowerTelemetryData (0.5.5 showed 150 W for minutes
        // after the miners had stopped). A SystemLoad that hasn't moved at all for 20 s is treated as stale and
        // the SMC's PSTR is used instead; with no fresh reading from either for 10 s the figure is dropped
        // rather than left frozen.
        var load = telemetry.load
        if let l = load {
            if let last = lastTelemetryLoad, abs(last - l) < 0.001 {
                if telemetryUnchangedSince == nil { telemetryUnchangedSince = Date() }
            } else {
                telemetryUnchangedSince = nil
            }
            lastTelemetryLoad = l
            if let since = telemetryUnchangedSince, Date().timeIntervalSince(since) > 20 { load = nil }
        } else {
            lastTelemetryLoad = nil
            telemetryUnchangedSince = nil
        }
        if load == nil && pstr == nil, let at = lastPowerReadingAt, Date().timeIntervalSince(at) > 10 {
            systemWatts = nil
        }
        if let raw = load ?? pstr {
            lastPowerReadingAt = Date()
            systemWatts = systemWatts.map { $0 * 0.7 + raw * 0.3 } ?? raw

            if mining {
                notMiningSince = nil
            } else {
                if notMiningSince == nil { notMiningSince = Date() }
                // Skip the first 60 s after mining stops so the baseline isn't polluted by spin-down (the battery
                // controller's system-load reading trails the real draw by up to ~30 s), and don't learn while
                // the battery is supplying part of the power.
                if let since = notMiningSince, Date().timeIntervalSince(since) > 60, batteryCoveringWatts == nil {
                    idleBaselineWatts = idleBaselineWatts.map { $0 * 0.95 + raw * 0.05 } ?? raw
                }
            }
        }
    }

    nonisolated static func isOnBatteryPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPMBatteryPowerKey
    }
}
