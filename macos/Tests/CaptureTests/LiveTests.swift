import AVFoundation
import XCTest

@testable import capture

private func w(_ text: String, _ start: Int, _ end: Int) -> LiveWord {
    LiveWord(text: text, startMs: start, endMs: end)
}

final class LiveAssemblerTests: XCTestCase {
    private func assembler() -> LiveAssembler {
        LiveAssembler(speaker: "me")  // holdback 3 s, silence 1.2 s, gap 1 s
    }

    func testWordsNearTheWindowEdgeWaitAsTheTail() {
        var a = assembler()
        // Speech runs right up to the edge of the window, so nothing says it is over.
        let lines = a.ingest(
            [w("So", 0, 300), w("here", 350, 650), w("is", 700, 900), w("the", 3000, 3200), w("plan", 3300, 3900)],
            windowEndMs: 4000)
        // Horizon is 4000 − 3000 = 1000: the first three are firm, the rest wait.
        XCTAssertTrue(lines.isEmpty)  // no sentence end or pause yet: still an open line
        XCTAssertEqual(a.tail.map(\.text), ["the", "plan"])
        XCTAssertEqual(a.partialText, "So here is the plan")
    }

    func testASentenceEndClosesALine() {
        var a = assembler()
        let lines = a.ingest(
            [w("Hello", 0, 300), w("there.", 350, 800), w("Next", 3300, 3600)], windowEndMs: 4000)
        XCTAssertEqual(lines, [LiveSegment(speaker: "me", startMs: 0, endMs: 800, text: "Hello there.")])
        XCTAssertEqual(a.tail.map(\.text), ["Next"])
    }

    func testReheardWordsAreNotRepeatedEvenWithDriftedTimes() {
        var a = assembler()
        _ = a.ingest(
            [w("Hello", 0, 300), w("there.", 350, 800), w("Next", 3300, 3600)], windowEndMs: 4000)
        // Four seconds later the same speech again, times shifted by up to 90 ms,
        // plus what came after it.
        let lines = a.ingest(
            [
                w("Hello", 40, 330), w("there.", 320, 850), w("Next", 3250, 3560),
                w("topic.", 3600, 4300), w("And", 7200, 7500),
            ], windowEndMs: 8000)
        XCTAssertEqual(lines.map(\.text), ["Next topic."])
        XCTAssertEqual(a.tail.map(\.text), ["And"])
    }

    func testQuietAfterTheLastWordFinishesTheUtterance() {
        var a = assembler()
        // Last word ends at 2100; the window runs to 4000: 1.9 s of quiet, so
        // there is no reason to hold anything back.
        let lines = a.ingest(
            [w("How", 1500, 1700), w("are", 1750, 1900), w("you", 1950, 2100)], windowEndMs: 4000)
        XCTAssertEqual(lines.map(\.text), ["How are you"])
        XCTAssertTrue(a.tail.isEmpty)
        XCTAssertEqual(a.partialText, "")
    }

    func testAnOpenLineClosesOnceTheSpeakerGoesQuiet() {
        var a = assembler()
        let heard = [w("and", 0, 300), w("then", 350, 700), w("we", 3400, 3700), w("ship", 3750, 3950)]
        // Speech reaches the edge of the window, so the last two words wait.
        XCTAssertTrue(a.ingest(heard, windowEndMs: 4000).isEmpty)
        XCTAssertEqual(a.tail.map(\.text), ["we", "ship"])
        // Two seconds on, nothing more was said: it is over, and both lines close.
        let lines = a.ingest(heard, windowEndMs: 6000)
        XCTAssertEqual(lines.map(\.text), ["and then", "we ship"])
        XCTAssertEqual(a.partialText, "")
    }

    func testAOneFrameWordReadAgainAFrameLaterIsNotCommittedTwice() {
        var a = assembler()
        // "the" is one 80 ms frame long and is the last word committed; speech
        // runs on, so nothing else is firm yet.
        var lines = a.ingest(
            [w("find", 200, 600), w("the", 1000, 1080), w("plan", 1400, 1900), w("and", 2300, 2600), w("then.", 3000, 3500)],
            windowEndMs: 4200)
        XCTAssertEqual(a.tail.map(\.text), ["plan", "and", "then."])
        // Four seconds later the recognition grid has moved: "the" is read one frame later.
        lines += a.ingest(
            [
                w("find", 200, 600), w("the", 1080, 1160), w("plan", 1400, 1900), w("and", 2300, 2600),
                w("then.", 3000, 3500), w("we", 7500, 7900),
            ], windowEndMs: 8200)
        XCTAssertEqual(lines.map(\.text), ["find the plan and then."])
        XCTAssertEqual(a.tail.map(\.text), ["we"])
    }

    func testAShortWordRightAfterTheBoundaryIsNotLostWhenReadAFrameEarly() {
        var a = assembler()
        // "a" ends exactly where "to" begins, and speech runs on past both.
        _ = a.ingest(
            [w("a", 900, 1000), w("to", 1000, 1080), w("go.", 1100, 1400), w("and", 3600, 3900)],
            windowEndMs: 4000)
        XCTAssertEqual(a.tail.map(\.text), ["to", "go.", "and"])
        // Next window "to" is read a frame early (920–1000), and "a" a hair late.
        let lines = a.ingest(
            [w("a", 905, 1000), w("to", 920, 1000), w("go.", 1100, 1400), w("and", 3600, 3900), w("then", 5700, 5950)],
            windowEndMs: 6000)
        // The old midpoint test dropped "to" here.
        XCTAssertEqual(lines.map(\.text), ["a to go."])
    }

    func testARealRepeatedWordIsKept() {
        var a = assembler()
        // "very very" said slowly: two different moments, not one word read twice.
        let lines = a.ingest(
            [w("It", 0, 200), w("is", 250, 450), w("very", 500, 900), w("very", 1000, 1400), w("good.", 1450, 1900)],
            windowEndMs: 9000)
        XCTAssertEqual(lines.map(\.text), ["It is very very good."])
    }

    func testAPauseSplitsLines() {
        var a = assembler()
        let lines = a.ingest(
            [w("first", 0, 400), w("part", 450, 800), w("second", 2200, 2600), w("part", 2650, 2900)],
            windowEndMs: 9000)
        XCTAssertEqual(lines.map(\.text), ["first part", "second part"])
    }

    func testFlushMakesEverythingHeldBackFinal() {
        var a = assembler()
        _ = a.ingest([w("almost", 0, 300), w("done", 400, 900)], windowEndMs: 2000)
        XCTAssertEqual(a.tail.map(\.text), ["almost", "done"])
        let lines = a.flush()
        XCTAssertEqual(lines.map(\.text), ["almost done"])
        XCTAssertEqual(a.partialText, "")
        XCTAssertTrue(a.flush().isEmpty)
    }

    func testVeryLongRunsAreBrokenIntoLines() {
        var a = assembler()
        a.maxWords = 5
        let words = (0..<12).map { w("w\($0)", $0 * 200, $0 * 200 + 150) }
        let lines = a.ingest(words, windowEndMs: 20_000)
        XCTAssertEqual(lines.map { $0.text.split(separator: " ").count }, [5, 5, 2])
    }

    func testWordsAreCommittedInOrder() {
        var a = assembler()
        // A late word with an early end must not jump ahead of one still waiting.
        let lines = a.ingest(
            [w("one", 0, 200), w("two", 3500, 3900), w("three.", 3950, 3990)], windowEndMs: 4000)
        XCTAssertTrue(lines.isEmpty)
        XCTAssertEqual(a.tail.map(\.text), ["two", "three."])
    }
}

final class LiveTimeConversionTests: XCTestCase {
    func testModelTimesBecomeMillisecondsAndBadOnesAreHarmless() {
        XCTAssertEqual(LiveTranscriber.millis(1.5), 1500)
        XCTAssertEqual(LiveTranscriber.millis(0), 0)
        XCTAssertEqual(LiveTranscriber.millis(.nan), 0)
        XCTAssertEqual(LiveTranscriber.millis(.infinity), 0)
        XCTAssertEqual(LiveTranscriber.millis(1e300), 1_000_000_000)
        XCTAssertEqual(LiveTranscriber.millis(-1e300), -1_000_000_000)
    }
}

final class LiveAudioTests: XCTestCase {
    func testStereoIsAveragedWhetherInterleavedOrNot() throws {
        for interleaved in [false, true] {
            let format = try XCTUnwrap(
                AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2,
                    interleaved: interleaved))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
            buffer.frameLength = 4
            let data = try XCTUnwrap(buffer.floatChannelData)
            for i in 0..<4 {
                if interleaved {
                    data[0][i * 2] = 0.8
                    data[0][i * 2 + 1] = 0.2
                } else {
                    data[0][i] = 0.8
                    data[1][i] = 0.2
                }
            }
            let mono = try XCTUnwrap(TapMix.mono(buffer))
            XCTAssertEqual(mono.count, 4)
            for v in mono { XCTAssertEqual(v, 0.5, accuracy: 1e-6) }
        }
    }

    func testMonoPassesThroughAndEmptyGivesNothing() throws {
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3))
        XCTAssertNil(TapMix.mono(buffer))  // frameLength 0
        buffer.frameLength = 3
        buffer.floatChannelData![0][0] = 0.1
        buffer.floatChannelData![0][1] = 0.2
        buffer.floatChannelData![0][2] = 0.3
        XCTAssertEqual(TapMix.mono(buffer), [0.1, 0.2, 0.3])
    }

    func testResamplingKeepsDurationAndLevelAcrossChunkSeams() {
        let resampler = StreamResampler()
        let rate = 48_000.0
        let tone = (0..<48_000).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / rate)) }
        var out: [Float] = []
        for start in stride(from: 0, to: tone.count, by: 4096) {
            out += resampler.convert(Array(tone[start..<min(start + 4096, tone.count)]), rate: rate)
        }
        XCTAssertEqual(Double(out.count), 16_000, accuracy: 300)
        XCTAssertEqual(LevelMeter.rms(out), Float(0.5 / 2.0.squareRoot()), accuracy: 0.03)
    }

    func testAlready16kPassesStraightThrough() {
        let samples: [Float] = [0.1, -0.2, 0.3]
        XCTAssertEqual(StreamResampler().convert(samples, rate: 16_000), samples)
    }
}

final class LiveTrackBufferTests: XCTestCase {
    /// `seconds` of a loud tone (or silence) at 16 kHz.
    private func chunk(_ seconds: Double, loud: Bool = true) -> [Float] {
        (0..<Int(seconds * 16_000)).map { loud ? Float(0.3 * sin(Double($0) * 0.1)) : 0 }
    }

    func testFirstPassComesAfterTheFirstStepAndCarriesItsClockPosition() {
        let buffer = LiveTrackBuffer()
        var endMs = 0
        var job: LiveTrackBuffer.Job?
        for _ in 0..<20 {  // 100 ms each; the step is 2 s
            endMs += 100
            job = buffer.append(chunk(0.1), rate: 16_000, endMs: endMs)
            if job != nil { break }
        }
        XCTAssertEqual(job?.endMs, 2000)
        XCTAssertEqual(job?.startMs, 0)
        XCTAssertEqual(job?.samples.count, 32_000)
    }

    func testOnePassAtATime() {
        let buffer = LiveTrackBuffer()
        XCTAssertNotNil(buffer.append(chunk(2), rate: 16_000, endMs: 2000))
        // Another full step arrives while the first pass is still running.
        XCTAssertNil(buffer.append(chunk(2), rate: 16_000, endMs: 4000))
        buffer.finishJob()
        XCTAssertNotNil(buffer.append(chunk(2), rate: 16_000, endMs: 6000))
    }

    func testTheWindowNeverExceedsFourteenSeconds() {
        let buffer = LiveTrackBuffer()
        var latest: LiveTrackBuffer.Job?
        var endMs = 0
        for _ in 0..<20 {
            endMs += 2000
            if let job = buffer.append(chunk(2), rate: 16_000, endMs: endMs) { latest = job }
            buffer.finishJob()
        }
        XCTAssertEqual(latest?.samples.count, 14 * 16_000)
        XCTAssertEqual((latest?.endMs ?? 0) - (latest?.startMs ?? 0), 14_000)
    }

    func testSilenceStopsPassesAfterTheGracePeriod() {
        let buffer = LiveTrackBuffer()
        XCTAssertNotNil(buffer.append(chunk(2), rate: 16_000, endMs: 2000))  // voice
        buffer.finishJob()
        // 2 s and 4 s of quiet: within the 5 s grace, still looked at.
        XCTAssertNotNil(buffer.append(chunk(2, loud: false), rate: 16_000, endMs: 4000))
        buffer.finishJob()
        XCTAssertNotNil(buffer.append(chunk(2, loud: false), rate: 16_000, endMs: 6000))
        buffer.finishJob()
        // 8 s after the last voice: nothing to listen for.
        XCTAssertNil(buffer.append(chunk(2, loud: false), rate: 16_000, endMs: 8000))
        XCTAssertNil(buffer.append(chunk(2, loud: false), rate: 16_000, endMs: 10_000))
    }

    func testTheLastCoupleOfSecondsGetOneMorePassAtTheEnd() {
        let buffer = LiveTrackBuffer()
        // 2 s of speech runs a pass; then 1.2 s more arrives that no pass has read.
        XCTAssertNotNil(buffer.append(chunk(2), rate: 16_000, endMs: 2000))
        XCTAssertNil(buffer.takeFinalJob())  // that pass is still running
        buffer.finishJob()
        XCTAssertNil(buffer.takeFinalJob())  // and it has already read everything
        XCTAssertNil(buffer.append(chunk(1.2), rate: 16_000, endMs: 3200))
        let last = buffer.takeFinalJob()
        XCTAssertEqual(last?.endMs, 3200)
        XCTAssertTrue(buffer.isRunning)
        buffer.finishJob()
        XCTAssertNil(buffer.takeFinalJob())  // nothing new since
    }

    func testNothingToReadAtTheEndAfterSilence() {
        let buffer = LiveTrackBuffer()
        XCTAssertNil(buffer.append(chunk(3, loud: false), rate: 16_000, endMs: 3000))
        XCTAssertNil(buffer.takeFinalJob())
    }

    func testACallThatStartsInSilenceSchedulesNothingUntilSomeoneSpeaks() {
        // The first thing most calls have is quiet. (This once trapped on an
        // overflow comparing the clock with "never spoken".)
        let buffer = LiveTrackBuffer()
        for second in 1...6 {
            XCTAssertNil(buffer.append(chunk(1, loud: false), rate: 16_000, endMs: second * 1000))
        }
        XCTAssertNotNil(buffer.append(chunk(2), rate: 16_000, endMs: 8000))
    }

    func testAShortGapStaysInTimeAndALongOneStartsOver() {
        let buffer = LiveTrackBuffer()
        _ = buffer.append(chunk(1), rate: 16_000, endMs: 1000)
        // The next audio starts 1 s later (a route change): silence fills the gap.
        let job = buffer.append(chunk(1.5), rate: 16_000, endMs: 3500)
        XCTAssertEqual(job?.samples.count, 16_000 + 16_000 + 24_000)
        XCTAssertEqual(job?.startMs, 0)
        buffer.finishJob()

        let fresh = LiveTrackBuffer()
        _ = fresh.append(chunk(1), rate: 16_000, endMs: 1000)
        // A 30 s hole is not worth padding: the window starts again.
        let after = fresh.append(chunk(2), rate: 16_000, endMs: 33_000)
        XCTAssertEqual(after?.samples.count, 32_000)
        XCTAssertEqual(after?.startMs, 31_000)
    }
}

final class LiveFeedTests: XCTestCase {
    private var root: URL!
    private var session: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-live-\(UUID().uuidString)", isDirectory: true)
        session = root.appendingPathComponent("2026.11.16-1000", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func events() throws -> [LiveEvent] {
        let text = try String(contentsOf: LiveFeed.logURL(in: session), encoding: .utf8)
        return try text.split(separator: "\n").map {
            try JSONDecoder().decode(LiveEvent.self, from: Data($0.utf8))
        }
    }

    func testLinesAreNumberedInTheOrderTheyWereWritten() async throws {
        let feed = LiveFeed(dir: session, root: root, clock: { 0 })
        await feed.open()
        await feed.append(segment: LiveSegment(speaker: "them", startMs: 5000, endMs: 7000, text: "later words"))
        await feed.append(segment: LiveSegment(speaker: "me", startMs: 3000, endMs: 4000, text: "earlier words"))
        await feed.append(capture: CaptureEntry(index: 1, ms: 6000, file: "shots/0001.png", source: "click"))

        let log = try events()
        XCTAssertEqual(log.map(\.seq), [1, 2, 3, 4])
        XCTAssertEqual(log.map(\.type), [.marker, .segment, .segment, .capture])
        XCTAssertEqual(log[1].speaker, "them")
        XCTAssertEqual(log[3].file, "shots/0001.png")
    }

    func testTheReadableFileIsInClockOrderWithScreenshotsInline() async throws {
        let feed = LiveFeed(dir: session, root: root, clock: { 0 })
        await feed.open()
        await feed.append(segment: LiveSegment(speaker: "them", startMs: 5000, endMs: 7000, text: "second"))
        await feed.append(segment: LiveSegment(speaker: "me", startMs: 3000, endMs: 4000, text: "first"))
        await feed.append(
            capture: CaptureEntry(
                index: 1, ms: 6000, file: "shots/0001.png", source: "click", annotated: true,
                clean_file: "shots/0001-clean.png"))
        await feed.setPartial(speaker: "me", text: "and now")

        let md = try String(contentsOf: LiveFeed.markdownURL(in: session), encoding: .utf8)
        let first = try XCTUnwrap(md.range(of: "first")).lowerBound
        let second = try XCTUnwrap(md.range(of: "second")).lowerBound
        let shot = try XCTUnwrap(md.range(of: "![capture 1 · 0:06 · annotated](shots/0001.png)")).lowerBound
        let now = try XCTUnwrap(md.range(of: "[now] me: and now")).lowerBound
        XCTAssertTrue(first < second && second < shot && shot < now)
        XCTAssertTrue(md.contains("shots/0001-clean.png"))
    }

    func testPointerExistsWhileLiveAndGoesWhenItEnds() async throws {
        let feed = LiveFeed(dir: session, root: root, clock: { 0 })
        let pointer = LiveFeed.pointerURL(in: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pointer.path))
        await feed.open()
        let decoded = try JSONDecoder().decode(LivePointer.self, from: Data(contentsOf: pointer))
        XCTAssertEqual(decoded.session, session.path)
        XCTAssertEqual(decoded.pid, ProcessInfo.processInfo.processIdentifier)

        await feed.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: pointer.path))
        XCTAssertEqual(try events().last?.event, "live_stopped")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: LiveFeed.partialURL(in: session).path))
        let md = try String(contentsOf: LiveFeed.markdownURL(in: session), encoding: .utf8)
        XCTAssertTrue(md.contains("ended"))
    }

    func testClosingDoesNotRemoveANewerRecordingsPointer() async throws {
        let older = LiveFeed(dir: session, root: root, clock: { 0 })
        await older.open()
        let nextSession = root.appendingPathComponent("2026.11.16-1100", isDirectory: true)
        try FileManager.default.createDirectory(at: nextSession, withIntermediateDirectories: true)
        let newer = LiveFeed(dir: nextSession, root: root, clock: { 0 })
        await newer.open()  // takes the pointer

        await older.close()  // the first recording finishes flushing late
        let pointer = try JSONDecoder().decode(
            LivePointer.self, from: Data(contentsOf: LiveFeed.pointerURL(in: root)))
        XCTAssertEqual(pointer.session, nextSession.path)
        await newer.close()
    }

    func testAFeedSwitchedOffAndOnAgainCarriesOnWithoutRestartingNumbers() async throws {
        let first = LiveFeed(dir: session, root: root, clock: { 0 })
        await first.open()
        await first.append(segment: LiveSegment(speaker: "me", startMs: 1000, endMs: 2000, text: "before the pause"))
        await first.close()

        let second = LiveFeed(dir: session, root: root, clock: { 9000 })
        await second.open()
        await second.append(segment: LiveSegment(speaker: "them", startMs: 9500, endMs: 10_500, text: "after the pause"))

        let log = try events()
        XCTAssertEqual(log.map(\.seq), Array(1...log.count), "numbers must keep counting")
        XCTAssertEqual(Set(log.map(\.seq)).count, log.count)
        let md = try String(contentsOf: LiveFeed.markdownURL(in: session), encoding: .utf8)
        XCTAssertTrue(md.contains("before the pause"), "the first part of the call must survive")
        XCTAssertTrue(md.contains("after the pause"))
        await second.close()
    }

    func testAFeedNeverJoinsOntoACutOffLine() async throws {
        let cutOff = #"{"seq":1,"type":"marker","ms":0,"event":"live_started"}"# + "\n" + #"{"seq":2,"type":"segm"#
        try Data(cutOff.utf8).write(to: LiveFeed.logURL(in: session))
        let feed = LiveFeed(dir: session, root: root, clock: { 0 })
        await feed.open()
        await feed.append(segment: LiveSegment(speaker: "me", startMs: 1, endMs: 2, text: "fresh"))
        await feed.close()
        // The cut-off line stays as it was, by itself; the new ones are whole.
        let log = LiveLog.events(at: LiveFeed.logURL(in: session))
        XCTAssertTrue(log.contains { $0.text == "fresh" })
        let text = try String(contentsOf: LiveFeed.logURL(in: session), encoding: .utf8)
        XCTAssertFalse(text.contains(#"segm{"#), "a new line was glued onto the cut-off one")
        XCTAssertEqual(log.map(\.seq), Array(1...log.count), "numbering continues from the last whole line")
    }

    func testAnOlderFeedClosingLateLeavesTheNewerOnesPointerEvenInTheSameFolder() async throws {
        let older = LiveFeed(dir: session, root: root, clock: { 0 })
        await older.open()
        let newer = LiveFeed(dir: session, root: root, clock: { 0 })
        await newer.open()  // same folder, takes the pointer
        await older.close()  // flushing late
        XCTAssertTrue(FileManager.default.fileExists(atPath: LiveFeed.pointerURL(in: root).path))
        await newer.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: LiveFeed.pointerURL(in: root).path))
    }

    func testNothingIsWrittenAfterClose() async throws {
        let feed = LiveFeed(dir: session, root: root, clock: { 0 })
        await feed.open()
        await feed.close()
        let before = try events().count
        await feed.append(segment: LiveSegment(speaker: "me", startMs: 1, endMs: 2, text: "late"))
        XCTAssertEqual(try events().count, before)
    }
}

final class LiveRenderTests: XCTestCase {
    func testLinesReadLikeTheFinalTranscript() {
        let line = LiveRender.line(
            LiveEvent.segment(seq: 1, LiveSegment(speaker: "them", startMs: 75_000, endMs: 77_000, text: "Can you share the deck?")))
        XCTAssertEqual(line, "[1:15] them: Can you share the deck?")
    }

    func testScreenshotLinesSayHowTheyWereTakenAndWhetherTheyHaveMarks() {
        let plain = LiveRender.line(
            .capture(seq: 2, CaptureEntry(index: 3, ms: 61_000, file: "shots/0003.png", source: "voice")))
        XCTAssertEqual(plain, "[1:01] screenshot 3 (voice) → shots/0003.png")
        let marked = LiveRender.line(
            .capture(
                seq: 3,
                CaptureEntry(index: 4, ms: 3_700_000, file: "shots/0004.png", source: "click", annotated: true, clean_file: "shots/0004-clean.png")))
        XCTAssertEqual(marked, "[1:01:40] screenshot 4 (clicked, annotated) → shots/0004.png")
    }
}
