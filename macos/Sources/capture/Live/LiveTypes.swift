import Foundation

/// One word of live speech on the session clock, in milliseconds.
struct LiveWord: Equatable, Sendable {
    var text: String
    var startMs: Int
    var endMs: Int

    var midMs: Int { (startMs + endMs) / 2 }
}

/// A finished line of live speech: one speaker, one breath or sentence.
struct LiveSegment: Equatable, Sendable {
    var speaker: String
    var startMs: Int
    var endMs: Int
    var text: String
}

/// One line of `live.jsonl`. The log is append-only and `seq` counts up in the
/// order lines were written, so a reader that remembers the last `seq` it saw
/// never misses or repeats one, even though the two speakers finish their
/// sentences out of clock order.
struct LiveEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case segment, capture, marker
    }

    var seq: Int
    var type: Kind
    /// segment: "me" or "them"
    var speaker: String?
    /// segment: session-clock span
    var start_ms: Int?
    var end_ms: Int?
    var text: String?
    /// capture and marker: when, on the session clock
    var ms: Int?
    /// capture: its number, files, and how it was taken
    var index: Int?
    var file: String?
    var clean_file: String?
    var annotated: Bool?
    var source: String?
    /// marker: "live_started" or "live_stopped"
    var event: String?

    /// Where this line sits on the clock, for ordering a mixed list.
    var timeMs: Int { start_ms ?? ms ?? 0 }

    static func segment(seq: Int, _ s: LiveSegment) -> LiveEvent {
        LiveEvent(
            seq: seq, type: .segment, speaker: s.speaker, start_ms: s.startMs, end_ms: s.endMs,
            text: s.text)
    }

    static func capture(seq: Int, _ c: CaptureEntry) -> LiveEvent {
        LiveEvent(
            seq: seq, type: .capture, ms: c.ms, index: c.index, file: c.file,
            clean_file: c.clean_file, annotated: c.annotated, source: c.source)
    }

    static func marker(seq: Int, _ event: String, ms: Int) -> LiveEvent {
        LiveEvent(seq: seq, type: .marker, ms: ms, event: event)
    }
}

/// Reads a live log. Shared by the writer (to carry on after a pause) and the
/// connector.
enum LiveLog {
    /// Every complete line. A line still being written has no newline yet and
    /// is left for next time.
    static func events(at url: URL) -> [LiveEvent] {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8)
        else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if !text.hasSuffix("\n"), !lines.isEmpty { lines.removeLast() }
        let decoder = JSONDecoder()
        return lines.compactMap { try? decoder.decode(LiveEvent.self, from: Data($0.utf8)) }
    }
}

/// What `live.json` in the recordings root says while a live feed is running:
/// which session folder it is writing, and that the app is still alive.
struct LivePointer: Codable, Equatable, Sendable {
    var version = 1
    var session: String
    var started: String
    var updated: String
    var pid: Int32
    /// Which feed wrote it. A feed that finishes late must not remove the
    /// pointer of the one that replaced it, even in the same folder.
    var feed: String?
    /// The recording's clock when this was written, so "the last 60 seconds"
    /// means the call's last minute even after a long silence.
    var nowMs: Int?

    static let fileName = "live.json"
    /// A pointer not refreshed for this long belongs to an app that is gone.
    static let staleAfter: TimeInterval = 20
}

/// How live lines read to a person or an agent. Shared by `live.md` and the
/// connector, so both show the same thing.
enum LiveRender {
    static func clock(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// One line per event. Markers read as notes; captures name their file.
    static func line(_ event: LiveEvent) -> String {
        switch event.type {
        case .segment:
            return "[\(clock(event.start_ms ?? 0))] \(event.speaker ?? "?"): \(event.text ?? "")"
        case .capture:
            let how = event.source == "click" ? "clicked" : event.source == "voice" ? "voice" : ""
            let marks = event.annotated == true ? ", annotated" : ""
            let detail = [how, marks.isEmpty ? "" : "annotated"].filter { !$0.isEmpty }
                .joined(separator: ", ")
            return "[\(clock(event.ms ?? 0))] screenshot \(event.index ?? 0)"
                + (detail.isEmpty ? "" : " (\(detail))") + " → \(event.file ?? "")"
        case .marker:
            return "[\(clock(event.ms ?? 0))] — \(event.event == "live_started" ? "live transcript started" : "live transcript ended")"
        }
    }

    /// Events oldest first by clock time (ties keep write order).
    static func sorted(_ events: [LiveEvent]) -> [LiveEvent] {
        events.sorted { ($0.timeMs, $0.seq) < ($1.timeMs, $1.seq) }
    }

    /// The readable file: header, every line in clock order, screenshots
    /// embedded as images, and what is being said right now at the end.
    static func markdown(
        title: String, events: [LiveEvent], partial: [String: String] = [:], ended: Bool
    ) -> String {
        var lines = [
            "# \(title) · live",
            "",
            ended
                ? "Live transcript, ended. A draft; the final transcript.md replaces it."
                : "Live transcript, still recording. A draft: lines are final once written, the last line may still change.",
            "",
        ]
        for event in sorted(events) {
            switch event.type {
            case .segment:
                lines.append("**[\(clock(event.start_ms ?? 0))] \(event.speaker ?? "?"):** \(event.text ?? "")")
            case .capture:
                let marked = event.annotated == true ? " · annotated" : ""
                lines.append(
                    "![capture \(event.index ?? 0) · \(clock(event.ms ?? 0))\(marked)](\(event.file ?? ""))")
                if event.annotated == true, let clean = event.clean_file {
                    lines.append("")
                    lines.append("*Same frame without marks: \(clean)*")
                }
            case .marker:
                lines.append("*\(line(event))*")
            }
            lines.append("")
        }
        for speaker in ["me", "them"] {
            if let text = partial[speaker], !text.isEmpty {
                lines.append("*[now] \(speaker): \(text)*")
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}
