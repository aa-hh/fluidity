import Foundation

/// Holds the live preview's earlier words still while the speech model keeps revising them. A model that
/// re-transcribes the whole recording on every pass can change any earlier word, comma or capital, which
/// makes the shown text reflow. A word settles once two previews in a row agree on it and on every word
/// before it; after that a revision only changes it where lining the two texts up is uncertain, and only the
/// words after the settled ones follow the newest preview. New words still show the moment they are heard.
/// Display only: the paste uses the final pass.
public struct SettledPreview: Sendable {
    /// A change to settled words counts as lined up for sure when at least this many matched settled words
    /// follow it. Nearer the end, a common word such as "the" can match a later one by mistake.
    static let anchor = 3
    /// How many of the last settled words get a full comparison table; the rest are walked word by word.
    static let window = 64

    private var settled: [String] = []
    private var previous: [String] = []

    public init() {}

    /// The text to show for `text`, the newest preview of everything heard so far.
    public mutating func next(_ text: String) -> String {
        let latest = TranscriptDiff.words(text)
        var agree = 0
        while agree < latest.count, agree < self.previous.count, latest[agree] == self.previous[agree] { agree += 1 }
        self.previous = latest
        var (kept, start) = Self.line(self.settled, up: latest)
        if agree > start {
            kept += latest[start..<agree]
            start = agree
        }
        self.settled = kept
        return (kept + latest[min(start, latest.count)...]).joined(separator: " ")
    }

    /// Lines `settled` up with `latest`, matching words while ignoring case and punctuation. Returns the
    /// settled words kept and the index in `latest` where the words after them start. Settled words win a
    /// change with `anchor` matched settled words after it, and a one-for-one swap of the last settled words.
    /// Where the number of words changes without that anchor, they give way from that point, so the bubble
    /// never drops or repeats a word the model added inside them.
    static func line(_ settled: [String], up latest: [String]) -> (kept: [String], start: Int) {
        // Far from the end settled words always win, so they are walked word by word, stepping over a word one
        // side has and the other lacks; only the last `window` get a comparison table.
        var i = 0, j = 0
        walk: while i < settled.count - Self.window, j < latest.count {
            if Self.key(settled[i]) == Self.key(latest[j]) {
                i += 1
                j += 1
                continue
            }
            for (a, b) in [(0, 1), (1, 0), (1, 1), (0, 2), (2, 0), (2, 2)]
            where i + a + 1 < settled.count && j + b + 1 < latest.count
                && Self.key(settled[i + a]) == Self.key(latest[j + b])
                && Self.key(settled[i + a + 1]) == Self.key(latest[j + b + 1])
            {
                i += a
                j += b
                continue walk
            }
            break
        }
        guard i < settled.count else { return (settled, j) }
        let runs = TranscriptDiff.differences(
            settled[i...].joined(separator: " "), latest[j...].joined(separator: " "), key: Self.key)
        var shift = j - i
        for (index, run) in runs.enumerated() {
            let left = (run.leftWords.lowerBound + i)..<(run.leftWords.upperBound + i)
            let right = (run.rightWords.lowerBound + j)..<(run.rightWords.upperBound + j)
            // A run that starts after the last settled word is new speech.
            guard left.lowerBound < settled.count else { break }
            let laterChanged = runs[(index + 1)...].reduce(0) { $0 + $1.leftWords.count }
            let anchored = settled.count - left.upperBound - laterChanged >= Self.anchor
            if !anchored, !right.isEmpty, right.count != left.count {
                return (Array(settled[..<left.lowerBound]), right.lowerBound)
            }
            if !anchored, !left.isEmpty, left.upperBound == settled.count {
                return (settled, right.lowerBound + min(left.count, right.count))
            }
            shift += right.count - left.count
        }
        return (settled, settled.count + shift)
    }

    private static func key(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }
}
