import Foundation

/// The stable avatar identity and renderer dispatch fields carried by a fleet row.
struct AgentAvatar: Codable, Equatable, Hashable, Sendable {
    let fingerprint: String
    let type: String
    let version: Int?
}

/// A validated request body for the producer's bounded avatar batch read.
struct AgentAvatarReadRequest: Codable, Equatable, Sendable {
    static let operation = FedOperation.agentAvatarRead.rawValue
    static let maximumAgentIDs = 64

    let agentIds: [String]

    init(agentIds: [String]) throws {
        guard (1...Self.maximumAgentIDs).contains(agentIds.count) else {
            throw ValidationError.invalidAgentIDCount(agentIds.count)
        }
        guard agentIds.allSatisfy({ !$0.isEmpty }) else {
            throw ValidationError.emptyAgentID
        }
        self.agentIds = agentIds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let agentIds = try container.decode([String].self, forKey: .agentIds)
        guard (1...Self.maximumAgentIDs).contains(agentIds.count),
              agentIds.allSatisfy({ !$0.isEmpty }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .agentIds,
                in: container,
                debugDescription: "agent.avatar_read requires 1 to 64 non-empty agent ids")
        }
        self.agentIds = agentIds
    }

    enum ValidationError: Error, Equatable {
        case invalidAgentIDCount(Int)
        case emptyAgentID
    }
}

/// One stored avatar returned by `agent.avatar_read`.
struct AgentAvatarReadRow: Codable, Equatable, Sendable {
    let agentId: String
    let genome: String
    let type: String
    let version: Int?
    let fingerprint: String?

    init(agentId: String, genome: String, type: String, version: Int?, fingerprint: String? = nil) {
        self.agentId = agentId
        self.genome = genome
        self.type = type
        self.version = version
        self.fingerprint = fingerprint
    }
}

/// The sparse reply to an avatar batch read. Missing stored genomes produce no row.
struct AgentAvatarReadReply: Codable, Equatable, Sendable {
    let avatars: [AgentAvatarReadRow]
}

/// A fleet avatar combined with the full genome needed by the renderer.
struct ResolvedAgentAvatar: Equatable, Hashable, Sendable {
    let agentId: String
    let fingerprint: String
    let genome: String
    let type: String
    let version: Int?
}

/// Holds immutable genomes under their content identity and plans bounded cold reads.
struct AgentAvatarGenomeCache: Sendable {
    private typealias StoredAvatar = AvatarGenomeDiskStore.Entry

    /// Agents per avatar read. A wild genome is 32 KiB as hex, and a session
    /// sends one message at a time, so a reply of four keeps an ask from
    /// waiting long behind creatures on a slow link.
    static let fetchBatchSize = 4

    private var avatarsByFingerprint: [String: StoredAvatar] = [:]
    /// Where genomes outlive the process; nil keeps them in memory only.
    private let disk: AvatarGenomeDiskStore?

    init(disk: AvatarGenomeDiskStore? = nil) {
        self.disk = disk
    }

    /// Brings into memory the genomes the disk holds for these agents'
    /// fingerprints, so planning reads asks only for what neither holds.
    mutating func loadFromDisk(for agents: [AgentFleetRow]) {
        guard let disk else { return }
        for agent in agents {
            guard let fingerprint = agent.avatar?.fingerprint,
                  avatarsByFingerprint[fingerprint] == nil,
                  let entry = disk.load(fingerprint: fingerprint)
            else { continue }
            avatarsByFingerprint[fingerprint] = entry
        }
    }

    /// Returns requests only for fingerprints not already held,
    /// `fetchBatchSize` agents at a time.
    func readRequestsForMissingAvatars(
        in agents: [AgentFleetRow]
    ) throws -> [AgentAvatarReadRequest] {
        var seenFingerprints: Set<String> = []
        let missingAgentIDs = agents.compactMap { agent -> String? in
            guard let avatar = agent.avatar,
                  avatarsByFingerprint[avatar.fingerprint] == nil,
                  seenFingerprints.insert(avatar.fingerprint).inserted
            else { return nil }
            return agent.agentId
        }

        return try stride(
            from: 0,
            to: missingAgentIDs.count,
            by: Self.fetchBatchSize
        ).map { start in
            let end = min(start + Self.fetchBatchSize, missingAgentIDs.count)
            return try AgentAvatarReadRequest(agentIds: Array(missingAgentIDs[start..<end]))
        }
    }

    /// Files each returned genome under its own fingerprint. Returns the fleet
    /// descriptors that no longer match the stored avatars on this computer.
    @discardableResult
    mutating func store(
        _ reply: AgentAvatarReadReply,
        for requestedAgents: [AgentFleetRow]
    ) -> [String: String] {
        var fingerprintsByAgentID: [String: String] = [:]
        for agent in requestedAgents {
            guard let fingerprint = agent.avatar?.fingerprint else { continue }
            fingerprintsByAgentID[agent.agentId] = fingerprint
        }

        var mismatches: [String: String] = [:]
        for avatar in reply.avatars {
            guard let requested = fingerprintsByAgentID[avatar.agentId] else { continue }
            // Older directories don't include a fingerprint in the reply.
            let fingerprint = avatar.fingerprint ?? requested
            if fingerprint != requested { mismatches[avatar.agentId] = requested }
            let stored = StoredAvatar(
                genome: avatar.genome,
                type: avatar.type,
                version: avatar.version)
            guard avatarsByFingerprint[fingerprint] != stored else { continue }
            avatarsByFingerprint[fingerprint] = stored
            disk?.save(stored, fingerprint: fingerprint)
        }
        return mismatches
    }

    func resolvedAvatar(for agent: AgentFleetRow) -> ResolvedAgentAvatar? {
        guard let descriptor = agent.avatar,
              let stored = avatarsByFingerprint[descriptor.fingerprint]
        else { return nil }

        return ResolvedAgentAvatar(
            agentId: agent.agentId,
            fingerprint: descriptor.fingerprint,
            genome: stored.genome,
            type: stored.type,
            version: stored.version)
    }
}

extension ManagementClient {
    func agentAvatarRead(_ request: AgentAvatarReadRequest) async throws -> AgentAvatarReadReply {
        let data = try await call(
            method: FedOperation.agentAvatarRead.rawValue,
            params: ["agentIds": request.agentIds])
        return try JSONDecoder().decode(AgentAvatarReadReply.self, from: data)
    }
}

/// The genome matching a fleet row, and the avatar to draw while it is missing.
struct AgentFleetAvatarRow: Identifiable, Equatable, Sendable {
    let agent: AgentFleetRow
    let resolvedAvatar: ResolvedAgentAvatar?
    let displayAvatar: ResolvedAgentAvatar?

    init(agent: AgentFleetRow, resolvedAvatar: ResolvedAgentAvatar?, previousAvatar: ResolvedAgentAvatar? = nil) {
        self.agent = agent
        self.resolvedAvatar = resolvedAvatar
        self.displayAvatar = resolvedAvatar ?? previousAvatar
    }

    var id: String { agent.agentId }
}

/// Fetches fleet rows and incrementally fills their separately stored avatar genomes.
@MainActor final class AgentFleetAvatarLoader {
    /// Every paired computer's client, in the saved order.
    private let clients: [any ManagementClient]
    private var cache: AgentAvatarGenomeCache
    private let fleet: AgentFleetStore
    private let avatarReads: ComputerReadBatch<[(AgentAvatarReadReply, [AgentFleetRow])]>
    private var agents: [AgentFleetRow] = []
    private var identitySources: [String: Int] = [:]
    private struct CheckedDescriptor: Sendable {
        let fingerprint: String
        let computer: Int
    }
    /// A stale row gets one forced identity read, even if a later avatar reply
    /// still disagrees. A new descriptor or source can request a new check.
    private var recheckedDescriptors: [String: CheckedDescriptor] = [:]
    private var fetching = 0
    /// Changes only when the agent rows, their resolved avatars, or the
    /// computers holding them change.
    private(set) var presentationRevision = 0
    private var presentedRows: [AgentFleetAvatarRow]?
    private var displayedAvatars: [String: ResolvedAgentAvatar] = [:]
    private var presentedHolders: [String: Int] = [:]
    var onChange: (@MainActor ([AgentFleetAvatarRow]) -> Void)?
    var onStatusChange: (@MainActor () -> Void)?
    /// Leaves the failures out of the rows that the person has seen.
    var failedTurnsSeen: FailedTurnsSeen?
    var computerStates: [Int: ComputerReadState] { fleet.computerStates }
    func confirmedResidenceEpoch(for agentID: String, on computer: Int) -> Int64? {
        fleet.confirmedResidenceEpoch(for: agentID, on: computer)
    }
    func confirmedMember(of agentID: String) -> String? { fleet.confirmedMember(of: agentID) }
    var unreadNoticeCount: Int { fleet.unreadNoticeCount }
    var unavailableForBackgroundReads: Set<Int> {
        Set(clients.indices.filter { computerStates[$0] != .answered })
    }
    private(set) var staleSources: Set<AgentFleetSnapshot.Source> = []
    /// The computer holding each agent, as an index into `clients`, from the
    /// last list that read (`AgentFleetSnapshot.holders`). An agent missing
    /// here runs on no computer the phone can name.
    private(set) var holders: [String: Int] = [:]
    /// Failed or long-pending list reads, as indexes into `clients`.
    var unreachable: Set<Int> { fleet.unreachable }
    /// Computers that haven't answered yet (`AgentFleetStore.unheard`).
    var unheard: Set<Int> { fleet.unheard }
    /// Computers that answer but haven't confirmed this app (`AgentFleetStore.unconfirmed`).
    var unconfirmed: Set<Int> { fleet.unconfirmed }
    /// Computers that are being brought back from a backup (`AgentFleetStore.comingBack`).
    var comingBack: Set<Int> { fleet.comingBack }

    /// `genomeStore` keeps fetched genomes across launches. The app passes
    /// `.standard`; without one, genomes last only as long as this loader.
    nonisolated convenience init(client: any ManagementClient, genomeStore: AvatarGenomeDiskStore? = nil) {
        self.init(clients: [client], genomeStore: genomeStore)
    }

    /// `clients` holds every paired computer's client, and at least one.
    nonisolated init(clients: [any ManagementClient], genomeStore: AvatarGenomeDiskStore? = nil,
                     fleetCache: AgentFleetDiskCache? = nil, fleet: AgentFleetStore? = nil,
                     now: @escaping @Sendable () -> Date = { Date() },
                     readSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.clients = clients
        self.cache = AgentAvatarGenomeCache(disk: genomeStore)
        self.fleet = fleet ?? AgentFleetStore(clients: clients, disk: fleetCache, now: now, readSleep: readSleep)
        self.avatarReads = ComputerReadBatch(count: clients.count, now: now, sleep: readSleep)
    }

    func fetch() async throws -> [AgentFleetAvatarRow] {
        fetching += 1
        defer { fetching -= 1 }
        fleet.onChange = { [weak self] snapshot in
            guard let self else { return }
            self.adopt(snapshot, readAvatars: self.fetching == 0)
        }
        let snapshot: AgentFleetSnapshot
        do { snapshot = try await fleet.fetch() }
        catch {
            staleSources = fleet.snapshot?.staleSources ?? [.identity, .residence]
            throw error
        }
        adopt(snapshot)
        // One computer retains the original fully-decorated fetch. With peers,
        // genomes are decoration and never hold the fleet's answer hostage.
        if clients.count == 1 { await avatarReads.wait(untilStuck: true) }
        return rows
    }

    /// Where the order of the row is kept, too.
    var joined: JoinedLists { fleet.joined }

    func restore() -> [AgentFleetAvatarRow]? {
        guard let snapshot = fleet.restore() else { return nil }
        adopt(snapshot, readAvatars: false)
        return rows
    }

    var heldAgentIDs: [String] { agents.map(\.agentId) }

    var rows: [AgentFleetAvatarRow] {
        agents.map { agent in
            AgentFleetAvatarRow(
                agent: agent, resolvedAvatar: cache.resolvedAvatar(for: agent),
                previousAvatar: agent.avatar == nil ? nil : displayedAvatars[agent.agentId])
        }
    }

    func waitForAvatars() async { await avatarReads.wait() }

    func refreshLocation() async { await fleet.refreshLocation() }

    func absence(of agentID: String) -> AgentAbsence? { fleet.absence(of: agentID) }

    func freshlyClaimedHolder(for agentID: String) -> Int? { fleet.freshlyClaimedHolder(for: agentID) }

    func changeQuiet(_ change: AgentQuietChange, for agentID: String) async throws -> [AgentQuietLayer] {
        guard let holder = holders[agentID], computerStates[holder] == .answered,
              !unreachable.contains(holder) else { throw AgentQuietWriteProblem.noHolder }
        let confirmation = try await clients[holder].changeAgentQuiet(change, agentID: agentID)
        guard holders[agentID] == holder, let index = agents.firstIndex(where: { $0.id == agentID }) else {
            throw AgentQuietWriteProblem.noHolder
        }
        let layers = confirmation.layers(updating: agents[index].quietLayers)
        if agents[index].quietLayers != layers {
            agents[index].quietLayers = layers
            publishIfChanged()
        }
        return layers
    }

    /// The person has this Fonso's chat in front of them, where the error
    /// stands. Whether that changed the rows, which are published then.
    @discardableResult
    func sawChat(of agentID: String) -> Bool {
        guard let failedTurnsSeen, let index = agents.firstIndex(where: { $0.id == agentID }),
              let failure = agents[index].lastTurnFailure else { return false }
        failedTurnsSeen.see(failure, of: agentID)
        agents[index].lastTurnFailure = nil
        publishIfChanged()
        return true
    }

    /// Keeps the agent directory's watches open while the calling task runs
    /// (see `AgentFleetStore.runWatches()`).
    func runWatches() async { await fleet.runWatches() }

    /// Lets every watch that has gone back to polling try again.
    func retryWatches() { fleet.retryWatches() }

    private func adopt(_ snapshot: AgentFleetSnapshot, readAvatars: Bool = true) {
        staleSources = snapshot.staleSources
        holders = snapshot.holders
        agents = snapshot.rows.map { row in
            var row = row
            if let failure = row.lastTurnFailure, failedTurnsSeen?.hasSeen(failure, of: row.id) == true { row.lastTurnFailure = nil }
            return row
        }
        identitySources = snapshot.identitySources
        if !recheckedDescriptors.isEmpty {
            recheckedDescriptors = agents.reduce(into: [:]) { kept, row in
                guard let checked = recheckedDescriptors[row.agentId], row.avatar?.fingerprint == checked.fingerprint,
                      (identitySources[row.agentId] ?? 0) == checked.computer else { return }
                kept[row.agentId] = checked
            }
        }
        cache.loadFromDisk(for: agents)
        onStatusChange?()
        publishIfChanged()
        guard readAvatars else { return }
        let clients = self.clients
        let bySource = Dictionary(grouping: agents) { snapshot.identitySources[$0.agentId] ?? 0 }
        let requests = bySource.mapValues { (try? cache.readRequestsForMissingAvatars(in: $0)) ?? [] }
        avatarReads.start(computers: bySource.keys.filter { !(requests[$0]?.isEmpty ?? true) }, read: { index in
            var replies: [(AgentAvatarReadReply, [AgentFleetRow])] = []
            for request in requests[index] ?? [] {
                let reply = try await ManagementReadPriority.withBackground {
                    try await clients[index].agentAvatarRead(request)
                }
                let ids = Set(request.agentIds)
                replies.append((reply, (bySource[index] ?? []).filter { ids.contains($0.agentId) }))
            }
            return replies
        }, receive: { [weak self] index, result in
            guard let self else { return }
            if case let .success(replies) = result {
                var mismatches: [String: String] = [:]
                for (reply, requested) in replies {
                    mismatches.merge(self.cache.store(reply, for: requested)) { _, newer in newer }
                }
                self.recheckIdentity(for: mismatches, computer: index)
                self.publishIfChanged()
            }
        })
    }

    private func recheckIdentity(for mismatches: [String: String], computer: Int) {
        guard !mismatches.isEmpty else { return }
        var recheck = false
        for agent in agents where (identitySources[agent.agentId] ?? 0) == computer {
            guard let requested = mismatches[agent.agentId], agent.avatar?.fingerprint == requested,
                  recheckedDescriptors[agent.agentId] == nil else { continue }
            recheckedDescriptors[agent.agentId] = CheckedDescriptor(fingerprint: requested, computer: computer)
            recheck = true
        }
        if recheck { fleet.requestFullIdentityOnNextRead(computer: computer) }
    }

    private func publishIfChanged() {
        let current = rows
        guard presentedRows != current || presentedHolders != holders else { return }
        presentedRows = current
        displayedAvatars = current.reduce(into: [:]) { $0[$1.id] = $1.displayAvatar }
        presentedHolders = holders
        presentationRevision += 1
        onChange?(current)
    }
}
