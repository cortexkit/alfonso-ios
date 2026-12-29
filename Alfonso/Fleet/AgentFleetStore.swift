import Foundation
import SubcFed

struct AgentFleetIdentityRow: Decodable, Sendable {
    let agentId: String
    let displayName: String
    let tag: String
    let labels: [String]
    let role: String
    let avatar: AgentAvatar?
    let project: AgentFleetProject?
    let workspace: AgentFleetWorkspace?
}

struct AgentFleetCoreRow: Codable, Sendable {
    let agentId: String
    let project: AgentFleetProject?
    let workspace: AgentFleetWorkspace?
    let seat: String?
    let reportsTo: AgentReportingLink?
    let supervisorAgentId: String?
    let residence: AgentFleetResidence?
    let releasedHere: AgentFleetRelease?
    let chatStartStatus: AgentChatStartStatus?
    let lastTurnFailure: AgentTurnFailure?
    let harnessMove: HarnessMoveSummary?
    var board: AgentFleetBoard?
    var pendingAskCount: Int?
    var unreadNoticeCount: Int?
    var latestActivityMs: Int64?
    /// Whether the agent's head is in a turn: "busy", "idle" or "unknown".
    /// Kept as the wire's word, so a word added later doesn't make the row
    /// unreadable. Absent from prefrontal instances that don't report it.
    let activity: String?
    /// When the current activity began: the turn's start while busy, its end
    /// while idle. Nil while the activity is unknown.
    let activityAtMs: Int64?
    let quietLayers: [AgentQuietLayer]?
    var work: AgentFleetWork?
    let unavailableGroups: [String]
    /// The runner head's waiting plan; nil while none waits. A watch patch
    /// removes it with `plan: null` (`FleetStatusWatch`).
    let plan: AgentFleetPlan?

    /// Failed reads retain this agent's previous values only from the same computer.
    func keepingUnavailable(from previous: AgentFleetCoreRow?) -> AgentFleetCoreRow {
        var row = self
        guard let previous else { return row }
        if unavailableGroups.contains("board") { row.board = previous.board }
        if unavailableGroups.contains("asks") { row.pendingAskCount = previous.pendingAskCount }
        if unavailableGroups.contains("work") { row.work = previous.work }
        if unavailableGroups.contains("board") || unavailableGroups.contains("asks") {
            row.latestActivityMs = previous.latestActivityMs
        }
        return row
    }

    private enum CodingKeys: String, CodingKey {
        case workspace, seat, supervisorAgentId
        case reportsTo = "reports_to"
        case agentId, project, residence, board, pendingAskCount, unreadNoticeCount, latestActivityMs, activity, activityAtMs, work, unavailableGroups
        case plan
        case releasedHere
        case chatStartStatus = "status"
        case lastTurnFailure = "last_turn_failed"
        case harnessMove = "switch"
        case quietLayers = "dnd_layers"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agentId = try c.decode(String.self, forKey: .agentId)
        project = try c.decodeIfPresent(AgentFleetProject.self, forKey: .project)
        workspace = try c.decodeIfPresent(AgentFleetWorkspace.self, forKey: .workspace)
        seat = try c.decodeIfPresent(String.self, forKey: .seat)
        reportsTo = try c.decodeIfPresent(AgentReportingLink.self, forKey: .reportsTo)
        supervisorAgentId = try c.decodeIfPresent(String.self, forKey: .supervisorAgentId)
        // decode(Optional) requires the key while accepting its explicit null.
        residence = try c.decode(AgentFleetResidence?.self, forKey: .residence)
        releasedHere = try? c.decodeIfPresent(AgentFleetRelease.self, forKey: .releasedHere)
        // A start status this build can't show must not hide the rest of the row.
        chatStartStatus = try? c.decodeIfPresent(AgentChatStartStatus.self, forKey: .chatStartStatus)
        lastTurnFailure = try? c.decodeIfPresent(AgentTurnFailure.self, forKey: .lastTurnFailure)
        harnessMove = try c.decodeIfPresent(HarnessMoveSummary.self, forKey: .harnessMove)
        board = try c.decodeIfPresent(AgentFleetBoard.self, forKey: .board)
        pendingAskCount = try c.decodeIfPresent(Int.self, forKey: .pendingAskCount)
        unreadNoticeCount = try c.decodeIfPresent(Int.self, forKey: .unreadNoticeCount)
        latestActivityMs = try c.decodeIfPresent(Int64.self, forKey: .latestActivityMs)
        activity = try c.decodeIfPresent(String.self, forKey: .activity)
        activityAtMs = try c.decodeIfPresent(Int64.self, forKey: .activityAtMs)
        quietLayers = try? c.decodeIfPresent([AgentQuietLayer].self, forKey: .quietLayers)
        work = try c.decodeIfPresent(AgentFleetWork.self, forKey: .work)
        unavailableGroups = try c.decodeIfPresent([String].self, forKey: .unavailableGroups) ?? []
        // A plan shape this build can't read leaves the row readable, without
        // a plan, as for a computer that doesn't report one.
        plan = try? c.decodeIfPresent(AgentFleetPlan.self, forKey: .plan)
    }
}

struct AgentFleetIdentityReply: Decodable, Sendable {
    let incarnation: String
    let generation: Int64
    let token: String
    let unchanged: Bool
    /// The last position in the agent directory's shared identity log that this
    /// computer has applied, 0 while sharing is off. When several computers
    /// describe the same agent differently, the one with the highest position
    /// has the newest identity; `generation` and `token` count each computer's
    /// own journal and are never compared across computers. Absent from
    /// directories older than Entorhinal 0.1.26.
    let logPosition: Int64?
    let agents: [AgentFleetIdentityRow]?
}

struct AgentFleetResidenceReply: Decodable, Sendable {
    let token: String
    let unchanged: Bool
    let agents: [AgentFleetCoreRow]?
}

struct AgentFleetInvalidResponse: Error, Equatable, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Agent identities from the directory joined with runtime residence from the
/// prefrontal service. A missing residence row means that service does not know the
/// agent, not that its read failed. Rows restored from disk, and sources whose
/// reads failed, are stale until the supplying paired computer answers.
struct AgentFleetSnapshot: Sendable {
    enum Source: String, Hashable, Sendable {
        case identity, residence
        /// Where the agents run (`agent.where_many`). Usually only asked with
        /// several computers paired, unless a chat operation reveals a move.
        case location
    }
    let rows: [AgentFleetRow]
    let staleSources: Set<Source>
    /// The computer holding each agent, as an index into the store's clients;
    /// see `MergedAgentFleet.holders`.
    var holders: [String: Int] = [:]
    /// The computer that supplied each agent's identity, as an index into the
    /// store's clients; see `MergedAgentFleet.identitySources`.
    var identitySources: [String: Int] = [:]
    /// Computers whose directory and prefrontal reads failed, or whose dial has been
    /// pending longer than the connection allowance. Indexes name the clients;
    /// their last rows remain visible while the UI names the unreadable source.
    var unreachable: Set<Int> = []
    /// Latest list-read state for each paired computer, including pending dials.
    var computerStates: [Int: ComputerReadState] = [:]
}

/// The per-half tokens and source arrays live in memory only. Both servers build
/// their token from a per-process nonce, so after a server restart an old token
/// never validates even when the rows are unchanged. The disk cache therefore
/// restores only the joined rows, and the first request after launch has no token.
struct AgentFleetJoinCache: Sendable {
    private var identityRows: [AgentFleetIdentityRow]?
    private var restoredIdentityRows: [AgentFleetIdentityRow]?
    private var restoredCoreRows: [AgentFleetCoreRow]?
    /// The identity-log position the held identity rows reflect.
    private var identityLogPosition: Int64 = 0
    private var coreRows: [AgentFleetCoreRow]?
    private var identityToken: String?
    private var coreToken: String?
    private(set) var snapshot: AgentFleetSnapshot?
    private var statusWatch = FleetStatusWatch()
    var unreadNoticeCount: Int? { statusWatch.unreadNoticeCount }
    private(set) var watchRevision = 0

    var statusWatchRequest: [String: any Sendable] { statusWatch.request }
    mutating func reconnectStatusWatch() { statusWatch.reconnect() }

    mutating func applyStatusNotice(_ body: Data) throws -> Bool {
        guard let rows = try statusWatch.apply(body) else { return false }
        coreRows = rows
        watchRevision += 1
        rebuildJoin()
        return true
    }

    /// An in-flight list read must not overwrite newer watch data, including
    /// an unfinished split batch and its last committed cursor.
    mutating func keepWatchedCore(from current: AgentFleetJoinCache) {
        if current.coreRows != nil {
            coreRows = current.coreRows
            coreToken = current.coreToken
        }
        statusWatch = current.statusWatch
        watchRevision = current.watchRevision
        rebuildJoin()
    }

    private mutating func rebuildJoin() {
        guard identityRows != nil, coreRows != nil else { return }
        let fleet = AgentFleetMerge.merge([computerRead])
        snapshot = AgentFleetSnapshot(rows: fleet.rows, staleSources: [],
                                      holders: fleet.holders, identitySources: fleet.identitySources)
    }

    func heldCoreReply() -> Result<Data, Error> {
        guard coreRows != nil else {
            return .failure(AgentFleetInvalidResponse(message: "waiting for fleet status resync"))
        }
        return Result { try JSONSerialization.data(withJSONObject: ["token": coreToken ?? "", "unchanged": true]) }
    }

    mutating func restore(rows: [AgentFleetRow], residenceRows: [AgentFleetRow]? = nil) {
        guard snapshot == nil else { return }
        snapshot = AgentFleetSnapshot(rows: rows, staleSources: [.identity, .residence])
        restoredIdentityRows = rows.map {
            AgentFleetIdentityRow(
                agentId: $0.agentId, displayName: $0.displayName ?? $0.agentId,
                tag: $0.tag ?? "", labels: $0.labels, role: $0.role ?? "",
                avatar: $0.avatar, project: $0.project, workspace: $0.workspace)
        }
        restoredCoreRows = (residenceRows ?? rows).filter(\.residenceIsKnown).compactMap {
            // Encoding retains null residence for a known stopped agent;
            // decoding that prefrontal row must not turn it into an unknown agent.
            guard let data = try? JSONEncoder().encode($0) else { return nil }
            return try? JSONDecoder().decode(AgentFleetCoreRow.self, from: data)
        }
        if let restoredCoreRows { try? statusWatch.seed(Data(), held: restoredCoreRows) }
    }

    func request(for source: AgentFleetSnapshot.Source) -> [String: any Sendable] {
        let token = source == .identity
            ? (identityRows == nil ? nil : identityToken)
            : (coreRows == nil ? nil : coreToken)
        return token.map { ["token": $0] } ?? [:]
    }

    /// What this computer last served, as input to merging several computers.
    /// A part is nil until a read or disk restore supplies it. Restored rows
    /// seed the merge but cannot validate a wire token; failed reads retain rows.
    var computerRead: ComputerFleetRead {
        ComputerFleetRead(
            identity: (identityRows ?? restoredIdentityRows).map { AgentFleetIdentityRead(rows: $0, logPosition: identityLogPosition) },
            residence: coreRows ?? restoredCoreRows)
    }

    mutating func update(
        identity: Result<Data, Error>, residence: Result<Data, Error>
    ) throws -> AgentFleetSnapshot {
        let failures = apply(identity: identity, residence: residence)
        if !failures.isEmpty {
            if let previous = snapshot {
                snapshot = AgentFleetSnapshot(
                    rows: previous.rows, staleSources: Set(failures.map { $0.0 }),
                    holders: previous.holders, identitySources: previous.identitySources)
            }
            // Invalid replies throw even when cached rows are available. Ordinary
            // read failures return the last complete joined rows and mark which
            // source failed; they never publish only the successful source.
            if let invalid = failures.first(where: { $0.1 is AgentFleetInvalidResponse }) {
                throw invalid.1
            }
            if let snapshot { return snapshot }
            throw failures[0].1
        }
        guard identityRows != nil, coreRows != nil else {
            throw AgentFleetInvalidResponse(message: "fleet has no full payload")
        }
        // Merge the two reads as one computer's, so the phone joins identity
        // and residence by the same rules whether it is paired with one
        // computer or several.
        let merged = AgentFleetMerge.merge([computerRead])
        let joined = AgentFleetSnapshot(
            rows: merged.rows, staleSources: [],
            holders: merged.holders, identitySources: merged.identitySources)
        snapshot = joined
        return joined
    }

    /// Applies one computer's two replies, and returns each source whose read
    /// failed or was invalid with its error. A failed source keeps its last
    /// rows.
    mutating func apply(
        identity: Result<Data, Error>, residence: Result<Data, Error>
    ) -> [(AgentFleetSnapshot.Source, Error)] {
        var failures: [(AgentFleetSnapshot.Source, Error)] = []
        do {
            let reply = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: identity.get())
            let rows = try materialize(reply.agents, unchanged: reply.unchanged, cached: identityRows)
            try validateIDs(rows.map(\.agentId), side: "identity")
            identityRows = rows
            identityLogPosition = reply.logPosition ?? 0
            identityToken = reply.token
        } catch {
            failures.append((.identity, classify(error, read: identity)))
        }
        do {
            let reply = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: residence.get())
            let rows = try materialize(reply.agents, unchanged: reply.unchanged, cached: coreRows)
            try validateIDs(rows.map(\.agentId), side: "residence")
            let previous = Dictionary(uniqueKeysWithValues: (coreRows ?? restoredCoreRows ?? []).map { ($0.agentId, $0) })
            coreRows = rows.map { $0.keepingUnavailable(from: previous[$0.agentId]) }
            coreToken = reply.token
            try statusWatch.seed(residence.get(), held: coreRows)
        } catch {
            failures.append((.residence, classify(error, read: residence)))
        }
        return failures
    }

    private func materialize<Row>(
        _ rows: [Row]?, unchanged: Bool, cached: [Row]?
    ) throws -> [Row] {
        if unchanged {
            guard rows == nil, let cached else {
                throw AgentFleetInvalidResponse(message: "unchanged fleet without cached full payload")
            }
            return cached
        }
        guard let rows else {
            throw AgentFleetInvalidResponse(message: "full fleet without agents")
        }
        return rows
    }

    private func validateIDs(_ ids: [String], side: String) throws {
        var seen = Set<String>()
        for id in ids where !seen.insert(id).inserted {
            throw AgentFleetInvalidResponse(message: "duplicate \(side) agentId \(id)")
        }
    }

    private func classify(_ error: Error, read: Result<Data, Error>) -> Error {
        if case .failure = read { return error }
        if error is AgentFleetInvalidResponse { return error }
        return AgentFleetInvalidResponse(message: "invalid fleet reply: \(error)")
    }
}

/// Reads the agent list from every paired computer, for every consumer of it.
/// Each computer's replies publish independently. Routine fetches reuse its
/// pending reads; deliberate refreshes supersede them without cancelling them.
///
/// Each computer's agent directory (`agent.fleet_identity`) and prefrontal
/// (`fleet.status`, its record of where each agent runs) are read, and with several computers each is also
/// asked where the agents run (`agent.where_many`); `AgentFleetMerge` combines
/// the answers. One computer holds every agent it lists, so it is never asked
/// where they run. With several computers, a computer whose read fails or is
/// invalid keeps what it last served, marked stale, so one computer can't hide
/// the others' agents.
@MainActor final class AgentFleetStore {
    /// Every paired computer's client, in the saved order.
    private let clients: [any ManagementClient]
    /// Each computer's identity and residence reads, in the same order.
    private var caches: [AgentFleetJoinCache]
    /// Each computer's last answer to where the agents run; nil until one
    /// succeeds.
    private var locations: [[AgentLocation]?]
    /// The last list merged from several computers.
    private var merged: AgentFleetSnapshot?
    /// Only claim-backed published holders can survive a stale directory
    /// claim; a restored snapshot or prefrontal-only fallback is not confirmation.
    private var confirmedHolders: [String: AgentFleetConfirmedHolder] = [:]

    func confirmedHolder(of agentID: String) -> Int? { confirmedHolders[agentID]?.computer }

    /// The member id of the computer that holds the agent, by a fresh answer of the directories. With one computer the
    /// directory is asked only after `refreshLocation(for:)`.
    func confirmedMember(of agentID: String) -> String? {
        let machineIDs = self.machineIDs()
        return AgentFleetMerge.confirmedMember(of: agentID, in: clients.indices.map { (machineIDs[computerKeys[$0]], locations[$0]) })
    }

    func confirmedResidenceEpoch(for agentID: String, on computer: Int) -> Int64? {
        guard let holder = confirmedHolders[agentID], holder.computer == computer else { return nil }
        return holder.epoch
    }
    private var restored: AgentFleetSnapshot?
    private let reads: ComputerReadBatch<FleetReply>
    private var sourceFailures: [Int: Set<AgentFleetSnapshot.Source>] = [:]
    private var answered = Set<Int>()
    /// Computers whose latest finished list read failed because the catalog
    /// they sent this session doesn't offer the list.
    private var listNotOffered = Set<Int>()
    private var locationRequestedIDs: [Int: Set<String>] = [:]
    private var singleComputerLocationIDs = Set<String>()
    private let disk: AgentFleetDiskCache?
    private let computerKeys: [String]
    /// The machine ID each paired computer gave when the phone connected to
    /// it, by the computer's key.
    private let machineIDs: @Sendable () -> [String: String]
    private let now: @Sendable () -> Date
    /// Each computer's watches while `runWatches()` runs. A computer whose
    /// `fleet.status_watch` is open is left out of the poll's prefrontal reads, and
    /// one whose location watch has caught up normally skips `agent.where_many`
    /// polls. `fleet.status_watch` notices apply rows directly; location
    /// notices start fresh reads.
    private let identityWatches = ComputerWatchLoops()
    private let residenceWatches = ComputerWatchLoops()
    private let locationWatches = ComputerWatchLoops()
    /// Paces the list reads and location reads that notices start
    /// (`NoticeReadPacer`), so the watches never read a computer more often
    /// than the regular poll.
    private let listNoticeReads: NoticeReadPacer
    private let locationNoticeReads: NoticeReadPacer
    /// Computers whose next identity read must ask for the whole list rather
    /// than use a token. The watch and the regular poll can both do that read.
    private var fullIdentityOwed = Set<Int>()
    private var statusWatchOpen = OpenWatches()
    var onChange: (@MainActor (AgentFleetSnapshot) -> Void)?
    var unreadNoticeCount: Int { caches.compactMap(\.unreadNoticeCount).reduce(0, +) }

    private enum FleetReply {
        case list(AgentFleetJoinCache, Set<AgentFleetSnapshot.Source>)
        case location([AgentLocation])
    }

    nonisolated convenience init(client: any ManagementClient) { self.init(clients: [client]) }

    /// `clients` holds every paired computer's client, and at least one.
    /// `noticeReadGap` is the shortest time between two reads that notices
    /// start on one computer. It defaults to the regular poll's interval
    /// (`NoticeReadPacer`).
    nonisolated init(
        clients: [any ManagementClient], disk: AgentFleetDiskCache? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        readSilenceSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        noticeReadGap: Duration = PollCadence.active,
        machineIDs: @escaping @Sendable () -> [String: String] = { ComputerMachineIDs.load() }
    ) {
        self.machineIDs = machineIDs
        listNoticeReads = NoticeReadPacer(gap: noticeReadGap)
        locationNoticeReads = NoticeReadPacer(gap: noticeReadGap)
        precondition(!clients.isEmpty, "the agent list needs a computer to read")
        self.clients = clients
        caches = Array(repeating: AgentFleetJoinCache(), count: clients.count)
        locations = Array(repeating: nil, count: clients.count)
        reads = ComputerReadBatch(count: clients.count * 2, now: now, sleep: readSleep, sleepUntilStuck: readSilenceSleep)
        self.disk = disk
        computerKeys = clients.map { $0.computerID ?? "" }
        self.now = now
    }

    var snapshot: AgentFleetSnapshot? {
        guard var snapshot = merged ?? (clients.count == 1 ? caches[0].snapshot : nil) else { return nil }
        snapshot.unreachable = unreachable
        snapshot.computerStates = computerStates
        return snapshot
    }

    var computerStates: [Int: ComputerReadState] { reads.states.filter { clients.indices.contains($0.key) } }
    var unreachable: Set<Int> {
        Set(clients.indices.filter { index in
            let evidence = (clients[index] as? any PairedComputerClient)?.reachabilitySnapshot
            // A failed fleet request can make its data stale without proving the
            // computer is unreachable, especially while a separate session is ready.
            return evidence?.state != .ready && reads.isUnreachable(index, after: evidence?.lastAnswer)
        })
    }

    /// Computers that haven't answered since the app started, while it isn't known yet that they can't be reached: the first read of
    /// their list still runs. Nothing says that such a one is connected, or when it was seen last.
    var unheard: Set<Int> {
        Set(clients.indices.filter { index in
            let evidence = (clients[index] as? FedManagementClient)?.reachabilitySnapshot
            return evidence?.state != .ready && evidence?.lastAnswer == nil && reads.lastAnswer(of: index) == nil
        }).subtracting(unreachable)
    }

    /// Computers that answer but haven't confirmed that this phone runs the
    /// genuine app, so they offer it no list. Their last rows remain, as for an
    /// unreachable computer. The computer has said why through
    /// `callosum.own_proof_read`, which its client asks once in each session; a
    /// list that is missing for any other reason isn't reported here. The next
    /// poll that reads the list takes the computer out again.
    var unconfirmed: Set<Int> {
        listNotOffered.filter { clients[$0].ownProofReading?.leavesAppUnconfirmed == true }.subtracting(unreachable)
    }

    /// Restores rows before any dial. Keys, rather than saved array positions,
    /// decide which still-paired computer owns and describes each agent.
    func restore() -> AgentFleetSnapshot? {
        guard merged == nil, let restored = disk?.load(computerKeys: computerKeys) else { return snapshot }
        merged = restored
        self.restored = restored
        for index in clients.indices {
            caches[index].restore(
                rows: restored.rows.filter { restored.identitySources[$0.agentId] == index },
                residenceRows: restored.rows.filter {
                    restored.holders[$0.agentId] == index
                        || (restored.holders[$0.agentId] == nil && restored.identitySources[$0.agentId] == index)
                })
        }
        return snapshot
    }

    func fetch(fresh: Bool = false) async throws -> AgentFleetSnapshot {
        startLists(fresh: fresh)
        startLocations(fresh: fresh, newPoll: true)
        await reads.wait(untilStuck: !fresh)
        if clients.count == 1, let error = reads.failures[0] as? AgentFleetInvalidResponse { throw error }
        guard let snapshot else {
            throw reads.failures.values.first ?? AgentFleetInvalidResponse(message: "no computer served its agent list")
        }
        return snapshot
    }

    /// A chat operation refused after a move is evidence against the single-computer
    /// shortcut. Keep checking that agent on later polls so a return is seen.
    func refreshLocation(for agentID: String) async {
        if clients.count == 1 { singleComputerLocationIDs.insert(agentID) }
        startLocations(fresh: true)
        await reads.wait()
    }

    /// With one paired computer nobody asks where its agents run until something shows that one of them moves. Then every poll does.
    func followMove(of agentID: String) {
        guard clients.count == 1, singleComputerLocationIDs.insert(agentID).inserted else { return }
        startLocations(fresh: true)
    }

    func freshlyClaimedHolder(for agentID: String) -> Int? {
        guard let holder = snapshot?.holders[agentID], reads.states[holder + clients.count] == .answered,
              locations[holder]?.contains(where: {
                  $0.agentId == agentID && $0.known && !$0.stale && $0.status == AgentLocation.heldHere && $0.epoch >= 1
              }) == true else { return nil }
        return holder
    }

    func requestFullIdentityOnNextRead(computer: Int) {
        fullIdentityOwed.insert(computer)
    }

    /// Reads `computers` (every computer when nil). A full identity request
    /// is consumed only when a read actually starts for that computer.
    private func startLists(fresh: Bool, computers: [Int]? = nil) {
        let clients = self.clients
        let caches = self.caches
        let pausedStatus = statusWatchOpen
        let fullIdentity = fullIdentityOwed
        // Apply each computer as it answers, retaining the last rows of peers
        // that are still connecting. No task-group join gates publication.
        let started = reads.start(fresh: fresh, computers: computers ?? Array(clients.indices), read: { index in
            var cache = caches[index]
            let client = clients[index]
            let identityParams = fullIdentity.contains(index) ? [:] : cache.request(for: .identity)
            let residenceParams = cache.request(for: .residence)
            async let identity = Self.read(client, FedOperation.agentFleetIdentity.rawValue,
                                           params: identityParams)
            async let residence = pausedStatus.contains(index)
                ? cache.heldCoreReply()
                : Self.read(client, FedOperation.fleetStatus.rawValue, params: residenceParams)
            if clients.count == 1 {
                let identityResult = await identity
                let residenceResult = await residence
                let snapshot = try cache.update(identity: identityResult, residence: residenceResult)
                if snapshot.staleSources.isSuperset(of: [.identity, .residence]),
                   case let .failure(error) = identityResult { throw error }
                return .list(cache, cache.snapshot?.staleSources ?? [])
            }
            let failures = await cache.apply(identity: identity, residence: residence)
            if failures.count == 2 { throw failures[0].1 }
            return .list(cache, Set(failures.map(\.0)))
        }, receive: { [weak self] index, reply in
            guard let self else { return }
            if case let .success(.list(receivedCache, failures)) = reply {
                var cache = receivedCache
                if self.caches[index].watchRevision != cache.watchRevision || self.statusWatchOpen.contains(index) {
                    cache.keepWatchedCore(from: self.caches[index])
                }
                self.caches[index] = cache
                self.sourceFailures[index] = failures
                self.answered.insert(index)
                self.listNotOffered.remove(index)
                self.identityWatches.computerAnswered(index)
                self.residenceWatches.computerAnswered(index)
            } else {
                self.sourceFailures[index] = [.identity, .residence]
                if case let .failure(error) = reply, case .catalogTargetUnavailable? = error.managementFedFailure {
                    self.listNotOffered.insert(index)
                } else {
                    self.listNotOffered.remove(index)
                }
            }
            self.startLocations(fresh: false)
            self.publish()
        })
        fullIdentityOwed.subtract(started)
    }

    /// Asks `computers` (every computer when nil) where the agents run.
    /// `newPoll` marks the poll's own cadence, which skips a computer whose
    /// location watch is open; learning agents the last read didn't cover
    /// still reads it, since the watch only hints at location changes.
    /// If a directory's last answer for an unlocated agent is stale, the poll
    /// retries even with quiet watches: the directory may still be replaying
    /// its log of which computer holds each agent. Fresh answers can leave an
    /// agent unknown indefinitely.
    /// While an agent is leaving a computer, each poll asks that computer. Its
    /// watch says when the move takes another step, but not how long the move
    /// has been waiting for the other computer.
    private func startLocations(fresh: Bool, newPoll: Bool = false, computers: [Int]? = nil) {
        let agentIDs = clients.count > 1
            ? caches.flatMap { $0.computerRead.identity?.rows.map(\.agentId) ?? [] }
            : singleComputerLocationIDs.sorted()
        guard !agentIDs.isEmpty else { return }
        let clients = self.clients
        let ids = Set(agentIDs)
        let coverage = locationWatches.coverage
        let retryStale = newPoll && clients.count > 1 && hasStaleUnlocatedAgent
        let slots = (computers ?? Array(clients.indices)).filter { index in
            let slot = index + clients.count
            let polled = newPoll && (!locationWatches.isOpen(index) ||
                ((coverage.needsRead(index) || retryStale || hasOpenMove(index)) && !locationNoticeReads.isWaiting(index)))
            return fresh || polled || (!reads.isInFlight(slot) && locationRequestedIDs[index] != ids)
        }.map { $0 + clients.count }
        let started = reads.start(fresh: fresh, computers: slots, read: { slot in
            .location(try await clients[slot - clients.count].agentLocations(agentIDs))
        }, receive: { [weak self] slot, reply in
            guard let self else { return }
            if case let .success(.location(found)) = reply {
                let index = slot - clients.count
                // Only a successful reply replaces the directory's last answer.
                self.locations[index] = found
                self.locationWatches.coverage.answered(index, through: coverage.pendingHint(index))
                self.locationWatches.computerAnswered(index)
            }
            self.publish()
            // Identity replies may add agents while a location call is away.
            // Ask the expanded set after that call finishes, never beside it.
            self.startLocations(fresh: false)
        })
        for slot in started { locationRequestedIDs[slot - clients.count] = ids }
    }

    private func hasOpenMove(_ computer: Int) -> Bool {
        locations[computer]?.contains { $0.leaving != nil } ?? false
    }

    private var hasStaleUnlocatedAgent: Bool {
        guard let merged else { return false }
        let unlocated = Set(merged.rows.lazy
            .filter { merged.holders[$0.agentId] == nil && !$0.residenceIsKnown }
            .map(\.agentId))
        guard !unlocated.isEmpty else { return false }
        return locations.contains { reply in
            reply?.contains { $0.stale && unlocated.contains($0.agentId) } ?? false
        }
    }

    // MARK: Watches

    /// Keeps each computer's directory and residence watches open while the
    /// calling task (the home screen's, while the app is in the foreground)
    /// runs, and cancels them when it ends.
    ///
    /// Notices from the directory's identity watch schedule paced list reads,
    /// because they carry no version to order them against reads.
    /// `fleet.status_watch` supplies changed rows and a cursor, applied
    /// directly by `FleetStatusWatch`.
    func runWatches() async {
        let all = Array(clients.indices)
        async let identity: Void = identityWatches.run(all) { index, openChanged in
            makeIdentityLoop(index, openChanged: openChanged)
        }
        async let residence: Void = residenceWatches.run(all) { index, openChanged in
            makeResidenceLoop(index, openChanged: openChanged)
        }
        // Locations matter only with several computers to choose between.
        async let location: Void = locationWatches.run(clients.count > 1 ? all : []) { index, openChanged in
            makeLocationLoop(index, openChanged: openChanged)
        }
        _ = await (identity, residence, location)
        listNoticeReads.cancel()
        locationNoticeReads.cancel()
    }

    /// A notice from `index`'s identity watch: one paced read of
    /// that computer's identity and residence lists.
    private func listsNoticed(_ index: Int, fullIdentity: Bool = false) {
        if fullIdentity { requestFullIdentityOnNextRead(computer: index) }
        listNoticeReads.noticed(index) { [weak self] in
            guard let self else { return }
            startLists(fresh: true, computers: [index])
        }
    }

    private func locationsNoticed(_ index: Int) {
        locationWatches.coverage.noticed(index)
        locationNoticeReads.noticed(index) { [weak self] in
            guard let self, locationWatches.coverage.pendingHint(index) != nil else { return }
            startLocations(fresh: true, computers: [index])
        }
    }

    /// A directory watch can reopen without a notice even when its last
    /// read missed changes. Refresh both directory reads on the new watch;
    /// the first open still gets its baseline from the regular reads.
    private func refreshingAfterReopen(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop.OpenChanged {
        var openedBefore = false
        return { [weak self] open in
            openChanged(open)
            guard open else { return }
            defer { openedBefore = true }
            guard openedBefore else { return }
            self?.listsNoticed(index)
            self?.locationsNoticed(index)
        }
    }

    /// Lets every watch that has gone back to polling try again. Sent when the
    /// home section changes.
    func retryWatches() {
        identityWatches.retry()
        residenceWatches.retry()
        locationWatches.retry()
    }

    /// The identity watch resumes from the token of the last applied read, so
    /// it never resumes ahead of what the list shows. A `resync` reads the
    /// whole list.
    private func makeIdentityLoop(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let now = self.now
        return WatchLoop(client: clients[index], request: { [weak self] in
            (FedOperation.agentFleetIdentityWatch.rawValue, self?.caches[index].request(for: .identity) ?? [:])
        }, apply: { [weak self] body in
            let notice = try JSONDecoder().decode(AgentFleetIdentityNotice.self, from: body)
            switch notice.kind {
            case AgentFleetIdentityNotice.changes:
                self?.listsNoticed(index)
            case AgentFleetIdentityNotice.resync:
                self?.listsNoticed(index, fullIdentity: true)
            default:
                throw AgentFleetInvalidResponse(message: "identity watch sent a \(notice.kind) notice")
            }
        }, openChanged: refreshingAfterReopen(index, openChanged: openChanged), now: { now() })
    }

    /// `fleet.status_watch` resumes from the cursor of the last complete batch
    /// of changed rows it applied.
    private func makeResidenceLoop(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let now = self.now
        return WatchLoop(client: clients[index], request: { [weak self] in
            guard let self else { throw CancellationError() }
            caches[index].reconnectStatusWatch()
            return (FedOperation.fleetStatusWatch.rawValue, caches[index].statusWatchRequest)
        }, apply: { [weak self] body in
            guard let self else { return }
            if try caches[index].applyStatusNotice(body) {
                sourceFailures[index]?.remove(.residence)
                publish()
            }
        }, openChanged: { [weak self] open in
            self?.statusWatchOpen.changed(index, open: open)
            openChanged(open)
        }, now: { now() })
    }

    /// The location watch always opens without a cursor, so it starts with
    /// `resync` and the phone reads every location before relying on it.
    /// Every notice re-reads the locations of every agent the phone knows.
    private func makeLocationLoop(_ index: Int, openChanged: @escaping WatchLoop.OpenChanged) -> WatchLoop {
        let now = self.now
        return WatchLoop(client: clients[index], request: {
            (FedOperation.agentWhereWatch.rawValue, [:])
        }, apply: { [weak self] body in
            _ = try JSONDecoder().decode(AgentWhereNotice.self, from: body)
            self?.locationsNoticed(index)
        }, openChanged: refreshingAfterReopen(index, openChanged: openChanged), now: { now() })
    }

    private func publish() {
        var stale = Set(sourceFailures.values.flatMap { $0 })
        if answered.count < clients.count { stale.formUnion([.identity, .residence]) }
        if clients.count > 1, clients.indices.contains(where: { reads.states[$0 + clients.count] != .answered }) {
            stale.insert(.location)
        }
        let machineIDs = clients.count > 1 ? self.machineIDs() : [:]
        let reads = clients.indices.map { index -> ComputerFleetRead in
            var read = caches[index].computerRead
            read.locations = locations[index]
            read.machineID = machineIDs[computerKeys[index]]
            return read
        }
        // Until some computer has served its agent list there is nothing to
        // show, and an empty list would read as a computer with no agents.
        guard reads.contains(where: { $0.identity != nil }) else { return }
        let fleet: MergedAgentFleet
        if clients.count == 1, let joined = caches[0].snapshot {
            // A single computer keeps its last complete identity/prefrontal join
            // when either half fails, rather than publishing a partial update.
            let movedAway = Set((locations[0] ?? []).filter {
                $0.known && !$0.stale && $0.status == AgentLocation.heldElsewhere
            }.map(\.agentId))
            let leaving = Dictionary((locations[0] ?? []).compactMap { answer in answer.leaving.map { (answer.agentId, $0) } },
                                     uniquingKeysWith: { first, _ in first })
            if movedAway.isEmpty, leaving.isEmpty {
                fleet = MergedAgentFleet(rows: joined.rows, holders: joined.holders,
                                         identitySources: joined.identitySources)
            } else {
                let identities = Dictionary((reads[0].identity?.rows ?? []).map { ($0.agentId, $0) },
                                            uniquingKeysWith: { first, _ in first })
                let rows = joined.rows.map { row in
                    guard movedAway.contains(row.agentId), let identity = identities[row.agentId] else {
                        var row = row
                        row.computerMove = leaving[row.agentId]
                        return row
                    }
                    return AgentFleetRow(identity: identity, core: nil)
                }
                fleet = MergedAgentFleet(rows: rows, holders: joined.holders.filter { !movedAway.contains($0.key) },
                                         identitySources: joined.identitySources)
            }
        } else {
            fleet = AgentFleetMerge.merge(reads, previousHolders: confirmedHolders)
        }
        confirmedHolders = fleet.confirmedHolders
        var holders = fleet.holders
        let rows = fleet.rows.map { row -> AgentFleetRow in
            // A cached holding computer may not have answered yet. A peer's
            // partial location view must not erase its last known residence.
            guard holders[row.agentId] == nil,
                  let holder = restored?.holders[row.agentId], !answered.contains(holder),
                  let cached = restored?.rows.first(where: { $0.agentId == row.agentId }) else { return row }
            holders[row.agentId] = holder
            let identity = AgentFleetIdentityRow(
                agentId: row.agentId, displayName: row.displayName ?? row.agentId,
                tag: row.tag ?? "", labels: row.labels, role: row.role ?? "",
                avatar: row.avatar, project: row.project, workspace: row.workspace)
            let core = caches[holder].computerRead.residence?.first { $0.agentId == cached.agentId }
            return AgentFleetRow(identity: identity, core: core)
        }
        let snapshot = AgentFleetSnapshot(
            rows: rows, staleSources: stale,
            holders: holders, identitySources: fleet.identitySources,
            unreachable: self.unreachable)
        merged = snapshot
        disk?.save(snapshot, computerKeys: computerKeys)
        if let snapshot = self.snapshot { onChange?(snapshot) }
    }

    private static func read(
        _ client: any ManagementClient, _ method: String, params: [String: any Sendable]
    ) async -> Result<Data, Error> {
        do { return .success(try await client.call(method: method, params: params)) }
        catch { return .failure(error) }
    }
}
