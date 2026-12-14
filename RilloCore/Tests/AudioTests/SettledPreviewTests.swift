import RilloCore
import Testing

struct SettledPreviewTests {
    @Test func aSettledWordKeepsItsTextThroughASwapOrNewPunctuation() {
        // Dropping the agreement check, so every preview is shown as it comes, turns this red.
        var preview = SettledPreview()
        _ = preview.next("I like the idea")
        _ = preview.next("I like the idea")
        #expect(preview.next("I lack the idea, so") == "I like the idea so")
    }

    @Test func wordsNotYetSettledFollowTheNewestPreview() {
        // Settling words before two previews agree on them turns this red.
        var preview = SettledPreview()
        #expect(preview.next("I like") == "I like")
        #expect(preview.next("I lack the") == "I lack the")
    }

    @Test func aWordAddedFarInsideTheSettledTextIsHeldBack() {
        // Giving way to every added word, however many matched settled words follow it, turns this red.
        var preview = SettledPreview()
        _ = preview.next("we should move the meeting")
        _ = preview.next("we should move the meeting")
        #expect(preview.next("we really should move the meeting to") == "we should move the meeting to")
    }

    @Test func wordsAddedNearTheEndOfTheSettledTextAreNeverDropped() {
        // Trusting a match with no settled words after it, so "the" lines up with a later "the", turns this red.
        var preview = SettledPreview()
        _ = preview.next("I went to the")
        _ = preview.next("I went to the")
        #expect(preview.next("I went to a store the other day") == "I went to a store the other day")
    }

    @Test func aChangeInWordCountAtTheEndGivesWay() {
        // Keeping the last settled words when the model rewrites them as more words turns this red.
        var preview = SettledPreview()
        _ = preview.next("it's Friday")
        _ = preview.next("it's Friday")
        #expect(preview.next("it is Thursday at three") == "it is Thursday at three")
    }
}
