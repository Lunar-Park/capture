import AVFoundation
import XCTest

@testable import capture

/// Runs the real Whisper model on synthesized speech. Opt in with
/// `CAPTURE_LIVE_TEST=1 swift test --filter LiveWhisperIntegrationTests`; it
/// needs a cached or downloadable whisper-base.en and macOS `say`.
final class LiveWhisperIntegrationTests: XCTestCase {
    func testFindsCaptureWithTimestamp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CAPTURE_LIVE_TEST"] == "1")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("s.wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = [
            "-o", wav.path, "--data-format=LEF32@16000",
            "So here is the dashboard. Capture. And now the settings page.",
        ]
        try say.run(); say.waitUntilExit()

        let file = try AVAudioFile(forReading: wav)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buf)
        let samples = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))

        let whisper = LiveWhisper()
        try await whisper.prepare()
        let started = Date()
        let words = try await whisper.transcribe(samples)
        print("LIVE words:", words.map { "\($0.text)@\(String(format: "%.2f", $0.start))" }, "in", Date().timeIntervalSince(started), "s")

        var m = KeywordMatcher()
        let hits = m.ingest(words, windowStartMs: 0)
        XCTAssertEqual(hits.count, 1)
        XCTAssertGreaterThan(hits.first?.ms ?? 0, 1000)
    }
}
