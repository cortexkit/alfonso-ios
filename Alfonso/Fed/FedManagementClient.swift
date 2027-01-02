import CryptoKit
import Foundation
import Network
import SubcChatAskSupport
import SubcFed

/// The live ManagementClient. It sends management calls to the daemon on one
/// paired computer over SubcFed, the encrypted transport library the computer
/// side uses too (sessions use the Noise IK handshake). The actor owns one
/// SubcFed client for its computer and connects on the first call.
///
/// The transport is used as SubcFed ships it: the device's private key stays in
/// SubcFed's Keychain store (`FedKeychainPrivateKeyStore`), connections are made
/// by its `FedNetworkDialFactory`, and this app has no message framing or
/// encryption code of its own. A copy of any of these here could stop matching
/// the computer's side, and nothing would fail until a connection attempt did.
actor FedManagementClient: ModuleRoutingClient, ManagementCatalogSource {
    private let target: FedManagementTarget
    private let readQueue = ManagementReadQueue()
    private var cataloguedMutations: [String: Set<String>] = [:]
    private var blockLiftedAt: ContinuousClock.Instant?
    private var client: SubcFedClient?
    private var appAttestProvider: PhoneAppAttestProvider?
    private let authorizationGate: OperatorAuthorizationGate
    private var authorizationSessionWatcher: Task<Void, Never>?
    private var catalogWatcher: Task<Void, Never>?
    /// What this client shares with every other paired computer's client: the
    /// rendezvous control socket and the transport state store (`PhoneLink`).
    nonisolated let link: PhoneLink
    private let accountGeneration: UUID?
    /// The rendezvous socket this client's last dial used, so a refresh closes
    /// that socket only while it is still the one held (`dropRendezvous`).
    private var lastRendezvous: FedRendezvousClient?

    /// Whether the last dial reused a held control socket or opened a new one.
    ///
    /// Without this the timing report is ambiguous: a fast rendezvous phase
    /// could mean the network was quick or that nothing happened at all, and
    /// those support opposite conclusions about where the time goes.
    private var reusedRendezvous = false
    /// The computer this client talks to.
    private let computer: PairedComputer
    private let connectionLog: ConnectionLog
    private let backgroundTime: ChangeBackgroundTime

    nonisolated var computerID: String? { computer.id }

    struct Reachability: Sendable {
        enum State: Sendable { case unknown, ready, closed, answered }
        fileprivate(set) var state: State = .unknown
        fileprivate(set) var lastAnswer: ContinuousClock.Instant?
        /// Counts only while the computer can't be reached.
        fileprivate(set) var absence: ComputerAbsence = .silent
    }

    private let reachability = LockedValue(Reachability())
    private var absenceEvidence = ComputerAbsenceEvidence()
    private var reachabilityState: Reachability.State = .unknown
    private var reachabilityObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var pairingSessionObservers: Set<UUID> = []
    private var catalogObservers: Set<UUID> = []
    nonisolated var reachabilitySnapshot: Reachability { reachability.withLock { $0 } }

    func reachabilityChanges(includeSessionReplacements: Bool = false, includeCatalogChanges: Bool = false) -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeReachabilityObserver(id) }
        }
        reachabilityObservers[id] = continuation
        if includeSessionReplacements { pairingSessionObservers.insert(id) }
        if includeCatalogChanges { catalogObservers.insert(id) }
        continuation.yield()
        return stream
    }

    private func removeReachabilityObserver(_ id: UUID) {
        reachabilityObservers[id] = nil
        pairingSessionObservers.remove(id)
        catalogObservers.remove(id)
    }

    /// Inspects the installed session without starting a dial. SubcFed also
    /// verifies that it is still ready when the offer watch actually opens.
    func installedPairingSession() async -> (id: String, fed: SubcFedClient)? {
        guard let fed = client, case let .ready(id) = await fed.connection.state, client === fed else { return nil }
        return (id, fed)
    }

    func installedGeminiClient(serial: UInt64) async throws -> SubcFedClient {
        guard geminiSessionIsCurrent(serial), let session = await installedPairingSession(),
              geminiSessionIsCurrent(serial) else { throw ManagementDispatchVeto() }
        return session.fed
    }

    private func publishAbsence() {
        let absence = absenceEvidence.absence
        let isNew = reachability.withLock { evidence in
            defer { evidence.absence = absence }
            return evidence.absence != absence
        }
        if isNew { for observer in reachabilityObservers.values { observer.yield() } }
    }

    private func publishReachability(_ state: Reachability.State) {
        let changed = reachabilityState != state
        let positive = state == .ready || state == .answered
        if positive {
            absenceEvidence = ComputerAbsenceEvidence()
            publishAbsence()
        }
        guard changed || positive else { return }
        reachabilityState = state
        reachability.withLock { evidence in
            if positive || evidence.state == .ready {
                // The ready session was evidence until it closed. Older fleet reads
                // should not bring back a failure that this session already cleared.
                evidence.lastAnswer = .now
            }
            evidence.state = state
        }
        if changed { for observer in reachabilityObservers.values { observer.yield() } }
    }

    private func recordSuccessfulCall(on fed: SubcFedClient) {
        guard client === fed else { return }
        publishReachability(reachabilityState == .ready ? .ready : .answered)
    }

    private func recordFailedCall(on fed: SubcFedClient) {
        if client === fed, reachabilityState == .answered { publishReachability(.closed) }
    }

    /// Yields once for each new session this client installs (after a dialled
    /// session's machine ID is recorded; the session re-enrollment installs
    /// has none to record), and never for a call that reuses the installed
    /// session. The app reads each paired computer's push sender
    /// keys on every new session (`PushSenderKeySync`), so this is how it
    /// learns of one. Yielding never waits for the reader, so the call that
    /// dialled is never held up. One reader at a time, as for any
    /// `AsyncStream`; the app's listener drains it for as long as the
    /// transport lives.
    nonisolated let sessionsInstalled: AsyncStream<Void>
    private nonisolated let sessionInstalled: AsyncStream<Void>.Continuation

    /// Applied catalogs from the live installed client, including snapshots
    /// that arrive after hello. One reader, owned by the transport listener.
    nonisolated let catalogsChanged: AsyncStream<Void>
    private nonisolated let catalogChange: AsyncStream<Void>.Continuation

    /// Yields when something the share sheet needs about this computer may
    /// have changed: a new session (and with it what the computer's hello
    /// said it supports), or new addresses learned for it. The app then
    /// refreshes the share directory from `shareFacts()`
    /// (`ShareDirectoryPublisher`). Never waits for the reader.
    nonisolated let shareFactsChanged: AsyncStream<Void>
    private nonisolated let shareFactsChange: AsyncStream<Void>.Continuation
    /// Yields when the installed session ends: a teardown (`disconnect`), or
    /// the session dying on its own. The app then drops what it read over
    /// that session (`ConfigConsentKeyRegistry.sessionEnded`). Never waits for
    /// the reader.
    nonisolated let sessionsEnded: AsyncStream<Void>
    private nonisolated let sessionEnd: AsyncStream<Void>.Continuation
    /// Counts the sessions this client has installed.
    private var installedSessions: UInt64 = 0
    private let presenceOpener = PresenceWatchOpener()
    /// Nil between live sessions, even when the SDK keeps the client.
    private let sessionSnapshot = LockedValue<UInt64?>(nil)
    private var liveSession: UInt64? {
        get { presenceSessionSerial() }
        set { sessionSnapshot.withLock { $0 = newValue } }
    }

    // The transport can check this session just before writing, without
    // waiting on the management client actor.
    nonisolated func presenceSessionSerial() -> UInt64? { sessionSnapshot.withLock { $0 } }
    /// The direct (LAN and public) candidates of the last dial that
    /// connected. Kept across a later relay-only dial, because they are where
    /// the share sheet can reach the computer when it is reachable directly.
    private var lastDirectCandidates: [FedPeerCandidate] = []
    /// Whether the computer's hello on the last installed session said it
    /// serves share sessions; nil before any session in this run.
    private var advertisedShareV1: Bool?

    /// This phone's account pins and the folder its connection state is kept in.
    private let account: FedSettings

    /// Asks the account whether this phone is still in it. True only for a
    /// clear yes (`DeviceTokenRenewal.isStillInAccount()`).
    private let isStillInAccount: @Sendable () async -> Bool
    /// Where the goodbyes of computers that ended the pairing are kept (`EndedPairings`).
    private let settings: UserDefaults
    /// How many goodbyes this computer has sent that say it doesn't know the
    /// phone. An answer of the account to an earlier one doesn't count for a later.
    private var goodbyes = 0
    private var askingAccount = false

    /// Last observed winner. Screens read currentConnection() instead: SubcFed
    /// can replace the session before the state observer gets to that event.
    private weak var pathOwner: SubcFedClient?
    private var pathSessionID: String?
    private weak var dialCycle: DialCyclePlan?
    private var reconnect = ReconnectPath()
    private(set) var connectedVia: ConnectionPath?

    /// The endpoint used by the ready direct session, never a configured guess.
    /// Relay sessions have no direct endpoint to name.
    private(set) var connectedAddress: String?

    /// Reports only an installed, ready session. Reading Settings must not
    /// start a dial, and a transport that ended between polls must not lend
    /// its old path to the next screen.
    func connectionSnapshot() async -> ComputerConnectionSnapshot {
        await currentConnection().snapshot
    }

    func currentConnection() async -> (snapshot: ComputerConnectionSnapshot, address: String?) {
        guard let client else { return (.disconnected, nil) }
        let generation = dialGeneration
        let state = await client.state
        guard self.client === client, generation == dialGeneration, Self.isReusable(state) else {
            return (.disconnected, nil)
        }
        guard client === pathOwner, case let .ready(id) = state, id == pathSessionID else {
            return (.init(isReady: true), nil)
        }
        return (.init(isReady: true, connectedVia: connectedVia, lanPathUnavailable: lanPathUnavailable), connectedAddress)
    }

    /// What the dial is doing right now, while it is still running.
    ///
    /// Without this the bar shows the PREVIOUS session's text for the whole
    /// dial, so the one state worth distinguishing — authenticated on the relay
    /// pipe and waiting for the computer to arrive — looks identical to a hang. It is
    /// a healthy wait with a known end, and it is the state during which
    /// retrying is actively harmful.
    private(set) var dialStatus: String?

    /// The relay-construction backoff: whether the next construction may attempt
    /// the relay rung, and the recorded reason when it may not. See `RelayBackoff`
    /// for why a success must clear the recorded failure.
    private var relayBackoff = RelayBackoff()

    /// A failed control-socket open has its own retry window, independent of relay.
    private var rendezvousBackoff = RelayBackoff()

    private var wanFailureNote: String? {
        rendezvousBackoff.recordedFailure ?? relayBackoff.recordedFailure
    }

    /// What the last connection attempt cost, phase by phase.
    ///
    /// A slow connect is otherwise unattributable: the seconds are spread across
    /// a rendezvous round trip, a grant exchange, candidate dialling and a Noise
    /// handshake, and from outside they are one wait. Held for the last attempt
    /// only and readable from the connection screen, because a phone on a
    /// cellular network is where this happens and cannot be attached to a
    /// debugger.
    private(set) var lastDialTrace: DialTrace?

    private(set) var lastSessionSetup: SessionSetupTimings?
    private var lastSetupSessionID: String?
    /// The session in use when it came up without App Attest proof for a
    /// reason that can pass: Apple's service didn't answer, the keychain was
    /// still locked, or the reason is unknown. A phone woken in the background
    /// by a push dials before either can answer. Without proof the computer
    /// offers only the operations granted to the phone by hand, so the next
    /// return to the foreground dials again, once (`foregroundDidReturn()`).
    private var unprovenSessionID: String?
    /// Whether this computer has answered `own_proof_read` with a `session_proven`
    /// member. One that omits it is older: the phone knows nothing about the
    /// session's signature from it and keeps the local `dialsAgainForProof` rule.
    private var answersSessionProven = false
    /// Whether a session in this unproven stretch has already been marked for one
    /// proof redial. Local signing failures (`dialsAgainForProof`) and a
    /// `session_proven: false` answer share this one mark so they never add up to
    /// two dials in a row; a `session_proven: true` answer clears it.
    private var proofRedialMarkedSinceProven = false
    private var ownProofCheckTask: Task<Void, Never>?
    private(set) var ownProofReadsCompletedForTesting = 0
    private let latestOwnProofReading = LockedValue<OwnProofAnswer.Reading?>(nil)
    nonisolated var ownProofReading: OwnProofAnswer.Reading? { latestOwnProofReading.withLock { $0 } }

    /// Calls on this launch that took a second or more, newest last.
    ///
    /// The computer's audit log times only its own side of a call, which can be a few
    /// milliseconds while the phone waits seconds for the same call. This is the
    /// phone's side, readable from the connection screen on a device that
    /// cannot be attached to a debugger.
    private(set) var slowCalls: [SlowCall] = []

    /// Where the time went in the last change sent and the last read, split by
    /// the transport into admission, round trip, queueing and local handling.
    /// Nil when there is no connection or no call of that kind has finished.
    func lastCallTimings() async -> (change: FedCallTimings?, read: FedCallTimings?) {
        guard let client else { return (nil, nil) }
        return (await client.lastMutationTimings, await client.lastPureCallTimings)
    }

    /// The protocol features the current session settled on with the computer, or
    /// nil when there is no ready session.
    ///
    /// Nothing else on either side records this, so it is the only way to tell
    /// which wire a timing on the connection screen was measured over: a session
    /// that settled on `effects-v2` checks open changes in batches, one on
    /// `effects-v1` one at a time.
    func negotiatedFeatures() async -> [String]? {
        guard let client else { return nil }
        let features = await client.negotiatedFeatures
        // The transport clears the list when the session ends, so an empty
        // list means no session is ready, not a session with no features.
        return features.isEmpty ? nil : features
    }

    /// Whether the computer's authenticated hello on `session` said it serves
    /// share sessions (`share-v1`), so the share sheet may send to it directly.
    ///
    /// Read from the features the computer itself listed, not the ones the
    /// session settled on: this phone's ordinary hello deliberately never
    /// lists `share-v1`, because share frames belong only on a separate share
    /// connection, so the settled set never contains it. The list is empty
    /// while no session is ready, which reads as no support.
    static func shareV1Advertised(by session: SubcFedClient) async -> Bool {
        shareV1Advertised(inPeerFeatures: await session.peerAdvertisedFeatures)
    }

    /// The rule itself, over the computer's listed features.
    static func shareV1Advertised(inPeerFeatures features: [String]) -> Bool {
        features.contains(FedShareCodec.feature)
    }

    /// What the share sheet needs to reach this computer by itself: its
    /// direct addresses and whether it serves share sessions (nil when no
    /// session in this run has said). Never a relay: share sessions are direct
    /// only.
    func shareFacts() -> ShareDirectoryPublisher.Facts {
        var seen = Set<String>()
        var lan: [FedLANDirectCandidate] = []
        var publicCandidates: [FedPublicDirectCandidate] = []
        for candidate in lastDirectCandidates {
            switch candidate {
            case let .lanDirect(address):
                if seen.insert(PeerAddressSelection.endpointKey((address.host, address.port))).inserted {
                    lan.append(address)
                }
            case let .publicDirect(address):
                publicCandidates.append(address)
            case .relay:
                break
            }
        }
        // The computer's own published LAN addresses, which the last dial may
        // not have needed, so the share sheet can still try them at home.
        let learned = addressCache.addresses(peerPublicKeyHex: computer.peerPublicKeyHex)
        for (index, entry) in learned.enumerated() {
            guard let endpoint = PeerAddressSelection.splitHostPort(entry),
                  seen.insert(PeerAddressSelection.endpointKey(endpoint)).inserted,
                  let candidate = try? FedLANDirectCandidate(
                      candidateID: "share-lan-\(index)", host: endpoint.host, port: endpoint.port)
            else { continue }
            lan.append(candidate)
        }
        return ShareDirectoryPublisher.Facts(
            lan: Array(lan.prefix(ShareDirectoryPublisher.Facts.maximumLANCandidates)),
            publicCandidates: publicCandidates, advertisedShareV1: advertisedShareV1)
    }

    /// Candidates the transport reported dialling during the attempt in
    /// progress, in order, and which one reached ready.
    ///
    /// Collected here rather than alongside the phase timings because the
    /// transport publishes these from its own task while the dial runs, whereas
    /// the phase timings are taken inline. The actor is what makes the two safe
    /// to merge at the end.
    private var observedCandidates: [DialAttempt] = []
    private var observedWinner: String?
    private var candidateAddresses: [String: String] = [:]

    /// Whether the local path was tried and lost while the app was on a network
    /// that should have reached the computer.
    ///
    /// The relay covers for a dead local path completely: the app connects, the
    /// screens fill, and nothing is visibly wrong — it is only slower, and every
    /// request takes an internet round trip to reach a machine in the same room.
    /// That state persisted for weeks here with no discovery path except someone
    /// remarking that it felt slow. A fallback that silently absorbs a broken
    /// primary removes the symptom and keeps the fault, so this is the one fact
    /// worth surfacing rather than leaving in a diagnostic.
    private(set) var lanPathUnavailable = false

    /// One address the PEER publishes about itself in the rendezvous registry.
    ///
    /// One-directional by design, and the asymmetry is worth stating because it
    /// looks like a gap: this device reads the peer's addresses and publishes none
    /// of its own. The transport's registry vocabulary is two messages — answering
    /// the connection challenge, and asking for a relay grant — with no way to
    /// advertise an address even if there were one to advertise.
    ///
    /// That is the right shape for a phone. It dials and is never dialled; its local
    /// address changes with every network it joins, is unreachable from outside that
    /// network, and does not exist at all on cellular. A published value would be
    /// stale within hours and actionable by nobody.
    ///
    /// If a phone ever needs to BE reached, publication becomes necessary and it is
    /// a transport-layer change rather than one here.
    struct PublishedCandidate: Sendable, Equatable {
        let kind: String
        let provenance: String
        let address: String?
        let expiresAtMs: UInt64

        var described: String {
            let where_ = address ?? "(no address)"
            return "\(kind) \(where_) [\(provenance)]"
        }
    }

    /// What the peer published about itself on the last connect.
    ///
    /// Held to show whether the computer announces reachable addresses of its own or
    /// only a relay path. If it announces addresses, this device can follow the
    /// computer when its address changes; if it does not, local discovery is the only
    /// direct path and the relay remains the route away from that network.
    private(set) var publishedCandidates: [PublishedCandidate] = []

    static let learnedCandidatePrefix = "lan-learned-"
    static let discoveredCandidatePrefix = "lan-mdns-"
    /// Prefix for the rung that dials the computer's public address directly.
    static let wanCandidatePrefix = "wan-direct-"
    /// Prefix for a relay candidate's id, which carries the pipe id after it.
    static let relayCandidateIDPrefix = "relay-"

    static let moduleID = PrefrontalModule.id

    /// The identity params merged into every call, mirroring the macOS
    /// reference worker (harness/sessionId/callerDirectory).
    private static let harness = "ck-app"
    private var harness: String { Self.harness }
    private let sessionID: String
    private let callerDirectory: String
    nonisolated let pairingLifetime: PushPairingLifetime
    nonisolated var pushPairingGeneration: UUID { pairingLifetime.generation }

    init(
        computer: PairedComputer,
        account: FedSettings,
        dialOverride: (@Sendable () async throws -> SubcFedClient)? = nil,
        handshakePacer: HandshakePacer = .shared,
        dialSeams: DialSeams? = nil,
        link: PhoneLink? = nil,
        authorizationGate: OperatorAuthorizationGate = .shared,
        connectionLog: ConnectionLog = .app,
        backgroundTime: ChangeBackgroundTime = .live,
        isStillInAccount: (@Sendable () async -> Bool)? = nil
    ) throws {
        self.computer = computer
        self.connectionLog = connectionLog
        self.backgroundTime = backgroundTime
        self.pairingLifetime = PushSenderKeyStore.current.pairingLifetime(forComputer: computer.id)
        self.account = account
        self.authorizationGate = authorizationGate
        // A client built alone, as in tests, gets a link of its own; the app
        // hands every computer's client the same one.
        self.link = link ?? PhoneLink(stateStoreNamespace: account.stateStoreNamespace)
        let stores = self.link.stores
        settings = stores.settings
        self.isStillInAccount = isStillInAccount ?? { await stores.tokenRenewal.isStillInAccount() }
        accountGeneration = try? self.link.deletionGate.activeGeneration()
        self.dialOverride = dialOverride
        self.handshakePacer = handshakePacer
        self.dialSeams = dialSeams
        self.target = try FedManagementTarget(moduleID: Self.moduleID)
        (sessionsInstalled, sessionInstalled) = AsyncStream.makeStream(of: Void.self)
        (catalogsChanged, catalogChange) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (shareFactsChanged, shareFactsChange) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (sessionsEnded, sessionEnd) = AsyncStream.makeStream(
            of: Void.self, bufferingPolicy: .bufferingNewest(1))

        // One stable app-install identity, matching the macOS app's
        // rooms-identity file pattern: mint once, reuse across launches so the
        // daemon sees one caller, not a new session per launch.
        sessionID = Self.appSessionID()
        callerDirectory = Self.appCallerDirectory()
    }

    deinit {
        authorizationSessionWatcher?.cancel()
        catalogWatcher?.cancel()
        catalogChange.finish()
    }

    /// This app install's caller session id, minted on first use and kept.
    static func appSessionID(defaults: UserDefaults = AppStores.current.settings) -> String {
        if let existing = defaults.string(forKey: "fed.app.session.id"), !existing.isEmpty {
            return existing
        }
        let minted = "ckios-\(UUID().uuidString)"
        defaults.set(minted, forKey: "fed.app.session.id")
        return minted
    }

    static func appCallerDirectory(in places: AppPlaces = AppStores.current.places) -> String {
        places.own.path
    }

    /// The identity fields every call from this app carries, for the share
    /// sheet, whose share-session calls must carry the same ones.
    static func shareCaller(of stores: AppStores = .current) -> ShareCaller {
        ShareCaller(harness: harness, sessionId: appSessionID(defaults: stores.settings),
                    callerDirectory: appCallerDirectory(in: stores.places))
    }

    /// Asks the daemon's catalog whether this device may call an operation.
    /// The catalog is per-peer, so an operation the daemon serves but has not
    /// granted to this device answers false — the same answer as one the daemon
    /// does not serve at all, which is correct: from here they are the same
    /// fact, "not available to you".
    ///
    /// Anything other than a definitive absence answers true. A disconnected or
    /// failing lookup must not disable a working feature, and the call itself
    /// remains the authority.
    func isOperationAvailable(_ method: String) async -> Bool {
        await isOperationAvailable(method, routedTo: nil)
    }

    func hasQuantumSafeLink() async -> Bool { await client?.hasQuantumSafeLink ?? false }

    func moduleProvides(_ capability: String, module: String) async -> Bool {
        guard let catalog = try? await ensureClient().appliedCatalog() else { return false }
        return catalog.provides(moduleID: module).contains(capability)
    }

    private func isOperationAvailable(_ method: String, routedTo module: String?) async -> Bool {
        do {
            let client = try await ensureClient()
            let target = try self.target(for: method, module: module)
            _ = try await lookupOperation(method, target: target, on: client)
            return true
        } catch FedFailure.catalogTargetUnavailable {
            return false
        } catch {
            return true
        }
    }

    private func lookupOperation(_ method: String, target: FedManagementTarget, on fed: SubcFedClient)
        async throws -> FedCatalogOperation {
        let operation: FedCatalogOperation
        do {
            operation = try await fed.lookupOperation(moduleID: target.moduleID, method: method)
        } catch FedFailure.disconnected {
            // SubcFed replaces its own connection to ask what became of a
            // change that got no answer. Calls wait for the new one by
            // themselves. A lookup doesn't, so without this every tap would
            // fail until the new connection is there.
            guard await fed.recovery != nil else { throw FedFailure.disconnected }
            for await recovery in await fed.recoveryUpdates() where recovery == nil { break }
            try Task.checkCancellation()
            operation = try await fed.lookupOperation(moduleID: target.moduleID, method: method)
        }
        // Keep the last authenticated mutation classification for dynamic
        // operations so a known mutation can dial even after a session loss.
        if client === fed, FedOperation(rawValue: method) == nil {
            if operation.isMutation { cataloguedMutations[target.moduleID, default: []].insert(method) }
            else { cataloguedMutations[target.moduleID]?.remove(method) }
        }
        return operation
    }

    func listsOperation(_ method: String) async -> Bool? {
        do {
            let fed = try await ensureClient(waitForRelay: false)
            let entry = try await lookupOperation(method, target: self.target(for: method), on: fed)
            return !entry.confirm
        } catch FedFailure.catalogTargetUnavailable {
            return false
        } catch {
            return nil
        }
    }

    /// Unlike optimistic availability, an optional profile request must have
    /// a positive answer from the paired computer's catalog before it is sent.
    func offersProfileOperation(_ method: String) async -> Bool {
        guard let fed = try? await ensureClient(waitForRelay: false),
              let target = try? self.target(for: method),
              let entry = try? await lookupOperation(method, target: target, on: fed) else { return false }
        return !entry.confirm
    }

    /// Proof for the presence watch must come from the current peer catalog.
    /// Unlike optimistic availability, a failed lookup never opens the watch.
    func presenceWatchAvailability() async -> OperatorPresenceWatchAvailability {
        let method = FedOperation.presenceWatch.rawValue
        do {
            let fed = try await ensureClient(caller: .watch, waitForRelay: false)
            let target = try self.target(for: method)
            let entry = try await lookupOperation(method, target: target, on: fed)
            guard client === fed else { return .retry }
            return entry.confirm ? .notOffered : .offered
        } catch FedFailure.catalogTargetUnavailable {
            return .notOffered
        } catch {
            return .retry
        }
    }

    /// The module that serves one operation for this peer, unless the caller
    /// names another (`ModuleRoutingClient`).
    private func target(for method: String, module: String? = nil) throws -> FedManagementTarget {
        try FedManagementTarget(moduleID: Self.moduleSource(for: method, module: module,
                                                          prefrontalModule: target.moduleID).moduleID)
    }

    private func moduleSource(answering target: FedManagementTarget) -> ManagementModuleSource {
        ManagementModuleSource(moduleID: target.moduleID, prefrontalModuleID: self.target.moduleID)
    }

    /// The caller's parameters, with this device's identity added, converted to
    /// the strict wire representation.
    ///
    /// Identity fields are inserted only when ABSENT, never overwritten:
    /// some operations use these names for the target, not the caller, so
    /// clobbering one silently redirects the call to this device.
    ///
    /// Conversion is strict, and rejects graphs the fed wire format cannot carry
    /// (negative or unsafe integers, non-finite numbers, excessive nesting,
    /// non-string keys). Throwing here is what keeps a malformed parameter off
    /// the wire entirely.
    static func wireParams(
        _ params: [String: any Sendable],
        harness: String,
        sessionID: String,
        callerDirectory: String,
        method: String? = nil
    ) throws -> FedJSONObject {
        if let method, Self.identityFreeOperations.contains(method) || ConfigurationWire.identityFree.contains(method)
            || CatalogComputerWire.identityFree.contains(method) || MailWire.contains(method) {
            return try FedJSONObject.snapshot(params)
        }
        var merged: [String: Any] = params
        if merged["harness"] == nil { merged["harness"] = harness }
        if merged["sessionId"] == nil { merged["sessionId"] = sessionID }
        if merged["session"] == nil { merged["session"] = sessionID }
        if merged["callerDirectory"] == nil { merged["callerDirectory"] = callerDirectory }
        return try FedJSONObject.snapshot(merged)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await call(method: method, params: params, routedTo: nil, readPriority: ManagementReadPriority.current)
    }

    /// SubcFed keeps an operation's payload declaration only when the session
    /// negotiated `framed-calls-v1`, so nil also covers a computer that can't
    /// take framed calls at all.
    func payloadLimit(for method: String) async throws -> Int? {
        let client: SubcFedClient
        let target: FedManagementTarget
        do {
            client = try await ensureClient(caller: Self.logCaller(method), waitForRelay: false)
            target = try self.target(for: method)
        } catch {
            throw UndispatchedCallError(error)
        }
        return try await lookupOperation(method, target: target, on: client).payload?.maxBytes
    }

    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data {
        try await call(method: method, params: params, routedTo: nil, payload: payload)
    }

    /// The upload limit the share sheet's directory lists, read only over a
    /// session that is already installed; nil when there is none. Keeping the
    /// share sheet's directory current must never open a connection: the
    /// next session to install announces new share facts, and this is read
    /// again then.
    func installedSessionUploadPayloadLimit(module: String) async -> Int? {
        guard let client else { return nil }
        return try? await uploadPayloadLimit(module: module, on: client)
    }

    /// What the installed session can do for messages that wait to be sent. Nil when there is none, or before its catalog is here; the next
    /// change of either is announced by `reachabilityChanges`. Never opens a connection.
    func sendingSession() async -> SendingSession? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        let chats = ModuleRoutedClient.sessionReaderModule, service = target.moduleID
        let photos = try? catalog.lookupOperation(moduleID: service, method: FedOperation.attachmentAppend.rawValue)
        return SendingSession(
            serial: serial,
            wakesSleeping: catalog.provides(moduleID: chats).contains(SendingSession.wakesSleeping)
                && catalog.provides(moduleID: service).contains(SendingSession.takesAge),
            pieceBytes: (try? catalog.lookupOperation(moduleID: chats, method: FedOperation.uploadChunk.rawValue))?.payload?.maxBytes,
            photos: photos.map { $0.payload.map { .pieces(maxBytes: $0.maxBytes) } ?? .asText })
    }

    /// Opens a connection when there is none, for something that waits to be sent.
    func reach() async { _ = try? await ensureClient(caller: .send, waitForRelay: false) }

    private func uploadPayloadLimit(module: String, on client: SubcFedClient) async throws -> Int {
        let target = try self.target(for: FedOperation.uploadChunk.rawValue, module: module)
        let operation = try await lookupOperation(FedOperation.uploadChunk.rawValue, target: target, on: client)
        guard let limit = operation.payload?.maxBytes, limit > 0 else {
            throw UndispatchedCallError(ManagementCallError(message: "Framed project uploads are unavailable."))
        }
        return limit
    }

    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)? = nil) async throws -> Data {
        let wait = DispatchTime.now()
        var dialID: UInt64?
        var waitMS: Int?
        var outcome: ConnectionLog.CallOutcome = .undispatched
        let operationName = FedOperation(rawValue: method)
        let trackedWrite = operationName == .uploadBegin || operationName == .uploadChunk || operationName == .uploadFinish
        defer {
            logCall(method, dialID, waitMS: waitMS ?? ConnectionLog.milliseconds(since: wait), outcome: outcome,
                    byteCount: trackedWrite ? (payload?.count ?? 0) : nil)
        }
        guard ModuleRoutedClient.uploadOperations.contains(method) else {
            throw UndispatchedCallError(ManagementCallError(message: "Not an upload operation."))
        }
        // Begin carries the target session and its own harness. Never substitute
        // the phone's ambient harness or add sessionId and callerDirectory;
        // later operations address only the upload id and chunk offset.
        let fields = try Self.wireParams(params, harness: harness, sessionID: sessionID,
                                        callerDirectory: callerDirectory, method: method)
        let client = try await ensureClient(caller: .send, waitForRelay: false) { dialID = $0 }
        _ = try await uploadPayloadLimit(module: module, on: client)
        let target = try self.target(for: method, module: module)
        let operation = try await lookupOperation(method, target: target, on: client)
        guard !operation.confirm else { throw UndispatchedCallError(OperatorAuthorizationError.required) }
        try Task.checkCancellation()
        guard dispatchAllowed?() ?? true else { throw UndispatchedCallError(SessionRoutePending()) }
        let source = moduleSource(answering: target)
        let body: Data
        waitMS = ConnectionLog.milliseconds(since: wait)
        do {
            if trackedWrite {
                body = try await Self.callUploadWrite(client, target: target, method: method, fields: fields,
                                                      payload: payload, dispatchAllowed: dispatchAllowed)
            } else if let payload {
                body = try await client.callManagement(target: target, method: method, params: fields, payload: payload, preSendCheck: dispatchAllowed)
            } else {
                body = try await client.callManagement(target: target, method: method, params: fields, preSendCheck: dispatchAllowed)
            }
        } catch {
            let tracked = error as? FedTrackedCallError
            let underlying = tracked?.underlying ?? error
            recordFailedCall(on: client)
            if let tracked, let failure = underlying as? FedFailure {
                switch failure {
                case .mutationNotSent("fenced_by_unknown_effect", _, _):
                    outcome = .fencedLocally
                    // The outbox tries again by itself, from where the file stopped.
                    await liftBlock(on: client, unasked: true)
                    throw UploadWriteInterruption.fencedLocally
                case .indeterminateMutation where tracked.effect != nil:
                    outcome = .ownEffectUnknown
                    throw UploadWriteInterruption.ownEffectUnknown
                default: break
                }
            }
            outcome = Self.logCallFailure(underlying)
            throw source.attributing(underlying)
        }
        outcome = trackedWrite ? .settled : .replied
        // Upload replies use snake_case field names from the upload protocol,
        // not the legacy management surface's camelized keys.
        do {
            let reply: Data
            if let object = try JSONSerialization.jsonObject(with: body) as? [String: Any],
               let result = object["result"] {
                reply = try JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed)
            } else {
                reply = try Self.decodeReply(body: body, method: method, source: source)
            }
            recordSuccessfulCall(on: client)
            return reply
        } catch {
            recordFailedCall(on: client)
            outcome = Self.logCallFailure(error, otherwise: trackedWrite ? .settled : .replied)
            throw error
        }
    }

    private nonisolated static func callUploadWrite(
        _ client: SubcFedClient, target: FedManagementTarget, method: String, fields: FedJSONObject,
        payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws -> Data {
        try Task.checkCancellation()
        // Before dispatch, cancellation and a stale route both veto the write.
        return try await FollowedChange.run(allowed: dispatchAllowed) { allowed in
            if let payload {
                return try await client.callManagementTracked(
                    target: target, method: method, params: fields, payload: payload, preSendCheck: allowed).body
            }
            return try await client.callManagementTracked(
                target: target, method: method, params: fields, preSendCheck: allowed).body
        }
    }

    /// The UI calls this only for its own displayed action. Keep the scope alive
    /// while that presentation is current and invalidate it when it changes.
    func authorize(
        action: OperatorAction, method: String, params: [String: any Sendable],
        module: String? = nil, stateRevision: String? = nil,
        scope: OperatorAuthorizationScope,
        authenticator: any OperatorAuthenticating = DeviceOwnerOperatorAuthenticator()
    ) async throws -> OperatorAuthorization {
        let client = try await ensureClient(waitForRelay: false)
        let request = try operatorRequest(method: method, params: params, module: module, stateRevision: stateRevision)
        _ = try await lookupOperation(method, target: FedManagementTarget(moduleID: request.module), on: client)
        return try await authorizationGate.authorize(
            request: request, action: action, scope: scope, authenticator: authenticator)
    }

    func call(
        method: String, params: [String: any Sendable], authorization: OperatorAuthorization,
        module: String? = nil, stateRevision: String? = nil
    ) async throws -> Data {
        try await call(
            method: method, params: params, routedTo: module,
            authorization: authorization, stateRevision: stateRevision)
    }

    private func operatorRequest(
        method: String, params: [String: any Sendable], module: String?, stateRevision: String?
    ) throws -> OperatorRequest {
        try OperatorRequest(
            computerKey: peerPublicKey(), module: target(for: method, module: module).moduleID,
            method: method,
            params: Self.wireParams(params, harness: harness, sessionID: sessionID,
                                    callerDirectory: callerDirectory, method: method),
            stateRevision: stateRevision)
    }

    private func call(
        method: String, params: [String: any Sendable], routedTo module: String?,
        authorization: OperatorAuthorization? = nil, stateRevision: String? = nil,
        readPriority: ManagementReadPriority? = nil, payload: Data? = nil
    ) async throws -> Data {
        let wait = DispatchTime.now()
        // Every failure up to the transport call is marked as never sent: no
        // request exists yet, so a caller may safely try again without risking a
        // duplicate. Failures from the transport call itself stay unmarked, since
        // the request may already be on its way.
        let fedParams: FedJSONObject
        let target: FedManagementTarget
        do {
            try Task.checkCancellation()
            // Snapshot once, before suspending: the digest and the actual wire
            // request must refer to the same immutable parameter graph.
            fedParams = try Self.wireParams(
                params, harness: harness, sessionID: sessionID,
                callerDirectory: callerDirectory, method: method)
            target = try self.target(for: method, module: module)
            // Spend the activation before the first suspension, even if dialing
            // fails. Retrying a privileged action always needs another activation.
            if let authorization {
                try authorization.consume(for: OperatorRequest(
                    computerKey: peerPublicKey(), module: target.moduleID, method: method,
                    params: fedParams, stateRevision: stateRevision))
            }
        } catch {
            if Task.isCancelled { authorization?.cancel() }
            logCall(method, nil, waitMS: ConnectionLog.milliseconds(since: wait), outcome: .undispatched)
            throw UndispatchedCallError(error)
        }
        if let authorization {
            return try await authorizationGate.performAuthorizedCall(authorization: authorization) {
                try await self.callPrepared(method: method, params: fedParams, payload: payload, target: target, authorization: authorization)
            }
        }
        // Tasks started by a background refresh inherit its priority, even
        // when a callback starts a write. Only known pure reads may queue or merge.
        if let readPriority, FedOperation(rawValue: method)?.schedulesAsRead == true {
            let key: ManagementReadQueue.Key
            do {
                key = try ManagementReadQueue.Key(module: target.moduleID, method: method, params: fedParams.jsonData())
            } catch {
                logCall(method, nil, waitMS: ConnectionLog.milliseconds(since: wait), outcome: .undispatched)
                throw UndispatchedCallError(error)
            }
            do {
                return try await readQueue.run(key, priority: readPriority) {
                    try await self.callUnblocked(method: method, params: fedParams, target: target)
                }
            } catch is ManagementReadQueue.CancelledBeforeRead {
                logCall(method, nil, waitMS: ConnectionLog.milliseconds(since: wait), outcome: .undispatched)
                throw UndispatchedCallError(CancellationError())
            }
        }
        return try await callUnblocked(method: method, params: fedParams, payload: payload, target: target)
    }

    /// Makes the call, and once more on a new connection if the first one never
    /// left the phone.
    private func callUnblocked(
        method: String, params: FedJSONObject, payload: Data? = nil, target: FedManagementTarget
    ) async throws -> Data {
        do {
            return try await callPrepared(method: method, params: params, payload: payload, target: target, authorization: nil)
        } catch let held as UnsentCall {
            if held.isBlocked {
                guard await liftBlock(on: held.client, unasked: true) else { throw held.error }
            }
            do {
                return try await callPrepared(method: method, params: params, payload: payload, target: target, authorization: nil)
            } catch let held as UnsentCall {
                throw held.error
            }
        }
    }

    private func callPrepared(
        method: String, params: FedJSONObject, payload: Data? = nil, target: FedManagementTarget,
        authorization: OperatorAuthorization?, mailSession: UInt64? = nil
    ) async throws -> Data {
        let wait = DispatchTime.now()
        var dialID: UInt64?
        var waitMS: Int?
        var outcome: ConnectionLog.CallOutcome = .undispatched
        defer { logCall(method, dialID, waitMS: waitMS ?? ConnectionLog.milliseconds(since: wait), outcome: outcome) }
        let client: SubcFedClient
        do {
            let waitsForRelay = FedOperation(rawValue: method)?.waitsForRelayRetry
                ?? (cataloguedMutations[target.moduleID]?.contains(method) != true)
            if let mailSession {
                guard liveSession == mailSession, let installed = self.client, pairingLifetime.isCurrent else {
                    throw ManagementDispatchVeto()
                }
                client = installed
            } else {
                client = try await ensureClient(caller: Self.logCaller(method), waitForRelay: waitsForRelay) { dialID = $0 }
            }
        } catch {
            throw UndispatchedCallError(error)
        }
        // Catalog/session refusals keep the SDK's native type and case, just
        // as they did when callManagement performed the only lookup.
        let operation: FedCatalogOperation
        do {
            operation = try await lookupOperation(method, target: target, on: client)
        } catch where MailWire.contains(method) {
            throw UndispatchedCallError(error)
        } catch FedFailure.disconnected where authorization == nil && !Task.isCancelled {
            throw UnsentCall(client: client, isBlocked: false, error: FedFailure.disconnected)
        }
        do {
            if operation.confirm {
                guard let authorization else { throw OperatorAuthorizationError.required }
                try authorization.checkDispatch()
            }
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled { authorization?.cancel() }
            throw UndispatchedCallError(error)
        }
        // A marked operation's approval is checked once more just before
        // SubcFed writes its frame, so a request that waited in SubcFed's
        // admission queue past its ten seconds, or past backgrounding or a
        // lock, is never written. Unmarked calls pass no check, which leaves
        // their bytes and errors exactly as before.
        let preSendCheck: (@Sendable () -> Bool)?
        if let mailSession {
            preSendCheck = { [weak self] in
                self?.presenceSessionSerial() == mailSession && self?.pairingLifetime.isCurrent == true
            }
        } else {
            preSendCheck = operation.confirm ? { @Sendable [authorization] in authorization?.allowsWrite() == true } : nil
        }
        let source = moduleSource(answering: target)
        let body: Data
        let startedAt = ContinuousClock.now
        waitMS = ConnectionLog.milliseconds(since: wait)
        let underWay = operation.isMutation ? link.stores.callsUnderWay.began(method, params: params) : nil
        defer { link.stores.callsUnderWay.ended(underWay) }
        do {
            if let payload {
                body = try await FollowedChange.run(allowed: preSendCheck) { allowed in
                    try await client.callManagement(
                        target: target, method: method, params: params, payload: payload, preSendCheck: allowed)
                }
            } else if operation.isMutation {
                body = try await FollowedChange.run(allowed: preSendCheck) { allowed in
                    try await client.callManagement(target: target, method: method, params: params, preSendCheck: allowed)
                }
            } else {
                body = try await client.callManagement(
                    target: target, method: method, params: params, preSendCheck: preSendCheck)
            }
        } catch is FedPreSendVetoed {
            // Nothing was written, and SubcFed records the call as not sent.
            throw UndispatchedCallError(authorization?.refusal
                ?? (Task.isCancelled ? CancellationError() : OperatorAuthorizationError.required))
        } catch where mailSession == nil && authorization == nil && !Task.isCancelled && FollowedChange.isBlockedByAnEarlierOne(error) {
            outcome = .fencedLocally
            throw UnsentCall(client: client, isBlocked: true, error: source.attributing(error))
        } catch where mailSession == nil && authorization == nil && !Task.isCancelled && (FollowedChange.lostItsConnectionUnsent(error)
            || operation.isMutation && error as? FedFailure == .disconnected) {
            // A change that was written ends as `indeterminateMutation`, never
            // as `disconnected`.
            throw UnsentCall(client: client, isBlocked: false, error: source.attributing(error))
        } catch {
            outcome = Self.logCallFailure(error)
            recordFailedCall(on: client)
            slowCalls = SlowCall.recording(
                method: method, elapsed: ContinuousClock.now - startedAt, in: slowCalls)
            if MailWire.contains(method) { throw error }
            throw source.attributing(Self.hostRefusalError(error, computerName: computer.name) ?? error)
        }
        slowCalls = SlowCall.recording(
            method: method, elapsed: ContinuousClock.now - startedAt, in: slowCalls)

        outcome = .replied
        do {
            let reply = try Self.decodeReply(body: body, method: method, source: source)
            recordSuccessfulCall(on: client)
            // The change ran to its end, but nobody waits for its reply any more.
            if operation.isMutation { try Task.checkCancellation() }
            return reply
        } catch {
            outcome = Self.logCallFailure(error, otherwise: .replied)
            throw error
        }
    }

    /// A call that never left: an earlier change kept it back, or the
    /// connection ended before the call was handed to it.
    private struct UnsentCall: Error {
        let client: SubcFedClient
        /// SubcFed refused it, since it doesn't know what became of an earlier
        /// change. Otherwise the next connection takes it.
        let isBlocked: Bool
        let error: any Error
    }

    /// Only a new connection lifts the block: there SubcFed asks the computer
    /// what became of the earlier change. Several blocked calls share one.
    /// Returns whether to try again.
    ///
    /// Calls that repeat by themselves (`unasked`) get one at most every
    /// minute, so a block that it can't lift doesn't end every connection.
    @discardableResult
    private func liftBlock(on blocked: SubcFedClient, unasked: Bool) async -> Bool {
        guard client === blocked else { return true }
        if unasked, let last = blockLiftedAt, ContinuousClock.now - last < .seconds(60) { return false }
        blockLiftedAt = .now
        await disconnect(initiator: .openChange, cause: .mayHaveArrived)
        return true
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: nil)
    }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: nil, dispatchAllowed: dispatchAllowed)
    }

    /// A mutation whose session closed before it went out, or that SubcFed
    /// refused because of an earlier one, is sent once more, on a fresh
    /// session. The person already acted (an approval may have
    /// taken Face ID), and nothing reached the computer, so the resend can't
    /// repeat it. A second loss fails the call with that session's error,
    /// marked never sent.
    private func callTracked(
        method: String, params: [String: any Sendable], routedTo module: String?,
        dispatchAllowed: (@Sendable () -> Bool)? = nil
    ) async throws -> ManagementTrackedReply {
        try await backgroundTime.during {
            if Self.devicePageMutations.contains(method) {
                // A Devices action belongs to the session that offered it, even
                // when the transport proves the first write didn't happen.
                guard dispatchAllowed != nil else {
                    throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
                }
                return try await attemptTracked(method, params, module, dispatchAllowed, resendable: false)
            }
            do {
                return try await attemptTracked(method, params, module, dispatchAllowed, resendable: true)
            } catch is SessionLostBeforeSend {
                return try await attemptTracked(method, params, module, dispatchAllowed, resendable: false)
            } catch let held as UnsentCall {
                if held.isBlocked { await liftBlock(on: held.client, unasked: false) }
                return try await attemptTracked(method, params, module, dispatchAllowed, resendable: false)
            }
        }
    }

    /// The connection ended before the call was handed to it. SubcFed throws
    /// `disconnected` without an effect id only before it prepares a call: no
    /// effect is minted and nothing is written. A query gets no effect id even
    /// once written, so for the send itself this holds for mutations only.
    private struct SessionLostBeforeSend: Error {}

    func installedTrackedCall(method: String, dispatchAllowed: @escaping @Sendable () -> Bool,
                              preparation: GeminiTrackedPreparation) async throws -> ManagementTrackedReply {
        try await attemptTracked(method, [:], nil, dispatchAllowed, resendable: false, installed: preparation)
    }

    func consentSessionOffers(_ method: FedOperation, session: UInt64) async -> Bool {
        guard liveSession == session, let client,
              let target = try? target(for: method.rawValue),
              let operation = try? await lookupOperation(method.rawValue, target: target, on: client) else { return false }
        return liveSession == session && self.client === client && !operation.confirm
    }

    func consentSessionCall(_ method: FedOperation, params: [String: any Sendable], session: UInt64,
                            mayLeave: @escaping @Sendable () -> Bool) async throws -> Data {
        let reply = try await attemptTracked(method.rawValue, params, nil, { [weak self] in
            self?.presenceSessionSerial() == session && self?.pairingLifetime.isCurrent == true && mayLeave()
        }, resendable: false, consentSession: session)
        return reply.body
    }

    /// A Mail review and the change it authorizes both belong to the installed connection, never a later one.
    func callMailReview(params: [String: any Sendable], module: String, session: UInt64) async throws -> Data {
        let method = FedOperation.mailPrepare.rawValue
        let fields = try FedJSONObject.snapshot(params)
        return try await callPrepared(method: method, params: fields, target: target(for: method, module: module),
                                      authorization: nil, mailSession: session)
    }

    func callTracked(method: FedOperation, params: [String: any Sendable], module: String, mailSession: UInt64,
                     atWrite: @escaping @Sendable (_ stillInstalled: Bool) -> Bool) async throws -> ManagementTrackedReply {
        guard MailWire.changes.contains(method) else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        return try await checkedMutation(method, params: params, module: module, session: mailSession, atWrite: atWrite)
    }

    func callHiringMutation(_ method: FedOperation, params: [String: any Sendable],
                            mayLeave: @escaping @Sendable () -> Bool) async throws -> Data {
        guard method == .projectRegister || method == .agentHire, let session = presenceSessionSerial() else {
            throw UndispatchedCallError(ManagementDispatchVeto())
        }
        let change = method == .projectRegister
            ? CheckedChanges.Change(computer: computer.id, session: session,
                                    module: "entorhinal", codes: HiringWire.Register.questions) : nil
        let dispatch = CheckedDispatch(change)
        return try await dispatch.follow {
            try await checkedMutation(method, params: params, module: nil, session: session) { dispatch.allows($0 && mayLeave()) }.body
        }
    }

    func callBotLinksRead(_ method: FedOperation, params: [String: any Sendable], session: UInt64) async throws -> Data {
        guard method == .githubBot || method == .chatBotsList else { throw ManagementDispatchVeto() }
        return try await callPrepared(method: method.rawValue, params: FedJSONObject.snapshot(params),
                                      target: target(for: method.rawValue), authorization: nil, mailSession: session)
    }

    func callBotLinksChange(_ change: BotLinksWire.Change, session: UInt64,
                            atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
        try await checkedMutation(change.operation, params: change.params, module: change.module, session: session, atWrite: atWrite)
    }

    func callBotKeyRemoval(params: [String: any Sendable], session: UInt64,
                           atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
        try await checkedMutation(.manageRemove, params: params, module: "claustrum", session: session, atWrite: atWrite)
    }

    private func checkedMutation(_ method: FedOperation, params: [String: any Sendable], module: String?, session: UInt64,
                                 atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
        return try await backgroundTime.during {
            try await attemptTracked(method.rawValue, params, module, { [weak self] in
                atWrite(self?.presenceSessionSerial() == session && self?.pairingLifetime.isCurrent == true)
            }, resendable: false, checkedSession: session)
        }
    }

    private func attemptTracked(
        _ method: String, _ params: [String: any Sendable], _ module: String?,
        _ dispatchAllowed: (@Sendable () -> Bool)?, resendable: Bool, installed: GeminiTrackedPreparation? = nil,
        consentSession: UInt64? = nil, checkedSession: UInt64? = nil
    ) async throws -> ManagementTrackedReply {
        let wait = DispatchTime.now()
        var dialID: UInt64?
        var waitMS: Int?
        var outcome: ConnectionLog.CallOutcome = .undispatched
        defer { logCall(method, dialID, waitMS: waitMS ?? ConnectionLog.milliseconds(since: wait), outcome: outcome) }
        // Prepared exactly as `call` prepares, and a failure here is marked
        // never sent for the same reason; no effect id exists yet.
        let client: SubcFedClient
        let fedParams: FedJSONObject
        let target: FedManagementTarget
        let isMutation: Bool
        do {
            if let installed {
                guard dispatchAllowed?() != false else { throw ManagementDispatchVeto() }
                client = try await installedGeminiClient(serial: installed.serial)
                if let beforeTrackedSendForTesting { await beforeTrackedSendForTesting(client) }
                let catalog = try await geminiCatalog(on: client, serial: installed.serial)
                guard catalog.stamp == installed.stamp, dispatchAllowed?() != false else { throw ManagementDispatchVeto() }
                target = try self.target(for: method)
                // Admission refuses operations that require the person's confirmation, even when dispatch is allowed.
                let kind = try GeminiOperationKind.admitted(method: method, in: catalog)
                guard kind != .watch else { throw ManagementDispatchVeto() }
                isMutation = kind == .mutation
                try Task.checkCancellation()
                fedParams = try Self.wireParams(try installed.makeParams(), harness: harness,
                                               sessionID: sessionID, callerDirectory: callerDirectory, method: method)
            } else {
                if let session = consentSession ?? checkedSession {
                    // This call belongs to a rules action for one installed session, not a future connection.
                    guard liveSession == session, let live = self.client else { throw ManagementDispatchVeto() }
                    client = live
                } else {
                    client = try await ensureClient(caller: Self.logCaller(method, fallback: .send), waitForRelay: false) {
                        dialID = $0
                    }
                }
                // The device-page check is a one-use permit. Only the part
                // that writes the request may ask for it, after all waits.
                if checkedSession == nil, !Self.devicePageMutations.contains(method), dispatchAllowed?() == false {
                    throw ManagementDispatchVeto()
                }
                fedParams = try Self.wireParams(
                    params, harness: harness, sessionID: sessionID, callerDirectory: callerDirectory, method: method)
                target = try self.target(for: method, module: module)
                let operation: FedCatalogOperation
                do {
                    operation = try await lookupOperation(method, target: target, on: client)
                } catch FedFailure.disconnected where resendable && !Task.isCancelled {
                    throw SessionLostBeforeSend()
                }
                isMutation = operation.isMutation
                if checkedSession != nil, !isMutation { throw ManagementDispatchVeto() }
                // The dispatch predicate can only withdraw permission to write,
                // for example after a consent card expires. It can't stand in for
                // the person's own confirmation, so an operation that requires one
                // is refused here.
                guard !operation.confirm else { throw OperatorAuthorizationError.required }
                try Task.checkCancellation()
            }
        } catch let lost as SessionLostBeforeSend {
            throw lost
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(error))
        }
        let result: FedTrackedCallResult
        let source = moduleSource(answering: target)
        let startedAt = ContinuousClock.now
        waitMS = ConnectionLog.milliseconds(since: wait)
        let underWay = isMutation ? link.stores.callsUnderWay.began(method, params: fedParams) : nil
        var lostReplyEffect: String?
        defer { link.stores.callsUnderWay.ended(underWay, lostReplyEffect: lostReplyEffect) }
        do {
            if let installed {
                result = try await FollowedChange.run(allowed: dispatchAllowed) { allowed in
                    try await installed.submit(client, target, method, fedParams, installed.stamp, allowed)
                }
            } else {
                if let beforeTrackedSendForTesting { await beforeTrackedSendForTesting(client) }
                result = try await FollowedChange.run(allowed: dispatchAllowed) { allowed in
                    try await client.callManagementTracked(target: target, method: method, params: fedParams, preSendCheck: allowed)
                }
            }
        } catch {
            slowCalls = SlowCall.recording(
                method: method, elapsed: ContinuousClock.now - startedAt, in: slowCalls)
            recordFailedCall(on: client)
            let tracked = error as? FedTrackedCallError
            let underlying = tracked?.underlying ?? error
            if isMutation, tracked?.effect == nil, underlying as? FedFailure == .disconnected {
                if resendable { throw SessionLostBeforeSend() }
                // A failed resend or an installed-session-only call is still proven never sent.
                throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(underlying))
            }
            if resendable, !Task.isCancelled, FollowedChange.isBlockedByAnEarlierOne(underlying) {
                outcome = .fencedLocally
                throw UnsentCall(client: client, isBlocked: true, error: underlying)
            }
            if resendable, !Task.isCancelled, FollowedChange.lostItsConnectionUnsent(underlying) {
                throw UnsentCall(client: client, isBlocked: false, error: underlying)
            }
            if installed != nil, underlying is FedCatalogChanged {
                throw ManagementTrackedCallError(effect: tracked?.effect?.persistentString,
                                                  underlying: UndispatchedCallError(underlying))
            }
            if underlying is FedPreSendVetoed {
                throw ManagementTrackedCallError(
                    effect: tracked?.effect?.persistentString,
                    underlying: UndispatchedCallError(Task.isCancelled ? CancellationError() : ManagementDispatchVeto()))
            }
            outcome = Self.logCallFailure(underlying)
            // A kept effect makes the app look up later what became of the call. The pages with a checked session find that out by themselves:
            // Mail asks its service, and a hire goes again under the same key.
            if checkedSession == nil, case .noReply = outcome { lostReplyEffect = tracked?.effect?.persistentString }
            if checkedSession != nil { throw ManagementTrackedCallError(effect: tracked?.effect?.persistentString, underlying: underlying) }
            throw ManagementTrackedCallError(
                effect: tracked?.effect?.persistentString,
                underlying: source.attributing(Self.hostRefusalError(underlying, computerName: computer.name) ?? underlying))
        }
        slowCalls = SlowCall.recording(
            method: method, elapsed: ContinuousClock.now - startedAt, in: slowCalls)
        let effect = result.effect?.persistentString
        outcome = .replied
        do {
            let reply = try Self.decodeReply(body: result.body, method: method, source: source)
            recordSuccessfulCall(on: client)
            return ManagementTrackedReply(body: reply, effect: effect)
        } catch {
            outcome = Self.logCallFailure(error, otherwise: .replied)
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    private func logCall(_ method: String, _ dialID: UInt64?, waitMS: Int, outcome: ConnectionLog.CallOutcome, byteCount: Int? = nil) {
        // Even a malformed refusal must not put presence-request data in the log.
        guard method != FedOperation.presenceAnswer.rawValue, !MailWire.contains(method) else { return }
        guard !BotLinksWire.operations.contains(method), method != FedOperation.keyDeposit.rawValue else { return }
        // A dynamic name that isn't part of the app's operation vocabulary may
        // have come from another process. Do not persist it as free text.
        connectionLog.record(.call(operation: FedOperation(rawValue: method)?.rawValue ?? "unknown",
                                   dialID: dialID, waitMilliseconds: waitMS, outcome: outcome, byteCount: byteCount))
    }

    /// A call that never started because the computer's catalog lacks one of
    /// its operations would otherwise leave no line in the log.
    func logNotOffered(_ operation: FedOperation) {
        logCall(operation.rawValue, liveDialID, waitMS: 0, outcome: .notOffered)
    }

    private static func logCallFailure(_ error: any Error,
                                       otherwise: ConnectionLog.CallOutcome = .noReply) -> ConnectionLog.CallOutcome {
        if error is UndispatchedCallError || error is FedPreSendVetoed { return .undispatched }
        if let failure = error as? FedFailure {
            switch failure {
            case let .moduleError(code, _, _, _): return .refused(code)
            case .mutationNotSent: return .undispatched
            default: break
            }
        }
        if let code = (error as? ManagementCallError)?.code { return .refused(code) }
        return otherwise
    }

    private static func logCaller(_ method: String, fallback: ConnectionLog.Caller = .screen) -> ConnectionLog.Caller {
        switch FedOperation(rawValue: method) {
        case .askPersistAnswer, .askRequestClarification, .askResolveUserAskChecked, .consentAnswer: .answer
        case .sessionEnqueueUserMessage, .roomsPost: .send
        default: ManagementReadPriority.current == .background ? .poll : fallback
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        // The saved method identifies the destination for fixed routes. A chat
        // operation needs its original route; a current session lookup might
        // send it somewhere else, so never infer a destination for it here.
        let fixedRoute = FedOperation(rawValue: method) != nil && !ModuleRoutedClient.requiresRecordedRoute(method)
        let source = fixedRoute ? Self.moduleSource(for: method, prefrontalModule: target.moduleID) : nil
        return try await settledOutcome(ofEffect: effect, method: method, timeout: timeout, source: source)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration, module: String) async throws -> Data {
        let source = Self.moduleSource(for: method, module: module, prefrontalModule: target.moduleID)
        return try await settledOutcome(ofEffect: effect, method: method, timeout: timeout, source: source)
    }

    private func settledOutcome(ofEffect effect: String, method: String, timeout: Duration,
                                source: ManagementModuleSource?) async throws -> Data {
        // The outcome is read from the transport store, which the installed
        // session shares. With no session yet, as after a relaunch, one is
        // dialled: a mutation that hasn't settled settles only once a session
        // reconciles it with the computer.
        let wait = DispatchTime.now()
        var dialID: UInt64?
        var outcome: ConnectionLog.CallOutcome = .undispatched
        var waitMS: Int?
        defer { logCall(method, dialID, waitMS: waitMS ?? ConnectionLog.milliseconds(since: wait), outcome: outcome) }
        let client = try await ensureClient(caller: .readBack, waitForRelay: false) { dialID = $0 }
        waitMS = ConnectionLog.milliseconds(since: wait)
        do {
            let body = try await client.settledOutcome(ofPersistentString: effect, timeout: timeout)
            outcome = .replied
            link.stores.callsUnderWay.settled(effect: effect)
            return try Self.decodeReply(body: body, method: method)
        } catch {
            let fallback: ConnectionLog.CallOutcome = if case .replied = outcome { .replied } else { .noReply }
            outcome = Self.logCallFailure(error, otherwise: fallback)
            switch outcome {
            case .refused, .undispatched: link.stores.callsUnderWay.settled(effect: effect)
            default: break
            }
            throw source?.attributing(error) ?? error
        }
    }

    /// Opens a live watch of `method`, routed to the same module as a call and
    /// with its body built by the same parameter rules. The SDK refuses
    /// locally when the session or this computer's catalog doesn't offer the
    /// operation as a watch; every refusal is thrown as a `ManagementWatchEnd`
    /// carrying the transport's reason.
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await watch(method: method, params: params, routedTo: nil)
    }

    private func watch(
        method: String, params: [String: any Sendable], routedTo module: String?
    ) async throws -> any ManagementWatch {
        let client: SubcFedClient
        do {
            client = try await ensureClient(caller: .watch)
        } catch {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
        do {
            return try await openWatch(on: client, method: method, params: params, routedTo: module)
        } catch let failure as FedSubscriptionFailure {
            throw ManagementWatchEnd(reason: failure.reason.rawValue)
        }
    }

    func openPresenceWatch() async throws -> OperatorPresenceSubscription {
        // Pin both opens to the same connection. Never redial underneath
        // a refusal and apply the old peer's choice to a new connection.
        guard let client, let session = liveSession else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
        // The opener checks the session again after this read: another session's
        // hello may list other features.
        let features = Set(await client.peerAdvertisedFeatures)
        return try await presenceOpener.open(session: session, peerFeatures: features,
                                             current: { self.presenceSessionSerial() }) { params in
            try await self.openWatch(on: client, method: FedOperation.presenceWatch.rawValue,
                                     params: params, routedTo: nil)
        }
    }

    func openWatch(
        on client: SubcFedClient, method: String, params: [String: any Sendable], routedTo module: String?,
        dispatchAllowed: (@Sendable () -> Bool)? = nil
    ) async throws -> any ManagementWatch {
        let body: Data
        let target: FedManagementTarget
        do {
            body = try Self.wireParams(
                params, harness: harness, sessionID: sessionID,
                callerDirectory: callerDirectory, method: method).jsonData()
            target = try self.target(for: method, module: module)
        } catch {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.invalidRequest)
        }
        // Known confirmation-marked operations refuse locally. If lookup fails,
        // let subscribe preserve its native feature/catalog/session refusals.
        // A watch added between these checks can only receive data, not dispatch
        // privileged mutations, so that catalog race cannot make the phone act.
        let operation = try? await lookupOperation(method, target: target, on: client)
        if operation?.confirm == true { throw OperatorAuthorizationError.required }
        if method == FedOperation.presenceWatch.rawValue,
           self.client !== client || liveSession == nil || Task.isCancelled {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
        guard dispatchAllowed?() != false else { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
        let subscription = try await client.subscribe(module: target.moduleID, op: method, body: body)
        return FedManagementWatch(
            subscription: subscription,
            verbatim: Self.keepsServedKeys(method),
            moduleSource: moduleSource(answering: target))
    }

    // MARK: ModuleRoutingClient

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params, routedTo: module, readPriority: ManagementReadPriority.current)
    }

    func callTracked(
        method: String, params: [String: any Sendable], module: String
    ) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: module)
    }

    func callTracked(method: String, params: [String: any Sendable], module: String,
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: module, dispatchAllowed: dispatchAllowed)
    }

    func watch(
        method: String, params: [String: any Sendable], module: String
    ) async throws -> any ManagementWatch {
        try await watch(method: method, params: params, routedTo: module)
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool {
        await isOperationAvailable(method, routedTo: module)
    }

    static func decodeReply(body: Data, method: String, source: ManagementModuleSource?) throws -> Data {
        do {
            return try decodeReply(body: body, method: method, module: source?.moduleID)
        } catch {
            throw source?.attributing(error) ?? error
        }
    }

    /// Consent replies and prefrontal's ask records are returned verbatim (see
    /// `verbatimReplyOperations`); every other result is camelized.
    static func decodeReply(body: Data, method: String, module: String? = nil) throws -> Data {
        // The device rules validate the original bytes, including duplicate
        // identity members. Callosum sends these bodies without an envelope.
        if method == FedOperation.computerPageRead.rawValue || Self.devicePageMutations.contains(method) { return body }
        // Mail reads this envelope itself. Unwrapping an error here would turn the computer's private message into app error prose.
        if MailWire.contains(method) { return body }
        if BotLinksWire.operations.contains(method) { return body }
        if let result = try CallsStrictReply.decode(body, method: method) { return result }
        do {
            return try ConfigurationWire.decodeOutcome(body, method: method) { body, method in
                try decodeResultEnvelope(body: body, method: method, module: module)
            }
        } catch where method == FedOperation.recoveryPasskeySealPhone.rawValue && error.managementCode == nil {
            throw RecoveryPasskeySealReply.MalformedBody()
        } catch var failure as ManagementCallError where failure.code == nil {
            // The body arrived without a result or refusal code. Reading the
            // same bytes from the transport store cannot settle the call.
            failure.malformedReply = true
            throw failure
        }
    }

    private static func decodeResultEnvelope(body: Data, method: String, module: String?) throws -> Data {
        // SubcFed throws error frames before returning a body. A range response
        // is raw bytes, including an empty EOF body, never a JSON envelope.
        if [FedOperation.artifactReadRange, .operatorFileReadRange].map(\.rawValue).contains(method) { return body }
        if repliesBare(method, module: module) {
            guard (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else {
                throw ManagementCallError(message: "\(method): reply was not a JSON object", malformedReply: true)
            }
            return body
        }
        // Unwrap the transport envelope before returning bytes across the seam.
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw ManagementCallError(message: "\(method): fed result body was not a JSON object", malformedReply: true)
        }
        guard let result = object["result"] else {
            // Surface what the daemon actually said: error replies carry an
            // error member (string or {code,message}); hiding it behind a
            // generic "no result field" cost a live debugging round.
            if let error = object["error"] {
                let detail: String
                if let text = error as? String {
                    detail = text
                } else if let errorObject = error as? [String: Any] {
                    let code = errorObject["code"] as? String
                    let message = errorObject["message"] as? String
                    detail = [code, message].compactMap(\.self).joined(separator: ": ")
                    // The code travels as a VALUE as well as inside the sentence: a
                    // caller branching on which refusal this is must compare an
                    // identifier, not parse prose.
                    throw ManagementCallError(
                        message: "\(method): \(detail.isEmpty ? "unnamed daemon error" : detail)",
                        isPermanent: (errorObject["terminal"] as? Bool) ?? false,
                        code: code,
                        routeHint: ManagementRouteHint.decode(errorObject["detail"]),
                        detail: ManagementCallError.decodeDetail(errorObject["detail"]))
                } else {
                    detail = String(describing: error)
                }
                throw ManagementCallError(message: "\(method): \(detail.isEmpty ? "unnamed daemon error" : detail)")
            }
            // The daemon's error envelope is a TOP-LEVEL {code, message}
            // (live-verified against board.state) — surface it as the error.
            if object["code"] != nil || object["message"] != nil {
                let code = object["code"] as? String
                let message = object["message"] as? String
                let detail = [code, message].compactMap(\.self).joined(separator: ": ")
                throw ManagementCallError(
                    message: "\(method): \(detail.isEmpty ? "unnamed daemon error" : detail)",
                    isPermanent: (object["terminal"] as? Bool) ?? false,
                    code: code,
                    routeHint: ManagementRouteHint.decode(object["detail"]),
                    detail: ManagementCallError.decodeDetail(object["detail"]))
            }
            // Name the top-level keys (never values) so a shape mismatch is
            // diagnosable from the error alone — e.g. a reply that IS the
            // payload, unwrapped, instead of a {result:} envelope.
            let keys = object.keys.sorted().joined(separator: ", ")
            throw ManagementCallError(
                message: "\(method): reply had no result/error field (keys: \(keys.isEmpty ? "none" : keys))")
        }
        let value: Any
        // A transcript page's readers normalize the parsed page themselves
        // (TranscriptJSONNormalizer), and Occipital already names its keys in
        // camelCase. Walking a long page here as well only doubled the work
        // before a chat could draw.
        if keepsServedKeys(method) || method == FedOperation.sessionTranscriptPage.rawValue {
            value = result
        } else {
            value = JSONKeyNormalizer.camelize(result)
        }
        return try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
    }

    // MARK: Connection lifecycle

    /// In-flight construction, shared by every concurrent caller. An actor's
    /// methods are NOT mutually exclusive across suspension points: the
    /// surfaces poll several ops at once, so without this each of them entered
    /// construction, opened its own rendezvous control WS, and the later hello
    /// closed the earlier one (rdv allows one control-WS per device, close
    /// 4002 superseded). Single-flighting makes the construction one attempt
    /// no matter how many callers want a client.
    ///
    /// Tagged with the teardown generation it was started under, so a caller
    /// can tell a dial that belongs to the current context from one that a
    /// teardown has since orphaned.
    private var connectTask: (generation: UInt64, log: DialLog, task: Task<SubcFedClient, Error>)?
    private var liveDialID: UInt64?
    private var relayRetryDeadline: UInt64?
    private var relayRetryWake: UInt64 = 0
    private var relayRetryWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var relayRetryTimer: Task<Void, Never>?

    private final class DialLog {
        let id = UInt64.random(in: 1...9_007_199_254_740_991)
        let start = DispatchTime.now()
        let generation: UInt64
        let caller: ConnectionLog.Caller
        let relayRetryWake: UInt64
        let sessionsAtStart: UInt64
        /// Whether the app was frozen while this dial ran. See `AwakeWatch`.
        let awake: AwakeWatch
        var waiters = 1
        var failure: ConnectionLog.Cause?
        var manualRetry = false

        init(generation: UInt64, caller: ConnectionLog.Caller, relayRetryWake: UInt64, sessionsAtStart: UInt64,
             awake: AwakeWatch) {
            self.generation = generation
            self.caller = caller
            self.relayRetryWake = relayRetryWake
            self.sessionsAtStart = sessionsAtStart
            self.awake = awake
        }
    }

    // A teardown can start a fresh dial while an old task is unwinding. Log
    // decisions against the task that made them, not the current actor state.
    @TaskLocal private static var loggingDialID: UInt64?

    private func logDial(_ step: ConnectionLog.DialStep, _ dial: DialLog,
                         caller: ConnectionLog.Caller, result: ConnectionLog.Cause? = nil) {
        connectionLog.record(.dial(step, id: dial.id, generation: dial.generation,
                                   computer: computer.name, caller: caller, waiters: dial.waiters,
                                   milliseconds: step == .end ? ConnectionLog.milliseconds(since: dial.start) : nil,
                                   result: result))
    }

    private func logCandidate(_ kind: ConnectionLog.Kind, _ source: ConnectionLog.Source?,
                              endpoint: String? = nil, _ decision: ConnectionLog.Decision,
                              reason: ConnectionLog.Cause? = nil, seconds: Double? = nil) {
        guard let id = Self.loggingDialID else { return }
        connectionLog.record(.candidate(id: id, kind: kind, source: source, endpoint: endpoint,
                                        decision: decision, reason: reason, suppressionSeconds: seconds))
    }

    private func logRace(_ addresses: [(host: String, port: UInt16)], kind: ConnectionLog.Kind,
                         source: ConnectionLog.Source, finished: Bool = false,
                         winner: (host: String, port: UInt16)? = nil) {
        for address in addresses {
            let endpoint = PeerAddressSelection.endpointKey(address)
            if finished {
                let won = winner.map(PeerAddressSelection.endpointKey) == endpoint
                logCandidate(kind, source, endpoint: endpoint, won ? .won : .failed,
                             reason: won ? .probeAnswered : (winner == nil ? .probeFailed : .notSelected))
            } else {
                logCandidate(kind, source, endpoint: endpoint, .tried)
            }
        }
    }

    private func logDialFailure(_ cause: ConnectionLog.Cause) {
        if let inFlight = connectTask?.log, inFlight.id == Self.loggingDialID {
            inFlight.failure = cause
        }
    }

    private func startAwakeWatch() -> AwakeWatch {
        AwakeWatch(clock: dialSeams?.awakeClock ?? .live)
    }

    /// Whether the app was frozen while the dial running this code was in
    /// flight. False outside a dial.
    private func currentDialSpannedSuspension() -> Bool {
        guard let dial = connectTask?.log, dial.id == Self.loggingDialID else { return false }
        return dial.awake.spannedSuspension
    }

    /// Counts deliberate teardowns. `disconnect()` bumps it.
    ///
    /// A dial takes seconds, and a teardown can land in the middle of one: the
    /// credential was replaced, the network changed, or the settings were edited.
    /// Without this, the dial that was already running finished afterwards and
    /// installed its session, silently undoing the teardown: the device kept a
    /// session built with the old credential or for the old network path. A dial
    /// whose generation no longer matches is disconnected instead of installed.
    private var dialGeneration: UInt64 = 0

    /// Replaces the network dial. Only tests set this, to control exactly when a
    /// dial finishes relative to a teardown; production always dials for real.
    private let dialOverride: (@Sendable () async throws -> SubcFedClient)?

    /// Stand-ins for the parts of a real dial that touch the network. Only tests
    /// set these, so the ladder's own decisions (which addresses to try, whether
    /// the handshake budget allows the dial) run for real while nothing leaves
    /// the device.
    struct DialSeams: Sendable {
        typealias AddressRace = @Sendable ([(host: String, port: UInt16)]) async
            -> (host: String, port: UInt16)?

        /// The addresses learned for the computer, in place of the saved ones.
        var learnedAddresses: @Sendable () -> [String]
        /// The networks this device appears to be on.
        var observedNetwork: @Sendable () -> FedObservedNetworkSnapshot
        /// The TCP race among candidate addresses.
        var firstToAnswer: AddressRace
        /// Builds the transport client and connects it: where the Noise
        /// handshake would begin.
        var connect: @Sendable (FedPeerProfile, DialCallbacks) async throws -> SubcFedClient
        /// The Bonjour browse for the computer's local-network advertisement, in place
        /// of a real browse. Given the computer's `ComputerFingerprint`, returns
        /// the host:port addresses of advertisements carrying it.
        var browseLocalNetwork: (@Sendable (String) async -> [String])? = nil
        /// The current network path's identity (`ObservedNetwork.pathIdentity`),
        /// which scopes what a dial learned to the network it learned it on, in
        /// place of reading the device's interfaces.
        var pathIdentity: (@Sendable () -> String)? = nil
        /// The candidate rows the rendezvous service holds for the computer (its
        /// published LAN, public and relay entries), in place of connecting the
        /// rendezvous socket and reading them. Nil means it holds no row for the computer.
        var mirrorCandidates: (@Sendable () async throws -> [RdvCandidate]?)? = nil
        /// Returns the relay candidate, in place of asking the rendezvous service
        /// for a relay grant and building the candidate from it.
        var mintRelayGrant: (@Sendable () async throws -> FedRelayCandidate?)? = nil
        var routedPrivateProbe: RoutedPrivateAddressProbe? = nil
        var handshakeFailureNowNanos: (@Sendable () -> UInt64)? = nil
        /// Lets tests report connection progress updates as well as the result.
        var connectWithProgress: (@Sendable (
            FedPeerProfile, @escaping @Sendable (FedConnectionState) async -> Void
        ) async throws -> SubcFedClient)? = nil
        var provenPublicAddressNow: (@Sendable () -> Date)? = nil
        var relayBackoffNowNanos: (@Sendable () -> UInt64)? = nil
        var relayRetrySleep: (@Sendable (Duration) async throws -> Void)? = nil
        var sdkRelayBackoffCleared: (@Sendable () -> Void)? = nil
        var beforeInstalledReadySample: (@Sendable () async -> Void)? = nil
        /// The clock that tells whether a dial spanned an app suspension, in
        /// place of the real one, so a test can stand in for a suspension.
        var awakeClock: AwakeWatch.Clock? = nil
    }

    struct DialCallbacks: Sendable {
        let observedNetwork: SubcFedClient.ObservedNetworkProvider
        let dialCandidates: SubcFedClient.DialCandidatesProvider
        let relayCandidate: SubcFedClient.RelayCandidateProvider?
    }

    private let dialSeams: DialSeams?

    /// This device's share of the computer's handshake limit. See `HandshakeTokenBucket`.
    private let handshakePacer: HandshakePacer

    /// Whether the last dial was refused because the handshake budget was spent.
    /// The transport bar reads it to say a reconnect is coming rather than that
    /// the computer cannot be reached.
    private(set) var lastDialPaced = false

    /// The installed session, for tests asserting which dial won.
    var installedClientForTesting: SubcFedClient? { client }

    var unprovenSessionIDForTesting: String? { unprovenSessionID }

    /// Runs just before a tracked call goes to the session, so a test can
    /// close the session at the moment a real connection drop would.
    private var beforeTrackedSendForTesting: (@Sendable (SubcFedClient) async -> Void)?
    func setBeforeTrackedSendForTesting(_ hook: @escaping @Sendable (SubcFedClient) async -> Void) {
        beforeTrackedSendForTesting = hook
    }

    func installClientForTesting(_ fed: SubcFedClient) async -> Bool {
        install(fed, generation: dialGeneration, states: await fed.states())
    }

    /// Replays the loss notification while a loopback peer can still deliver
    /// replies that were already in flight.
    func reportSessionLossForTesting() async {
        let watcher = authorizationSessionWatcher
        watcher?.cancel()
        authorizationSessionWatcher = nil
        await watcher?.value
        endFromSDKLoss()
    }

    var reachabilityObserverCountForTesting: Int { reachabilityObservers.count }

    var catalogWatcherForTesting: Task<Void, Never>? { catalogWatcher }

    /// The session a management call would use, for tests driving the dial.
    func ensureClientForTesting() async throws -> SubcFedClient {
        try await ensureClient()
    }

    /// Callers that have waited on a dial so far, for tests that need several
    /// callers sharing one dial before letting it finish.
    private(set) var dialWaitsForTesting = 0

    /// Ends `sessionsInstalled`, so a test can read every event already
    /// yielded and then see the stream end instead of waiting for another.
    func endSessionEventsForTesting() {
        sessionInstalled.finish()
    }

    var relayRetryWaiterCountForTesting: Int { relayRetryWaiters.count }

    /// Let a new foreground context recheck direct routes. It does not renew
    /// the right to mint a relay grant on the same network.
    ///
    /// A session still in use that came up without proof for a reason that
    /// can pass is dialled again, once, now that the phone is in front.
    func foregroundDidReturn() async {
        wakeRelayRetry()
        guard let unproven = unprovenSessionID else { return }
        unprovenSessionID = nil
        guard client != nil, lastSetupSessionID == unproven else { return }
        await disconnect(initiator: .proof, cause: .unproven)
    }

    private func wakeRelayRetry() {
        relayRetryWake &+= 1
        relayRetryDeadline = nil
        resumeRelayRetryWaiters()
    }

    private func armRelayRetry(until deadline: UInt64) {
        guard let dial = connectTask?.log, dial.id == Self.loggingDialID, dial.relayRetryWake == relayRetryWake else { return }
        guard deadline != relayRetryDeadline else { return }
        relayRetryDeadline = deadline
        relayRetryTimer?.cancel()
        relayRetryTimer = nil
        if !relayRetryWaiters.isEmpty { startRelayRetryTimer(until: deadline) }
    }

    private func waitForRelayRetry(until deadline: UInt64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                relayRetryWaiters[id] = continuation
                if relayRetryTimer == nil { startRelayRetryTimer(until: deadline) }
            }
        } onCancel: {
            Task { await self.cancelRelayRetryWaiter(id) }
        }
    }

    private func startRelayRetryTimer(until deadline: UInt64) {
        let scheduledAt = ContinuousClock.now
        let remaining = deadline - min(deadline, relayBackoffNowNanos)
        let wakeAt = scheduledAt + .nanoseconds(Int64(remaining))
        let sleep = dialSeams?.relayRetrySleep
        relayRetryTimer = Task { [weak self] in
            do {
                if let sleep, let now = await self?.relayBackoffNowNanos {
                    try await sleep(.nanoseconds(Int64(deadline - min(deadline, now))))
                } else {
                    try await ContinuousClock().sleep(until: wakeAt)
                }
            } catch { return }
            await self?.relayRetryTimerFired()
        }
    }

    private func relayRetryTimerFired() {
        guard !Task.isCancelled else { return }
        resumeRelayRetryWaiters()
    }

    private func cancelRelayRetryWaiter(_ id: UUID) {
        relayRetryWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if relayRetryWaiters.isEmpty {
            relayRetryTimer?.cancel()
            relayRetryTimer = nil
        }
    }

    private func resumeRelayRetryWaiters(with result: Result<Void, any Error> = .success(())) {
        relayRetryTimer?.cancel()
        relayRetryTimer = nil
        let waiters = relayRetryWaiters.values
        relayRetryWaiters.removeAll()
        for waiter in waiters { waiter.resume(with: result) }
    }

    func retryConnection() async {
        _ = try? await ensureClient(waitForRelay: false, manualRetry: true)
    }

    nonisolated func checkAccount() throws {
        guard let accountGeneration else { throw FedFailure.accountDeleted }
        try link.deletionGate.check(accountGeneration)
    }

    private func reportAccountDeleted() {
        if let accountGeneration {
            let id = RemotePairingScope.accountID(account: account)
            link.deletionGate.reportDeleted(accountID: id, generation: accountGeneration)
        }
    }

    private func ensureClient(caller: ConnectionLog.Caller = .screen,
                              waitForRelay: Bool = true,
                              manualRetry: Bool = false,
                              recordDial: ((UInt64) -> Void)? = nil) async throws -> SubcFedClient {
        while true {
            try Task.checkCancellation()
            try checkAccount()
            if let reusable = await reusableClient() {
                try checkAccount()
                if let liveDialID {
                    recordDial?(liveDialID)
                    connectionLog.record(.dial(.reuse, id: liveDialID, generation: dialGeneration,
                                               computer: computer.name, caller: caller, waiters: 0))
                }
                return reusable
            }
            try Task.checkCancellation()
            try checkAccount()
            // A mutation may dial while a read is paused. The read stays
            // cancellable and does not inherit the mutation's failure.
            if waitForRelay, let deadline = relayRetryDeadline, relayBackoffNowNanos < deadline {
                try await waitForRelayRetry(until: deadline)
                continue
            }
            let generation = dialGeneration
            let dial: DialLog
            let task: Task<SubcFedClient, Error>
            if let inFlight = connectTask, inFlight.generation == generation {
                dial = inFlight.log
                dial.waiters += 1
                logDial(.join, dial, caller: caller)
                task = inFlight.task
            } else {
                dial = DialLog(generation: generation, caller: caller, relayRetryWake: relayRetryWake,
                               sessionsAtStart: installedSessions, awake: startAwakeWatch())
                logDial(.start, dial, caller: caller)
                task = makeDialTask(dial)
                connectTask = (generation, dial, task)
            }
            if manualRetry { dial.manualRetry = true }
            recordDial?(dial.id)
            let fed: SubcFedClient
            dialWaitsForTesting += 1
            do {
                fed = try await task.value
            } catch {
                if generation != dialGeneration || dial.sessionsAtStart != installedSessions { continue }
                try Task.checkCancellation()
                throw error
            }
            try Task.checkCancellation()
            try checkAccount()
            if generation == dialGeneration, client === fed { return fed }
        }
    }

    private func makeDialTask(_ dial: DialLog) -> Task<SubcFedClient, Error> {
        return Task {
            try await Self.$loggingDialID.withValue(dial.id) {
                var result: ConnectionLog.Cause = .success
                defer {
                    dial.awake.stop()
                    if connectTask?.log === dial { connectTask = nil }
                    logDial(.end, dial, caller: dial.caller, result: result)
                }
                do {
                    try checkAccount()
                    let fed = if let dialOverride { try await dialOverride() }
                        else { try await self.connectPreferringLocal() }
                    let generation = dial.generation
                    if generation == dialGeneration, client === fed { return fed }
                    let states = await fed.states()
                    if installedSessions == dial.sessionsAtStart, install(fed, generation: generation, states: states) {
                        liveDialID = dial.id
                        await rememberMachineID(of: fed)
                        await rememberShareSupport(of: fed)
                        if client === fed, generation == dialGeneration { sessionInstalled.yield() }
                        return fed
                    }
                    // A newer installation can belong to another dial or to
                    // re-enrollment. Only close the unused result of this dial.
                    result = .superseded
                    if client !== fed { await fed.disconnect() }
                    return fed
                } catch {
                    if FedRelayCloseOutcome.classify(error) == .accountDeleted {
                        reportAccountDeleted()
                    }
                    if dial.generation != dialGeneration { result = .superseded }
                    else if error is HandshakePacingError { result = .handshakeBudget }
                    else { result = dial.failure ?? ConnectionLog.Cause(error) }
                    if dial.generation == dialGeneration, dial.sessionsAtStart == installedSessions {
                        // The account couldn't be asked when the computer said
                        // goodbye. A connection that fails is the next chance.
                        if EndedPairings.awaitsAccount(computer.id, defaults: settings) { askAccountAboutGoodbye() }
                        if client == nil, reachabilityState == .answered { publishReachability(.closed) }
                        if dial.manualRetry { resumeRelayRetryWaiters(with: .failure(error)) }
                    }
                    throw error
                }
            }
        }
    }

    /// Subscribe before publishing a serial. Otherwise the first event can be
    /// a replacement's ready state, with no record of the intervening loss.
    private func install(_ fed: SubcFedClient, generation: UInt64, states: AsyncStream<FedConnectionState>) -> Bool {
        guard generation == dialGeneration else { return false }
        if client !== fed {
            beginLiveSession(fed)
            authorizationSessionWatcher?.cancel()
            authorizationSessionWatcher = Task { [weak self, beforeSample = dialSeams?.beforeInstalledReadySample] in
                var wasReady = true
                for await state in states {
                    guard !Task.isCancelled else { break }
                    let ready = Self.isReusable(state)
                    // A short-lived success still clears relay pacing and its
                    // subsequent loss must invalidate any authorization.
                    guard await self?.observeInstalledRelayState(state, from: fed, ended: wasReady && !ready) == true else { break }
                    if case let .ready(id) = state {
                        await beforeSample?()
                        let hello = wasReady ? nil : await SessionHello.read(fed)
                        let snapshot = await fed.connection
                        if !Task.isCancelled, snapshot.state == state {
                            await self?.acceptReady(snapshot, id: id, hello: hello, from: fed)
                        }
                    }
                    wasReady = ready
                }
            }
        }
        client = fed
        return true
    }

    /// Automatic reconnect keeps the client, not the session. A new serial
    /// retires old prompt answers even if the same actions are offered again.
    private func beginLiveSession(_ fed: SubcFedClient) {
        lastSetupSessionID = nil
        installedSessions &+= 1
        let session = installedSessions
        liveSession = session
        // A computer takes a session only from a phone it is paired with.
        ComputersAwaitingContinue.hasConnected(computer.id, defaults: settings)
        if EndedPairings.forget(computer.id, defaults: settings) {
            for observer in reachabilityObservers.values { observer.yield() }
        }
        publishReachability(.ready)
        wakeRelayRetry()
        connectionLog.record(.session(computer: computer.name, .ready, cause: .success))
        catalogWatcher?.cancel()
        catalogWatcher = Task { [weak self] in
            for await _ in await fed.catalogUpdates() {
                guard !Task.isCancelled, await self?.publishCatalogChange(from: fed, session: session) == true else { break }
            }
        }
        for id in pairingSessionObservers { reachabilityObservers[id]?.yield() }
    }

    func recordSessionSetup(_ snapshot: FedConnectionSnapshot, sessionID: String, from fed: SubcFedClient) {
        // The snapshot may have moved on by the time the ready event is handled.
        // In particular, a disconnected snapshot keeps the previous timings.
        guard client === fed, snapshot.state == .ready(sessionID: sessionID),
              lastSetupSessionID != sessionID, let timings = snapshot.establishmentTimings else { return }
        let setup = SessionSetupTimings(timings)
        lastSetupSessionID = sessionID
        lastSessionSetup = setup
        unprovenSessionID = Self.dialsAgainForProof(timings.appAttest) ? sessionID : nil
        // Once the computer reports `session_proven`, its answer and a local
        // signing failure share one reconnect in a row until a session is proven.
        // Computers that omit `session_proven` keep the retry above unchanged.
        if unprovenSessionID != nil {
            if answersSessionProven && proofRedialMarkedSinceProven {
                unprovenSessionID = nil
            } else {
                proofRedialMarkedSinceProven = true
            }
        }
        connectionLog.record(.sessionSetup(computer: computer.name, timings: setup))
        ownProofCheckTask?.cancel()
        ownProofCheckTask = Task { [weak self] in
            await self?.checkOwnProofForReconnect(sessionID: sessionID, from: fed)
        }
    }

    /// Asks once for a ready session whether the computer proved this session's
    /// signature. Never awaited on the ready path, so it holds up no call.
    /// What it learns also tells a computer that hasn't confirmed this app apart
    /// from a silent one (`ownProofReading`), so nobody else has to ask.
    ///
    /// Only a `session_proven` answer acts on the connection: `false` sets `unprovenSessionID` for
    /// `foregroundDidReturn()` to drop on its existing once-per-session rule
    /// (nothing is dropped mid-use, and `foregroundDidReturn` is unchanged),
    /// and `true` clears the mark and the one-in-a-row latch. Everything else,
    /// including an older computer omitting the member, leaves the mark alone.
    private func checkOwnProofForReconnect(sessionID: String, from fed: SubcFedClient) async {
        let serial = liveSession
        // Read from this ready session itself; never dial for this check. A test
        // or a loss between ready and here finds a non-ready transport and stops.
        guard client === fed, lastSetupSessionID == sessionID, serial != nil, liveSession == serial,
              case let .ready(readyID) = await fed.connection.state, readyID == sessionID, client === fed,
              lastSetupSessionID == sessionID, liveSession == serial, !Task.isCancelled else { return }
        defer { ownProofReadsCompletedForTesting += 1 }

        let method = FedOperation.ownProofRead.rawValue
        let target: FedManagementTarget
        do {
            target = try self.target(for: method)
        } catch { return }
        // Only a positive catalog answer counts: an older computer's catalog
        // doesn't list the operation and must not be sent the frame.
        do {
            _ = try await fed.lookupOperation(moduleID: target.moduleID, method: method)
        } catch FedFailure.catalogTargetUnavailable {
            guard !Task.isCancelled, client === fed, lastSetupSessionID == sessionID else { return }
            logNotOffered(.ownProofRead)
            keepOwnProofReading(.unknown)
            return
        } catch {
            return
        }
        guard !Task.isCancelled, client === fed, lastSetupSessionID == sessionID, liveSession == serial else { return }

        let body: Data
        do {
            body = try await call(method: method, params: [:])
        } catch {
            // The session may have ended with the call; the next one asks again.
            guard !Task.isCancelled, client === fed, lastSetupSessionID == sessionID, liveSession == serial else { return }
            keepOwnProofReading(.unknown)
            return
        }
        guard !Task.isCancelled, client === fed, lastSetupSessionID == sessionID, liveSession == serial else { return }
        let answer: OwnProofAnswer
        do {
            answer = try OwnProofReader.decode(body)
        } catch {
            if let failure = error as? DecodingError {
                connectionLog.record(.unreadable(operation: method, failure: ConnectionLog.unreadableFailure(failure)))
            }
            keepOwnProofReading(.unknown)
            return
        }
        // Re-check the session identity after the last suspension so a reply for
        // a session that has already ended never marks its replacement.
        guard case let .ready(currentID) = await fed.connection.state, currentID == sessionID, client === fed,
              lastSetupSessionID == sessionID, liveSession == serial, !Task.isCancelled else { return }
        applyOwnProofReading(answer.reading, sessionID: sessionID)
        keepOwnProofReading(answer.reading)
    }

    /// Whoever shows whether this computer answers is told when that changes,
    /// since the answer can arrive after the reads that failed for want of it.
    private func keepOwnProofReading(_ reading: OwnProofAnswer.Reading) {
        let before = latestOwnProofReading.withLock { held in
            defer { held = reading }
            return held
        }
        guard (before?.leavesAppUnconfirmed ?? false) != reading.leavesAppUnconfirmed else { return }
        for observer in reachabilityObservers.values { observer.yield() }
    }

    /// The mark and one-in-a-row latch only; session identity is checked by the
    /// caller. Internal so tests can drive local-failure and answer combinations.
    func applyOwnProofReading(_ reading: OwnProofAnswer.Reading, sessionID: String) {
        switch reading {
        case .accepted(sessionProven: .some(true)):
            answersSessionProven = true
            proofRedialMarkedSinceProven = false
            if unprovenSessionID == sessionID { unprovenSessionID = nil }
        case .accepted(sessionProven: .some(false)):
            answersSessionProven = true
            guard !proofRedialMarkedSinceProven else { return }
            proofRedialMarkedSinceProven = true
            unprovenSessionID = sessionID
        case .accepted(sessionProven: nil), .noProof, .unknown:
            break
        }
    }

    /// Whether a session without proof is worth one more dial. A missing or
    /// invalid key needs pairing again, and a phone without App Attest never
    /// has proof, so dialling again can't help them.
    static func dialsAgainForProof(_ outcome: FedAppAttestOutcome) -> Bool {
        guard case let .failed(failure) = outcome else { return false }
        switch failure.kind {
        case .serviceUnavailable, .keychainUnavailable, .unclassified: return true
        case .keyMissing, .keyInvalid, .notSupported: return false
        }
    }

    private func acceptReady(_ snapshot: FedConnectionSnapshot, id: String, hello: SessionHello?, from fed: SubcFedClient) {
        guard client === fed, !Task.isCancelled else { return }
        if let hello, liveSession == nil {
            if let machineID = hello.machineID {
                ComputerMachineIDs.record(machineID, forComputer: computer.id, generation: pushPairingGeneration)
            }
            advertisedShareV1 = hello.shareV1
            beginLiveSession(fed)
            shareFactsChange.yield()
            sessionInstalled.yield()
        }
        recordSessionSetup(snapshot, sessionID: id, from: fed)
    }

    private func observeInstalledRelayState(_ state: FedConnectionState, from fed: SubcFedClient, ended: Bool) -> Bool {
        // A call can find the session dead and drop the client before the state
        // arrives here. The computer won't say its goodbye again, so it's taken
        // from the dropped client, too, unless a newer session is up.
        if ended, !Task.isCancelled, client === fed || liveSession == nil, Self.saysPhoneIsUnknown(state) {
            hearGoodbye()
        }
        guard client === fed, !Task.isCancelled else { return false }
        if ended {
            endFromSDKLoss()
            if let key = try? peerPublicKey() { authorizationGate.disconnect(computerKey: key) }
        }
        if state == .disconnected(reason: .accountDeleted) {
            reportAccountDeleted()
            return false
        }
        if fed === pathOwner, let path = reconnect.observe(state) {
            pathSessionID = path.id
            connectedVia = path.kind
            connectedAddress = path.address
            lanPathUnavailable = path.lostLocal
        }
        if case let .dialing(_, candidateID, .carrierConnect) = state {
            relayBackoff.observeSDKRelayStart(candidateID: candidateID)
        } else if case .ready = state, relayBackoff.observeSDKReady() {
            dialSeams?.sdkRelayBackoffCleared?()
        }
        return true
    }

    private func hearGoodbye() {
        // Every later connection ends with the same goodbye, and the account has answered already.
        guard !EndedPairings.computers(settings).contains(computer.id) else { return }
        goodbyes += 1
        EndedPairings.saidGoodbye(computer.id, defaults: settings)
        askAccountAboutGoodbye()
    }

    /// The goodbye means that the computer ended the pairing, or that the
    /// account removed this phone. In the second case the renewal behind this
    /// question has the app leave the account. Without a clear answer nothing
    /// is claimed, and the next failed connection asks again.
    private func askAccountAboutGoodbye() {
        guard !askingAccount else { return }
        askingAccount = true
        let asked = goodbyes
        // The question goes on even if this client is replaced meanwhile.
        Task { [weak self, isStillInAccount] in
            let isMember = await isStillInAccount()
            await self?.accountAnswered(isMember: isMember, aboutGoodbye: asked)
        }
    }

    private func accountAnswered(isMember: Bool, aboutGoodbye asked: Int) {
        askingAccount = false
        guard asked == goodbyes else { askAccountAboutGoodbye(); return }
        guard isMember, EndedPairings.confirm(computer.id, defaults: settings) else { return }
        link.stores.computerReadings.remove(computer.id, account: RemotePairingScope.accountID(account: account))
        for observer in reachabilityObservers.values { observer.yield() }
    }

    private func publishCatalogChange(from fed: SubcFedClient, session: UInt64) -> Bool {
        guard client === fed, liveSession == session else { return false }
        catalogChange.yield()
        for id in catalogObservers { reachabilityObservers[id]?.yield() }
        return true
    }

    /// Remembers the machine ID the computer's first hello carried, against
    /// this computer's key. A later one, or a hello without the field, leaves
    /// what was remembered.
    private func rememberMachineID(of fed: SubcFedClient) async {
        guard let machineID = await fed.peerMachineID else { return }
        ComputerMachineIDs.record(machineID, forComputer: computer.id, generation: pushPairingGeneration)
    }

    /// Publish the share capability from the first hello of this dial.
    private func rememberShareSupport(of fed: SubcFedClient) async {
        advertisedShareV1 = await Self.shareV1Advertised(by: fed)
        shareFactsChange.yield()
    }

    /// Keep the client that owns an in-flight write recovery, even while it has
    /// no live session. Disconnecting it would stop the ledger lookup.
    private func reusableClient() async -> SubcFedClient? {
        guard let client else { return nil }
        let connection = await client.connection
        guard self.client === client else { return nil }
        if connection.recovery != nil || Self.isReusable(connection.state) { return client }
        if let key = try? peerPublicKey() { authorizationGate.disconnect(computerKey: key) }
        await client.disconnect()
        // Only if it is still the cached one: the disconnect above suspends,
        // and a dial that finished meanwhile may have installed a new session.
        if self.client === client {
            self.client = nil
            endFromSDKLoss()
            connectedVia = nil
            connectedAddress = nil
            dialCycle = nil
        }
        return nil
    }

        /// Connects, paying for the relay only when no local address can serve.
    ///
    /// Building the relay candidate is NOT free preparation: minting a grant
    /// sends the peer to wait at a relay pipe until that grant expires. Doing it
    /// unconditionally meant that at home the phone connected locally in under a
    /// second while the computer sat at a meeting point nobody attended, and the
    /// session could not settle until the grant's full lifetime elapsed —
    /// measured at 0.18s without a grant against 60.1s with one.
    ///
    /// Learned addresses are filtered against the current network and raced first.
    /// If none answers, local discovery gets the same treatment. A surviving
    /// address is the evidence that a local dial could win, so the relay stays lazy
    /// without depending on a value someone configured on another network.
    private func connectPreferringLocal() async throws -> SubcFedClient {
        let peerKey = try peerPublicKey()
        let localPlan = try await prepareLocalAddressPlan(peerKey: peerKey)
        return try await buildClient(
            includeRelay: true, peerKey: peerKey, localPlan: localPlan)
    }

    /// Whether the state describes a session already ready to serve calls.
    /// Client reuse also considers write recovery, which can outlive a session.
    ///
    /// Exhaustive on purpose: a new transport state must be classified here
    /// rather than falling into a default that silently keeps a dead session.
    static func isReusable(_ state: FedConnectionState) -> Bool {
        switch state {
        case .ready:
            return true
        case .idle, .dialing, .authenticating, .negotiating, .awaitingPeer,
             .reconnectWaiting, .dormant, .disconnected:
            return false
        }
    }

    /// Records that the device re-enrolled, lifting the transport's store-loss
    /// fence.
    ///
    /// The transport refuses to dial when this device's key outlives its
    /// federation state, because a device in that condition would otherwise dial
    /// with a watermark it cannot produce and leak quota silently. Enrollment is
    /// exactly the ceremony that clears it, so the fence is lifted here rather
    /// than by any dial that follows.
    ///
    /// Built WITHOUT the relay rung and never dialled: the fence is raised on the
    /// dial path, so a client that only writes its state document is reachable
    /// while a dialling one is not. Minting a relay grant here would also commit
    /// the computer to a pipe nobody is coming to.
    func acknowledgeReenrollment(enrollmentID: String) async {
        do {
            let generation = dialGeneration
            let client = try await buildClient(includeRelay: false)
            // Kept as the session only while nothing has torn the context down;
            // an orphaned session is closed rather than left running unowned.
            let states = await client.states()
            let installed = client === self.client
            if !installed, install(client, generation: generation, states: states) == false {
                await client.disconnect()
            } else if !installed {
                // A new session, so the app's per-session reads run for it
                // too, as for a dialled one.
                sessionInstalled.yield()
            }
            try await client.acknowledgeReenrollment(enrollmentID: enrollmentID)
        } catch {
            // Deliberately quiet. The ceremony itself succeeded — this only
            // records that it did, and a failure here costs a fenced dial that
            // names re-enrollment again rather than anything the reader lost.
            lastAcknowledgeFailure = String(describing: error)
        }
    }

    private(set) var lastAcknowledgeFailure: String?

    /// Where the peer's own published addresses are kept between dials.
    private let addressCache = PeerAddressCache()
    private var routedPrivateReachability = NetworkScopedReachabilityCache()
    private var routedPrivateHandshakeFailures = NetworkScopedHandshakeFailures()
    private var wanHandshakeFailures = NetworkScopedHandshakeFailures()

    private var handshakeFailureNowNanos: UInt64 {
        dialSeams?.handshakeFailureNowNanos?() ?? DispatchTime.now().uptimeNanoseconds
    }

    private var provenPublicAddressNow: Date {
        dialSeams?.provenPublicAddressNow?() ?? Date()
    }

    private struct LocalDialAddress {
        let candidateID: String
        let host: String
        let port: UInt16
        let isRoutedPrivate: Bool

        var endpoint: (host: String, port: UInt16) { (host, port) }
    }

    private struct LocalAddressPlan: Sendable {
        var trace: DialTraceRecorder
        let addresses: [LocalDialAddress]
        let observedNetwork: FedObservedNetworkSnapshot
        let networkID: String
        let verifiedPrivateHosts: [String]

        var isRoutedPrivateOnly: Bool {
            !addresses.isEmpty && addresses.allSatisfy(\.isRoutedPrivate)
        }
    }

    private func peerPublicKey() throws -> Data {
        guard let peerKey = HexEncoding.decode(computer.peerPublicKeyHex), peerKey.count == 32 else {
            throw ManagementCallError(message: "peer public key is not 32 hex-encoded bytes")
        }
        return peerKey
    }

    /// Resolves local rungs in ladder order before deciding whether a relay grant is needed.
    private func prepareLocalAddressPlan(peerKey: Data) async throws -> LocalAddressPlan {
        try Task.checkCancellation()
        var trace = DialTraceRecorder()
        let observedNetwork = dialSeams?.observedNetwork() ?? ObservedNetwork.snapshot()
        // The race only opens and closes TCP connections, sending nothing, so the
        // computer's handshake limit does not count it and neither does the pacer.
        let firstToAnswer: DialSeams.AddressRace
        if let race = dialSeams?.firstToAnswer {
            firstToAnswer = race
        } else {
            firstToAnswer = { addresses in await FastestAddress.firstToAnswer(among: addresses) }
        }
        let networkID = dialSeams?.pathIdentity?() ?? ObservedNetwork.pathIdentity()
        trace.noteDiagnostic("observed subnets: \(ObservedNetwork.subnetDescription(observedNetwork))")
        trace.noteDiagnostic(
            "routed private probe deadline: \(PeerAddressSelection.routedPrivateProbeDeadlineMilliseconds) ms")

        let held = dialSeams?.learnedAddresses()
            ?? addressCache.addresses(peerPublicKeyHex: computer.peerPublicKeyHex)
        let parsedHeld = held.compactMap(PeerAddressSelection.splitHostPort)
        let cachedVerified = routedPrivateReachability.verified(
            among: parsedHeld, on: networkID)
        let failedEndpointKeys = Set(parsedHeld.compactMap { endpoint -> String? in
            let key = PeerAddressSelection.endpointKey(endpoint)
            let now = handshakeFailureNowNanos
            if let remaining = routedPrivateHandshakeFailures.remainingSeconds(key, on: networkID, nowNanos: now) {
                logCandidate(.lan, .learned, endpoint: key, .skipped, reason: .suppressed, seconds: remaining)
            }
            return routedPrivateHandshakeFailures.hasRecentFailure(
                key, on: networkID, nowNanos: now) ? key : nil
        })
        let routedProbe: RoutedPrivateAddressProbe
        if let scripted = dialSeams?.routedPrivateProbe {
            routedProbe = scripted
        } else {
            routedProbe = { address, deadline in
                await FastestAddress.answers(address, before: deadline)
            }
        }
        let id = Self.loggingDialID
        let log = connectionLog
        let learnedPlan = await PeerAddressSelection.dialableVerifyingRoutedPrivate(
            addresses: held,
            observedNetwork: observedNetwork,
            cachedVerified: cachedVerified,
            failedEndpointKeys: failedEndpointKeys,
            skipped: { endpoint, cause in
                if let id {
                    log.record(.candidate(id: id, kind: .lan, source: .learned, endpoint: endpoint,
                                          decision: .skipped, reason: cause))
                }
            },
            probe: { address, deadline in
                let endpoint = PeerAddressSelection.endpointKey(address)
                if let id {
                    log.record(.candidate(id: id, kind: .lan, source: .learned, endpoint: endpoint, decision: .tried))
                }
                let answered = await routedProbe(address, deadline)
                if let id {
                    log.record(.candidate(id: id, kind: .lan, source: .learned, endpoint: endpoint,
                                          decision: answered ? .won : .failed,
                                          reason: answered ? .probeAnswered : .probeFailed))
                }
                return answered
            })
        try Task.checkCancellation()
        // A TCP answer authorizes only this attempt. Noise must authenticate the
        // paired computer before a later dial can reuse the address without probing.
        for diagnostic in learnedPlan.diagnostics {
            trace.noteDiagnostic(diagnostic)
        }
        let learned = learnedPlan.addresses
        trace.noteDiagnostic("learned addresses: \(held.count) held, \(learned.count) dialable")

        if learned.isEmpty == false {
            logRace(learned, kind: .lan, source: .learned)
            let fastest = await trace.time("learned address race") {
                await firstToAnswer(learned)
            }
            try Task.checkCancellation()
            logRace(learned, kind: .lan, source: .learned, finished: true, winner: fastest)
            if let fastest {
                let verifiedPrivateHosts = learned
                    .filter {
                        Self.hostIsOnObservedSubnet(
                            $0.host, observedNetwork: observedNetwork) == false
                    }
                    .map(\.host)
                let authorizedNetwork = ObservedNetwork.addingVerifiedPrivatePeers(
                    verifiedPrivateHosts, to: observedNetwork)
                trace.noteDiagnostic("fastest learned address answered")
                let isRoutedPrivate = ObservedNetwork.isRFC1918(fastest.host)
                    && !Self.hostIsOnObservedSubnet(fastest.host, observedNetwork: observedNetwork)
                trace.noteDiagnostic(
                    "learned \(isRoutedPrivate ? "routed-private" : "on-subnet local") "
                        + "\(PeerAddressSelection.endpointKey(fastest))")
                return LocalAddressPlan(
                    trace: trace,
                    addresses: [LocalDialAddress(
                        candidateID: "\(Self.learnedCandidatePrefix)0",
                        host: fastest.host,
                        port: fastest.port,
                        isRoutedPrivate: isRoutedPrivate)],
                    observedNetwork: authorizedNetwork,
                    networkID: networkID,
                    verifiedPrivateHosts: verifiedPrivateHosts)
            }
            trace.noteDiagnostic("no learned address answered")
        }

        // Discovery follows a missing or dead cache entry. Running it after the
        // learned-address race lets a computer that moved locally repair the stale cache
        // before the relay is considered. Discovery remains subnet-bound: only the
        // paired peer's own self-reported mirror rows qualify for routed probing.
        //
        // Skipped when no observed subnet could hold the computer: every address the
        // browse returns is kept only if it lies on an observed local subnet, so
        // with none (on cellular) the browse is over a second of waiting for
        // results that would all be thrown away.
        guard Self.localDiscoveryCouldFindPeer(observedNetwork: observedNetwork) else {
            logCandidate(.bonjour, .mdns, .skipped, reason: .noScope)
            trace.noteDiagnostic("local discovery skipped: no local subnet")
            return LocalAddressPlan(
                trace: trace,
                addresses: [],
                observedNetwork: observedNetwork,
                networkID: networkID,
                verifiedPrivateHosts: [])
        }
        let browse: @Sendable (String) async -> [String]
        if let scripted = dialSeams?.browseLocalNetwork {
            browse = scripted
        } else {
            browse = { fingerprint in await LocalPeerBrowser().addresses(matching: fingerprint) }
        }
        let discovered = await trace.time("local discovery") {
            await browse(ComputerFingerprint.of(peerKey))
        }
        try Task.checkCancellation()
        let discoveredDialable = PeerAddressSelection.dialable(
            addresses: discovered,
            skipped: { endpoint, cause in logCandidate(.bonjour, .mdns, endpoint: endpoint, .skipped, reason: cause) },
            isReachable: { Self.hostIsOnObservedSubnet($0, observedNetwork: observedNetwork) })
        trace.noteDiagnostic(discoveredDialable.isEmpty
            ? "local discovery found nothing dialable"
            : "local discovery found \(discoveredDialable.count) dialable")

        guard discoveredDialable.isEmpty == false else {
            logCandidate(.bonjour, .mdns, .skipped, reason: .noCandidates)
            return LocalAddressPlan(
                trace: trace,
                addresses: [],
                observedNetwork: observedNetwork,
                networkID: networkID,
                verifiedPrivateHosts: [])
        }
        logRace(discoveredDialable, kind: .bonjour, source: .mdns)
        let fastest = await trace.time("discovered address race") {
            await firstToAnswer(discoveredDialable)
        }
        try Task.checkCancellation()
        logRace(discoveredDialable, kind: .bonjour, source: .mdns, finished: true, winner: fastest)
        guard let fastest else {
            trace.noteDiagnostic("no discovered address answered")
            return LocalAddressPlan(
                trace: trace,
                addresses: [],
                observedNetwork: observedNetwork,
                networkID: networkID,
                verifiedPrivateHosts: [])
        }
        trace.noteDiagnostic("fastest discovered address answered")
        trace.noteDiagnostic("discovered on-subnet local \(PeerAddressSelection.endpointKey(fastest))")
        return LocalAddressPlan(
            trace: trace,
            addresses: [LocalDialAddress(
                candidateID: "\(Self.discoveredCandidatePrefix)0",
                host: fastest.host,
                port: fastest.port,
                isRoutedPrivate: false)],
            observedNetwork: observedNetwork,
            networkID: networkID,
            verifiedPrivateHosts: [])
    }

    /// Whether the observed network holds a subnet a local-network browse could
    /// find the computer on. Judged from the same snapshot that filters what the
    /// browse returns, rather than from the interface type, which can disagree
    /// with it (Wi-Fi up before it has an address, a VPN, a mesh).
    ///
    /// These observed subnets do not count, because a browse cannot produce an
    /// address for the computer that the filter would keep in them:
    /// - a subnet with no IPv4 network, or prefix 0, which the filter skips;
    /// - a /32, such as the one cellular reports for the phone's own address:
    ///   the only address inside it is this device;
    /// - mesh space: the 100.64.0.0/10 range (carrier-grade NAT addresses) that
    ///   Tailscale-style overlay networks assign to their members. The filter
    ///   would keep such an address, but Bonjour's multicast doesn't cross the
    ///   overlay, so a browse never returns one. A mesh-only snapshot therefore
    ///   skips. Addresses learned from the mirror are still dialled over the
    ///   mesh: `hostIsOnObservedSubnet` admits them when the phone holds a mesh
    ///   address itself.
    static func localDiscoveryCouldFindPeer(observedNetwork: FedObservedNetworkSnapshot) -> Bool {
        observedNetwork.subnets.contains { subnet in
            guard let network = subnet.network,
                  subnet.prefixLength > 0, subnet.prefixLength < 32
            else { return false }
            return ObservedNetwork.isMeshAddress("\(network)") == false
        }
    }

    /// Whether at least one learned or discovered address is authorized by the plan.
    /// This decision gates relay construction, so it consumes the same snapshot used
    /// while assembling transport candidates, including any freshly verified /32.
    static func localCouldWin(
        addresses: [(host: String, port: UInt16)],
        observedNetwork: FedObservedNetworkSnapshot
    ) -> Bool {
        addresses.contains {
            hostIsOnObservedSubnet($0.host, observedNetwork: observedNetwork)
        }
    }

    private static func endpointDescription(host: String, port: UInt16) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    private func buildClient(includeRelay: Bool) async throws -> SubcFedClient {
        if let client { return client }
        let peerKey = try peerPublicKey()
        let localPlan = try await prepareLocalAddressPlan(peerKey: peerKey)
        return try await buildClient(
            includeRelay: includeRelay, peerKey: peerKey, localPlan: localPlan)
    }

    private func buildClient(
        includeRelay: Bool,
        peerKey: Data,
        localPlan: LocalAddressPlan
    ) async throws -> SubcFedClient {
        if let client { return client }
        // Captured so a dial that a teardown orphans does not write its route
        // into the transport bar after the teardown cleared it.
        let generation = dialGeneration

        var trace = localPlan.trace
        lastDialPaced = false
        observedCandidates = []
        observedWinner = nil
        candidateAddresses = [:]
        connectedAddress = nil

        let selection: DialSelection
        do {
            selection = try await selectCandidates(
                localPlan: localPlan, includeRelay: includeRelay, peerKeyHex: computer.peerPublicKeyHex,
                generation: generation, trace: &trace)
        } catch let error as HandshakePacingError {
            lastDialPaced = true
            lastDialTrace = finishTrace(trace, outcome: HandshakePacingError.readerMessage)
            throw error
        }
        var candidates = selection.candidates
        candidateAddresses = selection.addresses
        var mirrorRead = selection.mirrorRead
        let wanAttempt = selection.wanAttempt
        let hasLocal = selection.hasLocal
        let hasRelayRung = selection.hasRelayRung

        let canAttemptRelayFallback = includeRelay && (hasLocal || wanAttempt != nil)
        let firstFailure: Error
        do {
            let fed = try await connectTransport(
                candidates: candidates, peerKey: peerKey, localPlan: localPlan,
                includeRelay: includeRelay, generation: generation,
                // The direct attempt has a separate relay fallback. Stop its
                // SDK client before the fallback so they don't dial in parallel.
                disconnectOnFailure: canAttemptRelayFallback,
                trace: &trace, publicSource: wanAttempt?.source)
            recordRoutedPrivateOutcomes(
                error: nil, candidates: candidates, plan: localPlan, generation: generation, trace: &trace)
            await recordConnected(fed, candidates: candidates, generation: generation, trace: trace)
            return fed
        } catch {
            firstFailure = error
        }
        recordRoutedPrivateOutcomes(
            error: firstFailure, candidates: candidates, plan: localPlan, generation: generation, trace: &trace)
        if generation == dialGeneration, !Task.isCancelled {
            absenceEvidence.ownAddressesFailed(candidates, with: firstFailure)
            publishAbsence()
        }
        if candidates.count == 1 || failedCandidateIDs(firstFailure).contains(wanAttempt?.candidateID ?? "") {
            recordWANDirectFailure(
                wanAttempt, error: firstFailure, networkID: localPlan.networkID, generation: generation, trace: &trace)
        }

        // A TCP answer proved only that a port was open. Profile failures and
        // cancellation are not repaired by changing routes.
        try Task.checkCancellation()
        guard canAttemptRelayFallback, generation == dialGeneration,
              Self.publicDialCanFallBackToRelay(firstFailure)
        else {
            throw dialFailed(firstFailure, hadRelay: hasRelayRung, generation: generation, trace: trace)
        }
        let failedRoute = wanAttempt.map { "direct over WAN to \($0.endpointKey)" } ?? "local attempt"
        trace.noteDiagnostic(
            "\(failedRoute) failed "
                + "(\(String(describing: firstFailure).prefix(120))); falling back to the relay in this dial")
        // A failed local attempt can mean the held location is stale. Refresh
        // the authenticated mirror before using it to request a grant.
        if hasLocal {
            await dropRendezvous()
            mirrorRead = nil
            trace.noteDiagnostic("local attempt failed: refreshing rendezvous before the relay")
        }
        if mirrorRead == nil {
            mirrorRead = await readPeerMirror(
                peerKeyHex: computer.peerPublicKeyHex, generation: generation, timing: &trace)
        }
        let fallback = try await relayForDial(
            from: mirrorRead, peerKeyHex: computer.peerPublicKeyHex, generation: generation, trace: &trace)
        guard case let .candidate(relay) = fallback else {
            if case let .deferred(deadline) = fallback { armRelayRetry(until: deadline) }
            throw dialFailed(firstFailure, hadRelay: false, generation: generation, trace: trace)
        }
        candidates = [FedPeerCandidate.relay(relay)]
        trace.noteDiagnostic("relay rung \(relay.candidateID)")
        candidateAddresses = [:]
        observedWinner = nil
        do {
            let fed = try await connectTransport(
                candidates: candidates, peerKey: peerKey, localPlan: localPlan,
                includeRelay: includeRelay, generation: generation,
                disconnectOnFailure: false, trace: &trace)
            await recordConnected(fed, candidates: candidates, generation: generation, trace: trace)
            return fed
        } catch {
            _ = dialFailed(error, hadRelay: true, generation: generation, trace: trace)
            // At home the direct failure is often the one the reader can fix.
            // Keep it alongside the relay failure rather than replacing it.
            let direct = Self.dialFailureSummary(firstFailure, relayNote: nil, computerName: computer.name)
            let viaRelay = Self.dialFailureSummary(error, relayNote: nil, computerName: computer.name)
            throw ManagementCallError(
                message: ConnectionWords.bothWaysFailed(computer.name, direct: direct, relay: viaRelay))
        }
    }

    private struct DialSelection {
        var candidates: [FedPeerCandidate]
        let addresses: [String: String]
        let hasLocal: Bool
        let wanAttempt: WANDirectAttempt?
        let mirrorRead: PeerMirrorRead?
        let pacedOutDirect: HandshakePacer.Admission?
        var hasRelayRung = false
    }

    private func selectDirectCandidates(
        localPlan: LocalAddressPlan, includeRelay: Bool, peerKeyHex: String,
        generation: UInt64, trace: inout DialTraceRecorder
    ) async throws -> DialSelection {
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }

        // Local addresses qualify through a subnet on the phone, a mesh VPN,
        // or a TCP answer on the current network. The address race chooses one
        // local candidate; the transport tries it before any public or relay candidate.
        var candidates: [FedPeerCandidate] = []
        var addresses: [String: String] = [:]
        for address in localPlan.addresses {
            guard let candidate = try? FedLANDirectCandidate(
                candidateID: address.candidateID,
                host: address.host,
                port: address.port)
            else {
                let discovered = address.candidateID.hasPrefix(Self.discoveredCandidatePrefix)
                logCandidate(discovered ? .bonjour : .lan, discovered ? .mdns : .learned,
                             endpoint: PeerAddressSelection.endpointKey(address.endpoint), .skipped, reason: .invalid)
                continue
            }
            candidates.append(FedPeerCandidate.lanDirect(candidate))
            addresses[address.candidateID] = Self.endpointDescription(
                host: address.host, port: address.port)
        }
        let hasOnSubnetLocal = candidates.contains { candidate in
            localPlan.addresses.contains {
                $0.candidateID == candidate.candidateID && !$0.isRoutedPrivate
            }
        }

        // Each direct address in the list is a Noise handshake the transport will
        // start against the computer's listener, and the listener allows 12 back to
        // back and then one every 10 seconds before it silently drops this device.
        // The charge is taken here, just before the transport is handed the list:
        // the TCP race that chose the address sent no handshake and cost nothing.
        // A relay rung is never charged. The computer dials the relay outbound, so
        // that handshake does not pass through the limited listener.
        let directHandshakes = candidates.count
        var pacedOutDirect: HandshakePacer.Admission?
        if directHandshakes > 0 {
            let admission = handshakePacer.admit(
                handshakes: directHandshakes, macKey: peerKeyHex)
            trace.noteDiagnostic(admission.traceNote)
            if !admission.admitted {
                for address in localPlan.addresses {
                    let discovered = address.candidateID.hasPrefix(Self.discoveredCandidatePrefix)
                    logCandidate(discovered ? .bonjour : .lan, discovered ? .mdns : .learned,
                                 endpoint: PeerAddressSelection.endpointKey(address.endpoint), .skipped,
                                 reason: .handshakeBudget, seconds: Double(admission.nanosUntilNextToken) / 1_000_000_000)
                }
            }
            if admission.admitted == false, includeRelay, !hasOnSubnetLocal {
                // The relay is not limited, so it is still worth trying; only the
                // direct rung waits for the budget.
                candidates.removeAll()
                addresses = [:]
                pacedOutDirect = admission
            } else if admission.admitted == false {
                // A paced-out local-only or on-subnet attempt never reached the
                // computer and says nothing about the local route. Wait for the next
                // poll rather than parking the computer at a relay pipe for a short wait.
                throw HandshakePacingError(nanosUntilNextToken: admission.nanosUntilNextToken)
            }
        }

        // An on-subnet local attempt needs neither a public probe nor a relay grant.
        // A routed-private TCP answer may be a middlebox rather than the computer, so
        // it cannot suppress the public probe. An answering public address follows
        // the local candidate. Minting a relay grant sends
        // the computer to wait for this device at a relay pipe until the grant expires
        // (up to 60 seconds), even if this device connects directly instead.
        // Each attempt therefore carries local and/or public candidates, or a
        // relay alone, never both. With any direct candidate, mint the relay only
        // after that attempt fails; with none, mint it before the first attempt.
        var wanAttempt: WANDirectAttempt?
        var mirrorRead: PeerMirrorRead?
        let hasLocal = !candidates.isEmpty
        if includeRelay && hasLocal {
            logCandidate(.relay, .mirrorSelf, .skipped, reason: .notNeeded)
            trace.noteDiagnostic("relay not minted: a local address is in this dial; relay only if it fails")
        }
        if !includeRelay {
            logCandidate(.public, nil, .skipped, reason: .notNeeded)
            trace.noteDiagnostic(hasOnSubnetLocal
                ? "public probe: not run, an on-subnet local address is in this dial"
                : "public probe: not run, WAN rungs disabled for this dial")
        }
        if includeRelay && hasOnSubnetLocal {
            logCandidate(.public, nil, .skipped, reason: .notNeeded)
            trace.noteDiagnostic("public probe: not run, an on-subnet local address is in this dial")
        }
        if includeRelay && !hasOnSubnetLocal {
            mirrorRead = await readPeerMirror(
                peerKeyHex: peerKeyHex, generation: generation, timing: &trace)
            try Task.checkCancellation()
            guard generation == dialGeneration else { throw CancellationError() }
            if pacedOutDirect != nil {
                logCandidate(.public, nil, .skipped, reason: .handshakeBudget,
                             seconds: pacedOutDirect.map { Double($0.nanosUntilNextToken) / 1_000_000_000 })
                // A public handshake needs the same budget as the refused local one.
                trace.noteDiagnostic("public probe: not run, handshake budget spent")
            } else if let wan = await probePublicAddresses(
                mirrorRead?.rows, plan: localPlan, trace: &trace)
            {
                try Task.checkCancellation()
                guard generation == dialGeneration else { throw CancellationError() }
                // A public handshake is charged just like a LAN handshake. The
                // relay is not limited, so a refusal can still fall back to it.
                let admission = handshakePacer.admit(
                    handshakes: 1, macKey: peerKeyHex)
                trace.noteDiagnostic(admission.traceNote)
                if admission.admitted {
                    candidates.append(wan.candidate)
                    addresses[wan.candidateID] = wan.endpointKey
                    wanAttempt = wan
                    trace.noteDiagnostic(
                        "public address answered a probe: dialling it direct, no relay grant minted")
                    trace.noteDiagnostic("public-address rung \(wan.endpointKey)")
                } else {
                    logCandidate(.public, wan.source, endpoint: wan.endpointKey, .skipped, reason: .handshakeBudget,
                                 seconds: Double(admission.nanosUntilNextToken) / 1_000_000_000)
                    pacedOutDirect = admission
                }
            }
            if wanAttempt != nil && !hasLocal {
                logCandidate(.relay, .mirrorSelf, .skipped, reason: .notNeeded)
            }
        }
        return DialSelection(candidates: candidates, addresses: addresses, hasLocal: hasLocal,
                             wanAttempt: wanAttempt, mirrorRead: mirrorRead, pacedOutDirect: pacedOutDirect)
    }

    private func selectCandidates(
        localPlan: LocalAddressPlan, includeRelay: Bool, peerKeyHex: String,
        generation: UInt64, trace: inout DialTraceRecorder
    ) async throws -> DialSelection {
        var selection = try await selectDirectCandidates(
            localPlan: localPlan, includeRelay: includeRelay, peerKeyHex: peerKeyHex,
            generation: generation, trace: &trace)
        let wanAttempt = selection.wanAttempt
        let hasLocal = selection.hasLocal
        var retryDeadline: UInt64?
        if includeRelay {
            if wanAttempt == nil && !hasLocal {
                switch try await relayForDial(
                    from: selection.mirrorRead, peerKeyHex: peerKeyHex, generation: generation, trace: &trace) {
                case let .candidate(relay):
                    selection.candidates.append(.relay(relay))
                    trace.noteDiagnostic("relay rung \(relay.candidateID)")
                    selection.hasRelayRung = true
                case let .deferred(deadline): retryDeadline = deadline
                case .unavailable: break
                }
            }
        }
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }
        if selection.candidates.isEmpty {
            if let retryDeadline { armRelayRetry(until: retryDeadline) }
            // The direct rung was only waiting for the budget, so that is the
            // wait to report rather than a missing route.
            if let pacedOutDirect = selection.pacedOutDirect {
                throw HandshakePacingError(nanosUntilNextToken: pacedOutDirect.nanosUntilNextToken)
            }
            let relayNote = wanFailureNote ?? "no WAN material"
            logDialFailure(.noCandidates)
            throw ManagementCallError(message: "no dialable candidates (relay: \(relayNote))")
        }

        return selection
    }

    private enum RelayForDial {
        case candidate(FedRelayCandidate)
        case deferred(until: UInt64)
        case unavailable
    }

    private func relayForDial(
        from mirror: PeerMirrorRead?, peerKeyHex: String, generation: UInt64, trace: inout DialTraceRecorder
    ) async throws -> RelayForDial {
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }
        guard let mirror else {
            logCandidate(.relay, .mirrorSelf, .skipped, reason: .unavailable)
            if let deadline = rendezvousBackoff.retryDeadline(
                nowNanos: relayBackoffNowNanos, windowNanos: Self.relayRetryWindowNanos) {
                return .deferred(until: deadline)
            }
            return .unavailable
        }
        let now = relayBackoffNowNanos
        if let deadline = relayBackoff.retryDeadline(nowNanos: now, windowNanos: Self.relayRetryWindowNanos) {
            logCandidate(.relay, .mirrorSelf, .skipped, reason: .suppressed,
                         seconds: relayBackoff.remainingSeconds(at: now, windowNanos: Self.relayRetryWindowNanos))
            trace.noteDiagnostic("relay not minted: retry window active")
            return .deferred(until: deadline)
        }
        do {
            let relay = try await mintRelayCandidate(
                from: mirror, peerKeyHex: peerKeyHex, generation: generation, timing: &trace)
            return relay.map(RelayForDial.candidate) ?? .unavailable
        } catch {
            // Grant failures are recorded by mintRelayCandidate. The app can
            // still report the original direct failure if this was a fallback.
            try Task.checkCancellation()
            guard generation == dialGeneration else { throw CancellationError() }
            if let deadline = relayBackoff.retryDeadline(
                nowNanos: relayBackoffNowNanos, windowNanos: Self.relayRetryWindowNanos) {
                return .deferred(until: deadline)
            }
            return .unavailable
        }
    }

    /// SubcFed asks for the network snapshot before it asks for candidates. Keep
    /// the local probes behind both answers, and never reuse their proof on a
    /// subsequent dial. An observation that finishes late cannot publish a plan.
    private final class DialCyclePlan: Sendable {
        struct Plan: Sendable {
            let local: LocalAddressPlan
            let initialCandidates: [FedPeerCandidate]?
        }

        private struct State {
            var token: UInt64 = 0
            var initial: Plan?
            var prepared: (token: UInt64, plan: Plan)?
        }

        private let state: LockedValue<State>

        init(local: LocalAddressPlan, candidates: [FedPeerCandidate]) {
            state = LockedValue(State(initial: Plan(local: local, initialCandidates: candidates)))
        }

        func begin() -> (UInt64, Plan?)? {
            state.withLock { state in
                guard !Task.isCancelled else { return nil }
                state.token &+= 1
                state.prepared = nil
                defer { state.initial = nil }
                return (state.token, state.initial)
            }
        }

        func record(_ plan: Plan, token: UInt64) -> Bool {
            state.withLock { state in
                guard token == state.token else { return false }
                state.prepared = (token, plan)
                return true
            }
        }

        func take() -> (UInt64, Plan?)? {
            state.withLock { state in
                // A cancelled provider must not consume its successor's plan.
                guard !Task.isCancelled else { return nil }
                defer { state.prepared = nil }
                let plan = state.prepared.flatMap { $0.token == state.token ? $0.plan : nil }
                return (state.token, plan)
            }
        }

        func isCurrent(_ token: UInt64) -> Bool {
            state.withLock { $0.token == token }
        }

        func reconnectToken() -> UInt64? {
            state.withLock { $0.token > 1 ? $0.token : nil }
        }
    }

    private func dialCallbacks(
        candidates: [FedPeerCandidate], peerKey: Data, localPlan: LocalAddressPlan,
        includeRelay: Bool, generation: UInt64
    ) -> DialCallbacks {
        let cycle = DialCyclePlan(local: localPlan, candidates: candidates)
        dialCycle = cycle
        reconnect = ReconnectPath()
        let relayCandidate: SubcFedClient.RelayCandidateProvider = { [weak self] trusted in
            try Task.checkCancellation()
            guard let self, trusted.responderStaticPublicKey == peerKey else { throw CancellationError() }
            // The first cycle has its own app-managed fallback and Diagnostics.
            guard let token = cycle.reconnectToken() else { return nil }
            return try await self.relayForReconnect(peerKey: peerKey, generation: generation, cycle: cycle, token: token)
        }
        return DialCallbacks(
            observedNetwork: { [weak self] in
                guard let self, let (token, initial) = cycle.begin() else { return ObservedNetwork.snapshot() }
                do {
                    let plan: DialCyclePlan.Plan
                    if let initial {
                        plan = initial
                    } else {
                        let local = try await self.prepareLocalAddressPlan(peerKey: peerKey)
                        plan = DialCyclePlan.Plan(local: local, initialCandidates: nil)
                    }
                    let network = await self.transportNetwork(for: plan.local)
                    try Task.checkCancellation()
                    guard cycle.record(plan, token: token) else { return ObservedNetwork.snapshot() }
                    return network
                } catch {
                    return ObservedNetwork.snapshot()
                }
            },
            dialCandidates: { [weak self] trusted in
                try Task.checkCancellation()
                guard let self, trusted.responderStaticPublicKey == peerKey else { throw CancellationError() }
                // The SDK cancels the old provider before starting another dial.
                guard let (token, plan) = cycle.take() else { throw CancellationError() }
                return try await self.candidatesForCycle(
                    plan, includeRelay: includeRelay, peerKey: trusted.responderStaticPublicKey,
                    generation: generation, cycle: cycle, token: token)
            }, relayCandidate: includeRelay ? relayCandidate : nil)
    }

    private func transportNetwork(for plan: LocalAddressPlan) -> FedObservedNetworkSnapshot {
        if let network = dialSeams?.observedNetwork() { return network }
        let meshPeers = plan.addresses.map(\.host)
        let plannedNetworkID = plan.networkID
        // Recheck the interface identity before passing routed-private proofs to
        // the transport. Mesh peers still require an observed mesh interface.
        return ObservedNetwork.snapshot(
            meshPeers: meshPeers,
            verifiedPrivatePeers: plan.verifiedPrivateHosts,
            verifiedForPathIdentity: plannedNetworkID)
    }

    /// Re-select routes on reconnect. If there is no direct route, the SDK needs
    /// a relay in this list; its fallback provider only runs after a direct dial fails.
    private func candidatesForCycle(
        _ plan: DialCyclePlan.Plan?, includeRelay: Bool, peerKey: Data, generation: UInt64,
        cycle: DialCyclePlan, token: UInt64
    ) async throws -> [FedPeerCandidate] {
        try Task.checkCancellation()
        try checkAccount()
        guard generation == dialGeneration, cycle.isCurrent(token) else { throw CancellationError() }
        if let initial = plan?.initialCandidates { return initial }
        let local = plan?.local ?? LocalAddressPlan(
            trace: DialTraceRecorder(), addresses: [],
            observedNetwork: dialSeams?.observedNetwork() ?? ObservedNetwork.snapshot(),
            networkID: dialSeams?.pathIdentity?() ?? ObservedNetwork.pathIdentity(), verifiedPrivateHosts: [])
        var trace = local.trace
        let selection = try await selectCandidates(
            localPlan: local, includeRelay: includeRelay, peerKeyHex: HexEncoding.encode(peerKey),
            generation: generation, trace: &trace)
        try Task.checkCancellation()
        try checkAccount()
        guard generation == dialGeneration, cycle.isCurrent(token) else { throw CancellationError() }
        let candidates = selection.candidates
        if cycle === dialCycle {
            reconnect = ReconnectPath(candidates: candidates, addresses: selection.addresses)
        }
        for case let .relay(relay) in candidates {
            relayBackoff.recordSDKHandoff(candidateID: relay.candidateID, at: relayBackoffNowNanos)
        }
        return candidates
    }

    private func relayForReconnect(
        peerKey: Data, generation: UInt64, cycle: DialCyclePlan, token: UInt64
    ) async throws -> FedPeerCandidate? {
        try Task.checkCancellation()
        try checkAccount()
        guard generation == dialGeneration, cycle.isCurrent(token) else { throw CancellationError() }
        guard relayBackoff.shouldAttempt(nowNanos: relayBackoffNowNanos, windowNanos: Self.relayRetryWindowNanos)
        else { return nil }
        var trace = DialTraceRecorder()
        let peerKeyHex = HexEncoding.encode(peerKey)
        let mirror = await readPeerMirror(peerKeyHex: peerKeyHex, generation: generation, timing: &trace)
        try Task.checkCancellation()
        guard cycle.isCurrent(token) else { throw CancellationError() }
        let relay = try await relayForDial(from: mirror, peerKeyHex: peerKeyHex, generation: generation, trace: &trace)
        try Task.checkCancellation()
        guard generation == dialGeneration, cycle.isCurrent(token) else { throw CancellationError() }
        guard case let .candidate(relay) = relay else { return nil }
        if cycle === dialCycle { reconnect.offerRelay(relay.candidateID) }
        relayBackoff.recordSDKHandoff(candidateID: relay.candidateID, at: relayBackoffNowNanos)
        return .relay(relay)
    }

    /// What a computer is told of this app when a session opens. The version
    /// is there so that a person can see on the computer which build this
    /// phone runs. A computer decides nothing by it.
    static func helloPolicy(info: [String: Any]) throws -> FedHelloPolicy {
        var policy = try FedHelloPolicy()
        if let version = info["CFBundleShortVersionString"] as? String, let build = info["CFBundleVersion"] as? String {
            policy.appVersion = FedAppVersion(version: version, build: build)
        }
        return policy
    }

    /// Hands the candidates to the transport and connects, throwing the
    /// transport's own error.
    private func connectTransport(
        candidates: [FedPeerCandidate],
        peerKey: Data,
        localPlan: LocalAddressPlan,
        includeRelay: Bool,
        generation: UInt64,
        disconnectOnFailure: Bool,
        trace: inout DialTraceRecorder,
        publicSource: ConnectionLog.Source? = nil
    ) async throws -> SubcFedClient {
        try checkAccount()
        // Dev-provisioned trust: verified is asserted locally because the same
        // operator hand-provisions the reciprocal profile on the computer. The QR
        // ceremony replaces this assertion with the real verify flow.
        let profile = try FedPeerProfile(
            peerIdentity: computer.name,
            responderStaticPublicKey: peerKey,
            enrollmentClass: .human,
            isVerified: true,
            candidates: dialSeams == nil ? [] : candidates,
            helloPolicy: Self.helloPolicy(info: Bundle.main.infoDictionary ?? [:]))

        let callbacks = dialCallbacks(
            candidates: candidates, peerKey: peerKey, localPlan: localPlan,
            includeRelay: includeRelay, generation: generation)

        if let connect = dialSeams?.connectWithProgress {
            return try await logTransport(candidates, publicSource: publicSource) {
                try await connect(profile) { state in await self.observe(state) }
            }
        }
        if let connect = dialSeams?.connect {
            return try await logTransport(candidates, publicSource: publicSource) { try await connect(profile, callbacks) }
        }

        // One store for every computer's client; see `PhoneLink.stateStore()`.
        let stateStore = try await link.stateStore()

        if appAttestProvider == nil {
            let log = connectionLog, name = computer.name
            appAttestProvider = PhoneAppAttestProvider(
                computerKey: peerKey,
                pairingProofStored: { [link] target in await link.pairingProofStored(target: target) },
                assertionFailed: { error in log.record(.sessionProof(computer: name, error: error)) })
        }
        let fed = SubcFedClient(
            profile: profile,
            dialPolicy: PhoneDialPolicy.live,
            keyStore: link.stores.keychain.phoneKeys(),
            stateStore: stateStore,
            observedNetwork: callbacks.observedNetwork,
            managementTarget: target,
            dialFactory: FedNetworkDialFactory(),
            appAttestProvider: appAttestProvider,
            dialCandidates: callbacks.dialCandidates,
            relayCandidate: callbacks.relayCandidate,
            pairingPins: link.pairingPins.provider(accountID: RemotePairingScope.accountID(
                account: FedSettings.load(preferences: link.stores.sharedPreferences),
                token: DeviceTokenStore(in: link.stores).load())))

        // Set before the dial, because the library measures nothing without it.
        let log = connectionLog, name = computer.name
        await fed.setConnectTimeHandler { log.record(.connectTime(computer: name, $0)) }

        // Watch the dial's own progress for as long as it runs. The stream
        // yields the current state immediately and every transition after, so
        // this cannot miss a phase that is already in effect.
        let watcher = Task { [weak self] in
            for await state in await fed.states() {
                await self?.observe(state)
            }
        }
        defer {
            watcher.cancel()
            dialStatus = nil
        }

        return try await logTransport(candidates, publicSource: publicSource) {
            do {
                // Covers candidate iteration, the Noise handshake and fed
                // negotiation: everything the SDK owns, measured as one phase
                // because the app cannot see inside it.
                try await trace.time("dial + handshake") { try await fed.connect() }
            } catch {
                watcher.cancel()
                await watcher.value
                if disconnectOnFailure { await fed.disconnect() }
                throw error
            }
            // Consume buffered connection-state updates before choosing the winner.
            // A routed-private candidate followed by a public candidate means the
            // private attempt failed, even when the public connection succeeds quickly.
            watcher.cancel()
            await watcher.value
            return fed
        }
    }

    private func logTransport(
        _ candidates: [FedPeerCandidate], publicSource: ConnectionLog.Source?,
        _ connect: () async throws -> SubcFedClient
    ) async throws -> SubcFedClient {
        guard let id = Self.loggingDialID, let first = candidates.first else { return try await connect() }
        let endpoints = candidateAddresses
        let generation = dialGeneration
        var kind = Self.logKind(first)
        let start = DispatchTime.now()
        var result: ConnectionLog.Cause = .success
        connectionLog.record(.transport(id: id, kind: kind, edge: .start))
        defer {
            connectionLog.record(.transport(id: id, kind: kind, edge: .end,
                                            milliseconds: ConnectionLog.milliseconds(since: start), result: result))
        }
        func decision(_ candidate: FedPeerCandidate, _ decision: ConnectionLog.Decision,
                      reason: ConnectionLog.Cause? = nil) {
            let kind = Self.logKind(candidate)
            let source: ConnectionLog.Source? = switch kind {
            case .lan: .learned
            case .bonjour: .mdns
            case .public: publicSource
            case .relay: .mirrorSelf
            }
            let endpoint: String?
            if case let .relay(relay) = candidate {
                endpoint = relay.relayURL.host.map { Self.endpointDescription(host: $0, port: UInt16(clamping: relay.relayURL.port ?? 443)) }
            } else {
                endpoint = endpoints[candidate.candidateID]
            }
            logCandidate(kind, source, endpoint: endpoint, decision, reason: reason)
        }
        do {
            let fed = try await connect()
            guard generation == dialGeneration else {
                result = .superseded
                return fed
            }
            let ids = Set(candidates.map(\.candidateID))
            let observed = observedCandidates.filter { ids.contains($0.candidateID) }
            let winner = observedWinner ?? observed.last?.candidateID ?? (candidates.count == 1 ? first.candidateID : nil)
            for candidate in candidates {
                let tried = observed.contains { $0.candidateID == candidate.candidateID }
                if candidate.candidateID == winner {
                    kind = Self.logKind(candidate)
                    decision(candidate, .tried)
                    decision(candidate, .won, reason: .success)
                } else if tried {
                    decision(candidate, .tried)
                    decision(candidate, .failed, reason: .failed)
                }
            }
            return fed
        } catch {
            result = generation == dialGeneration ? ConnectionLog.Cause(error) : .superseded
            guard generation == dialGeneration else { throw error }
            let failures: [CandidateFailure] = switch error as? FedFailure {
            case let .allCandidatesFailed(failures)?, let .noEligibleCandidates(failures)?: failures
            default: []
            }
            for candidate in candidates {
                let failure = failures.first { $0.candidateID == candidate.candidateID }
                switch failure?.reason {
                case .rejected(.outsideObservedPrivateSubnet): decision(candidate, .skipped, reason: .noScope)
                case .rejected: decision(candidate, .skipped, reason: .invalid)
                case .timedOut:
                    decision(candidate, .tried)
                    decision(candidate, .failed, reason: .timeout)
                case .transport(.networkUnreachable):
                    decision(candidate, .tried)
                    decision(candidate, .failed, reason: .transportUnreachable)
                case .relayAuthenticationFailed:
                    decision(candidate, .tried)
                    decision(candidate, .failed, reason: .authenticationFailed)
                default:
                    if failure != nil || observedCandidates.contains(where: { $0.candidateID == candidate.candidateID }) {
                        decision(candidate, .tried)
                        decision(candidate, .failed, reason: result)
                    }
                }
            }
            throw error
        }
    }

    private static func logKind(_ candidate: FedPeerCandidate) -> ConnectionLog.Kind {
        switch candidate.candidateClass.connectedRung {
        case .publicDirect: .public
        case .relay: .relay
        case .lanDirect: candidate.candidateID.hasPrefix(discoveredCandidatePrefix) ? .bonjour : .lan
        }
    }

    /// Records a dial that reached nothing and returns the error to surface.
    private func dialFailed(_ error: Error, hadRelay: Bool, generation: UInt64, trace: DialTraceRecorder) -> Error {
        if FedRelayCloseOutcome.classify(error) == .accountDeleted {
            reportAccountDeleted()
            return FedFailure.accountDeleted
        }
        // A phone that was away when the computer ended the pairing hears it on its next connection, in the place of the computer's hello.
        if generation == dialGeneration, Self.saysPhoneIsUnknown(error) { hearGoodbye() }
        logDialFailure(ConnectionLog.Cause(error))
        lastDialTrace = finishTrace(trace, outcome: "failed")
        // A failed dial that included the relay starts the relay backoff
        // window, so polls don't retry it at once. Otherwise every poll mints a
        // fresh single-use grant with a fresh pipe id, and the computer keeps
        // arriving at a pipe this side has already abandoned. Retrying is what
        // sustains the miss.
        if hadRelay, generation == dialGeneration, !Task.isCancelled {
            // A dial the app was frozen through measured the suspension, not
            // the relay: the next dial, made awake, must not wait a window.
            if currentDialSpannedSuspension() {
                connectionLog.record(.backoff(.skipped, stage: .relay, reason: .suspended))
            } else {
                let now = relayBackoffNowNanos
                relayBackoff.recordAttempt(at: now)
                relayBackoff.recordFailure("relay dial failed: \(error.reasonSentence)")
                armRelayRetry(until: now &+ Self.relayRetryWindowNanos)
                connectionLog.record(.backoff(.set, stage: .relay, reason: ConnectionLog.Cause(error)))
            }
        }
        // The raw text is kept in the trace, which the connection screen
        // shows and can copy. What surfaces on a browsing surface is a
        // sentence: the transport's own description is a nested enum dump
        // naming candidate ids and internal stages, and rendering it over
        // the fleet list tells the user nothing they can act on while
        // burying what they came to see.
        let relayNote = hadRelay ? nil : wanFailureNote
        return ManagementCallError(
            message: Self.dialFailureSummary(error, relayNote: relayNote, computerName: computer.name))
    }

    /// Records the route a successful dial took, for the transport bar and the
    /// Connection screen.
    private func recordConnected(
        _ fed: SubcFedClient,
        candidates: [FedPeerCandidate],
        generation: UInt64,
        trace: DialTraceRecorder
    ) async {
        let state = await fed.state
        guard generation == dialGeneration else { return }
        pathOwner = fed
        pathSessionID = nil
        if case let .ready(id) = state, dialCycle?.reconnectToken() == nil { pathSessionID = id }
        // The winner is observed on a separate task, and connect() can return
        // before that task has processed `.ready` — so on a fast dial the winner
        // is still unrecorded here. Iteration is serial, so the candidate of this
        // attempt in flight when the connection succeeded is the one that won,
        // and an attempt holding a single candidate can only have won on that one.
        if observedWinner == nil {
            let ids = Set(candidates.map(\.candidateID))
            observedWinner = observedCandidates.last { ids.contains($0.candidateID) }?.candidateID
                ?? (candidates.count == 1 ? candidates.first?.candidateID : nil)
        }
        relayBackoff.clearSDKHandoff()
        let direct = candidates.filter {
            if case .relay = $0 { return false }
            return true
        }
        if !direct.isEmpty { lastDirectCandidates = direct }
        connectedVia = Self.connectionPath(winner: observedWinner, candidates: candidates)
        connectedAddress = observedWinner.flatMap { candidateAddresses[$0] }
        if !Task.isCancelled, connectedVia == .wanDirect, let connectedAddress {
            addressCache.recordProvenPublicAddress(
                connectedAddress, peerPublicKeyHex: computer.id, at: provenPublicAddressNow)
        }
        lanPathUnavailable = Self.lanUnavailable(
            attempts: observedCandidates, winner: observedWinner)
        lastDialTrace = finishTrace(
            trace, outcome: "connected \(connectedVia?.rawValue ?? "?")")
    }

    /// Renders a dial phase as the one line the transport bar shows.
    ///
    /// Only `awaitingPeer` gets its own text. The other phases are this side's
    /// own work and are over in milliseconds on any healthy path, so narrating
    /// them would flicker without telling the user anything they can act on.
    /// The peer wait is different in kind: it can last seconds, it is bounded by
    /// a deadline the app knows, and it is not this side's doing.
    private func observe(_ state: FedConnectionState) {
        // Only assign when the state HAS a rendering. A phase with no text of
        // its own must leave the current one alone rather than clearing it:
        // clearing would blank the line for a moment and flicker.
        if let text = Self.dialStatusText(for: state, computerName: computer.name) {
            dialStatus = text.isEmpty ? nil : text
        }

        // Which candidates were tried, and HOW FAR EACH GOT. The count separates
        // one expensive candidate from several cheap failures ahead of it — a
        // budget problem versus an ordering one. The stage separates three more:
        // a candidate that never connected implicates the network between the
        // devices, one that connected and failed the handshake implicates trust
        // material, and one that got further implicates the session layer.
        // Without the stage all of those read as "attempted, lost".
        if let candidateID = Self.candidateID(of: state) {
            let stage = Self.stageName(of: state)
            if observedCandidates.last?.candidateID == candidateID {
                if stage.isEmpty == false {
                    observedCandidates[observedCandidates.count - 1].lastStage = stage
                }
            } else {
                observedCandidates.append(DialAttempt(candidateID: candidateID, lastStage: stage))
            }
        }
        // `ready` names the session, not the candidate. Iteration is serial, so
        // the candidate being dialled when ready arrives is the one that won.
        if case .ready = state {
            observedWinner = observedCandidates.last?.candidateID
        }
    }

    /// Whether a local path was tried and lost to a relay winner.
    ///
    /// A candidate never attempted is not a fault: away from the computer, subnet
    /// filtering removes local addresses before the transport sees them.
    static func lanUnavailable(attempts: [DialAttempt], winner: String?) -> Bool {
        guard let winner else { return false }
        return attempts.contains { isLocalCandidateID($0.candidateID) }
            && isLocalCandidateID(winner) == false
    }

    /// The phase a dial state represents, as a short word for the trace.
    ///
    /// Deliberately coarse: this is read on a phone by someone deciding which
    /// layer to look at, so it names the layer rather than reproducing the
    /// transport's internal stage vocabulary.
    static func stageName(of state: FedConnectionState) -> String {
        switch state {
        case let .dialing(_, _, stage):
            return "\(stage)"
        case .authenticating:
            return "handshake"
        case .awaitingPeer:
            return "waiting for peer"
        case .negotiating:
            return "negotiating"
        case .idle, .ready, .reconnectWaiting, .dormant, .disconnected:
            return ""
        }
    }

    /// Closes the rendezvous socket this client's last dial used, so the next
    /// lookup opens and authenticates a new one.
    ///
    /// Closed rather than merely forgotten: a socket this side stops using
    /// stays open on the server until the next socket's hello makes the server
    /// close it, so dropping the reference alone would leave a live socket that
    /// nothing reads.
    private func dropRendezvous() async {
        reusedRendezvous = false
        guard let used = lastRendezvous else { return }
        lastRendezvous = nil
        // Only if it is still the socket held: another computer's client may
        // already have replaced it, and that newer socket must stay open.
        await link.rendezvous.invalidate(used)
    }

    /// Whether the rendezvous service refused the connection because it no
    /// longer speaks any version this app does.
    nonisolated static func saysThisAppIsTooOld(_ error: Error) -> Bool {
        error as? FedWebSocketError == .upgradeRequired
    }

    /// 4003 can say that the token has expired. 4001 says that the account
    /// doesn't accept it any more, because this phone was removed or because the
    /// token was replaced; only the answer to a renewal tells which.
    nonisolated static func shouldRenewAfterRendezvousConnectFailure(_ error: Error) -> Bool {
        let failure = fedCandidateFailure(candidateID: "rendezvous-control", stage: .webSocketUpgrade, error: error)
        return ["relay_close_4003", "relay_close_4001"].contains { failure == .relayAuthenticationFailed(code: $0) }
    }

    /// Whether the computer ended the connection because it doesn't know this
    /// phone any more. One computer's word deletes nothing here, but it is a
    /// reason to ask the account whether the phone is still in it. If it is,
    /// the computer has ended the pairing (`EndedPairings`).
    nonisolated static func saysPhoneIsUnknown(_ state: FedConnectionState) -> Bool {
        switch state {
        case let .disconnected(reason), let .reconnectWaiting(_, reason): saysPhoneIsUnknown(reason)
        default: false
        }
    }

    nonisolated static func saysPhoneIsUnknown(_ error: Error) -> Bool {
        error as? FedFailure == .protocolViolation(byeCode: "fed_tombstoned")
    }

    /// The configuration for this device's rendezvous control socket: the
    /// identity the device proves in its hello, from its device token and
    /// keys, and the pinned account key from `account` that the registry's
    /// signatures must match.
    private static func rendezvousConfiguration(
        account: FedSettings, token: String, claims: WanMaterial.DeviceTokenClaims,
        x25519: Curve25519.KeyAgreement.PrivateKey, ed25519: Curve25519.Signing.PrivateKey,
        deviceApprovals: DeviceApprovalNoticeHandling?, gate: AccountDeletionGate, generation: UUID
    ) throws -> FedRendezvousClient.Configuration {
        let identity = try FedRendezvousIdentity(
            accountId: claims.accountId,
            tokenId: claims.tokenId,
            tokenVersion: claims.tokenVersion,
            deviceToken: token,
            x25519Key: FedNoiseKeyPair(privateKey: x25519.rawRepresentation),
            ed25519PrivateKey: ed25519.rawRepresentation)
        let pin = try RdvAccountSigningKeyPin(
            keyId: account.accountKeyId.trimmingCharacters(in: .whitespaces),
            ed25519PubkeyHex: account.accountSigningPubkeyHex.trimmingCharacters(in: .whitespaces))
        var configuration = FedRendezvousClient.Configuration(
            controlURL: RendezvousService.controlURL,
            identity: identity,
            signingKeyPin: pin)
        // Signed device-approval notices are recorded and presented only with
        // this handling; without it SubcFed leaves them unacknowledged, and the
        // service sends them again on a later connection.
        configuration.deviceApprovals = deviceApprovals
        configuration.onAccountDeleted = { gate.reportDeleted(accountID: claims.accountId, generation: generation) }
        if deviceApprovals != nil {
            let inbox = AccountDeletionNoticeInbox.live
            configuration.accountDeletionNotice = {
                try gate.check(generation)
                try inbox.accept($0)
            }
            let added = AddedComputerInbox.live(), ownDevice = HexEncoding.encode(x25519.publicKey.rawRepresentation)
            configuration.computerAddedNotice = {
                try gate.check(generation)
                try added.accept($0, ownDevice: ownDevice)
            }
        }
        return configuration
    }

    /// Reads every device on this phone's account from the rendezvous
    /// registry. The read goes over the rendezvous control socket that all
    /// paired computers' clients share, and opens that socket if none is held.
    ///
    /// The socket keeps only a registry whose signature matches the pinned
    /// account key. The registry alone does not grant pairing.
    func accountDevices() async throws -> [RdvRegistryRow] {
        let configuration = try await Self.accountRendezvousConfiguration(account: account, link: link)
        let rendezvous = try await ensureRendezvous(
            configuration: configuration, deadline: FedStageDeadlineRunner(clock: SystemFedMonotonicClock()))
        return await rendezvous.currentMirror()
    }

    /// Reads every device on this phone's account over `link`'s rendezvous
    /// socket, with no paired computer: pairing a phone's first computer
    /// checks the scanned code's key against this list before any computer
    /// is saved.
    static func accountDevices(account: FedSettings, link: PhoneLink) async throws -> [RdvRegistryRow] {
        let rendezvous = try await pairingRendezvous(account: account, link: link)
        return await rendezvous.currentMirror()
    }

    /// The account's signed rendezvous connection, without a paired peer.
    static func pairingRendezvous(
        account: FedSettings, link: PhoneLink, connect: Bool = true, scope: RemotePairingScope? = nil
    ) async throws -> FedRendezvousClient {
        let gate = link.deletionGate
        let generation = try gate.activeGeneration()
        let configuration = try await accountRendezvousConfiguration(account: account, link: link)
        if let scope, (scope.accountID != configuration.identity.accountId || scope.phoneKey != configuration.identity.x25519Key.publicKey) {
            throw FedRemotePairingError.invalidTarget
        }
        // Receipt presence only needs the configured identity, not a live socket.
        guard connect else { return FedRendezvousClient(configuration: configuration) }
        let deadline = FedStageDeadlineRunner(clock: SystemFedMonotonicClock())
        let (rendezvous, _) = try await link.rendezvous.socket {
            try gate.check(generation)
            return try await openRendezvous(configuration: configuration, deadline: deadline)
        }
        return rendezvous
    }

    /// The rendezvous configuration for this phone's stored device token and
    /// keys.
    private static func accountRendezvousConfiguration(account: FedSettings, link: PhoneLink) async throws
        -> FedRendezvousClient.Configuration
    {
        let gate = link.deletionGate
        let generation = try gate.activeGeneration()
        guard let token = DeviceTokenStore(in: link.stores).load() else {
            throw ManagementCallError(message: ConnectionWords.notSignedIn)
        }
        let claims = try WanMaterial.claims(fromDeviceToken: token)
        let x25519 = try await DeviceKeys.x25519PrivateKey(in: link.stores.keychain)
        return try rendezvousConfiguration(
            account: account, token: token, claims: claims,
            x25519: x25519, ed25519: try await DeviceKeys.ed25519PrivateKey(in: link.stores.keychain),
            deviceApprovals: await DeviceApprovalNotices.handling(
                link: link, localPublicKey: x25519.publicKey.rawRepresentation), gate: gate, generation: generation)
    }

    /// The rendezvous control socket, connecting one only if there is not
    /// already a live one.
    ///
    /// Reuse is the point: after the first connect, a dial pays only the
    /// candidate lookup and the relay open, both of which run on the
    /// already-authenticated socket. Everything expensive — the TLS handshake,
    /// the WebSocket upgrade, the challenge exchange, both signature proofs and
    /// the snapshot barrier — happens during the hello, once.
    private func ensureRendezvous(
        configuration: FedRendezvousClient.Configuration,
        deadline: FedStageDeadlineRunner
    ) async throws -> FedRendezvousClient {
        let log = connectionLog
        let id = Self.loggingDialID
        let gate = link.deletionGate
        guard let accountGeneration else { throw FedFailure.accountDeleted }
        try gate.check(accountGeneration)
        // Reuse, a single open for concurrent callers, and closing a socket
        // before replacing it are `SharedSocket`'s rules, shared with every
        // other computer's client.
        let (socket, reused) = try await link.rendezvous.socket {
            try gate.check(accountGeneration)
            if let id { log.record(.mirror(id: id, socket: .new, state: .opening)) }
            return try await Self.openRendezvous(configuration: configuration, deadline: deadline, log: log, dialID: id)
        }
        reusedRendezvous = reused
        lastRendezvous = socket
        return socket
    }

    /// Opens a rendezvous control socket.
    private static func openRendezvous(
        configuration: FedRendezvousClient.Configuration,
        deadline: FedStageDeadlineRunner,
        log: ConnectionLog? = nil, dialID: UInt64? = nil
    ) async throws -> FedRendezvousClient {
        let client = FedRendezvousClient(configuration: configuration)
        do {
            // Above the SDK's own 25s transport deadline on purpose: its
            // typed URLError names the cause, whereas this bound can only
            // report that time ran out. Let the SDK win the race.
            try await deadline.run(stage: .webSocketUpgrade, duration: .seconds(40)) {
                try await client.connect()
            }
        } catch {
            // A suspended app can wake with an expired bearer. Classify the
            // SDK error before the presentation wrapper discards its type;
            // renewal has its own single-flight and retry floor.
            if Self.saysThisAppIsTooOld(error) { await AppTooOld.shared.rendezvousRefusedThisVersion() }
            if Self.shouldRenewAfterRendezvousConnectFailure(error) {
                Task.detached { await DeviceTokenRenewal.shared.trigger(force: true) }
            }
            // The client's lifecycle state names the exact stalled phase
            // (connecting / awaitingHelloChallenge / awaitingBarrier /
            // failed), which a bare timeout hides.
            let phase = await client.state
            if let dialID {
                let state: ConnectionLog.SocketState = switch phase {
                case .disconnected: .disconnected
                case .connecting: .opening
                case .awaitingHelloChallenge: .awaitingHelloChallenge
                case .awaitingBarrier: .awaitingBarrier
                case .ready: .ready
                case .resyncing: .resyncing
                case .lockout: .lockout
                case .accountDeleted: .accountDeleted
                case .failed: .failed
                }
                log?.record(.mirror(id: dialID, socket: .new, state: state, result: ConnectionLog.Cause(error)))
            }
            if phase == .accountDeleted { throw FedFailure.accountDeleted }
            throw ManagementCallError(
                message: "rendezvous connect failed: \(Self.shortStageText(error)) in phase \(phase)")
        }
        return client
    }

    /// Whether a held control socket can still carry a relay open.
    ///
    /// Exhaustive on purpose: a new lifecycle state must be classified here
    /// rather than falling into a default that keeps reusing a socket the server
    /// has already closed.
    static func isRendezvousUsable(_ state: FedRendezvousState) -> Bool {
        switch state {
        case .ready:
            return true
        // Resyncing is re-establishing itself and cannot carry a relay open
        // until it finishes, so it is not reusable either — sending one into a
        // socket being replaced loses it silently.
        case .disconnected, .connecting, .awaitingHelloChallenge, .awaitingBarrier,
             .resyncing, .lockout, .accountDeleted, .failed:
            return false
        }
    }

    /// Folds the candidates the transport reported into the timed phases.
    ///
    /// The two halves are gathered separately — phases inline, candidates from
    /// the transport's own progress stream — so they are joined here, at the one
    /// point where the attempt is over and both are complete.
    private func finishTrace(_ recorder: DialTraceRecorder, outcome: String) -> DialTrace {
        var recorder = recorder
        for attempt in observedCandidates {
            recorder.noteAttempt(candidateID: attempt.candidateID, stage: attempt.lastStage)
        }
        if let observedWinner { recorder.noteWinner(candidateID: observedWinner) }
        return recorder.finish(outcome: outcome)
    }

    /// The candidate a dial state refers to, when it refers to one.
    static func candidateID(of state: FedConnectionState) -> String? {
        switch state {
        case let .dialing(_, candidateID, _),
             let .authenticating(_, candidateID, _),
             let .negotiating(_, candidateID):
            return candidateID
        case let .awaitingPeer(_, candidateID, _, _):
            return candidateID
        case .idle, .ready, .reconnectWaiting, .dormant, .disconnected:
            return nil
        }
    }

    /// The bar text for a dial phase, or nil when the phase has nothing of its
    /// own to say. An empty string means "clear it" — the dial is over.
    static func dialStatusText(for state: FedConnectionState, computerName: String? = nil) -> String? {
        switch state {
        case .awaitingPeer:
            // Names who is being waited on, because the honest answer is "not
            // this app". Deliberately free of failure words: this is a healthy
            // wait, and it is the phase during which retrying destroys the
            // pending meeting rather than helping.
            return ConnectionWords.waiting(computerName)
        case .ready, .disconnected, .idle, .dormant:
            return ""
        default:
            return nil
        }
    }

    /// Adds the likely cause for dial failures whose transport-level text names
    /// a symptom that has several very different explanations. The Noise
    /// responder closes without sending a byte when the initiator's static key
    /// is not a known peer, so an unprovisioned key is indistinguishable from a
    /// dead port at the transport layer — and on iOS a blocked local-network
    /// permission looks the same again.
    /// One sentence naming what failed and what the user can do about it.
    ///
    /// The transport describes a failed dial as a nested enum listing every
    /// candidate with its stage and reason. That text is the right thing to keep
    /// — it is what localises a fault — but it is the wrong thing to render on a
    /// surface someone is trying to read: it fills the screen, names internal
    /// types, and offers no action. The full text stays in the connection
    /// screen's timing report, which is copyable.
    ///
    /// The recognised cases each name a REMEDY. Anything unrecognised falls back
    /// to a plain statement rather than a guess, because a wrong explanation is
    /// worse than none — it sends the reader somewhere there is nothing to find.
    /// What an error SAYS, rather than what it is made of.
    ///
    /// Errors reaching here have already been given human wording by whoever
    /// raised them — the transport writes sentences, and a refusal from the
    /// rendezvous service arrives as its own explanation. Printing the value
    /// instead wraps that wording in the field names of a type, which is noise
    /// to every reader and hides the part that was written for them.
    static func reasonSentence(_ error: Error) -> String {
        // A transport failure writes sentences through its description rather
        // than through LocalizedError, so it is asked first; everything else
        // goes through the shared rule.
        if let failure = error as? FedFailure { return String(describing: failure) }
        return error.reasonSentence
    }

    /// The sentence for a call refused because a module on the user's computer
    /// was not yet able to answer, or nil to keep the refusal's own wording.
    ///
    /// The host names why in a closed hint on `fed_target_unavailable`. Only the
    /// states that pass on their own get their own sentence: a module still
    /// starting, one being restarted, or a computer that is being brought back
    /// from a backup. Unavailable and timed-out modules are otherwise
    /// what the existing "cannot reach" wording already describes, so they keep
    /// it rather than gain a second phrasing of the same fact.
    static func hostRefusalSentence(_ hint: FedHostRefusalHint, computerName: String? = nil) -> String? {
        switch hint.hostRefusal {
        case .moduleWarming:
            return ConnectionWords.startingUp(computerName)
        case .moduleReloading:
            return ConnectionWords.restartingService(computerName)
        case .targetUnavailable:
            return hint.hostReason == .restoring ? ConnectionWords.comingBack(computerName) : nil
        case .moduleTimeout:
            return nil
        }
    }

    /// A refused call re-worded for the reader, when the computer said why.
    ///
    /// Only the wording changes. The code travels unchanged and the refusal
    /// stays retryable, because the hint exists to choose what the reader is
    /// told and must not steer retry or settlement: a call carrying it was proven
    /// not to have run, exactly as one without it.
    static func hostRefusalError(_ error: Error, computerName: String? = nil) -> ManagementCallError? {
        guard case let FedFailure.moduleError(code, _, hint?, detail) = error,
              let sentence = hostRefusalSentence(hint, computerName: computerName)
        else { return nil }
        return ManagementCallError(message: sentence, isPermanent: false, code: code, detail: detail,
                                   computerIsComingBack: hint.hostReason == .restoring)
    }

    static func dialFailureSummary(_ error: Error, relayNote: String?, computerName: String? = nil) -> String {
        let base = remedy(for: error, computerName: computerName) ?? ConnectionWords.notReached(computerName)
        guard let relayNote, relayNote.isEmpty == false else { return base }
        // Named only when the relay rung was never built: otherwise an off-WiFi
        // failure reads as a purely local problem.
        return ConnectionWords.relayMissing(base, reason: relayNote)
    }

    /// The remedy for a dial failure, matched on the failure VALUE.
    ///
    /// Matching on rendered text instead would couple these remedies to wording
    /// this app does not own: when the transport gained human-readable
    /// descriptions, the words this used to search for stopped appearing and two
    /// of its branches silently stopped firing while still reading as live. A
    /// switch over the cases cannot rot that way — a new case is a compiler
    /// error rather than a remedy that quietly never matches.
    ///
    /// Returns nil when no case names an action, because a wrong explanation is
    /// worse than none: it sends the reader somewhere there is nothing to find.
    static func remedy(for error: Error, computerName: String? = nil) -> String? {
        // Checked first: the dial never left the device, so the computer is not
        // unreachable and nothing the reader does will help; the next poll will.
        if error.unwrappingUndispatched is HandshakePacingError {
            return HandshakePacingError.readerMessage
        }
        guard let failure = error as? FedFailure else { return nil }
        switch failure {
        case let .noEligibleCandidates(failures):
            return remedyForCandidates(failures, computerName: computerName)
        case .relayAuthenticationFailed:
            return ConnectionWords.notReachedByRelay(computerName)
        case .responderKeyMismatch, .accountKeyMismatch:
            return ConnectionWords.anotherKey(computerName)
        case .noiseAuthenticationFailed:
            return ConnectionWords.keyRefused(computerName)
        case .notDialOwner:
            return ConnectionWords.computerOpens(computerName)
        case .noCommonVersion(older: .us):
            return ConnectionWords.appTooOld(computerName)
        case .noCommonVersion(older: .them):
            return ConnectionWords.computerTooOld(computerName)
        case .noCommonVersion(older: .unknown):
            return ConnectionWords.oneTooOld(computerName)
        case .protocolViolation:
            // Two of these codes are AUTHORITY terminals rather than protocol
            // faults, and one of them means this device's access was revoked —
            // where reconnecting can never succeed and the only remedy is to
            // re-enroll. The transport already renders each code's subject
            // correctly, so its sentence is used verbatim: restating it here
            // would duplicate wording this app does not own, and the generic
            // fallback below would describe a network problem with the paired
            // computer and send the reader to retry something that cannot work.
            //
            // `description`, not `localizedDescription`: the latter is Foundation's
            // generic wrapper for an Error and renders "the operation couldn't be
            // completed" with a case number, discarding the sentence entirely.
            return failure.description
        case .storeLossReenrollmentRequired,
             .storeCorrupt, .storeUnavailable, .storeMigrationFailed, .storeLocked,
             .reservationFailed, .persistenceFailed:
            // Faults in THIS device's own stored state, raised while the client is
            // being built — which is on the dial path, so they arrive at the same
            // place a dial failure does. The generic fallback would name the computer,
            // sending the reader to check a network and a machine that are both
            // fine while the damaged file sits here. The transport's sentence
            // already says local, so it is used rather than restated.
            return failure.description
        default:
            return nil
        }
    }

    /// The remedy for a ladder that exhausted its candidates.
    ///
    /// The individual candidate failures carry the actionable part: a LAN rung
    /// refused for being off-subnet means the computer is elsewhere, while one that
    /// died during carrier connect on this network usually means Local Network
    /// permission.
    private static func remedyForCandidates(_ failures: [CandidateFailure], computerName: String?) -> String? {
        for failure in failures {
            switch failure.reason {
            case .transport(.eof):
                return ConnectionWords.closedUnanswered(computerName)
            case .rejected(.outsideObservedPrivateSubnet):
                return ConnectionWords.notOnThisNetwork(computerName)
            case .timedOut(.carrierConnect), .transport(.networkUnreachable):
                return ConnectionWords.localNetworkOff(computerName)
            case .relayAuthenticationFailed:
                return ConnectionWords.notReachedByRelay(computerName)
            case .timedOut:
                return ConnectionWords.timedOut(computerName)
            default:
                continue
            }
        }
        return nil
    }

    /// Backoff for the rendezvous construction, which every screen's refresh
    /// would otherwise retry. Two distinct harms come from retrying a failed
    /// WAN dial immediately:
    ///
    /// - The rendezvous server holds a slot for each connection that reached it
    ///   but never finished authenticating, and reclaims them only periodically.
    ///   A tight retry loop on a slow network exhausts those slots and earns
    ///   real rate-limit rejections, so the retries become the problem.
    /// - Each attempt mints a single-use relay grant, and a new grant means a
    ///   new relay pipe. The peer may still be waiting on the previous pipe, so
    ///   retrying abandons the meeting point that was about to work.
    ///
    /// Hence one attempt per window, with the recorded failure text still
    /// rendering in between. A deliberate teardown resets the window, since a
    /// changed network or peer is what makes a fresh attempt worthwhile.
    private static let relayRetryWindowNanos: UInt64 = 30_000_000_000

    /// What the rendezvous mirror said about the computer on this dial, read before
    /// anything is minted.
    ///
    /// Reading the mirror and minting a relay grant are separate steps because
    /// the grant is not free: it sends the computer to wait at a relay pipe until the
    /// grant expires, so it is minted only after the computer's public addresses have
    /// had their chance to connect directly.
    private struct PeerMirrorRead {
        let rows: [RdvCandidate]
        /// The rendezvous connection, device keys and account claims that asking
        /// for a relay grant needs, kept from the read so the grant goes over the
        /// same connection. Nil when a test stands in for the rendezvous service.
        let grantMaterial: RelayGrantMaterial?
    }

    private struct RelayGrantMaterial {
        let rendezvous: FedRendezvousClient
        let claims: WanMaterial.DeviceTokenClaims
        let x25519: Curve25519.KeyAgreement.PrivateKey
        let deadline: FedStageDeadlineRunner
    }

    /// Where this dial reads the mirror from.
    private enum MirrorSource {
        case rendezvous(deviceToken: String)
        case standIn(@Sendable () async throws -> [RdvCandidate]?)
    }

    /// Reads the computer's rows from the rendezvous mirror, records what it publishes
    /// for the Connection screen, and keeps its LAN addresses for the next dial.
    /// Mints nothing. Only a failed control open can defer another open.
    private func readPeerMirror(
        peerKeyHex: String,
        generation: UInt64,
        timing: inout DialTraceRecorder
    ) async -> PeerMirrorRead? {
        let id = Self.loggingDialID
        guard generation == dialGeneration, !Task.isCancelled else { return nil }
        let source: MirrorSource
        if let standIn = dialSeams?.mirrorCandidates {
            source = .standIn(standIn)
        } else {
            // When the relay can't be attempted, record why. Otherwise a failed
            // dial away from Wi-Fi reads as a plain LAN rejection, with no sign
            // that the relay was never tried.
            guard account.hasSigningKeyPin else {
                if let id { connectionLog.record(.mirror(id: id, result: .invalid)) }
                rendezvousBackoff.recordFailure("no account signing-key pin provisioned")
                return nil
            }
            guard let token = DeviceTokenStore(in: link.stores).load() else {
                if let id { connectionLog.record(.mirror(id: id, result: .notEnrolled)) }
                rendezvousBackoff.recordFailure("no device token — enroll first")
                return nil
            }
            source = .rendezvous(deviceToken: token)
        }
        let now = relayBackoffNowNanos
        let mayOpen = rendezvousBackoff.shouldAttempt(nowNanos: now, windowNanos: Self.relayRetryWindowNanos)
        let queried: [RdvCandidate]?
        let grantMaterial: RelayGrantMaterial?
        do {
            switch source {
            case let .standIn(read):
                guard mayOpen else {
                    logMirrorSuppression(at: now)
                    return nil
                }
                queried = try await read()
                grantMaterial = nil
            case let .rendezvous(token):
                guard let read = try await readMirrorOverRendezvous(
                    deviceToken: token, peerKeyHex: peerKeyHex, mayOpen: mayOpen,
                    generation: generation, timing: &timing) else { return nil }
                queried = read.rows
                grantMaterial = read.material
            }
        } catch {
            let cause = ConnectionLog.Cause(error)
            if let id { connectionLog.record(.mirror(id: id, result: cause)) }
            if generation == dialGeneration, !Task.isCancelled, !(error is CancellationError) {
                if case .standIn = source {
                    rendezvousBackoff.recordAttempt(at: relayBackoffNowNanos)
                }
                rendezvousBackoff.recordFailure(Self.reasonSentence(error))
                if rendezvousBackoff.lastAttemptNanos != 0 {
                    connectionLog.record(.backoff(.set, stage: .rendezvous, reason: cause))
                }
                absenceEvidence.account = .unreachable
                publishAbsence()
            }
            return nil
        }
        guard generation == dialGeneration, !Task.isCancelled else { return nil }
        if rendezvousBackoff.recordedFailure != nil, rendezvousBackoff.lastAttemptNanos != 0 {
            connectionLog.record(.backoff(.cleared, stage: .rendezvous, reason: .success))
        }
        rendezvousBackoff.reset()
        if queried != nil {
            AccountListedComputers.add(computer.id, defaults: settings)
            absenceEvidence.account = .listsIt
        } else {
            absenceEvidence.account = AccountListedComputers.contains(computer.id, defaults: settings) ? .lostIt : .unknown
        }
        publishAbsence()
        let mirror = queried ?? []
        if let id {
            var counts = ConnectionLog.MirrorCounts()
            for row in mirror {
                switch row.kind {
                case .lan: counts.lan += 1
                case .publicAddress: counts.public += 1
                case .relay: counts.relay += 1
                }
                switch row.provenance {
                case .observed: counts.observed += 1
                case .selfReported: counts.selfReported += 1
                }
            }
            connectionLog.record(.mirror(id: id, counts: counts, result: queried == nil ? .noMirrorRow : .success))
        }
        // What the computer publishes about itself, recorded verbatim.
        //
        // The rendezvous registry holds a peer's current addresses under its
        // key, each with an expiry, which is what would let this device follow
        // the computer when its address changes. Recorded rather than inferred:
        // whether a given peer publishes direct addresses or only a relay marker
        // is a fact about what arrives on the wire, and reading it here is the
        // only way to know.
        publishedCandidates = mirror.map {
            PublishedCandidate(
                kind: $0.kind.rawValue,
                provenance: $0.provenance.rawValue,
                address: $0.addr,
                expiresAtMs: UInt64($0.expiresAtMs) ?? 0)
        }
        // Kept for the NEXT dial, whose learned-address race can use them if the
        // computer moved. Without recording this already-fetched set, the client can
        // keep dialling a stale cached address while the current one exists only
        // in memory.
        //
        // LAN ROWS ONLY. This cache feeds the learned rung, which treats every
        // entry as a local address; a public address stored here would become a
        // "learned LAN" candidate on every network. Public rows are handled by
        // `probePublicAddresses`, which decides on a TCP answer measured on the
        // current path rather than on how the service learned the address.
        //
        // SELF-REPORTED ONLY. An observed row is the address the service saw a
        // connection arrive from, which for a computer behind a home router is the
        // router's WAN side, never a LAN address.
        let lanAddresses = mirror
            .filter { $0.kind == .lan && $0.provenance == .selfReported }
            .compactMap(\.addr)
        // Only a change is news for the share sheet's directory. Announcing
        // every read made its listener read again after each dial, and while
        // that read could dial, each dial announced the next one.
        if addressCache.store(addresses: lanAddresses, peerPublicKeyHex: peerKeyHex) { shareFactsChange.yield() }
        timing.noteDiagnostic("learned \(lanAddresses.count) lan addresses")
        // RECORDED, NEVER REQUIRED. Whether relay is available is the rendezvous
        // service's to answer, and it answers by granting or refusing with a
        // reason. This client used to refuse here instead, on the absence of a
        // marker in the mirror — declining to ask the only party that knows, and
        // then reporting a cause it had guessed.
        //
        // That absence is not even evidence: the marker is minted once, when the
        // device enrolls, and stored as a candidate row like an address. Candidate
        // rows expire, and nothing refreshes this one — the computer cannot, since its
        // advertisement carries no relay field at all. So the marker goes missing
        // a day after enrolling while relay itself keeps working, which is exactly
        // the shape of a fault that returns days after each re-enrollment appears
        // to fix it.
        //
        // The kinds present still reach the trace, because what the mirror holds
        // is worth seeing when a dial fails. It just no longer decides anything.
        let markerKinds = Set(mirror.map(\.kind.rawValue)).sorted().joined(separator: "+")
        timing.noteDiagnostic(markerKinds.isEmpty ? "mirror empty" : "mirror kinds \(markerKinds)")
        return PeerMirrorRead(rows: mirror, grantMaterial: grantMaterial)
    }

    /// Connects the rendezvous control WS (device-token bearer + dual PoP), or
    /// reuses the held one, and looks the computer up in its mirror.
    private func readMirrorOverRendezvous(
        deviceToken token: String,
        peerKeyHex: String,
        mayOpen: Bool,
        generation: UInt64,
        timing: inout DialTraceRecorder
    ) async throws -> (rows: [RdvCandidate]?, material: RelayGrantMaterial)? {
        // A different computer's client may have opened a usable socket since
        // this client's failed open. Reading from it does not spend another open.
        let held: FedRendezvousClient?
        if mayOpen {
            held = nil
        } else {
            guard let socket = await link.rendezvous.heldSocketIfUsable() else {
                logMirrorSuppression(at: relayBackoffNowNanos)
                timing.noteDiagnostic("rendezvous not opened: retry window active")
                return nil
            }
            held = socket
        }
        let claims = try WanMaterial.claims(fromDeviceToken: token)

        let keychain = link.stores.keychain
        let (x25519, ed25519) = try await timing.time("device keys") {
            (try await DeviceKeys.x25519PrivateKey(in: keychain), try await DeviceKeys.ed25519PrivateKey(in: keychain))
        }
        guard let accountGeneration else { throw FedFailure.accountDeleted }
        let configuration = try Self.rendezvousConfiguration(
            account: account, token: token, claims: claims, x25519: x25519, ed25519: ed25519,
            deviceApprovals: await DeviceApprovalNotices.handling(
                link: link, localPublicKey: x25519.publicKey.rawRepresentation),
            gate: link.deletionGate, generation: accountGeneration)

        // Every rendezvous stage is deadline-bounded and leaves a breadcrumb:
        // an unbounded await (a grant that never arrives) would otherwise hang
        // the whole poll silently — no error, no data, nothing in the computer's
        // logs — which is undebuggable from either end.
        let deadline = FedStageDeadlineRunner(clock: SystemFedMonotonicClock())
        // Timed with explicit bounds rather than the closure form: the closure
        // would have to carry actor-isolated state across a task boundary, and
        // the phase is a single call either way.
        let rendezvousStart = DispatchTime.now().uptimeNanoseconds
        let rdv: FedRendezvousClient
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }
        if let held {
            rdv = held
            reusedRendezvous = true
            lastRendezvous = held
        } else {
            do {
                rdv = try await ensureRendezvous(configuration: configuration, deadline: deadline)
            } catch {
                if generation == dialGeneration, !Task.isCancelled, !(error is CancellationError) {
                    rendezvousBackoff.recordAttempt(at: relayBackoffNowNanos)
                }
                timing.record(
                    "rendezvous connect",
                    nanoseconds: DispatchTime.now().uptimeNanoseconds &- rendezvousStart,
                    failure: Self.shortStageText(error))
                throw error
            }
        }
        timing.record(
            reusedRendezvous ? "rendezvous (reused socket)" : "rendezvous connect (new socket)",
            nanoseconds: DispatchTime.now().uptimeNanoseconds &- rendezvousStart)
        if let id = Self.loggingDialID {
            connectionLog.record(.mirror(id: id, socket: reusedRendezvous ? .reused : .new, state: .ready))
        }
        // How many times the control socket re-established itself mid-session.
        //
        // A resync repeats the entire hello handshake, and the loop that drives
        // it has no delay between attempts — so a condition that keeps
        // reappearing costs a full handshake each time. Whether that ever
        // happens in practice is unknown, and a counter carried in the trace is
        // what would show it: it separates a real cost from a theoretical one.
        timing.note("resyncs", value: await rdv.resyncCount)
        timing.noteDiagnostic("rdv ready")

        let peerHex = peerKeyHex.lowercased()
        let mirrorStart = DispatchTime.now().uptimeNanoseconds
        // nil and [] mean DIFFERENT things and the coalesce below must not hide it:
        // nil is "no row for this peer in the snapshot" (an identity or delivery
        // question), [] is "the row is here and publishes nothing" (a publication
        // question). They are answered by different people, and collapsing them is
        // what makes a report unactionable.
        let queried = await rdv.candidates(forPubkey: peerHex)
        let rowPresent = await rdv.deviceRow(forPubkey: peerHex) != nil
        let mirror = queried ?? []
        timing.record(
            "candidate mirror",
            nanoseconds: DispatchTime.now().uptimeNanoseconds &- mirrorStart)
        // The KEY is named, not just the count. A mirror read answers a question about
        // one specific peer, and a count alone cannot say whether an empty answer means
        // that peer publishes nothing or that the wrong peer was asked — two faults in
        // different components, indistinguishable in the message the reader sends on.
        // HEAD AND TAIL, never a prefix alone. A key that was truncated or padded
        // shares its opening characters with the real one, so a prefix would render
        // the wrong key and the right key identically — and querying the wrong key
        // returns an empty mirror, which is the exact symptom being diagnosed.
        let keyLabel = "\(peerHex.prefix(8))\u{2026}\(peerHex.suffix(4))"
        // The account this device PRESENTS, taken from the token it just authenticated
        // with rather than from anything configured. Registry storage is addressed by
        // account, so two devices reading different accounts see different worlds while
        // every check on each side passes — and a configured value can agree with the
        // peer while the presented one does not.
        timing.noteDiagnostic("acct \(claims.accountId.suffix(6))")
        // WHOLE-MIRROR SIZE and whether this socket was reused, because the queried
        // key's count alone cannot say which side to look at. A fresh socket holding
        // a full mirror that lacks only this peer is a question for whoever served
        // the snapshot; a reused socket holding an empty mirror is a question about
        // this client, since a held session retains its mirror by design and can
        // answer a lookup from a snapshot taken under earlier conditions.
        let rows = await rdv.currentMirror().count
        timing.noteDiagnostic("\(reusedRendezvous ? "reused" : "fresh") socket, mirror holds \(rows) rows")
        timing.noteDiagnostic(
            "mirror(\(keyLabel)) \(rowPresent ? "row present" : "NO ROW"), \(mirror.count) candidates")
        if mirror.isEmpty == false {
            // The kinds present, so a row that exists but lacks a relay marker is
            // visibly different from a row that is absent entirely.
            let kinds = Set(mirror.map(\.kind.rawValue)).sorted().joined(separator: "+")
            timing.noteDiagnostic("kinds \(kinds)")
        }
        return (
            queried,
            RelayGrantMaterial(rendezvous: rdv, claims: claims, x25519: x25519, deadline: deadline))
    }

    private func logMirrorSuppression(at now: UInt64) {
        guard let id = Self.loggingDialID else { return }
        connectionLog.record(.mirror(id: id, result: .suppressed, suppressionSeconds:
            rendezvousBackoff.remainingSeconds(at: now, windowNanos: Self.relayRetryWindowNanos)))
    }

    private var relayBackoffNowNanos: UInt64 {
        dialSeams?.relayBackoffNowNanos?() ?? DispatchTime.now().uptimeNanoseconds
    }

    /// Mints and assembles a fresh relay candidate only after the direct routes
    /// are unavailable or have failed. The grant sends the computer to a relay pipe.
    private func mintRelayCandidate(
        from read: PeerMirrorRead,
        peerKeyHex: String,
        generation: UInt64,
        timing: inout DialTraceRecorder
    ) async throws -> FedRelayCandidate? {
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }
        let id = Self.loggingDialID
        let start = DispatchTime.now()
        let awake = startAwakeWatch()
        var result: ConnectionLog.Cause = .cancelled
        var grantFailure: ConnectionLog.Cause?
        if let id { connectionLog.record(.relay(id: id, edge: .start)) }
        defer {
            awake.stop()
            if let id {
                connectionLog.record(.relay(id: id, edge: .end,
                                            milliseconds: ConnectionLog.milliseconds(since: start), result: result))
            }
        }
        let candidate: FedRelayCandidate?
        do {
            if let standIn = dialSeams?.mintRelayGrant {
                candidate = try await standIn()
            } else if let material = read.grantMaterial {
                candidate = try await mintRelayGrant(material, peerKeyHex: peerKeyHex, timing: &timing) {
                    grantFailure = $0
                }
            } else {
                candidate = nil
            }
        } catch {
            result = grantFailure ?? ConnectionLog.Cause(error)
            if generation == dialGeneration, !Task.isCancelled, !(error is CancellationError) {
                // A grant request the app was frozen through failed on frozen
                // time, not on the rendezvous service.
                if awake.spannedSuspension {
                    connectionLog.record(.backoff(.skipped, stage: .relay, reason: .suspended))
                } else {
                    relayBackoff.recordAttempt(at: relayBackoffNowNanos)
                    relayBackoff.recordFailure(Self.reasonSentence(error))
                    connectionLog.record(.backoff(.set, stage: .relay, reason: result))
                }
            }
            throw error
        }
        try Task.checkCancellation()
        guard generation == dialGeneration else { throw CancellationError() }
        // The relay half is built, so any recorded failure is obsolete. Clearing
        // it here is what lets a session that connects and then drops reconnect
        // immediately instead of waiting out a window that throttles failures,
        // not successes.
        result = candidate == nil ? .noGrant : .success
        if candidate != nil {
            if relayBackoff.recordedFailure != nil {
                connectionLog.record(.backoff(.cleared, stage: .relay, reason: .success))
            }
            relayBackoff.recordSuccess()
        } else {
            logCandidate(.relay, .mirrorSelf, .skipped, reason: .noGrant)
        }
        return candidate
    }

    /// Establishes the relay grant on the rendezvous connection that read the
    /// mirror. Of the two peers, the one with the lexicographically lower public
    /// key opens the relay pipe and the other redeems it; for the home computer this
    /// phone is the opener, and `establishRelayGrant` handles both roles. Grants
    /// are single-use with a short redemption TTL, so one is minted fresh for
    /// each dial and never cached.
    private func mintRelayGrant(
        _ material: RelayGrantMaterial,
        peerKeyHex: String,
        timing: inout DialTraceRecorder,
        recordFailure: (ConnectionLog.Cause) -> Void
    ) async throws -> FedRelayCandidate {
        let rdv = material.rendezvous
        let claims = material.claims
        let deadline = material.deadline
        guard let responderKey = HexEncoding.decode(peerKeyHex.lowercased()) else {
            throw ManagementCallError(message: "peer key hex is invalid")
        }
        let ladder = FedDialLadder(rungTimeout: .seconds(8), clock: SystemFedMonotonicClock())
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let localKey = material.x25519.publicKey.rawRepresentation
        timing.noteDiagnostic(FedDialLadder.relayInitiatesOpen(localPublicKey: localKey, responderPublicKey: responderKey)
            ? "opener branch" : "redeem branch")
        let grant: RdvRelayGrant
        do {
            grant = try await timing.time("relay grant") {
                try await deadline.run(stage: .relayAuthentication, duration: .seconds(15)) {
                    try await ladder.establishRelayGrant(
                        client: rdv,
                        responderPublicKey: responderKey,
                        localPublicKey: localKey,
                        nonce: WanMaterial.mintNonceHex(),
                        nowMs: nowMs)
                }
            }
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            // The rendezvous service answers a refused relay open only to the
            // side that asked, so the peer waiting at the other end of the pipe
            // sees nothing at all. That makes the refusal code the one piece of
            // evidence distinguishing "we were turned away" from "nobody ever
            // arrived" — report it verbatim rather than folding it into a
            // timeout.
            let refusal = await rdv.lastRefusal
            if refusal?.code == "device_token_expired" { recordFailure(.tokenExpired) }
            else if refusal != nil { recordFailure(.refused) }
            else { recordFailure(ConnectionLog.Cause(error)) }
            if refusal?.code == "device_token_expired" {
                // Detached: renewal makes two network calls, and this dial is
                // already failing, so it shouldn't hold the client while they run.
                Task { await DeviceTokenRenewal.shared.trigger(force: true) }
            }
            let refusalNote = refusal.map { " refusal=\($0.code) of=\($0.ofType): \($0.message)" } ?? " no refusal received"
            throw ManagementCallError(
                message: "relay grant failed: \(shortStage(error))\(refusalNote)")
        }
        timing.noteDiagnostic("grant \(grant.side.rawValue) redeemed")

        guard let relayURL = URL(string: grant.relayURL) else {
            throw ManagementCallError(message: "relay grant carried an invalid relay URL")
        }
        // The pipe token travels as its base64url WIRE TEXT: the carrier turns
        // these bytes back into a string for the Authorization bearer and
        // hashes them for the relay PoP context. Decoding it here produced a
        // garbage bearer and a wrong pipe_token_hash — relay_authentication_failed.
        let pipeToken = Data(grant.pipeToken.utf8)
        guard !pipeToken.isEmpty else {
            throw ManagementCallError(message: "relay grant carried an empty pipe token")
        }
        guard let signingKey = HexEncoding.decode(account.accountSigningPubkeyHex) else {
            throw ManagementCallError(message: "account signing key is not valid hex")
        }
        return try FedRelayCandidate(
            candidateID: "\(Self.relayCandidateIDPrefix)\(grant.pipeID)",
            relayURL: relayURL,
            pipeToken: pipeToken,
            accountID: claims.accountId,
            pipeID: grant.pipeID,
            side: grant.side,
            tokenVersion: UInt64(claims.tokenVersion) ?? 0,
            accountSigningPublicKey: signingKey,
            accountKeyID: account.accountKeyId,
            // Wait for the computer until the grant itself expires, rather than for a
            // local duration. The computer receives its copy of this grant through a
            // later fan-out than the phone does, so only an absolute instant
            // makes both sides stop waiting together; a local window leaves them
            // offset and able to miss each other however generous it is.
            peerBarrierTimeout: grant.barrierTimeout(
                nowMs: UInt64(Date().timeIntervalSince1970 * 1000)))
    }

    /// A public address that answered its probe on this path, ready to dial.
    private struct WANDirectAttempt {
        let candidate: FedPeerCandidate
        let candidateID: String
        let endpoint: (host: String, port: UInt16)
        let source: ConnectionLog.Source

        var endpointKey: String { PeerAddressSelection.endpointKey(endpoint) }
    }

    /// Why the transport refuses a public address, in the transport's words.
    struct PublicCandidateRefusal: Error, Equatable {
        let reason: String
    }

    /// The transport candidate that carries a probed public address, or why
    /// the transport refuses it. The one place a WAN address becomes a SubcFed
    /// candidate.
    ///
    /// Checked with the transport's own public-address rules before anything
    /// is probed, because SubcFed runs the same `FedPublicCandidateHygiene`
    /// check again before it dials. It accepts a plain dotted-quad IPv4 address
    /// or an IPv6 literal, and only if the address is reachable from the open
    /// internet. It refuses hostnames, shorthand IPv4 forms, private ranges
    /// (10/8, 172.16/12, 192.168/16), carrier-grade NAT (100.64/10), loopback,
    /// link-local, documentation and multicast ranges, and IPv6 forms that
    /// embed one of those. A refused address is never probed or handed over,
    /// so it cannot cost a probe or end a dial having tried nothing.
    static func transportCandidate(
        forPublicAddress endpoint: (host: String, port: UInt16),
        candidateID: String
    ) -> Result<FedPeerCandidate, PublicCandidateRefusal> {
        // The hygiene check refuses any public address for a peer that isn't
        // verified (its key not confirmed by pairing). The transport makes that
        // check from the profile `buildClient` hands it, which always marks the
        // computer verified, so this pre-check passes the same value to reach the
        // same verdict.
        if let rejection = FedPublicCandidateHygiene.classify(host: endpoint.host, peerVerified: true) {
            return .failure(PublicCandidateRefusal(reason: rejection.rawValue))
        }
        guard let candidate = try? FedPublicDirectCandidate(
            candidateID: candidateID, host: endpoint.host, port: endpoint.port)
        else {
            return .failure(PublicCandidateRefusal(reason: "invalid endpoint"))
        }
        return .success(.publicDirect(candidate))
    }

    /// On the current path, races the computer's self-reported public addresses
    /// and the last public endpoint where it authenticated.
    ///
    /// An answer proves only that something accepted a TCP connection: a router
    /// forwarding the port to another machine answers too. Only the Noise
    /// handshake proves the computer, so this never calls an address reachable, and a
    /// failed handshake is remembered in `wanHandshakeFailures`.
    ///
    /// Observed public rows are never probed. For a computer behind NAT the observed
    /// address is the router's WAN side with no forward to the computer.
    ///
    /// Every dial leaves one trace line per public address, with the probe's
    /// outcome and duration: whether a concurrent race is worth its cost is
    /// judged from those numbers across dials.
    private func probePublicAddresses(
        _ mirrorRows: [RdvCandidate]?,
        plan: LocalAddressPlan,
        trace: inout DialTraceRecorder
    ) async -> WANDirectAttempt? {
        let rows = mirrorRows ?? []
        let observedPublic = rows.filter {
            $0.kind == .publicAddress && $0.provenance == .observed
        }
        if observedPublic.isEmpty == false {
            for row in observedPublic {
                logCandidate(.public, .mirrorObserved, endpoint: row.addr, .skipped, reason: .observedOnly)
            }
            trace.noteDiagnostic("public probe: \(observedPublic.count) observed row(s) never dialled")
        }
        var addresses: [(address: String, source: ConnectionLog.Source)] = rows
            .filter { $0.kind == .publicAddress && $0.provenance == .selfReported }
            .compactMap(\.addr)
            .map { ($0, .mirrorSelf) }
        if let remembered = addressCache.provenPublicAddress(peerPublicKeyHex: computer.id, now: provenPublicAddressNow) {
            addresses.append((remembered, .remembered))
        }
        guard addresses.isEmpty == false else {
            logCandidate(.public, .mirrorSelf, .skipped, reason: mirrorRows == nil ? .unavailable : .noCandidates)
            trace.noteDiagnostic(mirrorRows == nil
                ? "public probe: not run, peer mirror unavailable"
                : "public probe: no self-reported public address")
            return nil
        }

        let now = handshakeFailureNowNanos
        var seen = Set<String>()
        var probeable: [WANDirectAttempt] = []
        for (entry, source) in addresses {
            guard let endpoint = PeerAddressSelection.splitHostPort(entry) else {
                logCandidate(.public, source, endpoint: entry, .skipped, reason: .invalid)
                trace.noteDiagnostic("public probe \(entry): skipped, not host:port")
                continue
            }
            let key = PeerAddressSelection.endpointKey(endpoint)
            guard seen.insert(key).inserted else {
                logCandidate(.public, source, endpoint: key, .skipped, reason: .duplicates)
                continue
            }
            let candidateID = "\(Self.wanCandidatePrefix)\(probeable.count)"
            switch Self.transportCandidate(forPublicAddress: endpoint, candidateID: candidateID) {
            case let .failure(refusal):
                logCandidate(.public, source, endpoint: key, .skipped, reason: .invalid)
                trace.noteDiagnostic(
                    "public probe \(key): skipped, transport refuses it (\(refusal.reason))")
            case let .success(candidate):
                if wanHandshakeFailures.hasRecentFailure(key, on: plan.networkID, nowNanos: now) {
                    let remaining = wanHandshakeFailures.remainingSeconds(key, on: plan.networkID, nowNanos: now)
                    logCandidate(.public, source, endpoint: key, .skipped, reason: .suppressed, seconds: remaining)
                    trace.noteDiagnostic(
                        "public probe \(key): skipped, its handshake failed on this network "
                            + "in the last \(NetworkScopedHandshakeFailures.lifetimeNanos / 60_000_000_000) min")
                    continue
                }
                probeable.append(WANDirectAttempt(
                    candidate: candidate, candidateID: candidateID, endpoint: endpoint, source: source))
            }
        }
        guard probeable.isEmpty == false else { return nil }

        // Like the races for local addresses, the probe only opens and closes a
        // TCP connection, without sending anything. The computer's listener limits
        // Noise handshakes, not connections, so the probe costs nothing there
        // and isn't charged to `handshakePacer`. The handshake that follows a
        // winning probe is charged by the caller, in `buildClient`.
        let race: DialSeams.AddressRace
        if let scripted = dialSeams?.firstToAnswer {
            race = scripted
        } else {
            race = { addresses in
                await FastestAddress.firstToAnswer(
                    among: addresses, within: PeerAddressSelection.publicProbeDeadline)
            }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        for attempt in probeable {
            logCandidate(.public, attempt.source, endpoint: attempt.endpointKey, .tried)
        }
        let fastest = await race(probeable.map(\.endpoint))
        let elapsed = DispatchTime.now().uptimeNanoseconds &- start
        trace.record("public address probe", nanoseconds: elapsed)

        let winner = fastest.flatMap { answer in
            probeable.first { $0.endpointKey == PeerAddressSelection.endpointKey(answer) }
        }
        for attempt in probeable {
            if let winner, attempt.endpointKey == winner.endpointKey {
                logCandidate(.public, attempt.source, endpoint: attempt.endpointKey, .won, reason: .probeAnswered)
                trace.noteDiagnostic(
                    "public probe \(attempt.endpointKey): answered in \(elapsed / 1_000_000) ms")
            } else if let winner {
                logCandidate(.public, attempt.source, endpoint: attempt.endpointKey, .failed, reason: .notSelected)
                trace.noteDiagnostic(
                    "public probe \(attempt.endpointKey): no answer before \(winner.endpointKey)")
            } else {
                logCandidate(.public, attempt.source, endpoint: attempt.endpointKey, .failed, reason: .probeFailed)
                trace.noteDiagnostic(
                    "public probe \(attempt.endpointKey): no answer within "
                        + "\(PeerAddressSelection.publicProbeDeadlineMilliseconds) ms")
            }
        }
        return winner
    }

    private func failedCandidateIDs(_ error: Error) -> Set<String> {
        switch error as? FedFailure {
        case let .allCandidatesFailed(failures)?, let .noEligibleCandidates(failures)?:
            return Set(failures.map(\.candidateID))
        default:
            return Set(observedCandidates.map(\.candidateID))
        }
    }

    /// TCP answers permit an attempt, not a reusable proof of the paired computer.
    /// The transport tries candidates one at a time. Moving to another candidate
    /// means the earlier address failed: suppress it, rather than treating the
    /// later connection's success as authentication of that earlier address.
    private func recordRoutedPrivateOutcomes(
        error: Error?,
        candidates: [FedPeerCandidate],
        plan: LocalAddressPlan,
        generation: UInt64,
        trace: inout DialTraceRecorder
    ) {
        guard generation == dialGeneration, !Task.isCancelled else { return }
        let ids = Set(candidates.map(\.candidateID))
        let winner = error == nil
            ? (observedWinner ?? observedCandidates.last { ids.contains($0.candidateID) }?.candidateID
                ?? (candidates.count == 1 ? candidates.first?.candidateID : nil))
            : nil
        let failed = error.map(failedCandidateIDs)
            ?? Set(observedCandidates.map(\.candidateID).filter { $0 != winner })
        for address in plan.addresses where address.isRoutedPrivate && ids.contains(address.candidateID) {
            let key = PeerAddressSelection.endpointKey(address.endpoint)
            if address.candidateID == winner {
                routedPrivateReachability.record([address.endpoint], on: plan.networkID)
                trace.noteDiagnostic("routed-private \(key): authenticated the paired computer on this network")
            } else if failed.contains(address.candidateID) {
                routedPrivateHandshakeFailures.record(
                    key, on: plan.networkID, nowNanos: handshakeFailureNowNanos)
                connectionLog.record(.backoff(.set, stage: .lan, reason: error.map(ConnectionLog.Cause.init) ?? .failed))
                trace.noteDiagnostic(
                    "routed-private \(key): handshake failed; later dials on this network skip it for 5 minutes")
            }
        }
    }

    /// Remembers that a WAN-direct dial failed after its address answered the
    /// probe, so later dials on this path go straight to the relay.
    ///
    /// Skipped for a dial a teardown orphaned: its failure says nothing about
    /// the address, and the teardown has already cleared this memory.
    private func recordWANDirectFailure(
        _ attempt: WANDirectAttempt?,
        error: Error,
        networkID: String,
        generation: UInt64,
        trace: inout DialTraceRecorder
    ) {
        guard let attempt, generation == dialGeneration, !Task.isCancelled else { return }
        wanHandshakeFailures.record(
            attempt.endpointKey, on: networkID, nowNanos: handshakeFailureNowNanos)
        connectionLog.record(.backoff(.set, stage: .public, reason: ConnectionLog.Cause(error)))
        // A candidate failure invalidates the saved address. A failure in the
        // local profile or state store says nothing about the endpoint itself.
        if Self.publicDialCanFallBackToRelay(error) {
            addressCache.forgetProvenPublicAddress(peerPublicKeyHex: computer.id, matching: attempt.endpointKey)
        }
        trace.noteDiagnostic(
            "direct over WAN to \(attempt.endpointKey) failed after it answered a probe; "
                + "later dials on this network use the relay")
    }

    /// Whether a failed local/public dial ended without the computer being reached in
    /// a way the relay could still fix: every direct candidate failed, the
    /// transport refused to try, or the local connect limit expired.
    ///
    /// The second matters as much as the first. The transport suppresses a
    /// public candidate that timed out or failed authentication until the
    /// observed-network digest changes, and on cellular there are no private
    /// subnets to change it, so a later dial can be refused with nothing tried
    /// even though this dial's probe just answered.
    ///
    /// Failures about the profile itself (a store needing re-enrollment, a
    /// cancelled dial) are not here: the relay would fail them the same way.
    static func publicDialCanFallBackToRelay(_ error: Error) -> Bool {
        switch error as? FedFailure {
        case .noEligibleCandidates?, .allCandidatesFailed?:
            return true
        default:
            return false
        }
    }

    /// Compact stage-error text: deadline timeouts render as the stage name
    /// instead of a full enum dump.
    private func shortStage(_ error: Error) -> String {
        Self.shortStageText(error)
    }

    /// Renders a stage error compactly, without needing an instance.
    ///
    /// The instance method above forwards here so both callers produce identical
    /// text; this spelling exists because the rendezvous connect runs inside a
    /// detached task, which cannot reach actor-isolated members.
    static func shortStageText(_ error: Error) -> String {
        if let deadline = error as? FedDeadlineError, case let .timedOut(stage) = deadline {
            return "timed out at \(stage)"
        }
        return String(describing: error)
    }

    /// Whether a candidate id names a rung dialled directly rather than through
    /// the relay.
    static func isLocalCandidateID(_ candidateID: String) -> Bool {
        candidateID.hasPrefix(learnedCandidatePrefix)
            || candidateID.hasPrefix(discoveredCandidatePrefix)
    }

    static func hostIsOnObservedSubnet(_ host: String) -> Bool {
        hostIsOnObservedSubnet(host, observedNetwork: ObservedNetwork.snapshot())
    }

    /// Applies the same subnet evidence used by candidate selection and transport
    /// hygiene. A false result removes the local rung and permits relay construction,
    /// so learned and discovered addresses must pass through this one decision.
    static func hostIsOnObservedSubnet(
        _ host: String,
        observedNetwork: FedObservedNetworkSnapshot
    ) -> Bool {
        // Mesh peers occupy separate /32s. Membership in that mesh is the observed
        // routing evidence that makes the peer directly reachable.
        if ObservedNetwork.isMeshAddress(host), observedNetwork.holdsCGNATInterface {
            return true
        }
        guard let hostAddress = IPv4Address(host.trimmingCharacters(in: .whitespaces)) else {
            return false
        }
        let hostValue = UInt32(bigEndian: hostAddress.rawValue.withUnsafeBytes { $0.load(as: UInt32.self) })
        for subnet in observedNetwork.subnets {
            guard let network = subnet.network, subnet.prefixLength > 0 else { continue }
            let networkValue = UInt32(bigEndian: network.rawValue.withUnsafeBytes { $0.load(as: UInt32.self) })
            let mask: UInt32 = subnet.prefixLength >= 32
                ? .max
                : ~((1 << (32 - UInt32(subnet.prefixLength))) - 1)
            if (hostValue & mask) == (networkValue & mask) { return true }
        }
        return false
    }

    /// Tears down the session after the network path changed, starting every
    /// computer's handshake budget afresh.
    ///
    /// Only a network change resets the budget; a settings or credential
    /// teardown does not. The computer counts handshakes per source address, and a new
    /// network almost always means a new one that the computer has never charged, so
    /// the first connection there must not wait for a count run up elsewhere. A
    /// teardown on the same network keeps the same address, and resetting there
    /// would let this device exceed a limit the computer is still applying.
    ///
    /// The reset can overshoot when the address survives the change (a mesh VPN
    /// address, or a return to the previous network within a couple of minutes):
    /// the computer may then silently drop up to 12 handshakes before the budget here
    /// runs out again. That is bounded per change, and only the system reporting
    /// a new network path triggers a reset, never a retry.
    func networkPathDidChange() async {
        handshakePacer.reset()
        await disconnect(initiator: .path, cause: .pathChanged)
    }

    /// A canceled dial can still be releasing an SDK client that uses the
    /// old store. Account deletion must wait for that cleanup before reset.
    func disconnectForAccountDeletion() async {
        let dialing = connectTask?.task
        await disconnect()
        _ = await dialing?.result
    }

    /// Tears down the session so the next call redials (used when the user
    /// edits the dev connection settings).
    func disconnect(initiator: ConnectionLog.Initiator = .settings,
                    cause: ConnectionLog.Cause = .settingsChanged) async {
        connectionLog.record(.teardown(computer: computer.name, initiator: initiator, cause: cause))
        if let key = try? peerPublicKey() { authorizationGate.disconnect(computerKey: key) }
        authorizationSessionWatcher?.cancel()
        authorizationSessionWatcher = nil
        // All state is reset before any suspension. A dial finishing while this
        // method waits on the closes below must already see itself as orphaned,
        // or it installs its session and undoes the teardown; and a fresh dial
        // that completes during those waits must not have its route cleared.
        dialGeneration &+= 1
        connectTask?.task.cancel()
        connectTask = nil
        let held = client
        client = nil
        endLiveSession(cause: cause)
        // The rendezvous socket is shared with every other computer's client,
        // so it isn't closed here: whoever owns the link closes it once
        // (`PhoneLink.dropRendezvous()`).
        lastRendezvous = nil
        connectedVia = nil
        connectedAddress = nil
        dialCycle = nil
        candidateAddresses = [:]
        // A deliberate teardown (settings change, network hop) is a new
        // context: the next construction may attempt rendezvous immediately.
        routedPrivateReachability.reset()
        if routedPrivateHandshakeFailures.hasEntries {
            connectionLog.record(.backoff(.cleared, stage: .lan, reason: cause))
        }
        if wanHandshakeFailures.hasEntries {
            connectionLog.record(.backoff(.cleared, stage: .public, reason: cause))
        }
        routedPrivateHandshakeFailures.reset()
        wanHandshakeFailures.reset()
        if rendezvousBackoff.recordedFailure != nil {
            connectionLog.record(.backoff(.cleared, stage: .rendezvous, reason: cause))
        }
        if relayBackoff.recordedFailure != nil {
            connectionLog.record(.backoff(.cleared, stage: .relay, reason: cause))
        }
        rendezvousBackoff.reset()
        relayBackoff.reset()
        wakeRelayRetry()
        lastDialPaced = false
        await held?.disconnect()
    }

    private func endFromSDKLoss() {
        if liveSession != nil {
            connectionLog.record(.teardown(computer: computer.name, initiator: .sdkLoss, cause: .sdkClosed))
        }
        endLiveSession(cause: .sdkClosed)
    }
}

// MARK: Consent key sessions

extension FedManagementClient: ConfigConsentSessions {
    func liveSessionSerial() async -> UInt64? { liveSession }

    /// How many sessions this client has installed, for tests: a session
    /// built without a connection ends as soon as it is installed, so a test
    /// can't read its number from `liveSessionSerial`.
    var installedSessionsForTesting: UInt64 { installedSessions }

    /// Marks the installed session ended, once.
    fileprivate func endLiveSession(cause: ConnectionLog.Cause) {
        catalogWatcher?.cancel()
        catalogWatcher = nil
        ownProofCheckTask?.cancel()
        ownProofCheckTask = nil
        if reachabilityState == .ready || reachabilityState == .answered { publishReachability(.closed) }
        guard liveSession != nil else { return }
        liveSession = nil
        liveDialID = nil
        connectionLog.record(.session(computer: computer.name, .closed, cause: cause))
        sessionEnd.yield()
    }
}

// MARK: Voice messages

// The `VoiceMediaTransport` conformance and its plain forwarding calls are in
// FedManagementClient+VoiceMedia.swift. The two framed-upload calls stay here
// because they use this client's private connection state.
extension FedManagementClient {
    /// colliculus's declared limit for one framed `media.upload_append`,
    /// read from the live catalog, so a reconnect that changed it is honoured.
    func voiceAppendPayloadLimit() async throws -> Int {
        let client = try await ensureClient(waitForRelay: false)
        let operation = try await lookupOperation(
            FedOperation.mediaUploadAppend.rawValue, target: FedManagementTarget(moduleID: VoiceWire.mediaModule), on: client)
        guard let limit = operation.payload?.maxBytes, limit > 0 else {
            throw UndispatchedCallError(ManagementCallError(message: "Framed voice uploads are unavailable."))
        }
        return limit
    }

    /// One framed append: the head carries only `{upload_id, offset}` and the
    /// recording's bytes travel as the raw payload, through the same
    /// raw-payload call photo uploads use (`uploadCall`).
    func voiceAppend(params: [String: any Sendable], payload: Data) async throws -> Data {
        let method = FedOperation.mediaUploadAppend.rawValue
        let fields = try Self.wireParams(params, harness: harness, sessionID: sessionID,
                                         callerDirectory: callerDirectory, method: method)
        let client = try await ensureClient(caller: .send, waitForRelay: false)
        let target = try self.target(for: method)
        let operation = try await lookupOperation(method, target: target, on: client)
        guard !operation.confirm else { throw UndispatchedCallError(OperatorAuthorizationError.required) }
        try Task.checkCancellation()
        let source = moduleSource(answering: target)
        do {
            let body = try await FollowedChange.run { allowed in
                try await client.callManagement(target: target, method: method, params: fields, payload: payload, preSendCheck: allowed)
            }
            let reply = try Self.decodeReply(body: body, method: method)
            recordSuccessfulCall(on: client)
            return reply
        } catch {
            recordFailedCall(on: client)
            throw source.attributing(error)
        }
    }
}
