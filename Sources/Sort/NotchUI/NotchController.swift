import AppKit
import SortCore
import SwiftUI

/// Owns one notch panel per screen and keeps each panel's frame matched to what
/// it shows, so transparent areas never block clicks on the menu bar or windows.
@MainActor
final class NotchController {
    private let model: NotchModel
    private let app: AppState
    private var panels: [CGDirectDisplayID: (panel: NotchPanel, host: DropHostView, geometry: NotchGeometry)] = [:]
    private let dragMonitor = DragMonitor()
    private var shrinkWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    private(set) var isRunning = false

    init(model: NotchModel, app: AppState) {
        self.model = model
        self.app = app
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        rebuildPanels()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildPanels() }
        }
        dragMonitor.onDragMoved = { [weak self] p in self?.dragMoved(to: p) }
        dragMonitor.onDragEnded = { [weak self] in self?.dragEnded() }
        dragMonitor.onMouseDown = { [weak self] p in self?.mouseDownElsewhere(at: p) }
        dragMonitor.start()
        observe()
    }

    func stop() {
        isRunning = false
        dragMonitor.stop()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        panels.values.forEach { $0.panel.orderOut(nil) }
        panels.removeAll()
    }

    /// Display under the pointer, or the main display.
    var preferredDisplay: CGDirectDisplayID? {
        let p = NSEvent.mouseLocation
        return panels.values.first { $0.geometry.screenFrame.contains(p) }?.geometry.displayID
            ?? panels.values.first { $0.geometry.hasNotch }?.geometry.displayID
            ?? panels.keys.first
    }

    private func rebuildPanels() {
        panels.values.forEach { $0.panel.orderOut(nil) }
        panels.removeAll()
        for screen in NSScreen.screens {
            let geometry = NotchGeometry(screen: screen)
            let panel = NotchPanel()
            let host = DropHostView(geometry: geometry, model: model) { [weak self] urls, target, display in
                self?.app.handleDrop(urls: urls, target: target, display: display) ?? false
            }
            let root = NotchView(geometry: geometry, model: model)
                .environment(app)
                .onTapGesture { [weak self] in self?.app.toggleMenu(display: geometry.displayID) }
            let hosting = NSHostingView(rootView: root)
            hosting.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: host.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
            panel.contentView = host
            panels[geometry.displayID] = (panel, host, geometry)
            applyFrame(for: geometry.displayID, animated: false)
            panel.orderFrontRegardless()
        }
    }

    private func observe() {
        withObservationTracking {
            _ = model.state
            _ = model.activeDisplay
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.layoutAll()
                self.observe()
            }
        }
    }

    private func layoutAll() {
        for id in panels.keys { applyFrame(for: id, animated: true) }
    }

    /// Grow immediately; shrink after the SwiftUI spring has played.
    private func applyFrame(for display: CGDirectDisplayID, animated: Bool) {
        guard let entry = panels[display] else { return }
        let content = model.contentSize(for: entry.geometry)
        let idle = model.displayedState(for: display).isIdle
        // Margin for the drop shadow while expanded; none at idle so we never cover the menu bar.
        let margin: CGSize = idle ? .zero : CGSize(width: 48, height: 32)
        let target = entry.geometry.panelFrame(for: CGSize(width: content.width + margin.width, height: content.height + margin.height))
        let current = entry.panel.frame
        entry.panel.ignoresMouseEvents = content.width == 0

        if !animated || (target.width >= current.width && target.height >= current.height) {
            entry.panel.setFrame(target, display: true)
            return
        }
        // Keep the larger frame until the shrink animation finishes.
        let union = CGRect(x: min(current.minX, target.minX), y: min(current.minY, target.minY),
                           width: max(current.width, target.width), height: max(current.height, target.height))
        entry.panel.setFrame(entry.geometry.panelFrame(for: union.size), display: true)
        shrinkWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for id in self.panels.keys { self.applyFrame(for: id, animated: false) }
            }
        }
        shrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    // MARK: - Drag proximity

    private func dragMoved(to point: NSPoint) {
        guard app.settings.notchEnabled, model.state.acceptsDrop else { return }
        guard let entry = panels.values.first(where: { $0.geometry.screenFrame.contains(point) }) else { return }
        let inZone = entry.geometry.activationZone.contains(point)
        let inPanel = entry.panel.frame.insetBy(dx: -40, dy: -40).contains(point)
        if inZone || (model.state == .dragging && model.activeDisplay == entry.geometry.displayID && inPanel) {
            if model.state != .dragging || model.activeDisplay != entry.geometry.displayID {
                model.set(.dragging, on: entry.geometry.displayID)
            }
        } else if model.state == .dragging {
            model.set(.idle)
        }
    }

    private func dragEnded() {
        // performDragOperation may arrive just after mouse-up; give it a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.state == .dragging else { return }
                self.model.set(.idle)
            }
        }
    }

    private func mouseDownElsewhere(at point: NSPoint) {
        // Global monitor only sees clicks in other apps, i.e. outside our panels.
        if model.state == .menu { model.set(.idle) }
    }
}
