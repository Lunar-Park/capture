import Foundation

/// One recognized word with its time in seconds, relative to the start of the
/// audio window it was recognized in.
struct TimedWord: Sendable, Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

/// The trigger word was heard, `ms` into the recording session.
struct KeywordHit: Sendable, Equatable {
    let word: String
    let ms: Int
}

/// Finds the trigger word in successive, overlapping recognition windows and
/// reports each spoken instance once. Pure: no model, no audio, so matching
/// and dedupe are unit-tested with plain word lists.
///
/// The same utterance shows up in several windows with slightly different
/// timestamps, so a hit within `dedupeMs` of the previous one is the same
/// utterance; `cooldownMs` additionally suppresses deliberate repeats (saying
/// the word twice in a sentence should not produce two screenshots).
struct KeywordMatcher {
    let keyword: String
    let cooldownMs: Int
    let dedupeMs: Int
    /// Every accepted hit, oldest first. A new hit is compared against all of
    /// them, not only the most recent: two utterances inside one window would
    /// otherwise move the baseline under the first one and let it fire again
    /// when the next window re-hears it.
    private var hits: [Int] = []

    init(keyword: String = "capture", cooldownMs: Int = 3000, dedupeMs: Int = 1500) {
        self.keyword = Self.normalize(keyword)
        self.cooldownMs = cooldownMs
        self.dedupeMs = dedupeMs
    }

    /// Lowercased, with surrounding punctuation stripped ("Capture." → "capture").
    static func normalize(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// New hits in a window whose first sample sits at `windowStartMs` on the
    /// session clock. Whole-word matches only: "recapture" does not fire.
    mutating func ingest(_ words: [TimedWord], windowStartMs: Int) -> [KeywordHit] {
        var newHits: [KeywordHit] = []
        for word in words.sorted(by: { $0.start < $1.start })
        where Self.normalize(word.text) == keyword {
            let ms = windowStartMs + Int(word.start * 1000)
            if isRepeat(of: ms) { continue }
            hits.append(ms)
            newHits.append(KeywordHit(word: keyword, ms: ms))
        }
        prune()
        return newHits
    }

    /// A hit repeats an utterance already recorded when it lands within
    /// `dedupeMs` of one of them — the same word re-heard in a later
    /// overlapping window, with a timestamp that drifted either way. It is a
    /// deliberate repeat when it lands within `cooldownMs` of the last
    /// accepted hit.
    private func isRepeat(of ms: Int) -> Bool {
        if hits.contains(where: { abs(ms - $0) < dedupeMs }) { return true }
        if let last = hits.last, ms - last < cooldownMs { return true }
        return false
    }

    /// Hits older than the cooldown can no longer dedupe or suppress anything.
    private mutating func prune() {
        guard let newest = hits.last else { return }
        hits.removeAll { $0 < newest - (cooldownMs + dedupeMs) }
    }
}
