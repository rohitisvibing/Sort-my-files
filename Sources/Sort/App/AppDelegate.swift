import AppKit
import ServiceManagement
import SortCore
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var app: AppState!
    private var windows: WindowManager!
    private var notchController: NotchController!
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let env: SortEnvironment
        do {
            // Screenshot mode keeps its own Keychain item so it never touches the real API key.
            env = try SortEnvironment.live(keychain: DemoMode.isEnabled ? Keychain(service: "app.sort.Sort.demo") : Keychain())
        } catch {
            let alert = NSAlert()
            alert.messageText = "Sort couldn't open its data"
            alert.informativeText = "Check that ~/Library/Application Support/Sort is writable, then open Sort again."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        // Reconcile anything a crash or force-quit left half done.
        do { try Recovery(ledger: env.ledger).reconcile() } catch { Log.files.error("Recovery failed") }
        JobCoordinator.markInterruptedJobs(env)

        app = AppState(env: env)
        windows = WindowManager(app: app)
        app.windows = windows
        notchController = NotchController(model: app.notch, app: app)
        windows.notchController = notchController

        NSApp.mainMenu = MainMenu.build(target: self)
        applySettings()

        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        }
        if !app.settings.onboardingCompleted && !DemoMode.isEnabled {
            windows.show(.onboarding)
        } else if app.hasAPIKey && !DemoMode.isEnabled {
            Task { await app.retestConnection() }
        }
        observeSettings()
        DemoMode.install(app: app)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openSettings(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Files dropped on Sort's icon, or opened with it, are sorted like a Smart Sort drop.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard let app, !files.isEmpty else { return }
        if !app.handleDrop(urls: files, target: .smartSort, display: nil) {
            app.show(.other("Sort is busy with another drop. Try again when it's done."), display: nil)
        }
    }

    // MARK: - Settings-driven pieces

    private func observeSettings() {
        withObservationTracking {
            _ = app.settings.notchEnabled
            _ = app.settings.menuBarIconEnabled
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applySettings()
                self?.observeSettings()
            }
        }
    }

    private func applySettings() {
        if app.settings.notchEnabled { notchController.start() } else { notchController.stop() }
        // Keep at least one entry point: the menu bar icon is forced on when the notch is off.
        let wantsIcon = app.settings.menuBarIconEnabled || !app.settings.notchEnabled
        if wantsIcon && statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: "Sort")
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
        } else if !wantsIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - Status menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if app.currentPlan != nil {
            menu.addItem(withTitle: "Review \(app.currentPlan?.runnable.count ?? 0) Files…", action: #selector(openReview), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Organize Files…", action: #selector(organizeFiles), keyEquivalent: "o").target = self
        let profiles = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for p in app.profiles {
            let item = NSMenuItem(title: p.name, action: #selector(selectProfile(_:)), keyEquivalent: "")
            item.representedObject = p.id
            item.state = p.id == app.activeProfileID ? .on : .off
            item.target = self
            sub.addItem(item)
        }
        profiles.submenu = sub
        menu.addItem(profiles)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Activity", action: #selector(openActivity), keyEquivalent: "y").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Sort", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func organizeFiles() { app.chooseFilesToOrganize() }
    @objc func openActivity() { app.openActivity() }
    @objc func openReview() { app.openReview() }
    @objc func openSettings(_ sender: Any?) { app.openSettings() }
    @objc func showAbout() { app.openSettings(.about) }
    @objc func openHelp() {
        if let s = AppInfo.repositoryURL, let url = URL(string: s) { NSWorkspace.shared.open(url) } else { app.openSettings(.about) }
    }

    @objc func selectProfile(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { app.activeProfileID = id }
    }
}

enum AppInfo {
    /// Set SortRepositoryURL in Info.plist (scripts/build-app.sh --repo URL) once the project is published.
    static var repositoryURL: String? {
        (Bundle.main.object(forInfoDictionaryKey: "SortRepositoryURL") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0-dev"
    }
    static var build: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "dev"
    }
}

enum LaunchAtLogin {
    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }
    static var isEnabled: Bool { isAvailable && SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        guard isAvailable else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.ui.error("Launch at login change failed")
        }
    }
}
