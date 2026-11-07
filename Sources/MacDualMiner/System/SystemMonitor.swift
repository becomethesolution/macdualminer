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

    @ObservationIgnored private let smc = SMCReader()
    @ObservationIgnored private let temperatures = TemperatureSensors()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var notMiningSince: Date? = Date()
    @ObservationIgnored private var thermalToken: Int32 = -1
    @ObservationIgnored private var battery: io_service_t = 0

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
    private func readSystemLoad() -> Double? {
        guard battery != 0,
              let prop = IORegistryEntryCreateCFProperty(battery, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
              let load = (prop["SystemLoad"] as? NSNumber)?.doubleValue else { return nil }
        let watts = load / 1000          // reported in mW
        return watts > 0 && watts < 1000 ? watts : nil
    }

    func start(isMining: @escaping @MainActor () -> Bool) {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample(mining: isMining())
                try? await Task.sleep(for: .seconds(2))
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

        let pstr = smc?.readFloat("PSTR").flatMap { $0 > 0 && $0 < 1000 ? Double($0) : nil }
        if let raw = readSystemLoad() ?? pstr {
            systemWatts = systemWatts.map { $0 * 0.7 + raw * 0.3 } ?? raw

            if mining {
                notMiningSince = nil
            } else {
                if notMiningSince == nil { notMiningSince = Date() }
                // Skip the first 20s after mining stops so the baseline isn't polluted by spin-down.
                if let since = notMiningSince, Date().timeIntervalSince(since) > 20 {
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
