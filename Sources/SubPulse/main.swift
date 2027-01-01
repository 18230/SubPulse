import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: SettingsStore!
    private var coordinator: SubtitleCoordinator!
    private var overlayController: OverlayPanelController!
    private var historyController: HistoryWindowController!
    private var settingsController: SettingsWindowController!
    private var statusBarController: StatusBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        settings = SettingsStore()
        coordinator = SubtitleCoordinator(settings: settings)
        overlayController = OverlayPanelController(coordinator: coordinator, settings: settings)
        historyController = HistoryWindowController(coordinator: coordinator)
        settingsController = SettingsWindowController(
            coordinator: coordinator,
            settings: settings
        )
        coordinator.onDeviceRequest = { [weak self] in self?.settingsController.show() }
        coordinator.onMissingModels = { [weak self] in self?.settingsController.show() }
        statusBarController = StatusBarController(coordinator: coordinator, settings: settings)

        overlayController.onOpenHistory = { [weak self] in self?.historyController.show() }
        overlayController.onOpenSettings = { [weak self] in self?.settingsController.show() }
        overlayController.onToggleLock = { [weak self] in self?.settings.clickThrough.toggle() }

        statusBarController.onOpenHistory = { [weak self] in self?.historyController.show() }
        statusBarController.onOpenSettings = { [weak self] in self?.settingsController.show() }
        statusBarController.onQuit = {
            NSApp.terminate(nil)
        }

        // Open settings once on very first launch so users immediately see options & permissions
        let launchedKey = "subpulse_has_launched_once"
        if !UserDefaults.standard.bool(forKey: launchedKey) {
            UserDefaults.standard.set(true, forKey: launchedKey)
            settingsController.show()
        }

        coordinator.autoStartMobileIfConfigured()
        if !coordinator.mobileMode {
            coordinator.refreshCache()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
