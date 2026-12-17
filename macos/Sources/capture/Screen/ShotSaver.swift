import CoreGraphics
import Foundation

/// How a screenshot was asked for. Recorded in captures.json.
enum CaptureSource: String, Sendable {
    /// The spoken keyword.
    case voice
    /// The camera button in the indicator, or the menu item.
    case click
}

/// A frame crossing into the saver. A `CGImage` is immutable once made, so
/// sharing it between actors is safe.
struct ShotImage: @unchecked Sendable {
    let image: CGImage
}

/// Saves one recording's screenshots. An actor, so PNG encoding stays off the
/// main thread and two shots asked for at once (a click during a spoken
/// keyword) are written one after another with their own index.
actor ShotSaver {
    private let dir: URL

    init(dir: URL) {
        self.dir = dir
    }

    /// Paint `strokes` over `frame` when there are any, write the numbered
    /// PNG (the frame itself goes beside it as `-clean`), and log it in
    /// captures.json. `regionSize` is the captured region in points.
    func save(
        frame: ShotImage, strokes: [Stroke], regionSize: CGSize, ms: Int, source: CaptureSource
    ) throws -> CaptureEntry {
        var marked: CGImage?
        if !strokes.isEmpty {
            marked = AnnotationRenderer.render(strokes, onto: frame.image, regionSize: regionSize)
            if marked == nil {
                FileHandle.standardError.write(
                    Data("capture: couldn't draw the marks; saving the plain frame\n".utf8))
            }
        }
        let written = try ScreenshotWriter.write(
            marked ?? frame.image, clean: marked == nil ? nil : frame.image, into: dir)
        let entry = CaptureEntry(
            index: written.index, ms: ms, file: written.relativePath, source: source.rawValue,
            annotated: marked == nil ? nil : true, clean_file: written.cleanRelativePath)
        try CaptureLog.append(entry, to: dir)
        return entry
    }
}
