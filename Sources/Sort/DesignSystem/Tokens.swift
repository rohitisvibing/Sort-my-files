import SwiftUI

/// Sort's visual tokens. The notch is the only custom surface; every other window
/// uses native controls, semantic colors and materials.
enum Tokens {
    /// Pure black: it has to disappear into the physical notch. Not a tinted near-black.
    static let notchFill = Color.black
    static let onNotchPrimary = Color.white
    static let onNotchSecondary = Color.white.opacity(0.6)
    static let onNotchTertiary = Color.white.opacity(0.35)
    static let onNotchHighlight = Color.white.opacity(0.12)
    static let onNotchHairline = Color.white.opacity(0.10)

    static let success = Color.green
    static let warning = Color.orange
    static let failure = Color.red

    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    static let quick = Animation.easeOut(duration: 0.18)

    /// Corner radii for the notch body.
    static let idleBottomRadius: CGFloat = 10
    static let expandedBottomRadius: CGFloat = 22
    static let shoulderRadius: CGFloat = 10
}

extension View {
    /// Spring when allowed, otherwise a short crossfade (Reduce Motion).
    func notchAnimation<V: Equatable>(_ value: V, reduceMotion: Bool) -> some View {
        animation(reduceMotion ? .easeInOut(duration: 0.15) : Tokens.spring, value: value)
    }
}
