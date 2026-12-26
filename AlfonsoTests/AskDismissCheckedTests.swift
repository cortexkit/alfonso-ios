import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// The samples Agent Coordination (the computer's ask module) recorded for
/// `ask.resolve_user_ask_checked` through its real handler on a paired-phone
/// route. `Fixtures/ask-dismiss-checked-v1/README.md` describes each one.
enum DismissCheckedSamples {
    static func object(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-dismiss-checked-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// The reply's `result`, as the transport hands it to the phone.
    static func result(_ name: String) throws -> Data {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    /// A question as `ask.get` served it.
    static func record(_ name: String) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: result(name))
    }

    /// The revised question of `read-after-stale` as it was before the agent
    /// changed it: the same record with its first question and no `revision`.
    static func beforeTheEdit() throws -> Data {
        var raw = try #require(JSONSerialization.jsonObject(with: result("read-after-stale")) as? [String: Any])
        for key in ["revision", "revisions", "updatedAtMs"] { raw[key] = nil }
        raw["question"] = "Deploy the release now?"
        return try JSONSerialization.data(withJSONObject: raw)
    }

    /// A sample's request as the phone sends it. The phone sends no `at`,
    /// writes its own resolution, and names the asking session, as Dismiss
    /// always has. The method, the question and `expectedRevision` are the
    /// sample's own, unless `expectedRevision` is given.
    static func phoneRequest(_ name: String, askerSessionID: String, expectedRevision: Int? = nil) throws -> String {
        var request = try #require(object(name)["request"] as? [String: Any])
        var params = try #require(request["params"] as? [String: Any])
        #expect(params["at"] != nil, "\(name) no longer carries the time the phone leaves out")
        params["at"] = nil
        params["resolution"] = "dismissed from the phone"
        params["askerSessionID"] = askerSessionID
        if let expectedRevision { params["expectedRevision"] = expectedRevision }
        request["params"] = params
        return String(decoding: try JSONSerialization.data(withJSONObject: request, options: .sortedKeys), as: UTF8.self)
    }
}

/// Plays one computer for a question the phone dismisses. Every mutation is
/// recorded with its exact bytes, and any method but the checked dismissal is
/// refused, so a fallback to `ask.resolve_user_ask` shows up as a request.
actor CheckedDismissComputer: ManagementClient {
    enum Reply: Sendable {
        /// A reply body. A body that dismissed the question also takes it
        /// off the pending list and makes `ask.get` serve its record.
        case body(Data, dismissed: Bool)
        case refusal(code: String, message: String)
    }

    private var record: Data
    private var pending: Data
    private var replies: [Reply]
    private let offersChecked: Bool
    private(set) var methods: [String] = []
    private(set) var requests: [String] = []

    init(record: Data, replies: [Reply], offersChecked: Bool = true) throws {
        self.record = record
        pending = try JSONSerialization.data(withJSONObject: [JSONSerialization.jsonObject(with: record)])
        self.replies = replies
        self.offersChecked = offersChecked
    }

    func setRecord(_ record: Data) { self.record = record }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        methods.append(method)
        let request = try JSONSerialization.data(withJSONObject: ["method": method, "params": params], options: .sortedKeys)
        requests.append(String(decoding: request, as: UTF8.self))
        guard method == FedOperation.askResolveUserAskChecked.rawValue, !replies.isEmpty else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(
                message: "\(method) is not scripted", code: "not_scripted"))
        }
        switch replies.removeFirst() {
        case let .body(body, dismissed):
            if dismissed {
                let reply = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                record = try JSONSerialization.data(withJSONObject: #require(reply["request"]))
                pending = Data("[]".utf8)
            }
            return ManagementTrackedReply(body: body, effect: nil)
        case let .refusal(code, message):
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: message, code: code))
        }
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue: return record
        case FedOperation.askListPendingForUser.rawValue: return pending
        default: throw ManagementCallError(message: "\(method) is not served here")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.askResolveUserAskChecked.rawValue || offersChecked
    }

    /// Whether any request ever used the unchecked dismissal.
    func sentUncheckedDismissal() -> Bool { methods.contains("ask.resolve_user_ask") }
}

/// Dismiss closes only the revision of the question the person saw
/// (`ask.resolve_user_ask_checked`), and never falls back to the unchecked
/// `ask.resolve_user_ask`.
@Suite(.serialized) @MainActor
struct AskDismissCheckedTests {
    typealias S = DismissCheckedSamples
    static let needsUpdate = "studio needs an update before it can dismiss this question safely. The question stays open."

    private func model(_ client: CheckedDismissComputer, requestID: String) async -> AskListViewModel {
        let model = AskListViewModel(client: client)
        await model.refresh()
        _ = await model.loadDetail(requestID: requestID)
        await model.refreshDismissAvailability(requestID: requestID)
        return model
    }

    private func page(_ model: AskListViewModel, ask: AskRequest, draft: String = "") -> AskDetailView {
        let page = AskDetailView(model: model, ask: ask, sceneState: .background, computerNames: ["studio"],
                                 answerDraft: draft)
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        page.view.layoutIfNeeded()
        return page
    }

    private func dismissButton(_ page: AskDetailView) -> AskPageButton? {
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        return descendants(page.view).compactMap { $0 as? AskPageButton }
            .first { $0.accessibilityLabel?.hasPrefix("Dismiss this ask") == true }
    }

    /// Arms and confirms the page's own Dismiss control, so the revision the
    /// request carries is the one the page took from the question it shows.
    /// The first tap must arm the dismissal at `shownRevision`. Returns once
    /// the computer has seen `requestCount` requests and the dismissal has
    /// settled.
    private func tapDismissTwice(_ page: AskDetailView, _ model: AskListViewModel, _ client: CheckedDismissComputer,
                                 requestID: String, shownRevision: Int, requestCount: Int) async throws {
        page.refreshContent()
        try #require(dismissButton(page)).sendActions(for: .touchUpInside)
        #expect(await WatchTestSupport.eventually {
            model.isDismissalArmed(requestID: requestID, expectedRevision: shownRevision)
        })
        page.refreshContent()
        try #require(dismissButton(page)).sendActions(for: .touchUpInside)
        #expect(await WatchTestSupport.eventually { await client.requests.count == requestCount && !model.isSubmitting })
    }

    /// The `expectedRevision` a recorded request carried.
    private func sentRevision(_ request: String?) throws -> Int? {
        let text = try #require(request)
        let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return (object["params"] as? [String: Any])?["expectedRevision"] as? Int
    }

    @Test func theProductionParserReadsEveryDismissReply() throws {
        #expect(try AskReplies.dismissOutcome(S.result("dismiss-never-edited-at-1")) == .dismissed)
        #expect(try AskReplies.dismissOutcome(S.result("dismiss-revised-at-2")) == .dismissed)
        do {
            _ = try AskReplies.dismissOutcome(S.result("dismiss-stale-refused"))
            Issue.record("a stale dismissal read as an outcome")
        } catch let revised as AskRevised {
            let current = try JSONDecoder().decode(AskRequest.self, from: revised.requestData)
            #expect(current.revision == 2)
            #expect(current.isPending)
        }
    }

    /// A question that was never edited has no `revision` member, and is
    /// dismissed at revision 1.
    @Test func aNeverEditedQuestionIsDismissedAtRevisionOne() async throws {
        let listed = try #require(JSONSerialization.jsonObject(with: S.result("never-edited-list")) as? [[String: Any]])
        #expect(listed.first?["revision"] == nil)
        let ask = try S.record("never-edited-read")
        #expect(ask.revision == nil)
        let client = try CheckedDismissComputer(record: S.result("never-edited-read"),
                                                replies: [.body(S.result("dismiss-never-edited-at-1"), dismissed: true)])
        let model = await model(client, requestID: ask.requestID)
        let asker = try #require(ask.askerSessionID)

        #expect(await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: ask.revision ?? 1) == false)
        let settled = await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: ask.revision ?? 1)

        #expect(settled)
        #expect(model.actionNotice?.text == "Ask dismissed.")
        let expected = try S.phoneRequest("dismiss-never-edited-at-1", askerSessionID: asker)
        #expect(await client.requests == [expected])
        #expect(await client.sentUncheckedDismissal() == false)
    }

    @Test func aRevisedQuestionIsDismissedAtItsRevision() async throws {
        let ask = try S.record("read-after-stale")
        #expect(ask.revision == 2)
        let client = try CheckedDismissComputer(record: S.result("read-after-stale"),
                                                replies: [.body(S.result("dismiss-revised-at-2"), dismissed: true)])
        let model = await model(client, requestID: ask.requestID)
        let asker = try #require(ask.askerSessionID)
        let page = page(model, ask: ask)

        // The page's own control sends the revision of the question it shows.
        try await tapDismissTwice(page, model, client, requestID: ask.requestID, shownRevision: 2, requestCount: 1)

        #expect(model.actionNotice?.text == "Ask dismissed.")
        let expected = try S.phoneRequest("dismiss-revised-at-2", askerSessionID: asker)
        #expect(try sentRevision(expected) == 2)
        #expect(await client.requests == [expected])
        #expect(try sentRevision(await client.requests.first) == 2)
        #expect(await client.sentUncheckedDismissal() == false)
    }

    /// The computer changed the question after the page showed it: nothing
    /// is dismissed, the page shows the current question as a revised answer
    /// does, the typed draft and staged photos stay, and the next Dismiss
    /// closes the new revision.
    @Test func aStaleDismissalShowsTheCurrentQuestionAndKeepsTheDraft() async throws {
        let shown = try JSONDecoder().decode(AskRequest.self, from: S.beforeTheEdit())
        let client = try CheckedDismissComputer(record: S.beforeTheEdit(), replies: [
            .body(S.result("dismiss-stale-refused"), dismissed: false),
            .body(S.result("dismiss-revised-at-2"), dismissed: true),
        ])
        let model = await model(client, requestID: shown.requestID)
        await client.setRecord(try S.result("read-after-stale"))
        let photos = [MessageAttachment(mime: "image/png", filename: "draft.png", data: Data([1, 2, 3]))]
        model.setPhotos(photos, requestID: shown.requestID)
        let page = page(model, ask: shown, draft: "Wait for the smoke test")
        let asker = try #require(shown.askerSessionID)

        // Two taps on the page's own control, which sends the revision it shows.
        try #require(dismissButton(page)).sendActions(for: .touchUpInside)
        #expect(await WatchTestSupport.eventually { model.isDismissalArmed(requestID: shown.requestID, expectedRevision: 1) })
        page.refreshContent()
        try #require(dismissButton(page)).sendActions(for: .touchUpInside)
        #expect(await WatchTestSupport.eventually { await client.requests.count == 1 && !model.isSubmitting })

        let expected = try S.phoneRequest("dismiss-stale-refused", askerSessionID: asker)
        #expect(await client.requests == [expected])
        let current = model.currentRecord(opened: shown, detail: nil)
        #expect(current.revision == 2)
        #expect(current.question == "Deploy the release despite the failing smoke test?")
        #expect(model.canAnswer(current))
        #expect(model.status == .live)
        #expect(model.actionNotice?.text == "This question was updated. Please look at it again.")
        #expect(model.answerPhotos[shown.requestID] == photos)
        #expect(page.freeText == "Wait for the smoke test")
        #expect(!model.isDismissalArmed(requestID: shown.requestID, expectedRevision: 1))
        page.refreshContent()
        let texts = UIKitComparison.visibleTexts(in: page.view)
        #expect(texts.contains { $0.contains("Deploy the release despite the failing smoke test?") })
        #expect(texts.contains { $0.contains("This question was updated. Please look at it again.") })
        let again = try #require(dismissButton(page))
        #expect(again.isEnabled)
        #expect(again.accessibilityLabel == "Dismiss this ask")

        // A late tap for the old revision sends nothing.
        await model.dismissAsk(requestID: shown.requestID, askerSessionID: asker, expectedRevision: 1)
        await model.dismissAsk(requestID: shown.requestID, askerSessionID: asker, expectedRevision: 1)
        #expect(await client.requests.count == 1)

        // The page now shows revision 2, and its own Dismiss sends that revision.
        try await tapDismissTwice(page, model, client, requestID: shown.requestID, shownRevision: 2, requestCount: 2)
        #expect(model.actionNotice?.text == "Ask dismissed.")
        #expect(try sentRevision(await client.requests.last) == 2)
        let expectedAgain = try S.phoneRequest("dismiss-revised-at-2", askerSessionID: asker)
        #expect(await client.requests.last == expectedAgain)
        #expect(await client.sentUncheckedDismissal() == false)
    }

    /// The phone never sends a missing, null or zero `expectedRevision`; the
    /// samples show the computer refuses each with `invalid_request`. That
    /// refusal reads like any other unexpected refusal, and the question stays open.
    @Test func invalidRequestRefusalsReadAsAnyOtherRefusal() async throws {
        let cases: [(String, (Any?) -> Bool)] = [
            ("refused-missing", { $0 == nil }),
            ("refused-null", { $0 is NSNull }),
            ("refused-zero", { ($0 as? Int) == 0 }),
        ]
        for (name, sentRevision) in cases {
            let sample = try S.object(name)
            let params = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
            #expect(sentRevision(params["expectedRevision"]), "\(name)")
            let reply = try #require(sample["reply"] as? [String: Any])
            let code = try #require(reply["code"] as? String)
            #expect(code == "invalid_request")
            let ask = try S.record("read-after-stale")
            let client = try CheckedDismissComputer(record: S.result("read-after-stale"), replies: [
                .refusal(code: code, message: try #require(reply["message"] as? String)),
            ])
            let model = await model(client, requestID: ask.requestID)
            let asker = try #require(ask.askerSessionID)

            await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: ask.revision ?? 1)
            let settled = await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: ask.revision ?? 1)

            #expect(!settled)
            let expected = try S.phoneRequest(name, askerSessionID: asker, expectedRevision: 2)
            #expect(await client.requests == [expected])
            #expect(model.status.message == "The computer refused the dismissal.")
            #expect(model.canAnswer(model.currentRecord(opened: ask, detail: nil)))
            #expect(!model.dismissNeedsUpdate(requestID: ask.requestID))
            #expect(await client.sentUncheckedDismissal() == false)
        }
    }

    private func expectDisabledDismiss(_ page: AskDetailView) throws {
        page.refreshContent()
        let button = try #require(dismissButton(page))
        #expect(!button.isEnabled)
        #expect(button.accessibilityLabel == "Dismiss this ask")
        #expect(button.accessibilityTraits.contains(.button))
        #expect(button.accessibilityTraits.contains(.notEnabled))
        #expect(button.accessibilityHint == Self.needsUpdate)
        #expect(!button.accessibilityActivate())
        #expect(UIKitComparison.visibleTexts(in: page.view).contains { $0.contains(Self.needsUpdate) })
    }

    /// A computer whose catalog offers only the unchecked dismissal gets a
    /// disabled Dismiss that says why, and nothing is sent, not even the
    /// unchecked operation it does offer.
    @Test func aComputerWithoutTheCheckedDismissalShowsItDisabled() async throws {
        let ask = try S.record("read-after-stale")
        let client = try CheckedDismissComputer(record: S.result("read-after-stale"), replies: [], offersChecked: false)
        #expect(await client.isOperationAvailable("ask.resolve_user_ask"))
        let model = await model(client, requestID: ask.requestID)
        let page = page(model, ask: ask)

        try expectDisabledDismiss(page)
        #expect(model.dismissNeedsUpdate(requestID: ask.requestID))
        let asker = try #require(ask.askerSessionID)
        await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)
        await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)
        #expect(await client.methods.isEmpty)
        #expect(model.canAnswer(model.currentRecord(opened: ask, detail: nil)))
    }

    /// A computer whose catalog listed the checked dismissal but refuses it
    /// as an unknown method wrote nothing: the question stays open, Dismiss
    /// turns disabled with the same line, and it is never sent again.
    @Test func anUnknownMethodRefusalKeepsTheQuestionOpenAndDisablesDismiss() async throws {
        let ask = try S.record("read-after-stale")
        let client = try CheckedDismissComputer(record: S.result("read-after-stale"), replies: [
            .refusal(code: "unknown_method", message: "unknown method ask.resolve_user_ask_checked"),
        ])
        let model = await model(client, requestID: ask.requestID)
        let page = page(model, ask: ask)
        #expect(dismissButton(page)?.isEnabled == true)
        let asker = try #require(ask.askerSessionID)

        await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)
        let settled = await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)

        #expect(!settled)
        #expect(model.dismissNeedsUpdate(requestID: ask.requestID))
        #expect(model.canAnswer(model.currentRecord(opened: ask, detail: nil)))
        #expect(model.asks.contains { $0.requestID == ask.requestID })
        try expectDisabledDismiss(page)
        await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)
        await model.dismissAsk(requestID: ask.requestID, askerSessionID: asker, expectedRevision: 2)
        #expect(await client.methods == [FedOperation.askResolveUserAskChecked.rawValue])
    }
}
