import Foundation

/// Owns the live transcript for the app: starts and stops it with a
/// recording (or from the menu mid-call), hands the audio taps to the
/// recorders, keeps the feed's heartbeat, and reports state for the
/// indicator.
@MainActor
final class LiveCoordinator {
    enum State: Equatable {
        case off, preparing, on, unavailable
    }

    private let root: URL
    private let box = LiveTapBox()
    private var transcriber: LiveTranscriber?
    private var recognizer: LiveRecognizer?
    private var feed: LiveFeed?
    private var heartbeat: Timer?
    private var generation = 0

    private(set) var state = State.off {
        didSet { if state != oldValue { onState?(state) } }
    }
    var onState: ((State) -> Void)?

    init(root: URL) {
        self.root = root
    }

    /// Taps for the recorders. Fixed for a recording; they feed whichever
    /// transcriber is live, and do nothing otherwise.
    var micTap: SampleTap { box.tap(.mic) }
    var systemTap: SampleTap { box.tap(.system) }

    var isRunning: Bool { transcriber != nil }

    /// Start following the recording in `dir`. `clock` is the session's.
    func begin(dir: URL, clock: SessionClock) {
        guard transcriber == nil else { return }
        generation += 1
        let mine = generation
        let recognizer = LiveRecognizer()
        let feed = LiveFeed(dir: dir, root: root, clock: { clock.nowMs() })
        let transcriber = LiveTranscriber(recognizer: recognizer, feed: feed)
        transcriber.onFailure = { [weak self] message in
            Task { @MainActor in self?.failed(message, generation: mine) }
        }
        self.recognizer = recognizer
        self.feed = feed
        self.transcriber = transcriber
        box.transcriber = transcriber
        state = .preparing

        Task { [weak self] in
            await feed.open()
            do {
                try await recognizer.prepare()
                await MainActor.run {
                    guard let self, self.generation == mine, self.transcriber != nil else { return }
                    self.state = .on
                }
            } catch {
                await MainActor.run { self?.failed("\(error)", generation: mine) }
            }
        }

        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let feed = self?.feed else { return }
                Task { await feed.heartbeat() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    /// Stop following. The feed finishes its last lines in the background;
    /// the returned task completes when they are written (a few file writes,
    /// no model work), for a caller about to exit.
    @discardableResult
    func end() -> Task<Void, Never>? {
        guard let transcriber else {
            state = .off  // clears a LIVE ✕ left by a failed start
            return nil
        }
        let recognizer = self.recognizer
        box.transcriber = nil
        self.transcriber = nil
        self.recognizer = nil
        self.feed = nil
        heartbeat?.invalidate()
        heartbeat = nil
        state = .off
        // Detached: at quit the main thread waits on this, so it must not need it.
        let finishing = Task.detached { await transcriber.finish() }
        Task {
            await finishing.value
            await recognizer?.release()
        }
        return finishing
    }

    /// A screenshot was saved: the feed lists it among the lines.
    func record(_ entry: CaptureEntry) {
        guard let feed else { return }
        Task { await feed.append(capture: entry) }
    }

    // MARK: -

    /// The recognizer can't run. Stop feeding it, close the files, and leave the
    /// indicator on LIVE ✕: nothing may keep running, or be retried, behind it.
    private func failed(_ message: String, generation: Int) {
        guard self.generation == generation, let transcriber else { return }
        FileHandle.standardError.write(Data("live: \(message)\n".utf8))
        box.transcriber = nil
        self.transcriber = nil
        recognizer = nil
        feed = nil
        heartbeat?.invalidate()
        heartbeat = nil
        Task.detached { await transcriber.finish() }
        state = .unavailable
        notifyUser(
            title: "Capture — live transcript unavailable",
            body: "The recording continues. \(message)")
    }
}
