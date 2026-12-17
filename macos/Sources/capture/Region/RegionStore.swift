import Foundation

/// The chosen capture region, remembered across daemon restarts in
/// ~/.config/capture/region.json (separate from config.json, which is
/// hand-edited and never written by capture).
enum RegionStore {
    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/capture/region.json")

    static func load() -> CaptureRegion? {
        guard let data = try? Data(contentsOf: path) else { return nil }
        return try? JSONDecoder().decode(CaptureRegion.self, from: data)
    }

    static func save(_ region: CaptureRegion?) {
        guard let region else {
            try? FileManager.default.removeItem(at: path)
            return
        }
        try? FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(region).write(to: path, options: .atomic)
    }
}
