import RilloCore
import Testing

struct SettledPreviewTests {
    @Test func aSettledWordIgnoresLaterRevisions() {
        // Dropping the agreement check, so every preview is shown as it comes, turns this red.
        var preview = SettledPreview()
        _ = preview.next("so there's a")
        #expect(preview.next("so there's a comma") == "so there's a comma")
        #expect(preview.next("So, there's not a comma") == "so there's a comma")
    }

    @Test func wordsNotYetSettledFollowTheNewestPreview() {
        // Settling words before two previews agree on them turns this red.
        var preview = SettledPreview()
        #expect(preview.next("I like") == "I like")
        #expect(preview.next("I lack the") == "I lack the")
    }

    @Test func aRevisedSettledWordKeepsItsPlaceAndNewWordsFollowIt() {
        // Lining settled words up with the newest preview by position, not by what they say, turns this red.
        var preview = SettledPreview()
        _ = preview.next("move it to Friday")
        _ = preview.next("move it to Friday")
        #expect(preview.next("move it to Thursday at three") == "move it to Friday at three")
        #expect(preview.next("move it to") == "move it to Friday")
    }
}
