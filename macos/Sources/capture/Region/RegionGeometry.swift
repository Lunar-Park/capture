import CoreGraphics

/// Coordinate math for region selection. AppKit windows and views use a
/// bottom-left origin; `CaptureRegion` (and ScreenCaptureKit) use the
/// display's own space with a top-left origin. Kept pure so it is testable
/// without a window server.
enum RegionGeometry {
    /// Smallest selection the picker will accept, in points.
    static let minimumSize: CGFloat = 16

    /// Normalized rect spanning two drag points, in any order.
    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x), y: min(a.y, b.y),
            width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// A rect in a screen-local, bottom-left-origin space (a full-screen
    /// view's bounds) converted to the display's top-left-origin space and
    /// snapped to whole points so captured frames have no fractional edge.
    static func displayRect(fromLocal local: CGRect, screenHeight: CGFloat) -> CGRect {
        let flipped = CGRect(
            x: local.minX, y: screenHeight - local.maxY,
            width: local.width, height: local.height)
        return snapped(flipped)
    }

    /// The reverse: a display-space region rect to global AppKit screen
    /// coordinates (bottom-left origin, spanning all displays).
    static func screenRect(fromDisplay rect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.minX + rect.minX,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width, height: rect.height)
    }

    static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        rect.intersection(bounds)
    }

    static func isUsable(_ rect: CGRect) -> Bool {
        rect.width >= minimumSize && rect.height >= minimumSize
    }

    static func snapped(_ rect: CGRect) -> CGRect {
        let x = rect.minX.rounded(.down)
        let y = rect.minY.rounded(.down)
        return CGRect(
            x: x, y: y,
            width: rect.maxX.rounded(.up) - x,
            height: rect.maxY.rounded(.up) - y)
    }

    /// The annotation toolbar, centered on the recording indicator and just
    /// below it. When the display edge leaves no room there it goes above the
    /// indicator instead. Always kept on screen.
    static func toolbarFrame(
        attachedTo hud: CGRect, size: CGSize, in screen: CGRect, gap: CGFloat = 6
    ) -> CGRect {
        let margin: CGFloat = 6
        let width = min(size.width, max(0, screen.width - margin * 2))
        let height = min(size.height, max(0, screen.height - margin * 2))
        let x = min(
            max(hud.midX - width / 2, screen.minX + margin),
            screen.maxX - width - margin)
        let below = hud.minY - gap - height
        let y =
            below >= screen.minY + margin
            ? below
            : min(hud.maxY + gap, screen.maxY - height - margin)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Centered beneath the capture region. If the display edge leaves no
    /// space below, stay at its bottom edge rather than jumping above the
    /// selection. All coordinates use AppKit's global bottom-left origin.
    static func hudFrame(
        below region: CGRect, size: CGSize, in screen: CGRect, gap: CGFloat = 16
    ) -> CGRect {
        let margin: CGFloat = 6
        let width = min(size.width, max(0, screen.width - margin * 2))
        let height = min(size.height, max(0, screen.height - margin * 2))
        let x = min(
            max(region.midX - width / 2, screen.minX + margin),
            screen.maxX - width - margin)
        let y = min(
            max(region.minY - gap - height, screen.minY + margin),
            screen.maxY - height - margin)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
