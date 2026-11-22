import SwiftUI
import AppKit

@main
struct MacDualMinerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("MacDualMiner", id: "dashboard") {
            MainWindow()
                .environment(appDelegate.coordinator)
                .environment(appDelegate.ui)
                .environment(appDelegate.updates)
                .frame(minWidth: 1040, minHeight: 680)
        }
        .defaultSize(width: 1180, height: 860)
        .commands { CommunityCommands(updates: appDelegate.updates, coordinator: appDelegate.coordinator) }

        MenuBarExtra {
            MenuBarContent()
                .environment(appDelegate.coordinator)
                .environment(appDelegate.ui)
                .environment(appDelegate.updates)
        } label: {
            MenuBarLabel(coordinator: appDelegate.coordinator)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(appDelegate.coordinator)
                .environment(appDelegate.ui)
                .environment(appDelegate.updates)
                .frame(width: 780, height: 620)
                .preferredColorScheme(appDelegate.coordinator.settings.appearance.colorScheme)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let ui = UIState()
    let updates = UpdateService()
    lazy var coordinator: MiningCoordinator = {
        EngineReaper.killLeftoversFromLastSession()
        return MiningCoordinator(store: SettingsStore())
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = self.coordinator
        updates.start { coordinator.settings.checkForUpdates }
        AppAppearance.apply(coordinator.settings.appearance)
        OptimizedMode.applyDockIcon(coordinator.settings.optimizedMode, atLaunch: true)
    }

    /// Keep mining from the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
        EngineReaper.killLeftoversFromLastSession()
    }
}

struct MenuBarLabel: View {
    let coordinator: MiningCoordinator

    var body: some View {
        if coordinator.isMining {
            Label(Format.usd(coordinator.earnings.net(.day)) + "/day", systemImage: "hammer.fill")
                .labelStyle(.titleAndIcon)
        } else {
            Image(systemName: "hammer")
        }
    }
}

/// Engines run as child processes; if the app crashes they'd keep mining. We record their PIDs
/// and clean up anything left over on the next launch (and on quit).
enum EngineReaper {
    private static var file: URL { AppPaths.supportDirectory.appendingPathComponent("engine-pids.txt") }
    private static let engineNames: Set<String> = ["xmrig", "kawpow-metal"]

    static func record(pid: Int32) {
        var pids = load()
        pids.insert(pid)
        save(pids)
    }

    static func forget(pid: Int32) {
        var pids = load()
        pids.remove(pid)
        save(pids)
    }

    static func killLeftoversFromLastSession() {
        for pid in load() where engineNames.contains(processName(pid) ?? "") {
            kill(pid, SIGKILL)
        }
        save([])
    }

    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func load() -> Set<Int32> {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).compactMap { Int32($0) })
    }

    private static func save(_ pids: Set<Int32>) {
        let text = pids.map(String.init).joined(separator: "\n")
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }
}

/// Optimized Mode: no Dock icon, and slower background checks while nothing of the app is on screen.
@MainActor
enum OptimizedMode {
    /// Seconds between sensor samples / rule checks: normal, and in Optimized Mode with no window on screen.
    nonisolated static let normalSensorInterval = 2.0, quietSensorInterval = 6.0
    nonisolated static let normalRuleInterval = 3.0, quietRuleInterval = 6.0

    /// Shown before Optimized Mode is turned on.
    nonisolated static let confirmationMessage = """
        When you close MacDualMiner's windows, it keeps mining in the background and its Dock icon and \
        menu bar menus disappear.

        To show the Dashboard again, click the hammer icon in the menu bar at the top right of your screen \
        and choose Dashboard. The Dock icon comes back while a window is open.

        To turn Optimized Mode off, open Settings from the same menu (the gear button).
        """

    /// Optimized Mode is on (mirrors the setting; the Dock icon follows it).
    private static var enabled = false
    private static var observers: [NSObjectProtocol] = []

    /// Turns Optimized Mode's Dock behaviour on or off. The Dock icon is only hidden while no MacDualMiner
    /// window is open: an app without a Dock icon also loses its menu bar and can't reliably take focus,
    /// so hiding it while a window is in use left windows that couldn't be clicked (0.5.8–0.5.9).
    static func applyDockIcon(_ optimized: Bool, atLaunch: Bool = false) {
        enabled = optimized
        installObservers()
        if atLaunch {
            // The Dashboard window may not exist yet; decide once it has had a chance to open.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { updateDockIcon() } }
        } else {
            updateDockIcon()
        }
    }

    /// Regular app (Dock icon, menu bar) while any window is open; menu-bar-only once they're all closed.
    static func updateDockIcon() {
        let policy: NSApplication.ActivationPolicy = (enabled && !anyAppWindowOpen) ? .accessory : .regular
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular, anyAppWindowOpen { NSApp.activate() }
    }

    /// Dashboard or Settings open (not minimized). Menu bar panels and the status item don't count.
    static var anyAppWindowOpen: Bool {
        NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain && !isStatusItemWindow($0) }
    }

    private static func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                                          NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                                          NSWindow.didDeminiaturizeNotification]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // After a close the window is still visible during the notification: check on the next turn.
                DispatchQueue.main.async { MainActor.assumeIsolated { updateDockIcon() } }
            })
        }
    }

    /// A MacDualMiner window (Dashboard, Settings or the open menu bar panel) that is actually visible.
    static var anyWindowOnScreen: Bool {
        NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                                 && !isStatusItemWindow($0) }
    }

    /// The menu bar icon itself lives in an always-visible status bar window; it doesn't count.
    private static func isStatusItemWindow(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)).contains("StatusBar")
    }

    /// Quiet when Optimized Mode is on and nothing of the app is on screen.
    static func isQuiet(_ settings: MinerSettings) -> Bool { settings.optimizedMode && !anyWindowOnScreen }
}

/// SwiftUI's preferredColorScheme doesn't reach the menu bar window, so the dark look is also set app-wide.
@MainActor
enum AppAppearance {
    static func apply(_ mode: AppearanceMode) {
        switch mode {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        }
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}
