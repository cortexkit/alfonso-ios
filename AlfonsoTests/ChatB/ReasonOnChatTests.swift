import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ReasonOnChatTests {
    private static let shared = "This chat doesn’t allow the app to read its messages."
    private static let folder = "phone-reader-chat-not-readable-v3"

    /// What the chat does after a refusal goes by its code. The reason is only what it says.
    @Test(arguments: ["02-details", "03-exact-read", "04-chat-watch", "05-chat-read"])
    func aChatDecidesTheSameWithTheReasonAndWithoutIt(_ file: String) throws {
        let body = try ReasonSamples.object("\(Self.folder)/\(file).json")
        let with = try ReasonSamples.error(body), without = try ReasonSamples.error(body, withCauses: false)
        #expect(ChatLoadProblem(with) == .chatNotReadable && ChatLoadProblem(without) == .chatNotReadable)
        #expect(RefusalReason(without, from: ChatRouting.readerModule) == nil)
        let reason = RefusalReason(with, from: ChatRouting.readerModule)?.trouble(on: "studio")
        #expect((reason != nil) == ["04-chat-watch", "05-chat-read"].contains(file))
        if let reason { #expect(CauseText().string(reason.first.says) == Self.shared) }
    }

    @Test func aWatchThatEndsBringsItsReasonAndSaysWhoGaveIt() throws {
        let detail = try ReasonSamples.detail(causes: ReasonSamples.stopping)
        let end = ManagementWatchEnd(reason: ManagementWatchEnd.moduleError, moduleErrorCode: "provider_unavailable",
                                     moduleErrorMessage: "stopping", moduleErrorDetail: detail,
                                     moduleSource: FedManagementClient.moduleSource(for: FedOperation.sessionChatWatch.rawValue))
        let reason = try #require(RefusalReason(end, from: "nobody"))
        #expect(reason.module == ChatRouting.readerModule && reason.causes.message == "stopping")
        #expect(RefusalReason(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost), from: "nobody") == nil)
        #expect(RefusalReason(URLError(.timedOut), from: "nobody") == nil)
    }

    private func words(_ detail: FedJSONValue?, code: String = "provider_unavailable") async throws -> [String] {
        let computer = ChatListComputer()
        computer.refuse(code, message: "the computer's own words", detail: detail)
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { screen.controller.readProblem != nil })
        screen.window.layoutIfNeeded()
        let words = ChatScreenSupport.words(in: screen.controller.emptyStateView)
        #expect(!words.joined().contains("the computer's own words"))
        return words
    }

    @Test func aChatThatCannotBeReadSaysTheReasonInTheMiddleAndWhatToDo() async throws {
        let shown = try await words(try ReasonSamples.detail(causes: ReasonSamples.stopping))
        #expect(shown.contains("Chat Views is stopping.") && shown.contains("Try again when it starts."))
        #expect(!shown.contains { $0.contains("tries again by itself") })
    }

    @Test func withoutAReadableReasonTheChatSaysWhatItSaidBefore() async throws {
        let today = "The computer can't be reached right now, so this chat can't be read. It tries again by itself."
        #expect(try await words(nil).contains(today))
        let unreadable = try JSONDecoder().decode(FedJSONValue.self, from: Data(#"{"causes":"no list"}"#.utf8))
        #expect(try await words(unreadable).contains(today))
    }

    @Test func aCodeThatTheWordsDoNotKnowStandsBelowTheGeneralSentence() async throws {
        let shown = try await words(try ReasonSamples.detail(causes: ReasonSamples.unknownPermission))
        #expect(shown.contains("Chat Views is missing a permission."))
        #expect(shown.contains("moon_is_full") && shown.contains("Copy details"))
    }

    /// Over messages that are already there stands one line, so only the short sentence fits.
    @Test func aboveHeldMessagesOnlyTheShortSentenceStands() async throws {
        let computer = ChatListComputer()
        computer.refuse("provider_unavailable", message: "", detail: try ReasonSamples.detail(causes: ReasonSamples.stopping))
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { screen.controller.readReason != nil })
        #expect(screen.controller.lineAboveMessages == "Chat Views is stopping.")
        #expect(screen.controller.readProblem != screen.controller.lineAboveMessages)
    }
}

@MainActor
struct ReasonOnMessageTests {
    @Test func aWaitingCardRendersTheSharedRetryDeadline() async throws {
        let rig = SendingRig()
        rig.driver.hands.around = { _ in .init(languages: ["en"]) }
        rig.studio.answers("session.enqueue_user_message", .refused("runner_refused", detail: #"{"runnerCode":"busy","class":"transient"}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Is it ready?")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try await rig.showsWaits(after: "session.enqueue_user_message")
        try #require(await rig.eventually {
            if case .waiting(what: .refusal, _, _)? = rig.driver.message(letter.id)?.state { true } else { false }
        })
        let message = try #require(rig.driver.message(letter.id))
        let sentence = try #require(message.says.text)
        let time = try #require(sentence.pieces.first { if case .time = $0 { true } else { false } })
        let now = Date(timeIntervalSince1970: Double(TurnedClock.begin) / 1_000 + 7)
        let words = CauseText(now: now)
        let displayedTime = words.string(.init(language: sentence.language, pieces: [time]))
        let trouble = try #require(message.trouble(words: words))
        let card = SendProblemCard(trouble: trouble, actions: [])
        card.frame.size = card.sizeThatFits(.zero)
        card.layoutIfNeeded()
        #expect(!displayedTime.isEmpty)
        #expect(UIKitComparison.visibleTexts(in: card).contains { $0.contains(displayedTime) })
    }

    private func sent(_ rig: SendingRig, refusedWith code: String, _ detail: FedJSONValue) async throws -> String {
        let json = String(decoding: try JSONEncoder().encode(detail), as: UTF8.self)
        rig.driver.hands.around = { _ in .init(languages: ["en"]) }
        rig.studio.answers("session.enqueue_user_message", .refused(code, detail: json))
        rig.studio.comes()
        let letter = SendingRig.letter("Is it ready?")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        return letter.id
    }

    /// A key that only the person can save has to stand on the card, before what the app promises.
    @Test func aWaitingMessageSaysTheComputersOwnReason() async throws {
        let rig = SendingRig()
        let detail = try ReasonSamples.detail(#""runnerCode":"account_limit_exhausted","class":"transient""#, causes: ReasonSamples.keyRefused)
        let id = try await sent(rig, refusedWith: "runner_refused", detail)
        try await rig.showsWaits(after: "session.enqueue_user_message")
        try #require(await rig.eventually { rig.driver.message(id)?.trouble() != nil })
        let trouble = try #require(rig.driver.message(id)?.trouble())
        #expect(trouble.text.hasPrefix("The provider doesn’t accept the saved key. Save a new key. Alfonso keeps trying until "))
        #expect(trouble.help == .step(.openSignIns) && trouble.detail == nil)
    }

    @Test func aReasonThatTheWordsDoNotKnowCanBeCopiedAlsoAfterARestart() async throws {
        let rig = SendingRig()
        let id = try await sent(rig, refusedWith: "a_later_code", ReasonSamples.detail(causes: ReasonSamples.unknownPermission))
        try #require(await rig.eventually { rig.driver.message(id)?.hasStopped == true })
        for _ in 0..<2 {
            let trouble = try #require(rig.driver.message(id)?.trouble())
            #expect(trouble.text == "Chat Views is missing a permission.")
            #expect(trouble.detail?.hasPrefix("a_later_code\n") == true && trouble.detail?.contains("moon_is_full") == true)
            await rig.endAndOpenAgain()
            rig.driver.hands.around = { _ in .init(languages: ["en"]) }
        }
    }
}
