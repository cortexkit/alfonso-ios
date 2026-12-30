import Foundation
import Observation

/// The directory of services that nobody has made a package for, on the Catalog's page of plugins. Only people who know computers well see it, and
/// it's asked for only when they turn it on.
@MainActor @Observable
final class CatalogDirectoryModel {
    private(set) var isEligible = false
    private(set) var state: CatalogDirectoryState = .off
    @ObservationIgnored private let reader: CatalogDirectoryReader
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?

    init(reader: CatalogDirectoryReader, profile: UserProfileStore) {
        self.reader = reader
        following = Task { [weak self] in
            for await isEligible in Observations({ Self.isEligible(profile) }) {
                guard let self else { return }
                if self.isEligible != isEligible { self.isEligible = isEligible }
                if !isEligible { turn(false) }
            }
        }
    }

    isolated deinit {
        following?.cancel()
        work?.cancel()
    }

    private static func isEligible(_ profile: UserProfileStore) -> Bool {
        let savviness = profile.profile?.user.computerSavviness
        return profile.hasRead && !profile.offline && (savviness == 2 || savviness == 3)
    }

    var canOffer: Bool { isEligible }
    var isOn: Bool { state != .off }

    func entry(_ index: Int) -> CatalogDirectoryEntry? {
        guard isEligible, case let .loaded(entries) = state, entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    func turn(_ on: Bool) {
        guard on != isOn, !on || isEligible else { return }
        state = on ? .loading : .off
        next { on ? await $0.refresh() : await Self.off($0) }
    }

    func retry() {
        guard state == .failed else { return }
        state = .loading
        next { await $0.refresh() }
    }

    private static func off(_ reader: CatalogDirectoryReader) async -> CatalogDirectoryState {
        await reader.reset()
        return .off
    }

    /// One after the other, so a late answer to an earlier turn never counts.
    private func next(_ ask: @escaping @Sendable (CatalogDirectoryReader) async -> CatalogDirectoryState) {
        let before = work, reader = reader
        before?.cancel()
        work = Task { [weak self] in
            await before?.value
            guard !Task.isCancelled else { return }
            let state = await ask(reader)
            if !Task.isCancelled { self?.state = state }
        }
    }
}
