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
        // Words that already match at the start need no table: the comparison then costs only the changed tail.
        var same = 0
        while same < settled.count, same < latest.count, Self.key(settled[same]) == Self.key(latest[same]) { same += 1 }
        guard same < settled.count else { return (settled, settled.count) }
        let runs = TranscriptDiff.differences(
            settled[same...].joined(separator: " "), latest[same...].joined(separator: " "), key: Self.key)
        var shift = 0
        for (index, run) in runs.enumerated() {
            let left = (run.leftWords.lowerBound + same)..<(run.leftWords.upperBound + same)
            let right = (run.rightWords.lowerBound + same)..<(run.rightWords.upperBound + same)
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
