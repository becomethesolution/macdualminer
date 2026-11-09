import Foundation
import Observation

/// CPU mining: XELIS (XelisHash v3) through the official xelis_miner, built with MacDualMiner's pool patch
/// (scripts/xelis-pool.patch). It has no API, so stats are parsed from its log lines:
///
///     [2026-11-09] (06:38:18.140) INFO   xelis_miner::stratum > Logged in to the pool
///     [2026-11-09] (06:38:28.024) INFO   xelis_miner::stratum > speed: 9.20 KH/s | shares accepted 3 rejected 0
///     [2026-11-09] (06:38:20.402) INFO   xelis_miner::stratum > accepted (1/1) job 5a7eb56c (99 ms)
///     [2026-11-09] (06:40:00.000) ERROR  xelis_miner::stratum > pool rejected the login: Invalid Xelis address (expected xel:…)
@MainActor
@Observable
final class XelisController: MiningEngine {
    let kind = EngineKind.xelis
    let process = MinerProcess(name: "xelis_miner (CPU · XelisHash v3)")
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
            executable: AppPaths.xelisExecutable,
            arguments: Self.arguments(for: job, threads: settings.cpuThreads(totalCores: hardware.totalCores)),
            workingDirectory: AppPaths.cacheDirectory
        )
    }

    nonisolated static func arguments(for job: MiningJob, threads: Int) -> [String] {
        ["--pool-url", job.poolAddress, "--pool-user", job.login, "--pool-pass", "x",
         "--worker", job.worker.isEmpty ? "mac" : job.worker,
         "--num-threads", String(max(1, threads)),
         "--disable-interactive-mode", "--disable-ascii-art", "--disable-file-logging", "--disable-log-color"]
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
        if let m = HashUnit.firstMatch(#"speed:\s*([0-9.]+)\s*(H|KH|MH|GH)/s\s*\|\s*shares accepted\s*(\d+)\s*rejected\s*(\d+)"#, in: line) {
            acceptedShares = Int(m[3]) ?? acceptedShares
            rejectedShares = Int(m[4]) ?? rejectedShares
            if let hs = HashUnit.value(m[1], unit: m[2]), hs > 0 {
                meter.record(hs)
                phase = "Mining"
            }
            return
        }
        if let m = HashUnit.firstMatch(#"\baccepted \((\d+)/(\d+)\)"#, in: line) {
            acceptedShares = Int(m[1]) ?? acceptedShares
            rejectedShares = max(rejectedShares, (Int(m[2]) ?? 0) - acceptedShares)
            if phase != "Mining" { phase = "Mining" }
            return
        }
        if let m = HashUnit.firstMatch(#"\brejected \((\d+)/(\d+)\)"#, in: line) {
            rejectedShares = Int(m[1]) ?? rejectedShares
            return
        }
        if line.contains("pool rejected the login") {
            phase = "Pool rejected the login – check your XEL address (xel:…)"
        } else if line.contains("Logged in to the pool") {
            phase = "Logged in – waiting for work"
        } else if line.contains("Connecting to pool") {
            phase = "Connecting to pool…"
        } else if line.contains("Pool connection lost") || line.contains("Pool closed the connection") {
            phase = "Disconnected from pool – reconnecting"
        }
    }
}
