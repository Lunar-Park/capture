import Foundation

/// Turns the overlapping windows a recognizer reports into finished lines for
/// one speaker. Pure: no model, no audio, so the stitching rules are unit
/// tested with plain word lists.
///
/// The recognizer re-reads the last several seconds every couple of seconds,
/// so the same speech arrives again and again with slightly drifting times,
/// and the newest words are the least certain (the audio is cut off just
/// after them). Three rules follow from that:
///
/// 1. A word is **new** only if it starts at or after the end of everything
///    already committed (give or take `driftMs`: recognition times sit on an
///    80 ms grid that moves between windows), and is not the last few
///    committed words read again a frame later. Re-heard words fall behind.
/// 2. A new word is **committed** once it ends `holdbackMs` before the window's
///    right edge, or once the window shows `silenceCommitMs` of quiet after
///    the last word (the speaker finished, so nothing more is coming).
///    Committed words never change.
/// 3. Words not yet committed are the **tail**: shown as what is being said
///    now, replaced by the next window's reading.
///
/// Committed words gather into a line, closed by sentence-ending punctuation,
/// a pause of `gapMs`, the end of the utterance, or `maxWords`.
struct LiveAssembler {
    let speaker: String
    var holdbackMs = 3000
    var silenceCommitMs = 1200
    var gapMs = 1000
    var maxWords = 45
    /// How far a re-read word's time may drift and still be the same word.
    var driftMs = 100

    /// End of the latest committed word; nil before any.
    private(set) var committedEndMs: Int?
    /// The last few committed words, to recognize one of them read again.
    private var recent: [LiveWord] = []
    /// Committed words not yet closed into a line.
    private var open: [LiveWord] = []
    /// Uncommitted words from the latest window.
    private(set) var tail: [LiveWord] = []

    init(speaker: String) {
        self.speaker = speaker
    }

    /// What is being said right now: the open line plus the tail.
    var partialText: String {
        (open + tail).map(\.text).joined(separator: " ")
    }

    /// Take one window's words; `windowEndMs` is the clock time of its last
    /// sample. Returns the lines this window finished.
    mutating func ingest(_ words: [LiveWord], windowEndMs: Int) -> [LiveSegment] {
        let fresh = words.filter(isNew).sorted { $0.startMs < $1.startMs }
        let lastEnd = fresh.last?.endMs ?? open.last?.endMs
        let utteranceEnded = lastEnd.map { windowEndMs - $0 >= silenceCommitMs } ?? false
        let horizon = windowEndMs - holdbackMs

        var out: [LiveSegment] = []
        var undecided: [LiveWord] = []
        var committing = true
        for word in fresh {
            // Commit in order: once one word has to wait, so does everything after it.
            if committing, utteranceEnded || word.endMs <= horizon {
                commit(word, into: &out)
            } else {
                committing = false
                undecided.append(word)
            }
        }
        tail = undecided
        if utteranceEnded, tail.isEmpty { closeLine(into: &out) }
        return out
    }

    /// The recording ended: everything held back becomes final.
    mutating func flush() -> [LiveSegment] {
        var out: [LiveSegment] = []
        for word in tail { commit(word, into: &out) }
        tail = []
        closeLine(into: &out)
        return out
    }

    // MARK: -

    private func isNew(_ word: LiveWord) -> Bool {
        if let end = committedEndMs, word.startMs < end - driftMs { return false }
        // A one-frame word that was the last one committed can come back a
        // frame later, starting just past the boundary: same word, same place.
        return !recent.contains {
            Self.sameWord($0.text, word.text) && abs($0.startMs - word.startMs) <= driftMs + 20
        }
    }

    private mutating func commit(_ word: LiveWord, into out: inout [LiveSegment]) {
        if let last = open.last, word.startMs - last.endMs > gapMs { closeLine(into: &out) }
        open.append(word)
        committedEndMs = max(committedEndMs ?? word.endMs, word.endMs)
        recent.append(word)
        if recent.count > 4 { recent.removeFirst() }
        if Self.endsSentence(word.text) || open.count >= maxWords { closeLine(into: &out) }
    }

    private static func sameWord(_ a: String, _ b: String) -> Bool {
        func key(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: .punctuationCharacters)
        }
        return key(a) == key(b)
    }

    private mutating func closeLine(into out: inout [LiveSegment]) {
        guard let first = open.first, let last = open.last else { return }
        out.append(
            LiveSegment(
                speaker: speaker, startMs: first.startMs, endMs: last.endMs,
                text: open.map(\.text).joined(separator: " ")))
        open = []
    }

    private static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"')”’"))
        return trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!")
    }
}
