import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The words about a removal, in the sheet before it and on the sign-in page
/// after it. Android says the same.
struct RemovedPhoneWordsTests {
    private typealias Words = RemovedPhonePresentation

    // MARK: The sheet

    @Test func nothingToLoseSaysNothing() {
        #expect(Words.lostLines(AccountLosses()).isEmpty)
        #expect(Words.onTheWayLine(AccountLosses()) == nil)
        #expect(AccountLosses().counts == AccountLossCounts())
    }

    @Test func eachThingHasALineOfItsOwn() {
        let losses = AccountLosses(lost: [
            .post(text: "Lunch is at noon"),
            .message(to: "Moss", text: "The bridge is closed", files: 1),
            .message(to: "Moss", text: " ", files: 2),
            .message(to: nil, text: "", files: 1),
            .draft(to: "Juniper", text: "Please book\nthe hall", files: 0),
            .roomDraft(text: "I can bring", files: 0),
            .notes(to: "Juniper", count: 3), .notes(to: nil, count: 1),
            .answer, .voiceMessages(1),
        ])
        #expect(Words.lostTitle == "Lost if you remove this phone")
        #expect(Words.lostLines(losses) == [
            "To a room: Lunch is at noon",
            "To Moss: The bridge is closed",
            "To Moss: 2 files",
            "To a Fonso: 1 file",
            "To Juniper: Please book the hall",
            "To a room: I can bring",
            "To Juniper: 3 notes not sent", "To a Fonso: 1 note not sent",
            "An answer you had begun",
            "1 voice message that isn't text yet",
        ])
        #expect(Words.lostLines(AccountLosses(lost: [.voiceMessages(2)])) == ["2 voice messages that aren't text yet"])
        #expect(losses.counts == AccountLossCounts(messages: 4, drafts: 2, answers: 1, notes: 4, voiceMessages: 1))
    }

    @Test func everythingIsListedHoweverMuchItIs() {
        let losses = AccountLosses(lost: (1...40).map { .message(to: "Moss", text: "Message \($0)", files: 0) })
        #expect(Words.lostLines(losses).count == 40)
        #expect(Words.lostLines(losses).last == "To Moss: Message 40")
    }

    /// A name can carry Unicode marks that turn the writing direction of what follows it.
    @Test func aNameCannotTurnTheLineAround() {
        let losses = AccountLosses(lost: [.message(to: "\u{202E}Moss\u{2066}", text: "\u{202E}Hello", files: 0),
                                          .message(to: "\u{202E}\u{2069}", text: "Hi", files: 0)],
                                   onTheWay: [.message(to: "\u{202E}Moss")])
        #expect(Words.lostLines(losses) == ["To Moss: Hello", "To a Fonso: Hi"])
        #expect(Words.onTheWayLine(losses)?.hasSuffix("a message to Moss") == true)
    }

    @Test func whatIsOnItsWayIsNamedOnceWithItsNumber() {
        let start = "Still on the way. This phone won't hear what comes of it: "
        #expect(Words.onTheWayLine(AccountLosses(onTheWay: [.approval])) == start + "your answer to an approval")
        #expect(Words.onTheWayLine(AccountLosses(onTheWay: [.answer, .approval, .approval]))
            == start + "your answers to 2 approvals, your answer to an ask")
        #expect(Words.onTheWayLine(AccountLosses(onTheWay: [
            .somethingElse, .creatingRoom, .notes(to: "Juniper", count: 3), .creatingRoom, .post, .message(to: "Moss"), .question,
        ])) == start + "a message to Moss, a post to a room, your question about an ask, 3 notes to Juniper, creating a room (2), "
            + "something else you asked for")
    }

    @Test func everyThingOnItsWayHasItsName() {
        let names: [(ThingOnTheWay, String)] = [
            (.parking, "parking an ask"), (.dismissal, "dismissing an ask"), (.stoppingReply, "stopping a reply"),
            (.doNotDisturb(on: true), "turning on Do not disturb"), (.doNotDisturb(on: false), "turning off Do not disturb"),
            (.invitingToRoom, "inviting a Fonso to a room"), (.removingFromRoom, "removing a Fonso from a room"),
            (.leavingRoom, "leaving a room"), (.endingRoom, "ending a room"), (.agreeingToPost, "agreeing to a post"),
            (.unmutingNotices, "unmuting notices"), (.command, "running a command"), (.permission, "changing a permission"),
            (.savedReset, "using a saved reset of a subscription"), (.plan, "handing a plan to a Fonso"),
            (.harnessMove, "moving a Fonso to another harness"),
            (.stoppingHarnessMove, "stopping a Fonso's move to another harness"),
        ]
        for (thing, name) in names {
            #expect(Words.onTheWayLine(AccountLosses(onTheWay: [thing]))?.hasSuffix(": \(name)") == true, "\(name)")
        }
    }

    @Test func aCallIsNamedByItsOperation() {
        #expect(ThingOnTheWay(.consentAnswer) == .approval)
        #expect(ThingOnTheWay(.askPersistAnswer) == .answer)
        #expect(ThingOnTheWay(.dndClear) == .doNotDisturb(on: false))
        #expect(ThingOnTheWay(.agentHire) == .somethingElse)
        #expect(ThingOnTheWay(.askGet) == nil, "a read changes nothing")
        #expect(ThingOnTheWay(.presenceReport) == nil, "the app sends it by itself")
        #expect(ThingOnTheWay(.sessionEnqueueUserMessage) == nil, "the outbox knows its messages")
    }

    // MARK: The sign-in page

    private func card(_ reason: AccountDeletionGate.Reason = .removedHere, _ losses: AccountLossCounts = .init()) -> String {
        Words.card(.init(reason: reason, losses: losses))
    }

    @Test func theCardSaysWhoRemovedThePhone() {
        #expect(card() == "This phone was removed from your account.")
        #expect(card(.removedElsewhere) == "This phone was removed from your account on another device.")
        #expect(card(.newPhone) == "This is a new phone. Sign in and pair it with each computer again.")
    }

    @Test func theCardCountsWhatIsLostWithoutTheZeros() {
        #expect(card(.removedHere, .init(messages: 2, answers: 1))
            == "This phone was removed from your account. Not sent, and now lost: 2 messages and 1 half-written answer.")
        #expect(card(.removedElsewhere, .init(messages: 2))
            == "This phone was removed from your account on another device. Not sent, and now lost: 2 messages.")
        #expect(card(.removedHere, .init(messages: 2, drafts: 1, notes: 3)).hasSuffix(
            "Not sent, and now lost: 2 messages, 1 half-written message and 3 notes."))
        #expect(card(.removedHere, .init(messages: 1, drafts: 2, answers: 2, notes: 1, voiceMessages: 1)).hasSuffix(
            "Not sent, and now lost: 1 message, 2 half-written messages, 2 half-written answers, 1 note and 1 voice message."))
    }

    @Test func theCardSaysWhatIsNotKnown() {
        #expect(card(.removedHere, .init(onTheWay: 1))
            == "This phone was removed from your account. It isn't known whether 1 other thing you asked for was done.")
        #expect(card(.removedHere, .init(voiceMessages: 2, onTheWay: 2)).hasSuffix(
            "lost: 2 voice messages. It isn't known whether 2 other things you asked for were done."))
    }
}
