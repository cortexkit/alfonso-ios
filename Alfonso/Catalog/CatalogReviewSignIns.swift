import Foundation
import Observation
import SignedKit

/// Whether the sign-ins that an open review needs are there on its computer, and the form for a key that is missing.
///
/// A sign-in in the browser can end on the computer while the sheet stays open, so the computer is asked again and again. Nothing about it decides
/// whether something may be installed.
@MainActor
@Observable
final class CatalogReviewSignIns {
    typealias Needs = CatalogRules.Needs

    private struct Known: Equatable {
        let review: String
        var statuses: SignInStatuses
        var takesKeys = false
        /// The providers whose form was another one when it came to saving.
        var oldForms: Set<String> = []
    }

    private var known: Known?
    @ObservationIgnored private let driver: CatalogDriver
    @ObservationIgnored private var asking: (review: String, task: Task<Void, Never>)?
    @ObservationIgnored private let pause: Duration

    init(driver: CatalogDriver, pause: Duration = .seconds(5)) { (self.driver, self.pause) = (driver, pause) }

    isolated deinit { asking?.task.cancel() }

    func stop() {
        asking?.task.cancel()
        asking = nil
    }

    /// Asks for the review that is open now, for as long as it stays.
    func ask() {
        guard let needs = driver.needs(), !needs.signIns.isEmpty else { return stop() }
        guard asking?.review != needs.reviewDigest else { return }
        stop()
        let review = needs.reviewDigest, pause = pause
        asking = (review, Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let needs = driver.needs(), needs.reviewDigest == review else { return }
                if let now = await read(needs), !Task.isCancelled, known != now { known = now }
                do { try await Task.sleep(for: pause) } catch { return }
            }
        })
    }

    /// A failed question leaves what was known, and everything else unknown.
    private func read(_ needs: Needs) async -> Known? {
        guard let client = driver.computer(needs.computer)?.client else { return nil }
        var statuses = SignInStatuses()
        let requests = SignInStatuses.Request.batches(needs.signIns.compactMap(\.address), providers: needs.signIns.map(\.provider))
        guard await client.offersCatalogOperation(FedOperation.connectDescribe.rawValue) else { return .init(review: needs.reviewDigest, statuses: statuses) }
        for request in requests {
            do { try statuses.receive(await client.connectionStatus(request), for: request) } catch { break }
        }
        let takesKeys = await client.offersCatalogOperation(FedOperation.keyDeposit.rawValue)
        return .init(review: needs.reviewDigest, statuses: statuses, takesKeys: takesKeys)
    }

    // MARK: What the page draws

    /// Nil until the computer has said it.
    func status(_ index: Int) -> SignInStatuses.Status? {
        guard let needs = driver.needs(), needs.signIns.indices.contains(index), let known, known.review == needs.reviewDigest else { return nil }
        let need = needs.signIns[index]
        return need.address.map(known.statuses.status) ?? known.statuses.providers[need.provider]?.status ?? .unknown
    }

    enum Key: Equatable { case add, saving }

    /// Whether this row leads to the form for its key, or to the save that somebody has begun.
    func key(_ index: Int) -> Key? {
        guard let (route, need, provider) = form(index) else { return nil }
        if KeyDeposits.current(on: route)?.deposit(for: need, at: Self.now) != nil { return .saving }
        return provider?.keyForm == nil || known?.oldForms.contains(need.provider) == true ? nil : .add
    }

    /// Until the computer describes the provider again, no row leads to its form.
    func forgetForm(_ index: Int) {
        guard let needs = driver.needs(), needs.signIns.indices.contains(index) else { return }
        known?.oldForms.insert(needs.signIns[index].provider)
        stop()
        ask()
    }

    private static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }

    private func form(_ index: Int) -> (KeyRoute, KeyNeed, SignInStatuses.Provider?)? {
        guard let needs = driver.needs(), needs.signIns.indices.contains(index), let known, known.review == needs.reviewDigest, known.takesKeys,
              let need = need(needs.signIns[index], on: needs.computer), let computer = driver.computer(needs.computer), let client = computer.client,
              let lease = computer.lease, computer.isLive() else { return nil }
        let route = KeyRoute(place: .review, computerID: computer.id, computerName: computer.name, client: client, binding: lease) { [weak self] in
            guard let self, let needs = driver.needs(), needs.computer == computer.id else { return [] }
            return needs.signIns.compactMap { self.need($0, on: computer.id) }
        }
        return (route, need, known.statuses.providers[need.provider])
    }

    /// A sign-in at an address is one in the browser, on the computer.
    private func need(_ signIn: CatalogRules.NeededSignIn, on computer: String) -> KeyNeed? {
        guard signIn.address == nil, let reference = signIn.reference, SealedKey.isValidReference(reference) else { return nil }
        return .init(owner: [], connectRef: reference, provider: signIn.provider, expiresAtMs: nil, vault: ComputerFingerprint.vaultMember(computerID: computer))
    }

    /// The form for the key of this row. `origins` are the names of the packages that need it.
    func save(_ index: Int, origins: [String], dependencies: KeySave.Dependencies, changed: @escaping () -> Void) -> KeySave? {
        guard key(index) != nil, let (route, need, provider) = form(index) else { return nil }
        return KeySave(route: route, need: need, provider: provider, origins: origins, dependencies: dependencies, changed: changed) { [weak self] in
            // The key is there now, which the next answer says, too.
            self?.stop()
            self?.ask()
        }
    }

    /// The provider's id, if another one in this review goes by the same name.
    func ambiguousProvider(_ index: Int) -> String? {
        guard let needs = driver.needs(), needs.signIns.indices.contains(index), needs.signIns[index].address == nil, let known else { return nil }
        func name(_ provider: String) -> String {
            (known.statuses.providers[provider]?.name ?? provider).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let own = needs.signIns[index].provider
        return needs.signIns.contains { $0.address == nil && $0.provider != own && name($0.provider) == name(own) } ? own : nil
    }

    func origins(_ index: Int, in review: CatalogRules.Review?, text: CatalogText) -> [String] {
        guard let needs = driver.needs(), needs.signIns.indices.contains(index) else { return [] }
        return needs.signIns[index].packages.map { package in
            review?.packages.first { $0.key.name == package.name }.map { text.string($0.title) } ?? package.name
        }
    }
}
