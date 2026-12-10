import AppKit
import SortCore

/// Developer-only remote control for taking README screenshots (scripts/screenshots.sh).
/// Active only when the app is launched with SORT_DEMO=1; normal launches ignore it.
@MainActor
enum DemoMode {
    static let notification = Notification.Name("app.sort.Sort.demo")
    static var isEnabled: Bool { ProcessInfo.processInfo.environment["SORT_DEMO"] == "1" }
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    static func install(app: AppState) {
        guard isEnabled else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: notification, object: nil, queue: .main) { note in
            guard let command = note.object as? String else { return }
            MainActor.assumeIsolated { run(command, app: app) }
        }
        Log.ui.notice("Demo mode on")
    }

    private static let sampleRows = [
        SummaryRow(name: "Finance", count: 14),
        SummaryRow(name: "Work", count: 11),
        SummaryRow(name: "Travel", count: 7),
    ]

    static func run(_ command: String, app: AppState) {
        let parts = command.split(separator: ":").map(String.init)
        let display = app.windows.notchController?.preferredDisplay
        switch (parts.first, parts.dropFirst().first) {
        case ("window", "settings"?):
            let pane = parts.count > 2 ? SettingsPane(rawValue: parts[2]) : nil
            app.openSettings(pane)
        case ("window", "activity"?): app.openActivity()
        case ("window", "review"?): app.openReview()
        case ("window", "onboarding"?): app.windows.show(.onboarding)
        case ("organize", _): app.organizeCurrentJob()
        case ("unfocus", _):
            for w in NSApp.windows where w.isVisible { w.makeFirstResponder(nil) }
        case ("size", let w?):
            // size:<width>:<height> resizes the frontmost Sort window.
            if let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.identifier != nil }),
               let width = Double(w), parts.count > 2, let height = Double(parts[2]) {
                window.setContentSize(CGSize(width: width, height: height))
                // Optional :x:y places the window's top-left corner (screen points from the top-left).
                if parts.count > 4, let x = Double(parts[3]), let y = Double(parts[4]), let screen = window.screen ?? NSScreen.main {
                    window.setFrameTopLeftPoint(CGPoint(x: x, y: screen.frame.maxY - y))
                } else {
                    window.center()
                }
            }
        case ("close", _):
            for w in NSApp.windows where w.identifier != nil { w.close() }
        case ("notch", let state?):
            app.notch.demo = state != "idle"
            switch state {
            case "menu": app.notch.set(.menu, on: display)
            case "dragging":
                app.notch.set(.dragging, on: display)
                app.notch.hoveredTarget = .smartSort
            case "processing": app.notch.set(.processing(JobProgress(stage: .classifying, done: 12, total: 38)), on: display)
            case "review": app.notch.set(.review(total: 38, rows: sampleRows, attention: 2), on: display)
            case "organizing": app.notch.set(.organizing(JobProgress(stage: .organizing, done: 27, total: 38)), on: display)
            case "completed": app.notch.set(.completed(count: 38, failed: 0), on: display)
            default: app.notch.set(.idle)
            }
        default:
            Log.ui.error("Unknown demo command")
        }
    }
}
