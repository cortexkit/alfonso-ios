import Foundation
import Observation

@MainActor @Observable final class CatalogKeySave {
    enum Failure: Error, Equatable {
        case invalidInput, setupRequired, authentication, reviewUnavailable, reviewChanged, changedForm, requestAlreadyStarted
        /// A read before sending got no answer from the computer.
        case connectionUnavailable
    }

    enum State: Equatable {
        case editing, sealing, checkingDevice, rechecking, sending
        case failed(Failure), outcome(CatalogKeyClient.Outcome), closed
    }

    struct Dependencies {
        var authenticator: any OperatorAuthenticating = DeviceOwnerOperatorAuthenticator()
        var loadKey: () throws -> SecretDepositKey? = { try SecretPhoneKeyStore.device.existingDeposit() }
        var seal: (SecretDepositTarget, String, String?, String, CatalogKeyDeposit.Material, SecretDepositKey) throws -> CatalogKeyDeposit.Prepared =
            CatalogKeyDeposit.prepare
    }

    let binding: CatalogKeyBinding
    let lease: CatalogKeyBinding.Lease
    private(set) var retainedOutcome: CatalogKeyOutcome?
    private var phase = State.editing
    private let store: CatalogReviewStore
    private let dependencies: Dependencies
    private let reviewFailed: (CatalogReviewReadFailure) -> Void
    private let formChanged: () -> Void
    @ObservationIgnored private var input: (material: CatalogKeyDeposit.Material, label: String?)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var readingReview = false

    #if DEBUG
    var hasInputForTesting: Bool { input != nil }
    #endif

    /// `formChanged` runs when the computer's description no longer offers
    /// this form, so the review can stop offering the description it came from.
    init(lease: CatalogKeyBinding.Lease, store: CatalogReviewStore, dependencies: Dependencies,
         reviewFailed: @escaping (CatalogReviewReadFailure) -> Void, formChanged: @escaping () -> Void = {}) {
        binding = lease.binding
        self.lease = lease
        self.store = store
        self.dependencies = dependencies
        self.reviewFailed = reviewFailed
        self.formChanged = formChanged
        expiryTask = Task { [weak self, binding] in
            while !Task.isCancelled {
                let remaining = binding.review.expiresAtMilliseconds - max(0, binding.nowMilliseconds())
                if remaining <= 0 { self?.close(); return }
                do { try await Task.sleep(for: .milliseconds(remaining)) }
                catch { return }
            }
        }
    }

    var state: State {
        guard case .outcome = phase else { return phase }
        guard case .outcome(let outcome, _)? = retainedOutcome?.status else { return .closed }
        return .outcome(outcome)
    }

    @discardableResult
    func save(_ material: CatalogKeyDeposit.Material, label: String? = nil) -> Task<Void, Never>? {
        guard state == .editing, lease.isLive else { return nil }
        guard material.form == binding.form else { finish(.failed(.invalidInput)); return nil }
        guard store.reserveKeySave(lease) else {
            if lease.isLive { finish(.failed(.requestAlreadyStarted)) }
            return nil
        }
        input = (material, label)
        phase = .sealing
        let task = Task { [weak self] in
            guard let self else { return }
            await run()
        }
        self.task = task
        return task
    }

    func close() {
        lease.revoke()
        retainedOutcome?.close()
        input = nil
        expiryTask?.cancel()
        expiryTask = nil
        // An outstanding review read can still disprove the package decision.
        // An outstanding deposit can still return a receipt. Neither may
        // continue the save or change the form after its lease is revoked.
        if !readingReview, phase != .sending { task?.cancel() }
        task = nil
        if phase != .closed {
            phase = .closed
            store.endKeySave(lease.id)
        }
    }

    private var current: Bool { lease.isLive && !Task.isCancelled }

    private func finish(_ state: State) {
        lease.revoke()
        input = nil
        expiryTask?.cancel()
        expiryTask = nil
        task = nil
        phase = state
        store.endKeySave(lease.id)
    }

    private func run() async {
        defer { if task != nil { close() } }
        guard current else { return }
        let management = binding.peer.client
        let client = CatalogKeyClient(management: management)
        let target: SecretDepositTarget
        do { target = try await client.depositTarget(computerID: binding.computerKey) }
        catch {
            if current { finish(.failed(Self.targetFailure(error))) }
            return
        }
        guard current else { return }
        let prepared: CatalogKeyDeposit.Prepared
        do { prepared = try prepare(target: target) }
        catch { finish(.failed(error)); return }

        phase = .checkingDevice
        do { try await dependencies.authenticator.authenticate(action: .saveCatalogKey) }
        catch {
            if current { finish(.failed(.authentication)) }
            return
        }
        guard current else { return }
        phase = .rechecking

        let get: Result<Data, any Error>
        readingReview = true
        do {
            let request = CatalogReviewRequest.get(binding.review.id)
            get = .success(try await CatalogReviewClient(management: management).read(request))
        } catch { get = .failure(error) }
        readingReview = false
        guard binding.peer.isLive else { return }
        let read = CatalogReviewReadOutcome<CatalogReview>.receiving(get, pageIsOpen: current) { data in
            let review = try CatalogReview.decode(data)
            try binding.check(review)
            return review
        }
        if case .failure(let failure) = read {
            // Withdraw permission to install before ending the save lease.
            if failure.invalidatesReview {
                let wasRechecking = current && phase == .rechecking
                reviewFailed(failure)
                if wasRechecking, phase == .rechecking { finish(.failed(.reviewChanged)) }
            } else if current {
                finish(.failed(.reviewUnavailable))
            }
            return
        }
        guard current, case .value = read else { return }

        let request = CatalogSignIns.Request(addresses: [], providers: [binding.group.provider])
        let description: Data
        do { description = try await management.connectionStatus(request) }
        catch {
            guard current else { return }
            if case .transport = error { finish(.failed(.connectionUnavailable)) } else { finishChangedForm() }
            return
        }
        guard current else { return }
        var status = CatalogSignIns()
        guard (try? status.receive(description, for: request)) != nil,
              status.providers[binding.group.provider] == binding.provider else {
            finishChangedForm()
            return
        }
        let confirmedTarget: SecretDepositTarget
        do { confirmedTarget = try await client.depositTarget(computerID: binding.computerKey) }
        catch {
            if current { finish(.failed(Self.targetFailure(error))) }
            return
        }
        guard current else { return }
        guard confirmedTarget == target else { finish(.failed(.setupRequired)); return }

        guard let entry = store.beginKeySave(lease) else { return }
        phase = .sending
        retainedOutcome = CatalogKeyOutcome(binding: .init(displayID: binding.displayID, authorization: binding.authorization,
            review: binding.review, group: binding.group, computerName: binding.computerName, presentation: binding.presentation,
            entry: entry, nowMilliseconds: binding.nowMilliseconds), store: store)
        let lease = self.lease
        let outcome = await client.deposit(prepared) { lease.isLive && !Task.isCancelled }
        store.finishKeySave(entry, outcome: outcome)
        guard current else { return }
        finish(.outcome(outcome))
    }

    /// Only a read with no answer is a connection failure. Every answer that
    /// doesn't name this computer's key, coded or unreadable, means setup.
    private static func targetFailure(_ error: any Error) -> Failure {
        error is CatalogKeyClient.Unreachable ? .connectionUnavailable : .setupRequired
    }

    private func finishChangedForm() {
        finish(.failed(.changedForm))
        formChanged()
    }

    private func prepare(target: SecretDepositTarget) throws(Failure) -> CatalogKeyDeposit.Prepared {
        defer { input = nil }
        guard let input else { throw .invalidInput }
        guard let key = try? dependencies.loadKey() else { throw .setupRequired }
        do {
            return try dependencies.seal(target, binding.group.provider, input.label, binding.group.connectRef, input.material, key)
        } catch { throw .invalidInput }
    }
}

/// A read-only child of the review. The store can settle its request after this child closes.
@MainActor @Observable final class CatalogKeyOutcome {
    let binding: CatalogKeyOutcomeBinding
    private let store: CatalogReviewStore
    private var closed = false

    init(binding: CatalogKeyOutcomeBinding, store: CatalogReviewStore) {
        self.binding = binding
        self.store = store
    }

    var status: CatalogReviewStore.KeySaveStatus? { closed ? nil : store.keySaveStatus(for: binding) }

    var canCheck: Bool {
        if case .outcome(.checkable, checking: false)? = status { return true }
        return false
    }

    var unconfirmedMessage: String {
        "\(binding.computerName ?? "The computer") may already have the key. Check on that computer before adding another key."
    }

    @discardableResult
    func checkStatus() -> Task<Void, Never>? {
        guard !closed else { return nil }
        return store.checkKeySave(binding)
    }

    func close() { closed = true }
}
