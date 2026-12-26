import Foundation

/// A drawn Add key action, tied to the checked review and the advertised form.
struct CatalogKeyBinding: Sendable {
    struct Slot: Hashable, Sendable {
        let computerKey: String
        let connectRef: Data
        let provider: String
    }

    struct Group: Equatable, Sendable {
        let provider: String
        let connectRef: String
        let packages: [CatalogReview.PackageVersion]

        func slot(on computerKey: String) -> Slot {
            Slot(computerKey: computerKey, connectRef: Data(connectRef.utf8), provider: provider)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.provider == rhs.provider && lhs.connectRef.utf8.elementsEqual(rhs.connectRef.utf8) && lhs.packages == rhs.packages
        }

        static func inReview(_ review: CatalogReview) -> [Self] {
            // Offer a form only for a reference the deposit request can carry.
            guard let ref = review.connections.first?.ref, CatalogKeyDeposit.isValidReference(ref),
                  review.connections.allSatisfy({ $0.ref.utf8.elementsEqual(ref.utf8) }) else { return [] }
            return review.connectionGroups.compactMap { need, packages in
                guard need.resource == nil else { return nil }
                return Self(provider: need.provider, connectRef: ref, packages: packages)
            }
        }
    }

    let displayID: UUID
    let authorization: CatalogReviewStore.Authorization
    let review: CatalogReview.Identity
    let computerName: String
    let group: Group
    let originNames: [String]
    let provider: CatalogSignIns.Provider
    let form: CatalogSignIns.KeyForm
    let opening: CatalogReviewStore.KeySaveOpening
    let presentation: CatalogReviewLifetime
    let nowMilliseconds: @Sendable () -> Int

    var peer: CatalogReviewStore.Binding { authorization.binding }
    var computerKey: String { peer.installed.computerKey }
    var slot: Slot { group.slot(on: computerKey) }
    var isCurrent: Bool {
        authorization.canStartRead && nowMilliseconds() < review.expiresAtMilliseconds && presentation.isLive
    }

    static func identifiableName(for key: String, in names: [String: String]) -> String? {
        guard let name = names[key] else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !names.contains(where: {
            $0.key != key && $0.value.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        }) else { return nil }
        return name
    }

    func check(_ review: CatalogReview) throws {
        do {
            try review.checkDirectTarget(authorization.offer.target, nowMilliseconds: nowMilliseconds())
        } catch CatalogReview.ShapeError.expired {
            throw CatalogReviewReadFailure.expired
        }
        guard review.identity == self.review, review.identity.id.utf8.elementsEqual(self.review.id.utf8),
              Group.inReview(review).contains(group) else {
            throw CatalogReview.ShapeError.wrongBinding
        }
    }

    /// Transport preparation can finish after the form or its scene is gone.
    /// This check reads only revocable lifetimes and the absolute review cutoff.
    final class Lease: Sendable {
        let id = UUID()
        let binding: CatalogKeyBinding
        private let child = CatalogReviewLifetime()

        init(binding: CatalogKeyBinding) { self.binding = binding }

        var isLive: Bool { binding.isCurrent && child.isLive }

        func revoke() { child.revoke() }
    }
}

/// A row that opens a retained request, even when it no longer offers a form.
struct CatalogKeyOutcomeBinding: Sendable {
    let displayID: UUID
    let authorization: CatalogReviewStore.Authorization
    let review: CatalogReview.Identity
    let group: CatalogKeyBinding.Group
    let computerName: String?
    let presentation: CatalogReviewLifetime
    let entry: CatalogReviewStore.KeySaveReference
    let nowMilliseconds: @Sendable () -> Int

    var isCurrent: Bool {
        authorization.canStartRead && authorization.reviewIdentity == review &&
            nowMilliseconds() < review.expiresAtMilliseconds && presentation.isLive
    }
}
