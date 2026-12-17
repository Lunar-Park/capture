import AppKit

/// A glass indicator attached to the selected region's bottom edge: timer,
/// live voice waveform, and two buttons, annotate (pencil) and take a
/// screenshot (camera). It never takes focus from the app you are on a call
/// in, it is left out of screenshots, and you can drag it out of the way.
@MainActor
final class RecordingHUD {
    static let size = CGSize(width: 364, height: 44)

    /// The camera button.
    var onCapture: (() -> Void)?
    /// The pencil button.
    var onAnnotate: (() -> Void)?
    /// The indicator moved (dragged, or re-anchored after a display change).
    var onMoved: (() -> Void)?

    private var window: HUDPanel?
    private var content: HUDView?
    private var timer: Timer?
    private var levels: LevelBox?
    private var region: CaptureRegion?
    private var startedAt = Date()
    private var moveObserver: NSObjectProtocol?

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(reposition),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// Where the indicator is now, in global screen coordinates.
    var frame: CGRect? { window?.frame }

    func show(region: CaptureRegion, levels: LevelBox) {
        hide()
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID })
        else { return }
        self.region = region
        let target = RegionGeometry.screenRect(fromDisplay: region.rect, screenFrame: screen.frame)
        let frame = RegionGeometry.hudFrame(below: target, size: Self.size, in: screen.visibleFrame)
        let window = HUDPanel(frame: frame)

        let view = HUDView(frame: NSRect(origin: .zero, size: frame.size))
        view.onCapture = { [weak self] in self?.onCapture?() }
        view.onAnnotate = { [weak self] in self?.onAnnotate?() }
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window
        content = view
        self.levels = levels
        startedAt = Date()

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onMoved?() }
        }

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func reposition() {
        guard let region, let window else { return }
        guard let screen = NSScreen.screens.first(where: { $0.displayID == region.displayID }) else {
            // The display is away for now (sleep, undock). Keep the indicator
            // and what it shows; it comes back with the display.
            window.orderOut(nil)
            return
        }
        let target = RegionGeometry.screenRect(fromDisplay: region.rect, screenFrame: screen.frame)
        window.setFrame(
            RegionGeometry.hudFrame(below: target, size: Self.size, in: screen.visibleFrame),
            display: true)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
        moveObserver = nil
        window?.orderOut(nil)
        window = nil
        content = nil
        levels = nil
        region = nil
    }

    func setShots(_ count: Int) { content?.setShots(count) }
    func setStatus(_ status: String?) { content?.setStatus(status) }
    /// The camera button works once the screen stream is up.
    func setCaptureEnabled(_ enabled: Bool) { content?.setCaptureEnabled(enabled) }
    func setAnnotating(_ on: Bool, hasMarks: Bool) { content?.setAnnotating(on, hasMarks: hasMarks) }
    func setLive(_ state: HUDView.LiveState) { content?.setLive(state) }
    func flashCapture() { content?.flashCapture() }

    private func tick() {
        guard let content, let levels else { return }
        content.push(level: levels.take())
        content.setElapsed(Date().timeIntervalSince(startedAt))
    }
}

/// Clicks work without Capture becoming the active app, so the call stays
/// frontmost and keeps its keyboard focus.
private final class HUDPanel: NSPanel {
    init(frame: NSRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        isFloatingPanel = true
        level = .captureControls
        setFrame(frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Internal so the permission-free UI preview can render the real view.
final class HUDView: CaptureGlassView {
    /// The live transcript feed, as the indicator shows it.
    enum LiveState: Equatable {
        case off, preparing, on, unavailable
    }

    var onCapture: (() -> Void)?
    var onAnnotate: (() -> Void)?

    private let dot = NSView()
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let liveBadge = LiveBadge()
    private let waveform = WaveformView()
    private let statusLabel = NSTextField(labelWithString: "Preparing screenshots…")
    private let pencil = CaptureIconButton(symbol: "pencil", label: "Annotate the screen")
    private let camera = CaptureIconButton(symbol: "camera", label: "Take a screenshot")
    private let countLabel = NSTextField(labelWithString: "0")
    private var lastSecond = -1
    private var captureEnabled = false
    private var status: String? = "Preparing screenshots…"

    override init(frame: NSRect) {
        super.init(frame: frame)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = CaptureTheme.recording.cgColor
        dot.layer?.cornerRadius = 3
        dot.setAccessibilityElement(false)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        timeLabel.textColor = CaptureTheme.ink
        timeLabel.setAccessibilityLabel("Recording duration")
        timeLabel.lineBreakMode = .byClipping
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = CaptureTheme.ink
        countLabel.alignment = .right
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setAccessibilityLabel("Screenshots saved")
        statusLabel.font = .systemFont(ofSize: 10, weight: .medium)
        statusLabel.textColor = CaptureTheme.muted
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail

        camera.onPress = { [weak self] in self?.onCapture?() }
        pencil.onPress = { [weak self] in self?.onAnnotate?() }
        camera.isEnabled = false
        pencil.isEnabled = false
        liveBadge.isHidden = true

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        divider.setAccessibilityElement(false)

        // Waveform and status share one slot: one is always hidden.
        let centre = NSView()
        for view in [waveform, statusLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            centre.addSubview(view)
        }
        NSLayoutConstraint.activate([
            waveform.leadingAnchor.constraint(equalTo: centre.leadingAnchor),
            waveform.trailingAnchor.constraint(equalTo: centre.trailingAnchor),
            waveform.centerYAnchor.constraint(equalTo: centre.centerYAnchor),
            waveform.heightAnchor.constraint(equalToConstant: 22),
            statusLabel.leadingAnchor.constraint(equalTo: centre.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: centre.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centre.centerYAnchor),
        ])

        let row = NSStackView(views: [
            dot, timeLabel, liveBadge, centre, divider, pencil, camera, countLabel,
        ])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill  // the waveform slot takes whatever the controls leave
        row.spacing = 8
        row.setCustomSpacing(4, after: timeLabel)
        row.setCustomSpacing(12, after: centre)
        row.setCustomSpacing(10, after: divider)
        row.setCustomSpacing(2, after: pencil)
        row.setCustomSpacing(4, after: camera)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        for view in [dot, timeLabel, liveBadge, divider, pencil, camera, countLabel] {
            view.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        centre.setContentHuggingPriority(.defaultLow, for: .horizontal)
        centre.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [dot, timeLabel, divider, pencil, camera, countLabel, centre] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            timeLabel.widthAnchor.constraint(equalToConstant: 58),
            centre.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            centre.heightAnchor.constraint(equalToConstant: 22),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 16),
            pencil.widthAnchor.constraint(equalToConstant: 26),
            pencil.heightAnchor.constraint(equalToConstant: 26),
            camera.widthAnchor.constraint(equalToConstant: 26),
            camera.heightAnchor.constraint(equalToConstant: 26),
            countLabel.widthAnchor.constraint(equalToConstant: 32),
        ])
        setStatus(status)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Anything that is not a button belongs to the indicator itself, so
    // dragging it anywhere else moves it.
    override var mouseDownCanMoveWindow: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let current = view, current !== self {
            if current is CaptureIconButton { return current }
            view = current.superview
        }
        return self
    }

    func push(level: Float) { waveform.push(level) }

    func setElapsed(_ seconds: TimeInterval) {
        let total = max(0, Int(seconds))
        guard total != lastSecond else { return }
        lastSecond = total
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        timeLabel.stringValue = h > 0
            ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    func setStatus(_ status: String?) {
        self.status = status
        switch status {
        case "Preparing screenshots…": statusLabel.stringValue = "Preparing…"
        case "Screenshots unavailable": statusLabel.stringValue = "Shots unavailable"
        case "Loading voice…": statusLabel.stringValue = "Voice…"
        case "Voice unavailable": statusLabel.stringValue = "No voice"
        default: statusLabel.stringValue = status ?? ""
        }
        statusLabel.toolTip = status
        statusLabel.setAccessibilityLabel(status ?? "Screenshots ready")
        statusLabel.isHidden = status == nil
        waveform.isHidden = status != nil
        let failed = status == "Screenshots unavailable" || status == "Voice unavailable"
        statusLabel.textColor = failed ? CaptureTheme.warning : CaptureTheme.muted
    }

    func setShots(_ count: Int) {
        countLabel.stringValue = count > 999 ? "999+" : "\(count)"
        countLabel.setAccessibilityValue("\(count)")
    }

    /// The camera works as soon as the screen stream is up, even while the
    /// voice model is still loading.
    func setCaptureEnabled(_ enabled: Bool) {
        captureEnabled = enabled
        camera.isEnabled = enabled
        // Marks are for a capture, so the pencil waits for the stream too;
        // while annotating it stays live so it can always be switched off.
        pencil.isEnabled = enabled || pencil.isOn
    }

    /// Pencil lit while annotating; a dot on it while marks are on screen.
    func setAnnotating(_ on: Bool, hasMarks: Bool) {
        pencil.isOn = on
        pencil.isEnabled = captureEnabled || on
        pencil.showsBadge = hasMarks
        pencil.toolTip = on ? "Finish annotating (Esc)" : "Annotate the screen"
        pencil.setAccessibilityLabel(on ? "Finish annotating" : "Annotate the screen")
        pencil.setAccessibilityValue(hasMarks ? "Marks on screen" : "")
    }

    func setLive(_ state: LiveState) {
        liveBadge.set(state)
    }

    func flashCapture() { camera.flash() }
}

/// "LIVE" pill: the transcript is being fed to agents.
private final class LiveBadge: NSView {
    private let label = NSTextField(labelWithString: "LIVE")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 8.5, weight: .bold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 15),
        ])
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ state: HUDView.LiveState) {
        isHidden = state == .off
        let (text, color, help): (String, NSColor, String) =
            switch state {
            case .off: ("LIVE", CaptureTheme.accent, "")
            case .preparing: ("LIVE…", CaptureTheme.muted, "Live transcript is starting")
            case .on: ("LIVE", CaptureTheme.accent, "Live transcript is on: agents can follow this call")
            case .unavailable: ("LIVE ✕", CaptureTheme.warning, "Live transcript couldn't start")
            }
        label.stringValue = text
        label.textColor = color
        layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
        toolTip = help
        setAccessibilityLabel(help)
    }
}

private final class WaveformView: NSView {
    private static let barCount = 36
    private var levels = [Float](repeating: 0, count: barCount)
    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Microphone level")
    }
    required init?(coder: NSCoder) { fatalError() }

    func push(_ level: Float) {
        let value = level.isFinite ? max(0, min(1, level)) : 0
        let previous = levels.last ?? 0
        levels.removeFirst()
        levels.append(max(value, previous * 0.72))
        setAccessibilityValue(Int(value * 100))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let slot = bounds.width / CGFloat(Self.barCount)
        let width = max(1, slot * 0.56)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let latest = levels.last ?? 0
        for (i, sample) in levels.enumerated() {
            let level = reduceMotion ? latest : sample
            let height = max(2, CGFloat(level) * bounds.height)
            let rect = CGRect(
                x: CGFloat(i) * slot + (slot - width) / 2, y: (bounds.height - height) / 2,
                width: width, height: height)
            CaptureTheme.secondary.withAlphaComponent(0.4 + 0.6 * CGFloat(level)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}
