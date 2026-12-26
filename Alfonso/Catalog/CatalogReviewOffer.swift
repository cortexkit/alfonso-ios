import Foundation
import Synchronization

struct CatalogReviewOffer: Equatable, Sendable {
    struct Support: Equatable, Sendable {
        let canReview: Bool
        let canReadSource: Bool
        let canCompare: Bool

        static let unavailable = Self(canReview: false, canReadSource: false, canCompare: false)

        static func probe(_ client: any ManagementClient, stillAllowed: @Sendable () -> Bool = { true }) async -> Self {
            let required: [FedOperation] = [.catalogReviewPrepare, .catalogReviewGet, .catalogReviewApplyChecked, .catalogReviewStatus]
            for operation in required {
                guard !Task.isCancelled, stillAllowed(), await client.offersCatalogOperation(operation.rawValue) else { return unavailable }
            }
            guard !Task.isCancelled, stillAllowed() else { return unavailable }
            let source = await client.offersCatalogOperation(FedOperation.catalogReviewSource.rawValue)
            guard !Task.isCancelled, stillAllowed() else { return unavailable }
            let compare = await client.offersCatalogOperation(FedOperation.catalogReviewCompare.rawValue)
            guard !Task.isCancelled, stillAllowed() else { return unavailable }
            return Self(canReview: true, canReadSource: source, canCompare: compare)
        }
    }

    struct Reader: Sendable {
        let binding: CatalogInstalledBinding
        let snapshot: CatalogInstalledSnapshot?
        let support: Support?
    }

    // A changed approval flag leaves an install or update review valid.
    // An approval review expires when its computer stops asking for it.
    private struct Baseline: Equatable, Sendable {
        let pins: [CatalogInstalledVersion.ID: CatalogInstalledSnapshot.Selection]
        let pinned: CatalogInstalledVersion.ID?
        let approval: CatalogInstalledVersion.ID?
        let updateVersion: String?

        init?(package: CatalogPackageID, answer: CatalogInstalledAnswer?, approval: CatalogInstalledVersion.ID? = nil) {
            guard let answer, answer.isComplete(for: package) else { return nil }
            self.approval = approval
            let rows = answer.versions.lazy.filter { $0.id.package == package }
            pins = Dictionary(uniqueKeysWithValues: rows.map {
                let pin: CatalogInstalledSnapshot.Selection = switch $0.pinned {
                case true?: .selected
                case false?: .notSelected
                case nil: .notReported
                }
                return ($0.id, pin)
            })
            let selected = pins.filter { $0.value == .selected }
            let pin = selected.count == 1 && !pins.values.contains(.notReported) ? selected.keys.first : nil
            pinned = pin
            // Only the pinned row's offered version affects an update review.
            updateVersion = if approval == nil, let pin { rows.first { $0.id == pin }?.updateVersion } else { nil }
            if let approval {
                guard pin == approval, rows.first(where: { $0.id == approval })?.approvalHere == "needed" else { return nil }
            }
        }
    }

    let package: CatalogPackageID
    let binding: CatalogInstalledBinding
    let target: CatalogReview.DirectTarget
    let support: Support
    private let baseline: Baseline

    var prepareRequest: CatalogReviewRequest.Read { CatalogReviewRequest.prepare(target.change) }
    var canReadSource: Bool { support.canReadSource }
    var canCompare: Bool { target.change.isUpdate && support.canCompare }

    /// Once the first eligible reader is found, its pins decide the action. An
    /// unprobed reader is not a negative result and cannot be skipped.
    static func select(package: CatalogPackageID, browse: CatalogBrowseResult?, readers: [Reader],
                       barrier: CatalogReviewRefreshBarrier? = nil) -> Self? {
        guard let listing = listedPackage(package, in: browse) else { return nil }
        for reader in readers {
            guard reader.snapshot?.freshness == .current,
                  barrier?.allows(reader, for: package) != false,
                  let baseline = Baseline(package: package, answer: reader.snapshot?.answer) else { continue }
            guard let support = reader.support else { return nil }
            guard support.canReview else { continue }
            return make(package: package, listing: listing, reader: reader, baseline: baseline, support: support)
        }
        return nil
    }

    /// An installed version belongs to a particular computer. It need not be
    /// the latest public release, or even have a public listing.
    static func approval(of id: CatalogInstalledVersion.ID, reader: Reader,
                         barrier: CatalogReviewRefreshBarrier? = nil) -> Self? {
        guard reader.snapshot?.freshness == .current,
              barrier?.allows(reader, for: id.package) != false,
              let support = reader.support, support.canReview,
              let kind = CatalogReview.PackageKind(rawValue: id.package.kind),
              CatalogReviewFields.isPackageName(id.package.name), CatalogReviewFields.isPackageVersion(id.version),
              let baseline = Baseline(package: id.package, answer: reader.snapshot?.answer, approval: id) else { return nil }
        let change = CatalogReviewRequest.Change.approveHere(name: id.package.name, version: id.version)
        return Self(package: id.package, binding: reader.binding,
                    target: .init(change: change, kind: kind, installedVersion: id.version), support: support, baseline: baseline)
    }

    static func reselect(_ change: CatalogReviewRequest.Change?, package: CatalogPackageID, reader: Reader,
                         browse: CatalogBrowseResult?, barrier: CatalogReviewRefreshBarrier?) -> Self? {
        if case .approveHere(let name, let version) = change {
            guard package.name.utf8.elementsEqual(name.utf8) else { return nil }
            return approval(of: .init(package: package, version: version), reader: reader, barrier: barrier)
        }
        return select(package: package, browse: browse, readers: [reader], barrier: barrier)
    }

    /// Re-probe the tapped reader only, then pass its latest snapshot and browse
    /// result to `enter` after the suspension. A changed binding cannot enter.
    func probeEntry(on client: any ManagementClient & AnyObject) async -> Support? {
        guard !Task.isCancelled, ObjectIdentifier(client) == binding.clientID else { return nil }
        let support = await Support.probe(client)
        return Task.isCancelled ? nil : support
    }

    func enter(reader: Reader, browse: CatalogBrowseResult?, barrier: CatalogReviewRefreshBarrier? = nil) -> Self? {
        guard reader.binding == binding,
              let fresh = Self.reselect(target.change, package: package, reader: reader, browse: browse, barrier: barrier),
              fresh.target == target, fresh.baseline == baseline else { return nil }
        return fresh
    }

    func makeBaselineLease() -> BaselineLease { BaselineLease(offer: self) }

    /// A completed read can invalidate a review even if the next read restores
    /// its baseline. The transport's synchronous pre-send check uses this validity flag.
    final class BaselineLease: Sendable {
        private let offer: CatalogReviewOffer
        private let current = Synchronization.Mutex(true)

        fileprivate init(offer: CatalogReviewOffer) { self.offer = offer }

        var isCurrent: Bool { current.withLock { $0 } }

        func invalidate() { current.withLock { $0 = false } }

        func observe(_ completion: CatalogInstalledCompletion) {
            guard completion.binding == offer.binding else { return }
            current.withLock { valid in
                if valid, Baseline(package: offer.package, answer: completion.answer,
                                   approval: offer.baseline.approval) != offer.baseline { valid = false }
            }
        }

        func checkAgain(reader: Reader, browse: CatalogBrowseResult?, barrier: CatalogReviewRefreshBarrier? = nil) -> CatalogReviewOffer? {
            guard !isCurrent, reader.binding == offer.binding else { return nil }
            if let id = offer.baseline.approval {
                return CatalogReviewOffer.approval(of: id, reader: reader, barrier: barrier)
            }
            guard barrier?.allows(reader, for: offer.package) != false,
                  let listing = CatalogReviewOffer.listedPackage(offer.package, in: browse),
                  let baseline = Baseline(package: offer.package, answer: reader.snapshot?.answer),
                  let support = reader.support, support.canReview,
                  let fresh = CatalogReviewOffer.make(package: offer.package, listing: listing, reader: reader,
                                                      baseline: baseline, support: support),
                  fresh.target.change == offer.target.change else { return nil }
            return fresh
        }
    }

    private static func listedPackage(_ package: CatalogPackageID, in browse: CatalogBrowseResult?) -> CatalogPublicPackage? {
        guard let browse, browse.state == .complete, !browse.isStale,
              CatalogReviewFields.isPackageName(package.name) else { return nil }
        return browse.packages.first { CatalogPackageID(kind: $0.kind, name: $0.name) == package }
    }

    private static func make(package: CatalogPackageID, listing: CatalogPublicPackage, reader: Reader,
                             baseline: Baseline, support: Support) -> Self? {
        guard let kind = CatalogReview.PackageKind(rawValue: package.kind) else { return nil }
        let target: CatalogReview.DirectTarget
        if baseline.pins.isEmpty {
            guard let version = CatalogOfferVersion(listing.latestVersion) else { return nil }
            target = .init(change: .add(name: package.name, version: version.raw), kind: kind, installedVersion: nil)
        } else {
            guard let pinned = baseline.pinned?.version, let offered = baseline.updateVersion,
                  let version = CatalogOfferVersion(offered),
                  let installed = CatalogOfferVersion(pinned), installed < version else { return nil }
            target = .init(change: .update(name: package.name, version: version.raw), kind: kind, installedVersion: pinned)
        }
        return Self(package: package, binding: reader.binding, target: target, support: support, baseline: baseline)
    }
}

/// Kept with the account's outcome state so leaving Catalog cannot restore an
/// offer from a read that predates the apply. No installed rows are retained.
struct CatalogReviewRefreshBarrier: Equatable, Sendable {
    let package: CatalogPackageID
    let accountID: String
    let computerKey: String
    let outcomeAt: ContinuousClock.Instant
    private(set) var awaitingPreparingRead = true

    init(package: CatalogPackageID, accountID: String, computerKey: String, outcomeAt: ContinuousClock.Instant) {
        self.package = package
        self.accountID = accountID
        self.computerKey = computerKey
        self.outcomeAt = outcomeAt
    }

    mutating func observe(_ completion: CatalogInstalledCompletion) {
        guard completion.binding.accountID == accountID, completion.binding.computerKey == computerKey,
              completion.startedAt > outcomeAt else { return }
        awaitingPreparingRead = false
    }

    fileprivate func allows(_ reader: CatalogReviewOffer.Reader, for package: CatalogPackageID) -> Bool {
        guard package == self.package, reader.binding.accountID == accountID else { return true }
        guard !awaitingPreparingRead, let startedAt = reader.snapshot?.readStartedAt else { return false }
        return startedAt > outcomeAt
    }
}

struct CatalogOfferVersion: Comparable {
    let raw: String
    private let core: [Substring]
    private let prerelease: [Substring]?

    init?(_ raw: String) {
        guard CatalogReviewFields.isPackageVersion(raw) else { return nil }
        self.raw = raw
        let parts = raw.split(separator: "-", maxSplits: 1)
        core = parts[0].split(separator: ".")
        prerelease = parts.count == 2 ? parts[1].split(separator: ".") : nil
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for (a, b) in zip(lhs.core, rhs.core) where a != b { return numericLess(a, b) }
        guard let a = lhs.prerelease else { return false }
        guard let b = rhs.prerelease else { return true }
        for (x, y) in zip(a, b) where x != y {
            let xNumeric = x.utf8.allSatisfy { (48...57).contains($0) }
            let yNumeric = y.utf8.allSatisfy { (48...57).contains($0) }
            if xNumeric != yNumeric { return xNumeric }
            return xNumeric ? numericLess(x, y) : x < y
        }
        return a.count < b.count
    }

    private static func numericLess(_ a: Substring, _ b: Substring) -> Bool {
        // The grammar rules out leading zeros. Length therefore compares even
        // numeric prerelease identifiers that are too large for machine integers.
        a.utf8.count == b.utf8.count ? a < b : a.utf8.count < b.utf8.count
    }
}
