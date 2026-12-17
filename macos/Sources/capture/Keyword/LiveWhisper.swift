import Foundation
import WhisperKit

/// A small Whisper model kept loaded for the length of a recording, used only
/// to find the trigger word in short windows of live mic audio. The final
/// transcript still comes from the transcription engine after the recording.
///
/// Capture owns its model cache.
actor LiveWhisper {
    enum LiveWhisperError: Error, CustomStringConvertible {
        case notPrepared

        var description: String { "live whisper used before prepare()" }
    }

    /// WhisperKit variant name; an English-only base model is fast enough to
    /// re-run every second or so on Apple Silicon.
    static let defaultVariant = "openai_whisper-base.en"

    private let variant: String
    private var pipeline: WhisperKit?

    init(variant: String = LiveWhisper.defaultVariant) {
        self.variant = variant
    }

    /// Keep speech models in Capture’s own folder.
    static func cacheRoots() -> [URL] {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["capture"].map {
            support.appendingPathComponent("\($0)/models", isDirectory: true)
        }
    }

    func prepare() async throws {
        guard pipeline == nil else { return }

        let roots = Self.cacheRoots()
        let modelPath = "argmaxinc/whisperkit-coreml/\(variant)"
        var folder = roots.map { $0.appendingPathComponent(modelPath, isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("AudioEncoder.mlmodelc").path) }
        if folder == nil {
            let ours = roots[0]
            try FileManager.default.createDirectory(at: ours, withIntermediateDirectories: true)
            folder = try await WhisperKit.download(variant: variant, downloadBase: ours)
        }

        let config = WhisperKitConfig(
            model: variant,
            downloadBase: roots[0],
            modelFolder: folder?.path,
            verbose: false,
            prewarm: true,
            load: true,
            download: false
        )
        pipeline = try await WhisperKit(config)
    }

    func unload() async {
        let current = pipeline
        pipeline = nil
        await current?.unloadModels()
    }

    /// Recognize `samples` (16 kHz mono float) with per-word timestamps.
    func transcribe(_ samples: [Float]) async throws -> [TimedWord] {
        guard let pipeline else { throw LiveWhisperError.notPrepared }
        let options = DecodingOptions(
            task: .transcribe,
            language: "en",
            temperature: 0,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: true
        )
        let results = try await pipeline.transcribe(audioArray: samples, decodeOptions: options)
        return results.flatMap(\.allWords).map {
            TimedWord(text: $0.word, start: TimeInterval($0.start), end: TimeInterval($0.end))
        }
    }
}
