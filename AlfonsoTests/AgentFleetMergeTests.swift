import Foundation
import Testing
@testable import Alfonso

/// The agent list merged across paired computers: identity from the
/// directory with the highest log position, residence only from the computer
/// that claims the agent, and "location unknown" when no computer does.
struct AgentFleetMergeTests {
    // MARK: One computer

    /// With one computer, that computer holds every agent it lists, so each
    /// row takes its residence from that computer's prefrontal: a prefrontal row whose
    /// residence is null reads as stopped, and an agent the prefrontal doesn't list
    /// reads as unknown.
    @Test func oneComputerHoldsEveryAgentItLists() throws {
        let merged = AgentFleetMerge.merge([ComputerFleetRead(
            identity: Self.identity(["ada", "lin", "sam"], position: 0),
            residence: [try Self.running("ada", session: "ses_ada"), try Self.stopped("lin")])])
        #expect(merged.rows.map(\.agentId) == ["ada", "lin", "sam"])
        #expect(merged.rows.map(\.state) == [.running, .notRunning, .unknown])
        #expect(merged.rows.first?.residence?.session == "ses_ada")
        #expect(merged.holders == ["ada": 0, "lin": 0, "sam": 0])
    }

    // MARK: Identity

    /// The agent's name comes from the computer whose directory has the
    /// higher `logPosition`, the one further along in the identity log the
    /// computers share, whichever order the computers were read in.
    @Test func theNewestDirectoryNamesTheAgent() {
        let older = ComputerFleetRead(identity: Self.identity(["ada"], position: 4, name: { _ in "Ada" }))
        let newer = ComputerFleetRead(identity: Self.identity(["ada"], position: 9, name: { _ in "Ada Lovelace" }))
        #expect(AgentFleetMerge.merge([older, newer]).rows.map(\.displayName) == ["Ada Lovelace"])
        #expect(AgentFleetMerge.merge([newer, older]).rows.map(\.displayName) == ["Ada Lovelace"])
    }

    /// An agent only one computer knows is still listed: first the agents of
    /// the directory with the higher log position, then the rest in their own
    /// order.
    @Test func everyAgentAnyComputerKnowsIsListed() {
        let older = ComputerFleetRead(identity: Self.identity(["ada", "kim"], position: 1))
        let newer = ComputerFleetRead(identity: Self.identity(["lin", "ada"], position: 2))
        #expect(AgentFleetMerge.merge([older, newer]).rows.map(\.agentId) == ["lin", "ada", "kim"])
        #expect(AgentFleetMerge.merge([ComputerFleetRead(), older]).rows.map(\.agentId) == ["ada", "kim"],
                "a computer never read hid the other's agents")
    }

    // MARK: Where an agent runs

    /// Residence comes from the computer that claims the agent. Here the agent
    /// moved from the first computer to the second: the first computer's prefrontal
    /// still reports it running in its old session, and the merge ignores
    /// that report.
    @Test func residenceComesOnlyFromTheHolder() throws {
        let before = ComputerFleetRead(
            identity: Self.identity(["ada"], position: 3),
            residence: [try Self.running("ada", session: "ses_before")],
            locations: [Self.location("ada", .heldElsewhere, epoch: 2)])
        let after = ComputerFleetRead(
            identity: Self.identity(["ada"], position: 3),
            residence: [try Self.running("ada", session: "ses_after")],
            locations: [Self.location("ada", .heldHere, epoch: 2)])
        let merged = AgentFleetMerge.merge([before, after])
        #expect(merged.rows.first?.residence?.session == "ses_after")
        #expect(merged.holders == ["ada": 1])
    }

    /// Each move of an agent to another computer raises its claim's epoch.
    /// Mid-move both computers can still answer `held_here`, and the claim
    /// with the higher epoch holds the agent.
    @Test func aMoveIsWonByTheHigherEpoch() throws {
        let old = ComputerFleetRead(
            identity: Self.identity(["ada"], position: 3),
            residence: [try Self.running("ada", session: "ses_old")],
            locations: [Self.location("ada", .heldHere, epoch: 4)])
        let new = ComputerFleetRead(
            identity: Self.identity(["ada"], position: 3),
            residence: [try Self.running("ada", session: "ses_new")],
            locations: [Self.location("ada", .heldHere, epoch: 5)])
        #expect(AgentFleetMerge.merge([new, old]).rows.first?.residence?.session == "ses_new")
        #expect(AgentFleetMerge.merge([old, new]).holders == ["ada": 1])
    }

    /// With several computers, when the directories' answers don't name one
    /// current holder, the location is unknown, even though both prefrontal instances report
    /// the agent running. A
    /// computer claims the agent when its directory answers `held_here` at
    /// epoch 1 or more on a record that is known and not stale, and the
    /// highest epoch wins. In each case here a move has touched the agent:
    /// one computer says another holds it, the only `held_here` is stale, two
    /// computers claim it at one epoch, or the computer that could claim it
    /// was never read. None of these falls back to the prefrontal instances.
    @Test func withoutAClaimTheLocationIsUnknown() throws {
        func merged(_ first: AgentLocation?, _ second: AgentLocation?) throws -> MergedAgentFleet {
            AgentFleetMerge.merge([
                ComputerFleetRead(
                    identity: Self.identity(["ada"], position: 1),
                    residence: [try Self.running("ada", session: "ses_a")],
                    locations: first.map { [$0] }),
                ComputerFleetRead(
                    identity: Self.identity(["ada"], position: 1),
                    residence: [try Self.running("ada", session: "ses_b")],
                    locations: second.map { [$0] }),
            ])
        }
        let cases: [(String, MergedAgentFleet)] = [
            ("one says another computer holds it", try merged(
                Self.location("ada", .heldElsewhere, epoch: 1), Self.location("ada", .unclaimed, epoch: 0))),
            ("only a stale claim", try merged(
                Self.location("ada", .heldHere, epoch: 3, stale: true), Self.location("ada", .heldElsewhere, epoch: 3))),
            ("two claims at one epoch", try merged(
                Self.location("ada", .heldHere, epoch: 3), Self.location("ada", .heldHere, epoch: 3))),
            ("the claimant was never read", try merged(Self.location("ada", .heldElsewhere, epoch: 2), nil)),
        ]
        for (name, result) in cases {
            #expect(result.rows.map(\.state) == [.unknown], "\(name): the agent got a location")
            #expect(result.holders.isEmpty, "\(name): the agent got a holder")
        }
    }

    // MARK: Agents that have never moved

    /// An agent's claim exists only once it has moved, so an agent that
    /// never moved is unclaimed everywhere. Its location then comes from the
    /// prefrontal instances: the one computer whose prefrontal reports it running holds it.
    @Test func aNeverMovedAgentRunsWhereItsCoreRunsIt() throws {
        let merged = AgentFleetMerge.merge([
            ComputerFleetRead(
                identity: Self.identity(["ada"], position: 1),
                residence: [try Self.stopped("ada")],
                locations: [Self.location("ada", .unclaimed, epoch: 0)]),
            ComputerFleetRead(
                identity: Self.identity(["ada"], position: 1),
                residence: [try Self.running("ada", session: "ses_b")],
                locations: [Self.location("ada", .unclaimed, epoch: 0)]),
        ])
        #expect(merged.holders == ["ada": 1])
        #expect(merged.rows.first?.residence?.session == "ses_b")
    }

    /// Two computers running an unclaimed agent is a real state, not a
    /// glitch, so the phone doesn't pick one.
    @Test func aNeverMovedAgentRunningOnTwoComputersIsUnknown() throws {
        let read = { (session: String) throws -> ComputerFleetRead in
            ComputerFleetRead(
                identity: Self.identity(["ada"], position: 1),
                residence: [try Self.running("ada", session: session)],
                locations: [Self.location("ada", .unclaimed, epoch: 0)])
        }
        let merged = AgentFleetMerge.merge([try read("ses_a"), try read("ses_b")])
        #expect(merged.rows.map(\.state) == [.unknown])
        #expect(merged.holders.isEmpty)
    }

    /// An unclaimed agent that no prefrontal reports running is not running, and
    /// no computer is named. Identity rows are copied to every computer, so
    /// which computer supplied the agent's name says nothing about where it
    /// lives. An agent no prefrontal lists at all stays unknown.
    @Test func aNeverMovedAgentThatNoComputerRunsIsNotRunning() throws {
        let unclaimed = [Self.location("ada", .unclaimed, epoch: 0), Self.location("bo", .unclaimed, epoch: 0)]
        let merged = AgentFleetMerge.merge([
            ComputerFleetRead(
                identity: Self.identity(["ada", "bo"], position: 2),
                residence: [try Self.stopped("ada")], locations: unclaimed),
            ComputerFleetRead(
                identity: Self.identity(["ada", "bo"], position: 1),
                residence: [], locations: unclaimed),
        ])
        #expect(merged.rows.map(\.state) == [.notRunning, .unknown])
        #expect(merged.holders.isEmpty, "a stopped agent was placed on a computer")
    }

    /// A claim counts only at epoch 1 or more, since a claim is written by a
    /// move. An epoch-0 `held_here` answer is not a valid claim, but because
    /// it is not `unclaimed`, the location doesn't fall back to the prefrontal instances
    /// either, and stays unknown.
    @Test func aClaimAtEpochZeroDoesNotHoldTheAgent() throws {
        let merged = AgentFleetMerge.merge([
            ComputerFleetRead(
                identity: Self.identity(["ada"], position: 1),
                residence: [try Self.stopped("ada")],
                locations: [Self.location("ada", .unclaimed, epoch: 0)]),
            ComputerFleetRead(
                identity: Self.identity(["ada"], position: 1),
                residence: [try Self.running("ada", session: "ses_b")],
                locations: [Self.location("ada", .heldHere, epoch: 0)]),
        ])
        #expect(merged.holders.isEmpty)
        #expect(merged.rows.map(\.state) == [.unknown])
    }

    /// The `agent.where_many` reply that the agent directory module
    /// (Entorhinal) recorded, pinned in `Fixtures/agent-sessions-v1`, used as
    /// the first computer's location answers beside a second computer with
    /// nothing read yet. The agent the reply says the first computer holds
    /// runs there. The agent it says another computer holds has an unknown
    /// location, because no computer the phone has read claims it.
    @Test func entorhinalsLocationSampleMergesByItsClaims() throws {
        let sample = try Self.sampleLocations()
        let here = try #require(sample.first { $0.status == AgentLocation.heldHere }?.agentId)
        let elsewhere = try #require(sample.first { $0.status == AgentLocation.heldElsewhere }?.agentId)
        let merged = AgentFleetMerge.merge([
            ComputerFleetRead(
                identity: Self.identity([here, elsewhere], position: 0),
                residence: [try Self.running(here, session: "ses_here"), try Self.running(elsewhere, session: "ses_old")],
                locations: sample),
            ComputerFleetRead(),
        ])
        #expect(merged.holders == [here: 0])
        #expect(merged.rows.map(\.state) == [.running, .unknown])
    }

    /// Four agents in one reply: one that waits for the other computer to take it, one on its way there, one that stays, and one
    /// that runs elsewhere. The first has waited only 50 ms, as in every move, so nothing says yet that it waits.
    @Test func anOpenMoveIsReadFromTheDirectorysReply() throws {
        let sample = try Self.sampleLocations("where-many-hub-moving.json")
        let onItsWay = AgentComputerMove(computer: "Workshop", waits: false)
        #expect(sample.map(\.leaving) == [onItsWay, onItsWay, nil, nil])
        var waiting = try #require(sample.first)
        waiting.moving?.waitingMs = 20_000
        #expect(waiting.leaving == AgentComputerMove(computer: "Workshop", waits: true))
        var exported = sample[1]
        exported.moving?.waitingMs = 20_000
        #expect(exported.leaving == onItsWay, "only a move that waits for its target can wait too long")
    }

    // MARK: What another computer says

    /// The sample's second agent is on another computer, which the reply names
    /// by machine ID. With that computer paired and off since the app started,
    /// the agent still has its place.
    @Test func aComputerThatAnswersPlacesAnAgentOnOneThatIsOff() throws {
        let sample = try Self.sampleLocations()
        let here = try #require(sample.first { $0.status == AgentLocation.heldHere })
        let elsewhere = try #require(sample.first { $0.status == AgentLocation.heldElsewhere })
        let answering = ComputerFleetRead(
            identity: Self.identity([here.agentId, elsewhere.agentId], position: 0),
            residence: [try Self.running(here.agentId, session: "ses_here"), try Self.running(elsewhere.agentId, session: "ses_old")],
            locations: sample, machineID: here.holderBox)
        let merged = AgentFleetMerge.merge([answering, ComputerFleetRead(machineID: elsewhere.holderBox)])
        #expect(merged.holders == [here.agentId: 0, elsewhere.agentId: 1])
        #expect(merged.rows.map(\.state) == [.running, .unknown], "the old computer's row says nothing about the new one")
        #expect(merged.confirmedHolders[elsewhere.agentId] == AgentFleetConfirmedHolder(computer: 1, epoch: 1))
        let unpaired = AgentFleetMerge.merge([answering, ComputerFleetRead(machineID: "ffff")])
        #expect(unpaired.holders == [here.agentId: 0])
    }

    /// Studio said "here" at epoch 3 and has been off since. What the
    /// computers that still answer say then decides.
    @Test func theNewestAnswerEndsAnOlderClaim() throws {
        func holder(_ answers: [AgentLocation], boxes: [String?] = ["studio", "home", "vm"]) throws -> Int? {
            let all = [Self.location("ada", .heldHere, epoch: 3)] + answers
            let reads = try all.enumerated().map { index, answer in
                ComputerFleetRead(identity: Self.identity(["ada"], position: 1),
                                  residence: [try Self.running("ada", session: "ses_\(index)")],
                                  locations: [answer], machineID: boxes[index])
            }
            return AgentFleetMerge.merge(reads).holders["ada"]
        }
        func elsewhere(_ epoch: Int64, on box: String? = nil) -> AgentLocation {
            var answer = Self.location("ada", .heldElsewhere, epoch: epoch)
            answer.holderBox = box
            return answer
        }
        #expect(try holder([elsewhere(3, on: "studio")]) == 0)
        #expect(try holder([elsewhere(3)]) == 0)
        #expect(try holder([elsewhere(2, on: "vm")]) == 0, "an older answer moved the agent")
        #expect(try holder([elsewhere(4, on: "vm"), .init(agentId: "ada", known: false, status: "held_elsewhere", epoch: 0,
                                                          holder: nil, holderName: nil, stale: true, readAtMs: nil)]) == 2)
        #expect(try holder([elsewhere(4)]) == nil)
        #expect(try holder([elsewhere(4, on: "a computer this phone isn't paired with")]) == nil)
        #expect(try holder([elsewhere(4, on: "home")]) == nil, "a computer can't be elsewhere to itself")
        #expect(try holder([elsewhere(4, on: "vm")], boxes: ["studio", "vm", "vm"]) == nil)
        #expect(try holder([elsewhere(4, on: "studio"), elsewhere(4, on: "home")]) == nil)
        let archived = AgentLocation(agentId: "ada", known: true, status: "archived", epoch: 4,
                                     holder: nil, holderName: nil, stale: false, readAtMs: 1)
        #expect(try holder([archived]) == nil)
    }

    // MARK: Retaining a confirmed claim

    @Test func aStaleDirectoryClaimKeepsItsLastConfirmedComputer() throws {
        let fresh = try Self.sampleClaim()
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        #expect(confirmed.holders == [fresh.agentId: 0])
        #expect(confirmed.confirmedHolders[fresh.agentId]?.epoch == 1)

        let staleReads = try Self.claimReads(Self.sampleClaim(stale: true))
        let stale = AgentFleetMerge.merge(staleReads, previousHolders: confirmed.confirmedHolders)
        #expect(stale.holders == [fresh.agentId: 0])
        #expect(stale.rows.first?.residence?.session == "ses_a")
        let stillStale = AgentFleetMerge.merge(staleReads, previousHolders: stale.confirmedHolders)
        #expect(stillStale.holders == [fresh.agentId: 0])
    }

    @Test func aHigherFreshClaimReplacesTheStaleHolder() throws {
        let fresh = try Self.sampleClaim()
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        var reads = try Self.claimReads(Self.sampleClaim(stale: true))
        reads[1].locations = [Self.location(fresh.agentId, .heldHere, epoch: 2)]
        let moved = AgentFleetMerge.merge(reads, previousHolders: confirmed.confirmedHolders)
        #expect(moved.holders == [fresh.agentId: 1])
        #expect(moved.rows.first?.residence?.session == "ses_b")
        #expect(moved.confirmedHolders[fresh.agentId]?.epoch == 2)
    }

    @Test func theHoldersFreshContradictionWithdrawsItsClaim() throws {
        let fresh = try Self.sampleClaim()
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        for status in [AgentLocation.heldElsewhere, "moving", AgentLocation.unclaimed] {
            let reply = try Self.sampleClaim(status: status)
            let result = AgentFleetMerge.merge(try Self.claimReads(reply), previousHolders: confirmed.confirmedHolders)
            #expect(result.holders.isEmpty, "the holder's fresh \(status) kept the old claim")
            #expect(result.confirmedHolders.isEmpty)
            #expect(result.rows.map(\.state) == [.unknown])
        }
    }

    @Test func aStaleAndFreshClaimAtOneEpochStillConflict() throws {
        let fresh = try Self.sampleClaim()
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        var reads = try Self.claimReads(Self.sampleClaim(stale: true))
        reads[1].locations = [Self.location(fresh.agentId, .heldHere, epoch: 1)]
        let conflict = AgentFleetMerge.merge(reads, previousHolders: confirmed.confirmedHolders)
        #expect(conflict.holders.isEmpty)
        #expect(conflict.confirmedHolders.isEmpty)
        #expect(conflict.rows.map(\.state) == [.unknown])
    }

    @Test func aRetainedClaimCannotRegressItsConfirmedEpoch() throws {
        let fresh = try Self.sampleClaim(epoch: 2)
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        let regressed = AgentFleetMerge.merge(
            try Self.claimReads(Self.sampleClaim(stale: true)), previousHolders: confirmed.confirmedHolders)
        #expect(regressed.holders.isEmpty)
        #expect(regressed.confirmedHolders.isEmpty)
    }

    @Test func aRetainedClaimMayAdvanceItsEpoch() throws {
        let fresh = try Self.sampleClaim()
        let confirmed = AgentFleetMerge.merge(try Self.claimReads(fresh))
        var reads = try Self.claimReads(Self.sampleClaim(stale: true, epoch: 2))
        reads[1].locations = [Self.location(fresh.agentId, .heldHere, epoch: 1)]
        let retained = AgentFleetMerge.merge(reads, previousHolders: confirmed.confirmedHolders)
        #expect(retained.holders == [fresh.agentId: 0])
        #expect(retained.confirmedHolders[fresh.agentId]?.epoch == 2)
    }

    @Test func aResidenceOnlyHolderDoesNotConfirmAStaleClaim() throws {
        let fresh = try Self.sampleClaim()
        var reads = try Self.claimReads(fresh)
        reads[0].locations = [Self.location(fresh.agentId, .unclaimed, epoch: 0)]
        reads[1].locations = [Self.location(fresh.agentId, .unclaimed, epoch: 0)]
        reads[1].residence = []
        let fallback = AgentFleetMerge.merge(reads)
        #expect(fallback.holders == [fresh.agentId: 0])
        #expect(fallback.confirmedHolders.isEmpty)
        let stale = AgentFleetMerge.merge(
            try Self.claimReads(Self.sampleClaim(stale: true)), previousHolders: fallback.confirmedHolders)
        #expect(stale.holders.isEmpty)
    }

    // MARK: Helpers

    private static func claimReads(_ claim: AgentLocation) throws -> [ComputerFleetRead] {
        [ComputerFleetRead(
            identity: identity([claim.agentId], position: 0),
            residence: [try running(claim.agentId, session: "ses_a")], locations: [claim]),
         ComputerFleetRead(
            identity: identity([claim.agentId], position: 0),
            residence: [try running(claim.agentId, session: "ses_b")],
            locations: [location(claim.agentId, .heldElsewhere, epoch: claim.epoch)])]
    }

    /// Start with the hub's fresh or startup claim and vary only its epoch
    /// and status to exercise older, newer, and contradictory claims.
    private static func sampleClaim(
        stale: Bool = false, epoch: Int64 = 1, status: String = AgentLocation.heldHere
    ) throws -> AgentLocation {
        let filename = stale ? "where-many-hub-startup.json" : "where-many-hub-mixed.json"
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/agent-sessions-v1/\(filename)")
        let records = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let record = try #require(records.last)
        let method = try #require(record["op"] as? String)
        var reply = try #require(record["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        let agents = try #require(result["agents"] as? [[String: Any]])
        var claim = try #require(agents.first { $0["status"] as? String == AgentLocation.heldHere })
        try #require(claim["stale"] as? Bool == stale)
        claim["epoch"] = epoch
        claim["status"] = status
        result["agents"] = [claim]
        reply["result"] = result
        let served = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: method)
        return try #require(JSONDecoder().decode(AgentLocationsReply.self, from: served).agents.first)
    }

    private enum Status: String {
        case heldHere = "held_here", heldElsewhere = "held_elsewhere", unclaimed
    }

    private static func identity(
        _ ids: [String], position: Int64, name: (String) -> String = { $0.capitalized }
    ) -> AgentFleetIdentityRead {
        AgentFleetIdentityRead(
            rows: ids.map {
                AgentFleetIdentityRow(
                    agentId: $0, displayName: name($0), tag: $0.uppercased(), labels: [], role: "head",
                    avatar: nil, project: nil, workspace: nil)
            },
            logPosition: position)
    }

    /// An `AgentFleetCoreRow` built from JSON through its production decoder,
    /// so test rows follow the same rules as served ones: the `residence` key
    /// must be present, and a null value means stopped.
    private static func core(_ json: String) throws -> AgentFleetCoreRow {
        try JSONDecoder().decode(AgentFleetCoreRow.self, from: Data(json.utf8))
    }

    private static func running(_ id: String, session: String) throws -> AgentFleetCoreRow {
        try core(#"{"agentId":"\#(id)","residence":{"harness":"opencode","state":"active","session":"\#(session)"}}"#)
    }

    private static func stopped(_ id: String) throws -> AgentFleetCoreRow {
        try core(#"{"agentId":"\#(id)","residence":null}"#)
    }

    private static func location(_ id: String, _ status: Status, epoch: Int64, stale: Bool = false) -> AgentLocation {
        AgentLocation(
            agentId: id, known: status != .unclaimed, status: status.rawValue, epoch: epoch,
            holder: nil, holderName: nil, stale: stale, readAtMs: 1)
    }

    /// The agent directory module's (Entorhinal's) recorded `agent.where_many`
    /// reply from `Fixtures/agent-sessions-v1/where-many-hub-mixed.json`, passed through
    /// `FedManagementClient.decodeReply`, which unwraps the `result` envelope
    /// and converts keys to camel case as it does for live replies, then
    /// decoded as the app decodes it.
    private static func sampleLocations(_ file: String = "where-many-hub-mixed.json") throws -> [AgentLocation] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/agent-sessions-v1/\(file)")
        let records = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let record = try #require(records.first)
        let method = try #require(record["op"] as? String)
        let reply = try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
        let served = try FedManagementClient.decodeReply(body: reply, method: method)
        return try JSONDecoder().decode(AgentLocationsReply.self, from: served).agents
    }
}
