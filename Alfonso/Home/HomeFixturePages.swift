#if DEBUG
import SubcChatAskSupport
import UIKit

/// The same agents populate the shell preview and the live-update demo fleet.
struct HomeFixtureAgent: Sendable {
    private static let statusLines = [
        "The first layout is ready. I’m checking the smaller window next.",
        "The review is complete. The next step can start when you’re ready.",
        "Comparing the two drafts. The shorter one keeps the important details.",
        "Waiting on your answer before I update the shared notes.",
    ]
    static let all = (0..<12).map { Self(index: $0) }
    static let stageSampleKinds: [AvatarStageCast.Kind] = [
        .robotV1, .wildV3, .wildPlusV1, .pixelCritterV1, .sproutV1, .knittedToyV1,
    ]
    let index: Int
    var id: String { "agent-\(index)" }
    var name: String { "Alfonso \(index)" }
    var working: Bool { index.isMultiple(of: 3) }
    var statusText: String { Self.statusLines[index % Self.statusLines.count] }

    var identity: [String: Any] {
        ["agentId": id, "displayName": name, "tag": id, "role": "assistant", "labels": [String]()]
    }

    func status(session: String) -> [String: Any] {
        ["agentId": id, "activity": working ? "busy" : "idle",
         "residence": ["harness": "chat", "state": "active", "session": session],
         "board": ["statusText": statusText, "statusState": working ? "working" : "idle"]]
    }
}

/// Supplies both shells with the real board and chat using offline replies.
@MainActor
final class HomeFixturePages: HomePageProviding {
    let attention = AttentionModel()
    var filter = FleetFilter()
    private(set) var summaries: [String: PadAgentSummary] = [:]
    private let client: Client
    private let heldChatRead: Bool
    private var chats: [String: AlfonChatViewController] = [:]
    private var appearances: [String: UIImage] = [:]
    private var rows: [String: AgentFleetRow] = [:]

    init(heldChatRead: Bool = false) {
        self.heldChatRead = heldChatRead
        client = Client(heldChatRead: heldChatRead)
    }

    func prepare(items: [DockItem]) {
        guard rows.isEmpty else { return }
        let now = Date.now
        appearances = Dictionary(uniqueKeysWithValues: items.compactMap { item in item.avatar.map { (item.agentID, $0) } })
        for agent in HomeFixtureAgent.all {
            let json = agent.identity.merging(agent.status(session: agent.id)) { _, status in status }
            if let data = try? JSONSerialization.data(withJSONObject: json),
               let row = try? JSONDecoder().decode(AgentFleetRow.self, from: data) {
                rows[agent.id] = row
                summaries[agent.id] = PadAgentSummary(
                    state: AgentPagePresentation.stateLine(for: row, now: now), isWorking: agent.working,
                    status: agent.statusText)
            }
        }

        let questions = [
            "Should I share the shorter draft, or keep the background section?",
            "May I replace the old screenshots in the review notes?",
            "Does the summary need one more example before it goes out?",
            "Which of the two layouts should I use for the narrow window?",
        ]
        let time = Int64(now.timeIntervalSince1970 * 1_000)
        attention.askGroups = [(3, 1), (4, 1), (8, 2)].map { index, count in
            let id = "agent-\(index)"
            let items = (0..<count).map { offset in
                AgentPagePresentation.NeedsYouItem(
                    source: .ask(requestID: "fixture-\(index)-\(offset)"), question: questions[(index + offset) % questions.count],
                    options: [], isBlocking: index == 3, isHardToUndo: false,
                    raisedAtMs: time - Int64((index + offset) * 600_000))
            }
            return AgentPagePresentation.NeedsYouGroup(agentID: id, name: "Alfonso \(index)", items: items)
        }
        attention.faces = appearances
    }

    func boardController(for agentID: String) -> UIViewController {
        guard let row = rows[agentID] else { return UIViewController() }
        let source = AgentPageSource(row: row, client: client)
        source.update(row: row, needsYou: nil, creature: appearances[agentID])
        return AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
    }

    func chatController(for agentID: String) -> UIViewController {
        if let chat = chats[agentID] { return chat }
        let session = heldChatRead ? "shell-reference-\(UUID())" : "pad-fixture-\(agentID)"
        let chat = AlfonChatViewController(
            agentLabel: rows[agentID]?.displayName ?? "Fonso", session: session,
            sender: Sender(), client: client, harness: ConversationHarness.chat, levelWiring: .fixture(level: nil), isForeground: { true })
        chat.composerIdentityAvatar = appearances[agentID]
        chats[agentID] = chat
        return chat
    }

    func detailsController(for agentID: String) -> UIViewController {
        guard let row = rows[agentID] else { return UIViewController() }
        let source = AgentPageSource(row: row, client: client)
        source.update(row: row, needsYou: nil, creature: appearances[agentID])
        return AgentDetailsPageController(source: source)
    }

    private actor Sender: AlfonChatSender {
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ message: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            .delivered
        }
    }

    private actor Client: ManagementClient {
        private static let list = FixtureChatList(messages: [
            .person("Can you compare the two versions before we share them?"),
            .reply("The shorter draft retains the examples and removes details that already live in the notes. It should be easier to read at a glance."),
            .person("What still needs checking?"),
            .reply("The layout in a narrow window. Once that’s checked, I’ll share the draft for review."),
        ])
        let heldChatRead: Bool

        init(heldChatRead: Bool) { self.heldChatRead = heldChatRead }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            guard method == FedOperation.sessionChatWatch.rawValue else {
                throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
            }
            if heldChatRead { try await Task.sleep(for: .seconds(60)) }
            return try Self.list.watch(params: params)
        }

        func isOperationAvailable(_ method: String) async -> Bool { true }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if heldChatRead, method != FedOperation.boardState.rawValue {
                // Leave the neighbouring chat waiting for its first read
                // while the board finishes loading.
                try await Task.sleep(for: .seconds(60))
            }
            let now = Int64(Date.now.timeIntervalSince1970 * 1_000)
            let response: [String: Any] = [
                "roomId": "fixture", "sessionId": "fixture", "vocabulary": "v1", "servedSeq": 1,
                "lanes": ["status"], "blocks": [],
                "laneBlocks": [
                    ["id": "ln_layout", "title": "Check the smaller window", "updatedAtMs": now - 3_600_000,
                     "status": "The grid and desk are ready for a final layout check.", "items": [
                        ["id": "first", "state": "done", "text": "Compare the two layouts"],
                        ["id": "second", "state": "active", "text": "Check the narrow window"],
                        ["id": "third", "state": "pending", "text": "Share the review notes"],
                     ]],
                    ["id": "ln_notes", "title": "Prepare the review notes", "updatedAtMs": now - 7_200_000,
                     "status": "The shorter draft keeps the examples and points to the background.", "items": [
                        ["id": "draft", "state": "done", "text": "Draft the summary"],
                        ["id": "recheck", "state": "active", "text": "Review the examples"],
                     ]],
                ],
            ]
            return try JSONSerialization.data(withJSONObject: response)
        }
    }
}
#endif
