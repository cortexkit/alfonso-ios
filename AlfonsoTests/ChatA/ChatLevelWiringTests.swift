import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ChatLevelWiringTests: AsyncPredicateTestWaits {
    @Test func homePicksSurviveChatRebuildAndRelaunchWithoutChangingAnotherAgent() async throws {
        let storage = try ChatLevelTestStorage()
        defer { storage.remove() }
        let first = "agent_level_a_\(UUID().uuidString)"
        let second = "agent_level_b_\(UUID().uuidString)"
        let client = ChatLevelFleetComputer(computerID: "north", harness: "opencode", sessions: [first: "a", second: "b"])
        let profileComputer = ProfileComputer(read: profileBytes(2), operations: [.userGet])
        let profile = UserProfileStore(computers: { [.init(id: "north", client: profileComputer)] })
        let home = makeHome(client, profile: profile, stores: storage.stores())
        let empty = "agent_level_waiting"
        _ = home.chatController(for: empty)
        let emptyWiring = try #require(home.chatLevelWiring(for: empty))
        #expect(!emptyWiring.gearEnabled)

        try #require(await home.pollOnce())
        let chatA = try #require(home.chatController(for: first) as? AlfonChatViewController)
        _ = home.chatController(for: second)
        let a = chatA.levelWiring
        let b = try #require(home.chatLevelWiring(for: second))
        #expect(a.agentID == first && b.agentID == second)
        #expect(a.level == "conversation" && b.level == "conversation")
        try pick("conversation", in: a)

        profile.refresh()
        try #require(await eventually { b.level == "activity" })
        #expect(a.level == "conversation")
        #expect(emptyWiring.level == "activity" && !emptyWiring.gearEnabled)

        await client.setSession("a-next", for: first)
        try #require(await home.pollOnce())
        let rebuilt = try #require(home.chatController(for: first) as? AlfonChatViewController)
        #expect(rebuilt !== chatA && rebuilt.session == "a-next")
        #expect(rebuilt.levelWiring.level == "conversation")
        #expect(home.chatLevelWiring(for: second) === b)

        await profileComputer.setRead(profileBytes(3))
        profile.refresh()
        try #require(await eventually { b.level == "everything" })
        #expect(rebuilt.levelWiring.level == "conversation")

        let relocated = ChatLevelFleetComputer(computerID: "south", harness: "claude-code", sessions: [first: "relocated"])
        let relaunchedProfile = UserProfileStore(computers: { [.init(id: "south", client: profileComputer)] })
        let relaunched = makeHome(relocated, profile: relaunchedProfile, stores: storage.stores())
        try #require(await relaunched.pollOnce())
        relaunchedProfile.refresh()
        try #require(await eventually { relaunchedProfile.profile?.user.computerSavviness == 3 })
        let reopened = try #require(relaunched.chatController(for: first) as? AlfonChatViewController)
        #expect(reopened.client.computerID == "south" && reopened.harness == "claude-code")
        #expect(reopened.levelWiring.agentID == first && reopened.levelWiring.level == "conversation")
    }

    /// How technical the person is sets a chat's level once, when they first see the chat. A chat that the home screen only prepared has none yet.
    @Test func aChatKeepsTheLevelItWasFirstSeenWith() async throws {
        let storage = try ChatLevelTestStorage()
        defer { storage.remove() }
        let seen = "agent_seen_\(UUID().uuidString)", prepared = "agent_prepared_\(UUID().uuidString)"
        let client = ChatLevelFleetComputer(computerID: "north", harness: "opencode", sessions: [seen: "a", prepared: "b"])
        let profileComputer = ProfileComputer(read: profileBytes(2), operations: [.userGet])
        let profile = UserProfileStore(computers: { [.init(id: "north", client: profileComputer)] })
        let home = makeHome(client, profile: profile, stores: storage.stores())
        try #require(await home.pollOnce())
        let chat = try #require(home.chatController(for: seen) as? AlfonChatViewController)
        _ = home.chatController(for: prepared)
        let other = try #require(home.chatLevelWiring(for: prepared))
        chat.loadViewIfNeeded()
        chat.showPage(true)
        defer { chat.showPage(false) }
        func kept() -> String { storage.stores().picks?.level(for: seen, computerSavviness: 3) ?? "" }
        #expect(chat.levelWiring.level == "conversation" && kept() == "everything", "nothing is kept before the profile is known")

        profile.refresh()
        try #require(await eventually { chat.levelWiring.level == "activity" && kept() == "activity" })
        await profileComputer.setRead(profileBytes(3))
        profile.refresh()
        try #require(await eventually { other.level == "everything" })
        #expect(chat.levelWiring.level == "activity")
        #expect(storage.stores().picks?.level(for: prepared, computerSavviness: 1) == "conversation")
    }

    @Test func pushedChatKeepsItsFirstAgentWhenTheDirectoryMovesOn() async throws {
        let storage = try ChatLevelTestStorage()
        defer { storage.remove() }
        let profile = UserProfileStore(computers: { [] })
        let directory = AgentCreatureDirectory()
        let screen = makeIsolatedConversationScreen {
            ConversationScreenController(label: "Worker", session: "old-chat",
                client: FixtureManagementClient(), harness: "broca", readOnly: true,
                levelWiring: ChatLevelWiring(agentID: nil, profile: profile, stores: storage.stores()),
                referenceDirectory: directory)
        }
        let wiring = screen.chat.levelWiring
        #expect(wiring.agentID == nil && !wiring.gearEnabled)
        #expect(wiring.makeSheet(agentName: "Worker") == nil)
        let project = ProjectInformation(id: "worker-project")
        directory.update([.init(agentID: "worker", name: "Worker", harness: "broca", session: "old-chat",
                                creature: nil, projectInformation: project)])
        try #require(await eventually { wiring.gearEnabled })
        #expect(wiring.agentID == "worker")
        #expect(screen.chat.linkScope.projectInformation == project)
        try pick("work", in: wiring)

        directory.update([.init(agentID: "worker", name: "Worker", harness: "broca", session: "new-chat", creature: nil)])
        try #require(await eventually { screen.chat.linkScope.projectInformation == nil })
        #expect(wiring.agentID == "worker" && wiring.gearEnabled && wiring.level == "work")

        directory.update([.init(agentID: "replacement", name: "Replacement", harness: "broca", session: "old-chat",
                                creature: nil, projectInformation: project)])
        try #require(await eventually { screen.chat.linkScope.projectInformation == project })
        #expect(wiring.agentID == "worker" && wiring.level == "work")
    }

    @Test func missingTableDisablesSheetEvenWithAnAgentID() throws {
        var failures = 0
        let table = ChatLevelsTable.load(readResource: { _ in Data() }, onFailure: { _ in failures += 1 })
        let profile = UserProfileStore(computers: { [] })
        let wiring = ChatLevelWiring(agentID: "agent", profile: profile, stores: .init(table: table))
        #expect(failures == 1)
        #expect(!wiring.gearEnabled && wiring.values == nil)
        #expect(wiring.makeSheet(agentName: "Agent") == nil)
    }

    private func makeHome(_ client: ChatLevelFleetComputer, profile: UserProfileStore,
                          stores: ChatLevelWiring.Stores) -> HomeShellLiveCoordinator {
        let home = HomeShellLiveCoordinator(client: client, outbox: .scratch(), sentMessages: .scratch(),
            routeRegistry: SessionRouteRegistry(), fleetCache: nil)
        home.userProfile = profile
        home.chatLevelStores = stores
        return home
    }

    private func pick(_ level: String, in wiring: ChatLevelWiring) throws {
        let sheet = try #require(wiring.makeSheet(agentName: "Level test"))
        let stop = try #require(chatLevelControls(in: sheet.view).first { $0.accessibilityIdentifier == "chat-detail.level.\(level)" })
        stop.sendActions(for: .touchUpInside)
    }
}

@MainActor
private struct ChatLevelTestStorage {
    let suite = "ChatLevelWiringTests.\(UUID().uuidString)"
    let table: ChatLevelsTable
    let defaults: UserDefaults

    init() throws {
        table = try #require(ChatLevelsTable.load())
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    func stores() -> ChatLevelWiring.Stores { .init(table: table, defaults: defaults) }
    func remove() { defaults.removePersistentDomain(forName: suite) }
}

private actor ChatLevelFleetComputer: ManagementClient {
    nonisolated let computerID: String?
    let harness: String
    var sessions: [String: String]

    init(computerID: String, harness: String, sessions: [String: String]) {
        self.computerID = computerID
        self.harness = harness
        self.sessions = sessions
    }

    func setSession(_ session: String, for agentID: String) { sessions[agentID] = session }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(sessions.sorted(by: { $0.key < $1.key }).map { id, session in
                ["agentId": id, "displayName": id, "residence": ["harness": harness, "state": "active", "session": session]]
            }, method: method)
        case FedOperation.agentWhereMany.rawValue:
            return FleetTestReplies.data(["agents": (params["agentIds"] as? [String] ?? []).map {
                ["agentId": $0, "known": true, "status": "held_here", "epoch": 1, "stale": false, "readAtMs": 1] as [String: Any]
            }])
        case FedOperation.agentAvatarRead.rawValue: return Data(#"{"avatars":[]}"#.utf8)
        default: return Data("{}".utf8)
        }
    }
}
