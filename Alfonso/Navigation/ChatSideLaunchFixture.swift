#if DEBUG
import UIKit

@MainActor
final class ChatSideLaunchFixture: UIViewController {
    static let argument = "-chat-side-profile-fixture"
    static let agentName = "Finch"
    static let harness = "opencode"
    static let session = "chat-side-fixture"

    enum Surface: String { case details, search, conversation }

    private let surface: Surface
    private var started = false

    init(arguments: [String]) {
        let value = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first }
        surface = value.flatMap(Surface.init(rawValue:)) ?? .details
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window else { return }
        started = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await measure(in: window) }
    }

    private func measure(in window: UIWindow) async {
        let url = URL.documentsDirectory.appendingPathComponent("chat-side-\(surface.rawValue).txt")
        var lines: [String] = []
        do {
            for index in 1...5 {
                let label: String
                let makePage: () -> UIViewController
                switch surface {
                case .details:
                    let (steps, context) = try await Self.detailsStores(.populated)
                    guard steps.steps.count == 50, case .managed = context.breakdown else { throw URLError(.cannotParseResponse) }
                    label = "System prompt"
                    makePage = { Self.detailsPage(steps, context) }
                case .search:
                    let search = Self.searchModel(.populated)
                    await search.search("plan")
                    guard search.hits.count == 200 else { throw URLError(.cannotParseResponse) }
                    label = "Finch, Time unknown, The plan for the first report is ready."
                    makePage = { Self.searchPage(search, query: "plan") }
                case .conversation:
                    label = PeerMessageTime.label(1_780_000_000_000 + 25 * 60_000)
                    makePage = { Self.peerPage(.populated, focus: "peer-25") }
                }
                let sample = try await ScreenOpenProbe.measure(in: window, contentLabel: label) {
                    let page = makePage()
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                lines.append("\(surface.rawValue) open \(index): content \(sample.contentShows * 1_000) ms; longest iteration \(sample.longestIteration * 1_000) ms")
                await withCheckedContinuation { continuation in dismiss(animated: false) { continuation.resume() } }
            }
        } catch {
            lines.append("\(error)")
            lines.append("Visible labels: \(WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel).prefix(40))")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func detailsPage(_ steps: SessionCacheSteps? = nil, _ context: SessionContextReads? = nil,
                            agents: DetailsAgents? = nil) -> UIViewController {
        let route = DetailsRoute(computerKey: nil, harness: harness, session: session, runner: harness,
                                 agentName: agentName, tint: .neutral, agentID: agents?.source.agentID, requestedTab: .context)
        return DetailsScreen(route: route, steps: steps, context: context,
                             now: { Date(timeIntervalSince1970: 1_800_000_000) }, agents: agents)
    }

    static func peerPage(_ state: Reading, focus: String = "") -> UIViewController {
        let route = PeerThreadRoute(computerKey: nil, agentID: "finch-fixture", otherAgentID: "kite-fixture",
                                   agentName: agentName, otherName: "Kite", messageID: focus)
        return PeerThreadPage(route: route, client: Client(state: state), openAgent: {})
    }

    static func searchPage(_ model: ChatHistorySearch, query: String) -> UIViewController {
        ChatHistorySearchScreen(search: model, agentName: agentName, openNewest: {}, initialQuery: query,
                                now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    static func anchorPage(_ state: Reading) -> UIViewController {
        let reader = ChatSearchAnchorReader(client: Client(state: state), harness: harness, session: session, messageID: "hit-1")
        return ChatSearchAnchorScreen(reader: reader, agentName: agentName, openNewest: {})
    }

    static func searchModel(_ state: Reading) -> ChatHistorySearch {
        ChatHistorySearch(client: Client(state: state), runner: harness, harness: harness,
                          session: session, availability: ChatSearchAvailability())
    }

    static func detailsStores(_ state: Reading) async throws -> (SessionCacheSteps, SessionContextReads) {
        let contextData = state == .populated ? try longContextReply() : nil
        let client = Client(state: state, contextData: contextData)
        let steps = SessionCacheSteps(client: client, harness: harness, session: session)
        let context = SessionContextReads(client: client, runner: harness, harness: harness, session: session)
        guard state != .loading else { return (steps, context) }
        let follow = Task { await steps.run() }
        defer { follow.cancel() }
        try await waitUntil { steps.state != .loading }
        if state != .contextLoading {
            context.noteSteps(steps.steps)
            let read = Task { await context.run() }
            defer { read.cancel() }
            try await waitUntil { context.breakdown != .loading }
        }
        return (steps, context)
    }

    private static func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw URLError(.timedOut)
    }

    private static func longContextReply() throws -> Data {
        // The profiling script supplies the sample in Documents because Release omits mock resources.
        let local = URL.documentsDirectory.appendingPathComponent("token-breakdown-long.json")
        let data = try FileManager.default.fileExists(atPath: local.path) ? Data(contentsOf: local)
            : CreaturePanelMock.Sample.tokenBreakdownLong.data()
        guard let sample = try JSONSerialization.jsonObject(with: data) as? [String: Any], let response = sample["response"] else {
            throw URLError(.cannotParseResponse)
        }
        return try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: response), method: FedOperation.sessionDataRead.rawValue)
    }

    enum Reading {
        case loading, empty, populated, failed, unavailable, notPermitted, cannotFilter
        case contextLoading, contextFailed, contextUnavailable, unmanaged, more, short, shortMore
    }
}

extension ChatSideLaunchFixture {
    actor Client: ManagementClient {
        /// The chat that a worker's transcript shows.
        static let list = FixtureChatList(messages: [
            .person("Can you check the report?"),
            .reply("The **plan** is ready.\n\nThe next report includes the totals and the notes."),
        ])
        let state: Reading
        let contextData: Data?

        init(state: Reading, contextData: Data? = nil) {
            self.state = state
            self.contextData = contextData
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            guard method != FedOperation.usageStepsContext.rawValue else { return false }
            return method != FedOperation.usageStepsSubscribe.rawValue &&
                !(method == FedOperation.usageStepsRead.rawValue && state == .unavailable)
        }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            guard method == FedOperation.sessionChatWatch.rawValue else {
                throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
            }
            if state == .loading { try await Task.sleep(for: .seconds(300)) }
            if state == .failed { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
            return try Self.list.watch(params: params)
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if state == .loading { try await Task.sleep(for: .seconds(300)) }
            switch method {
            case FedOperation.usageCacheSteps.rawValue:
                let count = state == .empty ? 0 : 50
                let rows: [[String: Any]] = (0..<count).map { index in
                    let bust = index % 5 == 3
                    return ["step_ref": "step-\(index)", "cursor": index + 1,
                            "occurred_at_ms": 1_780_000_000_000 + index * 60_000,
                            "verdict": bust ? "bust" : "stable", "cache_read": bust ? 31_450 : 570_210,
                            "input": 20_611, "cache_write": 5_830, "output": 381, "prompt": 596_651,
                            "retention": bust ? 0.23 : 0.99, "prompt_dropped": bust,
                            "provider": "openai", "model": "gpt-6.1-sol"]
                }
                return try wire(["harness": "opencode", "session": "chat-side-fixture", "steps": rows,
                                 "earlier_steps": false, "undated_steps": 0], method: method)
            case FedOperation.usageStepsRead.rawValue:
                if state == .notPermitted { throw ManagementCallError(message: "fixture", code: "not_permitted") }
                if state == .cannotFilter { throw ManagementCallError(message: "fixture", code: "malformed") }
                if state == .failed { throw URLError(.notConnectedToInternet) }
                return try wire(["rows": [], "next": NSNull(), "through": "c0000110"], method: method)
            case FedOperation.sessionDataRead.rawValue:
                if state == .contextUnavailable { throw ManagementCallError(message: "fixture", code: "not_permitted") }
                if state == .contextFailed { throw URLError(.notConnectedToInternet) }
                if let contextData { return contextData }
                return Data(#"{"row":{"managed":{"value":false},"parts":[]}}"#.utf8)
            case FedOperation.contextSearch.rawValue:
                if state == .failed { throw URLError(.notConnectedToInternet) }
                if state == .unavailable { throw ManagementCallError(message: "fixture", code: "session_not_found") }
                let count = state == .empty ? 0 : state == .short ? 2 : 200
                let start = params["cursor"] == nil ? 1 : count + 1
                let scope = ["runner": "opencode", "harness": "opencode", "session": "chat-side-fixture"]
                let hits: [[String: Any]] = (start..<(start + count)).map { index in
                    ["session": scope, "message_id": "hit-\(index)", "role": index.isMultiple(of: 2) ? "user" : "assistant",
                     "snippet": index == 1 ? "The **plan** for the first report is ready." : "The plan for report \(index) has an outline and next steps.",
                     "source": "message", "match_ranges": index == 1 ? [[6, 10]] : [[4, 8]]]
                }
                var reply: [String: Any] = ["hits": hits]
                if state == .more && start == 1 { reply["next_cursor"] = "next" }
                return try JSONSerialization.data(withJSONObject: reply)
            // The messages around a search hit, which their page reads itself.
            case FedOperation.sessionChatRead.rawValue:
                if state == .failed { throw URLError(.notConnectedToInternet) }
                let entries: [[String: Any]] = [
                    ["id": "prompt", "kind": "person", "message": "prompt", "ordinal": 2, "place": "2.0", "rev": 1,
                     "content": ["text": "Can you check the report?"]],
                    ["id": "hit-1#0", "kind": "passage", "message": "hit-1", "ordinal": 3, "place": "3.0", "rev": 1,
                     "content": ["text": "The **plan** is ready.\n\nThe next report includes the totals and the notes.", "final": true] as [String: Any]],
                ]
                return try JSONSerialization.data(withJSONObject: ["log": "fixture", "asOf": 1, "view": "full", "entries": entries,
                    "stretches": [["from": "2.0", "before": "4.0"]]])
            case FedOperation.peerThread.rawValue:
                if state == .unavailable { throw ManagementCallError(message: "fixture", code: "not_permitted") }
                if state == .failed { throw URLError(.notConnectedToInternet) }
                let cursor = (params["before"] as? String).flatMap(Int.init)
                if state == .shortMore && cursor != nil { try await Task.sleep(for: .seconds(300)) }
                let newest = state == .short ? 4 : state == .shortMore ? 54 : 300
                // A page asked for around a message has that message in its middle.
                let around = (params["around"] as? String).flatMap { Int($0.dropFirst("peer-".count)) }
                let after = (params["after"] as? String).flatMap(Int.init)
                let end = cursor ?? min(newest, around.map { $0 + 24 } ?? after.map { $0 + 50 } ?? newest)
                let count = state == .empty ? 0 : min(state == .shortMore && cursor == nil ? 4 : after.map { end - $0 } ?? 50, end)
                let rows: [[String: Any]] = (0..<count).map { offset in
                    let index = end - offset
                    let own = index.isMultiple(of: 2)
                    return ["id": "peer-\(index)", "fromAgentId": own ? "finch-fixture" : "kite-fixture",
                            "toAgentId": own ? "kite-fixture" : "finch-fixture", "body": "Conversation message \(index).",
                            "sentAt": 1_780_000_000_000 + index * 60_000, "read": true,
                            "urgency": ["high", "normal", "low", "none"][index % 4]]
                }
                return try JSONSerialization.data(withJSONObject: ["messages": rows,
                    "next": count > 0 && end > count && after == nil ? String(end - count) as Any : NSNull(),
                    "newer": end < newest && cursor == nil ? String(end) as Any : NSNull()])
            default:
                throw URLError(.unsupportedURL)
            }
        }

        private func wire(_ result: [String: Any], method: String) throws -> Data {
            try FedManagementClient.decodeReply(
                body: JSONSerialization.data(withJSONObject: ["result": result]), method: method)
        }
    }
}
#endif
