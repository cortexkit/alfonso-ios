import Foundation
import Observation

/// Names the computer refused in one open form because a key already uses
/// them. An empty name stands for a save sent without one.
struct RefusedKeyNames: Equatable, Sendable {
    private var names: [String] = []

    var isEmpty: Bool { names.isEmpty }

    mutating func insert(_ name: String?) { names.append(name ?? "") }

    func contains(_ name: String) -> Bool {
        names.contains { $0.utf8.elementsEqual(name.utf8) }
    }

    /// Once any save is refused, the next one needs a name not yet refused.
    func allow(_ name: String?) -> Bool {
        guard !isEmpty else { return true }
        guard let name, !name.isEmpty else { return false }
        return !contains(name)
    }
}

/// One form for a key, and the save that comes of it. The form belongs to one need, and closes when that is gone.
@MainActor @Observable final class KeySave {
    enum Failure: Error, Equatable {
        case invalidInput, setupRequired, authentication, changedForm
        /// A read before sending got no answer from the computer.
        case connectionUnavailable
    }

    enum State: Equatable {
        case editing, sealing, checkingDevice, rechecking, sending
        case failed(Failure), outcome(KeyDepositClient.Outcome), closed
    }

    enum Status: Equatable {
        case sending
        case outcome(KeyDepositClient.Outcome, checking: Bool)
    }

    struct Dependencies {
        var authenticator: any OperatorAuthenticating = DeviceOwnerOperatorAuthenticator()
        var loadKey: () throws -> SecretDepositKey? = { try SecretPhoneKeyStore.device.existingDeposit() }
        var seal: (SecretDepositTarget, String, String?, String, SealedKey.Material, SecretDepositKey) throws -> SealedKey.Prepared =
            SealedKey.prepare
    }

    let route: KeyRoute
    let need: KeyNeed
    let provider: SignInStatuses.Provider?
    /// What asks for the key, as the person knows it.
    let origins: [String]
    private(set) var state: State
    private(set) var checking = false
    private(set) var refusedNames = RefusedKeyNames()
    /// Whether the computer offered another form when it came to saving. It stays true after the form has closed.
    @ObservationIgnored private(set) var formHasChanged = false
    private let lifetime = RevocableLease()
    private let dependencies: Dependencies
    private let now: @Sendable () -> Int64
    private let changed: () -> Void
    private let saved: () -> Void
    @ObservationIgnored private var input: (SealedKey.Material, String?)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// The typed key goes at once when the account, the pairing or the connection ends, and not only with the next question to the computer.
    @ObservationIgnored private var bindingEnd: LeaseEnd?
    /// The save this form sent or found unsettled, until it is definitely answered.
    @ObservationIgnored private var deposit: KeyDeposit?

    init(route: KeyRoute, need: KeyNeed, provider: SignInStatuses.Provider?, origins: [String],
         failure: Failure? = nil, dependencies: Dependencies = .init(),
         now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         changed: @escaping () -> Void, saved: @escaping () -> Void) {
        self.route = route
        self.need = need
        let unsettled = KeyDeposits.current(on: route)?.deposit(for: need, at: now())
        self.provider = unsettled?.provider ?? provider
        self.origins = origins
        self.dependencies = dependencies
        self.now = now
        self.changed = changed
        self.saved = saved
        if let unsettled {
            state = .sending
            follow(unsettled)
        } else if route.bindingIsLive {
            state = failure.map(State.failed) ?? (provider?.keyForm == nil ? .failed(.setupRequired) : .editing)
        } else {
            state = .closed
        }
        bindingEnd = route.binding.map { binding in
            LeaseEnd(of: binding) { [weak self] in Task { @MainActor in self?.close() } }
        }
    }

    var title: String { provider?.name ?? ProviderNames.byID[need.provider] ?? need.provider }

    /// The name an unsettled save was sent under.
    var sentName: String? { deposit?.name }

    private var canInvalidate: Bool {
        switch state {
        case .sending, .outcome, .closed: false
        default: lifetime.isLive
        }
    }

    #if DEBUG
    var hasInputForTesting: Bool { input != nil }
    #endif

    func stopWatching() {
        watch?.cancel()
        watch = nil
    }

    func startWatching() {
        guard requireLiveBinding(), watch == nil, canInvalidate else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.nextCheck else { return }
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.checkForReplacement()
            }
        }
    }

    private var nextCheck: Duration? {
        guard canInvalidate else { return nil }
        let remaining = need.expiresAtMs.map { max(0, $0) - max(0, now()) } ?? 30_000
        return .milliseconds(min(30_000, max(0, remaining)))
    }

    func checkForReplacement() async {
        guard canInvalidate, requireLiveBinding() else { return }
        guard route.namesVault(need.vault), need.isUnexpired(at: now()) else { invalidate(); return }
        let read: Result<[KeyNeed], any Error>
        do { read = .success(try await readNeeds()) }
        catch { read = .failure(error) }
        guard !Task.isCancelled, canInvalidate, requireLiveBinding() else { return }
        // A failed refresh isn't proof of replacement. The save must still recheck before sending.
        if case .success(let needs) = read, matchingNeed(in: needs) == nil { invalidate() }
    }

    func close() {
        guard state != .closed else { return }
        stopWatching()
        lifetime.revoke()
        input = nil
        // A deposit that reached the transport still needs its tracked result.
        if state != .sending { task?.cancel() }
        state = .closed
    }

    func background() {
        stopWatching()
        switch state {
        case .rechecking where deposit != nil:
            // The first send may have arrived, so this can't end as a key that wasn't sent.
            task?.cancel()
            task = nil
            state = .outcome(.unconfirmed)
        case .sealing, .checkingDevice, .rechecking: close()
        default: break
        }
    }

    @discardableResult
    func save(_ material: SealedKey.Material, label: String? = nil) -> Task<Void, Never>? {
        guard state == .editing, isCurrent() else { return nil }
        guard route.namesVault(need.vault), need.isUnexpired(at: now()) else { invalidate(); return nil }
        guard refusedNames.allow(label) else { return nil }
        if let unsettled = KeyDeposits.current(on: route)?.deposit(for: need, at: now()) {
            follow(unsettled)
            return nil
        }
        guard let form = material.form, form == provider?.keyForm, SealedKey.isValidReference(need.connectRef) else {
            state = .failed(.invalidInput)
            return nil
        }
        input = (material, label)
        state = .sealing
        let task = Task { [weak self] in
            guard let self else { return }
            await run()
        }
        self.task = task
        return task
    }

    /// Every read here also shows whether an unsettled save still has a need.
    private func readNeeds() async throws -> [KeyNeed] {
        let needs = try await route.read()
        KeyDeposits.current(on: route)?.receive(needs, on: route, at: now())
        return needs
    }

    private func matchingNeed(in needs: [KeyNeed]) -> KeyNeed? {
        let time = now()
        guard need.isUnexpired(at: time) else { return nil }
        return needs.first { need.matches($0) && $0.isUnexpired(at: time) && route.namesVault($0.vault) }
    }

    private func invalidate() {
        guard canInvalidate else { return }
        if let deposit { KeyDeposits.current(on: route)?.drop(deposit) }
        close()
        changed()
    }

    private func requireLiveBinding() -> Bool {
        guard route.bindingIsLive else { close(); return false }
        return true
    }

    private func isCurrent() -> Bool {
        lifetime.isLive && !Task.isCancelled && requireLiveBinding()
    }

    private func prepare(_ target: SecretDepositTarget) throws -> SealedKey.Prepared {
        defer { input = nil }
        guard let (material, label) = input else { throw Failure.invalidInput }
        guard let key = try? dependencies.loadKey() else { throw Failure.setupRequired }
        do { return try dependencies.seal(target, need.provider, label, need.connectRef, material, key) }
        catch { throw Failure.invalidInput }
    }

    private func run() async {
        defer { input = nil; task = nil }
        guard isCurrent() else { return }
        guard route.namesVault(need.vault) else { invalidate(); return }
        let client = KeyDepositClient(management: route.client)
        do {
            let target = try await client.depositTarget(computerID: route.computerID)
            guard isCurrent() else { return }
            let prepared = try prepare(target)

            state = .checkingDevice
            do { try await dependencies.authenticator.authenticate(action: .saveCatalogKey) }
            catch { if isCurrent() { state = .failed(.authentication) }; return }
            guard isCurrent() else { return }
            state = .rechecking

            let currentProvider = try await route.provider(need.provider)
            guard isCurrent() else { return }
            guard currentProvider?.keyForm == provider?.keyForm else {
                formHasChanged = true
                state = .failed(.changedForm)
                return
            }
            let confirmed = try await client.depositTarget(computerID: route.computerID)
            guard isCurrent() else { return }
            guard confirmed == target else { state = .failed(.setupRequired); return }

            // Read the need last so older form or vault checks cannot stand in for it.
            let needs: [KeyNeed]
            do { needs = try await readNeeds() }
            catch { if isCurrent() { state = .failed(.connectionUnavailable) }; return }
            guard isCurrent() else { return }
            guard let confirmedNeed = matchingNeed(in: needs) else { invalidate(); return }

            guard let deposits = KeyDeposits.current(on: route) else { return }
            if let unsettled = deposits.deposit(for: need, at: now()) {
                // Another window sent a key for this need while this one was checking.
                follow(unsettled)
                return
            }
            let deposit = KeyDeposit(place: route.place, need: confirmedNeed, provider: provider,
                                         target: target, prepared: prepared)
            self.deposit = deposit
            await send(deposit, for: confirmedNeed)
        } catch {
            guard isCurrent() else { return }
            if let failure = error as? Failure { state = .failed(failure) }
            else if error is KeyDepositClient.Unreachable || Self.isTransport(error) {
                state = .failed(.connectionUnavailable)
            } else { state = .failed(.setupRequired) }
        }
    }

    private func send(_ deposit: KeyDeposit, for confirmedNeed: KeyNeed) async {
        guard let deposits = KeyDeposits.current(on: route) else { return }
        stopWatching()
        state = .sending
        let lifetime = lifetime, route = route, need = need, now = now
        let result = await deposits.send(deposit, through: KeyDepositClient(management: route.client)) {
            let time = now()
            return lifetime.isLive && !Task.isCancelled && need.isUnexpired(at: time)
                && confirmedNeed.isUnexpired(at: time) && route.bindingIsLive
        }.value
        await receive(result, for: confirmedNeed)
    }

    /// Shows a save already under way or unanswered instead of an empty form.
    private func follow(_ deposit: KeyDeposit) {
        self.deposit = deposit
        input = nil
        stopWatching()
        let answer: Task<KeyDepositClient.Outcome, Never>
        switch deposit.activity {
        case .sending(let task):
            state = .sending
            answer = task
        case .checking(let task):
            state = .outcome(deposit.outcome ?? .unconfirmed)
            checking = true
            answer = task
        case nil:
            state = .outcome(deposit.outcome ?? .unconfirmed)
            return
        }
        Task { [weak self] in
            let result = await answer.value
            await self?.receive(result, for: deposit.need)
        }
    }

    private func receive(_ result: KeyDepositClient.Outcome, for confirmedNeed: KeyNeed) async {
        guard requireLiveBinding() else { return }
        if isCurrent(), result == .notSent || result == .unconfirmed,
           !need.isUnexpired(at: now()) || !confirmedNeed.isUnexpired(at: now()) {
            close()
            changed()
            return
        }
        if isCurrent(), result == .refused(.exists) {
            let stillNeeded = await stillNeedsKey(confirmedNeed)
            guard isCurrent() else { return }
            guard stillNeeded else {
                close()
                changed()
                return
            }
            refusedNames.insert(deposit?.name)
            deposit = nil
            checking = false
            state = .editing
            return
        }
        if isCurrent() {
            checking = false
            state = .outcome(result)
        }
        if case .saved = result, route.bindingIsLive { saved() }
    }

    /// Whether the exact request can be sent again. Those bytes are already
    /// approved, so sending them needs no new identity check.
    var canTryAgain: Bool {
        deposit != nil && state == .outcome(.unconfirmed) && !checking && lifetime.isLive && route.bindingIsLive
    }

    @discardableResult
    func tryAgain() -> Task<Void, Never>? {
        guard requireLiveBinding(), canTryAgain, let deposit, isInStep(with: deposit) else { return nil }
        state = .rechecking
        let task = Task { [weak self] in
            guard let self else { return }
            await resend(deposit)
        }
        self.task = task
        return task
    }

    private func resend(_ deposit: KeyDeposit) async {
        guard isCurrent() else { return }
        guard let deposits = KeyDeposits.current(on: route), route.namesVault(need.vault), need.isUnexpired(at: now()) else { invalidate(); return }
        let target: SecretDepositTarget
        let needs: [KeyNeed]
        do {
            target = try await KeyDepositClient(management: route.client).depositTarget(computerID: route.computerID)
            guard isCurrent() else { return }
            guard target == deposit.target else {
                // The vault can't open these bytes any more, but it may have saved the first send.
                deposits.drop(deposit)
                self.deposit = nil
                state = .outcome(.unconfirmed)
                return
            }
            // Read the need last so an older vault check can't stand in for it.
            needs = try await readNeeds()
        } catch {
            // Nothing was sent, and the first send is still unanswered.
            if isCurrent() { state = .outcome(.unconfirmed) }
            return
        }
        guard isCurrent() else { return }
        guard let confirmedNeed = matchingNeed(in: needs) else { invalidate(); return }
        guard deposit.activity == nil, deposits.holds(deposit) else {
            // Another window sent or settled the same save during these checks.
            follow(deposit)
            return
        }
        await send(deposit, for: confirmedNeed)
    }

    /// Another window's form can move a shared save on. This form then shows
    /// where the save stands instead of starting a second request.
    private func isInStep(with deposit: KeyDeposit) -> Bool {
        guard deposit.activity == nil, state == .outcome(deposit.outcome ?? .unconfirmed) else {
            follow(deposit)
            return false
        }
        return true
    }

    /// Replacement checks stop while a deposit is in flight, so read the needs
    /// again before offering the form for another name.
    private func stillNeedsKey(_ confirmed: KeyNeed) async -> Bool {
        let read: Result<[KeyNeed], any Error>
        do { read = .success(try await readNeeds()) }
        catch { read = .failure(error) }
        // A failed read isn't proof of replacement. The next save rechecks before sending.
        if case .success(let needs) = read, matchingNeed(in: needs) == nil { return false }
        let time = now()
        return route.namesVault(need.vault) && need.isUnexpired(at: time) && confirmed.isUnexpired(at: time)
    }

    static func isTransport(_ error: any Error) -> Bool {
        guard let failure = error as? SecretCallFailure, case .transport = failure else { return false }
        return true
    }

    var status: Status? {
        switch state {
        case .sending: .sending
        case .outcome(let outcome): .outcome(outcome, checking: checking)
        default: nil
        }
    }

    var canCheck: Bool {
        guard case .outcome(.checkable) = state else { return false }
        return !checking && lifetime.isLive && route.bindingIsLive
    }

    func checkStatus() {
        guard requireLiveBinding(), canCheck, case .outcome(.checkable(let effect)) = state,
              let deposit, isInStep(with: deposit), let deposits = KeyDeposits.current(on: route) else { return }
        checking = true
        let answer = deposits.check(deposit, effect: effect, through: KeyDepositClient(management: route.client))
        Task { [weak self] in
            let result = await answer.value
            await self?.receive(result, for: deposit.need)
        }
    }
}
