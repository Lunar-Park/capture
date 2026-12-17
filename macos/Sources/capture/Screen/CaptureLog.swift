import Foundation

/// The screenshots taken during one session, written beside transcript.md as
/// captures.json so the transcript can place each image at the moment it was
/// asked for, including when transcription runs later.
struct CaptureEntry: Codable, Equatable {
    let index: Int
    let ms: Int
    let file: String
    /// How the shot was asked for: "voice" (the spoken keyword) or "click"
    /// (the camera button or menu item). Absent in older recordings.
    let source: String?
    /// True when `file` has pen marks drawn on it. Absent means no marks.
    let annotated: Bool?
    /// The same frame without the marks. Saved only when `annotated`, so
    /// text under a highlighter stays readable for whoever reads the folder.
    let clean_file: String?

    init(
        index: Int, ms: Int, file: String, source: String? = nil, annotated: Bool? = nil,
        clean_file: String? = nil
    ) {
        self.index = index
        self.ms = ms
        self.file = file
        self.source = source
        self.annotated = annotated
        self.clean_file = clean_file
    }

    var isAnnotated: Bool { annotated == true }
}

enum CaptureLog {
    static let fileName = "captures.json"

    static func load(from dir: URL) -> [CaptureEntry] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
            let entries = try? JSONDecoder().decode([CaptureEntry].self, from: data)
        else { return [] }
        return entries
    }

    /// Append one entry. Rewrites the whole (small) file atomically so a
    /// crash mid-session leaves a valid log.
    static func append(_ entry: CaptureEntry, to dir: URL) throws {
        var entries = load(from: dir)
        entries.append(entry)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(
            to: dir.appendingPathComponent(fileName), options: .atomic)
    }
}
