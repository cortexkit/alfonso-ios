import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ApprovalStandingOwnerTests {
    @Test func askAgainPutsTheSameKeyBackOnceAndTheCardGoesWhenItWaits() async throws {
        let owner = ApprovalStandingOwner()
        let refused = try ApprovalStandingSamples.reply("not_listed")
        let waits = try ApprovalStandingSamples.reply("waits")
        let fingerprint = try ApprovalStandingSamples.fingerprint()
        var asked: [String] = []
        var reads = 0
        var registration: CheckedContinuation<ApprovalStanding.End, Never>?
        owner.use(.init(session: { 1 }, call: { method, params, session, mayLeave in
            #expect(method == .approvalKeyStanding)
            #expect(params.isEmpty && session == 1 && mayLeave())
            reads += 1
            return reads == 1 ? refused : waits
        }, register: { key, session, mayLeave in
            #expect(session == 1 && mayLeave())
            asked.append(key)
            return await withCheckedContinuation { registration = $0 }
        }))
        owner.sessionIs(try ApprovalStandingSamples.session())
        owner.frontIs(.computer)
        try #require(await WatchTestSupport.eventually { owner.askAgain?.canPress == true })
        let ask = try #require(owner.askAgain)
        let words = try ApprovalStanding.onItsPage(ask, words: .onThisDevice(computer: "Studio", languages: ["tr"]))
        #expect(words.note.title.language == "tr")
        #expect(words.askAgain.language == "tr")
        let box = ComputerScreen.approvalStandingCard(ask, words: words, width: 360, category: .accessibilityExtraExtraExtraLarge) {
            owner.pressAskAgain()
        }
        let card = box.make()
        card.frame = CGRect(origin: .zero, size: box.size)
        let window = UIWindow(frame: card.frame)
        window.addSubview(card)
        window.isHidden = false
        defer { window.isHidden = true }
        card.layoutIfNeeded()
        let sentence = CauseText(now: .now)
        #expect(UIKitComparison.visibleTexts(in: card).contains(sentence.string(words.note.title)))
        #expect(UIKitComparison.truncations(in: window).isEmpty)
        let button = try #require(findButton(in: card, named: sentence.string(words.askAgain)))
        #expect(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { registration != nil })
        #expect(owner.askAgain?.isUnderWay == true)
        #expect(owner.askAgain?.canPress == false)
        button.sendActions(for: .touchUpInside)
        registration?.resume(returning: .sent)
        try #require(await WatchTestSupport.eventually { owner.standing == .waits })
        #expect(asked == [fingerprint])
        #expect(reads == 2)
        #expect(owner.askAgain == nil)
    }

    /// A page about all computers needs every answer, and a card that is opened and closed over it may not end that.
    @Test func aPageAboutAllComputersKnowsTheStandingOnEachOfThem() async throws {
        let counts = try ApprovalStandingSamples.reply("counts")
        var reads: [String: Int] = [:]
        let owners = try Dictionary(uniqueKeysWithValues: ["birch", "oak"].map { id in
            let owner = ApprovalStandingOwner()
            owner.use(.init(session: { 1 }, call: { _, _, _, _ in
                reads[id, default: 0] += 1
                return counts
            }, register: { _, _, _ in .refused }))
            owner.sessionIs(try ApprovalStandingSamples.session())
            return (id, owner)
        })
        let standings = ApprovalStandings(owners: owners), page = UUID(), card = UUID()
        await WatchTestSupport.settle()
        #expect(reads.isEmpty, "nobody is asked as long as no page needs it")
        standings.wantAll(page, true)
        try #require(await WatchTestSupport.eventually { owners.values.allSatisfy { $0.standing == .counts } })
        standings.front(card, computer: "birch", page: .verify(request: "one"))
        standings.front(card)
        owners["birch"]?.sessionIs(try ApprovalStandingSamples.session(2))
        owners["oak"]?.sessionIs(try ApprovalStandingSamples.session(2))
        let before = reads
        #expect(await WatchTestSupport.eventually { reads["birch", default: 0] > before["birch", default: 0] && reads["oak", default: 0] > before["oak", default: 0] },
                "a new session is asked anew, also after the card")
        standings.wantAll(page, false)
        await WatchTestSupport.settle()
        let after = reads
        owners["oak"]?.sessionIs(try ApprovalStandingSamples.session(3))
        await WatchTestSupport.settle()
        #expect(reads == after)
    }

    @Test func aReplyFromAnEndedSessionDoesNotChangeTheNewStanding() async throws {
        let owner = ApprovalStandingOwner()
        var serial: UInt64? = 1
        var oldRead: CheckedContinuation<Data, Never>?
        let counts = try ApprovalStandingSamples.reply("counts")
        let notListed = try ApprovalStandingSamples.reply("not_listed")
        owner.use(.init(session: { serial }, call: { _, _, session, mayLeave in
            #expect(mayLeave())
            if session == 1 { return await withCheckedContinuation { oldRead = $0 } }
            return counts
        }, register: { _, _, _ in
            Issue.record("A read should not register the approval key")
            return .refused
        }))
        owner.sessionIs(try ApprovalStandingSamples.session())
        owner.frontIs(.computer)
        try #require(await WatchTestSupport.eventually { oldRead != nil })
        serial = nil
        owner.sessionIs(nil)
        #expect(owner.standing == .notKnown)
        serial = 2
        owner.sessionIs(try ApprovalStandingSamples.session(2))
        try #require(await WatchTestSupport.eventually { owner.standing == .counts })
        oldRead?.resume(returning: notListed)
        await WatchTestSupport.settle()
        #expect(owner.standing == .counts)
        #expect(owner.askAgain == nil)
    }

    private func findButton(in view: UIView, named name: String) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == name { return button }
        return view.subviews.lazy.compactMap { findButton(in: $0, named: name) }.first
    }
}
