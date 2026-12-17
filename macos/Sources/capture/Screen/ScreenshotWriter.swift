import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes screenshots into a session folder as `shots/0001.png`,
/// `shots/0002.png`, … beside `transcript.md`. A shot with pen marks also
/// keeps its unmarked frame as `shots/0003-clean.png`.
enum ScreenshotWriter {
    enum WriteError: Error, CustomStringConvertible {
        case encodeFailed(URL)

        var description: String {
            switch self {
            case .encodeFailed(let url): return "couldn't encode \(url.lastPathComponent)"
            }
        }
    }

    struct Written: Equatable {
        /// What the transcript embeds, relative to the session folder.
        let relativePath: String
        /// The unmarked frame, when `clean` was passed.
        let cleanRelativePath: String?
        let index: Int
    }

    static let folderName = "shots"

    /// Save `image` as the next numbered PNG, and `clean` beside it as
    /// `NNNN-clean.png`. The index continues from the highest one already on
    /// disk, so a restarted daemon never overwrites. Callers serialize
    /// writes (`ShotSaver`), which is what keeps two shots from sharing an
    /// index.
    static func write(
        _ image: CGImage, clean: CGImage? = nil, into sessionDir: URL
    ) throws -> Written {
        let dir = sessionDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let index = nextIndex(in: dir)
        let name = fileName(index)
        try writePNG(image, to: dir.appendingPathComponent(name))

        var cleanPath: String?
        if let clean {
            let cleanName = cleanFileName(index)
            try writePNG(clean, to: dir.appendingPathComponent(cleanName))
            cleanPath = "\(folderName)/\(cleanName)"
        }
        return Written(
            relativePath: "\(folderName)/\(name)", cleanRelativePath: cleanPath, index: index)
    }

    static func fileName(_ index: Int) -> String {
        String(format: "%04d.png", index)
    }

    static func cleanFileName(_ index: Int) -> String {
        String(format: "%04d-clean.png", index)
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw WriteError.encodeFailed(url) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw WriteError.encodeFailed(url) }
    }

    /// Only `NNNN.png` counts: `NNNN-clean.png` is not an integer name, so
    /// it never moves the index.
    private static func nextIndex(in dir: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let highest =
            names.compactMap { name -> Int? in
                guard name.hasSuffix(".png") else { return nil }
                return Int(name.dropLast(4))
            }.max() ?? 0
        return highest + 1
    }
}
