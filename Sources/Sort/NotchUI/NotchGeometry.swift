import AppKit

/// Where the notch is (or would be) on a screen.
struct NotchGeometry: Equatable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    /// Physical notch size; zero height on displays without one.
    let notchSize: CGSize
    let hasNotch: Bool
    let menuBarHeight: CGFloat

    init(screen: NSScreen) {
        displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        screenFrame = screen.frame
        menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            hasNotch = true
            notchSize = CGSize(width: screen.frame.width - left.width - right.width, height: top)
        } else {
            hasNotch = false
            notchSize = CGSize(width: 190, height: 0)
        }
    }

    /// Height reserved at the top of the panel for the camera housing / menu bar.
    var topInset: CGFloat { hasNotch ? notchSize.height : menuBarHeight }

    /// Panel frame for a given content size, anchored to the top-center of the screen.
    func panelFrame(for size: CGSize) -> CGRect {
        CGRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height,
               width: size.width, height: size.height)
    }

    /// Region in which a file drag wakes the notch up.
    var activationZone: CGRect {
        let width: CGFloat = 520, height: CGFloat = 160
        return CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height)
    }
}
