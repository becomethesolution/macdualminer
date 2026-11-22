import Foundation
import Observation
import ServiceManagement

enum MainTab: Hashable { case dashboard, profit, earnings, logs }

/// View-local UI state (selected tab, filters, …) kept in one @Observable object instead of SwiftUI's `@State`.
/// With the macOS 27 SDK `@State` is a compiler macro whose plugin ships only with full Xcode, so using it
/// broke builds made with just the Command Line Tools. @Observable's macro ships with both.
@MainActor
@Observable
final class UIState {
    var mainTab: MainTab = .dashboard
    var logsEngine: EngineKind = .xmrig
    var showIneligibleCoins = true
    var loginError: String?
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var chartHours: Double = 6
    var chartSelection: Date?
    var updateDismissed = false
    var settingsTab: SettingsTab = .general
    /// Coin selected in Settings › Coins & Wallets (nil = Payouts & worker).
    var selectedCoin: String?
    /// Filter above the Coins & Wallets list.
    var coinFilter: CoinFilter = .all
    /// Setup assistant: opened on request (it also opens by itself on a first run), current step, payout choice.
    var showSetup = false
    var setupStep = 0
    var setupPayout: SetupPayout = .unmineable
    /// "Copy my results" was pressed (changes the button label).
    var resultsCopied = false
    /// The "Turn on Optimized Mode?" confirmation is showing.
    var confirmOptimizedMode = false
}

enum SetupPayout: String, CaseIterable, Identifiable {
    case unmineable = "Any wallet (e.g. Trust Wallet)", wallet = "Coin wallets", kryptex = "Kryptex account"
    var id: String { rawValue }
}

enum CoinFilter: String, CaseIterable, Identifiable {
    case all = "All", ready = "Ready", needsSetup = "Needs setup"
    var id: String { rawValue }
}

enum SettingsTab: Hashable {
    case general, coins, switching, engines, rules, earnings
}
