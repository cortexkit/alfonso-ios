import Foundation
import SignedKit
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Refusals with the reasons that a computer gives for them, recorded or made up for the test.
enum ReasonSamples {
    /// A code that the shared words don't have, so only the words of its group are there.
    static let unknownPermission = #"{"code":"moon_is_full","group":"permission"}"#
    static let stopping = #"{"code":"module_stopping","group":"wait"}"#
    static let keyRefused = #"{"module":"colliculus","code":"key_refused","group":"sign_in"}"#

    static func object(_ file: String) throws -> [String: Any] {
        let url = SignedSample.fixtures.appendingPathComponent(file)
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "\(file)")
    }

    static func detail(_ members: String = "", causes: String...) throws -> FedJSONValue {
        let rest = members.isEmpty ? "" : "," + members
        return try JSONDecoder().decode(FedJSONValue.self, from: Data(#"{"causes":[\#(causes.joined(separator: ","))]\#(rest)}"#.utf8))
    }

    /// `body` is a refusal's `{code, message, detail}`. Without its causes it's what an older computer sends.
    static func error(_ body: [String: Any], withCauses: Bool = true) throws -> FedFailure {
        struct Body: Decodable { let code: String, message: String, detail: FedJSONValue? }
        var body = body
        if !withCauses, var detail = body["detail"] as? [String: Any] {
            detail["causes"] = nil
            body["detail"] = detail.isEmpty ? nil : detail
        }
        let refusal = try JSONDecoder().decode(Body.self, from: JSONSerialization.data(withJSONObject: body))
        return .moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
    }

    static func reason(_ causes: String..., module: String) -> RefusalReason {
        RefusalReason(causes: Trouble.Causes(object: Data(#"{"causes":[\#(causes.joined(separator: ","))]}"#.utf8)), module: module)
    }
}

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

/// The card beside a message that was refused or waits.
struct ReasonOnMessageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let runner = #""runnerCode":"account_limit_exhausted","class":"transient""#

    private func problem(_ code: String, _ detail: FedJSONValue, triesEnd: Date? = nil) -> SendProblem {
        SendProblem.forError(FedFailure.moduleError(code: code, message: "the computer's own words", detail: detail), phoneIsOnline: true,
                             at: now, computerName: "studio", triesEnd: triesEnd)
    }

    private func without(_ detail: FedJSONValue) throws -> FedJSONValue {
        guard case let .object(members) = detail else { throw URLError(.cannotParseResponse) }
        return .object(FedJSONObject(members.dictionary.filter { $0.key != "causes" }))
    }

    /// The title, the kind, what the outbox does and the app's own words don't depend on the reason.
    @Test(arguments: [("runner_refused", #""runnerCode":"other","class":"permanent""#), ("runner_refused", #""runnerCode":"busy","class":"transient""#),
                      ("runner_refused", #""runnerCode":"account_limit_exhausted","class":"transient","retryAfterMs":60000"#),
                      ("runner_refused", #""runnerCode":"run_paused","class":"transient","cause":"auth_required""#),
                      ("invalid_request", ""), ("fed_target_unavailable", ""), ("a_later_code", "")])
    func aReasonChangesNothingButItsSentence(_ code: String, _ members: String) throws {
        let detail = try ReasonSamples.detail(members, causes: ReasonSamples.stopping), end = now.addingTimeInterval(600)
        let with = problem(code, detail, triesEnd: end), today = try problem(code, without(detail), triesEnd: end)
        #expect(with.told != nil && today.told == nil)
        var bare = with
        bare.told = nil
        #expect(bare == today)
        #expect(today.worded(on: "studio") == today)
        let shown = with.worded(on: "studio", now: now)
        #expect(shown.kind == today.kind && shown.title == today.title && shown.detail == today.detail)
        #expect(shown.explanation.hasPrefix("Chat Views is stopping.") && shown.explanation != today.explanation)
        let error = FedFailure.moduleError(code: code, message: "", detail: detail)
        let plain = try FedFailure.moduleError(code: code, message: "", detail: without(detail))
        var refusal = error.transientRunnerRefusal(on: .occipital)
        refusal?.told = nil
        #expect(refusal == plain.transientRunnerRefusal(on: .occipital))
    }

    @Test func aRefusedMessageSaysTheReasonAndWhatToDo() throws {
        let detail = try ReasonSamples.detail(causes: ReasonSamples.stopping)
        #expect(problem("a_later_code", detail).explanation == "studio refused this message.")
        #expect(problem("a_later_code", detail).worded(on: "studio").explanation == "Chat Views is stopping. Try again when it starts.")
        #expect(problem("a_later_code", detail).namingAgent("Ada").worded(on: "studio").title == "Couldn't be sent")
    }

    /// The promise says what happens next, so "Try again when it starts." would only contradict it.
    @Test func aWaitingMessageKeepsThePromiseOfTheAppWordForWord() throws {
        let end = now.addingTimeInterval(600), until = SendProblem.accountTime(end, now: now)
        let busy = try ReasonSamples.detail(#""runnerCode":"busy","class":"transient""#, causes: ReasonSamples.stopping)
        #expect(problem("runner_refused", busy, triesEnd: end).worded(on: "studio", now: now).explanation
            == "Chat Views is stopping. The app keeps trying to send this message until \(until).")
        let limit = try ReasonSamples.detail(runner + #","retryAfterMs":60000"#, causes: ReasonSamples.stopping)
        let goesOut = SendProblem.accountTime(now.addingTimeInterval(60), now: now)
        #expect(problem("runner_refused", limit, triesEnd: end).worded(on: "studio", now: now).explanation
            == "Chat Views is stopping. This message goes out at \(goesOut) if this chat is open then, or when you open it later.")
        let starting = try ReasonSamples.detail(causes: ReasonSamples.stopping)
        #expect(problem("fed_target_unavailable", starting).worded(on: "studio", now: now).explanation
            == "Chat Views is stopping. The message sends when it's ready.")
        let paused = try ReasonSamples.detail(#""runnerCode":"run_paused","class":"transient","cause":"auth_required""#, causes: ReasonSamples.stopping)
        #expect(problem("runner_refused", paused).worded(on: "studio", now: now).explanation
            == "Chat Views is stopping. This message goes out when the reply goes on and Alfonso is open.")
    }

    /// A key that only the person can save has to stand there, before the promise.
    @Test func aWaitForThePersonSaysWhatToDo() throws {
        let end = now.addingTimeInterval(600)
        let detail = try ReasonSamples.detail(runner, causes: ReasonSamples.keyRefused)
        #expect(problem("runner_refused", detail, triesEnd: end).worded(on: "studio", now: now).explanation
            == "The provider doesn’t accept the saved key. Save a new key. The app keeps trying to send this message until \(SendProblem.accountTime(end, now: now)).")
    }

    /// These sentences name what the person can do in this app, and a reason only says that something is missing.
    @Test(arguments: [#""runnerCode":"harness_not_installed","harness":"claude-code","class":"permanent""#,
                      #""runnerCode":"x","cause":"workdir_missing","path":"/home/ada","class":"permanent""#,
                      #""runnerCode":"model_unknown","class":"permanent""#])
    func theAppsExactSentencesStay(_ members: String) throws {
        let detail = try ReasonSamples.detail(members, causes: ReasonSamples.stopping)
        let exact = problem("runner_refused", detail)
        #expect(exact.told == nil && exact.worded(on: "studio") == exact)
    }

    @Test func anUnknownCodeStandsUnderDetailsToBeCopied() throws {
        let shown = problem("a_later_code", try ReasonSamples.detail(causes: ReasonSamples.unknownPermission)).worded(on: "studio")
        #expect(shown.explanation == "Chat Views is missing a permission.")
        for part in ["a_later_code", "moon_is_full", "Computer: studio", "the computer's own words"] {
            #expect(shown.detail?.contains(part) == true, "\(part) is missing in \(shown.detail ?? "")")
        }
    }

    /// The reason is kept, not its sentence: another name of the computer or another language changes it later.
    @Test func aSavedMessageKeepsTheReasonAndAnOlderOneOpensAsBefore() throws {
        let refused = problem("a_later_code", try ReasonSamples.detail(causes: ReasonSamples.stopping))
        let saved = try JSONEncoder().encode(refused)
        #expect(!String(decoding: saved, as: UTF8.self).contains("Chat Views is stopping"))
        let read = try JSONDecoder().decode(SendProblem.self, from: saved)
        #expect(read == refused && read.worded(on: "studio").explanation == refused.worded(on: "studio").explanation)
        #expect(refused.worded(on: "studio", languages: ["de"]).explanation != refused.worded(on: "studio", languages: ["en"]).explanation)

        var older = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        older["told"] = nil
        let opened = try JSONDecoder().decode(SendProblem.self, from: JSONSerialization.data(withJSONObject: older))
        #expect(opened.told == nil && opened.worded(on: "studio").explanation == "studio refused this message.")
    }

    /// Once the outbox has stopped trying, the card says the reason of the last refusal, also after a restart of the app.
    @Test func aMessageWhoseTriesEndedSaysTheLastReason() throws {
        func refusal(_ causes: String) throws -> RunnerRefusal {
            let detail = try ReasonSamples.detail(runner, causes: causes)
            return try #require(FedFailure.moduleError(code: "runner_refused", message: "", detail: detail).transientRunnerRefusal(on: .occipital))
        }
        var wait = RunnerRefusalWait(try refusal(ReasonSamples.keyRefused), at: now)
        let end = wait.end
        wait.note(try refusal(ReasonSamples.stopping), at: now)
        #expect(wait.end == end)
        let read = try JSONDecoder().decode(RunnerRefusalWait.self, from: JSONEncoder().encode(wait))
        let ended = SendProblem.triesEnded(read, since: now, computerName: "studio")
        #expect(ended.explanation == "The Fonso's account is at its usage limit.")
        #expect(ended.namingAgent("Ada").worded(on: "studio").explanation == "Chat Views is stopping. Try again when it starts.")
    }

    /// An answer to a message can be a refusal, too, with the same detail.
    @Test func aRefusingAnswerBringsItsReason() throws {
        let reply: [String: Any] = ["ok": false, "code": "not_delivered", "reason": "host_refused", "cause": "host_policy_refused",
                                    "detail": ["causes": [["code": "module_stopping", "group": "wait"]]]]
        let host = try #require(SendProblem.forOutcome(EnqueueMessageOutcome(reply: reply), at: now, computerName: "studio"))
        #expect(host.isHostRefused && host.explanation == "A policy on the Fonso's host doesn't allow this message.")
        #expect(host.worded(on: "studio").explanation == "Chat Views is stopping. Try again when it starts.")
        let other = EnqueueMessageOutcome(reply: ["code": "task_paused", "detail": ["causes": [["code": "module_stopping", "group": "wait"]]]])
        #expect(SendProblem.forOutcome(other, at: now)?.kind == .refused)
        #expect(SendProblem.forOutcome(other, at: now)?.worded(on: nil).explanation == "Chat Views is stopping. Try again when it starts.")
    }
}
