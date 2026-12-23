import XCTest
@testable import MacDualMiner

final class EarningsCalculatorTests: XCTestCase {
    func testMoneroCoinsPerSecond() {
        // 10 kH/s against difficulty 1e12 (≈8.3 GH/s network) at 0.6 XMR reward, no fees:
        // 1e4 / 1e12 * 0.6 = 6e-9 XMR/s
        let net = NetworkStats(difficulty: 1e12, blockReward: 0.6, height: nil, source: "test")
        let cps = EarningsCalculator.coinsPerSecond(coin: .xmr, hashrate: 10_000, network: net, poolFeePercent: 0, devFeePercent: 0)
        XCTAssertEqual(cps, 6e-9, accuracy: 1e-15)
    }

    func testRavencoinUsesTwoToThe32() {
        let net = NetworkStats(difficulty: 1, blockReward: 1250, height: nil, source: "test")
        let cps = EarningsCalculator.coinsPerSecond(coin: .rvn, hashrate: 4_294_967_296, network: net, poolFeePercent: 0, devFeePercent: 0)
        XCTAssertEqual(cps, 1250, accuracy: 1e-9)
    }

    func testFeesAreApplied() {
        let net = NetworkStats(difficulty: 100, blockReward: 1, height: nil, source: "test")
        let cps = EarningsCalculator.coinsPerSecond(coin: .xmr, hashrate: 100, network: net, poolFeePercent: 1, devFeePercent: 1)
        XCTAssertEqual(cps, 0.99 * 0.99, accuracy: 1e-12)
    }

    func testRavencoinHalvings() {
        XCTAssertEqual(EarningsCalculator.ravencoinReward(atHeight: 100), 5000)
        XCTAssertEqual(EarningsCalculator.ravencoinReward(atHeight: 2_100_000), 2500)
        XCTAssertEqual(EarningsCalculator.ravencoinReward(atHeight: 4_588_318), 1250)
        XCTAssertEqual(EarningsCalculator.ravencoinReward(atHeight: 6_300_000), 625)
    }

    func testSnapshotNetAndBreakEven() {
        let xmr = CoinEarnings(tag: "XMR", name: "Monero", algorithm: .randomX, engine: .xmrig, hashrate: 1,
                               coinsPerSecond: 1e-6, priceUSD: 300, watts: 50, networkHashrate: 1, blockReward: 1, dataSource: "t")
        let snap = EarningsSnapshot(coins: [xmr], electricityUSDPerKWh: 0.20, totalWatts: 50)
        // gross: 3e-4 $/s → 25.92 $/day; power: 50 W × 24 h = 1.2 kWh × 0.20 = 0.24 $/day
        XCTAssertEqual(snap.gross(.day), 25.92, accuracy: 1e-9)
        XCTAssertEqual(snap.power(.day), 0.24, accuracy: 1e-9)
        XCTAssertEqual(snap.net(.day), 25.68, accuracy: 1e-9)
        XCTAssertEqual(snap.breakEvenUSDPerKWh!, 21.6, accuracy: 1e-9)
    }
}

final class ParsingTests: XCTestCase {
    func testKawpowHashrateLine() {
        XCTAssertEqual(KawpowController.parseMegahash("  6.31 MH/s | 123456 hashes | 0.1h"), 6.31)
        XCTAssertNil(KawpowController.parseMegahash("[STRATUM] Subscribed"))
    }

    func testKawpowProgressAndHeight() {
        XCTAssertEqual(KawpowController.parseProgress("  [##########----------]  45.0% (12s)"), 45.0)
        XCTAssertEqual(KawpowController.parseHeight("  Height: 4588318, Epoch: 611"), 4588318)
        XCTAssertEqual(KawpowController.parseHeight("  ⛏️  MINING block 4588319..."), 4588319)
    }

    func testRavencoinStatsParsers() {
        let blockbook: [String: Any] = ["backend": ["blocks": 4588318, "difficulty": "123456.78"]]
        XCTAssertEqual(MarketDataService.parseRavencoin(blockbook)?.0, 123456.78)
        XCTAssertEqual(MarketDataService.parseRavencoin(blockbook)?.1, 4588318)
        let insight: [String: Any] = ["info": ["difficulty": 98765.4, "blocks": 10]]
        XCTAssertEqual(MarketDataService.parseRavencoin(insight)?.0, 98765.4)
        XCTAssertEqual(MarketDataService.parseRavencoin(NSNumber(value: 42.5))?.0, 42.5)
    }

    func testWalletValidation() {
        XCTAssertTrue(WalletValidator.isRavencoin("RXissQPZ7cGpZf8sKAzaa7BjF6PhKHHAYn"))
        XCTAssertFalse(WalletValidator.isRavencoin("1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2x"))
        let xmr = "4" + String(repeating: "A", count: 94)
        XCTAssertTrue(WalletValidator.isMonero(xmr))
        XCTAssertFalse(WalletValidator.isMonero("4short"))
    }

    func testSettingsLoadKeepsDefaultsForMissingKeys() {
        let data = Data(#"{"xmrWallet":"abc","cpuPreset":"full"}"#.utf8)
        let s = MinerSettings.load(from: data)
        XCTAssertEqual(s.xmrWallet, "abc")
        XCTAssertEqual(s.cpuPreset, .full)
        XCTAssertEqual(s.rvnPool, MinerSettings().rvnPool)
    }

    func testXMRigConfigThreadsFollowCPUPowerLevel() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.cpuPowerLevel = 7
        s.wallets["ZEPH"] = "ZEPHwallet"
        let hw = HardwareInfo(chipName: "Apple M5 Max", totalCores: 18, superCores: 6, performanceCores: 12, gpuName: "M5 Max", memoryGB: 48)
        let job = s.job(for: MiningOption(engine: .xmrig, coinTag: "ZEPH"))!
        let config = XMRigController.makeConfig(job: job, settings: s, hardware: hw, port: 1, token: "t")
        let cpu = config["cpu"] as? [String: Any]
        XCTAssertEqual((cpu?["rx"] as? [Int])?.count, 13)          // 18 × 0.7 = 12.6 → 13
        let pool = (config["pools"] as? [[String: Any]])?.first
        XCTAssertEqual(pool?["url"] as? String, "zeph.kryptex.network:7030")
        XCTAssertEqual(pool?["user"] as? String, "ZEPHwallet/m5max")
        XCTAssertEqual(pool?["algo"] as? String, "rx/0")
        XCTAssertNil(pool?["coin"])
        XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: config))
    }
}

final class EngineParsingTests: XCTestCase {
    @MainActor func testEthminerHashrateAndShares() {
        let e = EthminerController()
        e.parse("m 22:06:20 0:00 A0 41.56 Mh - cl0 41.56")
        XCTAssertEqual(e.meter.latest!, 41_560_000, accuracy: 1)
        e.parse("m 11:27:50 0:01 A12:R1 32.57 Mh - cl0 32.57")
        XCTAssertEqual(e.acceptedShares, 12)
        XCTAssertEqual(e.rejectedShares, 1)
    }

    func testEthminerPoolURLEncodesKryptexSlash() {
        let job = MiningJob(option: MiningOption(engine: .ethminer, coinTag: "ETHW"), poolAddress: "ethw.kryptex.network:7034",
                            tls: false, poolFeePercent: 1, login: "0xabc/m5max", worker: "m5max")
        XCTAssertEqual(EthminerController.poolURL(for: job), "stratum://0xabc%2Fm5max:m5max@ethw.kryptex.network:7034")
    }

    @MainActor func testUselethStatusLine() {
        let u = UselethController()
        u.parse("[2024-11-24 11:20:52][STATUS] CPU[ 7436837 h/s :: 1155 s/a :: 371841 h/s/t :: 20 t :: 64 sz :: 56.74 GB/s ] GPU[ 31982661 h/s :: 268 s/a :: 128 sz :: 244.0 GB/s ]")
        XCTAssertEqual(u.cpuMeter.latest, 7_436_837)
        XCTAssertEqual(u.gpuMeter.latest, 31_982_661)
    }

    @MainActor func testUselethCountsSubmittedShares() {
        let u = UselethController()
        u.parse("[2026-10-23 05:10:59][acct/m5max@ethw.kryptex.network:7034(0)][SUBMIT] epoch:34b header:304b hash:0000 nonce:2d450000048a04b7 difficulty:4.88874/0.49999")
        XCTAssertEqual(u.acceptedShares, 1)
        // A failed submit moves that share from submitted to rejected.
        u.parse("[2026-10-23 05:11:40][SUBMIT] JOB NOT FOUND")
        XCTAssertEqual(u.acceptedShares, 0)
        XCTAssertEqual(u.rejectedShares, 1)
    }

    func testUselethArguments() {
        let job = MiningJob(option: MiningOption(engine: .useleth, coinTag: "ETHW"), poolAddress: "ethw.kryptex.network:7034",
                            tls: false, poolFeePercent: 1, login: "acct/mac", worker: "mac")
        XCTAssertEqual(UselethController.arguments(for: job, threads: 13).prefix(3), ["acct/mac@ethw.kryptex.network:7034", "-t", "13"])
    }
}

final class ProfitTests: XCTestCase {
    private func market(_ tag: String, _ algo: String, nethash: Double, reward: Double, blockTime: Double, btc: Double, vol: Double = 10) -> CoinMarket {
        CoinMarket(tag: tag, name: tag, algorithm: algo, blockTime: blockTime, blockReward: reward, blockReward24: nil,
                   networkHashrate: nethash, exchangeRateBTC: btc, exchangeRateBTC24: nil, volumeBTC: vol, lagging: false)
    }

    func testWhatToMineParsing() {
        let json = #"{"coins":{"Monero":{"tag":"XMR","algorithm":"RandomX","block_time":"124.0","block_reward":0.6,"nethash":6000000000,"exchange_rate":0.0074,"exchange_rate_vol":55.4,"lagging":false},"Nicehash-RandomX":{"tag":"NICEHASH","algorithm":"RandomX","block_time":"1","block_reward":1,"nethash":1,"exchange_rate":1}}}"#
        let parsed = WhatToMineParser.parse(Data(json.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed.first?.tag, "XMR")
        XCTAssertEqual(parsed.first?.blockTime, 124)
    }

    func testCoinsPerSecondUsesNetworkShare() {
        let m = market("XMR", "RandomX", nethash: 6e9, reward: 0.6, blockTime: 120, btc: 0.0075)
        // 9 kH/s of 6 GH/s = 1.5e-6 share × 0.6 XMR / 120 s
        XCTAssertEqual(m.coinsPerSecond(hashrate: 9_000, useDayAverages: true), 7.5e-9, accuracy: 1e-15)
    }

    private func inputs(_ s: MinerSettings) -> ProfitInputs {
        ProfitInputs(
            settings: s,
            markets: ["XMR": market("XMR", "RandomX", nethash: 6e9, reward: 0.6, blockTime: 120, btc: 0.0075),
                      "RVN": market("RVN", "KawPow", nethash: 4e13, reward: 1250, blockTime: 60, btc: 0.000018),
                      "QUAI": market("QUAI", "KawPow", nethash: 1e13, reward: 10, blockTime: 10, btc: 0.0001),
                      "ETHW": market("ETHW", "Ethash", nethash: 2.7e12, reward: 2, blockTime: 13, btc: 0.000003, vol: 0.1)],
            btcUSD: 80_000,
            estimates: [EngineAlgo(.xmrig, .randomX): HashrateEstimate(cpu: 9_000, gpu: 0, watts: 50, source: .benchmark, note: nil),
                        EngineAlgo(.kawpow, .kawPow): HashrateEstimate(cpu: 0, gpu: 14e6, watts: 60, source: .reference, note: nil),
                        EngineAlgo(.ethminer, .ethash): HashrateEstimate(cpu: 0, gpu: 41e6, watts: 60, source: .reference, note: nil),
                        EngineAlgo(.useleth, .ethash): HashrateEstimate(cpu: 8e6, gpu: 33e6, watts: 110, source: .reference, note: nil)],
            installed: Set(EngineKind.allCases))
    }

    func testRankingFlagsLiquidityAndMissingWallets() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["XMR": "4wallet", "RVN": "Rwallet"]
        let ranked = ProfitPlanner.rank(inputs(s))
        let byID = Dictionary(uniqueKeysWithValues: ranked.map { ($0.id, $0) })
        XCTAssertEqual(byID["xmrig:XMR"]?.status, .ready)
        XCTAssertEqual(byID["kawpow:QUAI"]?.status, .needsSetup("Needs your QUAI wallet"))
        XCTAssertEqual(byID["ethminer:ETHW"]?.status, .lowLiquidity)
        XCTAssertEqual(byID["kawpow:NEOX"]?.status, .noMarketData)
        XCTAssertTrue(ranked.first!.isEligible)
    }

    func testBestPlanUsesKryptexAccountAndPicksBetterKawPowCoin() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["XMR": "4wallet", "RVN": "Rwallet"]
        s.kryptexAccount = "vincent"
        let plan = ProfitPlanner.bestPlan(ProfitPlanner.rank(inputs(s)), skipUnprofitable: false)
        XCTAssertEqual(plan.option(on: .cpu)?.id, "xmrig:XMR")
        XCTAssertEqual(plan.option(on: .gpu)?.id, "kawpow:QUAI")   // QUAI earns more than RVN in this fixture
        XCTAssertEqual(s.job(for: MiningOption(engine: .kawpow, coinTag: "QUAI"))?.login, "vincent/m5max")
    }

    func testNewKawPowAndEthashCoinsHaveReadyPools() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["XNA": "Nwallet", "NEOX": "Gwallet", "OCTA": "0xwallet"]
        let xna = s.job(for: MiningOption(engine: .kawpow, coinTag: "XNA"))
        XCTAssertEqual(xna?.poolAddress, "xna.kryptex.network:7024")
        XCTAssertEqual(xna?.login, "Nwallet/m5max")
        let neox = s.job(for: MiningOption(engine: .kawpow, coinTag: "NEOX"))
        XCTAssertEqual(neox?.poolAddress, "veinpool.fr:3160")
        XCTAssertEqual(neox?.login, "Gwallet.m5max")
        XCTAssertEqual(s.job(for: MiningOption(engine: .ethminer, coinTag: "OCTA"))?.poolAddress, "octa.kryptex.network:7032")
        XCTAssertEqual(CoinCatalog.coin("RVN")?.pools.map(\.id), ["2miners", "kryptex"])
    }

    func testHysteresis() {
        XCTAssertFalse(ProfitPlanner.shouldSwitch(currentNet: 1.00, bestNet: 1.05, marginPercent: 10))
        XCTAssertTrue(ProfitPlanner.shouldSwitch(currentNet: 1.00, bestNet: 1.20, marginPercent: 10))
        XCTAssertTrue(ProfitPlanner.shouldSwitch(currentNet: -0.10, bestNet: 0.05, marginPercent: 10))
        XCTAssertFalse(ProfitPlanner.shouldSwitch(currentNet: 0.5, bestNet: 0.4, marginPercent: 10))
    }

    func testPowerLevels() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.cpuPowerLevel = 10
        XCTAssertEqual(s.cpuThreads(totalCores: 18), 18)
        s.cpuPowerLevel = 1
        XCTAssertEqual(s.cpuThreads(totalCores: 18), 2)
        s.gpuPowerLevel = 5
        XCTAssertEqual(s.gpuPowerFactor, 0.5)
        s.gpuWattsEstimate = 60
        XCTAssertEqual(ProfitPlanner.wattsEstimate(.kawpow, settings: s), 30)
    }

    func testReferenceLookupPrefersExactChip() {
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M5 Max", engine: .xmrig)?.hashrate, 8_910)
        XCTAssertNil(ReferenceHashrates.lookup(chip: "Apple M5", engine: .xmrig))
    }
}

final class MinerProcessTests: XCTestCase {
    /// Regression test for the 0.2.0 crash on launch (infinite recursion setting the duty cycle).
    @MainActor func testDutyCycleClampsWithoutRecursing() {
        let p = MinerProcess(name: "test")
        p.dutyCycle = 0.5
        XCTAssertEqual(p.dutyCycle, 0.5)
        p.dutyCycle = 0.5            // same value again: no-op
        p.dutyCycle = 5
        XCTAssertEqual(p.dutyCycle, 1)
        p.dutyCycle = 0
        XCTAssertEqual(p.dutyCycle, 0.1)
    }
}

final class UpdateAndHistoryTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertLessThan(AppVersion("0.2.1")!, AppVersion("0.3.0")!)
        XCTAssertLessThan(AppVersion("0.2.9")!, AppVersion("0.2.10")!)
        XCTAssertEqual(AppVersion("v1.0")!, AppVersion("1.0.0")!)
        XCTAssertFalse(AppVersion("0.3.0")! < AppVersion("0.3.0")!)
        XCTAssertNil(AppVersion("beta"))
    }

    func testReleaseParsing() {
        let json = #"{"tag_name":"v0.3.0","name":"MacDualMiner v0.3.0","html_url":"https://github.com/becomethesolution/macdualminer/releases/tag/v0.3.0","body":"notes","published_at":"2026-10-20T20:00:00Z","assets":[{"name":"MacDualMiner-0.3.0.zip","browser_download_url":"https://github.com/x/y/releases/download/v0.3.0/MacDualMiner-0.3.0.zip"}]}"#
        let info = ReleaseInfo.parse(Data(json.utf8))
        XCTAssertEqual(info?.version, "0.3.0")
        XCTAssertEqual(info?.zipURL?.lastPathComponent, "MacDualMiner-0.3.0.zip")
        XCTAssertNotNil(info?.publishedAt)
    }

    @MainActor func testHistoryRateLimitsAndTrims() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).json")
        let h = EarningsHistory(url: url, interval: 30, retention: 3600)
        let t0 = Date()
        h.record(EarningsSample(date: t0, watts: 100, grossPerDay: 1, netPerDay: 0.5, cpuHashrate: 1, gpuHashrate: 1))
        h.record(EarningsSample(date: t0.addingTimeInterval(10), watts: 100, grossPerDay: 1, netPerDay: 0.5, cpuHashrate: 1, gpuHashrate: 1))
        XCTAssertEqual(h.samples.count, 1)              // 10 s later: skipped
        h.record(EarningsSample(date: t0.addingTimeInterval(4000), watts: 50, grossPerDay: 2, netPerDay: 1, cpuHashrate: 1, gpuHashrate: 1))
        XCTAssertEqual(h.samples.count, 1)              // first one fell out of the 1 h window
        XCTAssertEqual(h.samples.first?.watts, 50)
        let reloaded = EarningsHistory(url: url, interval: 30, retention: 24 * 3600)
        XCTAssertFalse(reloaded.samples.isEmpty)        // persisted to disk
    }

    func testEngineAlgoKeysAndLegacyBenchmarks() {
        XCTAssertEqual(EngineAlgo(key: "xmrig:GhostRider"), EngineAlgo(.xmrig, .ghostRider))
        XCTAssertEqual(EngineAlgo(key: "xmrig"), EngineAlgo(.xmrig, .randomX))   // 0.2.x benchmark files
        XCTAssertEqual(MiningOption(engine: .xmrig, coinTag: "RTM").engineAlgo, EngineAlgo(.xmrig, .ghostRider))
        XCTAssertTrue(EngineAlgo.all.contains(EngineAlgo(.xmrig, .ghostRider)))
    }

    func testGhostRiderConfig() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.cpuPowerLevel = 5
        s.wallets["RTM"] = "RTMwallet"
        s.poolChoice["RTM"] = "custom"
        s.customPools["RTM"] = CustomPool(address: "rtm.example.com:4444", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}")
        let job = s.job(for: MiningOption(engine: .xmrig, coinTag: "RTM"))!
        let hw = HardwareInfo(chipName: "Apple M5 Max", totalCores: 18, superCores: 6, performanceCores: 12, gpuName: "M5 Max", memoryGB: 128)
        let config = XMRigController.makeConfig(job: job, settings: s, hardware: hw, port: 1, token: "t")
        let pool = (config["pools"] as? [[String: Any]])?.first
        XCTAssertEqual(pool?["algo"] as? String, "gr")
        XCTAssertEqual(pool?["user"] as? String, "RTMwallet.m5max")
        XCTAssertEqual((config["cpu"] as? [String: Any])?["max-threads-hint"] as? Int, 50)
    }

    func testMachineDetailLine() {
        let hw = HardwareInfo(chipName: "Apple M5 Max", totalCores: 18, superCores: 6, performanceCores: 12, gpuName: "Apple M5 Max",
                              memoryGB: 128, computerName: "Ram's MacBook Pro", modelName: "MacBook Pro (16-inch, 2026)",
                              modelIdentifier: "Mac17,6", gpuCores: 40)
        XCTAssertEqual(hw.detailLine, "MacBook Pro (16-inch, 2026) (Mac17,6) · Apple M5 Max · 18 CPU cores (6 + 12) · 40-core GPU · 128 GB")
    }
}

final class HardwareTests: XCTestCase {
    func testCoreBreakdownUsesClusterNames() {
        var m5 = HardwareInfo(chipName: "Apple M5 Max", totalCores: 18, superCores: 6, performanceCores: 12, gpuName: "", memoryGB: 128)
        m5.level0Name = "Super"; m5.level1Name = "Performance"
        XCTAssertEqual(m5.coreBreakdown, "18 cores (6 super + 12 performance)")
        let m4 = HardwareInfo(chipName: "Apple M4", totalCores: 10, superCores: 4, performanceCores: 6, gpuName: "", memoryGB: 32)
        XCTAssertEqual(m4.coreBreakdown, "10 cores (4 performance + 6 efficiency)")
    }

    func testDefaultWorkerName() {
        let hw = HardwareInfo(chipName: "Apple M5 Max", totalCores: 18, superCores: 6, performanceCores: 12, gpuName: "", memoryGB: 128,
                              computerName: "Ram's MacBook Pro")
        XCTAssertEqual(hw.defaultWorkerName, "RamsMacBookPro")
        var s = MinerSettings()
        s.workerName = "  rig1 "
        XCTAssertEqual(s.effectiveWorkerName, "rig1")
    }

    func testReferenceLookupIsExactChip() {
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M4", engine: .xmrig)?.hashrate, 3_510)
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M4 Max", engine: .xmrig)?.hashrate, 8_390)
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M4 Pro", engine: .xmrig)?.hashrate, 6_205)
        XCTAssertNil(ReferenceHashrates.lookup(chip: "Apple M3 Pro", engine: .xmrig))
        // t=158's Mac mini is an M2 Pro; a plain M2 must not borrow its 12-core number.
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M2 Pro", engine: .xmrig)?.hashrate, 4_436)
        XCTAssertNil(ReferenceHashrates.lookup(chip: "Apple M2", engine: .xmrig))
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M2 Max", engine: .ethminer)?.hashrate, 19_870_000)
        XCTAssertEqual(ReferenceHashrates.lookup(chip: "Apple M5 Max", engine: .verus)?.hashrate, 49_190_000)
        XCTAssertNil(ReferenceHashrates.lookup(chip: "Apple M4 Max", engine: .verus))
    }
}

final class LossRuleTests: XCTestCase {
    private func row(_ id: String, net: Double, power: Double = 0.2) -> RankedOption {
        let option = MiningOption(id: id)!
        return RankedOption(option: option, coinName: option.coinTag, algorithm: option.engineAlgo.algorithm,
                            estimate: HashrateEstimate(cpu: 1, gpu: 1, watts: 50, source: .live, note: nil),
                            coinsPerDay: 1, priceUSD: 1, grossUSDPerDay: net + power, powerUSDPerDay: power,
                            watts: 50, volumeBTC: 10, feePercent: 1, status: .ready, experimental: false)
    }

    func testLosingGPUIsLeftIdle() {
        let ranked = [row("xmrig:XMR", net: 0.135), row("kawpow:RVN", net: -0.185), row("ethminer:ETHW", net: -0.2)]
        let plan = ProfitPlanner.bestPlan(ranked, skipUnprofitable: true)
        XCTAssertEqual(plan.options.map(\.id), ["xmrig:XMR"])
        XCTAssertEqual(plan.netUSDPerDay, 0.135, accuracy: 1e-9)
        XCTAssertEqual(ProfitPlanner.losingDevices(ranked), [.gpu])
        // Old behaviour still available
        XCTAssertEqual(ProfitPlanner.bestPlan(ranked, skipUnprofitable: false).options.count, 2)
    }

    func testEverythingLosingGivesEmptyPlan() {
        let ranked = [row("xmrig:XMR", net: -0.01), row("kawpow:RVN", net: -0.1)]
        XCTAssertTrue(ProfitPlanner.bestPlan(ranked, skipUnprofitable: true).options.isEmpty)
    }
}

final class BenchmarkFileTests: XCTestCase {
    func testLegacyFileDropsLiveReadingsKeepsDedicatedBenchmarks() {
        let legacy = #"{"xmrig":{"cpuHashrate":2700,"gpuHashrate":0,"date":"2026-10-20T22:40:00Z","coinTag":"XMR","fromLiveMining":true},"kawpow":{"cpuHashrate":0,"gpuHashrate":33260000,"date":"2026-10-20T22:40:00Z","coinTag":"RVN","fromLiveMining":false}}"#
        let decoded = BenchmarkStore.decode(Data(legacy.utf8))
        XCTAssertNil(decoded[EngineAlgo(.xmrig, .randomX)])
        XCTAssertNil(decoded[EngineAlgo(.kawpow, .kawPow)])   // may hold the first-batch spike
    }

    func testVersion2FileKeepsDedicatedBenchmarks() {
        let v2 = #"{"version":2,"results":{"xmrig:RandomX":{"cpuHashrate":8900,"gpuHashrate":0,"date":"2026-10-20T22:40:00Z","coinTag":"XMR","fromLiveMining":false}}}"#
        XCTAssertEqual(BenchmarkStore.decode(Data(v2.utf8))[EngineAlgo(.xmrig, .randomX)]?.cpuHashrate, 8_900)
    }

    /// 0.5.1 and earlier blended live readings taken while macOS throttled the chip into the benchmark.
    func testLiveLearnedEntriesDroppedBeforeVersion4() {
        let body = #"{"kawpow:KawPow":{"cpuHashrate":0,"gpuHashrate":19690000,"date":"2026-11-07T17:30:00Z","coinTag":"RVN","fromLiveMining":true}}"#
        XCTAssertNil(BenchmarkStore.decode(Data(#"{"version":3,"results":\#(body)}"#.utf8))[EngineAlgo(.kawpow, .kawPow)])
        XCTAssertNotNil(BenchmarkStore.decode(Data(#"{"version":4,"results":\#(body)}"#.utf8))[EngineAlgo(.kawpow, .kawPow)])
    }

    func testVersion2DropsKawpowVersion3KeepsIt() {
        let body = #"{"kawpow:KawPow":{"cpuHashrate":0,"gpuHashrate":191000000,"date":"2026-10-20T23:10:00Z","coinTag":"RVN","fromLiveMining":false}}"#
        XCTAssertNil(BenchmarkStore.decode(Data(#"{"version":2,"results":\#(body)}"#.utf8))[EngineAlgo(.kawpow, .kawPow)])
        XCTAssertNotNil(BenchmarkStore.decode(Data(#"{"version":3,"results":\#(body)}"#.utf8))[EngineAlgo(.kawpow, .kawPow)])
    }
}

final class KawpowParsingTests: XCTestCase {
    func testFirstBatchOfAJobIsIgnored() {
        XCTAssertFalse(KawpowController.isSettledSample("  16169.29 MH/s | 65536 hashes | 0.0h"))
        XCTAssertTrue(KawpowController.isSettledSample("  42.24 MH/s | 340852736 hashes | 0.0h"))
        XCTAssertTrue(KawpowController.isSettledSample("  42.24 MH/s"))
    }
}

final class AppearanceSettingTests: XCTestCase {
    func testOldFollowMacOSSettingBecomesSystem() {
        XCTAssertEqual(MinerSettings.load(from: Data(#"{"darkInterface":false}"#.utf8)).appearance, .system)
        XCTAssertEqual(MinerSettings.load(from: Data(#"{"darkInterface":true}"#.utf8)).appearance, .dark)
        XCTAssertEqual(MinerSettings.load(from: Data(#"{"darkInterface":false,"appearance":"light"}"#.utf8)).appearance, .light)
        XCTAssertEqual(MinerSettings().appearance, .dark)
    }
}

@MainActor
final class MeasuredPowerTests: XCTestCase {
    func testMeasuredWattsReachAFreshBenchmark() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bench-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BenchmarkStore(url: url)
        let pair = EngineAlgo(.xmrig, .randomX)
        store.record(BenchmarkResult(cpuHashrate: 7_630, gpuHashrate: 0, watts: nil, date: Date(), coinTag: "XMR",
                                     fromLiveMining: false), for: pair)
        let live = BenchmarkResult(cpuHashrate: 7_700, gpuHashrate: 0, watts: 91, date: Date(), coinTag: "XMR", fromLiveMining: true)
        store.recordMeasuredWatts(91, live: live, for: pair)
        XCTAssertEqual(store.results[pair]?.watts, 91)
        XCTAssertEqual(store.results[pair]?.cpuHashrate, 7_630)       // the benchmark's hashrate is kept
        store.recordMeasuredWatts(81, live: live, for: pair)
        XCTAssertEqual(store.results[pair]?.watts, 86)                // later readings blend in
        XCTAssertEqual(BenchmarkStore(url: url).results[pair]?.watts, 86) // and are saved
    }
}

final class ChargerReadingTests: XCTestCase {
    func testRatedWattsFromAdapterName() {
        XCTAssertEqual(ChargerReading.ratedWatts(in: "140W USB-C Power Adapter"), 140)
        XCTAssertEqual(ChargerReading.ratedWatts(in: "96W USB-C Power Adapter"), 96)
        XCTAssertNil(ChargerReading.ratedWatts(in: "USB-C Hub"))
    }

    func testUnderDelivering() {
        XCTAssertTrue(ChargerReading(watts: 94, name: "140W USB-C Power Adapter", ratedWatts: 140).isUnderDelivering)
        XCTAssertFalse(ChargerReading(watts: 140, name: "140W USB-C Power Adapter", ratedWatts: 140).isUnderDelivering)
        XCTAssertFalse(ChargerReading(watts: 79, name: nil, ratedWatts: nil).isUnderDelivering)
    }
}

final class QuantusTests: XCTestCase {
    @MainActor func testParsesSpeedSharesAndLoginFailure() {
        let q = QuantusController()
        q.parse("[2026-11-09T11:32:31Z INFO  miner_service::stratum] ✅ Logged in to the pool")
        XCTAssertEqual(q.phase, "Logged in – waiting for work")
        q.parse("[2026-11-09T11:32:41Z INFO  miner_service::stratum] speed: 108.75 MH/s | shares accepted 8 rejected 0")
        XCTAssertEqual(q.displayHashrate ?? 0, 108_750_000, accuracy: 1)
        XCTAssertEqual(q.acceptedShares, 8)
        q.parse("[2026-11-09T11:32:41Z INFO  miner_service::stratum] accepted (9/9) job 841627ac_100000000 (94 ms)")
        XCTAssertEqual(q.acceptedShares, 9)
        q.parse("[2026-11-09T11:32:42Z WARN  miner_service::stratum] rejected (1/10) job 841627ac: Invalid nonce")
        XCTAssertEqual(q.rejectedShares, 1)
        // An empty window doesn't record a zero hashrate.
        q.parse("[2026-11-09T11:33:41Z INFO  miner_service::stratum] speed: 0.00 H/s | shares accepted 9 rejected 1")
        XCTAssertEqual(q.displayHashrate ?? 0, 108_750_000, accuracy: 1)
        q.parse("[2026-11-09T11:34:00Z ERROR miner_cli] pool rejected the login: Invalid wallet address (expected qz...)")
        XCTAssertTrue(q.phase.contains("check your QTC address"))
    }

    func testJobAndArguments() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["QTC": "qzWallet"]
        let job = s.job(for: MiningOption(engine: .quantus, coinTag: "QTC"))
        XCTAssertEqual(job?.poolAddress, "veinpool.fr:3040")
        XCTAssertEqual(job?.login, "qzWallet.m5max")
        XCTAssertEqual(QuantusController.arguments(for: job!),
                       ["pool", "--url", "veinpool.fr:3040", "--user", "qzWallet.m5max", "--pass", "x",
                        "--gpu-devices", "1", "--cpu-workers", "0"])
        XCTAssertEqual(MiningOption(engine: .quantus, coinTag: "QTC").engineAlgo, EngineAlgo(.quantus, .qpow))
    }

    func testMarketFromVeinPoolAndCoinGecko() throws {
        let pools: [String: Any] = ["pools": [
            ["id": "qubit1", "coin": ["symbol": "QTC", "algorithm": "QHash"], "networkStats": ["networkDifficulty": 1.0, "blockReward": 1.0]],
            ["id": "qtc1", "coin": ["symbol": "QTC", "algorithm": "QPoW (Poseidon2)"],
             "networkStats": ["networkDifficulty": 463023878945693.0, "blockReward": 0.30430123812]],
        ]]
        let price: [String: Any] = ["quantus": ["btc": 0.00078189, "btc_24h_vol": 16.2]]
        let m = try XCTUnwrap(PoolMarketParser.markets(pools: pools, price: price)["QTC|QPoW"])
        XCTAssertEqual(m.tag, "QTC")
        XCTAssertEqual(m.algorithm, "QPoW")
        XCTAssertEqual(m.volumeBTC, 16.2)
        // 111 MH/s: hashrate × reward / difficulty per second ≈ 0.0063 QTC/day.
        let perDay = m.coinsPerSecond(hashrate: 111e6, useDayAverages: false) * 86_400
        XCTAssertEqual(perDay, 111e6 * 0.30430123812 / 463023878945693.0 * 86_400, accuracy: 1e-9)
        XCTAssertTrue(PoolMarketParser.markets(pools: pools, price: nil).isEmpty)
    }
}

final class XelisAndSalviumTests: XCTestCase {
    @MainActor func testXelisParsesSpeedAndShares() {
        let x = XelisController()
        x.parse("[2026-11-09] (06:38:18.140) INFO            xelis_miner::stratum > Logged in to the pool")
        XCTAssertEqual(x.phase, "Logged in – waiting for work")
        x.parse("[2026-11-09] (06:38:28.024) INFO            xelis_miner::stratum > speed: 9.20 KH/s | shares accepted 3 rejected 0")
        XCTAssertEqual(x.displayHashrate ?? 0, 9_200, accuracy: 0.1)
        XCTAssertEqual(x.acceptedShares, 3)
        x.parse("[2026-11-09] (06:38:28.399) INFO            xelis_miner::stratum > accepted (4/4) job 9459ac77 (98 ms)")
        XCTAssertEqual(x.acceptedShares, 4)
        x.parse("[2026-11-09] (06:40:00.000) ERROR           xelis_miner::stratum > pool rejected the login: Invalid Xelis address (expected xel:…)")
        XCTAssertTrue(x.phase.contains("check your XEL address"))
    }

    func testXelisJobAndArguments() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["XEL": "xel:abc"]
        let job = s.job(for: MiningOption(engine: .xelis, coinTag: "XEL"))
        XCTAssertEqual(job?.poolAddress, "veinpool.fr:3120")
        XCTAssertEqual(job?.login, "xel:abc")
        XCTAssertEqual(XelisController.arguments(for: job!, threads: 18),
                       ["--pool-url", "veinpool.fr:3120", "--pool-user", "xel:abc", "--pool-pass", "x", "--worker", "m5max",
                        "--num-threads", "18", "--disable-interactive-mode", "--disable-ascii-art", "--disable-file-logging", "--disable-log-color"])
        XCTAssertEqual(MiningOption(engine: .xelis, coinTag: "XEL").engineAlgo, EngineAlgo(.xelis, .xelisV3))
        XCTAssertFalse(CoinCatalog.unsupported.contains { $0.tag == "XEL" })
    }

    func testSalviumUsesXMRigOnVeinWithPoolMarketData() throws {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["SAL": "SaLvWallet"]
        let job = s.job(for: MiningOption(engine: .xmrig, coinTag: "SAL"))
        XCTAssertEqual(job?.poolAddress, "veinpool.fr:3100")
        XCTAssertEqual(job?.login, "SaLvWallet.m5max")
        XCTAssertEqual(CoinCatalog.coin("SAL")?.xmrigAlgo, "rx/0")
        let pools: [String: Any] = ["pools": [
            ["id": "sal1", "coin": ["symbol": "SAL", "algorithm": "RandomX"],
             "networkStats": ["networkDifficulty": 135132363.0, "blockReward": 73.16451546]],
        ]]
        let price: [String: Any] = ["salvium": ["btc": 9.432e-09, "btc_24h_vol": 0.509]]
        let m = try XCTUnwrap(PoolMarketParser.markets(pools: pools, price: price)["SAL|RandomX"])
        XCTAssertEqual(m.coinsPerSecond(hashrate: 8_430, useDayAverages: false) * 86_400,
                       8_430 * 73.16451546 / 135132363.0 * 86_400, accuracy: 1e-9)
    }
}

final class PayoutRouteTests: XCTestCase {
    func testQuantusAndEthereumPoWThroughUnmineablePayInDoge() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.unmineablePayoutCoin = "DOGE"
        s.unmineableAddress = "D8testDogeAddress000000000000000000"
        s.poolChoice = ["QTC": "unmineable", "ETHW": "unmineable"]
        let qtc = s.job(for: MiningOption(engine: .quantus, coinTag: "QTC"))
        XCTAssertEqual(qtc?.poolAddress, "quantus.unmineable.com:3333")
        XCTAssertEqual(qtc?.login, "DOGE:D8testDogeAddress000000000000000000.m5max")
        let ethw = s.job(for: MiningOption(engine: .ethminer, coinTag: "ETHW"))
        XCTAssertEqual(ethw?.poolAddress, "ethash.unmineable.com:3333")
        XCTAssertEqual(ethw?.login, "DOGE:D8testDogeAddress000000000000000000.m5max")
    }

    func testXelisOnKryptexUsesTheKryptexAccount() {
        var s = MinerSettings()
        s.workerName = "m5max"
        s.kryptexAccount = "vincent"
        s.poolChoice = ["XEL": "kryptex"]
        let job = s.job(for: MiningOption(engine: .xelis, coinTag: "XEL"))
        XCTAssertEqual(job?.poolAddress, "xel.kryptex.network:7019")
        XCTAssertEqual(job?.login, "vincent/m5max")
    }
}

final class OptimizedModeTests: XCTestCase {
    func testOptimizedModeIsOffByDefaultAndSurvivesOldSettingsFiles() throws {
        XCTAssertFalse(MinerSettings().optimizedMode)
        // A settings file from 0.5.7 or earlier has no optimizedMode key.
        let old = try JSONSerialization.data(withJSONObject: ["startMiningOnLaunch": true])
        let s = MinerSettings.load(from: old)
        XCTAssertFalse(s.optimizedMode)
        XCTAssertTrue(s.startMiningOnLaunch)
        var on = MinerSettings(); on.optimizedMode = true
        XCTAssertTrue(MinerSettings.load(from: try JSONEncoder().encode(on)).optimizedMode)
    }

    func testQuietIntervalsAreSlowerButKeepThermalAndBatteryPausesResponsive() {
        XCTAssertGreaterThan(OptimizedMode.quietSensorInterval, OptimizedMode.normalSensorInterval)
        XCTAssertGreaterThan(OptimizedMode.quietRuleInterval, OptimizedMode.normalRuleInterval)
        // Heavy thermal pressure must last 20 s and battery power 15 s before a pause: still several samples.
        XCTAssertLessThanOrEqual(OptimizedMode.quietSensorInterval, 7)
    }
}

final class KryptexQuantusTests: XCTestCase {
    func testQuantusHasKryptexPoolAndAKryptexAccountAloneIsEnough() {
        XCTAssertEqual(CoinCatalog.coin("QTC")?.pools.map(\.id), ["veinpool", "kryptex", "unmineable"])
        var s = MinerSettings()
        s.workerName = "m5max"
        s.kryptexAccount = "vincent"
        // No QTC wallet and no pool picked: the Kryptex pool is used with the account.
        let job = s.job(for: MiningOption(engine: .quantus, coinTag: "QTC"))
        XCTAssertEqual(job?.poolAddress, "qtc.kryptex.network:7049")
        XCTAssertEqual(job?.login, "vincent/m5max")
        // With a QTC wallet, the default stays VEIN Pool.
        s.wallets = ["QTC": "qzWallet"]
        XCTAssertEqual(s.job(for: MiningOption(engine: .quantus, coinTag: "QTC"))?.poolAddress, "veinpool.fr:3040")
        // An explicit pick always wins.
        s.poolChoice = ["QTC": "kryptex"]
        XCTAssertEqual(s.job(for: MiningOption(engine: .quantus, coinTag: "QTC"))?.login, "qzWallet/m5max")
    }
}

final class ErgoTests: XCTestCase {
    func testErgoCoinPoolAndArguments() throws {
        let coin = try XCTUnwrap(CoinCatalog.coin("ERG"))
        XCTAssertEqual(coin.algorithm, .autolykos)
        XCTAssertEqual(coin.engines, [.ergometal])
        XCTAssertEqual(coin.pools.map(\.address), ["erg.2miners.com:8888"])
        XCTAssertEqual(EngineKind.ergometal.devices, [.gpu])
        XCTAssertEqual(EngineKind.ergometal.devFeePercent, 0)
        let job = MiningJob(option: MiningOption(engine: .ergometal, coinTag: "ERG"), poolAddress: "erg.2miners.com:8888",
                            tls: false, poolFeePercent: 1.5, login: "9fErgoAddress", worker: "m5max")
        XCTAssertEqual(ErgoMetalController.arguments(for: job),
                       ["mine", "--pool", "stratum+tcp://erg.2miners.com:8888", "--wallet", "9fErgoAddress",
                        "--worker", "m5max", "--profile", "peak", "--prebuild", "off"])
    }

    @MainActor func testErgoMetalStatusLineParsing() {
        let e = ErgoMetalController()
        e.parse("current= 64.10  avg= 61.52  effective= 50.87 MH/s  duty= 82.6%  prefetch=off  temp=n/a  expected=0.00  luck=n/a  nonces=123  shares=3/1  donation=0% role=user")
        XCTAssertEqual(e.acceptedShares, 3)
        XCTAssertEqual(e.rejectedShares, 1)
        XCTAssertEqual(e.phase, "Mining")
        XCTAssertEqual(e.displayHashrate ?? 0, 50_870_000, accuracy: 1)
    }

    func testErgoMetalSystemRequirements() {
        let gb = UInt64(1_073_741_824)
        XCTAssertEqual(ErgoMetalSupport.problem(os: OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0), memory: 64 * gb),
                       "Needs macOS 26.5 or later")
        XCTAssertEqual(ErgoMetalSupport.problem(os: OperatingSystemVersion(majorVersion: 26, minorVersion: 5, patchVersion: 0), memory: 8 * gb),
                       "Needs 16 GB of memory or more")
        XCTAssertNil(ErgoMetalSupport.problem(os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0), memory: 16 * gb))
    }

    func testErgoAddressCheck() {
        XCTAssertEqual(WalletValidator.check(tag: "ERG", address: "9" + String(repeating: "f", count: 50)), true)
        XCTAssertEqual(WalletValidator.check(tag: "ERG", address: "9f has spaces"), false)
    }
}

final class VerusTests: XCTestCase {
    func testVerusCoinPoolsAndArguments() throws {
        let coin = try XCTUnwrap(CoinCatalog.coin("VRSC"))
        XCTAssertEqual(coin.algorithm, .verusHash)
        XCTAssertEqual(coin.algorithm.rawValue, "VerusHash")   // WhatToMine's algorithm name in cpu.json
        XCTAssertEqual(coin.engines, [.verus, .vh22])   // two miners for one coin: the profit check ranks each
        XCTAssertEqual(coin.pools.map(\.address), ["na.luckpool.net:3956", "eu.luckpool.net:3956", "ap.luckpool.net:3956", "verus.farm:9999"])
        XCTAssertEqual(coin.pools.last?.feePercent, 0.3)
        XCTAssertFalse(CoinCatalog.unsupported.contains { $0.tag == "VRSC" })
        XCTAssertEqual(EngineKind.verus.devices, [.cpu])
        XCTAssertEqual(EngineKind.verus.devFeePercent, 0)
        XCTAssertEqual(MiningOption(engine: .verus, coinTag: "VRSC").engineAlgo, EngineAlgo(.verus, .verusHash))

        // A made-up address in the right format (R + 33 base58 characters).
        let address = "R" + String(repeating: "x", count: 33)
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["VRSC": address]
        let option = MiningOption(engine: .verus, coinTag: "VRSC")
        XCTAssertNil(s.readinessProblem(option))
        let job = try XCTUnwrap(s.job(for: option))
        XCTAssertEqual(job.poolAddress, "na.luckpool.net:3956")
        XCTAssertEqual(job.login, address + ".m5max")
        XCTAssertEqual(VerusController.arguments(for: job, threads: 18),
                       ["-a", "verus", "-o", "stratum+tcp://na.luckpool.net:3956", "-u", address + ".m5max", "-p", "x",
                        "-t", "18", "-b", "0", "--no-color"])
        // LuckPool would give a mistyped address's work away, so a malformed one isn't mined.
        s.wallets = ["VRSC": "RVerusAddr"]
        XCTAssertEqual(s.readinessProblem(option), "That isn't a Verus address (R… or i…, 34 characters)")
        // A custom pool typed with its scheme is passed as it is.
        var custom = job
        custom.poolAddress = "stratum+tcp://pool.example:9999"
        XCTAssertEqual(VerusController.arguments(for: custom, threads: 0)[3], "stratum+tcp://pool.example:9999")
        XCTAssertEqual(VerusController.arguments(for: custom, threads: 0)[9], "1")
    }

    @MainActor func testVerusSumsThreadRatesAndCountsShares() {
        let v = VerusController()
        v.parse("[2026-12-22 15:33:51] Starting on stratum+tcp://na.luckpool.net:3956")
        XCTAssertEqual(v.phase, "Connecting to pool…")
        v.parse("[2026-12-22 15:33:52] verus block 4373114, diff 3416.502")
        XCTAssertEqual(v.phase, "Got work – starting to hash")
        // One thread (the default when not started): ccminer labels the only thread "GPU #0".
        v.parse("[2026-12-22 15:33:56] GPU #0: (null), 1.21 MH/s")
        XCTAssertEqual(v.displayHashrate ?? 0, 1_210_000, accuracy: 1)
        XCTAssertEqual(v.phase, "Mining")
        v.parse("[2026-12-22 15:34:10] accepted: 4/5 (80.00%), 1.20 MH/s (yes!)")
        XCTAssertEqual(v.acceptedShares, 4)
        XCTAssertEqual(v.rejectedShares, 1)
        v.parse("[2026-12-22 15:34:11] reject reason: low difficulty share")
        XCTAssertEqual(v.rejectedShares, 1)
        v.parse("[2026-12-22 15:35:00] Stratum authentication failed (Invalid address)")
        XCTAssertTrue(v.phase.contains("check your VRSC address"))
        v.parse("[2026-12-22 15:35:30] Stratum connection failed: Couldn't resolve host name")
        XCTAssertEqual(v.phase, "Disconnected from pool – reconnecting")
    }

    @MainActor func testVerusWaitsForEveryThreadBeforeRecordingTheTotal() {
        let v = VerusController()
        v.expectedThreads = 2
        v.parse("[2026-12-22 15:33:56] CPU T0: Verus Hashing. (null), 1.50 MH/s")
        XCTAssertNil(v.displayHashrate)
        XCTAssertEqual(v.phase, "Mining")
        v.parse("[2026-12-22 15:33:56] CPU T1: Verus Hashing. (null), 950.25 kH/s")
        XCTAssertEqual(v.displayHashrate ?? 0, 2_450_250, accuracy: 1)
        v.parse("[2026-12-22 15:33:59] CPU T0: Verus Hashing. (null), 1.60 MH/s")
        XCTAssertEqual(v.displayHashrate ?? 0, 2_550_250, accuracy: 1)
    }

    @MainActor func testVerusUsesCcminersTotalWhenAThreadStaysSilent() {
        let v = VerusController()
        v.expectedThreads = 3
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        v.parse("[2026-12-23 00:42:19] CPU T0: Verus Hashing. (null), 3.00 MH/s", now: start)
        v.parse("[2026-12-23 00:42:21] CPU T2: Verus Hashing. (null), 3.10 MH/s", now: start.addingTimeInterval(2))
        // Early on, ccminer's total still misses threads that haven't finished their first pass: not used.
        v.parse("[2026-12-23 00:42:24] accepted: 2/2 (diff 3767636.008), 6.10 MH/s (yes!)", now: start.addingTimeInterval(5))
        XCTAssertNil(v.displayHashrate)
        XCTAssertEqual(v.acceptedShares, 2)
        // 20 seconds on, T1 still hasn't printed its own line; ccminer's total counts it.
        v.parse("[2026-12-23 00:42:41] accepted: 5/6 (diff 471951.740), 9.05 MH/s (yes!)", now: start.addingTimeInterval(22))
        XCTAssertEqual(v.displayHashrate ?? 0, 9_050_000, accuracy: 1)
        XCTAssertEqual(v.rejectedShares, 1)
        // Once every thread has printed a line, the per-thread sum is used again.
        v.parse("[2026-12-23 00:44:14] CPU T1: Verus Hashing. (null), 2.96 MH/s", now: start.addingTimeInterval(115))
        XCTAssertEqual(v.displayHashrate ?? 0, 9_060_000, accuracy: 1)
        v.parse("[2026-12-23 00:44:16] accepted: 9/10 (diff 831155.627), 8.00 MH/s (yes!)", now: start.addingTimeInterval(117))
        XCTAssertEqual(v.displayHashrate ?? 0, 9_060_000, accuracy: 1)
        // A share line without a rate still counts the shares.
        v.parse("accepted: 10/11", now: start.addingTimeInterval(120))
        XCTAssertEqual(v.acceptedShares, 10)
    }

    func testVh22OptionAndArguments() throws {
        XCTAssertEqual(EngineKind.vh22.devices, [.cpu])
        XCTAssertEqual(EngineKind.vh22.devFeePercent, 0)
        XCTAssertEqual(EngineKind.vh22.algorithms, [.verusHash])
        XCTAssertEqual(EngineKind.vh22.executable.lastPathComponent, "vh22-headless")
        // Its benchmark is stored apart from ccminer's, so the two can be compared.
        let option = MiningOption(engine: .vh22, coinTag: "VRSC")
        XCTAssertEqual(option.engineAlgo, EngineAlgo(.vh22, .verusHash))
        XCTAssertNotEqual(option.engineAlgo, MiningOption(engine: .verus, coinTag: "VRSC").engineAlgo)

        let address = "R" + String(repeating: "x", count: 33)
        var s = MinerSettings()
        s.workerName = "m5max"
        s.wallets = ["VRSC": address]
        XCTAssertNil(s.readinessProblem(option))
        let job = try XCTUnwrap(s.job(for: option))
        XCTAssertEqual(Vh22Controller.arguments(for: job, threads: 14),
                       ["--host", "na.luckpool.net", "--port", "3956", "--user", address + ".m5max", "--pass", "x",
                        "--threads", "14"])
        // A custom pool typed with its scheme: the front end takes the bare host and the port.
        var custom = job
        custom.poolAddress = "stratum+tcp://verus.farm:9999"
        XCTAssertEqual(Array(Vh22Controller.arguments(for: custom, threads: 0).prefix(4)), ["--host", "verus.farm", "--port", "9999"])
        XCTAssertEqual(Vh22Controller.arguments(for: custom, threads: 0).last, "1")
        // The same address check as ccminer.
        s.wallets = ["VRSC": "RVerusAddr"]
        XCTAssertEqual(s.readinessProblem(option), "That isn't a Verus address (R… or i…, 34 characters)")
    }

    @MainActor func testVh22ReadsSpeedSharesAndPoolState() {
        let v = Vh22Controller()
        v.parse("vh22-headless: Walled Garden Hasher engine (GPL-3.0-or-later), command-line front end by MacDualMiner")
        v.parse("pool na.luckpool.net:3956, 14 threads, 96 lanes")
        XCTAssertEqual(v.phase, "Idle")
        v.parse("pool: connecting to na.luckpool.net")
        XCTAssertEqual(v.phase, "Connecting to pool…")
        v.parse("pool: authorized, waiting for work")
        XCTAssertEqual(v.phase, "Logged in – waiting for work")
        v.parse("pool: mining")
        XCTAssertEqual(v.phase, "Got work – starting to hash")
        // A reading of zero before any hashing isn't recorded (it would drag the average down).
        v.parse("speed: 0.00 MH/s | VerusHash 2.2 | shares accepted 0 rejected 0 stale 0 | difficulty 0")
        XCTAssertNil(v.displayHashrate)
        v.parse("speed: 61.23 MH/s | VerusHash 2.3 | shares accepted 12 rejected 1 stale 2 | difficulty 524288")
        XCTAssertEqual(v.displayHashrate ?? 0, 61_230_000, accuracy: 1)
        XCTAssertEqual(v.phase, "Mining")
        XCTAssertEqual(v.acceptedShares, 12)
        XCTAssertEqual(v.rejectedShares, 3)   // stale shares aren't paid either
        v.parse("pool: mining")
        XCTAssertEqual(v.phase, "Mining")
        v.parse("pool: connection lost, retrying")
        XCTAssertEqual(v.phase, "Disconnected from pool – reconnecting")
        v.parse("speed: 0.00 MH/s | VerusHash 2.3 | shares accepted 12 rejected 1 stale 2 | difficulty 524288")
        XCTAssertEqual(v.displayHashrate ?? -1, 0, accuracy: 0.001)
        v.parse("pool error: connection refused on port 3956, retrying")
        XCTAssertEqual(v.phase, "Can't reach the pool – connection refused on port 3956, retrying")
        v.parse("pool error: pool rejected this address: Invalid address")
        XCTAssertTrue(v.phase.contains("check your VRSC address"))
    }

    func testVerusAddressCheck() {
        let r = "R" + String(repeating: "a", count: 33)
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: r), true)
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: "i" + String(repeating: "B", count: 33)), true)
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: "zs1" + String(repeating: "q", count: 75)), true)
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: String(r.dropLast())), false)   // 33 characters
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: "R" + String(repeating: "0", count: 33)), false)  // 0 isn't base58
        XCTAssertEqual(WalletValidator.check(tag: "VRSC", address: "0x" + String(repeating: "a", count: 40)), false)
    }
}

final class OptimizedModeMessageTests: XCTestCase {
    func testConfirmationExplainsHowToGetTheDashboardBack() {
        let m = OptimizedMode.confirmationMessage
        XCTAssertTrue(m.contains("hammer icon in the menu bar"))
        XCTAssertTrue(m.contains("Dashboard"))
        XCTAssertTrue(m.contains("Dock icon"))
        XCTAssertFalse(m.contains("\\"))   // line continuations joined, no stray backslashes
    }
}

final class ThermalGovernorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func testEasesOffStepByStepBeforePausing() {
        var g = ThermalGovernor()
        XCTAssertNil(g.update(now: at(0), heavy: true, canEaseGPU: true))
        XCTAssertNil(g.update(now: at(10), heavy: true, canEaseGPU: true))          // brief spikes are ignored
        XCTAssertEqual(g.update(now: at(20), heavy: true, canEaseGPU: true), .eased(percent: 80))
        XCTAssertNil(g.update(now: at(50), heavy: true, canEaseGPU: true))          // waits a minute per step
        XCTAssertEqual(g.update(now: at(80), heavy: true, canEaseGPU: true), .eased(percent: 60))
        XCTAssertEqual(g.update(now: at(140), heavy: true, canEaseGPU: true), .eased(percent: 40))
        XCTAssertFalse(g.paused)
        XCTAssertEqual(g.update(now: at(200), heavy: true, canEaseGPU: true), .paused)  // still Heavy at 40 %
        XCTAssertTrue(g.paused)
        XCTAssertNil(g.update(now: at(260), heavy: true, canEaseGPU: true))
    }

    func testCPUOnlyMiningPausesLikeBefore() {
        var g = ThermalGovernor()
        _ = g.update(now: at(0), heavy: true, canEaseGPU: false)
        XCTAssertEqual(g.update(now: at(20), heavy: true, canEaseGPU: false), .paused)
        XCTAssertEqual(g.scale, 1)
        XCTAssertNil(g.update(now: at(30), heavy: false, canEaseGPU: false))
        XCTAssertEqual(g.update(now: at(210), heavy: false, canEaseGPU: false), .resumed(percent: 100))
        XCTAssertFalse(g.isEasedOrPaused)
    }

    func testStepsBackUpAfterCooling() {
        var g = ThermalGovernor()
        _ = g.update(now: at(0), heavy: true, canEaseGPU: true)
        _ = g.update(now: at(20), heavy: true, canEaseGPU: true)                    // 80 %
        _ = g.update(now: at(80), heavy: true, canEaseGPU: true)                    // 60 %
        XCTAssertNil(g.update(now: at(90), heavy: false, canEaseGPU: true))
        XCTAssertNil(g.update(now: at(200), heavy: false, canEaseGPU: true))        // 3 min not up yet
        XCTAssertEqual(g.update(now: at(270), heavy: false, canEaseGPU: true), .raised(percent: 80))
        XCTAssertNil(g.update(now: at(300), heavy: false, canEaseGPU: true))
        XCTAssertEqual(g.update(now: at(450), heavy: false, canEaseGPU: true), .raised(percent: 100))
        XCTAssertFalse(g.isEasedOrPaused)
        XCTAssertNil(g.update(now: at(900), heavy: false, canEaseGPU: true))
    }

    func testHeavyAgainWhileCoolingRestartsTheCoolClock() {
        var g = ThermalGovernor()
        _ = g.update(now: at(0), heavy: true, canEaseGPU: true)
        _ = g.update(now: at(20), heavy: true, canEaseGPU: true)                    // 80 %
        _ = g.update(now: at(30), heavy: false, canEaseGPU: true)
        _ = g.update(now: at(150), heavy: true, canEaseGPU: true)                   // Heavy again, short
        _ = g.update(now: at(160), heavy: false, canEaseGPU: true)
        XCTAssertNil(g.update(now: at(250), heavy: false, canEaseGPU: true))        // only 90 s cool
        XCTAssertEqual(g.update(now: at(340), heavy: false, canEaseGPU: true), .raised(percent: 100))
    }

    func testChargerWarningWording() {
        let m = ChargerWarningText.message(chargerWatts: 79, coveringWatts: 41.4)
        XCTAssertTrue(m.contains("giving 79 W"))
        XCTAssertTrue(m.contains("about 120 W"))
        XCTAssertTrue(m.contains("other 41 W"))
        XCTAssertTrue(ChargerWarningText.message(chargerWatts: nil, coveringWatts: 12).contains("about 12 W more"))
    }
}

final class EfficiencyFormatTests: XCTestCase {
    func testHashratePerWatt() {
        XCTAssertEqual(Format.efficiency(hashrate: 106_000_000, watts: 50), "2.12 MH/s per W")
        XCTAssertEqual(Format.efficiency(hashrate: 3_000, watts: 12), "250 H/s per W")
    }

    func testNoEfficiencyWithoutAPowerReading() {
        XCTAssertEqual(Format.efficiency(hashrate: 106_000_000, watts: nil), "—")
        XCTAssertEqual(Format.efficiency(hashrate: 106_000_000, watts: 0.4), "—")
        XCTAssertEqual(Format.efficiency(hashrate: 0, watts: 50), "—")
    }
}
