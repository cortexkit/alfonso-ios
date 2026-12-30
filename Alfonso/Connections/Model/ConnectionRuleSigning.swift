import Foundation
import Observation
import SignedKit

/// A tool rule uses the same review and identity check as plugin access, but goes to the service before it is published.
@MainActor @Observable
final class ConnectionRuleSigning: RecordSigning {
    @MainActor struct Phone {
        var keys = PermissionSigningKeys(registry: .shared)
        var machineIDs: () -> [String: String] = { ComputerMachineIDs.load() }
        var now: @Sendable () -> Date = { .now }
        var limit: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(10)) }
    }

    enum Reading: Sendable {
        case local(RuleAccess.OnlyHereReason?, fromMs: Int64?)
        case shared(RuleAccess)
        case refused(any Error)
        case unreadable, timedOut
    }

    private let decision: ConnectionRuleDecision
    private weak var model: ConnectionsModel?
    private let phone: Phone
    private let sheetGate = ConnectionDispatchGate()
    private var sending: ConnectionRuleSending?
    private var acceptedHere: ConnectionRuleSending.Result?
    private var ended = false
    private var change: String?
    @ObservationIgnored var onClose: () -> Void = {}

    init(_ decision: ConnectionRuleDecision, on computer: PermissionsComputer, model: ConnectionsModel) {
        (self.decision, self.model, self.phone) = (decision, model, model.ruleSigningPhone)
        super.init(on: computer, keys: phone.keys)
    }

    override var title: String { String(localized: .Connections.connSheetTitle) }
    override var changeLine: String? { change }
    override var now: Date { phone.now() }
    override var isOver: Bool { ended }
    override var canSign: Bool { super.canSign && model?.isCurrentRule(decision) == true }
    override var retryCutoffMs: Int64? {
        guard acceptedHere != nil, let until = signed?.publish.deliverUntilMs else { return nil }
        return min(until, .max - 1) + 1
    }

    static func read(_ decision: ConnectionRuleDecision, on computer: PermissionsComputer, phone: Phone) async -> Reading {
        let (values, result) = AsyncStream<Reading>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = Task {
            result.yield(await ask(decision, on: computer, phone: phone))
            result.finish()
        }
        let deadline = Task {
            do { try await phone.limit() } catch { return }
            result.finish()
        }
        defer { request.cancel(); deadline.cancel() }
        var iterator = values.makeAsyncIterator()
        return await iterator.next() ?? .timedOut
    }

    private static func ask(_ decision: ConnectionRuleDecision, on computer: PermissionsComputer, phone: Phone) async -> Reading {
        let request = ConnectionWire.Request.prepareRule(decision.request)
        guard await computer.client.isOperationAvailable(request.method) else { return .local(nil, fromMs: nil) }
        let body: Data
        do {
            body = try await computer.client.call(method: request.method, params: request.checkedParams())
        } catch {
            switch error.managementCode {
            case "unknown_method", "fed_unknown_operation": return .local(nil, fromMs: nil)
            case nil: return (error as? ManagementCallError)?.malformedReply == true ? .unreadable : .timedOut
            default: return .refused(error)
            }
        }
        let fonso: String?
        if case .agent(let id) = decision.request.holder, decision.request.target == nil { fonso = id } else { fonso = nil }
        let machine = phone.machineIDs()[computer.id]
        guard let read = try? RuleAccess(body, for: fonso, subject: decision.subject, tool: decision.request.action,
                                         place: .init(thisComputer: machine, fonsos: phone.keys.knownFonsos)) else { return .unreadable }
        switch read.access {
        case .onlyHere(let reason, let fromMs): return .local(reason, fromMs: fromMs)
        case .shared: return .shared(read)
        case .onlyNo: return .unreadable
        }
    }

    /// There is one permission line and it must be readable in full before the check becomes available.
    func review(_ read: RuleAccess) {
        guard case .shared(let grant, _, let size) = read.access, let records = read.records,
              let part = Content.Part(grant), size <= 1_048_576 else { return stop(notAdded(PermissionSigningWords.unreadable)) }
        show(.init(parts: [part]), from: records)
    }

    private func prepareAnother() async {
        guard model?.isCurrentRule(decision) == true else { return stop(notAdded(PermissionSigningWords.changed)) }
        startReading()
        let read = await Self.read(decision, on: computer, phone: phone)
        guard !Task.isCancelled, sheetGate.allows, model?.isCurrentRule(decision) == true else {
            return stop(notAdded(PermissionSigningWords.changed))
        }
        switch read {
        case .shared(let access): review(access)
        case .local: stop(notAdded(PermissionSigningWords.changed))
        case .refused(let error): finishRule(.refused(error))
        case .unreadable: stop(notAdded(PermissionSigningWords.unreadable), again: .prepare)
        case .timedOut: stop(notAdded(PermissionSigningWords.notReached(computer.name)), again: .prepare)
        }
    }

    override func prepare() async {
        guard signed == nil, begin() else { return }
        defer { finish() }
        await prepareAnother()
    }

    override func isVerified() async {
        guard let signed else { return }
        sending = ConnectionRuleSending(decision.request, on: computer, signature: signed, now: phone.now)
        await sendRule()
    }

    override func sendAgain() async {
        guard sending != nil, signed != nil, begin() else { return }
        defer { finish() }
        await sendRule()
    }

    private func sendRule() async {
        guard let sending, let signed else { return }
        showProgress()
        let result = await sending.send { await sendGate(for: signed) }
        switch result {
        case .changed:
            discardSignature()
            self.sending = nil
            change = PermissionSigningWords.changed
            await prepareAnother()
        case .held:
            if model?.isCurrentRule(decision) != true {
                discardSignature()
                self.sending = nil
                stop(notAdded(PermissionSigningWords.changed))
            } else if nowMs > signed.publish.deliverUntilMs {
                discardSignature()
                self.sending = nil
                stop(notAdded(PermissionSigningWords.tooLate), again: .prepare)
            } else {
                stop(notAdded(PermissionSigningWords.notSent(computer.name)), again: .send)
            }
        case .unconfirmed: stop(PermissionSigningWords.unconfirmed(computer.name), again: .send)
        case .retryable(let uncertain):
            let line = uncertain ? PermissionSigningWords.unconfirmed(computer.name) : notAdded(PermissionSigningWords.refused(computer.name))
            stop(line, again: .send)
        case .acceptedHereOnly:
            guard sheetGate.allows else { return finishRule(result) }
            acceptedHere = result
            stop(String(localized: .Connections.connRuleNotShared(computer: computer.name)),
                 again: nowMs <= signed.publish.deliverUntilMs ? .send : nil)
        case .accepted, .refused: finishRule(result)
        }
    }

    private func sendGate(for signed: Signed) async -> (@Sendable () -> Bool)? {
        guard let model, model.isCurrentRule(decision), sheetGate.allows, isShown(),
              let id = computer.client.computerID,
              let registration = await keys.registry.current(computerID: id, client: computer.client),
              registration.keyFingerprint == signed.registration.keyFingerprint,
              let validity = keys.registry.validity(for: registration, computerID: id),
              let session = computer.client as? any GrantBatchSessionSnapshot else { return nil }
        let fresh: ConnectionRead<ConnectionWire.PolicyList> = await ConnectionWire.read(
            .policies(connectionID: decision.request.connectionID), on: computer.client)
        guard let policy = decision.policy, fresh.value?.uniquePolicy(for: policy.action) == policy,
              let isSame = model.watchRule(decision), sheetGate.allows else { return nil }
        return { [sheetGate, now = phone.now, until = signed.publish.deliverUntilMs] in
            isSame() && sheetGate.allows && validity.isValid
                && session.presenceSessionSerial() == registration.session
                && now().timeIntervalSince1970 * 1_000 <= Double(until)
        }
    }

    private func finishRule(_ result: ConnectionRuleSending.Result) {
        defer { ended = true }
        acceptedHere = nil
        discardSignature()
        sending = nil
        model?.ruleSigningFinished(result, for: decision)
    }

    override func sheetIsGone() {
        sheetGate.invalidate()
        if !isBusy, let acceptedHere { finishRule(acceptedHere) }
        onClose()
    }

    private func notAdded(_ line: String) -> String { Self.notAdded(line) }

    static func notAdded(_ line: String) -> String { "\(String(localized: .Connections.connNotAdded)) \(line)" }
}

extension ConnectionsModel {
    func watchRule(_ decision: ConnectionRuleDecision) -> (@Sendable () -> Bool)? {
        guard let context = context(for: decision.presentation.key), let source = source(for: decision.presentation.key) else { return nil }
        let gate = ConnectionDispatchGate()
        // The transport can wait for admission after the read. A change to the draft or its facts must close the gate there too.
        let isCurrent = withObservationTracking { isCurrentRule(decision) } onChange: { gate.invalidate() }
        guard isCurrent else { return nil }
        return { [contextGate = context.gate] in gate.allows && contextGate.allows && source.isCurrentRuleSource }
    }
}
