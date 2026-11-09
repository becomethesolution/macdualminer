import Foundation
import Observation

/// GPU mining: Quantus (QTC, QPoW) through the official quantus-miner, built with MacDualMiner's pool
/// patch (scripts/quantus-pool.patch). It mines on the GPU through wgpu/Metal and has no API, so stats
/// are parsed from its log lines:
///
///     … INFO  miner_service::stratum] ✅ Logged in to the pool
///     … INFO  miner_service::stratum] speed: 108.75 MH/s | shares accepted 8 rejected 0
///     … INFO  miner_service::stratum] accepted (9/9) job 841627ac_100000000 (94 ms)
///     … WARN  miner_service::stratum] rejected (1/10) job …: Invalid nonce
///     … ERROR miner_cli] pool rejected the login: Invalid wallet address (expected qz...)
@MainActor
@Observable
final class QuantusController: MiningEngine {
    let kind = EngineKind.quantus
    let process = MinerProcess(name: "quantus-miner (GPU · QPoW)")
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
        guard device == .gpu, isMining else { return 0 }
        return meter.effective
    }

    func start(job: MiningJob, settings: MinerSettings, hardware: HardwareInfo) {
        stop()
        self.job = job
        activeSignature = job.signature
        phase = "Connecting to pool…"
        process.start(
            executable: AppPaths.quantusExecutable,
            arguments: Self.arguments(for: job),
            workingDirectory: AppPaths.cacheDirectory
        )
    }

    /// GPU only: on Apple Silicon, CPU workers slow the GPU down (111 MH/s alone vs 104 MH/s with 14 CPU workers).
    nonisolated static func arguments(for job: MiningJob) -> [String] {
        ["pool", "--url", job.poolAddress, "--user", job.login, "--pass", "x",
         "--gpu-devices", "1", "--cpu-workers", "0"]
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
            // A 10-second window with no finished GPU search reports 0; don't let it drag the average down.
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
            phase = "Pool rejected the login – check your QTC address (qz…)"
        } else if line.contains("Logged in to the pool") {
            phase = "Logged in – waiting for work"
        } else if line.contains("New job") && phase != "Mining" {
            phase = "Got work – starting the GPU"
        } else if line.contains("Connecting to pool") {
            phase = "Connecting to pool…"
        } else if line.contains("Pool connection lost") || line.contains("Pool closed the connection") {
            phase = "Disconnected from pool – reconnecting"
        } else if line.contains("Failed to initialize GPU engine") || line.contains("No workers configured") {
            phase = "Couldn't start the GPU miner"
        }
    }
}
