import Foundation

/// Follows both tracks of a recording and writes what is said as it is said.
/// Each track keeps its last 14 s at 16 kHz; every couple of seconds while
/// someone is talking, the recognizer reads that window and the assembler
/// turns the overlapping readings into finished lines (`LiveAssembler`).
/// Lines are final once written. It is a draft for agents to follow; the
/// full-quality transcript still comes from the recording afterwards.
final class LiveTranscriber: @unchecked Sendable {
    /// One speaker's half: audio window, stitching state, and a lock for it.
    private final class Side: @unchecked Sendable {
        let speaker: String
        let buffer = LiveTrackBuffer()
        let lock = NSLock()
        var assembler: LiveAssembler

        init(speaker: String) {
            self.speaker = speaker
            assembler = LiveAssembler(speaker: speaker)
        }
    }

    private let recognizer: LiveRecognizer
    private let feed: LiveFeed
    private let sides: [TrackKind: Side]
    private let lock = NSLock()
    /// No more audio is wanted (the recording is ending or live was switched off).
    private var accepting = true
    /// Nothing more may be written.
    private var closed = false
    private var reportedFailure = false

    /// Fired once if the recognizer can't run (model missing, no network the
    /// first time).
    var onFailure: (@Sendable (String) -> Void)?

    init(recognizer: LiveRecognizer, feed: LiveFeed) {
        self.recognizer = recognizer
        self.feed = feed
        sides = [
            .mic: Side(speaker: TrackKind.mic.speaker),
            .system: Side(speaker: TrackKind.system.speaker),
        ]
    }

    /// Audio from a track's tap: mono samples at `rate` ending `endMs` into the
    /// session. Called on audio threads; does little and returns.
    func feed(_ kind: TrackKind, samples: [Float], rate: Double, endMs: Int) {
        guard lock.withLock({ accepting }), let side = sides[kind] else { return }
        guard let job = side.buffer.append(samples, rate: rate, endMs: endMs) else { return }
        Task { [self] in await run(job, on: side) }
    }

    /// Stop listening and make everything still pending final. A pass already
    /// running is let land, and the last couple of seconds of speech, which
    /// no pass has read yet, get one more.
    func finish() async {
        lock.withLock { accepting = false }
        let patience = Date().addingTimeInterval(3)
        while sides.values.contains(where: { $0.buffer.isRunning }), Date() < patience {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        for side in sides.values {
            if let last = side.buffer.takeFinalJob() { await run(last, on: side) }
        }
        lock.withLock { closed = true }
        for side in sides.values {
            let lines = side.lock.withLock { side.assembler.flush() }
            for line in lines { await feed.append(segment: line) }
            await feed.setPartial(speaker: side.speaker, text: "")
        }
        await feed.close()
    }

    // MARK: -

    /// Seconds from the model as whole milliseconds. A bad value from the
    /// model must not be able to trap the audio pipeline.
    static func millis(_ seconds: TimeInterval) -> Int {
        seconds.isFinite ? Int(max(-1e6, min(1e6, seconds)) * 1000) : 0
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func run(_ job: LiveTrackBuffer.Job, on side: Side) async {
        defer { side.buffer.finishJob() }
        guard !isClosed else { return }
        do {
            let heard = try await recognizer.words(in: job.samples)
            guard !isClosed else { return }
            let words = heard.map {
                LiveWord(
                    text: $0.text, startMs: job.startMs + Self.millis($0.start),
                    endMs: job.startMs + Self.millis($0.end))
            }
            let (lines, partial) = side.lock.withLock {
                let lines = side.assembler.ingest(words, windowEndMs: job.endMs)
                return (lines, side.assembler.partialText)
            }
            for line in lines { await feed.append(segment: line) }
            await feed.setPartial(speaker: side.speaker, text: partial)
        } catch {
            let first = lock.withLock { () -> Bool in
                defer { reportedFailure = true }
                return !reportedFailure
            }
            if first { onFailure?("\(error)") }
        }
    }
}

/// Hands the audio taps a transcriber that can come and go. The taps are
/// fixed when a recording starts; the live feed can be switched on or off
/// from the menu partway through.
final class LiveTapBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: LiveTranscriber?

    var transcriber: LiveTranscriber? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func tap(_ kind: TrackKind) -> SampleTap {
        { [self] samples, rate, endMs in
            transcriber?.feed(kind, samples: samples, rate: rate, endMs: endMs)
        }
    }
}
