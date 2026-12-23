import Foundation
import Observation

/// Owns every engine and decides, every few seconds, what should be running: the user's Start/Stop choice,
/// the switching mode (auto / recommend / manual), the profit check and the pause rules.
@MainActor
@Observable
final class MiningCoordinator {
    let store: SettingsStore
    let xmrig = XMRigController()
    let kawpow = KawpowController()
    let ethminer = EthminerController()
    let useleth = UselethController()
    let quantus = QuantusController()
    let ergometal = ErgoMetalController()
    let xelis = XelisController()
    let verus = VerusController()
    let vh22 = Vh22Controller()
    let system = SystemMonitor()
    let market = MarketDataService()      // XMR / RVN specific fallback data
    let profit = ProfitDataService()      // WhatToMine data for every coin
    let benchmarks = BenchmarkStore()
    let uselethInstaller = UselethInstaller()
    let poolBalances = PoolBalanceService()
    let history = EarningsHistory()
    let hardware = HardwareInfo.current

    /// Parts of the chip the user has started (Start All starts both; each device row has its own Start/Stop).
    private(set) var wantedDevices: Set<Device> = []
    var wantsMining: Bool { !wantedDevices.isEmpty }
    func wants(_ device: Device) -> Bool { wantedDevices.contains(device) }
    private(set) var blockReasons: [Device: String] = [:]
    /// What the coordinator is trying to run right now.
    private(set) var activePlan = MiningPlan.empty
    /// A better plan than the active one (shown in recommend mode, or while auto waits out the minimum run time).
    private(set) var recommendedPlan: MiningPlan?
    private(set) var planStartedAt: Date?
    private(set) var lastSwitchCheck: Date?
    private(set) var switchLog: [String] = []
    private(set) var benchmarkStatus: String?
    private(set) var benchmarkProgress: Double?
    /// Engine being benchmarked right now (for the "Skip" button).
    private(set) var benchmarkStepEngine: EngineKind?
    @ObservationIgnored private var skipBenchmarkStep = false
    /// Options measured in the latest benchmark run (for "Copy my results").
    private(set) var lastBenchmarkedOptions: [MiningOption] = []
    /// One-time banner on Profit Check after the first benchmark that produced results.
    private(set) var showShareResults = false
    /// Engines whose last benchmark step was too hot to trust (macOS throttling); their earlier result was kept.
    private(set) var throttledBenchmarkEngines: [String] = []

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var benchmarkTask: Task<Void, Never>?
    @ObservationIgnored private var benchmarkOption: MiningOption?
    /// True from the end of one benchmark step until the next step (or the end of the benchmark): nothing is
    /// started in between, so the engine that was just stopped isn't restarted while power settles.
    @ObservationIgnored private var benchmarkSettling = false
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?
    @ObservationIgnored private var lastLiveRecord: [EngineAlgo: Date] = [:]
    @ObservationIgnored private var lastPowerRecord: [EngineAlgo: Date] = [:]
    /// Heavy thermal pressure: ease the GPU off step by step, pause only as a last resort (see ThermalGovernor).
    private(set) var thermal = ThermalGovernor()
    var thermalPaused: Bool { thermal.paused }
    /// Last time the Mac was hot (thermal pressure Moderate or worse, or eased/paused for heat). Hashrates and
    /// watts aren't learned until it has been cool for a while: right after a thermal pause the pressure reads
    /// Normal again while the chip is still slow, and those minutes could make a coin look slower than it is.
    @ObservationIgnored private var lastHotAt: Date?
    private static let coolBeforeLearning: TimeInterval = 300
    private var cooledDownLongEnough: Bool {
        lastHotAt.map { Date().timeIntervalSince($0) >= Self.coolBeforeLearning } ?? true
    }
    /// Battery pause needs 15 s on battery in a row: an overloaded charger (a 140 W adapter under 150 W of
    /// mining) can make macOS report battery power for a moment while still plugged in.
    @ObservationIgnored private var onBatterySince: Date?
    private(set) var batteryPaused = false

    var settings: MinerSettings { store.settings }
    var engines: [any MiningEngine] { [xmrig, kawpow, ethminer, useleth, quantus, xelis, verus, vh22, ergometal] }
    var isMining: Bool { engines.contains { $0.isMining } }
    /// benchmarkProgress is observed, so views re-render when a benchmark starts or ends.
    var isBenchmarking: Bool { benchmarkTask != nil || benchmarkProgress != nil }

    func engine(_ kind: EngineKind) -> any MiningEngine {
        switch kind {
        case .xmrig: return xmrig
        case .kawpow: return kawpow
        case .ethminer: return ethminer
        case .useleth: return useleth
        case .quantus: return quantus
        case .xelis: return xelis
        case .ergometal: return ergometal
        case .verus: return verus
        case .vh22: return vh22
        }
    }

    /// The engine (if any) currently working on a part of the chip.
    func runningEngine(on device: Device) -> (any MiningEngine)? {
        engines.first { $0.job != nil && $0.kind.devices.contains(device) }
    }

    init(store: SettingsStore) {
        self.store = store
        system.start(isMining: { [weak self] in self?.isMining ?? false },
                     interval: { [weak self] in
                         guard let self else { return OptimizedMode.normalSensorInterval }
                         return OptimizedMode.isQuiet(self.store.settings) ? OptimizedMode.quietSensorInterval
                                                                           : OptimizedMode.normalSensorInterval
                     })
        market.start { [weak self] in self?.store.settings ?? MinerSettings() }
        profit.start { [weak self] in self?.store.settings.switchCheckMinutes ?? 15 }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.evaluate()
                let quiet = self.map { OptimizedMode.isQuiet($0.store.settings) } ?? false
                try? await Task.sleep(for: .seconds(quiet ? OptimizedMode.quietRuleInterval
                                                          : OptimizedMode.normalRuleInterval))
            }
        }
        // One-time note for people upgrading from 0.4.4 or earlier, where losing devices sat idle by default.
        if !store.settings.shownNotices.contains("start-always-mines") {
            if FileManager.default.fileExists(atPath: AppPaths.benchmarksFile.path) {
                log("New in 0.4.5: Start always mines, using the least costly coin when nothing is profitable. To keep a device idle instead, turn on Settings › Switching › Keep a started device idle.")
            }
            store.settings.shownNotices.append("start-always-mines")
        }
        if store.settings.startMiningOnLaunch { start() }
    }

    /// Start All Miners.
    func start() {
        let before = wantedDevices
        wantedDevices = Set(Device.allCases)
        forgetIdlePlan(startedNow: wantedDevices.subtracting(before))
        lastSwitchCheck = nil
        evaluate()
    }
    /// Stop All Miners.
    func stop() { wantedDevices = []; evaluate() }
    func toggle() { wantsMining ? stop() : start() }

    /// Start or stop one part of the chip.
    func start(_ device: Device) {
        let before = wantedDevices
        wantedDevices.insert(device)
        // UselethMiner uses both parts of the chip: starting either side starts both.
        if let planned = activePlan.option(on: device) ?? previewOption(for: device), planned.engine.devices.count == 2 {
            wantedDevices.formUnion(planned.engine.devices)
        }
        forgetIdlePlan(startedNow: wantedDevices.subtracting(before))
        lastSwitchCheck = nil
        evaluate()
    }

    /// Coins left in the plan for parts of the chip that weren't mining are only a leftover from the last run:
    /// drop them so a part that is started now gets today's best coin straight away, instead of the old coin
    /// plus the minimum run time.
    private func forgetIdlePlan(startedNow: Set<Device>) {
        guard settings.switchingMode == .auto, benchmarkOption == nil, !startedNow.isEmpty else { return }
        let kept = activePlan.options.filter { $0.engine.devices.isDisjoint(with: startedNow) }
        guard kept != activePlan.options else { return }
        activePlan = MiningPlan(options: kept, netUSDPerDay: ProfitPlanner.value(of: kept, in: ranked))
    }
    func stop(_ device: Device) { wantedDevices.remove(device); lastSwitchCheck = nil; evaluate() }
    func toggle(_ device: Device) { wants(device) ? stop(device) : start(device) }

    func shutdown() {
        loop?.cancel()
        benchmarkTask?.cancel()
        engines.forEach { $0.stop() }
        history.save()
        updateSleepAssertion(active: false)
    }

    /// Adopt a plan now (the "Switch" button and "Mine this" use this).
    func adopt(_ plan: MiningPlan, reason: String) {
        if settings.switchingMode != .auto {
            if let cpu = plan.option(on: .cpu) { store.settings.manualCPUOption = cpu.id }
            if let gpu = plan.option(on: .gpu) { store.settings.manualGPUOption = gpu.id }
        }
        setActive(plan, reason: reason)
        recommendedPlan = nil
        evaluate()
    }

    /// Mine one option on its device(s) and start them, keeping whatever runs on the other part of the chip.
    func mine(_ option: MiningOption) {
        choose(option, for: option.engine.devices)
        wantedDevices.formUnion(option.engine.devices)
        evaluate()
    }

    /// The coin a stopped device would mine if started, for its menu label.
    func previewOption(for device: Device) -> MiningOption? {
        if settings.switchingMode != .auto {
            return MiningOption(id: device == .cpu ? settings.manualCPUOption : settings.manualGPUOption)
        }
        if let pinned = settings.pinnedOption(for: device) { return pinned }
        return ranked.filter { $0.isEligible && $0.devices == [device] }
            .max { $0.netUSDPerDay < $1.netUSDPerDay }?.option
    }

    /// The coin menu under each device: pick a coin (nil = Auto). In auto mode the choice pins that device
    /// while the other keeps auto-switching; in manual or recommend mode it sets the manual coin.
    func choose(_ option: MiningOption?, for devices: Set<Device>) {
        if settings.switchingMode == .auto {
            for device in Device.allCases {
                // A coin that used both parts of the chip can't stay pinned on just one.
                if let pinned = settings.pinnedOption(for: device), !pinned.engine.devices.isDisjoint(with: devices) {
                    store.settings.pinnedOptions[device.rawValue] = nil
                }
            }
            for device in devices { store.settings.pinnedOptions[device.rawValue] = option?.id }
        } else if let option {
            if option.engine.devices.contains(.cpu) { store.settings.manualCPUOption = option.id }
            if option.engine.devices.contains(.gpu) { store.settings.manualGPUOption = option.id }
            // Leaving UselethMiner (CPU + GPU) for a one-device coin: give the other side its own default coin.
            if option.engine.devices == [.cpu], MiningOption(id: settings.manualGPUOption)?.engine.devices.count == 2 {
                store.settings.manualGPUOption = "kawpow:RVN"
            }
            if option.engine.devices == [.gpu], MiningOption(id: settings.manualCPUOption)?.engine.devices.count == 2 {
                store.settings.manualCPUOption = "xmrig:XMR"
            }
        }
        if let option { log("You picked \(option.label) for the \(option.engine.deviceLabel)") }
        else { log("\(devices.map(\.label).sorted().joined(separator: " + ")) back on Auto") }
        lastSwitchCheck = nil
        evaluate()
    }

    // MARK: - Profit check

    /// Every option ranked, refreshed on each evaluation (every few seconds and after any Start/Stop or
    /// coin pick) so views don't recompute it on every redraw.
    private(set) var ranked: [RankedOption] = []

    private var freshRanked: [RankedOption] {
        var markets: [String: CoinMarket] = [:]
        for coin in CoinCatalog.coins { if let m = profit.market(for: coin) { markets[coin.tag] = m } }
        var estimates: [EngineAlgo: HashrateEstimate] = [:]
        for pair in EngineAlgo.all { estimates[pair] = estimate(for: pair) }
        let installed = Set(EngineKind.allCases.filter { FileManager.default.isExecutableFile(atPath: $0.executable.path) })
        return ProfitPlanner.rank(ProfitInputs(settings: settings, markets: markets, btcUSD: profit.btcUSD,
                                               estimates: estimates, installed: installed))
    }

    var bestPlan: MiningPlan { ProfitPlanner.bestPlan(ranked, skipUnprofitable: settings.idleWhenUnprofitable) }

    /// Devices left idle because every ready coin on them loses money after electricity.
    private(set) var unprofitableDevices: Set<Device> = []

    /// Live reading > this Mac's benchmark > cryptominingonmacs.com reference for this chip.
    func estimate(for pair: EngineAlgo) -> HashrateEstimate {
        let kind = pair.engine
        let e = engine(kind)
        if e.isMining, e.job?.option.engineAlgo == pair, e.totalHashrate > 0, let started = e.process.startedAt, Date().timeIntervalSince(started) > 90 {
            let w = allocatedWatts[kind]
            return HashrateEstimate(cpu: e.hashrate(for: .cpu), gpu: e.hashrate(for: .gpu),
                                    watts: settings.powerSource == .manual ? nil : w, source: .live, note: nil)
        }
        // Benchmarks are stored at full power (level 10); scale them to the current power levels.
        let cpuF = settings.cpuPowerFactor, gpuF = settings.gpuPowerFactor
        if let b = benchmarks.results[pair] {
            let w = b.watts.map { scaledWatts($0, kind: kind, cpu: cpuF, gpu: gpuF) }
            return HashrateEstimate(cpu: b.cpuHashrate * cpuF, gpu: b.gpuHashrate * gpuF, watts: w, source: .benchmark,
                                    note: "Measured \(b.date.formatted(date: .abbreviated, time: .shortened)) on \(b.coinTag), scaled to power level")
        }
        if let r = ReferenceHashrates.lookup(chip: hardware.chipName, engine: kind, algorithm: pair.algorithm) {
            let cpu = kind.devices.contains(.cpu) ? r.hashrate : 0
            let gpu = kind == .useleth ? (r.gpuHashrate ?? 0) : (kind.devices.contains(.gpu) ? r.hashrate : 0)
            return HashrateEstimate(cpu: cpu * cpuF, gpu: gpu * gpuF, watts: nil, source: .reference,
                                    note: r.note + " (full power, scaled to your power level)",
                                    sourceURL: CommunityLinks.tagged(r.source, content: "hashrate-reference"))
        }
        return HashrateEstimate(cpu: 0, gpu: 0, watts: nil, source: .none, note: nil)
    }

    /// Watts measured at full power, scaled to the current power levels (assumes power ∝ work).
    private func scaledWatts(_ watts: Double, kind: EngineKind, cpu: Double, gpu: Double) -> Double {
        switch kind.devices.count {
        case 2: return watts * (cpu + gpu) / 2
        default: return watts * (kind.devices.contains(.cpu) ? cpu : gpu)
        }
    }

    // MARK: - Rules

    private func evaluate() {
        let s = settings
        let latest = freshRanked
        if latest != ranked { ranked = latest }
        updateBlockReasons()
        learnLivePower()
        let desired = desiredPlan()
        if desired.options != activePlan.options {
            // Adding a coin for a newly started part of the chip doesn't restart the minimum run time of the rest.
            let extendsCurrent = !activePlan.options.isEmpty && Set(activePlan.options).isSubset(of: Set(desired.options))
            activePlan = desired
            if !extendsCurrent { planStartedAt = Date() }
        }

        // Work out each engine's job, then stop before start (GPU engines can't share the GPU).
        var wanted: [EngineKind: MiningJob] = [:]
        for option in activePlan.options where !benchmarkSettling && (option.engine.devices.isSubset(of: wantedDevices) || benchmarkOption != nil) {
            guard s.isEngineEnabled(option.engine) || benchmarkOption == option,
                  option.engine.devices.allSatisfy({ blockReasons[$0] == nil }),
                  let job = s.job(for: option) else { continue }
            wanted[option.engine] = job
        }
        for e in engines where e.activeSignature != nil {
            guard let job = wanted[e.kind] else { e.stop(); continue }
            if e.activeSignature != expectedSignature(e.kind, job: job) { e.stop() }
        }
        for (kind, job) in wanted {
            let e = engine(kind)
            if e.activeSignature == nil && e.process.state == .stopped {
                e.start(job: job, settings: s, hardware: hardware)
            }
        }

        // GPU power level → duty cycle (CPU power level is applied as a thread count at start).
        // Eased for heat: the GPU power level is scaled down for a while (ThermalGovernor).
        let gpuDuty = s.gpuPowerFactor * (s.pauseOnThermalPressure ? thermal.scale : 1)
        kawpow.process.dutyCycle = gpuDuty
        ethminer.process.dutyCycle = gpuDuty
        useleth.process.dutyCycle = gpuDuty
        quantus.process.dutyCycle = gpuDuty
        ergometal.process.dutyCycle = gpuDuty
        xmrig.process.dutyCycle = 1
        xelis.process.dutyCycle = 1
        verus.process.dutyCycle = 1
        vh22.process.dutyCycle = 1

        recordLiveBenchmarks()
        recordHistory()
        updateSleepAssertion(active: s.preventSleep && engines.contains { $0.activeSignature != nil })
    }

    private func expectedSignature(_ kind: EngineKind, job: MiningJob) -> String {
        switch kind {
        case .xmrig, .useleth, .xelis, .verus, .vh22: return job.signature + "|" + settings.cpuTuningSignature
        case .kawpow, .ethminer, .quantus, .ergometal: return job.signature
        }
    }

    private func manualPlan() -> MiningPlan {
        let s = settings
        let cpu = MiningOption(id: s.manualCPUOption)
        let gpu = MiningOption(id: s.manualGPUOption)
        if let combined = [cpu, gpu].compactMap({ $0 }).first(where: { $0.engine.devices.count == 2 }) {
            return MiningPlan(options: [combined], netUSDPerDay: 0)
        }
        var options: [MiningOption] = []
        if let cpu, cpu.engine.devices == [.cpu] { options.append(cpu) }
        if let gpu, gpu.engine.devices == [.gpu] { options.append(gpu) }
        return MiningPlan(options: options, netUSDPerDay: 0)
    }

    private func desiredPlan() -> MiningPlan {
        if let benchmarkOption { return MiningPlan(options: [benchmarkOption], netUSDPerDay: 0) }
        let s = settings
        switch s.switchingMode {
        case .manual:
            recommendedPlan = nil
            return manualPlan()
        case .recommend:
            let current = manualPlan()
            recommendedPlan = betterPlan(than: current)
            return current
        case .auto:
            guard !profit.markets.isEmpty, profit.btcUSD != nil else { return activePlan.options.isEmpty ? manualPlan() : activePlan }
            // Plan only for the parts of the chip that are started (both while stopped, to show the plan).
            let planDevices = wantedDevices.isEmpty ? Set(Device.allCases) : wantedDevices
            var rankedNow = ranked.filter { $0.devices.isSubset(of: planDevices) }
            // Coins picked in a device's menu: on that device only the picked coin is a candidate.
            let pinned = Array(Set(Device.allCases.compactMap { s.pinnedOption(for: $0) }))
                .filter { $0.engine.devices.isSubset(of: planDevices) }
            let pinnedDevices = pinned.reduce(into: Set<Device>()) { $0.formUnion($1.engine.devices) }
            if !pinned.isEmpty {
                rankedNow = rankedNow.filter { $0.devices.isDisjoint(with: pinnedDevices) || pinned.contains($0.option) }
            }
            let skipLosses = s.idleWhenUnprofitable
            /// Best plan for some rows, with picked coins added even when they lose money or their market data
            /// is stale – the user chose them. Only a missing wallet/pool or engine keeps a pick from running.
            func plan(_ rows: [RankedOption]) -> MiningPlan {
                var result = ProfitPlanner.bestPlan(rows, skipUnprofitable: skipLosses)
                for option in pinned where !result.options.contains(option)
                    && (rows.first { $0.option == option }?.canMine ?? false) {
                    result.options = result.options.filter { $0.engine.devices.isDisjoint(with: option.engine.devices) } + [option]
                    result.netUSDPerDay = ProfitPlanner.value(of: result.options, in: rows)
                }
                return result
            }
            let best = plan(rankedNow)
            unprofitableDevices = skipLosses ? ProfitPlanner.losingDevices(rankedNow) : []

            // Drop coins on parts of the chip that were stopped, without restarting the minimum run time of the rest.
            let kept = activePlan.options.filter { $0.engine.devices.isSubset(of: planDevices) }
            if kept != activePlan.options {
                activePlan = MiningPlan(options: kept, netUSDPerDay: ProfitPlanner.value(of: kept, in: rankedNow))
            }

            // A running coin that now loses money (with "keep idle" on) or can't be mined is dropped straight away.
            let currentEligible = !activePlan.options.isEmpty && activePlan.options.allSatisfy { o in
                guard let row = rankedNow.first(where: { $0.option == o }) else { return false }
                if pinned.contains(o) { return row.canMine }
                return row.isEligible && (!skipLosses || row.netUSDPerDay > 0)
            }
            guard currentEligible else {
                recommendedPlan = nil
                let anyReady = rankedNow.contains { $0.isEligible }
                // Fallback when nothing is ready: the manual coins, but only for the parts of the chip that are started.
                let fallback = manualPlan().options.filter { $0.engine.devices.isSubset(of: planDevices) }
                let next: MiningPlan = best.options.isEmpty
                    ? (skipLosses && anyReady ? .empty : MiningPlan(options: fallback, netUSDPerDay: 0)) : best
                if next.options != activePlan.options {
                    if best.options.isEmpty {
                        log(anyReady ? "Idle – every ready coin loses money after electricity"
                                     : "No coin ready to mine – add a wallet or pool in Settings › Coins & Wallets")
                    } else {
                        log(best.netUSDPerDay > 0 ? "Mining \(best.summary) – best profitable option"
                                                  : "Mining \(best.summary) – least costly option; nothing is profitable right now")
                    }
                }
                return next
            }
            // A part of the chip that was just started gets its own best coin right away, without waiting for
            // the next switch check or the minimum run time of what's already mining.
            let uncovered = planDevices.filter { activePlan.option(on: $0) == nil }
            if !uncovered.isEmpty {
                let additions = plan(rankedNow.filter { $0.devices.isSubset(of: uncovered) }).options
                if !additions.isEmpty {
                    let options = activePlan.options + additions
                    return MiningPlan(options: options, netUSDPerDay: ProfitPlanner.value(of: options, in: rankedNow))
                }
            }
            let currentNet = ProfitPlanner.value(of: activePlan.options, in: rankedNow)
            let better = ProfitPlanner.shouldSwitch(currentNet: currentNet, bestNet: best.netUSDPerDay, marginPercent: s.switchMarginPercent)
            recommendedPlan = better ? best : nil
            let checkDue = lastSwitchCheck.map { Date().timeIntervalSince($0) >= Double(max(1, s.switchCheckMinutes) * 60) } ?? true
            let ranLongEnough = planStartedAt.map { Date().timeIntervalSince($0) >= Double(max(0, s.minimumRunMinutes) * 60) } ?? true
            guard checkDue else { return activePlan }
            lastSwitchCheck = Date()
            if better && ranLongEnough && wantsMining {
                log(String(format: "Switched to %@ – %@/day vs %@/day", best.summary,
                           Format.usd(best.netUSDPerDay), Format.usd(currentNet)))
                recommendedPlan = nil
                return best
            }
            return activePlan
        }
    }

    private func betterPlan(than current: MiningPlan) -> MiningPlan? {
        guard !profit.markets.isEmpty else { return nil }
        let rankedNow = ranked
        let best = ProfitPlanner.bestPlan(rankedNow, skipUnprofitable: settings.idleWhenUnprofitable)
        guard !best.options.isEmpty, best.options != current.options else { return nil }
        let currentNet = ProfitPlanner.value(of: current.options, in: rankedNow)
        return ProfitPlanner.shouldSwitch(currentNet: currentNet, bestNet: best.netUSDPerDay,
                                          marginPercent: settings.switchMarginPercent) ? best : nil
    }

    private func setActive(_ plan: MiningPlan, reason: String?) {
        activePlan = plan
        planStartedAt = Date()
        if let reason { log(reason) }
    }

    private func log(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .shortened)
        switchLog.insert("\(stamp)  \(message)", at: 0)
        if switchLog.count > 50 { switchLog.removeLast(switchLog.count - 50) }
    }

    private func updateThermalPause() {
        if system.isThermallyLimited || thermal.isEasedOrPaused { lastHotAt = Date() }
        guard settings.pauseOnThermalPressure, wantsMining else {
            if thermal.isEasedOrPaused { thermal.reset() }
            return
        }
        // Only the GPU miners can be eased without a restart (their power level is a duty cycle).
        let canEaseGPU = engines.contains { $0.isMining && $0.kind.devices == [.gpu] }
        switch thermal.update(now: Date(), heavy: system.thermalLevel >= .heavy, canEaseGPU: canEaseGPU) {
        case .eased(let pct)?:
            log("Heavy thermal pressure – easing the GPU to \(pct)% of its power level")
        case .paused?:
            log("Paused – thermal pressure \(system.thermalLabel.lowercased()); resumes after 3 min below Heavy")
        case .resumed(let pct)?:
            log("Resumed – thermal pressure back to \(system.thermalLabel.lowercased())"
                + (pct < 100 ? ", GPU at \(pct)% and stepping back up" : ""))
        case .raised(let pct)?:
            log(pct >= 100 ? "Cooled down – GPU back to its full power level"
                           : "Cooling down – GPU up to \(pct)% of its power level")
        case nil:
            break
        }
    }

    private func updateBatteryPause() {
        guard settings.pauseOnBattery, wantsMining, system.onBattery else {
            if batteryPaused { log("Resumed – back on the power adapter") }
            batteryPaused = false; onBatterySince = nil; return
        }
        if onBatterySince == nil { onBatterySince = Date() }
        if !batteryPaused, Date().timeIntervalSince(onBatterySince!) >= 15 {
            batteryPaused = true
            log("Paused – running on battery")
        }
    }

    private func updateBlockReasons() {
        let s = settings
        updateThermalPause()
        updateBatteryPause()
        var reasons: [Device: String] = [:]
        for device in Device.allCases {
            let enabled = device == .cpu ? s.cpuEnabled : s.gpuEnabled
            if !enabled { reasons[device] = "\(device.label) mining is off in Settings"; continue }
            if let option = activePlan.option(on: device), let problem = s.readinessProblem(option) {
                reasons[device] = "\(option.coinTag): \(problem)"; continue
            }
            if let option = activePlan.option(on: device),
               !FileManager.default.isExecutableFile(atPath: option.engine.executable.path) {
                reasons[device] = "\(option.engine.displayName) isn't installed – rebuild with scripts/build-app.sh"; continue
            }
            if activePlan.option(on: device) == nil {
                reasons[device] = unprofitableDevices.contains(device) && s.switchingMode == .auto
                    ? "Idle – every coin loses money at \(Format.usd(s.electricityUSDPerKWh))/kWh"
                    : "No coin ready for the \(device.label)"
                continue
            }
            guard wants(device), benchmarkOption == nil else { continue }
            if s.pauseOnBattery && batteryPaused { reasons[device] = "Paused – running on battery" }
            else if s.pauseOnThermalPressure && thermalPaused {
                reasons[device] = "Paused – thermal pressure \(system.thermalLabel.lowercased())"
            } else if s.idleOnly && system.idleSeconds < Double(max(1, s.idleMinutes) * 60) {
                reasons[device] = "Waiting – mines after \(s.idleMinutes) min idle"
            }
        }
        blockReasons = reasons
    }

    private func updateSleepAssertion(active: Bool) {
        if active, sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "Crypto mining in progress")
        } else if !active, let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    /// As soon as an engine mining alone has a measured power figure (90 s in, the same point the live
    /// estimate switches to measured watts), remember it. Otherwise a coin judged with the watts estimate
    /// looks profitable while stopped and loses money once running, and auto mode keeps restarting it.
    private func learnLivePower() {
        guard benchmarkOption == nil, settings.powerSource != .manual, system.idleBaselineWatts != nil,
              !system.isThermallyLimited, cooledDownLongEnough, !system.onBattery,
              engines.filter(\.isMining).count == 1 else { return }
        let watts = allocatedWatts
        let cpuF = settings.cpuPowerFactor, gpuF = settings.gpuPowerFactor
        for e in engines {
            guard e.isMining, e.totalHashrate > 0, let job = e.job, let started = e.process.startedAt,
                  Date().timeIntervalSince(started) > 90, let w = watts[e.kind], w > 0 else { continue }
            let pair = job.option.engineAlgo
            if let last = lastPowerRecord[pair], Date().timeIntervalSince(last) < 60 { continue }
            lastPowerRecord[pair] = Date()
            let fullPower = w / max(0.1, scaledWatts(1, kind: e.kind, cpu: cpuF, gpu: gpuF))
            benchmarks.recordMeasuredWatts(fullPower,
                                           live: BenchmarkResult(cpuHashrate: e.hashrate(for: .cpu) / cpuF,
                                                                 gpuHashrate: e.hashrate(for: .gpu) / gpuF,
                                                                 watts: fullPower, date: Date(),
                                                                 coinTag: job.option.coinTag, fromLiveMining: true),
                                           for: pair)
        }
    }

    /// Engines that have been mining steadily for 5+ minutes teach the profit check their real hashrate.
    /// Only learns from an engine that is mining ALONE: with CPU and GPU mining together they share power and
    /// memory bandwidth (on an M5 Max XMRig drops from ~8.9 to ~3–4 kH/s), and those slowed numbers must not
    /// replace the solo benchmark the profit check relies on.
    /// Also skipped while macOS is throttling for heat (thermal pressure Moderate or worse) or on battery:
    /// a hot M5 Max mining Ravencoin fell from ~35–46 to ~12 MH/s, and learning that would make the
    /// Profit Check rank the coin as if this Mac were that slow.
    private func recordLiveBenchmarks() {
        guard benchmarkOption == nil, !system.isThermallyLimited, cooledDownLongEnough, !system.onBattery,
              engines.filter(\.isMining).count == 1 else { return }
        let watts = allocatedWatts
        for e in engines {
            guard e.isMining, e.totalHashrate > 0, let job = e.job, let started = e.process.startedAt,
                  Date().timeIntervalSince(started) > 300 else { continue }
            if let last = lastLiveRecord[job.option.engineAlgo], Date().timeIntervalSince(last) < 600 { continue }
            lastLiveRecord[job.option.engineAlgo] = Date()
            let measuredWatts: Double? = settings.powerSource == .manual || system.idleBaselineWatts == nil ? nil : watts[e.kind]
            let cpuF = settings.cpuPowerFactor, gpuF = settings.gpuPowerFactor
            benchmarks.record(BenchmarkResult(cpuHashrate: e.hashrate(for: .cpu) / cpuF, gpuHashrate: e.hashrate(for: .gpu) / gpuF,
                                              watts: measuredWatts.map { $0 / max(0.1, scaledWatts(1, kind: e.kind, cpu: cpuF, gpu: gpuF)) },
                                              date: Date(), coinTag: job.option.coinTag,
                                              fromLiveMining: true), for: job.option.engineAlgo)
        }
    }

    /// Feeds the Power vs Earnings chart (every 30 s, including idle periods so gaps show as zero).
    private func recordHistory() {
        let e = earnings
        history.record(EarningsSample(date: Date(), watts: e.totalWatts,
                                      grossPerDay: e.gross(.day), netPerDay: isMining ? e.net(.day) : 0,
                                      cpuHashrate: runningEngine(on: .cpu)?.hashrate(for: .cpu) ?? 0,
                                      gpuHashrate: runningEngine(on: .gpu)?.hashrate(for: .gpu) ?? 0))
    }

    // MARK: - Benchmark

    /// Engine + algorithm pairs whose engine is installed (what "Benchmark this Mac" can include).
    var benchmarkablePairs: [EngineAlgo] {
        EngineAlgo.all.filter { FileManager.default.isExecutableFile(atPath: $0.engine.executable.path) }
    }

    /// Runs each installed engine on its best ready coin, one at a time, measuring hashrate and power.
    /// Pairs switched off in the benchmark menu (settings.benchmarkExcluded) are left out.
    func runBenchmark() {
        guard benchmarkTask == nil else { return }
        let rankedNow = ranked
        var queue: [MiningOption] = []
        // One run per engine + algorithm pair (e.g. XMRig on RandomX and on GhostRider), using its best ready coin.
        for pair in benchmarkablePairs where !settings.benchmarkExcluded.contains(pair.key) {
            if let best = rankedNow.first(where: { $0.option.engineAlgo == pair && settings.readinessProblem($0.option) == nil }) {
                queue.append(best.option)
            }
        }
        guard !queue.isEmpty else {
            let anyReady = benchmarkablePairs.contains { pair in
                rankedNow.contains { $0.option.engineAlgo == pair && settings.readinessProblem($0.option) == nil }
            }
            benchmarkStatus = anyReady
                ? "Nothing to benchmark – every engine with a ready coin is switched off in the benchmark menu"
                : "Nothing to benchmark – add a wallet or Kryptex account for at least one coin"
            return
        }
        startBenchmark(queue)
    }

    /// Benchmarks one coin's engine on its own (the per-row "Benchmark" on Profit Check).
    func benchmarkOnly(_ option: MiningOption) {
        guard benchmarkTask == nil else { return }
        if let problem = settings.readinessProblem(option) {
            benchmarkStatus = "Can't benchmark \(option.coinTag): \(problem)"
            return
        }
        startBenchmark([option])
    }

    private func startBenchmark(_ queue: [MiningOption]) {
        lastBenchmarkedOptions = []
        throttledBenchmarkEngines = []
        showShareResults = false          // shown again at the end if this run records results
        benchmarkTask = Task { [weak self] in
            guard let self else { return }
            for (index, option) in queue.enumerated() {
                if Task.isCancelled { break }
                self.benchmarkProgress = Double(index) / Double(queue.count)
                await self.benchmark(option, step: index + 1, of: queue.count)
            }
            self.benchmarkOption = nil
            self.benchmarkStepEngine = nil
            self.benchmarkSettling = false
            self.benchmarkProgress = nil
            if Task.isCancelled {
                self.benchmarkStatus = "Benchmark cancelled"
            } else if !self.throttledBenchmarkEngines.isEmpty {
                self.benchmarkStatus = "Benchmark finished. The Mac was too hot for \(self.throttledBenchmarkEngines.joined(separator: ", ")) – macOS was slowing the chip, so their earlier results were kept. Cool the Mac (fans, hard surface) and benchmark again."
            } else {
                self.benchmarkStatus = "Benchmark finished – profit check updated"
            }
            if !Task.isCancelled, !self.lastBenchmarkedOptions.isEmpty, !self.settings.shareResultsPrompted {
                self.showShareResults = true
            }
            self.benchmarkTask = nil
            self.lastSwitchCheck = nil   // re-plan right away with the new numbers
            self.evaluate()
        }
    }

    func cancelBenchmark() { benchmarkTask?.cancel() }

    /// Hides the "Share your results?" banner for good.
    func dismissShareResults() {
        showShareResults = false
        store.settings.shareResultsPrompted = true
    }

    /// This Mac's latest benchmark in the forum results thread's template, ready to paste.
    /// No Mac name, username or wallet – only the hardware model and the numbers.
    func shareableResults() -> String {
        let hw = hardware
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        var gpu = hw.gpuCores.map { " / \($0)-core GPU" } ?? ""
        if gpu.isEmpty, !hw.gpuName.isEmpty { gpu = " / \(hw.gpuName)" }
        let options = lastBenchmarkedOptions.isEmpty
            ? ranked.filter { benchmarks.results[$0.option.engineAlgo] != nil }.map(\.option)
            : lastBenchmarkedOptions
        var lines = [
            "Mac: \(hw.modelName.isEmpty ? hw.modelIdentifier : hw.modelName)\(hw.modelIdentifier.isEmpty || hw.modelName.isEmpty ? "" : " (\(hw.modelIdentifier))")",
            "Chip: \(hw.chipName), \(hw.totalCores)-core CPU\(gpu)",
            "RAM: \(hw.memoryGB) GB",
            "macOS version: \(os.majorVersion).\(os.minorVersion)\(os.patchVersion > 0 ? ".\(os.patchVersion)" : "")",
            "Miner + version: MacDualMiner \(version)",
            "Electricity price: \(Format.usd(settings.electricityUSDPerKWh))/kWh",
            "Results (MacDualMiner benchmark):",
        ]
        for option in options {
            // The stored measurement, not the ranked row's estimate: that switches to the live reading once
            // mining has run for a while, and its watts are then an allocation, not what was measured.
            guard let row = ranked.first(where: { $0.option == option }),
                  let b = benchmarks.results[option.engineAlgo] else { continue }
            let cpuF = settings.cpuPowerFactor, gpuF = settings.gpuPowerFactor
            let hashrate = b.cpuHashrate * cpuF + b.gpuHashrate * gpuF
            var line = "- \(option.engine.displayName) · \(option.coinTag) (\(row.algorithm.rawValue), \(option.engine.deviceLabel)): \(Format.hashrate(hashrate))"
            if let w = b.watts.map({ scaledWatts($0, kind: option.engine, cpu: cpuF, gpu: gpuF) }), w > 0 {
                line += " · ~\(Int(w.rounded())) W above idle · \(Format.efficiency(hashrate: hashrate, watts: w))"
            }
            line += " · net \(Format.usd(row.netUSDPerDay))/day"
            lines.append(line)
        }
        if let temp = system.chipTemperatureC {
            lines.append("Chip temperature (now): \(settings.temperatureUnit.format(temp))")
        }
        lines.append("Notes:")
        return lines.joined(separator: "\n")
    }

    /// Ends the current benchmark step without recording it and moves on to the next engine.
    /// Any earlier result for that engine is kept.
    func skipBenchmarkStepNow() { if benchmarkTask != nil { skipBenchmarkStep = true } }

    private func benchmark(_ option: MiningOption, step: Int, of total: Int) async {
        let kind = option.engine
        let label = "\(step)/\(total) \(kind.displayName) on \(option.coinTag)"
        benchmarkOption = option
        benchmarkStepEngine = kind
        skipBenchmarkStep = false
        benchmarkSettling = false
        evaluate()
        let e = engine(kind)
        // However this step ends, its engine stays stopped until the next step starts (see benchmarkSettling).
        let stopEngine = { self.benchmarkSettling = true; e.stop() }
        // Warm-up: RandomX dataset or DAG generation.
        let timeout: TimeInterval = kind == .useleth ? 900 : (kind == .xmrig ? 120 : 300)
        let warmStart = Date()
        while !Task.isCancelled, !skipBenchmarkStep, e.totalHashrate <= 0, Date().timeIntervalSince(warmStart) < timeout {
            benchmarkStatus = "\(label): warming up (\(Int(Date().timeIntervalSince(warmStart)))s)…"
            try? await Task.sleep(for: .seconds(1))
        }
        if skipBenchmarkStep {
            benchmarkStatus = "\(label): skipped"
            stopEngine()
            try? await Task.sleep(for: .seconds(3))
            return
        }
        guard !Task.isCancelled, e.totalHashrate > 0 else {
            benchmarkStatus = "\(label): no hashrate after \(Int(timeout))s – skipped"
            stopEngine()
            return
        }
        var cpu: [Double] = [], gpu: [Double] = [], watts: [Double] = []
        var hotSamples = 0, wattsUnreliable = false
        let sampleStart = Date()
        while !Task.isCancelled, !skipBenchmarkStep, Date().timeIntervalSince(sampleStart) < 75 {
            try? await Task.sleep(for: .seconds(5))
            if skipBenchmarkStep { break }
            cpu.append(e.hashrate(for: .cpu)); gpu.append(e.hashrate(for: .gpu))
            if system.isThermallyLimited { hotSamples += 1 }
            if system.onBattery || system.batteryCoveringWatts != nil { wattsUnreliable = true }
            if let now = system.systemWatts, let idle = system.idleBaselineWatts { watts.append(max(0, now - idle)) }
            benchmarkStatus = "\(label): measuring \(Format.hashrate(e.totalHashrate))"
        }
        guard !Task.isCancelled else { stopEngine(); return }
        if skipBenchmarkStep {
            benchmarkStatus = "\(label): skipped – earlier result kept"
            stopEngine()
            try? await Task.sleep(for: .seconds(3))
            return
        }
        // A step that ran mostly while macOS was throttling for heat measures the heat, not the Mac: keep the
        // earlier result and say so. (A hot M5 Max mining Ravencoin measured 12.8 MH/s against ~40 when cool.)
        if hotSamples * 4 > max(1, cpu.count) {
            throttledBenchmarkEngines.append("\(kind.displayName) on \(option.coinTag)")
            benchmarkStatus = "\(label): Mac too hot (thermal pressure \(system.thermalLabel.lowercased())) – earlier result kept"
            stopEngine()
            try? await Task.sleep(for: .seconds(5))
            return
        }
        let avg: ([Double]) -> Double = { $0.isEmpty ? 0 : $0.reduce(0, +) / Double($0.count) }
        // Drop the first third: hashrate is still settling right after warm-up. Power drops the first half:
        // the battery controller's system-load reading trails the real draw by up to ~30 s.
        let settle: ([Double]) -> [Double] = { Array($0.dropFirst($0.count / 3)) }
        let settleWatts: ([Double]) -> [Double] = { Array($0.dropFirst($0.count / 2)) }
        let cpuF = settings.cpuPowerFactor, gpuF = settings.gpuPowerFactor
        let measuredWatts: Double? = watts.isEmpty || wattsUnreliable ? benchmarks.results[option.engineAlgo]?.watts
            : avg(settleWatts(watts)) / max(0.1, scaledWatts(1, kind: kind, cpu: cpuF, gpu: gpuF))
        benchmarks.record(BenchmarkResult(cpuHashrate: avg(settle(cpu)) / cpuF, gpuHashrate: avg(settle(gpu)) / gpuF,
                                          watts: measuredWatts,
                                          date: Date(), coinTag: option.coinTag, fromLiveMining: false), for: option.engineAlgo)
        lastBenchmarkedOptions.append(option)
        stopEngine()
        try? await Task.sleep(for: .seconds(5)) // let power settle before the next engine
    }

    // MARK: - Earnings

    /// Measured (or estimated) watts charged to each running engine.
    var allocatedWatts: [EngineKind: Double] {
        let s = settings
        var estimates: [EngineKind: Double] = [:]
        for e in engines where e.isMining { estimates[e.kind] = ProfitPlanner.wattsEstimate(e.kind, settings: s) }
        let total = estimates.values.reduce(0, +)
        guard total > 0 else { return [:] }
        switch s.powerSource {
        case .manual:
            return estimates
        case .measuredTotal, .measuredIncremental:
            guard let measured = system.systemWatts else { return estimates }
            var watts = measured
            if s.powerSource == .measuredIncremental {
                guard let baseline = system.idleBaselineWatts else { return estimates }
                watts = max(0, measured - baseline)
            }
            return estimates.mapValues { watts * $0 / total }
        }
    }

    /// Two-word version for the dashboard tile.
    var powerSourceShort: String {
        switch settings.powerSource {
        case .manual: return "Estimated"
        case .measuredTotal: return system.systemWatts == nil ? "Estimated" : "Whole Mac"
        case .measuredIncremental:
            return system.systemWatts == nil || system.idleBaselineWatts == nil ? "Estimated" : "Measured above idle"
        }
    }

    var powerSourceDescription: String {
        switch settings.powerSource {
        case .manual: return "Manual estimates"
        case .measuredTotal:
            return system.systemWatts == nil ? "Sensor unavailable – using estimates" : "Measured whole-Mac power"
        case .measuredIncremental:
            if system.systemWatts == nil { return "Sensor unavailable – using estimates" }
            if system.idleBaselineWatts == nil { return "Learning idle baseline – using estimates for now" }
            return "Measured power above idle baseline (\(Format.watts(system.idleBaselineWatts)))"
        }
    }

    var earnings: EarningsSnapshot {
        let s = settings
        let watts = allocatedWatts
        var rows: [CoinEarnings] = []
        for e in engines {
            guard e.isMining, let job = e.job, let coin = job.option.coin else { continue }
            let hashrate = e.totalHashrate
            let keep = (1 - job.poolFeePercent / 100) * (1 - e.kind.devFeePercent / 100)
            var row = CoinEarnings(tag: coin.tag, name: coin.name, algorithm: coin.algorithm, engine: e.kind,
                                   hashrate: hashrate, coinsPerSecond: 0, priceUSD: nil, watts: watts[e.kind] ?? 0,
                                   networkHashrate: nil, blockReward: nil, dataSource: nil)
            if let m = profit.market(for: coin), let btc = profit.btcUSD {
                row.coinsPerSecond = m.coinsPerSecond(hashrate: hashrate, useDayAverages: false) * keep
                row.priceUSD = m.priceUSD(btcUSD: btc, useDayAverages: false)
                row.networkHashrate = m.networkHashrate
                row.blockReward = m.blockReward
                row.dataSource = "WhatToMine + CoinGecko"
            } else if let legacy = Coin(rawValue: coin.tag.lowercased()), let net = market.network[legacy] {
                row.coinsPerSecond = EarningsCalculator.coinsPerSecond(coin: legacy, hashrate: hashrate, network: net,
                                                                      poolFeePercent: job.poolFeePercent,
                                                                      devFeePercent: e.kind.devFeePercent)
                row.priceUSD = market.prices[legacy]
                row.networkHashrate = net.networkHashrate(for: legacy)
                row.blockReward = net.blockReward
                row.dataSource = net.source
            }
            rows.append(row)
        }
        return EarningsSnapshot(coins: rows, electricityUSDPerKWh: s.electricityUSDPerKWh,
                                totalWatts: watts.values.reduce(0, +))
    }
}

enum WalletValidator {
    private static let base58 = Set("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    /// Standard (4…), subaddress (8…) = 95 chars; integrated = 106 chars.
    static func isMonero(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard let first = a.first, first == "4" || first == "8" else { return false }
        return (a.count == 95 || a.count == 106) && a.allSatisfy { base58.contains($0) }
    }

    /// Ravencoin P2PKH addresses start with R and are 34 characters.
    static func isRavencoin(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        return a.first == "R" && a.count == 34 && a.allSatisfy { base58.contains($0) }
    }

    /// 0x + 40 hex characters (ETHW, Quai, Etica, …).
    static func isHex40(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespaces)
        return a.count == 42 && a.hasPrefix("0x") && a.dropFirst(2).allSatisfy(\.isHexDigit)
    }

    private static let bech32 = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l")

    private static func isBase58(_ a: String, first: Set<Character>, lengths: ClosedRange<Int>) -> Bool {
        guard let f = a.first, first.contains(f), lengths.contains(a.count) else { return false }
        return a.allSatisfy { base58.contains($0) }
    }

    private static func isBech32(_ a: String, prefix: String, lengths: ClosedRange<Int>) -> Bool {
        let lower = a.lowercased()
        guard lower.hasPrefix(prefix), lengths.contains(a.count), a == lower || a == a.uppercased() else { return false }
        return lower.dropFirst(prefix.count).allSatisfy { bech32.contains($0) }
    }

    /// Format check for an unMineable payout address in the chosen coin. nil = no opinion.
    /// Only a typo/wrong-coin guard: it never blocks mining, it only shows a warning.
    static func checkPayout(tag: String, address raw: String) -> Bool? {
        let a = raw.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return nil }
        if a.contains(" ") { return false }
        switch tag {
        case "DOGE": return isBase58(a, first: ["D", "A", "9"], lengths: 34...34)
        case "LTC":  return isBase58(a, first: ["L", "M", "3"], lengths: 33...34) || isBech32(a, prefix: "ltc1", lengths: 43...63)
        case "BTC":  return isBase58(a, first: ["1", "3"], lengths: 26...35) || isBech32(a, prefix: "bc1", lengths: 42...62)
        case "BCH":
            let body = a.lowercased().hasPrefix("bitcoincash:") ? String(a.dropFirst(12)) : a
            return isBech32(body, prefix: "q", lengths: 42...42) || isBech32(body, prefix: "p", lengths: 42...42)
                || isBase58(body, first: ["1", "3"], lengths: 26...35)
        case "TRX":  return isBase58(a, first: ["T"], lengths: 34...34)
        case "SOL":  return isBase58(a, first: Set(base58), lengths: 32...44)
        case "ADA":  return isBech32(a, prefix: "addr1", lengths: 58...120) ? true : nil
        case "DASH": return isBase58(a, first: ["X", "7"], lengths: 34...34)
        case "DGB":  return isBase58(a, first: ["D", "S"], lengths: 34...34) || isBech32(a, prefix: "dgb1", lengths: 43...63)
        case "ETC":  return isHex40(a)
        case "RVN":  return isRavencoin(a)
        case "ZEC":  return isBase58(a, first: ["t"], lengths: 35...35)
        default:     return nil
        }
    }

    /// nil = no opinion (format not checked for this coin).
    static func check(tag: String, address: String) -> Bool? {
        guard !address.isEmpty else { return nil }
        switch tag {
        case "XMR": return isMonero(address)
        case "RVN": return isRavencoin(address)
        case "ETHW", "QUAI", "ETI", "OCTA", "QKC": return isHex40(address)
        case "QTC": return address.hasPrefix("qz") && address.count >= 40 && !address.contains(" ")
        case "XEL": return address.hasPrefix("xel:") && address.count >= 40 && !address.contains(" ")
        case "ERG": return isBase58(address, first: ["9"], lengths: 51...51) ? true : (address.contains(" ") ? false : nil)
        // Transparent R… address or VerusID i… address (both 34 characters); LuckPool also takes zs1… private addresses.
        case "VRSC": return isBase58(address, first: ["R", "i"], lengths: 34...34) || isBech32(address, prefix: "zs1", lengths: 78...78)
        default: return address.contains(" ") ? false : nil
        }
    }
}
