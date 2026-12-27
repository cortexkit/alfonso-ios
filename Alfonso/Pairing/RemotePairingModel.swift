import Foundation
import Observation
import SubcFed

/// Presentation labels only. The SDK owns the receipt and authenticates any grant.
struct RemotePairingHint: Codable, Equatable {
    let targetKey: String
    let targetName: String
    let confirmerName: String
}

struct RemotePairingTarget {
    let computer: AccountComputer
    let registryRow: RdvRegistryRow
}

struct RemotePairingHints {
    private struct Record: Codable {
        let scope: String
        let hint: RemotePairingHint
    }

    private static let key = "fed.remote-pairing.labels"
    let read: () -> RemotePairingHint?
    let write: (RemotePairingHint?) -> Void

    static func local(account: FedSettings, phoneKey: String?, defaults: UserDefaults = AppStores.current.settings) -> Self {
        guard let phoneKey, !account.accountKeyId.isEmpty else {
            return Self(read: { nil }, write: { _ in })
        }
        let scope = "\(account.accountULID):\(account.accountKeyId):\(account.accountSigningPubkeyHex):\(phoneKey)"
        let scopedKey = "\(key).\(scope)"
        func legacyRecord() -> Record? {
            guard let data = defaults.data(forKey: key),
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.scope == scope
            else { return nil }
            return record
        }
        return Self(read: {
            if let data = defaults.data(forKey: scopedKey) {
                return try? JSONDecoder().decode(RemotePairingHint.self, from: data)
            }
            return legacyRecord()?.hint
        }, write: { hint in
            guard let hint else {
                defaults.removeObject(forKey: scopedKey)
                if legacyRecord() != nil { defaults.removeObject(forKey: key) }
                return
            }
            if let data = try? JSONEncoder().encode(hint) {
                defaults.set(data, forKey: scopedKey)
                if legacyRecord() != nil { defaults.removeObject(forKey: key) }
            }
        })
    }
}

/// SubcFed keeps one remote-pairing receipt per account and phone, in the
/// Keychain: the record that the person confirmed a code match, kept until the
/// target computer's answer has been read. Starting a new attempt deletes it, so
/// two attempts must never run at once. This owner outlives the pairing views:
/// one presenter at a time may start, confirm or check status, and a departing
/// attempt finishes cancelling before the next one begins.
@MainActor final class RemotePairingOwner {
    let dialer: any RemotePairingDialer
    private var presenter: UUID?
    private(set) var retirement: Task<Void, Never>?
    private(set) var receiptRevision = UUID()

    init(dialer: any RemotePairingDialer) { self.dialer = dialer }

    func permits(_ id: UUID) -> Bool { presenter == nil || presenter == id }
    func isPresented(by id: UUID) -> Bool { presenter == id }

    func claim(_ id: UUID) -> Bool {
        guard permits(id) else { return false }
        presenter = id
        invalidateReceiptReads()
        return true
    }

    func invalidateReceiptReads() { receiptRevision = UUID() }

    func retire(_ id: UUID, pending: (any RemotePairingAttempt)?, operation: Task<Void, Never>?, releasing: Bool) {
        guard presenter == id else { return }
        if releasing { presenter = nil }
        invalidateReceiptReads()
        guard pending != nil || operation != nil else { return }
        operation?.cancel()
        let previous = retirement
        retirement = Task { [dialer] in
            await previous?.value
            if let pending {
                await pending.cancel()
            } else {
                await dialer.cancelOperation()
            }
            await operation?.value
        }
    }
}

@MainActor @Observable final class RemotePairingModel {
    enum Step: Equatable {
        case connecting(String)
        case compare(code: String, target: String, confirmer: String)
        case waiting(target: String, confirmer: String)
        case message(RemotePairingMessage)
        case saving, granted
    }

    private(set) var step: Step?
    private(set) var hasUnfinished = false
    private(set) var isChecking = false
    var isWorking: Bool { operation != nil }
    var unfinishedText: String {
        stoppedTarget.map { RemotePairingMessage.stoppedWaiting($0, canCheck: true).text } ?? String(localized: .Pairing.pairingDidNotFinish)
    }
    @ObservationIgnored private let owner: RemotePairingOwner
    @ObservationIgnored private let hints: RemotePairingHints
    @ObservationIgnored private let save: (PairedComputer) async -> Void
    private var operation: Task<Void, Never>?
    @ObservationIgnored private let presenterID = UUID()
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var inspection = UUID()
    @ObservationIgnored private var attempt: (any RemotePairingAttempt)?
    @ObservationIgnored private var selected: RemotePairingTarget?
    @ObservationIgnored private var hint: RemotePairingHint?
    @ObservationIgnored private var targetName: String?
    private var stoppedTarget: String?

    init(
        owner: RemotePairingOwner, hints: RemotePairingHints,
        save: @escaping (PairedComputer) async -> Void
    ) {
        self.owner = owner
        self.hints = hints
        self.save = save
    }

    #if DEBUG
    func setFixtureStep(_ step: Step?) { self.step = step }
    #endif

    func inspectReceipt() async {
        let probe = UUID()
        inspection = probe
        let revision = owner.receiptRevision
        await owner.retirement?.value
        guard owner.permits(presenterID), operation == nil, attempt == nil,
              inspection == probe, owner.receiptRevision == revision, !Task.isCancelled else { return }
        let present = try? await owner.dialer.hasReceipt()
        guard inspection == probe, owner.receiptRevision == revision, !Task.isCancelled else { return }
        // A failed read isn't evidence that the receipt is gone.
        hasUnfinished = present != false
    }

    @discardableResult
    func start(_ target: RemotePairingTarget) -> Task<Void, Never>? {
        guard operation == nil, attempt == nil, owner.claim(presenterID) else { return nil }
        let computer = target.computer
        selected = target
        hint = nil
        stoppedTarget = nil
        hasUnfinished = false
        targetName = computer.name
        step = .connecting(computer.name)
        return run { [self] current in
            let pending = try await owner.dialer.pair(target.registryRow)
            guard current == generation else { await pending.cancel(); return }
            // Rendezvous setup may fail before the SDK touches the old receipt.
            // The SDK removes the old receipt before returning a pending attempt.
            hints.write(nil)
            attempt = pending
            targetName = pending.targetName
            hint = RemotePairingHint(targetKey: computer.key, targetName: pending.targetName, confirmerName: pending.confirmerName)
            step = .compare(code: pending.code, target: pending.targetName, confirmer: pending.confirmerName)
        }
    }

    @discardableResult
    func confirm(_ matches: Bool) -> Task<Void, Never>? {
        guard operation == nil, case let .compare(_, target, confirmer) = step, let attempt else { return nil }
        owner.invalidateReceiptReads()
        if matches {
            // Write labels before the SDK persists its positive-match receipt.
            hints.write(hint)
            step = .waiting(target: target, confirmer: confirmer)
        } else {
            step = .message(.mismatch)
        }
        return run { [self] current in
            let outcome = try await attempt.confirmMatch(matches)
            guard current == generation else { return }
            self.attempt = nil
            if matches { await accept(outcome, current: current) }
        }
    }

    @discardableResult
    func openUnfinished() -> Task<Void, Never>? {
        guard hasUnfinished, operation == nil, attempt == nil, owner.claim(presenterID) else { return nil }
        selected = nil
        hint = hints.read()
        targetName = hint?.targetName
        step = .message(stoppedTarget.map { .stoppedWaiting($0, canCheck: true) } ?? .answerLost(targetName))
        return checkAgain()
    }

    @discardableResult
    func checkAgain() -> Task<Void, Never>? {
        guard operation == nil, attempt == nil, case let .message(message) = step, message.action == .checkAgain,
              owner.claim(presenterID) else { return nil }
        isChecking = true
        return run { [self] current in
            let outcome = try await owner.dialer.checkStatus()
            guard current == generation else { return }
            await accept(outcome, current: current)
        }
    }

    /// Recovery has no live selection; the person must choose a computer again.
    func retry() -> Bool {
        guard operation == nil, case let .message(message) = step, message.action == .tryAgain else { return false }
        guard let computer = selected else { return false }
        return start(computer) != nil
    }

    @discardableResult
    func cancel() -> Task<Void, Never>? {
        switch step {
        case .connecting:
            retire(releasing: false)
            step = .message(.cancelled)
        case let .waiting(target, _):
            stoppedTarget = target
            retire(releasing: false)
            let retiring = RemotePairingMessage.stoppedWaiting(target, action: .none)
            step = .message(retiring)
            let current = generation
            return Task {
                await inspectReceipt()
                guard current == generation, step == .message(retiring) else { return }
                step = .message(.stoppedWaiting(target, canCheck: hasUnfinished))
            }
        default:
            break
        }
        return nil
    }

    /// Called when navigation starts; `onDisappear` is only a fallback.
    @discardableResult
    func pageHidden() -> Task<Void, Never>? {
        guard step != .saving, step != .granted else { return nil }
        leave()
        return Task { await inspectReceipt() }
    }

    func leave() {
        guard step != .saving, step != .granted, owner.isPresented(by: presenterID) else { return }
        if case let .waiting(target, _) = step { stoppedTarget = target }
        retire(releasing: true)
    }

    private func retire(releasing: Bool) {
        let retiring = operation
        let pending = attempt
        generation = UUID()
        operation = nil
        attempt = nil
        isChecking = false
        owner.retire(presenterID, pending: pending, operation: retiring, releasing: releasing)
    }

    private func run(_ work: @escaping (UUID) async throws -> Void) -> Task<Void, Never> {
        let current = generation
        let previous = owner.retirement
        let task = Task {
            defer {
                if current == generation {
                    isChecking = false
                    operation = nil
                }
            }
            await previous?.value
            guard current == generation else { return }
            do {
                try await work(current)
            } catch {
                guard current == generation else { return }
                if let attempt {
                    self.attempt = nil
                    await attempt.cancel()
                    guard current == generation else { return }
                }
                let failure: FedRemotePairingError
                if (error as? FedPushServiceRefusal) == .accountDeletionPending {
                    failure = .refused(code: FedPushServiceRefusal.accountDeletionPending.rawValue)
                } else {
                    failure = (error as? FedRemotePairingError) ?? (error is CancellationError ? .cancelled : .protocolViolation)
                }
                if failure == .noReceipt {
                    hints.write(nil)
                    hasUnfinished = false
                }
                if let message = RemotePairingMessage.failure(failure, target: targetName) {
                    step = .message(message)
                }
            }
        }
        operation = task
        return task
    }

    private func accept(_ outcome: RemotePairingOutcome, current: UUID) async {
        switch outcome {
        case let .granted(key, name):
            let hex = HexEncoding.encode(key)
            guard let hint, HexEncoding.decode(hint.targetKey) == key else {
                hints.write(nil)
                hasUnfinished = false
                stoppedTarget = nil
                if let failure = RemotePairingMessage.failure(.wrongTargetKey, target: targetName) {
                    step = .message(failure)
                }
                return
            }
            let confirmedOn = hint.confirmerName
            hints.write(nil)
            hasUnfinished = false
            stoppedTarget = nil
            step = .saving
            await save(PairedComputer(peerPublicKeyHex: hex, name: name, confirmedOn: confirmedOn))
            guard current == generation else { return }
            step = .granted
            owner.retire(presenterID, pending: nil, operation: nil, releasing: true)
        case .notGranted:
            hints.write(nil)
            hasUnfinished = false
            stoppedTarget = nil
            step = .message(.notGranted(targetName))
        case .checkStatus:
            hasUnfinished = true
            step = .message(.answerLost(targetName))
        }
    }
}
