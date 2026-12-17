import XCTest

@testable import capture

final class KeywordMatcherTests: XCTestCase {
    private func w(_ text: String, _ start: Double) -> TimedWord {
        TimedWord(text: text, start: start, end: start + 0.4)
    }

    func testMatchesCaseAndPunctuationInsensitive() {
        var m = KeywordMatcher()
        let hits = m.ingest([w("so", 0), w(" Capture.", 1.0), w("that", 1.5)], windowStartMs: 10_000)
        XCTAssertEqual(hits, [KeywordHit(word: "capture", ms: 11_000)])
    }

    func testWholeWordOnly() {
        var m = KeywordMatcher()
        XCTAssertTrue(m.ingest([w("recapture", 0), w("captured", 1), w("captures", 2)], windowStartMs: 0).isEmpty)
    }

    func testSameUtteranceInOverlappingWindowsFiresOnce() {
        var m = KeywordMatcher()
        // Window 1 hears it at 4.0s; window 2 (1s later) hears it at 3.1s and drifts.
        XCTAssertEqual(m.ingest([w("capture", 4.0)], windowStartMs: 0).count, 1)
        XCTAssertTrue(m.ingest([w("capture", 3.1)], windowStartMs: 1000).isEmpty)
        XCTAssertTrue(m.ingest([w("capture", 2.2)], windowStartMs: 2000).isEmpty)
    }

    func testCooldownSuppressesQuickRepeatButAllowsLaterOne() {
        var m = KeywordMatcher(cooldownMs: 3000)
        XCTAssertEqual(m.ingest([w("capture", 0), w("capture", 2.0)], windowStartMs: 0).count, 1)
        XCTAssertEqual(m.ingest([w("capture", 0)], windowStartMs: 5000).count, 1)
    }

    /// A window that contains two separate utterances reports both. The next
    /// window slides forward and re-hears the same two words with a little
    /// timestamp drift. Neither is a new utterance, so neither may fire again.
    func testOverlappingWindowRethrinkingTwoUtterancesFiresNeitherAgain() {
        var m = KeywordMatcher()
        // Window 4 covers both utterances at once.
        XCTAssertEqual(
            m.ingest([w("capture", 5.679), w("capture", 8.940)], windowStartMs: 0).count, 2)
        // Window 5 slides forward and re-hears both with drift.
        XCTAssertTrue(
            m.ingest([w("capture", 5.700), w("capture", 8.900)], windowStartMs: 1000).isEmpty)
    }

    func testCustomKeyword() {
        var m = KeywordMatcher(keyword: "Snap")
        XCTAssertEqual(m.ingest([w("snap!", 0.5)], windowStartMs: 0).count, 1)
    }
}

final class KeywordSpotterTests: XCTestCase {
    func testFinishedSpotterDoesNotScheduleRecognition() async {
        let recognized = expectation(description: "stopped recognizer must not run")
        recognized.isInverted = true
        let spotter = KeywordSpotter { _ in
            recognized.fulfill()
            return [TimedWord(text: "capture", start: 0, end: 0.4)]
        }
        spotter.finish()
        spotter.finish() // Idempotent when stop races with startup cleanup.
        spotter.feed(Array(repeating: 0, count: 16_000), sampleRate: 16_000, endMs: 1000)
        await fulfillment(of: [recognized], timeout: 0.1)
        var hits: [KeywordHit] = []
        for await hit in spotter.hits { hits.append(hit) }
        XCTAssertTrue(hits.isEmpty)
    }

    func testResampleHalvesLength() {
        let out = KeywordSpotter.resample(Array(repeating: 1, count: 32_000), from: 32_000, to: 16_000)
        XCTAssertEqual(out.count, 16_000)
        XCTAssertEqual(out[100], 1, accuracy: 1e-6)
    }

    func testEmitsHitWithWindowRelativeTimeOnSessionClock() async throws {
        // Recognizer always "hears" capture 2s into whatever window it is given.
        let spotter = KeywordSpotter(windowSeconds: 4, stepSeconds: 1) { _ in
            [TimedWord(text: "capture", start: 2.0, end: 2.4)]
        }
        // Feed 4s of audio in 0.5s chunks; last sample lands at 10_000ms,
        // so the 4s window starts at 6_000ms and the word is at 8_000ms.
        for i in 1...8 {
            spotter.feed([Float](repeating: 0, count: 8_000), sampleRate: 16_000, endMs: 6_000 + i * 500)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        spotter.finish()
        var got: [KeywordHit] = []
        for await hit in spotter.hits { got.append(hit) }
        XCTAssertEqual(got.count, 1)
        XCTAssertGreaterThanOrEqual(got[0].ms, 6_000 + 2_000)
        XCTAssertLessThanOrEqual(got[0].ms, 8_000 + 1_000)
    }
}
