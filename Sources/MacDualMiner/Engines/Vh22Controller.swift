import Foundation
import Observation

/// CPU mining: Verus (VRSC, VerusHash 2.2 / 2.3) through the Walled Garden Hasher's engine
/// (github.com/aelder/walled-garden-hasher, GPL-3.0-or-later), a VerusHash implementation written for Apple
/// silicon. That project's own program is a full-screen terminal interface, so the app runs the engine and its
/// pool client through MacDualMiner's command-line front end (scripts/verus-vh22-headless.cpp), which prints:
///
///     pool na.luckpool.net:3956, 14 threads, 96 lanes
///     pool: connecting to na.luckpool.net
///     pool: authorized, waiting for work
///     pool: mining
///     speed: 61.23 MH/s | VerusHash 2.3 | shares accepted 12 rejected 0 stale 0 | difficulty 524288   ← every 5 s
///     pool: connection lost, retrying
///     pool error: pool rejected this address: Invalid address
@MainActor
@Observable
final class Vh22Controller: MiningEngine {
    let kind = EngineKind.vh22
    let process = MinerProcess(name: "vh22 (CPU · VerusHash)")
    private(set) var job: MiningJob?
    private(set) var activeSignature: String?
    private(set) var acceptedShares = 0
    private(set) var rejectedShares = 0
    private(set) var phase = "Idle"
    private(set) var meter = HashrateMeter()

    init() {
        process.onLine = { [weak self] line in self?.parse(line) }
    }

    var isMining: Bool { process.isRunning }
    var statusText: String { process.isRunning ? phase : process.state.label }
    var displayHashrate: Double? { meter.latest }

    func hashrate(for device: Device) -> Double {
        guard device == .cpu, isMining else { return 0 }
        return meter.effective
    }

    func start(job: MiningJob, settings: MinerSettings, hardware: HardwareInfo) {
        stop()
        self.job = job
        activeSignature = job.signature + "|" + settings.cpuTuningSignature
        phase = "Connecting to pool…"
        process.start(
            executable: AppPaths.vh22Executable,
            arguments: Self.arguments(for: job, threads: settings.cpuThreads(totalCores: hardware.totalCores)),
            workingDirectory: AppPaths.cacheDirectory
        )
    }

    /// The front end takes the host and port separately; a pool address is "host:port", with or without a scheme.
    nonisolated static func arguments(for job: MiningJob, threads: Int) -> [String] {
        var address = job.poolAddress
        if let scheme = address.range(of: "://") { address = String(address[scheme.upperBound...]) }
        var host = address, port = "3956"
        if let colon = address.lastIndex(of: ":") {
            host = String(address[..<colon])
            port = String(address[address.index(after: colon)...])
        }
        return ["--host", host, "--port", port, "--user", job.login, "--pass", "x",
                "--threads", String(max(1, threads))]
    }

    func stop() {
        process.stop()
        job = nil
        activeSignature = nil
        acceptedShares = 0; rejectedShares = 0
        meter.reset()
        phase = "Idle"
    }

    func parse(_ line: String) {
        if let m = HashUnit.firstMatch(#"^speed:\s*([0-9.]+)\s*([kMGT]?)H/s\b.*shares accepted\s*(\d+)\s*rejected\s*(\d+)\s*stale\s*(\d+)"#, in: line) {
            acceptedShares = Int(m[3]) ?? acceptedShares
            // A stale share (the block changed while it was on its way) isn't paid either.
            rejectedShares = (Int(m[4]) ?? 0) + (Int(m[5]) ?? 0)
            guard let hs = HashUnit.value(m[1], unit: m[2]) else { return }
            if hs > 0 {
                meter.record(hs)
                phase = "Mining"
            } else if meter.latest != nil {
                meter.record(0)   // was mining, now waiting on the pool: show that rather than the last good rate
            }
            return
        }
        if line.hasPrefix("pool error: ") {
            let reason = String(line.dropFirst("pool error: ".count))
            if reason.hasPrefix("pool rejected this address") {
                phase = "Pool rejected the login – check your VRSC address (R… or i…)"
            } else {
                phase = "Can't reach the pool – \(reason)"
            }
        } else if line == "pool: mining" {
            if phase != "Mining" { phase = "Got work – starting to hash" }
        } else if line.hasPrefix("pool: authorized") || line.hasPrefix("pool: job received") {
            phase = "Logged in – waiting for work"
        } else if line.hasPrefix("pool: ") && line.hasSuffix(", retrying") {
            phase = "Disconnected from pool – reconnecting"
        } else if line.hasPrefix("pool: ") {
            phase = "Connecting to pool…"
        } else if line.hasPrefix("error: ") {
            phase = "Stopped – \(line.dropFirst("error: ".count))"
        }
    }
}
