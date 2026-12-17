import AppKit

/// A calm dotted frame around the captured region, for sessions that run for
/// hours. Click-through, hidden from screen capture, and drawn just outside
/// the region so it never overlaps the pixels being recorded. Static: no
/// animation, so it costs nothing after the first draw.
@MainActor
final class RegionOverlay {
    /// Gap between the captured rect and the dotted line, in points.
    static let gap: CGFloat = 3
    private static let margin: CGFloat = 8

    private var window: NSWindow?

    func show(_ region: CaptureRegion) {
        hide()
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else { return }

        let target = RegionGeometry.screenRect(
            fromDisplay: region.rect, screenFrame: screen.frame)
        let frame = target.insetBy(dx: -Self.margin, dy: -Self.margin)

        let window = NSWindow(
            contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let inner = view.bounds.insetBy(dx: Self.margin - Self.gap, dy: Self.margin - Self.gap)
        view.layer?.addSublayer(Self.dottedLayer(rect: inner, color: .black, alpha: 0.25, width: 2.5))
        view.layer?.addSublayer(Self.dottedLayer(rect: inner, color: .white, alpha: 0.6, width: 1.5))
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
    }

    /// Round dots: zero-length dashes with round caps. The faint dark
    /// under-stroke keeps the line legible over light content.
    private static func dottedLayer(rect: CGRect, color: NSColor, alpha: CGFloat, width: CGFloat)
        -> CAShapeLayer
    {
        let layer = CAShapeLayer()
        layer.path = CGPath(rect: rect, transform: nil)
        layer.fillColor = nil
        layer.strokeColor = color.withAlphaComponent(alpha).cgColor
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineDashPattern = [0.1, NSNumber(value: Double(width) * 2.6)]
        return layer
    }
}
