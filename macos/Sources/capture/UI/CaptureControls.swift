import AppKit

/// A small borderless symbol button for the floating surfaces. Soft hover and
/// press fills, a tint when switched on, an optional badge dot, and it acts
/// on the first click: these panels never take focus from the call app, so
/// every click arrives while another window is key.
final class CaptureIconButton: NSButton {
    var onPress: (() -> Void)?

    /// Switched on (annotating, for instance): accent tint and a faint fill.
    var isOn = false { didSet { refresh() } }
    /// A small dot on the corner, for "there is something pending here".
    var showsBadge = false { didSet { badge.isHidden = !showsBadge } }
    override var isEnabled: Bool { didSet { refresh() } }

    private let badge = NSView()
    private var hovering = false { didSet { refresh() } }
    private var pressing = false { didSet { refresh() } }

    init(symbol: String, label: String, pointSize: CGFloat = 13) {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        target = self
        action = #selector(pressed)

        badge.wantsLayer = true
        badge.layer?.backgroundColor = CaptureTheme.warning.cgColor
        badge.layer?.cornerRadius = 3
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setAccessibilityElement(false)
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 6),
            badge.heightAnchor.constraint(equalToConstant: 6),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // A press on a button is a click, never the start of dragging the panel.
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        super.mouseDown(with: event)  // tracks the drag; fires `pressed` on release inside
        pressing = false
    }

    @objc private func pressed() { onPress?() }

    /// A short pulse to confirm the click landed. The indicator is click-
    /// through to screenshots, so this is the only sign a capture happened.
    func flash() {
        guard let layer else { return }
        let target = layer.backgroundColor ?? NSColor.clear.cgColor
        let pulse = CABasicAnimation(keyPath: "backgroundColor")
        pulse.fromValue = NSColor.white.withAlphaComponent(0.4).cgColor
        pulse.toValue = target
        pulse.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.05 : 0.4
        layer.add(pulse, forKey: "flash")
    }

    private func refresh() {
        let fill: NSColor
        if !isEnabled {
            fill = .clear
        } else if pressing {
            fill = NSColor.white.withAlphaComponent(0.2)
        } else if hovering {
            fill = NSColor.white.withAlphaComponent(0.11)
        } else if isOn {
            fill = CaptureTheme.accent.withAlphaComponent(0.2)
        } else {
            fill = .clear
        }
        layer?.backgroundColor = fill.cgColor
        contentTintColor =
            !isEnabled
            ? CaptureTheme.muted.withAlphaComponent(0.5)
            : isOn ? CaptureTheme.accent : hovering ? CaptureTheme.ink : CaptureTheme.secondary
    }
}

/// A round color chip for the annotation toolbar.
final class ColorSwatchButton: NSButton {
    let swatch: AnnotationColor
    var onPress: (() -> Void)?
    var isChosen = false { didSet { needsDisplay = true } }

    init(_ swatch: AnnotationColor) {
        self.swatch = swatch
        super.init(frame: .zero)
        isBordered = false
        title = ""
        toolTip = swatch.name
        setAccessibilityLabel("\(swatch.name) ink")
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    @objc private func pressed() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        let dot = bounds.insetBy(dx: 5, dy: 5)
        NSColor(cgColor: swatch.cgColor())?.setFill()
        NSBezierPath(ovalIn: dot).fill()
        guard isChosen else { return }
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        ring.lineWidth = 1.5
        NSColor.white.withAlphaComponent(0.92).setStroke()
        ring.stroke()
    }
}
