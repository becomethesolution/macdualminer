import Foundation
import Observation

/// CPU mining: Verus (VRSC, VerusHash 2.2 / 2.3) through ccminer, Monkins1010's Verus CPU miner (ARM branch,
/// NEON), built from a pinned commit with scripts/verus-macos.patch. Its API is turned off (-b 0), so stats
/// are parsed from its log lines:
///
///     [2026-12-22 15:33:51] Starting on stratum+tcp://na.luckpool.net:3956
///     [2026-12-22 15:33:52] verus block 4373114, diff 3416.502
///     [2026-12-22 15:33:56] CPU T3: Verus Hashing. (null), 1.21 MH/s      ← one line per thread, every few seconds
///     [2026-12-22 15:33:56] GPU #0: (null), 1.21 MH/s                     ← the same line when only one thread runs
///     [2026-12-22 15:34:10] accepted: 4/5 (80.00%), 9.73 MH/s (yes!)
///     [2026-12-22 15:34:10] reject reason: low difficulty share
///     [2026-12-22 15:35:00] Stratum authentication failed (Invalid address)
@MainActor
@Observable
final class VerusController: MiningEngine {
    let kind = EngineKind.verus
    let process = MinerProcess(name: "ccminer (CPU · VerusHash)")
    private(set) var job: MiningJob?
    private(set) var activeSignature: String?
    private(set) var acceptedShares = 0
    private(set) var rejectedShares = 0
    private(set) var phase = "Idle"
    private(set) var meter = HashrateMeter()
    /// Latest rate per miner thread; their sum is only recorded once every thread has reported.
    private var threadRates: [Int: Double] = [:]
    var expectedThreads = 1   // set by start(); settable so tests can check the per-thread sum
    /// When the first per-thread rate line arrived. ccminer limits how often a thread prints its rate, and one
    /// thread's line can stay away for minutes (seen on an M5 Max: T5 for two minutes). The total on ccminer's
    /// own share lines counts every thread that has finished its first pass, so once this long has passed
    /// without all the per-thread lines, that total is used instead of waiting.
    private var firstRateAt: Date?
    static let threadLineGrace: TimeInterval = 20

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
        expectedThreads = max(1, settings.cpuThreads(totalCores: hardware.totalCores))
        phase = "Connecting to pool…"
        process.start(
            executable: AppPaths.verusExecutable,
            arguments: Self.arguments(for: job, threads: expectedThreads),
            workingDirectory: AppPaths.cacheDirectory
        )
    }

    nonisolated static func arguments(for job: MiningJob, threads: Int) -> [String] {
        let url = job.poolAddress.contains("://") ? job.poolAddress : "stratum+tcp://" + job.poolAddress
        return ["-a", "verus", "-o", url, "-u", job.login, "-p", "x",
                "-t", String(max(1, threads)), "-b", "0", "--no-color"]
    }

    func stop() {
        process.stop()
        job = nil
        activeSignature = nil
        acceptedShares = 0; rejectedShares = 0
        threadRates = [:]
        firstRateAt = nil
        meter.reset()
        phase = "Idle"
    }

    func parse(_ line: String, now: Date = Date()) {
        if let m = HashUnit.firstMatch(#"(?:CPU T(\d+): Verus Hashing\.|GPU #(\d+):) .*, ([0-9.]+) ([kMGT]?)H/s"#, in: line) {
            let thread = Int(m[1]) ?? Int(m[2]) ?? 0
            guard let hs = HashUnit.value(m[3], unit: m[4]) else { return }
            if firstRateAt == nil { firstRateAt = now }
            threadRates[thread] = hs
            if threadRates.count >= expectedThreads {
                meter.record(threadRates.values.reduce(0, +))
            }
            if phase != "Mining" { phase = "Mining" }
            return
        }
        if let m = HashUnit.firstMatch(#"\baccepted: (\d+)/(\d+)(?: \([^)]*\), ([0-9.]+) ([kMGT]?)H/s)?"#, in: line) {
            let accepted = Int(m[1]) ?? acceptedShares
            acceptedShares = accepted
            rejectedShares = max(0, (Int(m[2]) ?? accepted) - accepted)
            // Some thread's own line is still missing after the grace period: use ccminer's total (see firstRateAt).
            if threadRates.count < expectedThreads, let first = firstRateAt,
               now.timeIntervalSince(first) >= Self.threadLineGrace,
               let total = HashUnit.value(m[3], unit: m[4]), total > 0 {
                meter.record(total)
            }
            if phase != "Mining" { phase = "Mining" }
            return
        }
        if line.contains("Stratum authentication failed") || line.contains("You are not authorized") {
            phase = "Pool rejected the login – check your VRSC address (R… or i…)"
        } else if line.contains("Starting on ") {
            phase = "Connecting to pool…"
        } else if line.contains("verus block ") {
            if phase != "Mining" { phase = "Got work – starting to hash" }
        } else if line.contains("Stratum connection failed") || line.contains("Stratum connection timed out")
                    || line.contains("Stratum connection interrupted") || line.contains("Stratum connect timeout") {
            phase = "Disconnected from pool – reconnecting"
        }
    }
}
