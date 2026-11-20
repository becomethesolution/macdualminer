import Foundation
import Observation

/// GPU mining: Ergo (ERG, Autolykos v2) through ErgoMetal, an open-source (GPL-3.0) Swift + Metal miner
/// for Apple Silicon (github.com/giffeler/ergometal). MacDualMiner bundles the author's notarized release
/// binary (checksum pinned in scripts/build-app.sh). It needs macOS 26.5 and plenty of memory: Autolykos
/// rebuilds a ~7 GB table every block.
///
/// With stdout not a terminal it prints a status line every second, ended by "\r":
///
///     current= 64.10  avg= 61.52  effective= 50.87 MH/s  duty= 82.6%  …  shares=3/0  …
///
/// "effective" also counts the time spent rebuilding the table at each block, which is what a pool
/// credits, so that is the figure MacDualMiner shows.
@MainActor
@Observable
final class ErgoMetalController: MiningEngine {
    let kind = EngineKind.ergometal
    let process = MinerProcess(name: "ErgoMetal (GPU · Autolykos)")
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
        phase = "Tuning the GPU and building the Ergo table…"
        process.start(
            executable: AppPaths.ergometalExecutable,
            arguments: Self.arguments(for: job),
            workingDirectory: AppPaths.cacheDirectory
        )
    }

    /// `--prebuild off`: the author's longest real-pool runs found it about 8% better in effective hashrate
    /// than building the next table in advance, and it holds one table in memory instead of two.
    /// The donation option is left off (ErgoMetal's default).
    nonisolated static func arguments(for job: MiningJob) -> [String] {
        let scheme = job.tls ? "stratum+tls" : "stratum+tcp"
        return ["mine", "--pool", "\(scheme)://\(job.poolAddress)", "--wallet", job.login,
                "--worker", job.worker.isEmpty ? "mac" : job.worker,
                "--profile", "peak", "--prebuild", "off"]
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
        if let m = HashUnit.firstMatch(#"effective=\s*([0-9.]+)\s*MH/s"#, in: line) {
            if let mh = Double(m[1]), mh > 0 {
                meter.record(mh * 1_000_000)
                phase = "Mining"
            }
            if let s = HashUnit.firstMatch(#"\bshares=(\d+)/(\d+)"#, in: line) {
                acceptedShares = Int(s[1]) ?? acceptedShares
                rejectedShares = Int(s[2]) ?? rejectedShares
            }
            return
        }
        let lower = line.lowercased()
        if lower.contains("invalid") && lower.contains("address") {
            phase = "ErgoMetal refused the address – check your ERG address (9…)"
        } else if lower.contains("authorization rejected") {
            phase = "Pool rejected the login – check your ERG address"
        } else if lower.contains("error:") {
            phase = "ErgoMetal stopped: " + line.replacingOccurrences(of: "error:", with: "").trimmingCharacters(in: .whitespaces)
        } else if lower.contains("autotun") && phase != "Mining" {
            phase = "Tuning the GPU (first run takes up to 2 minutes)…"
        }
    }
}

/// What this Mac needs for ErgoMetal.
enum ErgoMetalSupport {
    /// ErgoMetal's deployment target.
    static let minimumMacOS = OperatingSystemVersion(majorVersion: 26, minorVersion: 5, patchVersion: 0)
    /// Autolykos v2's table alone is ~7 GB at today's block height and grows ~28% a year.
    static let minimumMemoryBytes: UInt64 = 16 * 1_073_741_824

    /// Why this Mac can't run ErgoMetal, or nil.
    static var problem: String? {
        problem(os: ProcessInfo.processInfo.operatingSystemVersion, memory: ProcessInfo.processInfo.physicalMemory)
    }

    static func problem(os: OperatingSystemVersion, memory: UInt64) -> String? {
        let osOK = (os.majorVersion, os.minorVersion) >= (minimumMacOS.majorVersion, minimumMacOS.minorVersion)
        if !osOK { return "Needs macOS 26.5 or later" }
        if memory < minimumMemoryBytes { return "Needs 16 GB of memory or more" }
        return nil
    }
}
