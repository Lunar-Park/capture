import AppKit

/// Full-screen region selection: the screen dims, drag to draw a rectangle,
/// and releasing the mouse confirms it. Esc cancels. One overlay window per display; the display
/// where the first drag starts owns the selection.
@MainActor
final class RegionPicker {
    private var windows: [PickerWindow] = []
    private var continuation: CheckedContinuation<CaptureRegion?, Never>?

    /// Present the picker and wait for the user. Nil means cancelled.
    func pick() async -> CaptureRegion? {
        guard continuation == nil else { return nil }
        return await withCheckedContinuation { cont in
            continuation = cont
            for screen in NSScreen.screens {
                guard let id = screen.displayID else { continue }
                let window = PickerWindow(screen: screen)
                let view = PickerView(frame: NSRect(origin: .zero, size: screen.frame.size))
                view.displayID = id
                view.onFinish = { [weak self] region in self?.finish(region) }
                view.onClaim = { [weak self, weak window] in self?.claim(window) }
                window.contentView = view
                windows.append(window)
                window.orderFrontRegardless()
            }
            NSApp.activate(ignoringOtherApps: true)
            let target =
                windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? windows.first
            target?.makeKeyAndOrderFront(nil)
            if let view = target?.contentView { target?.makeFirstResponder(view) }
            NSCursor.crosshair.push()
            if windows.isEmpty { finish(nil) }
        }
    }

    /// First drag wins: other displays drop any stale selection and dim fully.
    private func claim(_ owner: PickerWindow?) {
        for w in windows where w !== owner {
            (w.contentView as? PickerView)?.clearSelection()
        }
    }

    /// Dismiss the picker without choosing (the shortcut pressed again).
    func cancel() {
        finish(nil)
    }

    private func finish(_ region: CaptureRegion?) {
        guard let cont = continuation else { return }
        continuation = nil
        NSCursor.pop()
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        // The picker made Capture the active app so Esc would reach it. Hand
        // that back, or the call app you were in stays without keyboard focus
        // for the whole recording.
        NSApp.deactivate()
        cont.resume(returning: region)
    }
}

private final class PickerWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class PickerView: NSView {
    var displayID: CGDirectDisplayID = 0
    var onFinish: ((CaptureRegion?) -> Void)?
    var onClaim: (() -> Void)?

    private let hint = PickerHintView(frame: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(hint)
        updateHint()
        setAccessibilityLabel("Capture region selection. Drag to select an area. Press Escape to cancel.")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateHint()
    }

    private var anchor: CGPoint?
    private var selection: CGRect?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    func clearSelection() {
        anchor = nil
        selection = nil
        updateHint()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onClaim?()
        anchor = p
        selection = nil
        updateHint()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = RegionGeometry.clamp(RegionGeometry.rect(from: anchor, to: p), to: bounds)
        updateHint()
        needsDisplay = true
    }

    /// Releasing the mouse confirms a big-enough selection; a stray click
    /// or tiny drag is ignored and the picker keeps waiting.
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        confirm()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil) } else { super.keyDown(with: event) }  // esc
    }

    private func confirm() {
        guard let selection, RegionGeometry.isUsable(selection) else { return }
        let rect = RegionGeometry.displayRect(fromLocal: selection, screenHeight: bounds.height)
        onFinish?(CaptureRegion(displayID: displayID, rect: rect))
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if let selection {
            dim.append(NSBezierPath(rect: selection))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.5).setFill()
        dim.fill()

        guard let selection else { return }

        // A hairline in white over a faint dark edge reads on any content.
        let outline = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        outline.lineWidth = 1
        NSColor.black.withAlphaComponent(0.35).setStroke()
        outline.stroke()
        let line = NSBezierPath(rect: selection)
        line.lineWidth = 1
        NSColor.white.withAlphaComponent(0.95).setStroke()
        line.stroke()

        for point in handles(of: selection) {
            let dot = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: dot, xRadius: 2, yRadius: 2).fill()
        }
    }

    private func handles(of r: CGRect) -> [CGPoint] {
        [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY),
            CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.midY),
            CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.minX, y: r.maxY),
            CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
        ]
    }

    private func updateHint() {
        if let selection {
            hint.setText("\(Int(selection.width)) × \(Int(selection.height)) pt", detail: "Release to capture")
            hint.frame = RegionGeometry.hudFrame(
                below: selection, size: CGSize(width: 272, height: 38), in: bounds)
        } else {
            hint.setText("Drag to select a capture region", detail: "Esc to cancel")
            let width = min(390, max(0, bounds.width - 24))
            hint.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - 22, width: width, height: 44)
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
    }
}

private final class PickerHintView: CaptureGlassView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        title.textColor = CaptureTheme.ink
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = CaptureTheme.secondary
        detail.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [title, detail])
        row.spacing = 16
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setText(_ text: String, detail: String) {
        title.stringValue = text
        self.detail.stringValue = detail
    }

    // The hint is visual only; drags must reach the selection view beneath it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
