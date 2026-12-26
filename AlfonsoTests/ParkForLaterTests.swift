import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ParkForLaterTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let note = "Waits on the pricing decision."

    @Test(arguments: ["keep-with-note", "keep-without-note", "clear"])
    func mutationUsesThePinnedRequestAndDecodesItsReply(sample: String) async throws {
        let vector = try ParkingVectors.sample(sample)
        let client = ParkingComputer(parkReply: try ParkingVectors.result(vector))
        let change: AskParkingChange = switch sample {
        case "clear": .unpark
        case "keep-with-note": .park(note: note)
        default: .park(draft: "  ")
        }
        let reply = try await client.changeAskParking(requestID: ParkingVectors.id, change: change)
        #expect(reply.id == ParkingVectors.id)
        #expect(reply.mark?.atMs == (sample == "clear" ? nil : ParkingVectors.parkedAt))
        #expect(reply.mark?.note == (sample == "keep-with-note" ? note : nil))
        let sent = try #require(await client.tracked.first)
        let params = try FedManagementClient.wireParams(sent.params, harness: "phone", sessionID: "test", callerDirectory: "fixture",
                                                        method: sent.method)
        let wireParams = try JSONSerialization.jsonObject(with: params.jsonData())
        #expect(["method": sent.method, "params": wireParams] as NSDictionary == vector["request"] as? NSDictionary)
        #expect(FedOperation.askKeepForLater.isMutation)
    }

    @Test(arguments: ["refused-not-open", "refused-not-user"])
    func refusalsUseTheCodeAndNotTheDaemonMessage(sample: String) async throws {
        let vector = try ParkingVectors.sample(sample)
        let reply = try #require(vector["reply"] as? [String: String])
        let code = try #require(reply["code"])
        let client = ParkingComputer(refusal: ManagementCallError(message: try #require(reply["message"]), code: code))
        let ask = try ParkingVectors.open()
        let model = AskListViewModel(client: client)
        await model.refreshParkingAvailability(requestID: ask.requestID)
        #expect(await model.changeParking(.park(note: nil), for: ask) == false)
        if sample == "refused-not-open" {
            #expect(model.status == .failed("This question is already answered or closed."))
        } else {
            #expect(model.status == .failed("Couldn't park it"))
        }
        #expect(await client.lookups.isEmpty)
    }

    @Test func lostReplyIsReadByEffectWithoutResending() async throws {
        let client = ParkingComputer(parkReply: try ParkingVectors.result("keep-with-note"), loseParkReply: true)
        let ask = try ParkingVectors.open()
        let model = AskListViewModel(client: client)
        await model.refreshParkingAvailability(requestID: ask.requestID)
        #expect(await model.changeParking(.park(note: note), for: ask))
        #expect(model.liveRecord(for: ask.requestID)?.appParkMark?.note == note)
        #expect(await client.lookups == ["park-effect:ask.keep_for_later"])
        #expect(await client.tracked.count == 1)
    }

    @Test func noteLimitCountsUnicodeScalarsWithoutBreakingACharacter() {
        let full = String(repeating: "a", count: 199)
        let accented = "e\u{301}"
        #expect(AskParkingChange.limitedNote(full + accented) == full)
        #expect(AskParkingChange.limitedNote(full + "a" + "b") == full + "a")
    }

    @Test func readAndPendingSamplesKeepTheMarkThroughTheProductionDecoders() async throws {
        let client = ParkingComputer()
        await client.setReads(record: try ParkingVectors.result("get-kept"), pending: try ParkingVectors.result("pending-kept"))
        let detail = try #require(try await client.ask(requestID: ParkingVectors.id))
        let list = try await client.pendingAsks()
        #expect(list.unreadable.isEmpty)
        #expect(list.asks.count == 1)
        for ask in [detail] + list.asks {
            #expect(ask.requestID == ParkingVectors.id && ask.isPending)
            #expect(ask.appParkMark == .init(atMs: ParkingVectors.parkedAt, note: note))
        }
    }

    @Test func sameRevisionParkAndClearUpdateThePendingRowAndAnOpenDetail() async throws {
        let marked = try ParkingVectors.result("get-kept")
        var object = try #require(JSONSerialization.jsonObject(with: marked) as? [String: Any])
        object.removeValue(forKey: "kept_for_later")
        let clear = try JSONSerialization.data(withJSONObject: object)
        let opened = try JSONDecoder().decode(AskRequest.self, from: clear)
        let client = ParkingComputer()
        let model = AskListViewModel(client: client)
        func serveList(_ record: Data) async {
            await client.setReads(record: record, pending: Data("[".utf8) + record + Data("]".utf8))
            await model.refresh()
        }
        await serveList(clear)
        await serveList(marked)
        let parked = try #require(model.asks.first)
        #expect(parked.revision == opened.revision && parked.updatedAtMs == opened.updatedAtMs)
        #expect(parked.appParkMark?.note == note)
        #expect(model.currentRecord(opened: opened, detail: nil).appParkMark == parked.appParkMark)
        await serveList(clear)
        #expect(model.asks.count == 1 && model.asks.first?.keptForLater == nil)
        #expect(model.currentRecord(opened: parked, detail: parked).keptForLater == nil)

        await client.setReads(record: marked, pending: Data("[]".utf8))
        #expect(await model.loadDetail(requestID: ParkingVectors.id)?.appParkMark?.note == note)
        #expect(model.asks.first?.appParkMark?.note == note)
        object["kept_for_later"] = NSNull()
        await client.setReads(record: try JSONSerialization.data(withJSONObject: object), pending: Data("[]".utf8))
        let unparked = try #require(await model.loadDetail(requestID: ParkingVectors.id))
        #expect(unparked.keptForLater == nil && unparked.isPending)
        #expect(model.asks.first?.keptForLater == nil)
    }

    @Test func noteStepCancelParkAndUnparkKeepAnsweringAvailable() async throws {
        let client = ParkingComputer(parkReply: try ParkingVectors.result("keep-with-note"))
        let model = AskListViewModel(client: client)
        let ask = try ParkingVectors.open()
        let page = AskDetailView(model: model, ask: ask, sceneState: .foregroundInactive, now: { now })
        page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        func button(_ title: String) -> AskPageButton? {
            descendants(page.view).compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel == title }
        }
        #expect(button("Park for later") == nil)
        await model.refreshParkingAvailability(requestID: ask.requestID)
        page.refreshContent()
        page.view.layoutIfNeeded()
        try #require(button("Park for later")).sendActions(for: .touchUpInside)
        #expect(button("Dismiss this ask") != nil)
        #expect(button("Park for later")?.isEnabled == true, "A note is optional")
        let editor = try #require(page.mentionEditors["park-note"])
        #expect(editor.editor.accessibilityIdentifier == "ask-park-note")
        #expect(editor.text.isEmpty)
        editor.onChange?(String(repeating: "a", count: 201))
        #expect(page.parkDraft?.count == 200)
        try #require(button("Cancel")).sendActions(for: .touchUpInside)
        #expect(page.parkDraft == nil)
        #expect(await client.tracked.isEmpty)
        try #require(button("Park for later")).sendActions(for: .touchUpInside)
        editor.text = note
        try #require(button("Park for later")).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { button("Unpark")?.isEnabled == true })
        #expect(button("Park for later") == nil)
        #expect(button("Dismiss this ask") != nil)
        #expect(page.pageSections.contains { $0.id == .freeText })
        #expect(UIKitComparison.visibleTexts(in: page.view).contains("Parked for later · 5d"))
        #expect(UIKitComparison.visibleTexts(in: page.view).contains(note))
        await client.setParkReply(try ParkingVectors.result("clear"))
        try #require(button("Unpark")).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { button("Park for later") != nil && button("Unpark") == nil })
        #expect(await client.tracked.last?.params["note"] is NSNull)
    }

    @Test func parkedAsksListLastAndDoNotCountInDockAgentOrBell() async throws {
        var ask = try JSONDecoder().decode(AskRequest.self, from: ParkingVectors.result("get-kept"))
        ask.askedAt = ParkingVectors.parkedAt
        let source = try await BoardUITestComputer(lanes: [], agents: ["agent"]).source()
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: FleetTestReplies.data([
            "agentId": "agent", "role": "assistant", "pendingAskCount": 3,
            "residence": ["harness": "opencode", "state": "active", "session": ask.askerSessionID ?? ""],
        ]))
        let index = AgentPagePresentation.AttentionIndex(rows: [row], asks: [ask], consents: [])
        let dock = HomeFleetAssembler.assemble(rows: [row], pendingAsks: [ask], attentionIndex: index,
            activeID: "agent", filter: FleetFilter(), face: { _ in nil })
        #expect(dock.dockItems.first?.waitingCount == 0, "A known parked ask must not revive the fleet fallback count")
        let item = try #require(index.needsYou(agentID: "agent")?.first)
        #expect(item.parkMark?.listNote == "Your note: Waits on the pricing decision.")
        let open = AgentPagePresentation.NeedsYouItem(source: .ask(requestID: "open"), question: "Can we ship?", options: [],
            isBlocking: false, isHardToUndo: false, raisedAtMs: 1_700_000_000_000)
        let ordered = AgentPagePresentation.ordered([item, open])
        #expect(ordered.map(\.id) == [open.id, item.id])
        let bell = AttentionModel()
        bell.askGroups = [.init(agentID: "agent", name: "Agent", items: [item, open])]
        #expect(bell.count(for: .asks) == 1)
        #expect(bell.shownAskGroups(parked: true).first?.items == [item])
        bell.askGroups = [.init(agentID: "agent", name: "Agent", items: [item])]
        #expect(bell.askCount == 0 && bell.hasAsks)

        source.update(row: row, needsYou: ordered, creature: nil)
        let input = source.boardInput(width: 366, category: .large, defaults: .standard)
        let board = await AgentBoardRowPreparer().prepare(input, now: now)
        let heading = try #require(board.rows.first { $0.id == .heading("needs-you") })
        #expect(heading.pieces.contains { piece in
            if case .text("1", _, _, _, _, _) = piece.content { return true }
            if case .label("1", _, _, _, _, _) = piece.content { return true }
            return false
        })
        #expect(board.rows.compactMap { $0.note?.item.id } == [open.id, item.id])
        if let folder = try TestRenders.folder("park-for-later-phone") {
            try await renderLists(bell: bell, items: ordered, source: source, folder: folder)
        }
    }

    private func renderLists(bell: AttentionModel, items: [AgentPagePresentation.NeedsYouItem],
                             source: AgentPageSource, folder: URL) async throws {
        let open = AgentPagePresentation.NeedsYouItem(source: .ask(requestID: "other"), question: "Which release window works for you?",
            options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: 1_699_827_200_000)
        let visible = AgentPagePresentation.ordered(items + [open])
        bell.askGroups = [.init(agentID: "agent", name: "Agent", items: visible)]
        bell.tab = .asks
        let environment = AppEnvironment(managementClient: ParkingComputer(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let clock = AttentionClock(now: { now }, sleep: { try await Task.sleep(for: $0) })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let presenter = UIViewController()
        presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        let sheet = AttentionSheetController(model: bell, environment: environment, activity: UserActivityMonitor(),
                                             sceneState: .foregroundInactive, clock: clock)
        await withCheckedContinuation { continuation in presenter.present(sheet, animated: false) { continuation.resume() } }
        let bellCapture = try UIKitComparison.capture(window)
        #expect(bellCapture.accessibility.count { $0.label == "Agent" && ($0.traits & UIAccessibilityTraits.header.rawValue) != 0 } == 1)
        await withCheckedContinuation { continuation in presenter.dismiss(animated: false) { continuation.resume() } }
        source.update(row: source.row, needsYou: visible, creature: nil)
        let board = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
        window.rootViewController = board
        try #require(await WatchTestSupport.eventually { board.preparationSettled && board.rowIDs.contains(.note(items.last?.id ?? "")) })
        let agentPNG = try UIKitComparison.capture(window).png
        let bellImage = try #require(UIImage(data: bellCapture.png, scale: UIKitComparison.renderScale))
        let agentImage = try #require(UIImage(data: agentPNG, scale: UIKitComparison.renderScale))
        let combined = UIGraphicsImageRenderer(size: CGSize(width: bellImage.size.width,
            height: bellImage.size.height + agentImage.size.height)).image { _ in
            bellImage.draw(at: .zero)
            agentImage.draw(at: CGPoint(x: 0, y: bellImage.size.height))
        }
        try #require(combined.pngData()).write(to: folder.appendingPathComponent("asks-list.png"))
    }

    @Test(.enabled(if: TestRenders.isEnabled))
    func renderAskParkingStates() async throws {
        let ask = try ParkingVectors.open()
        let folder = try #require(try TestRenders.folder("park-for-later-phone"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let phone = CGRect(x: 0, y: 0, width: 402, height: 874)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = ParkingComputer(parkReply: try ParkingVectors.result("keep-with-note"))
            let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
            let model = environment.projects.askEngine
            await model.refreshParkingAvailability(requestID: ask.requestID)
            let screen = AskRecordScreen(requestID: ask.requestID, engine: model, initial: ask, environment: environment,
                activity: UserActivityMonitor(), sceneState: .foregroundInactive, now: { now })
            window.frame = phone
            window.overrideUserInterfaceStyle = style
            window.rootViewController = screen
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            let detail = try #require(screen.children.compactMap { $0 as? AskDetailView }.first)
            let suffix = style == .dark ? "-dark" : ""
            func capture(_ state: String) throws {
                window.layoutIfNeeded()
                let scroll = detail.scroll
                let inset = scroll.adjustedContentInset
                window.frame.size.height = scroll.contentSize.height + inset.top + inset.bottom
                window.layoutIfNeeded()
                scroll.setContentOffset(CGPoint(x: -inset.left, y: -inset.top), animated: false)
                defer { window.frame = phone }
                try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent(state + suffix + ".png"))
            }
            try capture("ask-keep-button-full")
            detail.parkDraft = note
            try capture("ask-keep-note-full")
            try #require(await model.changeParking(.park(note: note), for: ask))
            detail.refreshContent()
            try capture("ask-kept-full")
        }
    }

    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
}

private enum ParkingVectors {
    static let id = "ask-keep-example"
    static let parkedAt: Int64 = 1_699_568_000_000

    static func sample(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-keep-for-later-v1/\(name).json")
        // The vector replaces server-generated timestamps and watch watermarks.
        let json = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: #""<served-at>""#, with: String(parkedAt))
            .replacingOccurrences(of: #""<watch-seq>""#, with: "1")
            .replacingOccurrences(of: "<watch-incarnation>", with: "parking-vectors")
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    static func result(_ name: String) throws -> Data { try result(sample(name)) }

    static func result(_ vector: [String: Any]) throws -> Data {
        let reply = try #require(vector["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }

    static func open() throws -> AskRequest {
        LiveUpdateTestRecords.decode(LiveUpdateTestRecords.pending(id: id))
    }
}

private actor ParkingComputer: ManagementClient {
    struct Call: Sendable { let method: String; let params: [String: any Sendable] }

    private var parkReply: Data
    private let refusal: ManagementCallError?
    private let loseParkReply: Bool
    private var record = Data("null".utf8)
    private var pending = Data("[]".utf8)
    private(set) var tracked: [Call] = []
    private(set) var lookups: [String] = []

    init(parkReply: Data = Data(), refusal: ManagementCallError? = nil, loseParkReply: Bool = false) {
        self.parkReply = parkReply
        self.refusal = refusal
        self.loseParkReply = loseParkReply
    }

    func setParkReply(_ reply: Data) { parkReply = reply }

    func setReads(record: Data, pending: Data) {
        self.record = record
        self.pending = pending
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue, FedOperation.askListPendingForUser.rawValue:
            let result = method == FedOperation.askGet.rawValue ? record : pending
            return try FedManagementClient.decodeReply(body: Data("{\"result\":".utf8) + result + Data("}".utf8), method: method)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        tracked.append(.init(method: method, params: params))
        if let refusal { throw ManagementTrackedCallError(effect: nil, underlying: refusal) }
        if loseParkReply { throw ManagementTrackedCallError(effect: "park-effect", underlying: URLError(.networkConnectionLost)) }
        return .init(body: parkReply, effect: nil)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append("\(effect):\(method)")
        return parkReply
    }
}
