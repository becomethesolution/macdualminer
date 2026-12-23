import Foundation

enum Device: String, Codable, CaseIterable, Identifiable {
    case cpu, gpu
    var id: String { rawValue }
    var label: String { self == .cpu ? "CPU" : "GPU" }
}

/// Hashing algorithm. Raw values match WhatToMine's `algorithm` field.
enum Algorithm: String, Codable, CaseIterable, Identifiable {
    case randomX = "RandomX"
    case kawPow = "KawPow"
    case ethash = "Ethash"
    case ghostRider = "GhostRider"
    /// Tari's standalone RandomX chain. Same hashing as RandomX (the pool supplies Tari's seed), so it
    /// shares RandomX's benchmarks; only the market data differs.
    case tariRandomX = "TariRandomX"
    /// Quantus (QTC) proof of work: Poseidon2 hashing. Not on WhatToMine; its market data comes from
    /// VEIN Pool's API and CoinGecko.
    case qpow = "QPoW"
    /// XELIS (XEL). Raw value matches WhatToMine's algorithm name.
    case xelisV3 = "Xelishashv3"
    /// Ergo (ERG): Autolykos v2. Raw value matches WhatToMine's algorithm name.
    case autolykos = "Autolykos"
    /// Verus (VRSC): VerusHash 2.2 / 2.3 (the pool's job says which). Raw value matches WhatToMine's algorithm name.
    case verusHash = "VerusHash"
    var id: String { rawValue }

    /// The algorithm whose hashrate and power numbers apply.
    var hashFamily: Algorithm { self == .tariRandomX ? .randomX : self }
}

/// One engine running one algorithm – hashrates are measured and estimated per pair.
struct EngineAlgo: Hashable, Codable {
    var engine: EngineKind
    var algorithm: Algorithm
    var key: String { "\(engine.rawValue):\(algorithm.rawValue)" }

    init(_ engine: EngineKind, _ algorithm: Algorithm) {
        self.engine = engine
        self.algorithm = algorithm
    }

    /// Parses "xmrig:RandomX"; a bare "xmrig" (0.2.x benchmark files) means the engine's main algorithm.
    init?(key: String) {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard let engine = EngineKind(rawValue: parts[0]) else { return nil }
        if parts.count == 2 {
            guard let algorithm = Algorithm(rawValue: parts[1]) else { return nil }
            self.init(engine, algorithm)
        } else {
            self.init(engine, engine.primaryAlgorithm)
        }
    }

    static var all: [EngineAlgo] {
        EngineKind.allCases.flatMap { e in e.algorithms.map { EngineAlgo(e, $0) } }
    }
}

/// A mining program bundled with the app.
enum EngineKind: String, Codable, CaseIterable, Identifiable {
    case xmrig, kawpow, ethminer, useleth, quantus, xelis, ergometal, verus, vh22
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .xmrig: return "XMRig"
        case .kawpow: return "kawpow-metal"
        case .ethminer: return "ethminer-m1"
        case .useleth: return "UselethMiner"
        case .quantus: return "quantus-miner"
        case .xelis: return "xelis_miner"
        case .ergometal: return "ErgoMetal"
        case .verus: return "ccminer (Verus)"
        case .vh22: return "vh22 (Verus)"
        }
    }

    var algorithms: [Algorithm] {
        switch self {
        case .xmrig: return [.randomX, .ghostRider]
        case .kawpow: return [.kawPow]
        case .ethminer, .useleth: return [.ethash]
        case .quantus: return [.qpow]
        case .xelis: return [.xelisV3]
        case .ergometal: return [.autolykos]
        case .verus, .vh22: return [.verusHash]
        }
    }

    var primaryAlgorithm: Algorithm { algorithms[0] }

    /// Which parts of the chip the engine occupies while running.
    var devices: Set<Device> {
        switch self {
        case .xmrig, .xelis, .verus, .vh22: return [.cpu]
        case .kawpow, .ethminer, .quantus, .ergometal: return [.gpu]
        case .useleth: return [.cpu, .gpu]
        }
    }

    var deviceLabel: String {
        devices.count == 2 ? "CPU + GPU" : (devices.contains(.cpu) ? "CPU" : "GPU")
    }

    /// Share of hashes the engine itself keeps as a developer fee.
    var devFeePercent: Double {
        switch self {
        case .xmrig, .useleth: return 1
        case .kawpow, .ethminer, .quantus, .xelis, .ergometal, .verus, .vh22: return 0
        }
    }

    var backend: String {
        switch self {
        case .xmrig: return "CPU (ARMv8 + AES)"
        case .kawpow: return "Metal"
        case .ethminer: return "OpenCL"
        case .useleth: return "ARMv8 + Metal"
        case .quantus: return "Metal (wgpu)"
        case .xelis: return "CPU (ARMv8)"
        case .ergometal: return "Metal"
        case .verus, .vh22: return "CPU (ARMv8 + AES)"
        }
    }

    var executable: URL {
        switch self {
        case .xmrig: return AppPaths.xmrigExecutable
        case .kawpow: return AppPaths.kawpowExecutable
        case .ethminer: return AppPaths.ethminerExecutable
        case .useleth: return AppPaths.uselethExecutable
        case .quantus: return AppPaths.quantusExecutable
        case .xelis: return AppPaths.xelisExecutable
        case .ergometal: return AppPaths.ergometalExecutable
        case .verus: return AppPaths.verusExecutable
        case .vh22: return AppPaths.vh22Executable
        }
    }
}

/// How a pool wants the login built. `{wallet}` and `{worker}` are substituted.
struct PoolPreset: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var address: String          // host:port
    var tls: Bool
    var feePercent: Double
    var userTemplate: String     // e.g. "{wallet}/{worker}" (Kryptex) or "{wallet}.{worker}"
    var acceptsKryptexAccount: Bool = false
    /// unMineable: paid in another coin to the payout address in Coins & Wallets › Payouts.
    var paysViaUnmineable: Bool = false
}

struct CoinSpec: Identifiable, Hashable {
    let tag: String
    let name: String
    let algorithm: Algorithm
    /// Bundled engines that can mine it ([] = algorithm variant not supported by any bundled engine).
    let engines: [EngineKind]
    let pools: [PoolPreset]
    let walletHint: String
    let note: String?
    let experimental: Bool
    /// XMRig `algo` value (RandomX family only).
    let xmrigAlgo: String?

    var id: String { tag }
    var isSupported: Bool { !engines.isEmpty }
}

/// Coin whose algorithm WhatToMine lists but no bundled engine can mine (shown in the check, greyed out).
struct UnsupportedCoin: Hashable {
    let tag: String
    let algorithmName: String
    let reason: String
}

/// Coins unMineable can pay Monero mining out in, to an address in a wallet such as Trust Wallet.
enum UnmineablePayout {
    static let coins: [(tag: String, name: String)] = [
        ("DOGE", "Dogecoin"), ("LTC", "Litecoin"), ("BTC", "Bitcoin"), ("BCH", "Bitcoin Cash"), ("TRX", "Tron"),
        ("SOL", "Solana"), ("ADA", "Cardano"), ("DASH", "Dash"), ("DGB", "DigiByte"), ("ETC", "Ethereum Classic"),
        ("RVN", "Ravencoin"), ("ZEC", "Zcash"),
    ]
}

enum CoinCatalog {
    private static let kryptex = "Kryptex"

    static let coins: [CoinSpec] = [
        // MARK: CPU – RandomX via XMRig
        CoinSpec(tag: "XMR", name: "Monero", algorithm: .randomX, engines: [.xmrig],
                 pools: [
                    PoolPreset(id: "supportxmr", name: "SupportXMR", address: "pool.supportxmr.com:443", tls: true, feePercent: 0.6, userTemplate: "{wallet}"),
                    PoolPreset(id: "kryptex", name: kryptex, address: "xmr.kryptex.network:7029", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true),
                    PoolPreset(id: "unmineable", name: "unMineable (paid in another coin)", address: "rx.unmineable.com:443", tls: true, feePercent: 1, userTemplate: "{wallet}.{worker}", paysViaUnmineable: true),
                 ],
                 walletHint: "4… or 8… (95 characters)", note: nil, experimental: false, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "XTM", name: "Tari (RandomX)", algorithm: .tariRandomX, engines: [.xmrig],
                 pools: [PoolPreset(id: "kryptex", name: kryptex, address: "xtm-rx.kryptex.network:7038", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}")],
                 walletHint: "Tari wallet address", note: "Tari's own RandomX chain (not the merge-mined bonus)", experimental: true, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "ZEPH", name: "Zephyr", algorithm: .randomX, engines: [.xmrig],
                 pools: [PoolPreset(id: "kryptex", name: kryptex, address: "zeph.kryptex.network:7030", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true)],
                 walletHint: "ZEPH… address", note: nil, experimental: false, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "SAL", name: "Salvium", algorithm: .randomX, engines: [.xmrig],
                 pools: [PoolPreset(id: "veinpool", name: "VEIN Pool", address: "veinpool.fr:3100", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}")],
                 walletHint: "SC1… address (Salvium Carrot address)", note: "Not on WhatToMine – network numbers from VEIN Pool, price from CoinGecko",
                 experimental: true, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "QRL", name: "Quantum Resistant Ledger", algorithm: .randomX, engines: [.xmrig], pools: [],
                 walletHint: "Q… address", note: "Add a QRL pool under Coins & Wallets", experimental: false, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "EPIC", name: "Epic Cash", algorithm: .randomX, engines: [.xmrig], pools: [],
                 walletHint: "Pool login", note: "Add an Epic Cash RandomX pool under Coins & Wallets", experimental: true, xmrigAlgo: "rx/0"),
        CoinSpec(tag: "ETI", name: "Etica", algorithm: .randomX, engines: [.xmrig], pools: [],
                 walletHint: "0x… address", note: "Add an Etica pool under Coins & Wallets", experimental: true, xmrigAlgo: "rx/0"),

        // MARK: CPU – XelisHash v3 via xelis_miner (MacDualMiner's pool patch)
        CoinSpec(tag: "XEL", name: "XELIS", algorithm: .xelisV3, engines: [.xelis],
                 pools: [
                    PoolPreset(id: "veinpool", name: "VEIN Pool", address: "veinpool.fr:3120", tls: false, feePercent: 1, userTemplate: "{wallet}"),
                    PoolPreset(id: "kryptex", name: kryptex, address: "xel.kryptex.network:7019", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true),
                 ],
                 walletHint: "xel:… address (XELIS wallet)", note: "Thin trading volume – the profit check may mark it low-liquidity",
                 experimental: true, xmrigAlgo: nil),

        // MARK: CPU – VerusHash via ccminer (Monkins1010's Verus CPU miner, MacDualMiner's macOS build patch) or
        // vh22 (the Walled Garden Hasher's engine, MacDualMiner's command-line front end). Both are offered, so
        // the profit check can rank them by what each measures on this Mac.
        CoinSpec(tag: "VRSC", name: "Verus", algorithm: .verusHash, engines: [.verus, .vh22],
                 pools: [
                    PoolPreset(id: "luckpool-na", name: "LuckPool (North America)", address: "na.luckpool.net:3956", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}"),
                    PoolPreset(id: "luckpool-eu", name: "LuckPool (Europe)", address: "eu.luckpool.net:3956", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}"),
                    PoolPreset(id: "luckpool-ap", name: "LuckPool (Asia)", address: "ap.luckpool.net:3956", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}"),
                    PoolPreset(id: "verusfarm", name: "Verus Farm (smaller pool)", address: "verus.farm:9999", tls: false, feePercent: 0.3, userTemplate: "{wallet}.{worker}"),
                 ],
                 walletHint: "R… address (or an i… VerusID) from Verus Desktop or Verus Mobile",
                 note: "CPU only. LuckPool credits a mistyped address's work to its own default address, so double-check yours",
                 experimental: true, xmrigAlgo: nil),

        // MARK: CPU – GhostRider via XMRig
        CoinSpec(tag: "RTM", name: "Raptoreum", algorithm: .ghostRider, engines: [.xmrig], pools: [],
                 walletHint: "R… address", note: "Add a Raptoreum pool (e.g. flockpool) under Coins & Wallets – very thin trading volume",
                 experimental: true, xmrigAlgo: "gr"),

        // MARK: GPU – KawPow via kawpow-metal
        CoinSpec(tag: "RVN", name: "Ravencoin", algorithm: .kawPow, engines: [.kawpow],
                 pools: [
                    PoolPreset(id: "2miners", name: "2Miners", address: "rvn.2miners.com:6060", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}"),
                    PoolPreset(id: "kryptex", name: kryptex, address: "rvn.kryptex.network:7031", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}"),
                 ],
                 walletHint: "R… (34 characters)", note: nil, experimental: false, xmrigAlgo: nil),
        CoinSpec(tag: "QUAI", name: "Quai (KawPow)", algorithm: .kawPow, engines: [.kawpow],
                 pools: [PoolPreset(id: "kryptex", name: kryptex, address: "quai-kawpow.kryptex.network:7043", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true)],
                 walletHint: "0x… Quai address", note: "Kryptex can't auto-convert QUAI payouts", experimental: true, xmrigAlgo: nil),
        CoinSpec(tag: "NEOX", name: "Neoxa", algorithm: .kawPow, engines: [.kawpow],
                 pools: [PoolPreset(id: "veinpool", name: "VEIN Pool", address: "veinpool.fr:3160", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}")],
                 walletHint: "G… address", note: nil, experimental: false, xmrigAlgo: nil),
        CoinSpec(tag: "XNA", name: "Neurai", algorithm: .kawPow, engines: [.kawpow],
                 pools: [PoolPreset(id: "kryptex", name: kryptex, address: "xna.kryptex.network:7024", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}")],
                 walletHint: "N… address", note: nil, experimental: false, xmrigAlgo: nil),
        CoinSpec(tag: "KRGN", name: "Kerrigan", algorithm: .kawPow, engines: [.kawpow], pools: [],
                 walletHint: "Address", note: "Add a Kerrigan pool under Coins & Wallets", experimental: true, xmrigAlgo: nil),

        // MARK: GPU – QPoW via quantus-miner (MacDualMiner's pool patch)
        CoinSpec(tag: "QTC", name: "Quantus", algorithm: .qpow, engines: [.quantus],
                 pools: [
                    PoolPreset(id: "veinpool", name: "VEIN Pool", address: "veinpool.fr:3040", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}"),
                    PoolPreset(id: "kryptex", name: kryptex, address: "qtc.kryptex.network:7049", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true),
                    PoolPreset(id: "unmineable", name: "unMineable (paid in another coin)", address: "quantus.unmineable.com:3333", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}", paysViaUnmineable: true),
                 ],
                 walletHint: "qz… address (Quantus wallet app), or a Kryptex username on Kryptex",
                 note: "VEIN pays out from 0.01 QTC and is a small pool, so payouts can be days apart. Kryptex can pay a Kryptex account, with auto-convert to BTC",
                 experimental: true, xmrigAlgo: nil),

        // MARK: GPU – Autolykos v2 via ErgoMetal
        CoinSpec(tag: "ERG", name: "Ergo", algorithm: .autolykos, engines: [.ergometal],
                 pools: [PoolPreset(id: "2miners", name: "2Miners", address: "erg.2miners.com:8888", tls: false, feePercent: 1.5, userTemplate: "{wallet}")],
                 walletHint: "9… address (Ergo wallet, e.g. Nautilus or Satergo)",
                 note: "Needs macOS 26.5 and 16 GB of memory. 2Miners pays out from 1 ERG",
                 experimental: true, xmrigAlgo: nil),

        // MARK: GPU / CPU+GPU – Ethash via ethminer-m1 or UselethMiner
        CoinSpec(tag: "ETHW", name: "EthereumPoW", algorithm: .ethash, engines: [.ethminer, .useleth],
                 pools: [
                    PoolPreset(id: "kryptex", name: kryptex, address: "ethw.kryptex.network:7034", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}", acceptsKryptexAccount: true),
                    PoolPreset(id: "unmineable", name: "unMineable (paid in another coin)", address: "ethash.unmineable.com:3333", tls: false, feePercent: 1, userTemplate: "{wallet}.{worker}", paysViaUnmineable: true),
                 ],
                 walletHint: "0x… address", note: nil, experimental: false, xmrigAlgo: nil),
        CoinSpec(tag: "OCTA", name: "OctaSpace", algorithm: .ethash, engines: [.ethminer],
                 pools: [PoolPreset(id: "kryptex", name: kryptex, address: "octa.kryptex.network:7032", tls: false, feePercent: 1, userTemplate: "{wallet}/{worker}")],
                 walletHint: "0x… address", note: nil, experimental: true, xmrigAlgo: nil),
        CoinSpec(tag: "QKC", name: "QuarkChain", algorithm: .ethash, engines: [.ethminer], pools: [],
                 walletHint: "0x… address", note: "Add a QuarkChain pool under Coins & Wallets", experimental: true, xmrigAlgo: nil),
    ]

    /// Shown in the profit check so it's clear why they're not options.
    static let unsupported: [UnsupportedCoin] = [
        UnsupportedCoin(tag: "ETC", algorithmName: "Etchash", reason: "ethminer-m1 and UselethMiner only do Ethash, not Etchash"),
        UnsupportedCoin(tag: "MEWC", algorithmName: "MeowPow", reason: "MeowPow is a KawPow variant kawpow-metal doesn't implement"),
        UnsupportedCoin(tag: "XDAG", algorithmName: "RandomX", reason: "XDAG needs a special XMRig fork"),
    ]

    static func coin(_ tag: String) -> CoinSpec? { coins.first { $0.tag == tag } }

    static func coins(for engine: EngineKind) -> [CoinSpec] { coins.filter { $0.engines.contains(engine) } }
}

/// A specific way to mine: which engine, which coin.
struct MiningOption: Hashable, Identifiable, Codable {
    var engine: EngineKind
    var coinTag: String
    var id: String { "\(engine.rawValue):\(coinTag)" }

    init(engine: EngineKind, coinTag: String) {
        self.engine = engine
        self.coinTag = coinTag
    }

    init?(id: String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let engine = EngineKind(rawValue: parts[0]) else { return nil }
        self.init(engine: engine, coinTag: parts[1])
    }

    var coin: CoinSpec? { CoinCatalog.coin(coinTag) }
    var engineAlgo: EngineAlgo { EngineAlgo(engine, coin?.algorithm.hashFamily ?? engine.primaryAlgorithm) }
    var label: String { "\(coin?.name ?? coinTag) (\(coinTag)) · \(engine.displayName)" }

    static var all: [MiningOption] {
        CoinCatalog.coins.flatMap { coin in coin.engines.map { MiningOption(engine: $0, coinTag: coin.tag) } }
    }
}

/// Everything an engine needs to start mining one coin on one pool.
struct MiningJob: Equatable {
    var option: MiningOption
    var poolAddress: String
    var tls: Bool
    var poolFeePercent: Double
    var login: String            // the pool username (wallet[.worker] etc.)
    var worker: String
    var password: String { worker.isEmpty ? "x" : worker }

    var signature: String { [option.id, poolAddress, String(tls), login].joined(separator: "|") }
}

enum PoolLogin {
    static func build(template: String, wallet: String, worker: String) -> String {
        template
            .replacingOccurrences(of: "{wallet}", with: wallet.trimmingCharacters(in: .whitespaces))
            .replacingOccurrences(of: "{worker}", with: worker.isEmpty ? "mac" : worker)
    }
}
