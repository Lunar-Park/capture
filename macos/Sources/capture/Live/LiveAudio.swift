@preconcurrency import AVFoundation
import Foundation

/// A mono mixdown of a recorded buffer, for listeners that want one channel
/// (the keyword spotter, the live transcript). Mono passes through. Stereo is
/// averaged, interleaved or not; more than two channels use the first two,
/// the same rule as the mic's own mixdown.
enum TapMix {
    static func mono(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let data = buffer.floatChannelData else { return nil }
        let channels = Int(buffer.format.channelCount)
        guard channels > 0 else { return nil }
        if channels == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: frames))
        }
        let used = min(channels, 2)
        var out = [Float](repeating: 0, count: frames)
        if buffer.format.isInterleaved {
            let samples = data[0]
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<used { sum += samples[i * channels + c] }
                out[i] = sum / Float(used)
            }
        } else {
            for c in 0..<used {
                let plane = data[c]
                for i in 0..<frames { out[i] += plane[i] }
            }
            let scale = 1 / Float(used)
            for i in 0..<frames { out[i] *= scale }
        }
        return out
    }
}

/// Converts a stream of mono chunks to 16 kHz, keeping the converter's state
/// between chunks so the seams are clean. Linear interpolation is the
/// fallback if the converter can't be built.
final class StreamResampler {
    static let targetRate = 16_000.0

    private let output = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: StreamResampler.targetRate, channels: 1,
        interleaved: false)!
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var sourceRate = 0.0

    func convert(_ samples: [Float], rate: Double) -> [Float] {
        guard !samples.isEmpty, rate > 0 else { return [] }
        if rate == Self.targetRate { return samples }
        if converter == nil || sourceRate != rate { rebuild(rate: rate) }
        guard let converter, let inputFormat,
            let input = AVAudioPCMBuffer(
                pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
            let out = AVAudioPCMBuffer(
                pcmFormat: output,
                frameCapacity: AVAudioFrameCount(Double(samples.count) * Self.targetRate / rate) + 64)
        else { return KeywordSpotter.resample(samples, from: rate, to: Self.targetRate) }

        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            input.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let data = out.floatChannelData, out.frameLength > 0 else {
            return KeywordSpotter.resample(samples, from: rate, to: Self.targetRate)
        }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }

    private func rebuild(rate: Double) {
        sourceRate = rate
        inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        converter = inputFormat.flatMap { AVAudioConverter(from: $0, to: output) }
        converter?.primeMethod = .none
    }
}

/// The last few seconds of one track at 16 kHz, with the bookkeeping that
/// decides when the recognizer should look again. Fed from an audio thread;
/// everything is under one lock.
final class LiveTrackBuffer: @unchecked Sendable {
    /// One recognizer pass: the audio and where it sits on the session clock.
    struct Job: Sendable {
        let samples: [Float]
        let startMs: Int
        let endMs: Int
    }

    static let rate = 16_000

    private let lock = NSLock()
    private let resampler = StreamResampler()
    private let windowSamples: Int
    private let stepSamples: Int
    private let graceMs: Int
    private let voiceThreshold: Float

    private var samples: [Float] = []
    private var endMs = 0
    /// When someone last spoke; nil until anyone has.
    private var lastVoiceMs: Int?
    private var sinceJob = 0
    private var running = false

    /// - Parameters:
    ///   - windowSeconds: how much audio each pass reads (the model takes at most 15 s)
    ///   - stepSeconds: how often to look again
    ///   - graceSeconds: keep looking this long after the last voice, so a
    ///     sentence that just ended is finished and committed
    ///   - voiceThreshold: RMS that counts as someone speaking
    init(
        windowSeconds: Double = 14, stepSeconds: Double = 2, graceSeconds: Double = 5,
        voiceThreshold: Float = 0.003
    ) {
        windowSamples = Int(windowSeconds * Double(Self.rate))
        stepSamples = Int(stepSeconds * Double(Self.rate))
        graceMs = Int(graceSeconds * 1000)
        self.voiceThreshold = voiceThreshold
    }

    /// Add a chunk (any rate) whose last sample is `endMs` into the session.
    /// Returns a pass to run when one is due and none is running. Silence for
    /// longer than the grace period schedules nothing, so an idle track costs
    /// no recognition.
    func append(_ chunk: [Float], rate: Double, endMs chunkEndMs: Int) -> Job? {
        lock.withLock {
            // The converter keeps state between chunks, so it lives under the lock too.
            let mono = resampler.convert(chunk, rate: rate)
            guard !mono.isEmpty else { return nil }
            let loud = LevelMeter.rms(mono) >= voiceThreshold
            let chunkStartMs = chunkEndMs - mono.count * 1000 / Self.rate
            // Audio that resumes after a gap (a route change) keeps its place
            // on the clock: short gaps become silence, long ones start over.
            if !samples.isEmpty, chunkStartMs - endMs > 400 {
                let gapSamples = (chunkStartMs - endMs) * Self.rate / 1000
                if gapSamples > 2 * Self.rate {
                    samples.removeAll()
                } else {
                    samples.append(contentsOf: [Float](repeating: 0, count: gapSamples))
                }
            }
            samples.append(contentsOf: mono)
            if samples.count > windowSamples { samples.removeFirst(samples.count - windowSamples) }
            endMs = chunkEndMs
            if loud { lastVoiceMs = chunkEndMs }
            sinceJob += mono.count

            guard sinceJob >= stepSamples, !running, samples.count >= Self.rate,
                let voiceMs = lastVoiceMs, endMs - voiceMs <= graceMs
            else { return nil }
            sinceJob = 0
            running = true
            return Job(
                samples: samples, startMs: endMs - samples.count * 1000 / Self.rate, endMs: endMs)
        }
    }

    /// The pass finished (or failed); the next one may start.
    func finishJob() {
        lock.withLock { running = false }
    }

    var isRunning: Bool { lock.withLock { running } }

    /// When the recording ends: one last pass over audio no pass has read yet,
    /// if someone was talking in it. Nil when there is nothing new to hear.
    func takeFinalJob() -> Job? {
        lock.withLock {
            guard !running, sinceJob > 0, samples.count >= Self.rate,
                let voiceMs = lastVoiceMs, endMs - voiceMs <= graceMs
            else { return nil }
            sinceJob = 0
            running = true
            return Job(
                samples: samples, startMs: endMs - samples.count * 1000 / Self.rate, endMs: endMs)
        }
    }
}
