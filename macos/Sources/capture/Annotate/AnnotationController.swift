import AppKit

/// Marks on the screen while recording. A transparent layer over the capture
/// region takes the mouse while annotating; the marks stay until a capture
/// takes them (or Clear). Nothing here is part of the recording: the layer is
/// left out of the screen stream, and the capture paints the marks onto the
/// saved frame itself (`AnnotationRenderer`).
///
/// Two states:
/// - **annotating**: the layer is interactive, the toolbar is up, Esc or Done ends it;
/// - **idle**: the layer is click-through. Marks already drawn stay visible
///   (and will be in the next capture) until cleared.
@MainActor
final class AnnotationController {
    private(set) var store = AnnotationStore()
    private(set) var isActive = false
    private(set) var tool = AnnotationTool.pen
    private(set) var color = AnnotationColor.red

    /// Fired when annotating starts or stops, or marks appear or vanish, so
    /// the indicator can show it.
    var onChange: (() -> Void)?
    /// Where the recording indicator is, so the toolbar can sit beside it.
    var hudFrame: (() -> CGRect?)?

    private var region: CaptureRegion?
    private var overlay: OverlayPanel?
    private var overlayView: AnnotationView?
    private var toolbar: ToolbarPanel?
    private var toolbarView: AnnotationToolbarView?

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    var hasMarks: Bool { !store.isEmpty }
    var regionSize: CGSize { region?.rect.size ?? .zero }

    // MARK: Lifecycle

    /// Prepare for a recording of `region`. Nothing shows until annotating
    /// starts.
    func attach(region: CaptureRegion) {
        detach()
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else { return }
        self.region = region

        let frame = RegionGeometry.screenRect(fromDisplay: region.rect, screenFrame: screen.frame)
        let overlay = OverlayPanel(frame: frame)
        let view = AnnotationView(frame: NSRect(origin: .zero, size: frame.size))
        view.controller = self
        overlay.contentView = view
        self.overlay = overlay
        overlayView = view

        let toolbar = ToolbarPanel(size: AnnotationToolbarView.size)
        let toolbarView = AnnotationToolbarView(
            frame: NSRect(origin: .zero, size: AnnotationToolbarView.size))
        toolbarView.onTool = { [weak self] in self?.select(tool: $0) }
        toolbarView.onColor = { [weak self] in self?.select(color: $0) }
        toolbarView.onUndo = { [weak self] in self?.undo() }
        toolbarView.onClear = { [weak self] in self?.clear() }
        toolbarView.onDone = { [weak self] in self?.setActive(false) }
        toolbar.contentView = toolbarView
        self.toolbar = toolbar
        self.toolbarView = toolbarView
        refreshToolbar()
    }

    /// End the recording's annotation state: windows closed, marks dropped.
    func detach() {
        isActive = false
        store.clear()
        overlay?.orderOut(nil)
        toolbar?.orderOut(nil)
        overlay = nil
        overlayView = nil
        toolbar = nil
        toolbarView = nil
        region = nil
    }

    // MARK: Mode

    func toggle() { setActive(!isActive) }

    func setActive(_ on: Bool) {
        guard overlay != nil, on != isActive else { return }
        isActive = on
        guard let overlay else { return }
        if on {
            overlay.ignoresMouseEvents = false
            overlay.makeKeyAndOrderFront(nil)
            overlay.makeFirstResponder(overlayView)
            placeToolbar()
            toolbar?.orderFrontRegardless()
        } else {
            store.end()
            overlay.ignoresMouseEvents = true
            toolbar?.orderOut(nil)
            // Ordering out also hands keyboard focus back to the call app.
            overlay.orderOut(nil)
            if hasMarks { overlay.orderFrontRegardless() }
        }
        overlayView?.needsDisplay = true
        refreshToolbar()
        onChange?()
    }

    // MARK: Marks

    /// Everything on screen right now, for the next capture.
    func snapshot() -> [Stroke] { store.all }

    func undo() {
        store.undo()
        marksChanged()
    }

    func clear() {
        store.clear()
        marksChanged()
    }

    /// A capture took the marks; the screen is clean again and annotating (if
    /// it was on) carries on.
    func clearAfterCapture() { clear() }

    func select(tool: AnnotationTool) {
        self.tool = tool
        refreshToolbar()
    }

    func select(color: AnnotationColor) {
        self.color = color
        refreshToolbar()
    }

    // MARK: Pointer (from AnnotationView)

    func pointerDown(at point: CGPoint) {
        store.begin(tool: tool, color: color, at: point)
        overlayView?.needsDisplay = true
    }

    func pointerMoved(to point: CGPoint) {
        store.extend(to: point)
        overlayView?.needsDisplay = true
    }

    func pointerUp() {
        store.end()
        marksChanged()
    }

    // MARK: -

    private func marksChanged() {
        overlayView?.needsDisplay = true
        if !isActive, !hasMarks { overlay?.orderOut(nil) }
        refreshToolbar()
        onChange?()
    }

    private func refreshToolbar() {
        toolbarView?.show(tool: tool, color: color, canUndo: hasMarks)
    }

    /// Put the toolbar next to the recording indicator.
    func placeToolbar() {
        guard let toolbar, let region,
            let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else { return }
        let anchor =
            hudFrame?()
            ?? RegionGeometry.screenRect(fromDisplay: region.rect, screenFrame: screen.frame)
        toolbar.setFrame(
            RegionGeometry.toolbarFrame(
                attachedTo: anchor, size: AnnotationToolbarView.size, in: screen.visibleFrame),
            display: true)
    }

    @objc private func screensChanged() {
        guard let region, let overlay else { return }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else {
            // The display is away for now: take the windows down, keep the marks and the mode.
            overlay.orderOut(nil)
            toolbar?.orderOut(nil)
            return
        }
        overlay.setFrame(
            RegionGeometry.screenRect(fromDisplay: region.rect, screenFrame: screen.frame),
            display: true)
        placeToolbar()
        // Back on screen: put up whatever was up.
        if isActive {
            if !overlay.isVisible { overlay.makeKeyAndOrderFront(nil) }
            if toolbar?.isVisible == false { toolbar?.orderFrontRegardless() }
        } else if hasMarks, !overlay.isVisible {
            overlay.orderFrontRegardless()
        }
    }
}

// MARK: - Windows

private final class OverlayPanel: NSPanel {
    init(frame: NSRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        isFloatingPanel = true
        level = .floating
        setFrame(frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    // Key, so Esc and undo reach the marks layer, without making Capture the
    // active app: the call app stays frontmost.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class ToolbarPanel: NSPanel {
    init(size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .captureControls
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The marks layer. Flipped, so its coordinates are the region's own space
/// (points, origin top-left) and points go into strokes untouched.
final class AnnotationView: NSView {
    weak var controller: AnnotationController?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self,
                userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        controller?.pointerDown(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.pointerUp()
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53:  // esc
            controller?.setActive(false)
        case 6 where command:  // ⌘Z
            controller?.undo()
        case 51, 117:  // delete: undo one mark; ⌘delete clears them all
            if command { controller?.clear() } else { controller?.undo() }
        default:
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let controller, let context = NSGraphicsContext.current?.cgContext else { return }
        if controller.isActive {
            // Barely-there fill: fully transparent pixels let clicks fall
            // through to the app below, and annotating must catch them.
            NSColor(white: 0, alpha: 0.01).setFill()
            bounds.fill()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            edge.lineWidth = 2
            CaptureTheme.accent.withAlphaComponent(0.6).setStroke()
            edge.stroke()
        }
        for stroke in controller.store.all { StrokePainter.draw(stroke, in: context) }
    }
}
