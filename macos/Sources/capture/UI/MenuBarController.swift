import AppKit

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController {
    /// What the menu communicates about capture. Recovering and degraded are
    /// distinct from healthy recording so a user glancing mid-meeting can see
    /// that something happened; elapsed time stays visible in every recording
    /// state.
    enum Display: Equatable {
        case idle
        case recording(elapsed: String)
        case recovering(track: String, elapsed: String)
        case degraded(track: String, elapsed: String)
    }

    private let statusItem: NSStatusItem
    private let stateLabel: NSMenuItem
    private let warningLabel: NSMenuItem
    private let transcriptionLabel: NSMenuItem
    private let toggleItem: NSMenuItem
    private let hotkeyLabel: NSMenuItem
    private let regionLabel: NSMenuItem
    private let regionItem: NSMenuItem
    private let clearRegionItem: NSMenuItem
    private let captureItem: NSMenuItem
    private let annotateItem: NSMenuItem
    private let voiceItem: NSMenuItem
    private let liveItem: NSMenuItem

    var onToggle: (() -> Void)?
    var onCaptureNow: (() -> Void)?
    var onToggleAnnotate: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onToggleLive: (() -> Void)?
    var onSelectRegion: (() -> Void)?
    var onClearRegion: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onQuit: (() -> Void)?

    init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.autoenablesItems = false

        stateLabel = NSMenuItem(title: "Capture · Ready", action: nil, keyEquivalent: "")
        stateLabel.isEnabled = false
        menu.addItem(stateLabel)

        warningLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        warningLabel.isEnabled = false
        warningLabel.isHidden = true
        menu.addItem(warningLabel)

        transcriptionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        transcriptionLabel.isEnabled = false
        transcriptionLabel.isHidden = true
        menu.addItem(transcriptionLabel)

        menu.addItem(.separator())

        toggleItem = NSMenuItem(
            title: "Start Recording",
            action: #selector(toggleClicked),
            keyEquivalent: "r"
        )
        menu.addItem(toggleItem)

        hotkeyLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        hotkeyLabel.isEnabled = false
        menu.addItem(hotkeyLabel)

        captureItem = NSMenuItem(
            title: "Take Screenshot", action: #selector(captureClicked), keyEquivalent: "")
        captureItem.isEnabled = false
        menu.addItem(captureItem)

        annotateItem = NSMenuItem(
            title: "Annotate Screen", action: #selector(annotateClicked), keyEquivalent: "")
        annotateItem.isEnabled = false
        menu.addItem(annotateItem)

        menu.addItem(.separator())

        regionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        regionLabel.isEnabled = false
        regionLabel.isHidden = true
        menu.addItem(regionLabel)

        regionItem = NSMenuItem(
            title: "Select Capture Region…", action: #selector(selectRegionClicked),
            keyEquivalent: "s")
        menu.addItem(regionItem)

        clearRegionItem = NSMenuItem(
            title: "Clear Capture Region", action: #selector(clearRegionClicked), keyEquivalent: "")
        clearRegionItem.isHidden = true
        menu.addItem(clearRegionItem)

        menu.addItem(.separator())

        voiceItem = NSMenuItem(
            title: "Voice Trigger", action: #selector(voiceClicked), keyEquivalent: "")
        menu.addItem(voiceItem)

        liveItem = NSMenuItem(
            title: "Live Transcript for Agents", action: #selector(liveClicked), keyEquivalent: "")
        menu.addItem(liveItem)

        menu.addItem(.separator())

        let openFolder = NSMenuItem(
            title: "Open Recordings Folder",
            action: #selector(openFolderClicked),
            keyEquivalent: "o"
        )
        menu.addItem(openFolder)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Capture",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        for item in [
            toggleItem, regionItem, clearRegionItem, openFolder, quit, captureItem, annotateItem,
            voiceItem, liveItem,
        ] {
            item.target = self
        }
        Self.symbol("record.circle", on: toggleItem)
        Self.symbol("viewfinder", on: regionItem)
        Self.symbol("xmark.circle", on: clearRegionItem)
        Self.symbol("folder", on: openFolder)
        Self.symbol("keyboard", on: hotkeyLabel)
        Self.symbol("camera", on: captureItem)
        Self.symbol("pencil", on: annotateItem)
        Self.symbol("waveform", on: voiceItem)
        Self.symbol("text.bubble", on: liveItem)

        statusItem.menu = menu

        if let button = statusItem.button {
            let image = Self.cameraImage()
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect capture state in the icon tint and menu item titles. The menu
    /// bar shows only the camera (red while healthy, orange while capture is
    /// recovering or lost); the elapsed counter lives in the menu's state
    /// label. Call once a second while recording and on every status change.
    /// `signalWarning` is a secondary diagnostic (exact digital silence on a
    /// track that is still delivering callbacks) — its own line, never the
    /// same visual state as stopped callbacks.
    func update(_ display: Display, signalWarning: Bool = false) {
        switch display {
        case .idle:
            stateLabel.title = "Capture · Ready"
            setToggle(recording: false)
            statusItem.button?.contentTintColor = nil
        case .recording(let elapsed):
            stateLabel.title = "Recording · \(elapsed)"
            setToggle(recording: true)
            statusItem.button?.contentTintColor = .systemRed
        case .recovering(let track, let elapsed):
            stateLabel.title = "Recovering \(track) · \(elapsed)"
            setToggle(recording: true)
            statusItem.button?.contentTintColor = .systemOrange
        case .degraded(let track, let elapsed):
            stateLabel.title = "\(track.capitalized) lost · \(elapsed)"
            setToggle(recording: true)
            statusItem.button?.contentTintColor = .systemOrange
        }
        statusItem.button?.toolTip = stateLabel.title
        statusItem.button?.setAccessibilityLabel("Capture")
        statusItem.button?.setAccessibilityValue(stateLabel.title)
        let warn = signalWarning && display != .idle
        warningLabel.title = warn ? "System audio is silent" : ""
        warningLabel.isHidden = !warn
    }

    private func setToggle(recording: Bool) {
        regionItem.isEnabled = !recording
        clearRegionItem.isEnabled = !recording
        toggleItem.title = recording ? "Stop Recording" : "Start Recording"
        Self.symbol(recording ? "stop.circle" : "record.circle", on: toggleItem)
    }

    private static func symbol(_ name: String, on item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    /// Take Screenshot and Annotate Screen work while a recording's screen
    /// stream is up; Annotate shows a check while the marks layer is live.
    func updateCapture(ready: Bool, annotating: Bool) {
        captureItem.isEnabled = ready
        annotateItem.isEnabled = ready
        annotateItem.state = annotating ? .on : .off
        annotateItem.title = annotating ? "Finish Annotating" : "Annotate Screen"
    }

    /// The two switches the menu flips.
    func updatePreferences(voice: Bool, live: Bool) {
        voiceItem.state = voice ? .on : .off
        liveItem.state = live ? .on : .off
    }

    /// Show whether the fn + shift shortcut is live or waiting on permissions.
    func updateHotkey(active: Bool) {
        hotkeyLabel.title =
            active
            ? "Shortcut: fn + shift"
            : "Shortcut off · allow Accessibility"
    }

    /// Reflect the capture region and screenshot count. Nil region hides the
    /// status line and the clear item.
    func updateRegion(_ region: CaptureRegion?, shots: Int?, keyword: String) {
        guard let region else {
            regionLabel.isHidden = true
            clearRegionItem.isHidden = true
            return
        }
        let size = "\(Int(region.rect.width))×\(Int(region.rect.height))"
        regionLabel.title =
            shots.map { "Region \(size) · say “\(keyword)” · \($0) shots" }
            ?? "Region \(size) · say “\(keyword)” or click the camera"
        regionLabel.isHidden = false
        clearRegionItem.isHidden = false
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. Independent of recording state — a new recording
    /// can run while the last one transcribes.
    func updateTranscription(_ text: String?) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
    }

    /// Native vector symbol stays crisp at menu-bar scale and follows macOS
    /// template rendering in light, dark, and highlighted menus.
    private static func cameraImage() -> NSImage? {
        NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Capture")?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
    }

    @objc private func toggleClicked() { onToggle?() }
    @objc private func captureClicked() { onCaptureNow?() }
    @objc private func annotateClicked() { onToggleAnnotate?() }
    @objc private func voiceClicked() { onToggleVoice?() }
    @objc private func liveClicked() { onToggleLive?() }
    @objc private func selectRegionClicked() { onSelectRegion?() }
    @objc private func clearRegionClicked() { onClearRegion?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func quitClicked() { onQuit?() }
}
