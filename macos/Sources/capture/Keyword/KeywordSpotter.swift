import Foundation

/// Listens to live mic audio and yields a `KeywordHit` each time the trigger
/// word is spoken. Audio arrives in arbitrary chunks at the mic's own sample
/// rate; the spotter keeps the last few seconds at 16 kHz and re-runs the
/// recognizer on that window every `stepSeconds`, skipping a step if the
/// previous one is still running so it never falls behind real time.
final class KeywordSpotter: @unchecked Sendable {
    typealias Recognizer = @Sendable ([Float]) async throws -> [TimedWord]

    static let sampleRate = 16_000
    /// `CAPTURE_DEBUG=1` prints what the recognizer hears each step.
    static let debug = ProcessInfo.processInfo.environment["CAPTURE_DEBUG"] == "1"

    let hits: AsyncStream<KeywordHit>

    private let continuation: AsyncStream<KeywordHit>.Continuation
    private let recognize: Recognizer
    private let windowSamples: Int
    private let stepSamples: Int
    private let lock = NSLock()
    private var matcher: KeywordMatcher
    private var window: [Float] = []
    private var sinceLastRun = 0
    private var endMs = 0
    private var running = false
    private var finished = false

    init(
        keyword: String = "capture",
        cooldownSeconds: Double = 3,
        windowSeconds: Double = 6,
        stepSeconds: Double = 1,
        recognize: @escaping Recognizer
    ) {
        (hits, continuation) = AsyncStream.makeStream()
        self.recognize = recognize
        self.windowSamples = Int(windowSeconds * Double(Self.sampleRate))
        self.stepSamples = Int(stepSeconds * Double(Self.sampleRate))
        self.matcher = KeywordMatcher(keyword: keyword, cooldownMs: Int(cooldownSeconds * 1000))
    }

    /// Convenience wiring to a loaded `LiveWhisper`.
    convenience init(keyword: String = "capture", cooldownSeconds: Double = 3, whisper: LiveWhisper) {
        self.init(keyword: keyword, cooldownSeconds: cooldownSeconds) { try await whisper.transcribe($0) }
    }

    /// Feed a chunk of mono samples at `sampleRate` Hz whose last sample was
    /// captured `endMs` into the recording session.
    func feed(_ samples: [Float], sampleRate: Double, endMs: Int) {
        let resampled = Self.resample(samples, from: sampleRate, to: Double(Self.sampleRate))
        let job: (samples: [Float], startMs: Int)? = lock.withLock {
            guard !finished else { return nil }
            window.append(contentsOf: resampled)
            if window.count > windowSamples { window.removeFirst(window.count - windowSamples) }
            self.endMs = endMs
            sinceLastRun += resampled.count
            guard sinceLastRun >= stepSamples, !running, window.count >= stepSamples else { return nil }
            sinceLastRun = 0
            running = true
            return (window, endMs - window.count * 1000 / Self.sampleRate)
        }
        guard let job else { return }

        Task {
            defer { lock.withLock { running = false } }
            guard let words = try? await recognize(job.samples) else { return }
            if Self.debug {
                let text = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
                FileHandle.standardError.write(Data("capture: heard [\(text)]\n".utf8))
            }
            let found = lock.withLock {
                finished ? [] : matcher.ingest(words, windowStartMs: job.startMs)
            }
            for hit in found { continuation.yield(hit) }
        }
    }

    func finish() {
        lock.withLock {
            finished = true
            window.removeAll()
        }
        continuation.finish()
    }

    /// Linear-interpolation resample. Plenty for speech recognition input.
    static func resample(_ input: [Float], from: Double, to: Double) -> [Float] {
        guard from != to, !input.isEmpty else { return input }
        let ratio = from / to
        let count = Int(Double(input.count) / ratio)
        return (0..<count).map { i in
            let pos = Double(i) * ratio
            let lo = Int(pos)
            let hi = min(lo + 1, input.count - 1)
            let frac = Float(pos - Double(lo))
            return input[lo] * (1 - frac) + input[hi] * frac
        }
    }
}
