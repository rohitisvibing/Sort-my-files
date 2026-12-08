import AppKit

// Plain AppKit entry point: Sort is a background utility (no Dock icon) whose
// windows are SwiftUI views hosted in NSWindows.
let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.run()
