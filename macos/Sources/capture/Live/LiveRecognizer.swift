import FluidAudio
import Foundation

/// The speech model behind the live transcript: the same Parakeet v2 weights
/// the post-recording transcript uses (already on disk after the first
/// recording), asked about a short window at a time. Both speakers share one
/// loaded model; their passes take turns. Each pass reads a window of up to
/// 15 s, which the model finishes in a fraction of a second on Apple Silicon.
actor LiveRecognizer {
    enum RecognizerError: Error, CustomStringConvertible {
        case modelNotDownloaded

        var description: String {
            "the speech model isn't on this Mac yet: make one normal recording and let its transcript finish (that downloads it), then try again"
        }
    }

    private var manager: AsrManager?
    private var loading: Task<AsrManager, Error>?
    /// Why loading failed. Remembered, so a model that can't load is not
    /// retried (and maybe re-downloaded) every couple of seconds mid-call.
    private var failure: Error?

    /// Load the model. Safe to call again; later calls wait for the first.
    func prepare() async throws {
        _ = try await loaded()
    }

    /// Words in `samples` (16 kHz mono), with times in seconds from the start
    /// of the window.
    func words(in samples: [Float]) async throws -> [(text: String, start: TimeInterval, end: TimeInterval)] {
        let manager = try await loaded()
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(samples, decoderState: &state)
        let timings = buildWordTimings(from: result.tokenTimings ?? [])
        return timings.map { (text: $0.word, start: $0.startTime, end: $0.endTime) }
    }

    func release() async {
        loading?.cancel()
        loading = nil
        if let manager { await manager.cleanup() }
        manager = nil
    }

    private func loaded() async throws -> AsrManager {
        if let manager { return manager }
        if let failure { throw failure }
        if let loading { return try await loading.value }
        let task = Task { () -> AsrManager in
            // Only the copy already on disk: a call is no time to fetch 600 MB.
            guard AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v2), version: .v2)
            else { throw RecognizerError.modelNotDownloaded }
            let models = try await AsrModels.loadFromCache(version: .v2)
            let manager = AsrManager()
            try await manager.loadModels(models)
            return manager
        }
        loading = task
        do {
            let ready = try await task.value
            manager = ready
            loading = nil
            return ready
        } catch {
            failure = error
            loading = nil
            throw error
        }
    }
}
