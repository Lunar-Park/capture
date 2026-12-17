import AppKit

/// Capture's floating glass palette, expressed in native AppKit colors.
/// The material supplies blur; the tint and sheen keep text readable over
/// both bright and dark screen content.
enum CaptureTheme {
    static let ink = NSColor(srgbRed: 240/255, green: 240/255, blue: 238/255, alpha: 1)
    static let secondary = NSColor(srgbRed: 196/255, green: 198/255, blue: 200/255, alpha: 1)
    static let muted = NSColor(srgbRed: 160/255, green: 163/255, blue: 168/255, alpha: 1)
    static let recording = NSColor(srgbRed: 240/255, green: 123/255, blue: 116/255, alpha: 1)
    /// Marks a control that is switched on (annotating, live).
    static let accent = NSColor(srgbRed: 122/255, green: 178/255, blue: 255/255, alpha: 1)
    static let warning = NSColor(srgbRed: 226/255, green: 188/255, blue: 112/255, alpha: 1)
    static let glass = NSColor(srgbRed: 34/255, green: 36/255, blue: 40/255, alpha: 0.68)
    static let solid = NSColor(srgbRed: 34/255, green: 36/255, blue: 40/255, alpha: 1)
    static let radius: CGFloat = 16
}

extension NSWindow.Level {
    /// The recording indicator and annotation toolbar sit one step above the
    /// annotation overlay, so an indicator pinned inside the region is never
    /// covered by the marks layer.
    static let captureControls = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
}

/// Shared floating surface. No rectangular stroke: the clipped native
/// material and a soft directional sheen define its edge.
class CaptureGlassView: NSVisualEffectView {
    private let tint = CALayer()
    private let sheen = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = CaptureTheme.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        // The window shadow follows the material's mask, not the layer's
        // corner radius; without this it renders as a rectangle.
        maskImage = Self.roundedMask(radius: CaptureTheme.radius)
        layer?.addSublayer(tint)
        sheen.colors = [0.085, 0.012, 0.035].map { NSColor.white.withAlphaComponent($0).cgColor }
        sheen.locations = [0, 0.48, 1]
        sheen.startPoint = CGPoint(x: 0, y: 1)
        sheen.endPoint = CGPoint(x: 1, y: 0)
        layer?.addSublayer(sheen)
        updateAccessibilityDisplay()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateAccessibilityDisplay),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        sheen.frame = bounds
        CATransaction.commit()
        window?.invalidateShadow()
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    @objc private func updateAccessibilityDisplay() {
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        tint.backgroundColor = (solid ? CaptureTheme.solid : CaptureTheme.glass).cgColor
        sheen.isHidden = solid
    }
}
