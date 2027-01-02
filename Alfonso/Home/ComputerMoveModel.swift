import Foundation
import Observation
import SubcFed

/// One Fonso's move to another of the person's computers: whether it can be offered, the computers to choose from, the
/// start, and the move it follows to its end.
///
/// Every call about a move goes to the computer the Fonso leaves, also once another computer holds it. While the Setup
/// tab is in front, that computer is asked for the move every two seconds; nothing is read when it isn't. From the
/// handover on, the other computer is asked as well, only for whether it's stuck taking the Fonso over.
@MainActor @Observable final class ComputerMoveModel {
    enum Listing: Equatable {
        case reading
        case read([ComputerMoveTarget])
        case failed(code: String?)
    }

    /// One computer in the choice.
    struct Tile: Equatable {
        let member: String
        let name: String
        let line: String
        let canTake: Bool
        /// What has to be said above the button when it's picked, the connection first.
        let warnings: [String]
    }

    /// The move that is followed, and the computer it leaves, which is asked about it.
    private struct Followed {
        let cutID: String
        let source: ComputerMoveFleet.Computer
        var target: String?
        var startedStep: String?
        var record: ComputerMoveRecord?
        var isOpen: Bool { record?.isOpen ?? true }
    }

    let agentID: String
    private(set) var name: String
    /// Whether the computer offers everything a move needs and has said which moves it holds.
    private(set) var offered = false
    private(set) var listing = Listing.reading
    private(set) var isStarting = false
    private(set) var isStopping = false
    /// Why the last start didn't move the Fonso, for the choice.
    private(set) var startNotice: String?

    private var fleet = ComputerMoveFleet()
    private var followed: Followed?
    private var stopCameTooLate = false
    private var stopFailure: ComputerMoveFailure?
    private var fork: ComputerMoveCard.Fork?

    /// Asks the app's Fonso list to keep checking where the Fonso lives, which it otherwise doesn't with one computer.
    @ObservationIgnored var checkPlace: (@MainActor () -> Void)?
    @ObservationIgnored private let starts: ComputerMoveStarts
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeKey: () -> String
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var forkRead: Task<Void, Never>?
    /// The last stop that has no answer, sent again by the next press so that it isn't asked twice.
    @ObservationIgnored private var stopKey: String?
    /// Counts what changed the followed move, so a read that was asked before is dropped.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var listReads = 0
    /// Look for a move although the last one has ended.
    @ObservationIgnored private var looksAgain = false

    static let readsEvery: Duration = .seconds(2)
    private static let asksAgainAfter: Duration = .seconds(10)

    init(agentID: String, name: String, starts: ComputerMoveStarts? = nil, now: @escaping () -> Date = { .now },
         makeKey: @escaping () -> String = { UUID().uuidString.lowercased() },
         pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.agentID = agentID
        self.name = name
        self.starts = starts ?? ComputerMoveStarts()
        self.now = now
        self.makeKey = makeKey
        self.pause = pause
    }

    deinit {
        loop?.cancel()
        forkRead?.cancel()
    }

    // MARK: What the page shows

    var shownName: String { VisibleCodes.display(name) }

    /// The computer the Fonso lives on, for its row. Nil when no computer is known to hold it.
    var computerName: String? {
        guard let followed else { return fleet.home.map(Self.shownName) }
        let peer = ComputerMoveCard.shown(followed.record?.peerName)
        if case .done? = card, let peer { return peer }
        // This phone may not be paired with the computer that holds it now.
        return fleet.home.map(Self.shownName) ?? (transfer(of: followed) == .handed ? peer : Self.shownName(followed.source))
    }

    /// Whether "Move to another computer…" stands on the page.
    var canChoose: Bool {
        guard offered, fleet.home?.isConnected == true, fleet.leaving == nil else { return false }
        guard let followed else { return true }
        // Once it has moved, its new computer is asked when the page opens again.
        return followed.record?.step == "aborted"
    }

    /// Whether a move is under way, by this phone's own reads or the Fonso list.
    var isMoving: Bool { followed?.isOpen == true || followed == nil && offered && fleet.leaving != nil }

    var card: ComputerMoveCard? { card(name: shownName) }

    /// The card with `name` for the Fonso's name.
    func card(name: String) -> ComputerMoveCard? {
        guard let followed else {
            guard let leaving = fleet.leaving, offered else { return nil }
            // Under way, but not read yet.
            return .moving(title: ComputerMoveWords.moving(to: ComputerMoveCard.shown(leaving.computer)),
                           alert: nil, steps: [], action: nil, note: nil)
        }
        return ComputerMoveCard(.init(
            name: name, source: Self.shownName(followed.source), target: followed.target,
            startedStep: followed.startedStep, record: followed.record, transfer: transfer(of: followed), fork: fork,
            targetIsAway: followed.record?.peer.map { isAway($0) } ?? false,
            sourceIsConnected: isConnected(followed.source), stopCameTooLate: stopCameTooLate, stopFailure: stopFailure))
    }

    private static func shownName(_ computer: ComputerMoveFleet.Computer) -> String {
        ComputerMoveCard.shown(computer.name) ?? HiringWords.unnamedComputer
    }

    private func isConnected(_ computer: ComputerMoveFleet.Computer) -> Bool {
        fleet.computer(of: computer.client)?.isConnected != false
    }

    private func isAway(_ member: String) -> Bool {
        if case .notConnected = fleet.reach(member) { return true }
        return false
    }

    private func transfer(of followed: Followed) -> ComputerMoveCard.Transfer {
        // The computer may have told its member id only after the move began.
        let source = followed.source.member ?? fleet.computer(of: followed.source.client)?.member
        return .init(confirmed: fleet.confirmedMember, source: source, target: followed.record?.peer)
    }

    // MARK: What changes around it

    func update(name: String, fleet next: ComputerMoveFleet) {
        if self.name != name { self.name = name }
        guard !fleet.isSame(as: next) else { return }
        let before = fleet
        fleet = next
        let left = next.leaving != nil && before.leaving == nil
        if let followed {
            // Another move can begin while the end of the last one still shows.
            if !followed.isOpen, left {
                looksAgain = true
                restart()
            }
            return
        }
        let sameHome = before.home.flatMap { old in next.home.map { ($0.client as AnyObject) === (old.client as AnyObject) } } ?? false
        if !sameHome {
            if offered { offered = false }
            listing = .reading
        }
        let connected = next.home?.isConnected == true && before.home?.isConnected != true
        if !sameHome || connected || left { restart() }
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if !visible {
            // An ending shows until the page goes. A move under way is found where it was left.
            if followed?.isOpen == false { follow(nil) }
            if stopFailure != nil { stopFailure = nil }
        }
        restart()
    }

    // MARK: Reading

    private func restart() {
        loop?.cancel()
        loop = nil
        endForkRead()
        guard isVisible else { return }
        let pause = pause
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.step(), !Task.isCancelled else { return }
                do { try await pause(wait) } catch { return }
            }
        }
    }

    /// One read of what is due. Returns when the next one is, or nil when nothing is until something changes.
    private func step() async -> Duration? {
        if let followed {
            guard followed.isOpen else {
                guard looksAgain else { return nil }
                looksAgain = false
                return await find()
            }
            readFork(of: followed)
            if isConnected(followed.source) { await readMove() }
            if let now = self.followed { return now.isOpen ? Self.readsEvery : nil }
        }
        return await find()
    }

    /// Asks the Fonso's computer what it offers and which moves it holds.
    private func find() async -> Duration? {
        guard let home = fleet.home, home.isConnected == true else { return nil }
        let client = home.client
        let offers = await client.offersComputerMoves()
        guard !Task.isCancelled, isHome(client) else { return nil }
        guard offers else {
            if offered { offered = false }
            return nil
        }
        let list: ComputerMoveList
        do { list = try await client.computerMoves() } catch {
            guard !Task.isCancelled, isHome(client) else { return nil }
            if error.managementCode == "caller_forbidden" || Self.isNotOffered(error) {
                if offered { offered = false }
                return nil
            }
            return Self.asksAgainAfter
        }
        guard !Task.isCancelled, isHome(client) else { return nil }
        if !offered { offered = true }
        guard followed?.isOpen != true else { return Self.readsEvery }
        let earlier = starts[agentID]
        if let earlier, earlier.computer == client.computerID,
           case .found(let move) = list.started(agentID: agentID, target: earlier.target, key: earlier.key) {
            starts[agentID] = nil
            follow(.init(cutID: move.cutId, source: home, target: nil, startedStep: nil, record: move))
        } else if let move = list.leaving(agentID) {
            follow(.init(cutID: move.cutId, source: home, target: nil, startedStep: nil, record: move))
        }
        if followed?.isOpen == true { return Self.readsEvery }
        // The start may still wait for the person to verify it's them.
        guard let earlier, starts[agentID] != nil, !isStarting else { return nil }
        return now().timeIntervalSince(earlier.sentAt) > ComputerMoveWire.verificationLimit ? nil : Self.asksAgainAfter
    }

    private static func isNotOffered(_ error: any Error) -> Bool {
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure { return true }
        return false
    }

    private func isHome(_ client: any ManagementClient) -> Bool {
        fleet.home.map { ($0.client as AnyObject) === (client as AnyObject) } ?? false
    }

    private func readMove() async {
        guard let move = followed else { return }
        let before = changes
        do {
            let record = try await move.source.client.computerMove(cutID: move.cutID)
            guard !Task.isCancelled, before == changes else { return }
            take(record)
        } catch {
            guard !Task.isCancelled, before == changes, error.managementCode == "unknown_move" else { return }
            follow(nil)
        }
    }

    /// Asks the computer the Fonso goes to whether it is stuck. That runs beside the read of the move, so a slow answer
    /// there delays nothing. Whatever else it says is left alone, and no answer changes nothing.
    private func readFork(of move: Followed) {
        guard forkRead == nil, transfer(of: move) == .handed, let peer = move.record?.peer,
              case .connected = fleet.reach(peer), let target = fleet.computers.first(where: { $0.member == peer })?.client else { return }
        forkRead = Task { [weak self] in
            var answer: ComputerMoveRecord?
            if await target.isOperationAvailable(FedOperation.agentMoveStatus.rawValue) {
                answer = try? await target.computerMove(cutID: move.cutID)
            }
            guard !Task.isCancelled, let self else { return }
            forkRead = nil
            guard let answer, answer.cutId == move.cutID, answer.agentId == agentID, followed?.cutID == move.cutID,
                  followed?.isOpen == true else { return }
            let next = answer.held == ComputerMoveRecord.heldAsFork ? ComputerMoveCard.Fork(module: answer.hold?.moduleId) : nil
            if fork != next { fork = next }
        }
    }

    private func endForkRead() {
        forkRead?.cancel()
        forkRead = nil
    }

    private func follow(_ next: Followed?) {
        changes += 1
        followed = next
        endForkRead()
        if fork != nil { fork = nil }
        if stopCameTooLate { stopCameTooLate = false }
        if stopFailure != nil { stopFailure = nil }
        stopKey = nil
        if startNotice != nil, next != nil { startNotice = nil }
        if next?.isOpen == true { checkPlace?() }
    }

    /// The move as its computer now gives it. An ending is never replaced: no later read undoes it.
    private func take(_ record: ComputerMoveRecord) {
        guard let current = followed, current.cutID == record.cutId, record.agentId == agentID, current.isOpen,
              current.record != record else { return }
        changes += 1
        followed?.record = record
        if stopFailure != nil { stopFailure = nil }
    }

    // MARK: Choosing

    /// Reads the computers the Fonso can move to, from the computer it lives on.
    func readTargets() async {
        guard let home = fleet.home else {
            listing = .failed(code: nil)
            return
        }
        listReads += 1
        let read = listReads
        if case .failed = listing { listing = .reading }
        let next: Listing
        do { next = .read(try await home.client.computerMoveTargets(agentID: agentID)) } catch {
            next = .failed(code: error.managementCode)
        }
        guard !Task.isCancelled, read == listReads, isHome(home.client), listing != next else { return }
        listing = next
    }

    /// The computers to choose from, without the one it lives on.
    func tiles(now: Date) -> [Tile] {
        guard case .read(let targets) = listing, let home = fleet.home else { return [] }
        return targets.filter { target in
            home.member.map { $0 != target.member } ?? (home.name == nil || target.name != home.name)
        }.map { target in
            let name = ComputerMoveCard.shown(target.name) ?? ComputerMoveWords.noName
            var line = target.canTake ? ComputerMoveWords.canTake : ComputerMoveWords.cannotTake(target)
            var warnings: [String] = []
            if target.canTake {
                switch fleet.reach(target.member) {
                case .notConnected(let lastHeard):
                    line = ComputerMoveWords.notConnected(lastHeard: lastHeard, now: now)
                    warnings.append(ComputerMoveWords.away(shownName, to: name))
                case .notPaired:
                    line = ComputerMoveWords.canTakeUnpaired
                    warnings.append(ComputerMoveWords.notPaired(shownName, to: name))
                case .connected, .unknown: break
                }
                if let waits = ComputerMoveWords.waitsThere(target, name: shownName, to: name) { warnings.append(waits) }
            }
            return Tile(member: target.member, name: name, line: line, canTake: target.canTake,
                        warnings: warnings)
        }
    }

    /// The computer the choice opens on: the one a start without an answer went to, else the first that can take it.
    func firstPick(_ tiles: [Tile]) -> String? {
        let earlier = starts[agentID]?.target
        return (tiles.first { $0.canTake && $0.member == earlier } ?? tiles.first(where: \.canTake))?.member
    }

    var homeName: String { fleet.home.map(Self.shownName) ?? HiringWords.unnamedComputer }

    var botLinksSource: (client: any BotLinksConnection, name: String)? {
        guard let home = fleet.home, let client = home.client as? any BotLinksConnection else { return nil }
        return (client, Self.shownName(home))
    }

    func forgetStartNotice() {
        if startNotice != nil { startNotice = nil }
    }

    // MARK: Starting

    /// Starts the move and returns whether it is under way now. A start without an answer keeps its key: it is either
    /// found among the computer's moves, or the next press for the same computer sends the same start once more.
    func start(to tile: Tile) async -> Bool {
        guard !isStarting, tile.canTake, let home = fleet.home, followed?.isOpen != true else { return false }
        isStarting = true
        defer { isStarting = false }
        startNotice = nil
        let client = home.client
        let target = tile.name

        var start = ComputerMoveStart(computer: client.computerID, target: tile.member, key: makeKey(), sentAt: now())
        if let earlier = starts[agentID], earlier.computer == client.computerID {
            if earlier.target == tile.member {
                start = earlier
                start.sentAt = now()
                start.effect = nil
            } else {
                // Another computer always gets another key, so what became of the first start has to be known before.
                switch await outcome(of: earlier, from: home, name: nil) {
                case .underWay: return true
                case .nothing: startNotice = nil
                case .unknown:
                    startNotice = ComputerMoveWords.unanswered
                    return false
                }
            }
        }
        starts[agentID] = start

        let error: any Error
        do {
            let reply = try await client.startComputerMove(agentID: agentID, to: tile.member, key: start.key)
            if let started = try? ComputerMoveWire.started(reply.body) {
                began(started, from: home, target: target)
                return true
            }
            error = ManagementCallError(message: "unreadable start", malformedReply: true)
            start.effect = nil
        } catch let failure {
            let tracked = failure as? ManagementTrackedCallError
            error = tracked?.underlying ?? failure
            start.effect = tracked?.lostReplyEffect
        }
        if error.managementCode != nil {
            refused(error, from: home, target: target)
            return false
        }
        if error.provedNotSent {
            // It never left the phone. The same key stands ready for the next press.
            startNotice = ComputerMoveWords.unanswered
            return false
        }
        start.sentAt = now()
        starts[agentID] = start
        if case .underWay = await outcome(of: start, from: home, name: target) { return true }
        restart()
        // What the computer had to say about the start itself is already the notice.
        if startNotice == nil { startNotice = ComputerMoveWords.unanswered }
        return false
    }

    private func began(_ started: ComputerMoveWire.Started, from home: ComputerMoveFleet.Computer, target: String?) {
        starts[agentID] = nil
        // The page's own read can have found the move first.
        if followed?.cutID != started.cutId {
            follow(.init(cutID: started.cutId, source: home, target: target, startedStep: started.step, record: nil))
        }
        restart()
    }

    private func refused(_ error: any Error, from home: ComputerMoveFleet.Computer, target: String?) {
        starts[agentID] = nil
        startNotice = ComputerMoveWords.startRefusal(.init(error), name: shownName, from: Self.shownName(home), to: target)
    }

    private enum StartOutcome { case underWay, nothing, unknown }

    /// What became of a start without an answer. Nothing is sent again.
    private func outcome(of start: ComputerMoveStart, from home: ComputerMoveFleet.Computer, name target: String?) async -> StartOutcome {
        var mayStillArrive = false
        if let effect = start.effect {
            switch await home.client.settledMutation(effect: effect, method: FedOperation.agentMove.rawValue) {
            case .reply(let body):
                if let started = try? ComputerMoveWire.started(body) {
                    began(started, from: home, target: target)
                    return .underWay
                }
            case .refused(let error):
                refused(error, from: home, target: target)
                return .nothing
            case .notSent:
                starts[agentID] = nil
                return .nothing
            case .indeterminate: break
            case .unknown: mayStillArrive = true
            }
        }
        guard let list = try? await home.client.computerMoves() else { return .unknown }
        switch list.started(agentID: agentID, target: start.target, key: start.key) {
        case .found(let move):
            starts[agentID] = nil
            follow(.init(cutID: move.cutId, source: home, target: nil, startedStep: nil, record: move))
            restart()
            return .underWay
        case .unclear: return .unknown
        case .none:
            // The computer lists a move only after the person has verified it's them.
            guard !mayStillArrive,
                  now().timeIntervalSince(start.sentAt) > ComputerMoveWire.verificationLimit else { return .unknown }
            starts[agentID] = nil
            return .nothing
        }
    }

    // MARK: Stopping

    func stop() async {
        guard !isStopping, let move = followed, case .moving(_, _, _, .stop?, _)? = card else { return }
        isStopping = true
        defer { isStopping = false }
        stopFailure = nil
        let key = stopKey ?? makeKey()
        stopKey = key
        do {
            let record = try await move.source.client.stopComputerMove(cutID: move.cutID, key: key)
            guard followed?.cutID == move.cutID else { return }
            stopKey = nil
            take(record)
        } catch {
            guard followed?.cutID == move.cutID, followed?.isOpen == true else { return }
            let failure = ComputerMoveFailure(error)
            if failure.code != nil { stopKey = nil }
            if failure.code == "invalid_state" {
                stopCameTooLate = true
                await readMove()
            } else {
                stopFailure = failure
            }
        }
    }
}
