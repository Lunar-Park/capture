import Foundation

/// The live transcript's files, for one recording. The folder is the
/// interface: anything that can read files can follow a call.
///
///     <session>/live.jsonl         append-only log: finished lines and screenshots (LiveEvent)
///     <session>/live.md            the same, readable, in clock order, with the current words last
///     <session>/live.partial.json  what each speaker is saying right now (changes every few seconds)
///     <root>/live.json             exists only while live: points at the session folder (LivePointer)
///
/// An actor, so there is one writer and `seq` is a true order of writing.
actor LiveFeed {
    private let dir: URL
    private let root: URL
    private let title: String
    private let startedAt: Date
    private let clock: @Sendable () -> Int
    private let token = UUID().uuidString
    private var seq = 0
    private var events: [LiveEvent] = []
    private var partial: [String: String] = [:]
    private var handle: FileHandle?
    private var opened = false
    private var closed = false

    /// - Parameter clock: milliseconds on the session clock, for markers
    init(dir: URL, root: URL, startedAt: Date = Date(), clock: @escaping @Sendable () -> Int) {
        self.dir = dir
        self.root = root
        self.title = dir.lastPathComponent
        self.startedAt = startedAt
        self.clock = clock
    }

    static func logURL(in dir: URL) -> URL { dir.appendingPathComponent("live.jsonl") }
    static func markdownURL(in dir: URL) -> URL { dir.appendingPathComponent("live.md") }
    static func partialURL(in dir: URL) -> URL { dir.appendingPathComponent("live.partial.json") }
    static func pointerURL(in root: URL) -> URL { root.appendingPathComponent(LivePointer.fileName) }

    /// Create the files and publish the pointer. Idempotent. A recording can
    /// be followed, switched off, and followed again: the log and its
    /// numbering carry on from what is already there.
    func open() {
        guard !opened, !closed else { return }
        opened = true
        let log = Self.logURL(in: dir)
        events = LiveLog.events(at: log)
        seq = events.map(\.seq).max() ?? 0
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let lastByte: UInt8? = (try? Data(contentsOf: log))?.last
        let unfinished = lastByte != nil && lastByte != 0x0A
        handle = try? FileHandle(forWritingTo: log)
        _ = try? handle?.seekToEnd()
        if unfinished { try? handle?.write(contentsOf: Data([0x0A])) }  // never join a cut-off line
        append(.marker(seq: nextSeq(), "live_started", ms: clock()))
        writePointer()
    }

    // Each write opens the feed first if nobody has yet, so a line that beats
    // `open()` is kept rather than dropped.

    func append(segment: LiveSegment) {
        open()
        guard !closed else { return }
        append(.segment(seq: nextSeq(), segment))
    }

    func append(capture: CaptureEntry) {
        open()
        guard !closed else { return }
        append(.capture(seq: nextSeq(), capture))
    }

    /// What each speaker is saying right now. Rewritten only when it changes.
    func setPartial(speaker: String, text: String) {
        open()
        guard !closed, partial[speaker] ?? "" != text else { return }
        partial[speaker] = text
        if let data = try? JSONEncoder().encode(partial) {
            try? data.write(to: Self.partialURL(in: dir), options: .atomic)
        }
        writeMarkdown(ended: false)
    }

    /// Prove the app is alive. The pointer's timestamp is how a reader tells
    /// a running feed from a crashed one.
    func heartbeat() {
        guard opened, !closed else { return }
        writePointer()
    }

    /// End the feed: final marker, readable file marked ended, and the pointer
    /// removed (only if it is still ours: a newer recording may have taken it).
    func close() {
        guard opened, !closed else { return }
        append(.marker(seq: nextSeq(), "live_stopped", ms: clock()), render: false)
        closed = true
        partial = [:]
        try? FileManager.default.removeItem(at: Self.partialURL(in: dir))
        try? handle?.close()
        handle = nil
        writeMarkdown(ended: true)
        let pointer = Self.pointerURL(in: root)
        if let data = try? Data(contentsOf: pointer),
            let current = try? JSONDecoder().decode(LivePointer.self, from: data),
            current.feed == token || (current.feed == nil && current.session == dir.path)
        {
            try? FileManager.default.removeItem(at: pointer)
        }
    }

    // MARK: -

    private func nextSeq() -> Int {
        seq += 1
        return seq
    }

    private func append(_ event: LiveEvent, render: Bool = true) {
        events.append(event)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if var line = try? encoder.encode(event) {
            line.append(0x0A)
            try? handle?.write(contentsOf: line)
        }
        if render { writeMarkdown(ended: false) }
    }

    private func writeMarkdown(ended: Bool) {
        let text = LiveRender.markdown(title: title, events: events, partial: partial, ended: ended)
        try? Data(text.utf8).write(to: Self.markdownURL(in: dir), options: .atomic)
    }

    private func writePointer() {
        let iso = ISO8601DateFormatter()
        let pointer = LivePointer(
            session: dir.path, started: iso.string(from: startedAt),
            updated: iso.string(from: Date()), pid: ProcessInfo.processInfo.processIdentifier,
            feed: token, nowMs: clock())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(pointer) {
            try? data.write(to: Self.pointerURL(in: root), options: .atomic)
        }
    }
}
