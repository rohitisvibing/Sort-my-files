import SortCore
import SwiftUI

struct SummaryRow: Equatable, Identifiable {
    var name: String
    var count: Int
    var id: String { name }
}

enum NotchState: Equatable {
    case idle
    /// Clicked open: profile switcher and shortcuts.
    case menu
    case dragging
    case processing(JobProgress)
    case review(total: Int, rows: [SummaryRow], attention: Int)
    case organizing(JobProgress)
    case completed(count: Int, failed: Int)
    case undone(count: Int)
    case message(String, recovery: SortError.Recovery)
    case hint(String)

    var isIdle: Bool { self == .idle }

    /// States in which a new drop is accepted.
    var acceptsDrop: Bool {
        switch self {
        case .idle, .dragging, .menu, .completed, .undone, .message, .hint: true
        default: false
        }
    }
}

/// UI state of the notch, shared by every screen's panel. Only the active display
/// shows anything other than idle.
@MainActor @Observable
final class NotchModel {
    var state: NotchState = .idle
    var hoveredTarget: DropTarget?
    var activeDisplay: CGDirectDisplayID?
    var pointerInside = false
    /// Set while the onboarding demo plays.
    var demo = false

    func contentSize(for geometry: NotchGeometry) -> CGSize {
        let top = geometry.topInset
        switch displayedState(for: geometry.displayID) {
        case .idle:
            return geometry.hasNotch ? CGSize(width: geometry.notchSize.width + 2 * Tokens.shoulderRadius, height: top)
                                     : CGSize(width: 0, height: 0)
        case .menu: return CGSize(width: 400, height: top + 132)
        case .dragging: return CGSize(width: 500, height: top + 118)
        case .processing, .organizing: return CGSize(width: 400, height: top + 64)
        case .review(_, let rows, _): return CGSize(width: 420, height: top + 84 + CGFloat(min(rows.count, 3)) * 20)
        case .completed, .undone, .hint: return CGSize(width: 400, height: top + 64)
        case .message: return CGSize(width: 420, height: top + 72)
        }
    }

    func displayedState(for display: CGDirectDisplayID) -> NotchState {
        guard let active = activeDisplay, active == display else { return .idle }
        return state
    }

    func set(_ new: NotchState, on display: CGDirectDisplayID? = nil) {
        if let display { activeDisplay = display }
        state = new
        if new == .idle { hoveredTarget = nil }
    }
}
