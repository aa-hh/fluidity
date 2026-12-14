import Foundation

/// Holds the live preview's earlier words still while the speech model keeps revising them. A model that
/// re-transcribes the whole recording on every pass can change any earlier word, comma or capital, which
/// makes the shown text reflow. A word settles once two previews in a row agree on it and on every word
/// before it; after that no preview changes it, and only the words after the settled ones follow the newest
/// preview. New words still show the moment they are heard. Display only: the paste uses the final pass.
public struct SettledPreview: Sendable {
    private var settled: [String] = []
    private var previous: [String] = []

    public init() {}

    /// The text to show for `text`, the newest preview of everything heard so far.
    public mutating func next(_ text: String) -> String {
        let latest = TranscriptDiff.words(text)
        var agree = 0
        while agree < latest.count, agree < self.previous.count, latest[agree] == self.previous[agree] { agree += 1 }
        self.previous = latest
        if agree > 0 { self.settled = Self.settled(self.settled, then: Array(latest[..<agree])) }
        return Self.settled(self.settled, then: latest).joined(separator: " ")
    }

    /// `settled`, then the words of `latest` that come after it. Words are matched ignoring case and
    /// punctuation; where `latest` replaces settled words, the settled ones win.
    static func settled(_ settled: [String], then latest: [String]) -> [String] {
        guard !settled.isEmpty else { return latest }
        var shift = 0
        var after: Int?
        for difference in TranscriptDiff.differences(
            settled.joined(separator: " "), latest.joined(separator: " "), key: Self.key)
        {
            let left = difference.leftWords, right = difference.rightWords
            if left.upperBound < settled.count {
                shift += right.count - left.count
            } else if left.upperBound == settled.count, !left.isEmpty {
                // The last settled words differ: as many of latest's words replace them, the rest are new.
                after = right.lowerBound + min(left.count, right.count)
            }
        }
        let start = min(latest.count, max(0, after ?? settled.count + shift))
        return settled + latest[start...]
    }

    private static func key(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" })
    }
}
