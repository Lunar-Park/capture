import CoreGraphics
import XCTest

@testable import capture

final class ScreenshotWriterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func image() -> CGImage {
        let ctx = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    func testWritesNumberedPNGsIntoShotsFolder() throws {
        let a = try ScreenshotWriter.write(image(), into: dir)
        let b = try ScreenshotWriter.write(image(), into: dir)
        XCTAssertEqual(a.relativePath, "shots/0001.png")
        XCTAssertEqual(b.relativePath, "shots/0002.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(b.relativePath).path))
    }

    func testIndexContinuesAfterExistingFiles() throws {
        let shots = dir.appendingPathComponent("shots")
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: shots.appendingPathComponent("0007.png").path, contents: Data())
        XCTAssertEqual(try ScreenshotWriter.write(image(), into: dir).index, 8)
    }
}

final class FrameRingTests: XCTestCase {
    func testNearestPicksClosestTimestamp() {
        var ring = FrameRing<String>(windowMs: 10_000)
        ring.append("a", atMs: 0)
        ring.append("b", atMs: 500)
        ring.append("c", atMs: 1000)
        XCTAssertEqual(ring.nearest(toMs: 620), "b")
        XCTAssertEqual(ring.nearest(toMs: 5000), "c")
        XCTAssertEqual(ring.nearest(toMs: -50), "a")
    }

    func testPrunesFramesOlderThanWindow() {
        var ring = FrameRing<Int>(windowMs: 1000)
        for i in 0..<10 { ring.append(i, atMs: i * 500) }
        XCTAssertEqual(ring.entries.first?.ms, 3500)
        XCTAssertEqual(ring.entries.count, 3)
    }

    func testEmptyRingHasNoFrame() {
        XCTAssertNil(FrameRing<Int>(windowMs: 1000).nearest(toMs: 0))
    }
}

final class LevelMeterTests: XCTestCase {
    func testSilenceIsZeroAndLoudIsOne() {
        XCTAssertEqual(LevelMeter.normalized(rms: 0), 0)
        XCTAssertEqual(LevelMeter.normalized(rms: 1), 1)
    }

    func testSpeechLevelMovesTheMeter() {
        // About -25 dBFS, a normal speaking level.
        let level = LevelMeter.normalized(rms: 0.056)
        XCTAssertGreaterThan(level, 0.5)
        XCTAssertLessThan(level, 0.8)
    }

    func testRMSOfConstantSignal() {
        XCTAssertEqual(LevelMeter.rms([0.5, -0.5, 0.5, -0.5]), 0.5, accuracy: 1e-6)
        XCTAssertEqual(LevelMeter.rms([]), 0)
    }

    func testBoxKeepsPeakBetweenTakes() {
        let box = LevelBox()
        box.push(0.2); box.push(0.9); box.push(0.4)
        XCTAssertEqual(box.take(), 0.9)
        XCTAssertEqual(box.take(), 0)
    }
}
