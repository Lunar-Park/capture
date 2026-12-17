import AppKit
import Foundation

/// Runs screenshots for one recording: a recording indicator under the
/// region, a short rolling buffer of the region's pixels, and three ways to
/// take a shot: click the camera, say the keyword, or the menu item. Any marks
/// drawn on screen go into the shot, then clear. No video is ever written.
@MainActor
final class CaptureController {
    private let overlay = RegionOverlay()
    private let hud = RecordingHUD()
    let annotations = AnnotationController()
    private let levels = LevelBox()
    private let spotterBox = SpotterBox()
    private var activeID: UUID?
    private var hitTask: Task<Void, Never>?
    private var run: Run?

    /// What one recording's screenshots need, fixed when it starts.
    private struct Run {
        let id: UUID
        let buffer: RegionFrameBuffer
        let clock: SessionClock
        let region: CaptureRegion
        let saver: ShotSaver
    }

    /// Shots saved in the current session.
    private(set) var shotCount = 0
    /// The screen stream is up, so a click can take a shot.
    private(set) var isReady = false
    /// Fired on the main actor after each saved screenshot, and on failures.
    var onShot: ((CaptureEntry) -> Void)?
    var onError: ((String) -> Void)?
    /// Annotating started or stopped, or marks came or went.
    var onAnnotationChange: (() -> Void)?
    /// `isReady` changed.
    var onReadyChange: (() -> Void)?

    init() {
        annotations.hudFrame = { [weak self] in self?.hud.frame }
        annotations.onChange = { [weak self] in
            guard let self else { return }
            hud.setAnnotating(annotations.isActive, hasMarks: annotations.hasMarks)
            onAnnotationChange?()
        }
        hud.onCapture = { [weak self] in
            guard let self, !captureNow() else { return }
            onError?("The screen isn't ready yet. Try again in a moment.")
        }
        hud.onAnnotate = { [weak self] in self?.annotations.toggle() }
        hud.onMoved = { [weak self] in self?.annotations.placeToolbar() }
    }

    var isAnnotating: Bool { annotations.isActive }

    /// The tap to hand to `MicRecorder` before the session starts. Forwards
    /// to whichever spotter is live; a no-op between recordings.
    var sampleTap: SampleTap {
        let box = spotterBox
        let levels = levels
        return { samples, rate, endMs in
            levels.push(LevelMeter.normalized(rms: LevelMeter.rms(samples)))
            box.spotter?.feed(samples, sampleRate: rate, endMs: endMs)
        }
    }

    /// Begin capturing for `session`. Failures (permission, model) are
    /// reported through `onError` and leave audio recording unaffected.
    func start(region: CaptureRegion, session: RecordingSession) {
        stop()
        let id = UUID()
        activeID = id
        let voice = Preferences.shared.voiceTrigger
        let whisper = voice ? LiveWhisper() : nil
        shotCount = 0
        _ = levels.take()
        overlay.show(region)
        hud.show(region: region, levels: levels)
        hud.setCaptureEnabled(false)
        hud.setAnnotating(false, hasMarks: false)
        annotations.attach(region: region)

        let buffer = RegionFrameBuffer(clock: session.clock)
        buffer.onStopped = { [weak self] error in
            Task { @MainActor in
                guard self?.activeID == id else { return }
                self?.setReady(false)
                self?.hud.setStatus("Screenshots unavailable")
                self?.hitTask?.cancel()
                self?.spotterBox.spotter?.finish()
                self?.spotterBox.spotter = nil
                self?.onError?("screen capture stopped: \(error)")
            }
        }
        let run = Run(
            id: id, buffer: buffer, clock: session.clock, region: region,
            saver: ShotSaver(dir: session.dir))
        self.run = run

        let spotter = whisper.map {
            KeywordSpotter(
                keyword: Config.screenshotKeyword(),
                cooldownSeconds: Config.screenshotCooldownSeconds(),
                whisper: $0)
        }

        hitTask = Task { [weak self] in
            // Each run owns its stream and model. A stopped run cannot
            // publish a listener or unload the next recording's model.
            defer {
                spotter?.finish()
                Task {
                    await buffer.stop()
                    await whisper?.unload()
                }
            }
            do {
                try await buffer.start(region: region)
                try Task.checkCancellation()
            } catch {
                guard !Task.isCancelled, self?.activeID == id else { return }
                self?.hud.setStatus("Screenshots unavailable")
                self?.onError?("Screenshots are unavailable: \(error)")
                return
            }
            guard self?.activeID == id else { return }
            // The camera needs only the stream; the voice model can still be
            // loading.
            self?.setReady(true)

            guard let whisper, let spotter else {
                self?.hud.setStatus(nil)
                // Nothing to listen for: hold the stream open until stop.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                return
            }
            self?.hud.setStatus("Loading voice…")
            do {
                try await whisper.prepare()
                try Task.checkCancellation()
            } catch {
                guard !Task.isCancelled, self?.activeID == id else { return }
                self?.hud.setStatus("Voice unavailable")
                self?.onError?("The voice trigger couldn't start (\(error)). The camera button still works.")
                // The camera still works; keep the stream until stop.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                return
            }
            guard self?.activeID == id else { return }
            // Only start listening once the model is ready.
            self?.hud.setStatus(nil)
            self?.spotterBox.spotter = spotter
            log("listening for \"\(Config.screenshotKeyword())\" in \(Int(region.rect.width))×\(Int(region.rect.height)) region")
            for await hit in spotter.hits {
                guard !Task.isCancelled, self?.activeID == id, let run = self?.run, run.id == id
                else { break }
                _ = self?.takeShot(run: run, ms: hit.ms, source: .voice)
            }
        }
    }

    func stop() {
        activeID = nil
        run = nil
        hitTask?.cancel()
        spotterBox.spotter?.finish()
        spotterBox.spotter = nil
        hitTask = nil
        annotations.detach()
        overlay.hide()
        hud.hide()
        setReady(false)
    }

    /// Take a screenshot now, as the camera button does. False when the
    /// screen stream isn't up yet or has no frame.
    @discardableResult
    func captureNow() -> Bool {
        guard let run, isReady else { return false }
        return takeShot(run: run, ms: run.clock.nowMs(), source: .click)
    }

    func toggleAnnotation() { annotations.toggle() }

    /// Show the live-feed state on the indicator.
    func setLive(_ state: HUDView.LiveState) { hud.setLive(state) }

    // MARK: -

    private func setReady(_ ready: Bool) {
        guard isReady != ready else { return }
        isReady = ready
        hud.setCaptureEnabled(ready)
        onReadyChange?()
    }

    /// Save the frame nearest `ms` with whatever marks are on screen, then
    /// clear them. The marks are painted onto the saved image rather than
    /// recorded from the screen, so they are exactly as drawn and the
    /// screen stream never carries them.
    private func takeShot(run: Run, ms: Int, source: CaptureSource) -> Bool {
        guard let image = run.buffer.frame(nearestMs: ms) else {
            log("\(source.rawValue) shot at \(ms) ms but no screen frame was buffered")
            return false
        }
        let strokes = annotations.snapshot()
        if !strokes.isEmpty { annotations.clearAfterCapture() }
        hud.flashCapture()
        let regionSize = run.region.rect.size
        Task { [weak self] in
            do {
                let entry = try await run.saver.save(
                    frame: ShotImage(image: image), strokes: strokes, regionSize: regionSize,
                    ms: ms, source: source)
                log("\(source.rawValue) shot at \(ms) ms → \(entry.file)\(entry.isAnnotated ? " (annotated)" : "")")
                guard let self, activeID == run.id else { return }
                shotCount = max(shotCount, entry.index)
                hud.setShots(shotCount)
                onShot?(entry)
            } catch {
                self?.onError?("screenshot failed: \(error)")
            }
        }
        return true
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data("capture: \(message)\n".utf8))
}

/// Lets the audio-thread tap see the current spotter without touching the
/// main actor.
final class SpotterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _spotter: KeywordSpotter?

    var spotter: KeywordSpotter? {
        get { lock.withLock { _spotter } }
        set { lock.withLock { _spotter = newValue } }
    }
}
