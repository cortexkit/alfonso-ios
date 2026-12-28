import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Magic Context's own reasons where the Context tab has no breakdown to draw.
@MainActor @Suite(.serialized)
struct ReasonOnContextTabTests {
    /// The recorded refusals with what the shared words say. The app doesn't ask every one of these questions on this page, but any of
    /// the reasons can come with an answer to the one it asks.
    nonisolated private static let says = [
        "answer_too_large": "This is too large to be shown.",
        "chat_being_deleted": "This chat is being deleted.",
        "chat_not_started": "This shows after the next answer in the chat.",
        "chat_not_unique": "Two chats have the same ID, so neither can be shown.",
        "chat_ready_with_next_message": "This shows after the next message in the chat.",
        "chat_unknown": "Context and Memory Manager doesn’t know this chat.",
        "chats_unreadable": "This chat’s details can’t be read at the moment.",
        "function_unknown": "This version of Context and Memory Manager can’t do that yet.",
        "head_changed_meanwhile": "This chat’s context changed in the meantime.",
        "memories_unreadable": "The memories can’t be read at the moment.",
        "memory_gone": "This memory isn’t there any more.",
        "project_without_chats": "No chat in",
        "search_unreadable": "The chat’s messages can’t be searched at the moment.",
        "summary_gone": "This summary isn’t there any more.",
    ]

    private static func refusal(_ file: String, withCauses: Bool = true) throws -> any Error {
        let response = try #require(try ReasonSamples.object("mc-causes-v1/\(file).json")["response"] as? [String: Any])
        var error = try #require(response["error"] as? [String: Any])
        if !withCauses, var detail = error["detail"] as? [String: Any] {
            detail["causes"] = nil
            error["detail"] = detail.isEmpty ? nil : detail
        }
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["error": error]),
                                                    method: FedOperation.sessionDataRead.rawValue)
        } catch { return error }
        throw URLError(.cannotParseResponse)
    }

    private func read(_ answers: MagicContextFakeClient.Answer...) async throws -> SessionContextReads {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, answers)
        let store = SessionContextReads(client: client, runner: "opencode", harness: "opencode", session: "ses")
        let task = Task { await store.run() }
        defer { task.cancel() }
        try #require(await WatchTestSupport.eventually { store.breakdown != .loading })
        return store
    }

    private func texts(_ store: SessionContextReads) -> [String] {
        let card = SessionContextCard(layout: .init(breakdown: store.breakdown, providerTotal: nil, reason: store.reason?.trouble(on: "studio")))
        card.frame = CGRect(origin: .zero, size: card.sizeThatFits(CGSize(width: 361, height: 0)))
        card.layoutIfNeeded()
        return ChatScreenSupport.words(in: card)
    }

    /// Whether the page asks again, waits or gives up goes by the refusal's code and its `reason`. Only the sentence differs.
    @Test(arguments: Self.says.keys.sorted())
    func theReasonTakesThePlaceOfTheSentenceAndDecidesNothing(_ file: String) async throws {
        let with = try await read(.refusal(try Self.refusal(file))), without = try await read(.refusal(try Self.refusal(file, withCauses: false)))
        #expect(with.breakdown == without.breakdown && without.reason == nil)
        #expect(with.reason?.module == MagicContextReads.moduleID)
        let today = try #require(ContextHeaderSummary.quietLine(without.breakdown)), said = try #require(Self.says[file])
        #expect(texts(without) == [today])
        #expect(texts(with).first?.hasPrefix(said) == true, "\(texts(with))")
        #expect(!texts(with).contains(today))
    }

    @Test func aCodeThatTheWordsDoNotKnowStandsBelowTheGeneralSentence() async throws {
        let detail = try ReasonSamples.detail(causes: ReasonSamples.unknownPermission)
        let store = try await read(.refusal(ManagementCallError(message: "no", code: "not_permitted", detail: detail)))
        #expect(store.breakdown == .unavailable(code: "not_permitted"))
        let shown = texts(store)
        #expect(shown.contains("Context and Memory Manager is missing a permission."))
        #expect(shown.contains("moon_is_full") && shown.contains("Copy details"))
    }

    /// A breakdown that came in the meantime has no reason beside it.
    @Test func theReasonGoesWithTheBreakdownThatFollows() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.refusal(try Self.refusal("chats_unreadable")), try SessionContextReadsTestsHelpers.breakdownReply()])
        let store = SessionContextReads(client: client, runner: "opencode", harness: "opencode", session: "ses", sleep: { _ in })
        let task = Task { await store.run() }
        defer { task.cancel() }
        try #require(await WatchTestSupport.eventually { store.breakdown == .failed && store.reason != nil })
        store.noteSteps([SessionContextReadsTestsHelpers.step("a", at: 1)])
        #expect(await WatchTestSupport.eventually { if case .managed = store.breakdown { store.reason == nil } else { false } })
    }

    /// The page itself, with the feed of the chat's steps refused, too.
    @Test func thePageDrawsTheReason() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.refusal(try Self.refusal("chat_unknown"))])
        client.script(.usageStepsRead, [.refusal(ManagementCallError(message: "", code: "not_permitted"))])
        let steps = SessionCacheSteps(client: client, harness: "opencode", session: "ses", sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        let context = SessionContextReads(client: client, runner: "opencode", harness: "opencode", session: "ses")
        let following = Task { await steps.run() }, reading = Task { await context.run() }
        defer { following.cancel(); reading.cancel() }
        try #require(await WatchTestSupport.eventually { steps.state != .loading && context.reason != nil })
        let page = DetailsScreen(route: DetailsRoute(computerKey: nil, harness: "opencode", session: "ses", agentName: "Ada", tint: .neutral),
                                 steps: steps, context: context, computerName: "studio")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = page
        window.isHidden = false
        defer { window.isHidden = true }
        #expect(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            let words = ChatScreenSupport.words(in: page.view)
            return words.contains("Context and Memory Manager doesn’t know this chat.") && words.contains("The chat itself isn’t affected.")
        })
    }
}
