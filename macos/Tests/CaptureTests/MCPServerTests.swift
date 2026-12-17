import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import capture

final class MCPServerTests: XCTestCase {
    private var root: URL!
    private var server: MCPServer!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("capture-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        server = MCPServer(reader: LiveReader(root: root))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: helpers

    private func rpc(_ method: String, _ params: [String: Any] = [:], id: Any? = 1) async throws -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        let line = String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        let answer = await server.handle(line: line)
        let reply = try XCTUnwrap(answer)
        XCTAssertFalse(reply.contains("\n"), "replies are one line each")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    private func tool(_ name: String, _ args: [String: Any] = [:]) async throws -> (content: [[String: Any]], isError: Bool) {
        let reply = try await rpc("tools/call", ["name": name, "arguments": args])
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        return (result["content"] as? [[String: Any]] ?? [], result["isError"] as? Bool ?? false)
    }

    private func text(_ name: String, _ args: [String: Any] = [:]) async throws -> String {
        let (content, _) = try await tool(name, args)
        return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    /// A recording folder with a live log, and (optionally) a live pointer.
    @discardableResult
    private func makeSession(
        _ name: String = "2026.11.16-1000", events: [LiveEvent] = [], live: Bool = false,
        pointerAge: TimeInterval = 0, pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        liveLog: Bool = true, nowMs: Int? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if liveLog { try writeLog(events, to: dir) }
        if live {
            let iso = ISO8601DateFormatter()
            let pointer = LivePointer(
                session: dir.path, started: iso.string(from: Date().addingTimeInterval(-90)),
                updated: iso.string(from: Date().addingTimeInterval(-pointerAge)), pid: pid,
                feed: "test", nowMs: nowMs)
            try JSONEncoder().encode(pointer).write(to: LiveFeed.pointerURL(in: root))
        }
        return dir
    }

    private func writeLog(_ events: [LiveEvent], to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for event in events {
            data.append(try encoder.encode(event))
            data.append(0x0A)
        }
        try data.write(to: LiveFeed.logURL(in: dir))
    }

    private func segment(_ seq: Int, _ speaker: String, _ startMs: Int, _ text: String) -> LiveEvent {
        .segment(seq: seq, LiveSegment(speaker: speaker, startMs: startMs, endMs: startMs + 1500, text: text))
    }

    private let threeLines: [LiveEvent] = [
        .marker(seq: 1, "live_started", ms: 0),
        .segment(seq: 2, LiveSegment(speaker: "them", startMs: 5000, endMs: 7000, text: "Can you share the deck?")),
        .segment(seq: 3, LiveSegment(speaker: "me", startMs: 8000, endMs: 9500, text: "Sure, one second.")),
        .segment(seq: 4, LiveSegment(speaker: "them", startMs: 6500, endMs: 8000, text: "No rush.")),
    ]

    // MARK: protocol

    func testInitializeAgreesOnAVersionAndExplainsItself() async throws {
        let reply = try await rpc("initialize", ["protocolVersion": "2025-03-26", "capabilities": [:]], id: 0)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "capture")
        XCTAssertTrue((result["instructions"] as? String ?? "").contains("live_wait"))
        XCTAssertEqual(reply["id"] as? Int, 0)

        // A version we don't know gets our newest, and the client decides.
        let other = try await rpc("initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual((other["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
    }

    func testNotificationsGetNoReplyAndPingGetsOne() async throws {
        let none = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(none)
        let ping = try await rpc("ping")
        XCTAssertNotNil(ping["result"])
    }

    func testStringIdsAreEchoedBack() async throws {
        let reply = try await rpc("ping", id: "req-7")
        XCTAssertEqual(reply["id"] as? String, "req-7")
    }

    func testToolsAreListedWithSchemas() async throws {
        let reply = try await rpc("tools/list")
        let tools = try XCTUnwrap((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(
            Set(tools.compactMap { $0["name"] as? String }),
            ["live_status", "live_transcript", "live_wait", "list_captures", "get_capture", "list_sessions", "read_transcript"])
        for tool in tools {
            XCTAssertEqual((tool["inputSchema"] as? [String: Any])?["type"] as? String, "object")
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            // All of them only read, and say so.
            let hints = tool["annotations"] as? [String: Any]
            XCTAssertEqual(hints?["readOnlyHint"] as? Bool, true, "\(tool["name"] ?? "?")")
            XCTAssertEqual(hints?["destructiveHint"] as? Bool, false)
            XCTAssertEqual(hints?["openWorldHint"] as? Bool, false)
        }
        let live = try XCTUnwrap(tools.first { $0["name"] as? String == "live_wait" })
        XCTAssertEqual(live["title"] as? String, "Live wait")
        let wait = try XCTUnwrap(tools.first { $0["name"] as? String == "live_wait" })
        XCTAssertEqual((wait["inputSchema"] as? [String: Any])?["required"] as? [String], ["cursor"])
    }

    func testBadInputGetsProperErrors() async throws {
        let garbageReply = await server.handle(line: "not json")
        let garbage = try XCTUnwrap(garbageReply)
        XCTAssertTrue(garbage.contains("-32700"))
        let unknown = try await rpc("no/such/method")
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)
        let silent = await server.handle(line: #"{"jsonrpc":"2.0","method":"no/such/notification"}"#)
        XCTAssertNil(silent)
        let (content, isError) = try await tool("nope")
        XCTAssertTrue(isError)
        XCTAssertTrue((content.first?["text"] as? String ?? "").contains("Unknown tool"))
    }

    // MARK: live

    func testStatusWithNothingRecordedSaysHowToStart() async throws {
        let text = try await text("live_status")
        XCTAssertTrue(text.contains("Live: no"))
        XCTAssertTrue(text.contains("Live Transcript for Agents"))
    }

    func testStatusWhileLiveNamesTheCallAndCountsLines() async throws {
        try makeSession(events: threeLines, live: true)
        let text = try await text("live_status")
        XCTAssertTrue(text.contains("Live: yes"))
        XCTAssertTrue(text.contains("2026.11.16-1000"))
        XCTAssertTrue(text.contains("3 lines"))
        XCTAssertTrue(text.contains("cursor: 4"))
    }

    func testAPointerFromACrashedAppIsNotLive() async throws {
        // Nobody refreshed it for a minute.
        try makeSession(events: threeLines, live: true, pointerAge: 60)
        let stale = try await text("live_status")
        XCTAssertTrue(stale.contains("Live: no"))
        // Or the process is gone (a huge pid is not running).
        try makeSession(events: threeLines, live: true, pid: 2_000_000)
        let gone = try await text("live_status")
        XCTAssertTrue(gone.contains("Live: no"))
    }

    func testTranscriptIsInClockOrderEvenThoughLinesLandOutOfOrder() async throws {
        try makeSession(events: threeLines, live: true)
        let text = try await text("live_transcript")
        let lines = text.split(separator: "\n").filter { $0.hasPrefix("[") }
        XCTAssertEqual(
            lines.map(String.init),
            [
                "[0:05] them: Can you share the deck?",
                "[0:06] them: No rush.",
                "[0:08] me: Sure, one second.",
            ])
        XCTAssertTrue(text.contains("cursor: 4"))
        XCTAssertTrue(text.contains("status: live"))
    }

    func testCursorGivesOnlyWhatIsNew() async throws {
        try makeSession(events: threeLines, live: true)
        let text = try await text("live_transcript", ["cursor": 3])
        XCTAssertTrue(text.contains("No rush."))
        XCTAssertFalse(text.contains("Sure, one second."))
        // Nothing past the head: an empty result, with the same cursor.
        let none = try await self.text("live_transcript", ["cursor": 4])
        XCTAssertTrue(none.contains("(no new lines)"))
        XCTAssertTrue(none.contains("cursor: 4"))
    }

    func testLastSecondsKeepsTheRecentPast() async throws {
        try makeSession(events: threeLines, live: true)
        let text = try await text("live_transcript", ["last_seconds": 2])
        XCTAssertTrue(text.contains("Sure, one second."))
        XCTAssertFalse(text.contains("Can you share the deck?"))
    }

    func testWhatIsBeingSaidNowIsShownWhileLive() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try Data(#"{"me":"and then we could","them":""}"#.utf8).write(to: LiveFeed.partialURL(in: dir))
        let text = try await text("live_transcript")
        XCTAssertTrue(text.contains("[now] me: and then we could"))
        XCTAssertFalse(text.contains("[now] them"))
    }

    func testALineStillBeingWrittenIsLeftAlone() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        let handle = try FileHandle(forWritingTo: LiveFeed.logURL(in: dir))
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"seq":5,"type":"segm"#.utf8))
        try handle.close()
        let text = try await text("live_status")
        XCTAssertTrue(text.contains("cursor: 4"))
    }

    func testWaitReturnsAtOnceWhenThereIsAlreadyNews() async throws {
        try makeSession(events: threeLines, live: true)
        let started = Date()
        let text = try await text("live_wait", ["cursor": 2, "timeout_seconds": 30])
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(text.contains("Sure, one second."))
        XCTAssertTrue(text.contains("cursor: 4"))
    }

    func testWaitTimesOutQuietlyAndKeepsTheCursor() async throws {
        try makeSession(events: threeLines, live: true)
        let started = Date()
        let text = try await text("live_wait", ["cursor": 4, "timeout_seconds": 1])
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9)
        XCTAssertTrue(text.contains("Nothing new"))
        XCTAssertTrue(text.contains("cursor: 4"))
        XCTAssertTrue(text.contains("status: live"))
    }

    func testWaitWakesWhenSomethingIsSaid() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        let log = LiveFeed.logURL(in: dir)
        let writer = Task {
            try await Task.sleep(nanoseconds: 600_000_000)
            let handle = try FileHandle(forWritingTo: log)
            _ = try handle.seekToEnd()
            let event = LiveEvent.segment(
                seq: 5, LiveSegment(speaker: "them", startMs: 12_000, endMs: 13_000, text: "Here we go."))
            try handle.write(contentsOf: try JSONEncoder().encode(event) + Data([0x0A]))
            try handle.close()
        }
        let started = Date()
        let text = try await text("live_wait", ["cursor": 4, "timeout_seconds": 20])
        try await writer.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(text.contains("[0:12] them: Here we go."))
        XCTAssertTrue(text.contains("cursor: 5"))
    }

    func testWaitNeedsACursor() async throws {
        try makeSession(events: threeLines, live: true)
        let (content, isError) = try await tool("live_wait")
        XCTAssertTrue(isError)
        XCTAssertTrue((content.first?["text"] as? String ?? "").contains("cursor is required"))
    }

    func testWaitReportsAnEndedCall() async throws {
        try makeSession(events: threeLines, live: false)  // no pointer: not live
        let text = try await text("live_wait", ["cursor": 4, "timeout_seconds": 5])
        XCTAssertTrue(text.contains("has ended"))
    }

    func testHostileNumbersCannotCrashTheServer() async throws {
        try makeSession(events: threeLines, live: true)
        // Each of these used to be a trap (Int(inf), Int(1e300), a negative count).
        let hostile: [[String: Any]] = [
            ["cursor": 1e300], ["cursor": -1e300], ["last_seconds": 1e300], ["last_seconds": -5],
            ["max_chars": 1e300], ["cursor": "1e999"], ["last_seconds": "nan"], ["cursor": true],
        ]
        for args in hostile {
            let (_, isError) = try await tool("live_transcript", args)
            XCTAssertFalse(isError, "\(args)")
        }
        let (_, listError) = try await tool("list_sessions", ["limit": 1e300])
        XCTAssertFalse(listError)
        let (_, readError) = try await tool("read_transcript", ["offset": 1e300, "max_chars": -1e300])
        _ = readError  // no transcript there: an error is fine, a crash is not
        let (_, shotError) = try await tool("get_capture", ["index": 1e300, "max_dimension": 1e300])
        _ = shotError
        // Still answering.
        let ping = try await rpc("ping")
        XCTAssertNotNil(ping["result"])
    }

    func testAPointerWithANonsensePidIsNotLive() async throws {
        for pid in [Int32(0), 1, -1] {
            try makeSession(events: threeLines, live: true, pid: pid)
            let status = try await text("live_status")
            XCTAssertTrue(status.contains("Live: no"), "pid \(pid)")
        }
    }

    // MARK: review fixes

    func testScreenshotToolsDefaultToTheNewestRecordingEvenWithoutALiveLog() async throws {
        // Yesterday's call had live on; today's did not, and has the screenshot.
        let older = try makeSession("2026.11.15-1000", events: threeLines)
        try makeShots(in: older)
        let newer = try makeSession("2026.11.16-1000", liveLog: false)
        let shots = newer.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try writePNG(solidImage(width: 8, height: 8), to: shots.appendingPathComponent("0001.png"))
        try CaptureLog.append(CaptureEntry(index: 1, ms: 3000, file: "shots/0001.png", source: "click"), to: newer)

        let text = try await text("list_captures")
        XCTAssertTrue(text.contains("1 screenshot in 2026.11.16-1000"), text)
    }

    func testACursorFromAnotherRecordingStartsOverInsteadOfWaitingForever() async throws {
        try makeSession(events: threeLines, live: true)
        let read = try await text("live_transcript", ["cursor": 99])
        XCTAssertTrue(read.contains("from another recording"))
        XCTAssertTrue(read.contains("Sure, one second."))
        XCTAssertTrue(read.contains("cursor: 4"))

        let started = Date()
        let waited = try await text("live_wait", ["cursor": 99, "timeout_seconds": 30])
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(waited.contains("from another recording"))
        XCTAssertTrue(waited.contains("cursor: 4"))
    }

    func testLastSecondsMeansTheCallsLastSecondsNotTheLastLines() async throws {
        // The call clock is at 100 s; the newest line is from 9 s. A long quiet since.
        try makeSession(events: threeLines, live: true, nowMs: 100_000)
        let recent = try await text("live_transcript", ["last_seconds": 60])
        XCTAssertTrue(recent.contains("(no new lines)"), recent)
        let wide = try await text("live_transcript", ["last_seconds": 120])
        XCTAssertTrue(wide.contains("Sure, one second."))
    }

    func testScreenshotPathsCannotLeaveTheRecording() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        let outside = root.deletingLastPathComponent()
            .appendingPathComponent("secret-\(UUID().uuidString).png")
        try writePNG(solidImage(width: 8, height: 8), to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let shots = dir.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        // A symlink named like a shot, pointing elsewhere.
        try FileManager.default.createSymbolicLink(at: shots.appendingPathComponent("0003.png"), withDestinationURL: outside)
        let entries = [
            CaptureEntry(index: 1, ms: 1, file: "../../" + outside.lastPathComponent),
            CaptureEntry(index: 2, ms: 2, file: outside.path),
            CaptureEntry(index: 3, ms: 3, file: "shots/0003.png"),
            CaptureEntry(index: 4, ms: 4, file: "shots/../../" + outside.lastPathComponent),
        ]
        let encoder = JSONEncoder()
        try encoder.encode(entries).write(to: dir.appendingPathComponent("captures.json"))
        for index in 1...4 {
            let (content, isError) = try await tool("get_capture", ["index": index])
            XCTAssertTrue(isError, "screenshot \(index) must not be served")
            XCTAssertFalse(content.contains { $0["type"] as? String == "image" })
        }
    }

    func testARequestWithNoIdIsANotificationAndGetsNoReply() async throws {
        let reply = await server.handle(line: #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"live_status","arguments":{}}}"#)
        XCTAssertNil(reply)
        let ping = await server.handle(line: #"{"jsonrpc":"2.0","method":"ping"}"#)
        XCTAssertNil(ping)
    }

    func testAHugeCallStaysQuickAndKeepsTheNewestLines() async throws {
        let many = (1...6000).map { i in
            segment(i + 1, i % 2 == 0 ? "me" : "them", i * 1000, "line number \(i) — and a reasonably long bit of speech so the budget fills fast")
        }
        try makeSession(events: [.marker(seq: 1, "live_started", ms: 0)] + many, live: true)
        let started = Date()
        let text = try await text("live_transcript")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(text.contains("line number 6000"))
        XCTAssertFalse(text.contains("line number 1 —"))
        XCTAssertTrue(text.contains("earlier lines not shown"))
        XCTAssertLessThan(text.count, 14_000)
    }

    func testTheFinishedTranscriptBeatsTheLiveDraftForContext() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir)
        let final = Transcript(
            engine: "e", model: "m", created_at: "x",
            segments: [.init(speaker: "me", start_ms: 8000, end_ms: 9500, text: "the accurate final words")])
        try JSONEncoder().encode(final).write(to: dir.appendingPathComponent("transcript.json"))
        let (content, _) = try await tool("get_capture", ["index": 2])
        let caption = content[0]["text"] as? String ?? ""
        XCTAssertTrue(caption.contains("the accurate final words"), caption)
        XCTAssertFalse(caption.contains("Sure, one second."), caption)
    }

    func testASessionNameCannotEscapeTheRecordingsFolder() async throws {
        try makeSession(events: threeLines, live: true)
        for name in ["../etc", "/etc", "2026.11.16-1000/../..", "..", "a b"] {
            let (_, isError) = try await tool("live_transcript", ["session": name])
            XCTAssertTrue(isError, "\(name) must not resolve")
        }
    }

    // MARK: captures and sessions

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func makeShots(in dir: URL, width: Int = 64, height: Int = 32) throws {
        let shots = dir.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try writePNG(solidImage(width: width, height: height, white: false), to: shots.appendingPathComponent("0001.png"))
        try writePNG(solidImage(width: width, height: height), to: shots.appendingPathComponent("0002.png"))
        try writePNG(solidImage(width: width, height: height), to: shots.appendingPathComponent("0002-clean.png"))
        try CaptureLog.append(CaptureEntry(index: 1, ms: 7000, file: "shots/0001.png", source: "voice"), to: dir)
        try CaptureLog.append(
            CaptureEntry(
                index: 2, ms: 9000, file: "shots/0002.png", source: "click", annotated: true,
                clean_file: "shots/0002-clean.png"), to: dir)
    }

    func testCapturesAreListedWithHowTheyWereTaken() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir)
        let text = try await text("list_captures")
        XCTAssertTrue(text.contains("2 screenshots in"))
        XCTAssertTrue(text.contains("1. [0:07] voice — shots/0001.png"))
        XCTAssertTrue(text.contains("2. [0:09] clicked, marked — shots/0002.png (without marks: shots/0002-clean.png)"))
    }

    func testGetCaptureReturnsTheImageWithWhatWasSaidAroundIt() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir)
        let (content, isError) = try await tool("get_capture", ["index": 2])
        XCTAssertFalse(isError)
        XCTAssertEqual(content.map { $0["type"] as? String }, ["text", "image"])
        let caption = try XCTUnwrap(content[0]["text"] as? String)
        XCTAssertTrue(caption.contains("Screenshot 2"))
        XCTAssertTrue(caption.contains("with the user's marks"))
        XCTAssertTrue(caption.contains("[0:08] me: Sure, one second."))
        XCTAssertEqual(content[1]["mimeType"] as? String, "image/png")
        let png = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(content[1]["data"] as? String)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        _ = dir
    }

    func testGetCaptureDefaultsToTheLatestAndCanHideMarks() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir)
        let (marked, _) = try await tool("get_capture")
        XCTAssertTrue((marked[0]["text"] as? String ?? "").contains("Screenshot 2"))
        let (clean, _) = try await tool("get_capture", ["clean": true])
        let caption = clean[0]["text"] as? String ?? ""
        XCTAssertTrue(caption.contains("marks hidden"))
        XCTAssertTrue(caption.contains("0002-clean.png"))
        _ = dir
    }

    func testBigScreenshotsAreScaledDownForTheAgent() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir, width: 3000, height: 1000)
        let (content, _) = try await tool("get_capture", ["index": 1, "max_dimension": 800])
        let png = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(content[1]["data"] as? String)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), 800)
        XCTAssertGreaterThan(image.width, image.height)  // aspect kept
        _ = dir
    }

    func testAMissingShotIsAnErrorThatNamesWhatExists() async throws {
        let dir = try makeSession(events: threeLines, live: true)
        try makeShots(in: dir)
        let (content, isError) = try await tool("get_capture", ["index": 9])
        XCTAssertTrue(isError)
        XCTAssertTrue((content.first?["text"] as? String ?? "").contains("Have: 1, 2"))
    }

    func testSessionsListNewestFirstWithWhatEachHas() async throws {
        let older = try makeSession("2026.11.15-1831", events: [])
        try Data("# transcript".utf8).write(to: older.appendingPathComponent("transcript.md"))
        try makeSession("2026.11.16-1000", events: threeLines, live: true)
        let text = try await text("list_sessions")
        let rows = text.split(separator: "\n").map(String.init)
        XCTAssertTrue(rows[0].hasPrefix("2026.11.16-1000 — LIVE now"))
        XCTAssertTrue(rows[1].hasPrefix("2026.11.15-1831"))
        XCTAssertTrue(rows[1].contains("transcript ready"))
    }

    func testReadTranscriptPagesLongText() async throws {
        let dir = try makeSession("2026.11.15-1831")
        let body = String(repeating: "word ", count: 400)  // 2000 characters
        try Data(body.utf8).write(to: dir.appendingPathComponent("transcript.md"))
        let first = try await text("read_transcript", ["session": "2026.11.15-1831", "max_chars": 500])
        XCTAssertTrue(first.contains("more characters; call again with offset=500"))
        let second = try await text("read_transcript", ["session": "2026.11.15-1831", "max_chars": 500, "offset": 1500])
        XCTAssertFalse(second.contains("more characters"))
    }

    func testReadTranscriptFallsBackToTheLiveDraft() async throws {
        let dir = try makeSession("2026.11.16-1000", events: threeLines)
        try Data("# live draft".utf8).write(to: LiveFeed.markdownURL(in: dir))
        let text = try await text("read_transcript", ["session": "2026.11.16-1000"])
        XCTAssertTrue(text.contains("live draft"))
        XCTAssertTrue(text.contains("isn't ready"))
    }
}
