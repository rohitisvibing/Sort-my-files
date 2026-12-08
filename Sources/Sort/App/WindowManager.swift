import AppKit
import SortCore
import SwiftUI

enum WindowKind: String {
    case onboarding, settings, review, activity
}

/// Hosts Sort's SwiftUI windows. The app has no Dock icon until one of these is
/// open, then it becomes a regular app so the window gets a menu bar and ⌘ shortcuts.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    private weak var app: AppState?
    private var windows: [WindowKind: NSWindow] = [:]
    var notchController: NotchController?

    init(app: AppState) {
        self.app = app
    }

    func show(_ kind: WindowKind) {
        guard let app else { return }
        let window = windows[kind] ?? makeWindow(kind, app: app)
        windows[kind] = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close(_ kind: WindowKind) {
        windows[kind]?.close()
    }

    func isVisible(_ kind: WindowKind) -> Bool { windows[kind]?.isVisible == true }

    private func makeWindow(_ kind: WindowKind, app: AppState) -> NSWindow {
        let content: AnyView
        let size: CGSize
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        var title = ""
        switch kind {
        case .onboarding:
            content = AnyView(OnboardingView().environment(app))
            size = CGSize(width: 520, height: 560)
            style = [.titled, .closable, .fullSizeContentView]
            title = "Welcome to Sort"
        case .settings:
            content = AnyView(SettingsView().environment(app))
            size = CGSize(width: 760, height: 560)
            title = "Settings"
        case .review:
            content = AnyView(ReviewView().environment(app))
            size = CGSize(width: 980, height: 600)
            title = "Review"
        case .activity:
            content = AnyView(ActivityView().environment(app))
            size = CGSize(width: 820, height: 560)
            title = "Activity"
        }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = NSHostingController(rootView: content)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
        window.tabbingMode = .disallowed
        window.setContentSize(size)
        if kind == .onboarding {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        } else {
            window.contentMinSize = kind == .settings ? CGSize(width: 680, height: 460) : CGSize(width: 640, height: 400)
            window.toolbarStyle = .unified
        }
        window.center()
        window.setFrameAutosaveName("Sort.\(kind.rawValue)")
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window.identifier?.rawValue == WindowKind.onboarding.rawValue, let app, !app.settings.onboardingCompleted {
            app.settings.onboardingCompleted = true
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let anyVisible = self.windows.values.contains { $0.isVisible && $0 !== window }
            if !anyVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
