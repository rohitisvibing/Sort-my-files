import AppKit
import SortCore
import SwiftUI

/// Borderless, non-activating panel that sits over the notch on one screen.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Allow the panel to overlap the menu bar where the notch is.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Content view that receives file drops and maps the pointer onto drop targets.
final class DropHostView: NSView {
    var geometry: NotchGeometry
    let model: NotchModel
    let onDrop: @MainActor ([URL], DropTarget, CGDirectDisplayID) -> Bool

    init(geometry: NotchGeometry, model: NotchModel, onDrop: @escaping @MainActor ([URL], DropTarget, CGDirectDisplayID) -> Bool) {
        self.geometry = geometry
        self.model = model
        self.onDrop = onDrop
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func target(at point: NSPoint) -> DropTarget? {
        // Targets span the content area below the top inset, in three equal columns.
        let size = model.contentSize(for: geometry)
        let inset = Tokens.shoulderRadius + 18
        let originX = (bounds.width - size.width) / 2 + inset
        let width = size.width - 2 * inset
        let yFromTop = bounds.height - point.y
        guard yFromTop > geometry.topInset - 4, width > 0 else { return nil }
        let x = point.x - originX
        guard x >= 0, x <= width else { return nil }
        switch Int(x / (width / 3)) {
        case 0: return .smartSort
        case 1: return .googleDrive
        default: return .chooseFolder
        }
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard model.state.acceptsDrop else { return [] }
        if model.state != .dragging || model.activeDisplay != geometry.displayID {
            model.set(.dragging, on: geometry.displayID)
        }
        let t = target(at: convert(sender.draggingLocation, from: nil))
        if model.hoveredTarget != t { model.hoveredTarget = t }
        return (t == nil || t == .googleDrive) ? [] : .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        model.hoveredTarget = nil
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let t = target(at: convert(sender.draggingLocation, from: nil))
        return t != nil && t != .googleDrive && model.state.acceptsDrop
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let t = target(at: convert(sender.draggingLocation, from: nil)), t != .googleDrive else { return false }
        let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        model.hoveredTarget = nil
        return onDrop(urls, t, geometry.displayID)
    }
}
