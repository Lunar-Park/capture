import AVFoundation
import XCTest

@testable import capture

/// Runs the real Parakeet model through the whole live path (audio window →
/// recognizer → assembler → feed files) on synthesized speech. Opt in with
/// `CAPTURE_LIVE_TEST=1 swift test --filter LiveTranscriptIntegrationTests`;
/// it needs the Parakeet model already cached (any earlier recording does it)
/// and macOS `say`.
private final class ArrivalLog: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Int: Double] = [:]

    /// The first time a line was seen; later sightings don't move it.
    func note(_ seq: Int, at seconds: Double) {
        lock.withLock { if seen[seq] == nil { seen[seq] = seconds } }
    }

    func seconds(_ seq: Int) -> Double? { lock.withLock { seen[seq] } }
}

final class LiveTranscriptIntegrationTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CAPTURE_LIVE_TEST"] == "1")
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-live-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("2026.11.16-1000"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// Speech from `say`, as 16 kHz mono samples.
    private func speak(_ text: String) throws -> [Float] {
        let wav = dir.appendingPathComponent("\(UUID().uuidString).wav")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", wav.path, "--data-format=LEF32@16000", text]
        try say.run()
        say.waitUntilExit()
        let file = try AVAudioFile(forReading: wav)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * 16_000))
    }

    /// Plays a long monologue at real-time speed and reports how far behind
    /// the speaker each finished line arrives.
    func testHowFarBehindTheSpeakerLinesArrive() async throws {
        let session = dir.appendingPathComponent("2026.11.16-1000")
        let sentences = [
            "The first thing on the agenda is the budget for the second quarter.",
            "We spent less than planned on contractors, but travel ran over by about twelve percent.",
            "I would like to move the review meeting to Thursday afternoon.",
            "Can everyone confirm whether that works for them?",
            "After that we need to decide who owns the vendor contract renewal.",
        ]
        var audio = silence(1)
        for sentence in sentences { audio += try speak(sentence) + silence(0.6) }
        audio += silence(6)

        let recognizer = LiveRecognizer()
        try await recognizer.prepare()
        let feed = LiveFeed(dir: session, root: dir, clock: { 0 })
        await feed.open()
        let transcriber = LiveTranscriber(recognizer: recognizer, feed: feed)

        let begun = Date()
        let arrivals = ArrivalLog()  // seq -> seconds after the start
        let reader = LiveReader(root: dir)
        let watcher = Task {
            while !Task.isCancelled {
                for event in reader.events(in: session) {
                    arrivals.note(event.seq, at: Date().timeIntervalSince(begun))
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        var endMs = 0
        var index = 0
        while index < audio.count {
            endMs += 100
            transcriber.feed(.system, samples: Array(audio[index..<min(index + 1600, audio.count)]), rate: 16_000, endMs: endMs)
            index += 1600
            try await Task.sleep(nanoseconds: 100_000_000)  // real time
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        watcher.cancel()
        await transcriber.finish()
        await recognizer.release()

        let lines = reader.events(in: session).filter { $0.type == .segment }
        XCTAssertGreaterThanOrEqual(lines.count, 4)
        var lags: [Double] = []
        for line in lines {
            guard let arrived = arrivals.seconds(line.seq), let end = line.end_ms else { continue }
            let lag = arrived - Double(end) / 1000
            lags.append(lag)
            print("LAG", String(format: "%5.1fs behind", lag), "[\(LiveRender.clock(line.start_ms ?? 0))]", line.text ?? "")
        }
        if let worst = lags.max() { print("LAG worst:", String(format: "%.1f", worst), "s, median:", String(format: "%.1f", lags.sorted()[lags.count / 2]), "s") }
        let text = lines.compactMap(\.text).joined(separator: " ").lowercased()
        for word in ["budget", "travel", "thursday", "confirm", "contract"] {
            XCTAssertTrue(text.contains(word), "missing \(word): \(text)")
        }
    }

    func testBothSpeakersAreTranscribedAsTheyTalk() async throws {
        let session = dir.appendingPathComponent("2026.11.16-1000")
        // "me" speaks first; "them" answers after a pause. Two seconds of room
        // tone at the start, and five of quiet at the end, so the last
        // sentence is seen to be over.
        let me = silence(1) + (try speak("Let's review the quarterly budget before Thursday.")) + silence(14)
        let them =
            silence(8) + (try speak("Then we should move the product launch to next week.")) + silence(6)

        let recognizer = LiveRecognizer()
        let loadStart = Date()
        try await recognizer.prepare()
        print("LIVE model ready in", String(format: "%.1f", Date().timeIntervalSince(loadStart)), "s")

        // How long one pass over a full window takes: the cost every couple of seconds.
        let window = Array(me.prefix(14 * 16_000))
        let passStart = Date()
        let heard = try await recognizer.words(in: window)
        let pass = Date().timeIntervalSince(passStart)
        print("LIVE one 14 s pass:", String(format: "%.3f", pass), "s;", heard.count, "words")
        XCTAssertFalse(heard.isEmpty)

        let feed = LiveFeed(dir: session, root: dir, clock: { 0 })
        await feed.open()
        let transcriber = LiveTranscriber(recognizer: recognizer, feed: feed)

        // Play both tracks in 100 ms chunks, four times faster than real time.
        let chunk = 1600
        let total = max(me.count, them.count)
        var endMs = 0
        var index = 0
        while index < total {
            endMs += 100
            if index < me.count {
                transcriber.feed(.mic, samples: Array(me[index..<min(index + chunk, me.count)]), rate: 16_000, endMs: endMs)
            }
            if index < them.count {
                transcriber.feed(.system, samples: Array(them[index..<min(index + chunk, them.count)]), rate: 16_000, endMs: endMs)
            }
            index += chunk
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try await Task.sleep(nanoseconds: 2_500_000_000)  // let the last pass finish
        await transcriber.finish()
        await recognizer.release()

        let reader = LiveReader(root: dir)
        let events = reader.events(in: session)
        let lines = events.filter { $0.type == .segment }
        for line in LiveRender.sorted(events) { print("LIVE", LiveRender.line(line)) }

        let mine = lines.filter { $0.speaker == "me" }.compactMap(\.text).joined(separator: " ").lowercased()
        let theirs = lines.filter { $0.speaker == "them" }.compactMap(\.text).joined(separator: " ").lowercased()
        XCTAssertTrue(mine.contains("budget"), "me: \(mine)")
        XCTAssertTrue(mine.contains("thursday"), "me: \(mine)")
        XCTAssertTrue(theirs.contains("launch"), "them: \(theirs)")
        // Each speaker's words are not repeated by overlapping windows.
        XCTAssertEqual(mine.components(separatedBy: "budget").count - 1, 1, "me: \(mine)")
        XCTAssertEqual(theirs.components(separatedBy: "launch").count - 1, 1, "them: \(theirs)")
        // Their line starts after the pause, not at zero.
        let start = try XCTUnwrap(lines.first { $0.speaker == "them" }?.start_ms)
        XCTAssertGreaterThan(start, 6000)
        XCTAssertEqual(events.last?.event, "live_stopped")
    }
}
