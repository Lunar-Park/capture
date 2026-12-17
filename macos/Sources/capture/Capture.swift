import AppKit
import AVFoundation
import ArgumentParser
import Foundation

@main
struct Capture: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "capture",
        abstract: "Local meeting recorder + transcriber. Records mic and system audio as two tracks, then transcribes on-device.",
        subcommands: [Run.self, Doctor.self, Install.self, Mcp.self],
        defaultSubcommand: Run.self
    )
}

struct Run: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run the menu-bar daemon (default)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        // ArgumentParser invokes run() on the main thread; promote that fact
        // to the type system so AppKit calls are cleanly isolated.
        try MainActor.assumeIsolated { try runMain() }
    }

    @MainActor
    private func runMain() throws {
        let root = Config.resolveRoot(cliOverride: out)

        // Keep the menu available even when microphone permission was denied.
        // Recording reports permission failures when the user tries to start.
        // Only an unusable output folder prevents launch.
        let checks = [DoctorReport.checkRecordingsRoot(root)]
        if !DoctorReport.allOK(checks) {
            FileHandle.standardError.write(Data("startup checks failed:\n".utf8))
            DoctorReport.print(checks)
            throw ExitCode(1)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let controller = AppController(root: root)

        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            FileHandle.standardError.write(Data("\nshutting down\n".utf8))
            MainActor.assumeIsolated { controller.shutdown() }
        }
        sigint.resume()
        signal(SIGINT, SIG_IGN)

        // `kill -USR1 <pid>` toggles recording, for scripting and testing.
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { MainActor.assumeIsolated { controller.toggle() } }
        usr1.resume()
        signal(SIGUSR1, SIG_IGN)

        FileHandle.standardError.write(
            Data(
                "capture up · recordings → \(root.path) · ^C to quit\n".utf8
            ))
        app.run()
    }
}

struct Mcp: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Agent connector: an MCP server on stdin/stdout so Claude, Codex or any MCP client can follow a call live and read recordings. Read-only."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    func run() throws {
        let reader = LiveReader(root: Config.resolveRoot(cliOverride: out))
        StdioTransport(server: MCPServer(reader: reader)).runUntilClosed()
    }
}

/// Newline-delimited JSON-RPC on stdin and stdout, the MCP stdio transport.
/// Each request runs on its own task, so a long `live_wait` never blocks a
/// `ping` or a cancellation behind it.
final class StdioTransport: @unchecked Sendable {
    private let server: MCPServer
    private let writeLock = NSLock()
    private let inFlight = DispatchGroup()

    init(server: MCPServer) {
        self.server = server
    }

    func runUntilClosed() -> Never {
        while let line = readLine(strippingNewline: true) {
            let message = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.isEmpty { continue }
            inFlight.enter()
            Task { [self] in
                defer { inFlight.leave() }
                if let reply = await server.handle(line: message) { send(reply) }
            }
        }
        // The client closed stdin. Let quick requests answer (a client that
        // sends a batch and closes still gets its replies); a long wait is cut.
        _ = inFlight.wait(timeout: .now() + 3)
        exit(0)
    }

    private func send(_ text: String) {
        writeLock.withLock { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check microphone, system audio, and recordings folder."
    )

    func run() throws {
        let checks = DoctorReport.run(recordingsRoot: Config.resolveRoot(cliOverride: nil))
        DoctorReport.print(checks)
        if !DoctorReport.allOK(checks) {
            throw ExitCode(1)
        }
    }
}

/// Owns the menu bar, the current recording session, and the elapsed-time
/// ticker. All state transitions happen on the main actor.
@MainActor
final class AppController {
    private let root: URL
    private let menuBar = MenuBarController()
    private let transcription = TranscriptionCoordinator()
    private var session: RecordingSession?
    private var captureStatus = RecordingSession.CaptureStatus.allHealthy
    private var ticker: Timer?
    private let picker = RegionPicker()
    private let capture = CaptureController()
    private let live: LiveCoordinator
    private var liveFlush: Task<Void, Never>?
    private var region = RegionStore.load()
    private let hotkey = Hotkey()
    private var picking = false
    private var startTask: Task<Void, Never>?
    private var hotkeyRetry: Timer?

    init(root: URL) {
        self.root = root
        self.live = LiveCoordinator(root: root)
        menuBar.onSelectRegion = { [weak self] in self?.selectRegion() }
        menuBar.onClearRegion = { [weak self] in self?.setRegion(nil) }
        capture.onShot = { [weak self] entry in
            self?.refreshMenu()
            self?.live.record(entry)
        }
        capture.onAnnotationChange = { [weak self] in self?.refreshCaptureMenu() }
        capture.onReadyChange = { [weak self] in self?.refreshCaptureMenu() }
        live.onState = { [weak self] state in
            self?.capture.setLive(Self.indicator(for: state))
        }
        menuBar.onCaptureNow = { [weak self] in self?.capture.captureNow() }
        menuBar.onToggleAnnotate = { [weak self] in self?.capture.toggleAnnotation() }
        menuBar.onToggleVoice = { [weak self] in self?.toggleVoice() }
        menuBar.onToggleLive = { [weak self] in self?.toggleLive() }
        capture.onError = { message in
            FileHandle.standardError.write(Data("capture: \(message)\n".utf8))
            notifyUser(title: "Capture — screenshot problem", body: message)
        }
        menuBar.updateRegion(region, shots: nil, keyword: Config.screenshotKeyword())
        menuBar.onToggle = { [weak self] in self?.toggle() }
        menuBar.onOpenFolder = { [weak self] in self?.openFolder() }
        menuBar.onQuit = { [weak self] in self?.shutdown() }
        menuBar.update(.idle)
        refreshPreferences()
        startHotkey()

        Task { [transcription, root] in
            await transcription.setStatusHandler { status in
                Task { @MainActor [weak self] in
                    self?.showTranscription(status)
                }
            }
            await transcription.resumePending(root: root)
        }
    }

    /// fn + shift toggles recording. Until the permissions are granted the
    /// menu shows why the shortcut is off, and registration is retried every
    /// two seconds, so granting them takes effect without a relaunch.
    private func startHotkey() {
        do {
            try hotkey.start { [weak self] in self?.toggle() }
            menuBar.updateHotkey(active: true)
            hotkeyRetry?.invalidate()
            hotkeyRetry = nil
        } catch {
            menuBar.updateHotkey(active: false)
            if hotkeyRetry == nil {
                _ = Hotkey.requestTrust()
                FileHandle.standardError.write(Data("hotkey: \(error)\n".utf8))
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.startHotkey() }
                }
                RunLoop.main.add(timer, forMode: .common)
                hotkeyRetry = timer
            }
        }
    }

    /// Stop any live session cleanly (finalizing files) and exit.
    func shutdown() {
        hotkey.stop()
        startTask?.cancel()
        picker.cancel()
        stopSession()
        // The live feed's last lines are a few file writes; give them a moment.
        if let flush = liveFlush {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await flush.value
                done.signal()
            }
            _ = done.wait(timeout: .now() + 2)
        }
        NSApp.terminate(nil)
    }

    /// Starting a recording first asks which part of the screen to capture
    /// (Esc cancels and nothing starts). Set `ask_each_time` false in the
    /// config to reuse the last region instead.
    func toggle() {
        if session != nil {
            stopSession()
            return
        }
        // The shortcut pressed while the picker is up backs out of it.
        if picking {
            startTask?.cancel()
            picker.cancel()
            return
        }
        picking = true
        startTask = Task { [weak self] in
            guard let self else { return }
            defer { picking = false; startTask = nil }
            let validRegion = region.map { selected in
                NSScreen.screens.contains { screen in
                    screen.displayID == selected.displayID
                        && CGRect(origin: .zero, size: screen.frame.size).contains(selected.rect)
                        && RegionGeometry.isUsable(selected.rect)
                }
            } ?? false
            if !validRegion || Config.askRegionEachTime() {
                guard let picked = await picker.pick() else { return }
                setRegion(picked)
            }
            // An audio device opened before the permission prompt is
            // answered delivers silence for the whole session, so settle
            // microphone access first.
            guard !Task.isCancelled else { return }
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard allowed else {
                notifyUser(title: "Capture — microphone access needed",
                           body: "Allow Capture in System Settings → Privacy & Security → Microphone, then try again.")
                return
            }
            startSession()
        }
    }

    private func startSession() {
        do {
            // The mic feeds the keyword spotter (when a region is chosen) and
            // the live transcript; system audio feeds the live transcript.
            let mic = MicRecorder()
            let system = SystemAudioRecorder()
            let liveMic = live.micTap
            if region != nil {
                let spotterTap = capture.sampleTap
                mic.sampleTap = { samples, rate, endMs in
                    spotterTap(samples, rate, endMs)
                    liveMic(samples, rate, endMs)
                }
            } else {
                mic.sampleTap = liveMic
            }
            system.sampleTap = live.systemTap
            let newSession = try RecordingSession(root: root, recorders: [system, mic])
            newSession.onStatus = { [weak self] status in
                self?.captureStatus = status
                self?.refreshMenu()
            }
            newSession.onDegraded = { kind in
                // The session fires this once per degradation episode, so the
                // user gets one notification, not one per watchdog tick.
                notifyUser(
                    title: "Capture — \(kind.label) capture lost",
                    body: "Recovery failed; the recording will be marked incomplete."
                )
            }
            try newSession.start()
            session = newSession
            captureStatus = .allHealthy
            if let region { capture.start(region: region, session: newSession) }
            if Preferences.shared.liveTranscript {
                live.begin(dir: newSession.dir, clock: newSession.clock)
            }
            FileHandle.standardError.write(Data("● recording → \(newSession.dir.path)\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("recording start failed: \(error)\n".utf8))
            notifyUser(title: "Capture — recording failed", body: "\(error)")
            return
        }

        refreshMenu()
        // Explicitly .common so the elapsed counter and menu state keep
        // updating while the menu is open (event-tracking run-loop mode).
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopSession() {
        guard let session else { return }
        capture.stop()
        let result = session.stop()
        liveFlush = live.end()
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        FileHandle.standardError.write(
            Data(
                "○ stopped · \(elapsed) · \(result.status.rawValue) · \(session.dir.path)\n".utf8
            ))
        self.session = nil
        captureStatus = .allHealthy
        ticker?.invalidate()
        ticker = nil
        menuBar.update(.idle)
        menuBar.updateRegion(region, shots: nil, keyword: Config.screenshotKeyword())
        refreshCaptureMenu()

        // Warn about a gap before the later "transcript ready" notification
        // implies everything went fine. Transcription still runs — recovered
        // and incomplete sessions keep whatever audio they have.
        switch result.status {
        case .complete:
            break
        case .recovered:
            notifyUser(
                title: "Capture — recording recovered",
                body: "Capture was interrupted and resumed; see meta.json for the gap."
            )
        case .incomplete:
            notifyUser(
                title: "Capture — recording incomplete",
                body: "Part of the session was not captured; see meta.json."
            )
        }
        let dir = session.dir
        Task { [transcription] in await transcription.enqueue(dir) }
    }

    private func selectRegion() {
        guard !picking, session == nil else { return }
        picking = true
        startTask = Task { [weak self] in
            guard let self else { return }
            defer { picking = false; startTask = nil }
            guard let picked = await picker.pick(), !Task.isCancelled else { return }
            setRegion(picked)
        }
    }

    private func setRegion(_ new: CaptureRegion?) {
        region = new
        RegionStore.save(new)
        menuBar.updateRegion(
            new, shots: session == nil ? nil : capture.shotCount, keyword: Config.screenshotKeyword())
        if session != nil {
            notifyUser(
                title: "Capture — capture region updated",
                body: "Applies from the next recording.")
        }
    }

    /// Rebuild the menu presentation from capture status plus elapsed time.
    private func refreshMenu() {
        guard let session else { return }
        let elapsed = Self.format(Date().timeIntervalSince(session.startedAt))
        let display: MenuBarController.Display
        switch captureStatus.display {
        case .healthy:
            display = .recording(elapsed: elapsed)
        case .recovering(let kind):
            display = .recovering(track: kind.label, elapsed: elapsed)
        case .degraded(let kind):
            display = .degraded(track: kind.label, elapsed: elapsed)
        }
        menuBar.update(display, signalWarning: captureStatus.signalWarning)
        menuBar.updateRegion(region, shots: capture.shotCount, keyword: Config.screenshotKeyword())
    }

    private static func indicator(for state: LiveCoordinator.State) -> HUDView.LiveState {
        switch state {
        case .off: return .off
        case .preparing: return .preparing
        case .on: return .on
        case .unavailable: return .unavailable
        }
    }

    /// Take Screenshot and Annotate follow the recording's screen stream.
    private func refreshCaptureMenu() {
        menuBar.updateCapture(
            ready: session != nil && capture.isReady, annotating: capture.isAnnotating)
    }

    private func refreshPreferences() {
        menuBar.updatePreferences(
            voice: Preferences.shared.voiceTrigger, live: Preferences.shared.liveTranscript)
    }

    /// The keyword listener loads with the recording, so a change applies from
    /// the next one.
    private func toggleVoice() {
        Preferences.shared.voiceTrigger.toggle()
        refreshPreferences()
        if session != nil {
            notifyUser(
                title: "Capture — voice trigger \(Preferences.shared.voiceTrigger ? "on" : "off")",
                body: "Applies from the next recording.")
        }
    }

    /// The live feed can start or stop mid-call: turn it on to bring an agent
    /// in, off when the conversation shouldn't be shared.
    private func toggleLive() {
        Preferences.shared.liveTranscript.toggle()
        refreshPreferences()
        guard let session else { return }
        if Preferences.shared.liveTranscript {
            live.begin(dir: session.dir, clock: session.clock)
        } else {
            liveFlush = live.end()
        }
    }

    private func showTranscription(_ status: TranscriptionCoordinator.Status) {
        switch status {
        case .idle:
            menuBar.updateTranscription(nil)
        case .transcribing(let name, let queued):
            menuBar.updateTranscription(
                queued > 0 ? "transcribing \(name) · \(queued) queued" : "transcribing \(name)"
            )
        case .failed(let name):
            menuBar.updateTranscription("transcription failed · \(name)")
        }
    }

    private func tick() {
        refreshMenu()
    }

    private func openFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    private static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}
