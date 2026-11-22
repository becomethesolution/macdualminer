import Foundation

/// What MacDualMiner does when macOS reports heavy thermal pressure.
///
/// Up to 0.5.10 it simply paused all mining after 20 s of Heavy and resumed after 3 minutes below it. On a
/// hot MacBook that meant about a minute of mining, then three minutes idle, over and over, and almost no
/// shares. Now it eases off first: after 20 s of Heavy the GPU drops to 80 % of its power level, then
/// another 20 % for every further minute of Heavy, down to 40 %. Only if the Mac is still at Heavy at 40 %
/// (or nothing on the GPU can be eased, e.g. CPU-only mining) does it pause. Once pressure has been below
/// Heavy for 3 minutes it resumes, then steps back up 20 % every 3 minutes.
struct ThermalGovernor: Equatable {
    static let heavyBeforeActing: TimeInterval = 20
    static let heavyBetweenSteps: TimeInterval = 60
    static let coolBeforeStepUp: TimeInterval = 180
    static let step = 0.2
    static let minimumScale = 0.4

    /// Multiplier on the GPU power level (1 = as set by the user).
    private(set) var scale = 1.0
    private(set) var paused = false
    private var heavySince: Date?
    private var coolSince: Date?
    private var lastChange: Date?

    enum Event: Equatable {
        case eased(percent: Int)
        case paused
        case resumed(percent: Int)
        case raised(percent: Int)
    }

    var isEasedOrPaused: Bool { paused || scale < 0.999 }

    /// Back to normal (rule switched off, or mining stopped).
    mutating func reset() { self = ThermalGovernor() }

    /// Call once per check (every few seconds). `canEaseGPU`: a duty-cycled GPU miner is running.
    mutating func update(now: Date, heavy: Bool, canEaseGPU: Bool) -> Event? {
        if heavy {
            coolSince = nil
            if heavySince == nil { heavySince = now }
            guard !paused, now.timeIntervalSince(heavySince!) >= Self.heavyBeforeActing else { return nil }
            let sinceChange = lastChange.map { now.timeIntervalSince($0) } ?? .infinity
            // Wait a minute after each step to see whether it helped.
            if scale < 0.999 && sinceChange < Self.heavyBetweenSteps { return nil }
            if canEaseGPU && scale > Self.minimumScale + 0.001 {
                scale = max(Self.minimumScale, scale - Self.step)
                lastChange = now
                return .eased(percent: percent)
            }
            paused = true
            lastChange = now
            return .paused
        }

        heavySince = nil
        guard isEasedOrPaused else { coolSince = nil; return nil }
        if coolSince == nil { coolSince = now }
        guard now.timeIntervalSince(coolSince!) >= Self.coolBeforeStepUp else { return nil }
        coolSince = now          // the next step up needs another full cool period
        lastChange = now
        if paused {
            paused = false
            return .resumed(percent: percent)
        }
        scale = min(1, scale + Self.step)
        return .raised(percent: percent)
    }

    var percent: Int { Int((scale * 100).rounded()) }
}

/// Wording for the Dashboard warning shown when the charger can't keep up with mining.
enum ChargerWarningText {
    /// Below this the battery is only topping up a brief spike.
    static let minimumWatts = 5.0

    static func message(chargerWatts: Int?, coveringWatts: Double) -> String {
        let covering = Int(coveringWatts.rounded())
        guard let charger = chargerWatts, charger > 0 else {
            return "The Mac is using about \(covering) W more than the charger supplies, so the battery is draining while you mine. Plug the full-power charger straight into the Mac, not through a hub."
        }
        return "Your charger is giving \(charger) W, but the Mac is drawing about \(charger + covering) W while mining, so the battery covers the other \(covering) W and slowly drains. Plug the full-power charger straight into the Mac, not through a hub."
    }
}
