import CryptoKit
import Foundation
import SignedKit
import SubcFed

/// The phone's side of the sealed exchange with the new computer. ``AddExchange`` is the only one outside of tests.
protocol AddComputerExchanging: AnyObject {
    func run(of first: Data) throws(AddExchange.Failure) -> Data
    func begin(request: String, first: Data) throws(AddExchange.Failure) -> Data
    func read(_ second: Data) throws(AddExchange.Failure) -> (about: AddExchange.About, challenge: Data)
    func prepare(_ decision: AddExchange.Decision) throws(AddExchange.Failure) -> Data?
    func approve() throws(AddExchange.Failure) -> Data
    func decline() throws(AddExchange.Failure) -> Data
    func receipt(_ fourth: Data) throws(AddExchange.Failure) -> AddExchange.Receipt
    func statements(signature: Data) throws(AddExchange.Failure) -> Data
}

extension AddExchange: AddComputerExchanging {}

/// The phone's part in adding one new computer: it carries out what the shared rules order. It keeps the exchange, the account's answers and
/// the signed bytes, so that the page and the rules never see a key.
@MainActor final class AddComputerSession: AddComputerHands {
    /// What this phone says about itself and its account. The account's signing key is the one that the phone has pinned.
    struct Phone: Equatable, Sendable {
        let account: AddExchange.Decision.Account
        let device: AddExchange.Decision.Phone
    }

    struct Parts {
        let phone: Phone
        let signing: AddComputerSigning
        /// Whether the account knows this phone's key for approvals, and whether it knows another one that this phone has lost.
        var accountKey: @MainActor () -> (known: Bool, other: Bool)
        var peers: @MainActor () -> [AddComputerPeer]
        /// Whether the account's signed list has a device with this enrollment and these two keys. Nil when the list can't be read.
        var isInAccount: @MainActor (_ enrollment: String, _ device: AddComputerMember) async -> Bool?
        var isOnNow: @MainActor (_ computer: String) -> Bool
        /// Whether a connected computer takes this phone's signed statement about a new one. Nil when it didn't answer.
        var isReady: @MainActor (_ computer: String) async -> Bool?
        /// Gives a connected computer that statement. Nil when it didn't answer.
        var tell: @MainActor (_ computer: String, _ statements: String) async -> AddComputerTold?
        /// Waits until this phone is connected with the computer. False when it can't connect with it at all.
        var connected: @MainActor (_ computer: String) async -> Bool
        /// Whether the app is in front, where somebody can confirm something.
        var isInFront: @MainActor () -> Bool
        /// How often the app has gone into the background since it began. iOS ends a check then, and nobody has decided anything.
        var timesAway: @MainActor () -> Int
        var exchange: @MainActor (AddExchange.Code) throws -> any AddComputerExchanging = { try AddExchange($0) }
        /// Proves to one computer that this is a released app.
        var prover: @MainActor (_ computer: Data) -> PhoneAppAttestProvider
        /// Whether it stands in this phone's list now.
        var takeIn: @MainActor (PairedComputer, _ machineID: String) async -> Bool
        /// Whether it's gone from this phone's list. What belongs to a pairing can fail to go, and then the pairing stays, too.
        var takeOut: @MainActor (_ computer: String) async -> Bool
        /// The bell doesn't have to show this notice any more.
        var putAway: @MainActor (_ notice: AddedComputer.ID) -> Void
        /// Whether the person wants to take back what stands in a notice. It has to outlast the app.
        var setWanted: @MainActor (_ isWanted: Bool, _ request: String) -> Void
        var country: @MainActor (_ code: String) -> String? = { Locale.current.localizedString(forRegionCode: $0) }
        /// What iOS shows under Face ID or the passcode, for adding a computer and for taking that back.
        var reasons: (add: String, takeBack: String)
        var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .continuous) }
    }

    private let calls: AddComputerCallsUntilStopped
    private let store: AddComputerStore
    private let tries: AddComputerTries
    private let parts: Parts

    /// One for each code that the page has taken up, the newest last. An answer for an earlier one can still come.
    private var attempts: [AddComputerAttempt]
    private var newest: AddComputerAttempt { attempts[attempts.count - 1] }
    /// The notice about a computer that is taken back here without having been added here.
    private let notice: AddedComputer?
    private var isStopped = false
    private(set) var waitsForThePerson = false
    var isOpen: () -> Bool = { false }
    var onNews: (AddComputerNews) -> Void = { _ in }

    init(calls: any AddComputerCalls, store: AddComputerStore, tries: AddComputerTries = AddComputerTries(), parts: Parts, record: AddComputerRecord? = nil,
         notice: AddedComputer? = nil) {
        (self.calls, self.store, self.tries, self.parts, self.notice) = (AddComputerCallsUntilStopped(calls), store, tries, parts, notice)
        attempts = [AddComputerAttempt(record: record)]
    }

    private func attempt(_ request: String) -> AddComputerAttempt? { attempts.last { $0.request == request } }

    // MARK: Up to the question

    func takeUp(digits: String) async -> AddPage.Found {
        if let until = tries.waits(nowMs: phoneNow()) { return .tooManyWrong(until: until) }
        guard let call = try? DeviceAdds.take(finder: digits) else { return .refused(error: "bad_request", until: nil) }
        newest.stop()
        let one = AddComputerAttempt(), lookUp = Task { [calls] in await calls.send(call) }
        one.lookUp = lookUp
        attempts.append(one)
        switch await lookUp.value {
        case let .done(taken):
            one.taken = taken
            askTheOthers(one)
            let life = (Int64(taken.expiresAtMS.rawValue) ?? 0) - calls.serviceNow()
            switch Self.version(of: taken.firstMessage) {
            case 1?, nil: return .taken(request: taken.requestID.rawValue, endsIn: UInt64(min(max(life, 0), 600_000)))
            case let other?: return .tooOld(side: other > 1 ? .here : .there)
            }
        case let .refused(no): return .refused(error: no.code, until: until(no))
        case .notSent, .unknown: return .noAnswer
        }
    }

    /// A message that can't be read has none. The exchange refuses it then.
    private static func version(of message: Data) -> Int? {
        struct Message: Decodable { let v: Int }
        return (try? JSONDecoder().decode(Message.self, from: message))?.v
    }

    /// The account service's word for a request that it doesn't have any more.
    private static let requestIsOver = "add_not_found"

    func exchange(_ code: AddExchange.Code) async -> AddPage.Exchanged {
        let one = newest
        guard let taken = one.taken else { return .noAnswer }
        one.isKnown = true
        let typed = if case .typed = code { true } else { false }
        do {
            let exchange = try parts.exchange(code), run = try exchange.run(of: taken.firstMessage)
            switch tries.count(run: run, nowMs: phoneNow()) {
            case .counted: break
            case .usedUp: return .noMatch
            case let .wait(until): return .tooManyWrong(until: until)
            }
            let first = try exchange.begin(request: taken.requestID.rawValue, first: taken.firstMessage)
            switch await surely(DeviceAdds.send(first, number: 1, request: taken.requestID)) {
            case .done: break
            case let .refused(no): return .refused(error: no.code, until: until(no))
            case .notSent, .unknown: return .noAnswer
            }
            let reply: DeviceAddProgress, second: Data
            switch await message(after: 1, of: taken.requestID) {
            case let .came(body, progress): (second, reply) = (body, progress)
            // The new computer never says that a code was wrong. It ends its request, which the service may have forgotten by now. That can't
            // be the reason for a code that the camera read: then the code is over.
            case .ended: return typed ? .noMatch : .refused(error: Self.requestIsOver, until: nil)
            case let .refused(no) where no.code == Self.requestIsOver && typed: return .noMatch
            case let .refused(no): return .refused(error: no.code, until: until(no))
            case .noAnswer: return .noAnswer
            }
            let (about, challenge) = try exchange.read(second)
            tries.worked(run: run, nowMs: phoneNow())
            (one.exchange, one.about) = (exchange, about)
            if !one.isDeclined { prove(challenge, one) }
            let member: AddPage.Member
            switch about.member {
            case nil: member = .new
            case let other? where other.account != parts.phone.account.id: member = .elsewhere
            case let here?:
                // So far only the computer says so, and then nobody else is asked about it. The account's own list has to have it.
                switch await parts.isInAccount(here.enrollmentID, about.keys) {
                case true?: member = .here
                case false?: return .refused(error: "exchange_failed", until: nil)
                case nil: return .noAnswer
                }
            }
            return .met(name: about.name, member: member, network: reply.network.map(network))
        } catch {
            return switch error as? AddExchange.Failure {
            case .wrongCode: .noMatch
            case .version: .tooOld(side: .there)
            // Faults, for which nobody here can do anything but begin again.
            default: .refused(error: "exchange_failed", until: nil)
            }
        }
    }

    private func network(_ network: DeviceAddNetwork) -> AddPage.Network {
        switch network {
        case .same: .init(kind: "same", city: nil, country: nil)
        case let .other(city, country): .init(kind: "other", city: city, country: country.flatMap(parts.country))
        }
    }

    /// Apple takes a second or two for it, so it begins while the person reads. The computer works without it.
    private func prove(_ challenge: Data, _ one: AddComputerAttempt) {
        guard let target = one.about.flatMap({ HexEncoding.decode($0.deviceKey) }) else { return }
        let prover = parts.prover(target)
        one.prover = prover
        one.proof = Task {
            let made = try await prover.attestPairing(clientDataHash: Data(SHA256.hash(data: challenge)), target: target)
            return AddExchange.Decision.Proof(keyID: made.keyID, attestation: made.attestation)
        }
    }

    func computers() -> [AddPage.Computer] {
        let machines = ComputerMachineIDs.load(), one = newest
        // It can be one that this phone has already, when it lost its other connections. Then it isn't another one that could be told of it.
        return parts.peers().filter { $0.id != one.about?.deviceKey }.map { peer in
            AddPage.Computer(key: peer.id, name: peer.name, onNow: parts.isOnNow(peer.id),
                             sameMachine: one.about.map { machines[peer.id] == $0.machineID } ?? false, takesYes: one.takesYes(peer))
        }
    }

    /// Only a connected computer can say it. Of the others the phone knows what it has kept, and they decide when they get the statement.
    private func askTheOthers(_ one: AddComputerAttempt) {
        for peer in parts.peers() where peer.statement != nil && parts.isOnNow(peer.id) {
            Task { [weak self, parts] in
                guard let ready = await parts.isReady(peer.id), one.readiness[peer.id] != ready else { return }
                one.readiness[peer.id] = ready
                if !ready { self?.onNews(.computers) }
            }
        }
    }

    func prepare(request: String, far: Bool) async -> AddPage.Came {
        let key = parts.accountKey()
        guard !key.other else { return .refused(error: "device_approval_required", until: nil) }
        // The key is made under the person's check, and until then the service prepares nothing for this phone.
        guard key.known else { return .through }
        guard let one = attempt(request) else { return .noAnswer }
        switch await challenge(one, far: far) {
        case .done: return .through
        case let .refused(no): return .refused(error: no.code, until: until(no))
        case .notSent, .unknown: return .noAnswer
        }
    }

    /// The last one that's still good, or a new one.
    private func challenge(_ one: AddComputerAttempt, far: Bool) async -> AddComputerAnswer<DeviceAddChallenge> {
        if let prepared = one.prepared, prepared.far == far, prepared.isFresh { return .done(prepared.challenge) }
        one.prepared = nil
        guard let taken = one.taken, let about = one.about,
              let computer = try? DeviceAddComputer(deviceKeyHex: about.deviceKey, ed25519Hex: about.ed25519, machineKeyHex: about.machineKey,
                                                    name: about.name, platform: about.platform),
              let call = try? DeviceAdds.challenge(approving: computer, network: far ? .other : .same, taken: taken, account: parts.phone.account.id)
        else { return .unknown }
        let at = ContinuousClock.now, answer = await calls.send(call)
        if case let .done(challenge) = answer { one.prepared = .init(far: far, challenge: challenge, at: at) }
        return answer
    }

    // MARK: The yes

    /// A check comes up only over the page that asks for it.
    private var mayAsk: Bool { isOpen() && parts.isInFront() }

    func check(_ decision: AddPage.Decision) async -> AddPage.Checked {
        guard let one = attempt(decision.request) else { return .noAnswer }
        one.stopCheck()
        let new = Task { await passes(decision, one) }
        one.stopCheck = { new.cancel() }
        return await new.value
    }

    func stopCheck() { newest.stopCheck() }

    private func passes(_ decision: AddPage.Decision, _ one: AddComputerAttempt) async -> AddPage.Checked {
        guard let exchange = one.exchange, let about = one.about else { return .noAnswer }
        let peers = Dictionary(parts.peers().map { ($0.id, $0) }) { first, _ in first }
        var computers: [AddExchange.Decision.Computer] = []
        // One that gets replaced ends with this approval, so nobody is told to connect with it.
        for key in decision.computers where key != decision.replaces {
            // The person says yes to the computers on the page. If one of them can't be told any more, the page has to say so first.
            guard let peer = peers[key], one.takesYes(peer), let statement = peer.statement else { return .cancelled }
            computers.append(.init(deviceKey: peer.id, machineID: statement.machineID, name: peer.name, pairingID: statement.pairingID))
        }
        if decision.onlyConnects {
            // Nobody else looks at this yes, and the question can have stood there for a while.
            guard let member = about.member, let isStill = await parts.isInAccount(member.enrollmentID, about.keys) else { return .noAnswer }
            guard isStill else { return .refused(error: "exchange_failed", until: nil) }
        }
        let proof = await madeProof(one), statement: Data?
        guard !Task.isCancelled else { return .cancelled }
        do {
            statement = try exchange.prepare(.init(
                account: parts.phone.account, phone: parts.phone.device, computers: computers, replaces: decision.replaces,
                near: !decision.fromOtherNetwork, proof: proof, nowMs: calls.serviceNow()))
        } catch {
            return .refused(error: "exchange_failed", until: nil)
        }
        let far = decision.fromOtherNetwork
        let asks: @Sendable () async -> AddComputerAnswer<DeviceAddChallenge> = { [weak self] in await self?.challenge(one, far: far) ?? .unknown }
        let approval = decision.onlyConnects ? nil : asks
        switch await parts.signing.sign(approval: approval, statement: statement, reason: parts.reasons.add, mayAsk: { [weak self] in await self?.mayAsk ?? false }) {
        case let .signed(approval, signature):
            // The exchange has the text of the newest check, and only that one's signature belongs to it.
            guard !Task.isCancelled else { return .cancelled }
            (one.approval, one.signature, one.replaces) = (approval, signature, decision.replaces)
            one.others = decision.computers.filter { $0 != decision.replaces }
            return .passed
        case .cancelled, .notAsked: return .cancelled
        case let .refused(error, seconds): return .refused(error: error, until: until(seconds))
        case .noAnswer: return .noAnswer
        case .noPasscode: return .noScreenLock
        }
    }

    private func madeProof(_ one: AddComputerAttempt) async -> AddExchange.Decision.Proof? {
        guard let proof = one.proof else { return nil }
        return await ShareSender.within(.seconds(5), proof) ?? nil
    }

    // MARK: After the yes

    func store(request: String, text: String) async -> Bool {
        guard let one = attempt(request) else { return false }
        if var kept = one.record {
            kept.text = text
            if kept.statements == nil, one.isStoredThere, let signature = one.signature {
                kept.statements = try? one.exchange?.statements(signature: signature)
            }
            return save(kept, one)
        }
        guard let about = one.about else { return false }
        return save(AddComputerRecord(
            request: request, account: parts.phone.account.id, text: text, computer: about.deviceKey, ed25519: about.ed25519, name: about.name,
            machineID: about.machineID, enrollment: one.approval == nil ? about.member?.enrollmentID ?? request : request,
            approval: one.approval?.body, statements: nil,
            replaces: one.replaces, wasPaired: parts.peers().contains { $0.id == about.deviceKey }), one)
    }

    private func save(_ new: AddComputerRecord, _ one: AddComputerAttempt) -> Bool {
        guard !isStopped, (try? store.save(new)) != nil else { return false }
        one.record = new
        return true
    }

    func send(_ decision: AddPage.Decision) async -> AddPage.Came {
        guard let one = attempt(decision.request), let taken = one.taken, let exchange = one.exchange else { return .noAnswer }
        if one.decision == nil { one.decision = try? exchange.approve() }
        guard let body = one.decision else { return .refused(error: "exchange_failed", until: nil) }
        return came(await calls.send(DeviceAdds.send(body, number: 3, request: taken.requestID)))
    }

    func receipt(request: String) async -> AddPage.Receipt {
        guard let one = attempt(request), let taken = one.taken, let exchange = one.exchange else { return .expired }
        while true {
            let message = await message(after: 3, of: taken.requestID)
            guard !isStopped, !one.isDeclined else { return .expired }
            switch message {
            case let .came(body, _):
                guard let receipt = try? exchange.receipt(body) else { return .expired }
                switch receipt {
                case .stored:
                    one.isStoredThere = true
                    // From now on the computer knows this proof, also when the app ends before the rest is done.
                    if let prover = one.prover { try? await prover.commitPairingKey() }
                    return .stored
                case .notStored(.accountNotAccepted): return .accountNotAccepted
                case .notStored(.storage): return .storage
                case .notStored(.expired): return .expired
                }
            case .ended, .refused: return .expired
            // The rules stop waiting by themselves.
            case .noAnswer: continue
            }
        }
    }

    func approve(request: String) async -> AddPage.Approved {
        guard let one = attempt(request), let body = one.record?.approval, let id = try? DeviceAdds.request(request) else { return .notSent }
        // The person's other computers fetch the signed statements as soon as the account tells them of the approval, so those have to lie there
        // by then. Without an answer about them the approval still goes, because the phone tells the connected ones itself.
        if let handing = one.handing { _ = await ShareSender.within(.seconds(5), handing) }
        switch await calls.send(DeviceAdds.approval(request: id, body: body)) {
        case let .done(add):
            switch add.state {
            case "waiting", "ready", "joined":
                guard let worksAt = Int64(add.worksAtMS.rawValue) else { return .noAnswer }
                tellTheOthers(one)
                return .added(worksAt: worksAt, worksIn: UInt64(max(worksAt - calls.serviceNow(), 0)))
            case "cancelled": return .takenBack
            case "expired": return .expired
            default: return .noAnswer
            }
        case let .refused(no): return .refused(error: no.code, until: until(no))
        case .notSent: return .notSent
        case .unknown: return .noAnswer
        }
    }

    /// The connected computers hear it from the phone, too, which is quicker and says how each of them takes it. Only now: none of them may
    /// hold a statement for a request that the service refuses.
    private func tellTheOthers(_ one: AddComputerAttempt) {
        guard one.telling.isEmpty, let record = one.record, let statements = record.statements.flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        one.telling = one.others.map { key in
            Task { [weak self, parts] in
                for wait in [0, 5, 10, 20, 40] + Array(repeating: 60, count: 10) {
                    if wait > 0 { try? await parts.pause(.seconds(wait)) }
                    guard self != nil, !Task.isCancelled, !one.isTakingBack else { return }
                    guard let told = await parts.tell(key, statements) else { continue }
                    guard let self else { return }
                    if one.told.updateValue(told, forKey: key) != told { onNews(.links(request: record.request)) }
                    guard told.isOpen else { return }
                }
            }
        }
    }

    func links(of request: String) -> [AddPage.Link] {
        guard let one = attempt(request) else { return [] }
        return one.told.map { .init(key: $0, stands: .told(state: $1.state, why: $1.reason, at: $1.worksAt)) }
            + (one.isConnected ? [.init(key: nil, stands: .connected)] : [])
    }

    func handOut(request: String) async -> AddPage.Came {
        guard let one = attempt(request), let record = one.record, let id = try? DeviceAdds.request(request) else { return .noAnswer }
        // There's none when no other computer is to hear of it.
        guard let statements = record.statements else { return .through }
        let handing = Task<_, any Error> { [calls] in await calls.send(DeviceAdds.leave(statements: statements, request: id)) }
        one.handing = handing
        return came((try? await handing.value) ?? .unknown)
    }

    // MARK: Back

    func takeBack(request: String) async -> AddPage.TakenBack {
        waitsForThePerson = false
        let one = attempt(request) ?? newest
        // No computer has to hear of it any more.
        one.isTakingBack = true
        let taken = await takenBack(request, one)
        if taken == .stopped {
            one.isTakingBack = false
            setWanted(false, request)
        }
        if taken == .joined { hasJoined(request) }
        return taken
    }

    private func hasJoined(_ request: String) {
        setWanted(false, request)
        onNews(.hasToBeFollowed)
    }

    /// A computer that this phone added has a record. While its addition still goes on, the text of the rules in there remembers the press
    /// already. One that another device added has a notice.
    private func setWanted(_ isWanted: Bool, _ request: String) {
        store.edit(request) { if $0.text == nil { $0.isWantedBack = isWanted } }
        parts.setWanted(isWanted, request)
    }

    private func takenBack(_ request: String, _ one: AddComputerAttempt) async -> AddPage.TakenBack {
        // The same bytes first. Then the service says what became of them.
        if let withdrawal = one.withdrawal {
            switch await calls.send(withdrawal) {
            case .done:
                one.withdrawal = nil
                return .done
            case .refused: one.withdrawal = nil
            case .notSent, .unknown: return .noAnswer
            }
        }
        let add: DeviceAddView
        switch await calls.send(DeviceAdds.list()) {
        case let .done(adds):
            guard let row = adds.first(where: { $0.requestID.rawValue == request }) else { return .refused(error: "add_not_found", until: nil) }
            add = row
        case let .refused(no): return .refused(error: no.code, until: until(no))
        case .notSent, .unknown: return .notSent
        }
        guard add.account.rawValue == parts.phone.account.id else { return .refused(error: "add_not_found", until: nil) }
        switch add.state {
        case "joined": return .joined
        case "cancelled", "expired": return .done
        default: break
        }
        guard mayAsk else { return waits() }
        let calls = calls, timesAway = parts.timesAway()
        let asking = Task { [parts] in
            await parts.signing.sign(approval: { await calls.send(DeviceAdds.challenge(cancelling: add)) }, statement: nil, reason: parts.reasons.takeBack,
                                     mayAsk: { [weak self] in await self?.mayAsk ?? false })
        }
        one.stopCheck = { asking.cancel() }
        switch await asking.value {
        case let .signed(call, _):
            guard let call else { return .stopped }
            switch await calls.send(call) {
            case .done: return .done
            case let .refused(no): return .refused(error: no.code, until: until(no))
            case .notSent, .unknown:
                one.withdrawal = call
                return .noAnswer
            }
        case .notAsked: return waits()
        case .cancelled:
            // The page was closed or the app went away while the check stood there, which is nobody's no. iOS can end the check before it says
            // that the app goes away.
            try? await parts.pause(.milliseconds(500))
            return asking.isCancelled || parts.timesAway() != timesAway || !parts.isInFront() ? waits() : .stopped
        case let .refused(error, seconds): return .refused(error: error, until: until(seconds))
        case .noAnswer: return .notSent
        case .noPasscode: return .noScreenLock
        }
    }

    private func waits() -> AddPage.TakenBack {
        waitsForThePerson = true
        onNews(.waitsForThePerson)
        return .notSent
    }

    /// The rules ask it once the person wants to take back what stands in a notice.
    func standing(request: String) async -> AddPage.Standing {
        // Nothing else remembers the press. If the app ends before the service has answered, the next start goes on with it.
        setWanted(true, request)
        switch await calls.send(DeviceAdds.list()) {
        case let .done(adds):
            let state = adds.first { $0.requestID.rawValue == request }?.state
            if state == "joined" { hasJoined(request) }
            return .row(state: state)
        case let .refused(no): return .refused(error: no.code, until: until(no))
        case .notSent, .unknown: return .noAnswer
        }
    }

    func decline(request: String?) async -> AddPage.Came {
        let one: AddComputerAttempt?, id: DeviceApprovalValue
        if let request {
            guard let known = try? DeviceAdds.request(request) else { return .through }
            (one, id) = (attempt(request), known)
        } else {
            // The rules don't know which request a look-up would have brought, also when they ask again and another code is under way. So it's
            // the oldest one that was given up before its answer.
            if !newest.isKnown { newest.isGivenUp = true }
            guard let givenUp = attempts.first(where: { $0.isGivenUp && !$0.hasEnded }) else { return .through }
            guard case let .done(taken)? = await givenUp.lookUp?.value else {
                givenUp.hasEnded = true
                return .through
            }
            (one, id) = (givenUp, taken.requestID)
        }
        if let one {
            one.isDeclined = true
            one.stopCheck()
            await one.prover?.discardPairingKey()
            // The new computer believes this one, because only the two know the key. The service's own word is enough if it doesn't arrive.
            if one.decision == nil, one.about != nil, let no = try? one.exchange?.decline() {
                _ = await calls.send(DeviceAdds.send(no, number: 3, request: id))
            }
        }
        let came = came(await calls.send(DeviceAdds.decline(request: id)))
        if came != .noAnswer { one?.hasEnded = true }
        return came
    }

    // MARK: This phone's own list

    func takeIn(request: String) async {
        guard let one = attempt(request), let record = one.record else { return }
        // One that the account didn't approve is only as good as its membership, and the ten minutes of another network may have gone by.
        if record.approval == nil, await parts.isInAccount(record.enrollment, record.keys) == false { return }
        guard await parts.takeIn(PairedComputer(peerPublicKeyHex: record.computer, name: QRPairingModel.displayName(record.name)), record.machineID),
              var now = one.record else { return }
        // What an earlier request still says about this computer isn't about this pairing.
        store.isPairedAnew(record.computer, by: request)
        (now.isTakenIn, now.takenInAtMs) = (true, now.takenInAtMs ?? phoneNow())
        if !save(now, one) { one.record = now }
        // A connection from before says nothing about the press on “Continue” there.
        guard !one.isConnected, !record.wasPaired else { return }
        Task { [weak self, parts] in
            guard await parts.connected(record.computer), let self, !one.isConnected else { return }
            one.isConnected = true
            onNews(.links(request: record.request))
        }
    }

    func takeOut(request: String) async {
        let one = attempt(request)
        one?.telling.forEach { $0.cancel() }
        if notice?.id == request { parts.putAway(request) }
        guard let computer = computer(of: request), await parts.takeOut(computer.id) else { return }
        one?.record?.isTakenIn = false
        // The own record of a computer that its page or the bell has taken back.
        if notice?.id == request { store.remove(request) }
    }

    func forget(request: String) async {
        // What stands in this phone's list, rightly or because it couldn't be taken out, is looked after until that's settled.
        // ``AddComputers/followUp()`` does that.
        if let one = attempt(request), var record = one.record, record.isTakenIn {
            record.text = nil
            // If this can't be written, the next start does the last steps again.
            if save(record, one) { onNews(.hasToBeFollowed) }
            return
        }
        store.remove(request)
    }

    var endsWithoutIt: Bool { newest.record.map { $0.approval != nil && !$0.isTakenIn } ?? false }

    func wasRead() {
        guard let notice else { return }
        parts.putAway(notice.id)
        setWanted(false, notice.id)
    }

    /// The phone leaves the account. Whatever still waits for an answer neither asks nor writes anything afterwards.
    func stop() {
        isStopped = true
        calls.stop()
        attempts.forEach { $0.stop() }
    }

    func computer(of request: String) -> RemoveComputerTarget? {
        if let record = attempt(request)?.record { return .init(id: record.computer, name: record.name) }
        return notice.flatMap { $0.id == request ? .init(id: $0.device, name: $0.name) : nil }
    }

    var request: String? { newest.record?.request ?? notice?.id }

    // MARK: Asking the service

    private enum Message {
        case came(Data, DeviceAddProgress)
        /// The new computer or the service has ended the request.
        case ended
        case refused(DeviceAddRefusal)
        case noAnswer
    }

    /// Reads until the other side's next message is there, for about half a minute.
    private func message(after number: UInt64, of request: DeviceApprovalValue) async -> Message {
        for attempt in 0..<4 {
            switch await calls.send(DeviceAdds.read(request: request, after: number, waitSeconds: 10)) {
            case let .done(progress):
                if let next = progress.messages.first(where: { $0.number == number + 1 }) { return .came(next.body, progress) }
                if ["ended", "declined"].contains(progress.state) { return .ended }
            case let .refused(no) where no.code == "add_not_found": return .refused(no)
            case let .refused(no) where no.retryAfterSeconds == nil: return .refused(no)
            case .refused, .notSent, .unknown:
                guard (try? await parts.pause(.seconds(attempt + 1))) != nil else { return .noAnswer }
            }
        }
        return .noAnswer
    }

    /// Sends the same bytes again as long as nobody knows whether they arrived.
    private func surely(_ call: DeviceAddCall<Void>) async -> AddComputerAnswer<Void> {
        for seconds in [1, 2, 4] {
            let answer = await calls.send(call)
            switch answer {
            case .done, .refused: return answer
            case .notSent, .unknown: guard (try? await parts.pause(.seconds(seconds))) != nil else { return answer }
            }
        }
        return await calls.send(call)
    }

    private func came(_ answer: AddComputerAnswer<Void>) -> AddPage.Came {
        switch answer {
        case .done: .through
        case let .refused(no): .refused(error: no.code, until: until(no))
        case .notSent, .unknown: .noAnswer
        }
    }

    private func until(_ no: DeviceAddRefusal) -> Int64? { until(no.retryAfterSeconds) }
    private func until(_ seconds: UInt64?) -> Int64? { seconds.map { phoneNow() + Int64(clamping: $0) * 1_000 } }
    /// The page shows times on the phone's own clock.
    private func phoneNow() -> Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }
}
