import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The agent connector: a Model Context Protocol server over stdin/stdout
/// (`capture mcp`). Claude, Codex and any other MCP client can launch it to
/// follow a call as it happens, look at the screenshots the user took
/// (marks and all), and read past recordings.
///
/// It only reads the recordings folder. It never touches the microphone or
/// the screen, so it needs no permissions and cannot start or stop anything.
final class MCPServer: @unchecked Sendable {
    typealias JSON = [String: Any]

    static let name = "capture"
    static let version = "0.2.0"
    /// Protocol revisions this server speaks, newest first.
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    static let instructions = """
        Capture records the user's calls on their Mac: two audio tracks ("me" is the user's \
        microphone, "them" is everyone else, from system audio) and screenshots of a screen region \
        the user chose. They take a screenshot by clicking the camera or saying a keyword, and may \
        have drawn pen, highlighter, arrow or box marks on it first: the marks show what they want \
        you to look at.

        To follow a live call: live_status, then live_transcript (last_seconds for catch-up), then \
        live_wait with the cursor it returned, again and again. Lines are final once returned; \
        "now" lines are still being spoken. Screenshots: list_captures, get_capture (clean=true \
        gives the same frame without marks). After a call: list_sessions, read_transcript. The live \
        text is a quick draft; a finished recording's transcript is more accurate.
        """

    let reader: LiveReader
    private let lock = NSLock()
    private var cancelled: Set<String> = []

    init(reader: LiveReader) {
        self.reader = reader
    }

    // MARK: JSON-RPC

    /// One incoming line. Returns the reply line, or nil for a notification.
    func handle(line: String) async -> String? {
        guard let data = line.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data)
        else { return Self.failure(id: NSNull(), code: -32700, message: "Parse error") }
        guard let message = parsed as? JSON else {
            return Self.failure(id: NSNull(), code: -32600, message: "Invalid Request")
        }
        // A message with no method is a reply to something we sent; we send nothing.
        guard let method = message["method"] as? String else { return nil }
        let id = message["id"]
        let params = message["params"] as? JSON ?? [:]

        // A message with no id is a notification, whatever its method: no reply.
        let reply = await respond(to: method, id: id, params: params)
        return id == nil ? nil : reply
    }

    private func respond(to method: String, id: Any?, params: JSON) async -> String? {
        switch method {
        case "initialize":
            return Self.success(id: id, result: initialize(params))
        case "notifications/cancelled":
            if let target = params["requestId"] { markCancelled(Self.key(target)) }
            return nil
        case "ping":
            return Self.success(id: id, result: [:])
        case "tools/list":
            return Self.success(id: id, result: ["tools": Self.tools])
        case "tools/call":
            let result = await call(params, requestKey: id.map(Self.key))
            return Self.success(
                id: id,
                result: ["content": result.content, "isError": result.isError])
        case "resources/list":
            return Self.success(id: id, result: ["resources": [Any]()])
        case "resources/templates/list":
            return Self.success(id: id, result: ["resourceTemplates": [Any]()])
        case "prompts/list":
            return Self.success(id: id, result: ["prompts": [Any]()])
        default:
            guard id != nil else { return nil }  // unknown notification: ignore
            return Self.failure(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func initialize(_ params: JSON) -> JSON {
        let asked = params["protocolVersion"] as? String ?? ""
        return [
            "protocolVersion": Self.supportedVersions.contains(asked)
                ? asked : Self.supportedVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": Self.name, "version": Self.version],
            "instructions": Self.instructions,
        ]
    }

    static func success(id: Any?, result: JSON) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    static func failure(id: Any?, code: Int, message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    private static func encode(_ object: JSON) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
            let text = String(data: data, encoding: .utf8)
        else { return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"# }
        return text
    }

    private static func key(_ id: Any) -> String { "\(id)" }

    private func markCancelled(_ key: String) {
        lock.withLock { _ = cancelled.insert(key) }
    }

    private func isCancelled(_ key: String?) -> Bool {
        guard let key else { return false }
        return lock.withLock { cancelled.contains(key) }
    }

    // MARK: Tools

    struct ToolResult {
        var content: [JSON]
        var isError = false

        static func text(_ text: String, isError: Bool = false) -> ToolResult {
            ToolResult(content: [["type": "text", "text": text]], isError: isError)
        }
    }

    /// Computed, not stored: `[String: Any]` isn't Sendable, so it can't be a shared static.
    static var tools: [JSON] { [
        tool(
            "live_status",
            "Is a call being followed live right now? Says which recording, how long it has run, how many lines and screenshots there are, and the cursor to continue from.",
            [:]),
        tool(
            "live_transcript",
            "The call's finished lines so far, oldest first: [m:ss] me/them: text, with screenshots listed in order. Pass last_seconds for just the recent past, or cursor (from an earlier result) for only what is new. Ends with a cursor to continue from, and what is being said right now.",
            [
                "last_seconds": ["type": "number", "description": "Only lines from the last N seconds of the call."],
                "cursor": ["type": "integer", "description": "Only lines after this cursor."],
                "session": ["type": "string", "description": "A recording folder name, e.g. 2026.11.16-1030. Default: the live call, or the newest with a live log."],
                "max_chars": ["type": "integer", "description": "Cap on the text returned (default 12000); the oldest lines are dropped first."],
            ]),
        tool(
            "live_wait",
            "Wait for new lines, then return them. Call it in a loop with the cursor from the last result to follow a call as it happens. Returns as soon as something new is said or a screenshot is taken, or after timeout_seconds with nothing new.",
            [
                "cursor": ["type": "integer", "description": "The cursor from the last live_status / live_transcript / live_wait result."],
                "timeout_seconds": ["type": "number", "description": "How long to wait (default 25, at most 50)."],
                "session": ["type": "string", "description": "A recording folder name. Default: the live call."],
            ], required: ["cursor"]),
        tool(
            "list_captures",
            "The screenshots taken in a recording: number, when, how (clicked or voice), whether it has marks, and the files.",
            ["session": ["type": "string", "description": "A recording folder name. Default: the live call or the newest recording."]]),
        tool(
            "get_capture",
            "Look at a screenshot. Returns the image with what was being said around that moment. Marks the user drew (pen, highlighter, arrows, boxes) are on the image: they point at what matters. clean=true returns the same frame without marks.",
            [
                "index": ["type": "integer", "description": "Screenshot number. Default: the latest."],
                "clean": ["type": "boolean", "description": "Return the frame without marks, if it has any."],
                "session": ["type": "string", "description": "A recording folder name. Default: the live call or the newest recording."],
                "max_dimension": ["type": "integer", "description": "Longest edge in pixels (default 1600)."],
            ]),
        tool(
            "list_sessions",
            "Recent recordings, newest first: name, length, whether the transcript is ready, screenshots, and whether one is live.",
            ["limit": ["type": "integer", "description": "How many (default 10)."]]),
        tool(
            "read_transcript",
            "The finished transcript of a recording (transcript.md, with screenshots in place). Falls back to the live text if the full transcript isn't written yet.",
            [
                "session": ["type": "string", "description": "A recording folder name. Default: the newest with a transcript."],
                "max_chars": ["type": "integer", "description": "Cap on the text returned (default 30000)."],
                "offset": ["type": "integer", "description": "Skip this many characters, to read a long transcript in pages."],
            ]),
    ] }

    private static func tool(
        _ name: String, _ description: String, _ properties: JSON, required: [String] = []
    ) -> JSON {
        var schema: JSON = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        let title = name.replacingOccurrences(of: "_", with: " ").prefix(1).uppercased()
            + name.replacingOccurrences(of: "_", with: " ").dropFirst()
        return [
            "name": name, "title": title, "description": description, "inputSchema": schema,
            // Every tool only reads the recordings folder. Saying so lets a
            // client treat them as safe to allow without asking each time.
            "annotations": [
                "title": title, "readOnlyHint": true, "destructiveHint": false,
                "idempotentHint": true, "openWorldHint": false,
            ],
        ]
    }

    private func call(_ params: JSON, requestKey: String?) async -> ToolResult {
        guard let name = params["name"] as? String else {
            return .text("Missing tool name.", isError: true)
        }
        let args = params["arguments"] as? JSON ?? [:]
        switch name {
        case "live_status": return liveStatus()
        case "live_transcript": return liveTranscript(args)
        case "live_wait": return await liveWait(args, requestKey: requestKey)
        case "list_captures": return listCaptures(args)
        case "get_capture": return getCapture(args)
        case "list_sessions": return listSessions(args)
        case "read_transcript": return readTranscript(args)
        default: return .text("Unknown tool: \(name)", isError: true)
        }
    }

    // MARK: live_status

    private func liveStatus() -> ToolResult {
        switch reader.status() {
        case .live(let pointer, let dir):
            let events = reader.events(in: dir)
            let lines = events.filter { $0.type == .segment }.count
            let shots = events.filter { $0.type == .capture }.count
            var elapsed = ""
            if let started = ISO8601DateFormatter().date(from: pointer.started) {
                elapsed = ", running \(LiveRender.clock(Int(Date().timeIntervalSince(started) * 1000)))"
            }
            return .text(
                """
                Live: yes. Following \(dir.lastPathComponent)\(elapsed). \(Self.count(lines, "line")) so far, \(Self.count(shots, "screenshot")).
                cursor: \(events.last?.seq ?? 0)
                """)
        case .ended(let dir):
            let events = reader.events(in: dir)
            return .text(
                """
                Live: no. The most recent live transcript is \(dir.lastPathComponent) (ended). \
                Pass session="\(dir.lastPathComponent)" to read it, or list_sessions for others.
                cursor: \(events.last?.seq ?? 0)
                """)
        case .none:
            return .text(
                "Live: no. No recording has a live transcript yet. In Capture's menu, turn on Live Transcript for Agents, then start a recording.")
        }
    }

    // MARK: live_transcript / live_wait

    /// The recording a tool means: the named one, else the live call, else the
    /// newest with a live log. `isLive` says whether a feed is running into it.
    private func target(_ args: JSON) -> (dir: URL, isLive: Bool)? {
        let status = reader.status()
        if let name = args["session"] as? String, !name.isEmpty {
            guard let dir = reader.sessionDir(named: name) else { return nil }
            if case .live(_, let liveDir) = status,
                liveDir.standardizedFileURL == dir.standardizedFileURL
            {
                return (dir, true)
            }
            return (dir, false)
        }
        switch status {
        case .live(_, let dir): return (dir, true)
        case .ended(let dir): return (dir, false)
        case .none: return nil
        }
    }

    private static let staleCursor =
        "(That cursor is from another recording. Here is this one from the start, and a cursor to use from now on.)"

    private static var noSession: ToolResult {
        .text(
            "No such recording, or none has a live transcript. Try list_sessions, or turn on Live Transcript for Agents in Capture's menu.",
            isError: true)
    }

    private func liveTranscript(_ args: JSON) -> ToolResult {
        guard let (dir, isLive) = target(args) else { return Self.noSession }
        let events = reader.events(in: dir)
        let head = events.last?.seq ?? 0
        var chosen = events
        var note: String?
        if let cursor = Self.integer(args["cursor"]) {
            if cursor > head {
                note = Self.staleCursor
            } else {
                chosen = events.filter { $0.seq > cursor }
            }
        } else if let seconds = Self.number(args["last_seconds"]) {
            // The call's own clock when live; after a long silence the last
            // line is far behind it.
            let now = (isLive ? reader.readPointer()?.nowMs : nil) ?? events.map(\.timeMs).max() ?? 0
            let span = Int(max(0, min(1e9, seconds)) * 1000)
            chosen = events.filter { $0.timeMs >= now - span }
        }
        let limit = max(500, Self.integer(args["max_chars"]) ?? 12_000)
        return .text(
            render(chosen, dir: dir, isLive: isLive, head: head, limit: limit, note: note))
    }

    private func liveWait(_ args: JSON, requestKey: String?) async -> ToolResult {
        guard let cursor = Self.integer(args["cursor"]) else {
            return .text(
                "cursor is required: use the cursor from live_status, live_transcript or the last live_wait.",
                isError: true)
        }
        guard let (dir, isLive) = target(args) else { return Self.noSession }
        let timeout = min(max(Self.number(args["timeout_seconds"]) ?? 25, 1), 50)
        let deadline = Date().addingTimeInterval(timeout)
        var lastSize = -1
        var stillLive = isLive

        while true {
            if isCancelled(requestKey) { return .text("Cancelled.") }
            let size = reader.logSize(in: dir)
            if size != lastSize {
                lastSize = size
                let events = reader.events(in: dir)
                let head = events.last?.seq ?? 0
                if cursor > head {
                    // From an earlier recording: waiting for it to count up would wait forever.
                    return .text(
                        render(
                            events, dir: dir, isLive: stillLive && isStillLive(dir), head: head,
                            limit: 12_000, note: Self.staleCursor))
                }
                if head > cursor {
                    return .text(
                        render(
                            events.filter { $0.seq > cursor }, dir: dir,
                            isLive: stillLive && isStillLive(dir), head: head, limit: 12_000))
                }
            }
            if stillLive, !isStillLive(dir) { stillLive = false }
            if !stillLive || Date() >= deadline {
                let events = reader.events(in: dir)
                let head = events.last?.seq ?? cursor
                let note =
                    stillLive
                    ? "Nothing new in \(Int(timeout)) s; the call is still live."
                    : "The call has ended; nothing new."
                var text = note
                if stillLive {
                    for (speaker, said) in reader.partial(in: dir).sorted(by: { $0.key < $1.key }) {
                        text += "\n[now] \(speaker): \(said)"
                    }
                }
                return .text("\(text)\ncursor: \(head)\nstatus: \(stillLive ? "live" : "ended")")
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func isStillLive(_ dir: URL) -> Bool {
        if case .live(_, let liveDir) = reader.status(), liveDir.standardizedFileURL == dir.standardizedFileURL {
            return true
        }
        return false
    }

    /// Lines in clock order, within `limit` characters (oldest dropped first),
    /// then what is being said now, the cursor, and whether the call is live.
    private func render(
        _ events: [LiveEvent], dir: URL, isLive: Bool, head: Int, limit: Int, note: String? = nil
    ) -> String {
        let markers: Set<String> = ["live_started"]
        let shown = LiveRender.sorted(events).filter {
            $0.type != .marker || !markers.contains($0.event ?? "")
        }
        // Keep the newest lines that fit: walk back from the end once.
        var kept: [String] = []
        var size = 0
        for line in shown.reversed().map(LiveRender.line) {
            if size + line.count + 1 > limit, !kept.isEmpty { break }
            kept.append(line)
            size += line.count + 1
        }
        let lines = Array(kept.reversed())
        let dropped = shown.count - lines.count
        var out = ""
        if let note { out += note + "\n" }
        if dropped > 0 {
            out += "(\(dropped) earlier lines not shown; ask with a larger last_seconds or max_chars)\n"
        }
        out += lines.isEmpty ? "(no new lines)" : lines.joined(separator: "\n")
        if isLive {
            for (speaker, said) in reader.partial(in: dir).sorted(by: { $0.key < $1.key }) {
                out += "\n[now] \(speaker): \(said)"
            }
        }
        out += "\ncursor: \(head)\nstatus: \(isLive ? "live" : "ended") · \(dir.lastPathComponent)"
        return out
    }

    // MARK: captures

    /// The recording a capture tool means: the named one, else the live call,
    /// else the newest recording of any kind.
    private func recording(_ args: JSON) -> URL? {
        if let name = args["session"] as? String, !name.isEmpty { return reader.sessionDir(named: name) }
        if case .live(_, let dir) = reader.status() { return dir }
        return reader.sessions().first
    }

    private func listCaptures(_ args: JSON) -> ToolResult {
        guard let dir = recording(args) else { return Self.noSession }
        let entries = reader.captures(in: dir)
        guard !entries.isEmpty else {
            return .text("No screenshots in \(dir.lastPathComponent) yet.")
        }
        let lines = entries.map { entry -> String in
            var how: [String] = []
            if entry.source == "click" { how.append("clicked") }
            if entry.source == "voice" { how.append("voice") }
            if entry.isAnnotated { how.append("marked") }
            var line = "\(entry.index). [\(LiveRender.clock(entry.ms))]"
            if !how.isEmpty { line += " \(how.joined(separator: ", "))" }
            line += " — \(entry.file)"
            if let clean = entry.clean_file { line += " (without marks: \(clean))" }
            return line
        }
        return .text("\(Self.count(entries.count, "screenshot")) in \(dir.lastPathComponent):\n" + lines.joined(separator: "\n"))
    }

    private func getCapture(_ args: JSON) -> ToolResult {
        guard let dir = recording(args) else { return Self.noSession }
        let entries = reader.captures(in: dir)
        guard !entries.isEmpty else {
            return .text("No screenshots in \(dir.lastPathComponent) yet.", isError: true)
        }
        let wanted = Self.integer(args["index"])
        guard let entry = wanted.map({ index in entries.first { $0.index == index } }) ?? entries.last
        else {
            return .text("No screenshot \(wanted ?? 0) in \(dir.lastPathComponent). Have: \(entries.map { String($0.index) }.joined(separator: ", ")).", isError: true)
        }
        let wantsClean = (args["clean"] as? Bool) ?? false
        let usesClean = wantsClean && entry.clean_file != nil
        let relative = usesClean ? entry.clean_file! : entry.file
        let maxDimension = min(max(Self.integer(args["max_dimension"]) ?? 1600, 200), 4000)
        guard let url = Self.shotURL(relative, in: dir) else {
            return .text("\(relative) is not a screenshot file of this recording.", isError: true)
        }
        guard let png = Self.pngData(at: url, maxDimension: maxDimension) else {
            return .text("Couldn't read \(relative) in \(dir.lastPathComponent).", isError: true)
        }

        var how: [String] = []
        if entry.source == "click" { how.append("clicked") } else if entry.source == "voice" { how.append("voice") }
        if entry.isAnnotated { how.append(usesClean ? "marks hidden" : "with the user's marks") }
        var text = "Screenshot \(entry.index) of \(dir.lastPathComponent) at \(LiveRender.clock(entry.ms))"
        if !how.isEmpty { text += " (\(how.joined(separator: ", ")))" }
        text += ".\nFile: \(url.path)"
        let around = reader.speech(in: dir, aroundMs: entry.ms, windowMs: 20_000)
        if !around.isEmpty {
            text += "\nWhat was said within 20 s of it:"
            for line in around.suffix(14) {
                text += "\n[\(LiveRender.clock(line.ms))] \(line.speaker): \(line.text)"
            }
        }
        return ToolResult(
            content: [
                ["type": "text", "text": text],
                ["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
            ])
    }

    /// A screenshot's file, only if it is `shots/NNNN.png` or `shots/NNNN-clean.png`
    /// and really lives inside the recording (a path or symlink written into
    /// captures.json can't point the connector at any other file).
    static func shotURL(_ relative: String, in dir: URL) -> URL? {
        guard relative.range(of: #"^shots/[0-9]{4,}(-clean)?\.png$"#, options: .regularExpression) != nil
        else { return nil }
        let url = dir.appendingPathComponent(relative).resolvingSymlinksInPath()
        let inside = dir.resolvingSymlinksInPath().path + "/"
        return url.path.hasPrefix(inside) ? url : nil
    }

    /// The image as PNG, no bigger than `maxDimension` on its long edge.
    static func pngData(at url: URL, maxDimension: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        if max(width, height) <= maxDimension { return try? Data(contentsOf: url) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: sessions

    private func listSessions(_ args: JSON) -> ToolResult {
        let limit = min(max(Self.integer(args["limit"]) ?? 10, 1), 100)
        var liveDir: URL?
        if case .live(_, let dir) = reader.status() { liveDir = dir }
        let rows = reader.sessions().prefix(limit).map { dir -> String in
            let s = reader.summary(of: dir, liveDir: liveDir)
            var parts: [String] = []
            if s.isLive {
                parts.append("LIVE now")
            } else if let seconds = s.durationSeconds {
                parts.append(LiveRender.clock(seconds * 1000))
            } else {
                parts.append("no meta.json (still recording, or interrupted)")
            }
            if let status = s.status, status != "complete" { parts.append(status) }
            parts.append(s.hasTranscript ? "transcript ready" : "no transcript yet")
            if s.shots > 0 { parts.append(Self.count(s.shots, "screenshot")) }
            if s.hasLiveLog { parts.append("live log") }
            return "\(s.name) — \(parts.joined(separator: ", "))"
        }
        return .text(rows.isEmpty ? "No recordings in \(reader.root.path)." : rows.joined(separator: "\n"))
    }

    private func readTranscript(_ args: JSON) -> ToolResult {
        let dir: URL?
        if let name = args["session"] as? String, !name.isEmpty {
            dir = reader.sessionDir(named: name)
        } else {
            dir = reader.sessions().first {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("transcript.md").path)
            } ?? reader.sessions().first
        }
        guard let dir else { return Self.noSession }

        var source = "transcript.md"
        var url = dir.appendingPathComponent(source)
        if !FileManager.default.fileExists(atPath: url.path) {
            source = "live.md"
            url = LiveFeed.markdownURL(in: dir)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return .text("\(dir.lastPathComponent) has no transcript yet (still recording or transcribing).", isError: true)
        }
        let offset = max(0, Self.integer(args["offset"]) ?? 0)
        let limit = max(500, Self.integer(args["max_chars"]) ?? 30_000)
        let body = String(text.dropFirst(offset).prefix(limit))
        let more = max(0, text.count - offset - body.count)
        var out = "\(dir.lastPathComponent)/\(source)"
        if source == "live.md" { out += " (the full transcript isn't ready; this is the live draft)" }
        out += "\n\n" + body
        if more > 0 { out += "\n\n(\(more) more characters; call again with offset=\(offset + body.count))" }
        return .text(out)
    }

    // MARK: arguments

    /// "1 line", "3 lines".
    static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    /// A finite number from a client's arguments, or nil. JSON from outside
    /// can say 1e999; nothing downstream should ever see infinity.
    static func number(_ value: Any?) -> Double? {
        var parsed: Double?
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            parsed = number.doubleValue
        } else if let text = value as? String {
            parsed = Double(text)
        }
        guard let parsed, parsed.isFinite else { return nil }
        return parsed
    }

    /// An integer from a client's arguments, kept inside a range every
    /// conversion and multiplication here can handle.
    static func integer(_ value: Any?) -> Int? {
        number(value).map { Int(max(-1e12, min(1e12, $0))) }
    }
}
