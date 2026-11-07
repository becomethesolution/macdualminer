import Foundation
import IOKit
import IOKit.ps
import Metal

/// The power adapter as macOS sees it: what it is (e.g. "140W USB-C Power Adapter") and the wattage it
/// negotiated with the Mac. Through a USB-C hub or on a 100 W cable, a 140 W charger can come up as 79 or 94 W.
struct ChargerReading: Equatable {
    var watts: Int
    var name: String?
    /// The wattage in the adapter's name ("140W USB-C Power Adapter" → 140), if it has one.
    var ratedWatts: Int?

    /// True when the charger is delivering clearly less than it's rated for.
    var isUnderDelivering: Bool {
        guard let rated = ratedWatts else { return false }
        return watts > 0 && Double(watts) < Double(rated) * 0.9
    }

    static func read() -> ChargerReading? {
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let watts = (details["Watts"] as? NSNumber)?.intValue, watts > 0 else { return nil }
        let name = (details["Name"] as? String) ?? (details["Description"] as? String)
        return ChargerReading(watts: watts, name: name, ratedWatts: name.flatMap(ratedWatts(in:)))
    }

    /// "140W USB-C Power Adapter" → 140. nil when the name has no "<number>W".
    static func ratedWatts(in name: String) -> Int? {
        guard let range = name.range(of: #"(\d{2,3})\s?W\b"#, options: .regularExpression) else { return nil }
        return Int(name[range].filter(\.isNumber))
    }
}

/// GPU busy % and GPU memory in use, from the GPU driver's own statistics in the I/O Registry
/// (what Activity Monitor's GPU History uses). No password needed.
struct GPUUsage: Equatable {
    var busyPercent: Double?
    var memoryInUseBytes: Double?

    static func read() -> GPUUsage? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: GPUUsage?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            let busy = (stats["Device Utilization %"] as? NSNumber)?.doubleValue
            let memory = (stats["In use system memory"] as? NSNumber)?.doubleValue
            if busy != nil || memory != nil { result = GPUUsage(busyPercent: busy, memoryInUseBytes: memory); break }
        }
        return result
    }
}

/// How much memory macOS lets the GPU lock: the `iogpu.wired_limit_mb` setting if someone raised it,
/// otherwise macOS's default (Metal's recommended working set, about 75% of RAM on most Macs).
enum GPUMemoryLimit {
    /// Raised limit in MB, or nil when it's at the macOS default (0) or can't be read.
    static func customLimitMB() -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname("iogpu.wired_limit_mb", &value, &size, nil, 0) == 0 else { return nil }
        let mb = size == 4 ? Int(Int32(truncatingIfNeeded: value)) : Int(value)
        return mb > 0 ? mb : nil
    }

    /// macOS's default limit in bytes. Read once: Metal reports it when the app starts.
    static let defaultBytes: Double? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let bytes = Double(device.recommendedMaxWorkingSetSize)
        return bytes > 0 ? bytes : nil
    }()
}

/// GPU clock, active time and power without a password, from IOReport – the system library `powermetrics`
/// itself reads. It isn't a public API, so everything here is looked up at run time and simply returns nil
/// if a future macOS changes it.
final class GPUPowerReader {
    struct Reading: Equatable {
        var watts: Double?
        var activeFraction: Double?
        var averageMHz: Double?
    }

    private typealias CopyChannelsInGroup = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias MergeChannels = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Void
    private typealias CreateSubscription = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary,
                                                           UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias ChannelString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias SimpleInteger = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias StateCount = @convention(c) (CFDictionary) -> Int32
    private typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StateResidency = @convention(c) (CFDictionary, Int32) -> Int64

    private let createSamples: CreateSamples
    private let createDelta: CreateSamplesDelta
    private let group: ChannelString
    private let subgroup: ChannelString
    private let name: ChannelString
    private let unit: ChannelString
    private let integer: SimpleInteger
    private let stateCount: StateCount
    private let stateName: StateName
    private let residency: StateResidency
    private let subscription: OpaquePointer
    private let channels: CFMutableDictionary
    private let frequenciesMHz: [Double]
    private var previous: (sample: CFDictionary, time: Date)?

    init?() {
        guard let lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY) else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            guard let p = dlsym(lib, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let copyChannels = sym("IOReportCopyChannelsInGroup", CopyChannelsInGroup.self),
              let merge = sym("IOReportMergeChannels", MergeChannels.self),
              let subscribe = sym("IOReportCreateSubscription", CreateSubscription.self),
              let createSamples = sym("IOReportCreateSamples", CreateSamples.self),
              let createDelta = sym("IOReportCreateSamplesDelta", CreateSamplesDelta.self),
              let group = sym("IOReportChannelGetGroup", ChannelString.self),
              let subgroup = sym("IOReportChannelGetSubGroup", ChannelString.self),
              let name = sym("IOReportChannelGetChannelName", ChannelString.self),
              let unit = sym("IOReportChannelGetUnitLabel", ChannelString.self),
              let integer = sym("IOReportSimpleGetIntegerValue", SimpleInteger.self),
              let stateCount = sym("IOReportStateGetCount", StateCount.self),
              let stateName = sym("IOReportStateGetNameForIndex", StateName.self),
              let residency = sym("IOReportStateGetResidency", StateResidency.self),
              let energy = copyChannels("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let gpuStates = copyChannels("GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0)?.takeRetainedValue()
        else { return nil }
        merge(energy, gpuStates, nil)
        guard let wanted = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, CFDictionaryGetCount(energy), energy) else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = subscribe(nil, wanted, &subscribed, 0, nil), let subscribedChannels = subscribed?.takeRetainedValue() else { return nil }
        self.createSamples = createSamples
        self.createDelta = createDelta
        self.group = group
        self.subgroup = subgroup
        self.name = name
        self.unit = unit
        self.integer = integer
        self.stateCount = stateCount
        self.stateName = stateName
        self.residency = residency
        self.subscription = sub
        self.channels = subscribedChannels
        self.frequenciesMHz = Self.gpuFrequencyTable()
    }

    /// Reads since the previous call (the first call only primes the counters and returns nil).
    func read() -> Reading? {
        guard let now = createSamples(subscription, channels, nil)?.takeRetainedValue() else { return nil }
        let time = Date()
        defer { previous = (now, time) }
        guard let prev = previous,
              let delta = createDelta(prev.sample, now, nil)?.takeRetainedValue() else { return nil }
        let seconds = time.timeIntervalSince(prev.time)
        guard seconds > 0.2,
              let entries = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        let list = entries.map { $0 as CFDictionary }

        var reading = Reading()
        var gpuEnergyJoules: Double?
        for channel in list {
            let g = group(channel)?.takeUnretainedValue() as String? ?? ""
            let n = name(channel)?.takeUnretainedValue() as String? ?? ""
            if g == "Energy Model", n == "GPU Energy" {
                let u = unit(channel)?.takeUnretainedValue() as String? ?? ""
                let scale: Double = u.hasPrefix("nJ") ? 1e-9 : u.hasPrefix("uJ") || u.hasPrefix("µJ") ? 1e-6 : 1e-3
                gpuEnergyJoules = (gpuEnergyJoules ?? 0) + Double(integer(channel, 0)) * scale   // Ultra chips report one per die
            } else if g == "GPU Stats", n == "GPUPH", (subgroup(channel)?.takeUnretainedValue() as String?) == "GPU Performance States" {
                let count = Int(stateCount(channel))
                guard count > 0 else { continue }
                // States are OFF, then P1…Pn. The clock table can be shorter than the state list (an M5 Max
                // reports P1–P15 against 13 clocks), so each P-state is matched to its own table entry and
                // states without one only count towards busy time.
                var total = 0.0, active = 0.0, weightedMHz = 0.0, timedWithClock = 0.0
                var position = 0
                for i in 0..<count {
                    let r = Double(residency(channel, Int32(i)))
                    total += r
                    let state = stateName(channel, Int32(i))?.takeUnretainedValue() as String? ?? ""
                    guard state != "OFF", state != "IDLE", state != "DOWN" else { continue }
                    active += r
                    let tableIndex = state.hasPrefix("P") ? (Int(state.dropFirst()) ?? (position + 1)) - 1 : position
                    if tableIndex >= 0, tableIndex < frequenciesMHz.count {
                        weightedMHz += r * frequenciesMHz[tableIndex]
                        timedWithClock += r
                    }
                    position += 1
                }
                if total > 0 { reading.activeFraction = active / total }
                if timedWithClock > 0 { reading.averageMHz = weightedMHz / timedWithClock }
            }
        }
        if let joules = gpuEnergyJoules { reading.watts = joules / seconds }
        return reading
    }

    /// GPU clock speeds (MHz) in performance-state order, from the power manager's voltage table.
    /// Empty if this Mac's table can't be found or read.
    private static func gpuFrequencyTable() -> [Double] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var nameBuffer = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(service, &nameBuffer) == KERN_SUCCESS,
                  String(cString: nameBuffer) == "pmgr",
                  let data = IORegistryEntryCreateCFProperty(service, "voltage-states9" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Data else { continue }
            var freqs: [Double] = []
            data.withUnsafeBytes { raw in
                var offset = 0
                while offset + 8 <= raw.count {
                    let hz = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    freqs.append(Double(hz) / 1_000_000)
                    offset += 8
                }
            }
            return Array(freqs.dropFirst())      // entry 0 is the OFF state
        }
        return []
    }
}
