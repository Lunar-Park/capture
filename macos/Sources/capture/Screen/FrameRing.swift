import Foundation

/// A short rolling history of timestamped items, newest last. Timestamps are
/// session-clock milliseconds. Pure, so lookup and pruning are unit-tested
/// without a screen stream.
struct FrameRing<Item> {
    private(set) var entries: [(ms: Int, item: Item)] = []
    let windowMs: Int

    init(windowMs: Int) {
        self.windowMs = windowMs
    }

    mutating func append(_ item: Item, atMs ms: Int) {
        entries.append((ms, item))
        let cutoff = ms - windowMs
        if let firstKept = entries.firstIndex(where: { $0.ms >= cutoff }), firstKept > 0 {
            entries.removeFirst(firstKept)
        }
    }

    /// The item closest in time to `ms`, or nil if the ring is empty.
    func nearest(toMs ms: Int) -> Item? {
        entries.min { abs($0.ms - ms) < abs($1.ms - ms) }?.item
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}
