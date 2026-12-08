import AppKit

/// Detects file drags anywhere on screen without Accessibility or Screen Recording
/// permission: global *mouse* monitors are allowed, and the shared drag pasteboard's
/// change count tells us a new drag session carries files.
@MainActor
final class DragMonitor {
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?
    var onMouseDown: ((NSPoint) -> Void)?

    private var monitors: [Any] = []
    private var changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    private var fileDragActive = false

    func start() {
        stop()
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDragged() }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseUp() }
        } as Any)
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    private func mouseDown() {
        changeCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        fileDragActive = false
        onMouseDown?(NSEvent.mouseLocation)
    }

    private func mouseDragged() {
        if !fileDragActive {
            let pb = NSPasteboard(name: .drag)
            guard pb.changeCount != changeCountAtMouseDown,
                  pb.types?.contains(.fileURL) == true else { return }
            fileDragActive = true
        }
        onDragMoved?(NSEvent.mouseLocation)
    }

    private func mouseUp() {
        guard fileDragActive else { return }
        fileDragActive = false
        onDragEnded?()
    }
}
