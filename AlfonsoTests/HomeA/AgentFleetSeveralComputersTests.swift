import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The agent list read from several paired computers. Each computer's agent
/// directory and prefrontal are read, every computer is asked where the agents run,
/// and the shared rules make one list of the answers (`JoinedLists`).
struct AgentFleetSeveralComputersTests {
    /// The only computer has every agent it lists. It's asked where they are all the same: one can have moved to a computer that this phone
    /// isn't paired with.
    @Test func theOnlyComputerCanSayThatAnAgentHasMovedAway() async throws {
        let studio = FleetComputer(agents: ["ada", "lin"], running: ["ada": "ses_ada"], held: ["ada", "lin"], holderBox: "box-far")
        let store = AgentFleetStore(clients: [studio], machineIDs: { ["": "box-studio"] })
        let snapshot = try await store.fetch()
        #expect(snapshot.rows.map(\.agentId) == ["ada", "lin"])
        #expect(snapshot.holders == ["ada": 0, "lin": 0])

        await studio.serveClaims(status: "held_elsewhere", epoch: 2)
        let moved = try await store.fetch()
        #expect(moved.holders.isEmpty)
        #expect(moved.rows.map(\.state) == [.unknown, .unknown], "what it still says about them is old")
        #expect(await store.absence(of: "ada") == .onUnpairedComputer)
    }

    /// A computer that takes over from a lost one answers, but its lists are held until they are back. It is neither away nor empty.
    @Test @MainActor func aComputerOnItsWayBackSaysSo() async throws {
        let studio = FleetComputer(agents: ["ada"], running: ["ada": "ses_ada"], held: ["ada"], computerID: "key-studio")
        let store = AgentFleetStore(clients: [studio])
        func line() -> String? {
            ComputerStatus.statuses(computers: [(key: "key-studio", name: "studio")], polled: true, unreachable: store.unreachable,
                                    comingBack: store.comingBack, lastAnswered: [:], holders: store.snapshot?.holders ?? [:])
                .first?.line(alertsOff: false, now: Date())
        }
        await studio.comeBack(true)
        _ = try? await store.fetch()
        #expect(line() == "Being brought back")

        await studio.comeBack(false)
        _ = try await store.fetch()
        #expect(store.comingBack.isEmpty)
        #expect(line() == "Connected · 1 Fonso")

        await studio.comeBack(true)
        _ = try? await store.fetch()
        #expect(line() == "Being brought back · 1 Fonso", "the phone still holds what it knew")
    }

    /// After a start, an agent has its place back before any computer has answered, also one that has never moved.
    @Test(arguments: ["held_here", "unclaimed"]) @MainActor func anAgentHasItsPlaceAtOnceAfterAStart(status: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let studio = FleetComputer(agents: ["ada"], running: ["ada": "ses_ada"], held: ["ada"], computerID: "key-studio")
        let vm = FleetComputer(agents: ["ada"], computerID: "key-vm")
        await studio.serveClaims(status: status)
        await vm.serveClaims(status: status == "held_here" ? "held_elsewhere" : status)
        func store() -> AgentFleetStore {
            AgentFleetStore(clients: [studio, vm], disk: AgentFleetDiskCache(file: directory.appendingPathComponent("fleet.json")),
                            joined: JoinedLists(clients: [studio, vm], disk: .init(file: directory.appendingPathComponent("joined.json"))))
        }
        #expect(try await store().fetch().holders == ["ada": 0])
        let restored = try #require(store().restore())
        #expect(restored.holders == ["ada": 0])
        #expect(restored.rows.first?.residence?.session == "ses_ada")
        #expect(restored.staleSources == [.identity, .residence, .location])
    }

    /// Messages for an agent stop at once when no paired computer has it, so nothing less than certainty is enough.
    @Test func anAgentIsAbsentOnlyWhenThatIsCertain() async throws {
        func absence(_ status: String, epoch: Int64 = 2, stale: Bool = false, box: String? = "box-far",
                     ids: [String: String] = ["key-studio": "box-studio", "key-vm": "box-vm"]) async throws -> AgentAbsence? {
            let studio = FleetComputer(agents: ["ada"], held: ["ada"], computerID: "key-studio", holderBox: box)
            let vm = FleetComputer(agents: ["ada"], computerID: "key-vm")
            await studio.serveClaims(status: status, epoch: epoch, stale: stale)
            await vm.stopAnswering()
            let store = AgentFleetStore(clients: [studio, vm], machineIDs: { ids })
            _ = try await store.fetch()
            return await store.absence(of: "ada")
        }
        #expect(try await absence("held_elsewhere") == .onUnpairedComputer)
        #expect(try await absence("archived") == .archived)
        #expect(try await absence("held_here") == nil)
        #expect(try await absence("held_elsewhere", box: "box-vm") == nil, "that one is paired, and only silent")
        #expect(try await absence("held_elsewhere", box: nil) == nil)
        #expect(try await absence("held_elsewhere", ids: ["key-studio": "box-studio"]) == nil, "the silent one could be it")
        #expect(try await absence("held_elsewhere", stale: true) == nil)
        #expect(try await absence("archived", stale: true) == nil)
    }

    @Test func aDirectoryReportingAStaleClaimKeepsTheConfirmedComputer() async throws {
        let first = FleetComputer(agents: ["ada"], running: ["ada": "ses_a"], held: ["ada"])
        let second = FleetComputer(agents: ["ada"], running: ["ada": "ses_b"])
        let store = AgentFleetStore(clients: [first, second])
        let confirmed = try await store.fetch()
        #expect(confirmed.holders == ["ada": 0])

        await first.serveClaims(stale: true)
        let stale = try await store.fetch()
        #expect(stale.holders == ["ada": 0])
        #expect(stale.rows.first?.residence?.session == "ses_a")
        #expect(stale.staleSources.isEmpty, "the directory answered; its claim, not the read, is stale")
        let stillStale = try await store.fetch()
        #expect(stillStale.holders == ["ada": 0])

        await second.serveClaims(status: "held_here", epoch: 2)
        let moved = try await store.fetch()
        #expect(moved.holders == ["ada": 1])
        #expect(moved.rows.first?.residence?.session == "ses_b")
    }

    /// With two computers, each is asked where every agent either one lists
    /// runs, and an agent runs where it is claimed. Here Ada moved to the
    /// second computer: the first computer's prefrontal still reports her old
    /// session, and her row takes the second computer's.
    @Test func eachAgentRunsWhereItIsClaimed() async throws {
        let studio = FleetComputer(
            agents: ["ada", "lin"], running: ["ada": "ses_old", "lin": "ses_lin"], held: ["lin"])
        let vm = FleetComputer(agents: ["ada"], running: ["ada": "ses_new"], held: ["ada"])
        let snapshot = try await AgentFleetStore(clients: [studio, vm]).fetch()

        #expect(snapshot.rows.map(\.agentId) == ["ada", "lin"])
        #expect(snapshot.holders == ["ada": 1, "lin": 0])
        #expect(snapshot.rows.first { $0.agentId == "ada" }?.residence?.session == "ses_new")
        #expect(snapshot.staleSources.isEmpty)
        #expect(await studio.askedWhere.last == ["ada", "lin"])
        #expect(await vm.askedWhere.last == ["ada", "lin"])
    }

    @Test func aFreshWithdrawalCannotBeRevivedByAStaleReply() async throws {
        let first = FleetComputer(agents: ["ada"], running: ["ada": "ses_a"], held: ["ada"])
        let second = FleetComputer(agents: ["ada"], running: ["ada": "ses_b"])
        let store = AgentFleetStore(clients: [first, second])
        let confirmed = try await store.fetch()
        #expect(confirmed.holders == ["ada": 0])

        await first.serveClaims(status: "held_elsewhere")
        let withdrawn = try await store.fetch()
        #expect(withdrawn.holders.isEmpty)
        #expect(withdrawn.rows.map(\.state) == [.unknown])

        await first.serveClaims(stale: true)
        let stale = try await store.fetch()
        #expect(stale.holders.isEmpty)
        #expect(stale.rows.map(\.state) == [.unknown])
    }

    /// The directory answers at most 64 agents a call, so a longer list is
    /// asked in parts, with each agent asked once.
    @Test func longListsAreAskedInPartsOf64() async throws {
        let ids = (0..<70).map { "agent_\($0)" }
        let studio = FleetComputer(agents: ids, held: Set(ids))
        let vm = FleetComputer(agents: [])
        _ = try await AgentFleetStore(clients: [studio, vm]).fetch()

        let parts = await studio.askedWhere
        #expect(parts.map(\.count) == [64, 6])
        #expect(parts.flatMap { $0 } == ids, "an agent was asked twice, or not at all")
    }

    /// A computer that stops answering keeps what it last served, so its
    /// agents stay listed where they were, and the list says which reads are
    /// out of date.
    @Test func aComputerThatStopsAnsweringKeepsItsLastReads() async throws {
        let studio = FleetComputer(agents: ["ada"], running: ["ada": "ses_ada"], held: ["ada"])
        let vm = FleetComputer(agents: ["kim"], running: ["kim": "ses_kim"], held: ["kim"])
        let store = AgentFleetStore(clients: [studio, vm])
        _ = try await store.fetch()

        await vm.stopAnswering()
        let snapshot = try await store.fetch()
        #expect(snapshot.rows.map(\.agentId) == ["ada", "kim"])
        #expect(snapshot.holders == ["ada": 0, "kim": 1])
        #expect(snapshot.rows.first { $0.agentId == "kim" }?.residence?.session == "ses_kim")
        #expect(snapshot.staleSources == [.identity, .residence, .location])
    }

    /// Studio is off from the start. The other computer's directory says that
    /// Ada is there, so her page can say that Studio isn't answering.
    @Test func anAgentOnAComputerThatIsOffKeepsItsPlaceAfterAStart() async throws {
        let studio = FleetComputer(agents: ["ada"], computerID: "key-studio")
        let vm = FleetComputer(agents: ["ada", "kim"], running: ["ada": "ses_old", "kim": "ses_kim"], held: ["kim"],
                               computerID: "key-vm", holderBox: "box-studio")
        await studio.stopAnswering()
        func holders(_ ids: [String: String]) async throws -> [String: Int] {
            try await AgentFleetStore(clients: [studio, vm], machineIDs: { ids }).fetch().holders
        }
        #expect(try await holders(["key-studio": "box-studio", "key-vm": "box-vm"]) == ["ada": 0, "kim": 1])
        #expect(try await holders([:]) == ["kim": 1])
    }

    /// Before any computer has served its agent list there is nothing to
    /// show, so the read fails rather than publishing an empty list.
    @Test func noComputerAnsweringFailsTheRead() async {
        let studio = FleetComputer(agents: ["ada"])
        let vm = FleetComputer(agents: ["kim"])
        await studio.stopAnswering()
        await vm.stopAnswering()
        await #expect(throws: (any Error).self) {
            try await AgentFleetStore(clients: [studio, vm]).fetch()
        }
    }

    /// A creature is read from the computer that supplied the agent's
    /// identity, the one sure to hold its genome. Ada is listed by both
    /// computers and named by the second, whose directory is further along.
    @Test func creaturesAreReadFromTheComputerThatNamedTheAgent() async throws {
        let studio = FleetComputer(agents: ["ada", "lin"], position: 0)
        let vm = FleetComputer(agents: ["ada", "kim"], position: 5)
        let loader = AgentFleetAvatarLoader(clients: [studio, vm])
        _ = try await loader.fetch()
        await loader.waitForAvatars()
        let rows = await loader.rows

        #expect(rows.allSatisfy { $0.resolvedAvatar != nil }, "an agent's creature wasn't read")
        #expect(await studio.avatarsAsked == ["lin"])
        #expect(Set(await vm.avatarsAsked) == ["ada", "kim"])
    }

    /// `agent.where_many` is served by the agent directory module, which
    /// refuses unknown fields, so the request carries no device identity.
    @Test func locationsAreAskedOfTheAgentDirectory() {
        let method = FedOperation.agentWhereMany.rawValue
        #expect(FedManagementClient.moduleOverrides[method] == "entorhinal")
        #expect(FedManagementClient.identityFreeOperations.contains(method))
    }
}

/// One paired computer as the agent-list store sees it: its directory's
/// identity rows, its prefrontal's residence rows, its directory's location answers
/// and its creatures, with every call recorded. Replies are shaped as
/// `FedManagementClient` returns them, with camelCase keys.
private actor FleetComputer: ManagementClient {
    private let agents: [String]
    private let position: Int64
    /// The session this computer's prefrontal reports for each agent it runs.
    private let running: [String: String]
    /// The agents this computer's directory says it holds.
    private let held: Set<String>
    /// The machine ID its directory gives for the agents that others hold.
    private let holderBox: String?
    nonisolated let computerID: String?
    private var answering = true
    private var isComingBack = false
    private var claimStatus: String?
    private var claimEpoch: Int64 = 1
    private var claimStale = false
    private(set) var calls: [String] = []
    private(set) var askedWhere: [[String]] = []
    private(set) var avatarsAsked: [String] = []

    init(agents: [String], position: Int64 = 0, running: [String: String] = [:], held: Set<String> = [],
         computerID: String? = nil, holderBox: String? = nil) {
        self.computerID = computerID
        self.holderBox = holderBox
        self.agents = agents
        self.position = position
        self.running = running
        self.held = held
    }

    func stopAnswering() { answering = false }
    func comeBack(_ isUnderWay: Bool) { isComingBack = isUnderWay }

    func serveClaims(status: String? = nil, epoch: Int64 = 1, stale: Bool = false) {
        claimStatus = status
        claimEpoch = epoch
        claimStale = stale
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(method)
        guard answering else { throw ManagementCallError(message: "unreachable") }
        if isComingBack {
            throw ManagementCallError(message: "on its way from the backup", code: "fed_target_unavailable", computerIsComingBack: true)
        }
        switch method {
        case FedOperation.agentFleetIdentity.rawValue:
            return FleetTestReplies.data([
                "incarnation": "fixture", "generation": 1, "token": "identity-1", "unchanged": false,
                "logPosition": position,
                "agents": agents.map { id -> [String: Any] in
                    ["agentId": id, "displayName": id.capitalized, "tag": id, "role": "head", "labels": [],
                     "avatar": ["fingerprint": "fp-\(id)", "type": "creature.classic", "version": 2]]
                },
            ])
        case FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.data([
                "token": "core-1", "unchanged": false,
                "agents": running.sorted { $0.key < $1.key }.map { id, session -> [String: Any] in
                    ["agentId": id, "residence": ["harness": "opencode", "state": "active", "session": session]]
                },
            ])
        case FedOperation.agentWhereMany.rawValue:
            let ids = params["agentIds"] as? [String] ?? []
            askedWhere.append(ids)
            return FleetTestReplies.data([
                "agents": ids.map { id -> [String: Any] in
                    let status = claimStatus ?? (held.contains(id) ? "held_here" : "held_elsewhere")
                    var row: [String: Any] = ["agentId": id, "known": true, "status": status,
                                              "epoch": claimEpoch, "stale": claimStale, "readAtMs": 1]
                    if status == "held_elsewhere" { row["holderBox"] = holderBox }
                    return row
                },
            ])
        case FedOperation.agentAvatarRead.rawValue:
            let ids = params["agentIds"] as? [String] ?? []
            avatarsAsked += ids
            return try JSONEncoder().encode(AgentAvatarReadReply(avatars: ids.map {
                AgentAvatarReadRow(agentId: $0, genome: "genome-\($0)", type: "creature.classic", version: 2)
            }))
        default:
            throw ManagementCallError(message: "unexpected \(method)")
        }
    }
}
