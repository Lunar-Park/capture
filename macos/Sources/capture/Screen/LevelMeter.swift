import Foundation

/// Turns raw mic samples into the 0...1 levels the waveform shows. Pure, so
/// the scaling is unit-tested without audio hardware.
enum LevelMeter {
    /// Quietest and loudest levels the meter distinguishes, in dBFS. Speech
    /// at a normal distance sits around -35 to -15.
    static let floorDb: Float = -60
    static let ceilingDb: Float = -8

    static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// RMS mapped onto 0...1 on a decibel scale, so quiet speech still moves
    /// the bars.
    static func normalized(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return max(0, min(1, (db - floorDb) / (ceilingDb - floorDb)))
    }
}

/// The loudest recent level, handed from the audio thread to the interface.
/// `take()` returns the peak since the last call, so a fast UI timer never
/// misses a short syllable.
final class LevelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0

    func push(_ level: Float) {
        lock.withLock { peak = max(peak, level) }
    }

    func take() -> Float {
        lock.withLock {
            defer { peak = 0 }
            return peak
        }
    }
}
