import Foundation

/// Reads recordings and the live feed from disk, for the agent connector.
/// Nothing here talks to the running app: the folders are the interface, so
/// the connector works the same while a call is live, right after it, and
/// days later.
struct LiveReader: Sendable {
    let root: URL

    enum Status: Equatable {
        /// The app is writing a live feed into `dir` right now.
        case live(pointer: LivePointer, dir: URL)
        /// No feed is running; `dir` is the newest recording that has a live log.
        case ended(dir: URL)
        case none
    }

    struct SessionSummary: Equatable {
        var name: String
        var durationSeconds: Int?
        var status: String?
        var hasTranscript: Bool
        var shots: Int
        var hasLiveLog: Bool
        var isLive: Bool
    }

    private var fm: FileManager { .default }

    // MARK: Which recording

    /// A live feed if the app is running one; otherwise the newest recording
    /// that has a live log.
    func status(now: Date = Date()) -> Status {
        if let pointer = readPointer(), let dir = sessionDir(path: pointer.session),
            isFresh(pointer, now: now)
        {
            return .live(pointer: pointer, dir: dir)
        }
        if let dir = sessions().first(where: { hasLiveLog($0) }) { return .ended(dir: dir) }
        return .none
    }

    func readPointer() -> LivePointer? {
        guard let data = try? Data(contentsOf: LiveFeed.pointerURL(in: root)) else { return nil }
        return try? JSONDecoder().decode(LivePointer.self, from: data)
    }

    /// The app that wrote the pointer is still running and has refreshed it
    /// recently. A crash leaves a pointer behind; this is how it is noticed.
    func isFresh(_ pointer: LivePointer, now: Date) -> Bool {
        guard pointer.pid > 1, let updated = ISO8601DateFormatter().date(from: pointer.updated),
            now.timeIntervalSince(updated) < LivePointer.staleAfter
        else { return false }
        return kill(pointer.pid, 0) == 0 || errno == EPERM
    }

    /// Recording folders, newest first. Names are timestamps, so a name sort
    /// is a time sort.
    func sessions() -> [URL] {
        let entries =
            (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]))
            ?? []
        return
            entries
            .filter { Self.isSessionName($0.lastPathComponent) && isDirectory($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// A recording folder by name. Only a direct child of the recordings root
    /// with a timestamp name qualifies, so a name can't point elsewhere.
    func sessionDir(named name: String) -> URL? {
        guard Self.isSessionName(name) else { return nil }
        let dir = root.appendingPathComponent(name, isDirectory: true)
        return isDirectory(dir) ? dir : nil
    }

    private func sessionDir(path: String) -> URL? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.deletingLastPathComponent().path == root.standardizedFileURL.path else { return nil }
        return sessionDir(named: url.lastPathComponent)
    }

    /// Exactly what a recording folder is called: `yyyy.MM.dd-HHmm`, with `-2`,
    /// `-3`… when a second one starts in the same minute. Nothing looser, so
    /// a name can never mean `..` or a path.
    static func isSessionName(_ name: String) -> Bool {
        name.range(of: #"^[0-9]{4}\.[0-9]{2}\.[0-9]{2}-[0-9]{4}(-[0-9]+)?$"#, options: .regularExpression)
            != nil
    }

    func hasLiveLog(_ dir: URL) -> Bool {
        fm.fileExists(atPath: LiveFeed.logURL(in: dir).path)
    }

    // MARK: Contents

    /// Every complete line of the live log. A line still being written has no
    /// newline yet and is left for next time.
    func events(in dir: URL) -> [LiveEvent] {
        LiveLog.events(at: LiveFeed.logURL(in: dir))
    }

    /// Size of the live log, to notice growth without parsing it.
    func logSize(in dir: URL) -> Int {
        let attributes = try? fm.attributesOfItem(atPath: LiveFeed.logURL(in: dir).path)
        return (attributes?[.size] as? Int) ?? 0
    }

    /// What each speaker is saying right now (empty when nobody is).
    func partial(in dir: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: LiveFeed.partialURL(in: dir)),
            let parsed = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return parsed.filter { !$0.value.isEmpty }
    }

    func captures(in dir: URL) -> [CaptureEntry] {
        CaptureLog.load(from: dir).sorted { $0.index < $1.index }
    }

    /// Finished lines of speech near `ms`: the post-recording transcript when
    /// there is one (it covers the whole call and is the accurate one),
    /// otherwise the live log.
    func speech(in dir: URL, aroundMs ms: Int, windowMs: Int) -> [(ms: Int, speaker: String, text: String)] {
        var lines: [(ms: Int, speaker: String, text: String)] = []
        if let data = try? Data(contentsOf: dir.appendingPathComponent("transcript.json")),
            let transcript = try? JSONDecoder().decode(Transcript.self, from: data)
        {
            lines = transcript.segments.map { ($0.start_ms, $0.speaker, $0.text) }
        } else if hasLiveLog(dir) {
            lines = events(in: dir).compactMap { event in
                guard event.type == .segment, let start = event.start_ms else { return nil }
                return (start, event.speaker ?? "?", event.text ?? "")
            }
        }
        return lines.filter { abs($0.ms - ms) <= windowMs }.sorted { $0.ms < $1.ms }
    }

    func summary(of dir: URL, liveDir: URL?) -> SessionSummary {
        let meta = (try? Data(contentsOf: dir.appendingPathComponent("meta.json")))
            .flatMap { try? JSONDecoder().decode(SessionMeta.self, from: $0) }
        return SessionSummary(
            name: dir.lastPathComponent,
            durationSeconds: meta?.duration_seconds,
            status: meta?.status.rawValue,
            hasTranscript: fm.fileExists(atPath: dir.appendingPathComponent("transcript.md").path),
            shots: captures(in: dir).count,
            hasLiveLog: hasLiveLog(dir),
            isLive: liveDir?.standardizedFileURL == dir.standardizedFileURL)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
