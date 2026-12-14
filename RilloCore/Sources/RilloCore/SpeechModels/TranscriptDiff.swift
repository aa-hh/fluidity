import Foundation

/// The words two transcripts of one recording disagree on, found by a word-level longest common subsequence.
public enum TranscriptDiff {
    /// One run of words that differ: what the left transcript says there and what the right one says.
    /// Either side is empty when the other inserted words. The ranges index each transcript's words,
    /// split on whitespace, so a view can mark them in the full text.
    public struct Difference: Equatable, Sendable {
        public var left: String
        public var right: String
        public var leftWords: Range<Int>
        public var rightWords: Range<Int>

        public init(left: String, right: String, leftWords: Range<Int>, rightWords: Range<Int>) {
            self.left = left
            self.right = right
            self.leftWords = leftWords
            self.rightWords = rightWords
        }
    }

    /// One step from `left`'s words to `right`'s: a word both have, one only `left` has, or one only `right`
    /// has. `trailing` marks a word only `right` has that comes after every word the two share.
    public enum Step: Equatable, Sendable {
        case keep(Int, Int)
        case drop(Int)
        case insert(Int, trailing: Bool)
    }

    /// The steps from `left` to `right`, matching words whose `key`s are equal. Words that already match at
    /// the start are stepped over before the comparison table is built, so a long text costs only its tail.
    public static func steps(_ left: [String], _ right: [String], key: (String) -> String = { $0 }) -> [Step] {
        var same = 0
        while same < left.count, same < right.count, key(left[same]) == key(right[same]) { same += 1 }
        var steps = (0..<same).map { Step.keep($0, $0) }
        var i = same, j = same
        let runs = differences(
            left[same...].joined(separator: " "), right[same...].joined(separator: " "), key: key)
        for run in runs {
            let lower = run.leftWords.lowerBound + same
            while i < lower {
                steps.append(.keep(i, j))
                i += 1
                j += 1
            }
            let trailing = run.leftWords.upperBound + same == left.count && run.rightWords.upperBound + same == right.count
            steps += run.leftWords.map { .drop($0 + same) }
            steps += run.rightWords.map { .insert($0 + same, trailing: trailing) }
            i = run.leftWords.upperBound + same
            j = run.rightWords.upperBound + same
        }
        while i < left.count, j < right.count {
            steps.append(.keep(i, j))
            i += 1
            j += 1
        }
        return steps
    }

    public static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Words count as matching when their `key`s are equal; the History page ignores case and punctuation.
    public static func differences(_ left: String, _ right: String, key: (String) -> String = { $0 }) -> [Difference] {
        let a = words(left), b = words(right)
        let keyA = a.map(key), keyB = b.map(key)
        // lengths[i][j] = longest common subsequence of a[i...] and b[j...].
        var lengths = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i][j] = keyA[i] == keyB[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var result: [Difference] = []
        var i = 0, j = 0, start = (left: 0, right: 0)
        func closeRun() {
            guard i > start.left || j > start.right else { return }
            result.append(Difference(
                left: a[start.left..<i].joined(separator: " "), right: b[start.right..<j].joined(separator: " "),
                leftWords: start.left..<i, rightWords: start.right..<j))
        }
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, keyA[i] == keyB[j] {
                closeRun()
                i += 1
                j += 1
                start = (i, j)
            } else if j == b.count || (i < a.count && lengths[i + 1][j] >= lengths[i][j + 1]) {
                i += 1
            } else {
                j += 1
            }
        }
        closeRun()
        return result
    }
}
