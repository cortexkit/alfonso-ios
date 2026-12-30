import Dispatch
import Foundation
import Observation
import os
import SignedKit
import Synchronization
import UIKit

protocol ComputerDevicesConnection: AnyObject, ManagementCatalogSource, ConfigConsentSessions {
    nonisolated func presenceSessionSerial() -> UInt64?
}

extension FedManagementClient: ComputerDevicesConnection {}

/// Keeps the machine for a computer's pairing, even when nobody is looking at the page.
@MainActor @Observable
final class ComputerDevicesVisit {
    typealias Rules = DeviceRules

    enum Row: Equatable {
        case rename
        case device(String)
        case pair(String, String)
    }

    struct Confirmation: Equatable {
        let ticket: Rules.Ticket
        let words: Rules.Question
        let device: SharedSentence
    }

    struct Leave: Equatable, Sendable {
        fileprivate let session: UInt64
        fileprivate let pairing: String
    }

    struct Banner: Equatable {
        let ticket: Rules.Ticket
        let line: SharedSentence
    }

    private(set) var section: Rules.Section?
    private(set) var confirmation: Confirmation?
    private(set) var outcome: Banner?
    private(set) var pendingRow: Row?
    private(set) var leave: Leave?
    var currentLeave: Leave? {
        guard let serial, serial == client?.presenceSessionSerial() else { return nil }
        return leave
    }

    let computer: String
    @ObservationIgnored private let computerID: String
    @ObservationIgnored private let fingerprint: String
    @ObservationIgnored private let phone: @MainActor () async -> String?
    @ObservationIgnored private let languages: [String]
    @ObservationIgnored private let names: [String: String]
    @ObservationIgnored private let registry: ConfigConsentKeyRegistry?
    @ObservationIgnored private let signingKey: @MainActor (UInt64) -> (any SecretApprovalSigner)?
    @ObservationIgnored private let clock: @MainActor () -> Rules.Clock
    @ObservationIgnored private var client: (any ComputerDevicesConnection)?
    @ObservationIgnored private var rules: Rules?
    @ObservationIgnored private var identity: Rules.Identity?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var visible: Set<ObjectIdentifier> = []
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var registrations: Task<Void, Never>?
    @ObservationIgnored private var foreground: Task<Void, Never>?
    @ObservationIgnored private var resolving: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var watching: (Rules.Ticket, Task<Void, Never>)?
    @ObservationIgnored private var signing: (Rules.Ticket, ApprovalAuthenticationContext, Task<Void, Never>)?
    @ObservationIgnored private var leaving: (Leave, Task<Bool, Never>)?
    @ObservationIgnored private var intent: Rules.Ticket?
    @ObservationIgnored private var intentRow: Row?
    @ObservationIgnored private var checkedDevice: SharedSentence?
    @ObservationIgnored private var serial: UInt64?
    @ObservationIgnored private var sessionID: UInt64 = 0
    @ObservationIgnored private var proof: Bool?
    @ObservationIgnored private var supportsLeave = false
    @ObservationIgnored private var hasShownSection = false
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "computer-devices")

    init(computerID: String, fingerprint: String, name: String, names: [String: String] = [:],
         client: (any ComputerDevicesConnection)?, phone: @escaping @MainActor () async -> String?,
         registry: ConfigConsentKeyRegistry? = nil, languages: [String] = Bundle.main.preferredLocalizations,
         clock: @escaping @MainActor () -> Rules.Clock = { .init(epoch: 0, steadyMs: DispatchTime.now().uptimeNanoseconds / 1_000_000) },
         signingKey: (@MainActor (UInt64) -> (any SecretApprovalSigner)?)? = nil) {
        self.computerID = computerID
        self.fingerprint = fingerprint
        computer = name
        self.names = names
        self.client = client
        self.phone = phone
        self.registry = registry
        self.languages = languages
        self.clock = clock
        self.signingKey = signingKey ?? { session in
            guard let registered = registry?.registration(computerID: computerID), registered.session == session else { return nil }
            return registry?.signer(for: registered)
        }
    }

    func use(_ connection: (any ComputerDevicesConnection)?) {
        guard client !== connection else { return }
        stopFollowing()
        client = connection
        updateSerial(nil)
        if !visible.isEmpty { follow() }
    }

    func appear(_ page: AnyObject) {
        let wasHidden = visible.isEmpty
        visible.insert(ObjectIdentifier(page))
        guard wasHidden else { return }
        follow()
    }

    func disappear(_ page: AnyObject) {
        guard visible.remove(ObjectIdentifier(page)) != nil, visible.isEmpty else { return }
        stopFollowing()
        reading?.cancel()
        reading = nil
        if rules != nil, !closed {
            closed = true
            _ = send(.close)
        }
        confirmation = nil
        outcome = nil
        leave = nil
        // The section stays. Without it, a page that was only covered would get shorter meanwhile and stand somewhere else afterwards.
        // Its buttons belong to a reading that the machine has closed, so none of them does anything before the next one.
    }

    private func stopFollowing() {
        for task in [following, registrations, foreground, resolving] { task?.cancel() }
        following = nil
        registrations = nil
        foreground = nil
        resolving = nil
    }

    private func follow() {
        guard let client else { return }
        following = Task { [weak self] in
            let changes = await client.reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true)
            for await _ in changes {
                guard !Task.isCancelled, let self else { return }
                refreshSession()
            }
        }
        if let registry {
            registrations = Task { [weak self, computerID] in
                for await _ in Observations({ @MainActor in registry.registration(computerID: computerID) }) {
                    guard !Task.isCancelled, let self else { return }
                    refreshSession()
                }
            }
        }
        foreground = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                guard !Task.isCancelled, let self else { return }
                refreshSession()
            }
        }
        refreshSession()
    }

    private func updateSerial(_ next: UInt64?) {
        guard serial != next else { return }
        serial = next
        sessionID += 1
        proof = nil
        supportsLeave = false
        leave = nil
        if !closed { _ = send(.setSession(connection: .offline)) }
    }

    /// Take all facts from the installed connection, and never adopt a result after it has been replaced.
    private func refreshSession() {
        guard !visible.isEmpty, let client else { return }
        updateSerial(client.presenceSessionSerial())
        resolving?.cancel()
        resolving = Task { [weak self] in await self?.readSession(client) }
    }

    private func readSession(_ client: any ComputerDevicesConnection) async {
        guard !Task.isCancelled, self.client === client else { return }
        let live = await client.liveSessionSerial()
        guard !Task.isCancelled, self.client === client, live == client.presenceSessionSerial() else { return }
        updateSerial(live)
        if rules == nil {
            guard let phone = await phone(), !Task.isCancelled else { return }
            let identity = Rules.Identity(computer: fingerprint, phone: phone)
            guard let rules = try? Rules(start: .init(identity: identity, computer: computer, languages: languages, known: names)) else { return }
            self.rules = rules
            self.identity = identity
        }
        guard !Task.isCancelled, self.client === client, live == client.presenceSessionSerial(), let identity else { return }
        let next: Rules.Connection
        if let live {
            let proof = if let proof { Optional(proof) } else { await OwnProofReader.read(client: client)?.sessionProven }
            guard !Task.isCancelled, self.client === client, live == client.presenceSessionSerial() else { return }
            self.proof = proof
            guard let proof else {
                // An absent fact is not a negative proof or evidence that the computer is too old.
                section = nil
                return
            }
            async let read = client.isOperationAvailable(FedOperation.computerPageRead.rawValue)
            async let watch = client.isOperationAvailable(FedOperation.computerPageWatch.rawValue)
            async let rename = client.isOperationAvailable(FedOperation.phoneRename.rawValue)
            async let unpair = client.isOperationAvailable(FedOperation.phoneUnpair.rawValue)
            async let introduce = client.isOperationAvailable(FedOperation.phoneIntroduce.rawValue)
            async let leave = client.isOperationAvailable(FedOperation.phoneLeave.rawValue)
            let operations = await Rules.Operations(read: read, watch: watch, rename: rename, unpair: unpair, introduce: introduce)
            let offersLeave = await leave
            guard !Task.isCancelled, self.client === client, live == client.presenceSessionSerial() else { return }
            supportsLeave = offersLeave
            let key = signingKey(live).flatMap { try? $0.publicKeyX963() }
            next = .live(facts: .init(id: sessionID, authenticated: identity, productionPhone: proof, operations: operations, approvalKey: key))
        } else {
            next = .offline
        }
        if closed {
            closed = false
            _ = send(.reopen, display: false)
        }
        _ = send(.setSession(connection: next))
    }

    func press(_ key: UInt64, row: Row, name: String? = nil) {
        guard !visible.isEmpty, intent == nil else { return }
        updateSerial(client?.presenceSessionSerial())
        outcome = nil
        intentRow = row
        _ = send(.press(key: key, name: name))
        if intent == nil { intentRow = nil }
    }

    func confirm(_ ticket: Rules.Ticket, yes: Bool) {
        guard confirmation?.ticket == ticket else { return }
        updateSerial(client?.presenceSessionSerial())
        confirmation = nil
        _ = send(.confirm(ticket: ticket.number, yes: yes, clock: clock()))
    }

    @discardableResult
    private func send(_ event: Rules.Event, display: Bool = true) -> Rules.Turn? {
        guard let rules else { return nil }
        do {
            let turn = try rules.handle(event)
            if display, !closed, !visible.isEmpty {
                if proof != nil || hasShownSection { section = turn.section }
                hasShownSection = hasShownSection || section != nil
                leave = supportsLeave && proof == true ? turn.ownPairingID.map { Leave(session: sessionID, pairing: $0) } : nil
            }
            for effect in turn.effects { carryOut(effect) }
            return turn
        } catch Refusal.badRequest {
            // A tap on a replaced list or a callback from a stopped watch carries an old key.
            return nil
        } catch {
            Self.log.fault("device_rules_event_failed")
            return nil
        }
    }

    private func carryOut(_ effect: Rules.Effect) {
        switch effect {
        case .read(let call): read(call)
        case .watch(let call): watch(call)
        case .stopWatch(let ticket):
            if watching?.0 == ticket {
                watching?.1.cancel()
                watching = nil
            }
        case .confirm(let ticket, let question, let device):
            intent = ticket
            checkedDevice = device
            confirmation = .init(ticket: ticket, words: question, device: device)
        case .cancelConfirm(let ticket):
            if confirmation?.ticket == ticket { confirmation = nil }
        case .sign(let ticket, let key, let statement): sign(ticket, key: key, statement: statement)
        case .cancelSign(let ticket):
            if signing?.0 == ticket {
                signing?.1.invalidate()
                signing?.2.cancel()
                signing = nil
            }
        case .mutation(let call):
            intent = call.ticket
            pendingRow = intentRow
            Task { await issue(call) }
        case .outcome(let ticket, let line):
            if intent == ticket {
                intent = nil
                pendingRow = nil
                intentRow = nil
                checkedDevice = nil
            }
            if !closed, !visible.isEmpty { outcome = line.map { Banner(ticket: ticket, line: $0) } }
        }
    }

    private func isCurrent(_ ticket: Rules.Ticket, on client: any ComputerDevicesConnection) -> Bool {
        !closed && self.client === client && serial != nil
            && serial == client.presenceSessionSerial() && ticket.session == sessionID
    }

    private func read(_ call: Rules.Call) {
        reading?.cancel()
        guard let client else { return }
        reading = Task { [weak self] in
            guard self?.isCurrent(call.ticket, on: client) == true else { return }
            let reply = await RuleManagement.read(client, method: call.method, params: call.params)
            guard !Task.isCancelled, let self, self.client === client else { return }
            let received = clock()
            updateSerial(client.presenceSessionSerial())
            guard isCurrent(call.ticket, on: client) else { return }
            if case .answer(let body) = reply {
                send(.pageReply(ticket: call.ticket.number, body: body, clock: received))
            } else {
                send(.readEnded(ticket: call.ticket.number))
            }
        }
    }

    private func watch(_ call: Rules.Call) {
        watching?.1.cancel()
        guard let client else { return }
        let task = Task { [weak self] in
            guard self?.isCurrent(call.ticket, on: client) == true else { return }
            if let fields = RuleManagement.object(call.params),
               let watch = try? await client.watch(method: call.method, params: fields) {
                for await event in watch.events {
                    guard !Task.isCancelled, case let .notice(body) = event else { break }
                    guard self?.notice(body, from: call.ticket, on: client) == true else { break }
                }
                await watch.cancel()
            }
            guard !Task.isCancelled, let self, self.client === client else { return }
            updateSerial(client.presenceSessionSerial())
            if isCurrent(call.ticket, on: client) { send(.watchEnded(ticket: call.ticket.number)) }
        }
        watching = (call.ticket, task)
    }

    private func notice(_ body: Data, from ticket: Rules.Ticket, on client: any ComputerDevicesConnection) -> Bool {
        let received = clock()
        guard self.client === client else { return false }
        updateSerial(client.presenceSessionSerial())
        guard isCurrent(ticket, on: client) else { return false }
        send(.watchNotice(ticket: ticket.number, body: body, clock: received))
        return true
    }

    private func sign(_ ticket: Rules.Ticket, key: Data, statement: Data) {
        guard let device = checkedDevice, let client else {
            send(.signed(ticket: ticket.number, reply: .failed, clock: clock()))
            return
        }
        let name = CauseText().string(device)
        let reason = String(localized: .Computers.devicesUnpairAuthentication(device: name, computer: computer))
        let context = ApprovalAuthenticationContext(reason: reason)
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                context.invalidate()
                if signing?.0 == ticket { signing = nil }
            }
            guard isCurrent(ticket, on: client), let serial, let signer = signingKey(serial),
                  (try? signer.publicKeyX963()) == key,
                  (try? rules?.maySign(ticket, clock: clock())) == true else {
                send(.signed(ticket: ticket.number, reply: .failed, clock: clock()))
                return
            }
            let reply: Rules.SignReply
            do {
                let signature = if let signer = signer as? any ContextualApprovalSigner {
                    try await signer.sign(statement, context: context)
                } else {
                    try await signer.sign(statement, reason: reason)
                }
                reply = .signature(bytes: signature)
            } catch SecretFault.signingKeyUnavailable(.authenticationRefused) {
                reply = .cancelled
            } catch {
                reply = .failed
            }
            if self.client === client { updateSerial(client.presenceSessionSerial()) }
            send(.signed(ticket: ticket.number, reply: reply, clock: clock()))
        }
        signing = (ticket, context, task)
    }

    private func issue(_ queued: Rules.Call) async {
        let ticket = queued.ticket
        guard let client, isCurrent(ticket, on: client),
              await client.isOperationAvailable(queued.method), isCurrent(ticket, on: client), let serial else {
            updateSerial(client?.presenceSessionSerial())
            send(.mutationNotSent(ticket: ticket.number))
            return
        }
        let permit = DeviceWritePermit()
        // The operation was only queued. The machine returns the request to hand
        // to the transport now, and can decline it if anything on the list changed.
        guard let call = send(.dispatch(ticket: ticket.number, clock: clock()))?.dispatched else { return }
        let end: Rules.MutationReply
        if let fields = RuleManagement.object(call.params) {
            end = await Self.tracked(client, method: call.method, fields: fields, permit: {
                permit.use { client.presenceSessionSerial() == serial }
            })
        } else {
            end = .notSent
        }
        if self.client === client { updateSerial(client.presenceSessionSerial()) }
        send(.mutationReply(ticket: ticket.number, reply: end))
    }

    private nonisolated static func tracked(_ client: any ComputerDevicesConnection, method: String,
                                            fields: [String: any Sendable], permit: @Sendable @escaping () -> Bool) async -> Rules.MutationReply {
        do {
            return .reply(body: try await client.callTracked(method: method, params: fields, dispatchAllowed: permit).body)
        } catch {
            switch CallEnd(error) {
            case .answered(let body): return .reply(body: body)
            case .refused(let code, _, _): return .errorCode(code: code)
            case .didNotRun: return .notSent
            case .leftOut: return .unknown
            case .unknown: break
            }
            if let effect = (error as? ManagementTrackedCallError)?.effect {
                switch await client.settledMutation(effect: effect, method: method) {
                case .reply(let body): return .reply(body: body)
                case .refused(let error): return error.managementCode.map { .errorCode(code: $0) } ?? .unknown
                case .notSent: return .notSent
                case .indeterminate, .unknown: break
                }
            }
            // Some transport codes are definite refusals for these operations.
            // Only the shared rules interpret them; no code here means success.
            return error.managementCode.map { .errorCode(code: $0) } ?? .unknown
        }
    }

    /// Use the phone's pairing ID from the session that was open when the
    /// removal question appeared. Don't wait for a transport that ignores cancellation.
    func tellComputerWeAreLeaving(_ offer: Leave, timeout: Duration = .seconds(5)) async -> Bool {
        guard leave == offer, let client, let serial, client.presenceSessionSerial() == serial else { return false }
        if let leaving, leaving.0 == offer { return await leaving.1.value }
        let task = Task { await Self.leave(offer, on: client, serial: serial, timeout: timeout) }
        leaving = (offer, task)
        return await task.value
    }

    private nonisolated static func leave(_ offer: Leave, on client: any ComputerDevicesConnection,
                                          serial: UInt64, timeout: Duration) async -> Bool {
        let permit = DeviceWritePermit()
        let deadline = ContinuousClock.now + timeout
        let method = FedOperation.phoneLeave.rawValue
        return (try? await PageDeadline.run(within: timeout) {
            guard await client.isOperationAvailable(method) else { return false }
            let end = await Self.tracked(client, method: method, fields: ["pairing_id": offer.pairing], permit: {
                permit.use { client.presenceSessionSerial() == serial && ContinuousClock.now < deadline }
            })
            guard case .reply(let body) = end,
                  let reply = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
            return reply.isEmpty
        }) ?? false
    }
}

/// A session check at write time is not a reusable authorization. Even a
/// retry of a write proven unsent must be refused.
private final class DeviceWritePermit: Sendable {
    private let used = Mutex(false)

    func use(ifCurrent: () -> Bool) -> Bool {
        used.withLock {
            guard !$0 else { return false }
            $0 = true
            return ifCurrent()
        }
    }
}
