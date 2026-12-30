import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Opening an answered or closed question again, with prefrontal's recorded exchanges.
@MainActor @Suite(.serialized)
struct AskOpenAgainTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_300)

    private func page(_ model: AskListViewModel, _ ask: AskRequest) -> AskDetailView {
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive, now: { now })
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        page.view.layoutIfNeeded()
        return page
    }

    private func button(_ title: String, on page: UIViewController) -> AskPageButton? {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return all(page.view).compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel == title }
    }

    // MARK: The exchanges

    @Test func theCallsAreTheRecordedOnes() async throws {
        for (sample, change) in [("reopen-answer", AskOpenAgainChange.open(draft: " I tapped the wrong option. ")), ("reopen-form", .open(draft: "")),
                                 ("park-closed", .park(note: "After review"))] {
            let vector = try OpenAgainVectors.sample(sample)
            let client = OpenAgainComputer(reply: try OpenAgainVectors.result(sample))
            let request = try #require(vector["request"] as? [String: Any])
            let id = try #require((request["params"] as? [String: Any])?["id"] as? String)
            let opened = try await client.openAskAgain(requestID: id, revision: 1, change: change)
            #expect(opened.revision == (sample == "park-closed" ? nil : 2))
            let sent = try #require(await client.tracked.first)
            let params = try FedManagementClient.wireParams(sent.params, harness: "phone", sessionID: "test", callerDirectory: "fixture", method: sent.method)
            #expect(["method": sent.method, "params": try JSONSerialization.jsonObject(with: params.jsonData())] as NSDictionary == request as NSDictionary)
        }
        #expect(FedOperation.askReopen.isMutation)
    }

    @Test func aPersonGoesBackOnAnAnswer() async throws {
        let closed = try OpenAgainVectors.ask("get-closed")
        let client = OpenAgainComputer(reply: try OpenAgainVectors.result("reopen-answer"), record: try OpenAgainVectors.result("get-reopened"))
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(closed)
        let page = page(model, closed)
        #expect(button("Open again", on: page) == nil, "whether the computer can do it isn't known yet")
        await model.refreshParkingAvailability(requestID: closed.requestID)
        page.refreshContent()
        page.view.layoutIfNeeded()
        #expect(button("Park for later", on: page) != nil && button("Dismiss this ask", on: page) == nil)

        try #require(button("Open again", on: page)).sendActions(for: .touchUpInside)
        let note = try #require(page.mentionEditors["open-again-note"])
        note.text = "I tapped the wrong option."
        try #require(button("Open again", on: page)).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { page.pageSections.contains { $0.id == .freeText } })
        let texts = UIKitComparison.visibleTexts(in: page.view)
        for text in ["You opened this question again · 5m", "I tapped the wrong option.", "Your earlier answer", "Settings"] { #expect(texts.contains(text)) }
        #expect(model.isOpen(page.current) && page.openAgainDraft == nil)
        #expect(button("Open again", on: page) == nil && button("Dismiss this ask", on: page) != nil)
        #expect(await client.tracked.map(\.method) == ["ask.reopen"])
    }

    /// What this phone settled itself opens again, too, also when it never held a copy of it.
    @Test func whatWasSettledHereOpensAgain() async throws {
        let closed = try OpenAgainVectors.ask("get-closed"), reopened = try OpenAgainVectors.ask("get-reopened")
        let model = AskListViewModel(client: OpenAgainComputer())
        model.applyLiveResolution(requestID: closed.requestID, record: closed)
        #expect(!model.isOpen(closed))
        model.applyLiveRecord(reopened)
        #expect(model.isOpen(model.currentRecord(opened: closed, detail: nil)))

        let blind = AskListViewModel(client: OpenAgainComputer())
        blind.applyLiveResolution(requestID: closed.requestID, record: nil)
        blind.applyLiveRecord(reopened)
        #expect(blind.isOpen(reopened))
    }

    @Test func parkingAClosedQuestionOpensItParked() async throws {
        let closed = try OpenAgainVectors.ask("get-closed")
        var parked = try #require(JSONSerialization.jsonObject(with: OpenAgainVectors.result("get-reopened")) as? [String: Any])
        parked["kept_for_later"] = ["at_ms": OpenAgainVectors.servedAt, "note": "After review"]
        var reply = try #require(JSONSerialization.jsonObject(with: OpenAgainVectors.result("park-closed")) as? [String: Any])
        reply["id"] = closed.requestID
        let client = OpenAgainComputer(reply: try JSONSerialization.data(withJSONObject: reply), record: try JSONSerialization.data(withJSONObject: parked))
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(closed)
        await model.refreshParkingAvailability(requestID: closed.requestID)
        #expect(await model.openAgain(.park(note: "After review"), for: closed))
        #expect(model.liveRecord(for: closed.requestID)?.appParkMark?.note == "After review")
        let sent = try #require(await client.tracked.first)
        #expect(sent.method == "ask.keep_for_later" && sent.params["revision"] as? Int == 1)
        #expect(UIKitComparison.visibleTexts(in: page(model, closed).view).contains("Parked for later · 5m"))
    }

    /// An old tap can't put away a question that was opened since: the computer checks the revision, where it can.
    @Test(arguments: [true, false])
    func parkingAnOpenQuestionNamesTheRevisionWhereItIsChecked(checks: Bool) async throws {
        let open = try OpenAgainVectors.ask("get-reopened")
        var reply = try #require(JSONSerialization.jsonObject(with: OpenAgainVectors.result("park-closed")) as? [String: Any])
        reply["id"] = open.requestID
        let client = OpenAgainComputer(reply: try JSONSerialization.data(withJSONObject: reply), offersReopening: checks)
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(open)
        await model.refreshParkingAvailability(requestID: open.requestID)
        _ = await model.changeParking(.park(note: nil), for: open)
        #expect(try #require(await client.tracked.first).params["revision"] as? Int == (checks ? 2 : nil))
    }

    // MARK: When it doesn't work

    @Test func aRefusalSaysWhatIsTrueNow() async throws {
        let closed = try OpenAgainVectors.ask("get-closed")
        func press(refusal: String, then record: String) async throws -> AskListViewModel {
            let client = OpenAgainComputer(refusal: try OpenAgainVectors.refusal(refusal), record: try OpenAgainVectors.result(record))
            let model = AskListViewModel(client: client)
            model.applyLiveRecord(closed)
            await model.refreshParkingAvailability(requestID: closed.requestID)
            _ = await model.openAgain(.open(note: nil), for: closed)
            #expect(await client.tracked.count == 1)
            return model
        }
        // Open already, by another device: that is what the person wanted.
        let open = try await press(refusal: "refused-not-closed", then: "get-reopened")
        #expect(open.liveRecord(for: closed.requestID)?.isPending == true && open.status(for: closed.requestID).message == nil)
        let gone = try await press(refusal: "refused-asker-gone", then: "get-closed")
        #expect(gone.status(for: closed.requestID).message == "Nobody who asked this is there any more, so it can't be opened again.")
        let changed = try await press(refusal: "refused-stale", then: "get-closed")
        #expect(changed.actionNotice?.text == "This question was updated. Please look at it again.")
        let other = try await press(refusal: "refused-not-user", then: "get-closed")
        #expect(other.status(for: closed.requestID) == .failed("Couldn't open it again"))
    }

    @Test func aLostReplyIsReadByItsEffectAndNeverSentAgain() async throws {
        let closed = try OpenAgainVectors.ask("get-closed")
        let client = OpenAgainComputer(reply: try OpenAgainVectors.result("reopen-answer"), record: try OpenAgainVectors.result("get-reopened"), losesReply: true)
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(closed)
        await model.refreshParkingAvailability(requestID: closed.requestID)
        #expect(await model.openAgain(.open(note: nil), for: closed))
        #expect(await client.lookups == ["open-effect:ask.reopen"])
        #expect(await client.tracked.count == 1)
    }

    @Test func thePageSaysWhyADecisionStaysClosed() async throws {
        var closed = try OpenAgainVectors.ask("get-closed")
        closed.reopenable = nil
        let model = AskListViewModel(client: OpenAgainComputer())
        await model.refreshParkingAvailability(requestID: closed.requestID)
        #expect(!page(model, closed).pageSections.contains { $0.id == .openAgain }, "a computer that can't do it says nothing about it")
        for (code, words) in [("hire", "A decision about a Fonso can't be opened again."), ("consent", "A decision about a permission can't be opened again."),
                              ("later", "This question can't be opened again.")] {
            closed.reopenBlocked = code
            let page = page(model, closed)
            #expect(UIKitComparison.visibleTexts(in: page.view).contains(words))
            #expect(button("Open again", on: page) == nil && button("Park for later", on: page) == nil)
        }
    }

    // MARK: Who opened it

    @Test func aFonsoCanOpenItsOwnQuestionAgain() throws {
        let ask = try OpenAgainVectors.ask("get-reopened-by-asker")
        let texts = UIKitComparison.visibleTexts(in: page(AskListViewModel(client: OpenAgainComputer()), ask).view)
        #expect(texts.contains { $0.hasSuffix(" opened this question again · 5m") })
        #expect(texts.contains("We can ship now.") && texts.contains("It had been dismissed without an answer."))
        #expect(!texts.contains("Your earlier answer"))
    }

    @Test func aFormOpensAsANewRoundWithoutADefaultOutcome() throws {
        var ask = try OpenAgainVectors.ask("get-reopened-form")
        #expect(AskForm.currentRound(of: ask)?.round == 2 && AskForm.earlierRounds(of: ask).count == 1)
        ask.defaultDecision = "Keep the existing name"
        let sections = page(AskListViewModel(client: OpenAgainComputer()), ask).pageSections
        #expect(sections.contains { $0.id == .form } && !sections.contains { $0.id == .defaultDecision })
    }

    @Test(.enabled(if: TestRenders.isEnabled))
    func renderOpeningAgain() async throws {
        let folder = try #require(try TestRenders.folder("ask-open-again"))
        let closed = try OpenAgainVectors.ask("get-closed")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = OpenAgainComputer(reply: try OpenAgainVectors.result("reopen-answer"), record: try OpenAgainVectors.result("get-reopened"))
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            let model = environment.projects.askEngine
            await model.refreshParkingAvailability(requestID: closed.requestID)
            let screen = AskRecordScreen(requestID: closed.requestID, engine: model, initial: closed, environment: environment,
                activity: UserActivityMonitor(), sceneState: .foregroundInactive, now: { now })
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = screen
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            let detail = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
            func capture(_ state: String) throws {
                window.layoutIfNeeded()
                try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(state)\(style == .dark ? "-dark" : "").png"))
            }
            try capture("1-closed")
            detail.openAgainDraft = "I tapped the wrong option."
            try capture("2-note")
            #expect(await model.openAgain(.open(note: "I tapped the wrong option."), for: closed))
            detail.refreshContent()
            try capture("3-open")
        }
    }
}

private enum OpenAgainVectors {
    static let servedAt: Int64 = 1_700_000_000_000

    static func sample(_ name: String) throws -> [String: Any] {
        // The recordings put a word in the place of each time that the computer gave.
        let json = try String(contentsOf: TestFolders.fixtures.appendingPathComponent("ask-open-again-v1/\(name).json"), encoding: .utf8)
            .replacingOccurrences(of: #""<served-at>""#, with: String(servedAt))
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    static func result(_ name: String) throws -> Data {
        let reply = try #require(try sample(name)["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    static func ask(_ name: String) throws -> AskRequest { try JSONDecoder().decode(AskRequest.self, from: result(name)) }

    static func refusal(_ name: String) throws -> ManagementCallError {
        let reply = try #require(try sample(name)["reply"] as? [String: Any])
        let detail = try reply["detail"].map { try JSONDecoder().decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: $0)) }
        return ManagementCallError(message: try #require(reply["message"] as? String), code: try #require(reply["code"] as? String), detail: detail)
    }
}

private actor OpenAgainComputer: ManagementClient {
    struct Call: Sendable { let method: String; let params: [String: any Sendable] }

    private let reply: Data
    private let refusal: ManagementCallError?
    private let record: Data
    private let losesReply: Bool
    private let offersReopening: Bool
    private(set) var tracked: [Call] = []
    private(set) var lookups: [String] = []

    init(reply: Data = Data(), refusal: ManagementCallError? = nil, record: Data = Data("null".utf8), losesReply: Bool = false, offersReopening: Bool = true) {
        self.reply = reply
        self.refusal = refusal
        self.record = record
        self.losesReply = losesReply
        self.offersReopening = offersReopening
    }

    func isOperationAvailable(_ operation: String) async -> Bool { operation != FedOperation.askReopen.rawValue || offersReopening }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            return try FedManagementClient.decodeReply(body: Data("{\"result\":".utf8) + record + Data("}".utf8), method: method)
        case FedOperation.askListPendingForUser.rawValue: return Data("[]".utf8)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        tracked.append(.init(method: method, params: params))
        if let refusal { throw ManagementTrackedCallError(effect: nil, underlying: refusal) }
        if losesReply { throw ManagementTrackedCallError(effect: "open-effect", underlying: URLError(.networkConnectionLost)) }
        return .init(body: reply, effect: nil)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append("\(effect):\(method)")
        return reply
    }
}
