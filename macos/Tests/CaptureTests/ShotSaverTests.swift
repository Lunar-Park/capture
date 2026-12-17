import CoreGraphics
import XCTest

@testable import capture

final class ShotSaverTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-saver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(relative).path)
    }

    func testAPlainShotWritesOneFileAndAnEntry() async throws {
        let saver = ShotSaver(dir: dir)
        let entry = try await saver.save(
            frame: ShotImage(image: solidImage(width: 8, height: 8)), strokes: [],
            regionSize: CGSize(width: 8, height: 8), ms: 4200, source: .click)
        XCTAssertEqual(entry.file, "shots/0001.png")
        XCTAssertEqual(entry.source, "click")
        XCTAssertFalse(entry.isAnnotated)
        XCTAssertNil(entry.clean_file)
        XCTAssertTrue(exists("shots/0001.png"))
        XCTAssertFalse(exists("shots/0001-clean.png"))
        XCTAssertEqual(CaptureLog.load(from: dir), [entry])
    }

    func testAnnotatedShotKeepsTheCleanFrameBesideIt() async throws {
        let saver = ShotSaver(dir: dir)
        let stroke = Stroke(
            tool: .pen, color: .red, points: [CGPoint(x: 1, y: 10), CGPoint(x: 19, y: 10)])
        let entry = try await saver.save(
            frame: ShotImage(image: solidImage(width: 20, height: 20)), strokes: [stroke],
            regionSize: CGSize(width: 20, height: 20), ms: 900, source: .voice)
        XCTAssertTrue(entry.isAnnotated)
        XCTAssertEqual(entry.source, "voice")
        XCTAssertEqual(entry.clean_file, "shots/0001-clean.png")
        XCTAssertTrue(exists("shots/0001.png"))
        XCTAssertTrue(exists("shots/0001-clean.png"))

        // The numbered file carries the ink; the clean one does not.
        func load(_ relative: String) throws -> CGImage {
            let source = try XCTUnwrap(
                CGImageSourceCreateWithURL(dir.appendingPathComponent(relative) as CFURL, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        }
        let marked = pixel(try load("shots/0001.png"), x: 10, y: 10)
        let clean = pixel(try load("shots/0001-clean.png"), x: 10, y: 10)
        XCTAssertLessThan(marked.g, 120)
        XCTAssertEqual(clean.g, 255)
    }

    func testShotsAskedForAtOnceGetTheirOwnIndexes() async throws {
        let saver = ShotSaver(dir: dir)
        let entries = try await withThrowingTaskGroup(of: CaptureEntry.self) { group in
            for ms in 0..<6 {
                group.addTask {
                    try await saver.save(
                        frame: ShotImage(image: solidImage(width: 6, height: 6)), strokes: [],
                        regionSize: CGSize(width: 6, height: 6), ms: ms * 100, source: .click)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(Set(entries.map(\.index)), Set(1...6))
        XCTAssertEqual(CaptureLog.load(from: dir).count, 6)
    }

    func testCleanCopiesNeverMoveTheIndex() async throws {
        let saver = ShotSaver(dir: dir)
        let stroke = Stroke(tool: .pen, color: .red, points: [CGPoint(x: 1, y: 1), CGPoint(x: 5, y: 5)])
        _ = try await saver.save(
            frame: ShotImage(image: solidImage(width: 8, height: 8)), strokes: [stroke],
            regionSize: CGSize(width: 8, height: 8), ms: 0, source: .click)
        let second = try await saver.save(
            frame: ShotImage(image: solidImage(width: 8, height: 8)), strokes: [],
            regionSize: CGSize(width: 8, height: 8), ms: 10, source: .click)
        XCTAssertEqual(second.index, 2)
    }
}

final class CaptureEntryFormatTests: XCTestCase {
    func testRecordingsFromBeforeStillDecode() throws {
        let old = #"[{"file":"shots\/0001.png","index":1,"ms":5000}]"#
        let entries = try JSONDecoder().decode([CaptureEntry].self, from: Data(old.utf8))
        XCTAssertEqual(entries, [CaptureEntry(index: 1, ms: 5000, file: "shots/0001.png")])
        XCTAssertFalse(entries[0].isAnnotated)
        XCTAssertNil(entries[0].source)
    }

    func testPlainEntriesWriteNoNewKeys() throws {
        let json = try JSONEncoder().encode(CaptureEntry(index: 1, ms: 5, file: "shots/0001.png"))
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(text.contains("annotated"))
        XCTAssertFalse(text.contains("source"))
        XCTAssertFalse(text.contains("clean_file"))
    }

    func testTranscriptMarksAnnotatedShotsAndPointsToTheCleanFrame() {
        let transcript = Transcript(
            engine: "e", model: "m", created_at: "x",
            segments: [.init(speaker: "me", start_ms: 0, end_ms: 2000, text: "look at this")])
        let md = transcript.rendered(
            title: "t",
            captures: [
                CaptureEntry(
                    index: 1, ms: 3000, file: "shots/0001.png", source: "click", annotated: true,
                    clean_file: "shots/0001-clean.png"),
                CaptureEntry(index: 2, ms: 4000, file: "shots/0002.png"),
            ])
        XCTAssertTrue(md.contains("![capture 1 · 0:03 · annotated](shots/0001.png)"))
        XCTAssertTrue(md.contains("shots/0001-clean.png"))
        // A plain shot reads exactly as before.
        XCTAssertTrue(md.contains("![capture 2 · 0:04](shots/0002.png)"))
    }
}

final class PreferencesTests: XCTestCase {
    private func make(voice: Bool = true, live: Bool = false) -> Preferences {
        let suite = "capture-prefs-\(UUID().uuidString)"
        return Preferences(
            defaults: UserDefaults(suiteName: suite)!, voiceDefault: { voice }, liveDefault: { live })
    }

    func testFileDefaultsApplyUntilTheMenuChoosesSomething() {
        let prefs = make(voice: false, live: true)
        XCTAssertFalse(prefs.voiceTrigger)
        XCTAssertTrue(prefs.liveTranscript)
    }

    func testAMenuChoiceBeatsTheFile() {
        let prefs = make(voice: true, live: false)
        prefs.voiceTrigger = false
        prefs.liveTranscript = true
        XCTAssertFalse(prefs.voiceTrigger)
        XCTAssertTrue(prefs.liveTranscript)
    }
}
