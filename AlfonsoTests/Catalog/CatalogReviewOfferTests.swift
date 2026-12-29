import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct CatalogReviewOfferTests {
private typealias Support = CatalogReviewOffer.Support

    private static let supported = Support(canReview: true, canReadSource: true, canCompare: true)

    private static let dependency = CatalogPackageID(kind: "flow", name: "@example/flow-board")

    private static let skill = CatalogPackageID(kind: "skill", name: "@example/hello-skill")

    private static let owner = "owner"

@Test func firstCompleteReaderUsesItsOwnAbsenceAndReadinessStaysSeparate() throws {
        let a = Self.computer("a"), b = Self.computer("b"), c = Self.computer("c")
        let rows = try Self.installedRows()
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        let installed = try Self.snapshot(rows)
        let stale = try Self.snapshot(rows, freshness: .stale)
        // Derived complete absence, both empty and among unrelated packages.
        for absent in [[], rows.filter { $0["name"] as? String != CatalogReviewOfferTestsHelpers.flow.name }] {
            let empty = try Self.snapshot(absent)
            let readers = [Self.reader(a, empty), Self.reader(b, installed), Self.reader(c, stale)]
            let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, readers))
            #expect(offer.binding.computerKey == "a")
            #expect(offer.target.change == .add(name: CatalogReviewOfferTestsHelpers.flow.name, version: "2.0.0"))
            #expect(offer.target.installedVersion == nil)
            let content = CatalogListContent(browse: listing, snapshots: ["a": empty, "b": installed, "c": stale],
                                             computerKeys: ["a", "b", "c"])
            let row = try #require(content.packages.first { $0.id == CatalogReviewOfferTestsHelpers.flow })
            #expect(row.installations.map(\.computerKey) == ["b", "c"])
            let bRow = try #require(row.installations.first)
            let bVersion = try #require(bRow.versions.first?.id)
            #expect(bRow.snapshot.readiness(for: bVersion) == .ready(removalPending: false))
        }
    }

@Test func aFailedCatalogLookupNeverOffersAnInstallation() async throws {
        let computer = PairedComputer(peerPublicKeyHex: String(repeating: "14", count: 32), name: "Offline fixture")
        let client = try FedManagementClient(computer: computer, account: FedSettings(), dialOverride: {
            throw URLError(.notConnectedToInternet)
        })
        // Ordinary reads are allowed to try after a lookup fails. A button
        // that promises device confirmation needs a positive answer instead.
        try #require(await client.isOperationAvailable(FedOperation.catalogReviewApplyChecked.rawValue))
        let support = await Support.probe(client)
        #expect(support == .unavailable)
        let reader = Self.reader(Self.computer("a"), try Self.snapshot([]), support: support)
        #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(), [reader]) == nil)
    }

@Test func anUncheckedApplyNeverQualifiesAComputerForPhoneReview() async {
        let unchecked = "catalog.review_apply"
        let checked = "catalog.review_apply_checked"
        let older = OfferComputer(watch: nil)
        await older.setNegatives([checked])
        let unsupported = await Support.probe(older)
        #expect(!unsupported.canReview)
        #expect(await older.probed.contains(checked))
        #expect(await older.readCount == 0)

        let current = OfferComputer(watch: nil)
        await current.setNegatives([unchecked])
        let supported = await Support.probe(current)
        #expect(supported.canReview)
        #expect(await current.probed.contains(checked))
        #expect(!(await current.probed).contains(unchecked))
        #expect(await current.readCount == 0)
    }

@Test func eachRequiredNegativeSkipsReaderButEntryNeverFallsBack() async throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let pinned = try Self.snapshot(Self.installedRows())
        let empty = try Self.snapshot([])
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        let before = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, pinned), Self.reader(b, empty)]))
        #expect(before.binding.computerKey == "a" && before.target.change.isUpdate)
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, pinned, support: nil), Self.reader(b, empty)]) == nil)

        for method in [FedOperation.catalogReviewPrepare, .catalogReviewGet, .catalogReviewApplyChecked, .catalogReviewStatus] {
            await a.client.setNegatives([method.rawValue])
            let support = try #require(await before.probeEntry(on: a.client))
            #expect(before.enter(reader: Self.reader(a, pinned, support: support), browse: listing) == nil)
            #expect(await before.probeEntry(on: b.client) == nil)
            let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, pinned, support: support), Self.reader(b, empty)]))
            #expect(offer.binding.computerKey == "b")
            #expect(offer.target.change == .add(name: CatalogReviewOfferTestsHelpers.flow.name, version: "2.0.0"))
        }
        #expect(await a.client.readCount == 0)
        #expect(await b.client.probed.isEmpty)
        #expect(await b.client.readCount == 0)
    }

@Test func optionalNegativesOnlyHideTheirButtonsAtBothChecks() async throws {
        let a = Self.computer("a")
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        let cases: [(CatalogInstalledSnapshot, FedOperation)] = [
            (try Self.snapshot([]), .catalogReviewSource),
            (try Self.snapshot(Self.installedRows()), .catalogReviewCompare),
        ]
        for (snapshot, method) in cases {
            await a.client.setNegatives([method.rawValue])
            let support = await Support.probe(a.client)
            let visible = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, snapshot, support: support)]))
            let initial = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, snapshot)]))
            let reprobe = try #require(await initial.probeEntry(on: a.client))
            let entered = try #require(initial.enter(reader: Self.reader(a, snapshot, support: reprobe), browse: listing))
            #expect(visible == entered)
            #expect(entered.binding.computerKey == "a" && entered.target == initial.target)
            switch method {
            case .catalogReviewSource: #expect(!visible.canReadSource && initial.canReadSource)
            default: #expect(!visible.canCompare && initial.canCompare && visible.canReadSource)
            }
        }
        #expect(await a.client.readCount == 0)
    }

@Test func pinsAndCompletenessGateOffersWithoutFallingThroughToLaterComputers() throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        let rows = try Self.installedRows()
        let pinned = try #require(rows.first { $0["name"] as? String == CatalogReviewOfferTestsHelpers.flow.name })
        let extra = Self.changedRow(pinned, version: "1.5.0", pinned: false)
        let empty = try Self.snapshot([])
        let siblings = try Self.snapshot([pinned, extra])
        let update = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, siblings)]))
        #expect(update.target.change == .update(name: CatalogReviewOfferTestsHelpers.flow.name, version: "2.0.0"))
        #expect(update.target.installedVersion == "1.0.0")

        for ineligible in [
            [pinned, Self.changedRow(extra, pinned: true)], // multiple pins
            [pinned, Self.changedRow(extra, pinned: nil)],  // unknown sibling
            [Self.changedRow(pinned, pinned: nil)],         // unknown only
            [Self.changedRow(pinned, pinned: false)],       // unpin pending; still active
            [Self.changedRow(pinned, version: "2.0.0", pinned: true)],
            [Self.changedRow(pinned, version: "3.0.0", pinned: true)],
        ] {
            #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, try Self.snapshot(ineligible)), Self.reader(b, empty)]) == nil)
        }
        let partial = try Self.snapshot([pinned, pinned])
        let stale = try Self.snapshot(rows, freshness: .stale)
        let awaiting = try Self.snapshot([], freshness: .awaitingRead)
        let absent = CatalogInstalledSnapshot(answer: nil, freshness: .current)
        for unreadable in [nil, partial, stale, awaiting, absent] {
            #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, unreadable)]) == nil)
            #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, unreadable), Self.reader(b, empty)])?.binding.computerKey == "b")
        }
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, []) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(includeRow: false), [Self.reader(a, siblings)]) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(state: .incomplete), [Self.reader(a, empty)]) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(state: .failed, stale: true), [Self.reader(a, empty)]) == nil)
        let unknown = CatalogPackageID(kind: "unrecognised", name: CatalogReviewOfferTestsHelpers.flow.name)
        #expect(CatalogReviewOffer.select(package: unknown, browse: try CatalogReviewOfferTestsHelpers.browse(package: unknown),
                                         readers: [Self.reader(a, empty)]) == nil)
    }

@Test func pairedDependencyExamplesReachTheActualOfferAndDecision() throws {
        let cases = try CatalogComputerSamples.records("catalog-installed-v1.11", "dependency-updates")
        try #require(cases.compactMap { $0["case"] as? String } == ["flow-patch-fits", "flow-major-excluded"])
        try #require(cases.count == 2)
        let a = Self.computer("a")
        for (i, sample) in cases.enumerated() {
            let reply = try #require(sample["reply"] as? [String: Any])
            let body = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply),
                                                           method: FedOperation.catalogInstalled.rawValue)
            let snapshot = try CatalogInstalledSnapshot(answer: CatalogInstalledAnswer.decode(body), freshness: .current)
            let reader = Self.reader(a, snapshot)
            let listing = try CatalogReviewOfferTestsHelpers.browse(package: Self.dependency)
            let offer = CatalogReviewOfferTestsHelpers.offer(listing, [reader], package: Self.dependency)
            if i == 0 {
                #expect(offer?.target.change == .update(name: Self.dependency.name, version: "1.0.1"))
                #expect(offer?.target.installedVersion == "1.0.0")
            } else {
                #expect(offer == nil)
            }
        }
        let samples = try Data(contentsOf: CatalogReviewFixtureInventory.reviewDirectory
            .appendingPathComponent("dependency-flow-update.json"))
        let records = try JSONDecoder().decode([Recording].self, from: samples)
        try #require(records.map(\.name) == ["prepare-flow-patch", "apply-flow-patch"])
        let prepared = try CatalogReviewFixtureBody.restoringDigest(in: records[0].decodedBody())
        let review = try CatalogReview.decode(CatalogReviewFixtureBody.withUnchangedFlowAccess(prepared))
        let target = CatalogReview.DirectTarget(change: .update(name: CatalogReviewOfferTestsHelpers.flow.name, version: "1.0.1"), kind: .flow,
                                                installedVersion: "1.0.0")
        let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 100)
        let apply = decision.applyRequest(makeRequestKey: { "update-flow-patch" })
        #expect(apply.params["request_key"] as? String == "update-flow-patch")
        #expect(apply.params["review_digest"] as? String == review.identity.digest)
        #expect(try CatalogReviewOutcome.receipt(records[1].decodedBody()) == .applied(generation: 8))
    }

@Test func dependencyWithNoCompatibleOfferDoesNotUseThePublicMajorRelease() throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let listing = try CatalogReviewOfferTestsHelpers.browse(package: Self.dependency)
        let rows = Self.dependencyRows()
        let excluded = try Self.installedResult(rows, updates: ["checked_at_ms": 600700, "complete": true])
        let absent = try Self.snapshot([])
        let reader = Self.reader(a, excluded)

        #expect(CatalogReviewOfferTestsHelpers.offer(listing, [reader, Self.reader(b, absent)], package: Self.dependency) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(b, absent)], package: Self.dependency)?.target.change
                == .add(name: Self.dependency.name, version: "2.0.0"))
        let id = CatalogInstalledVersion.ID(package: Self.dependency, version: "1.0.0")
        #expect(CatalogReviewOffer.approval(of: id, reader: reader)?.target.change
                == .approveHere(name: Self.dependency.name, version: "1.0.0"))
    }

@Test func dependencyUsesTheExplicitPatchEvenWhenTheCheckIsIncomplete() throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let listing = try CatalogReviewOfferTestsHelpers.browse(package: Self.dependency)
        var rows = Self.dependencyRows()
        rows[0]["update"] = ["version": "1.0.1", "approval_here": "needed"]
        let id = CatalogInstalledVersion.ID(package: Self.dependency, version: "1.0.0")
        for complete in [true, false] {
            // The paired inventory omits selected on the dependency; an
            // explicit false also describes a dependency rather than a root.
            rows[0]["selected"] = complete ? nil : false
            let snapshot = try Self.installedResult(rows, updates: ["checked_at_ms": 700, "complete": complete])
            let reader = Self.reader(a, snapshot)
            let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [reader], package: Self.dependency))
            #expect(offer.binding == reader.binding)
            #expect(offer.target.change == .update(name: Self.dependency.name, version: "1.0.1"))
            #expect(offer.target.installedVersion == id.version)
            #expect(offer.enter(reader: Self.reader(b, snapshot), browse: listing) == nil)
            #expect(CatalogReviewOffer.approval(of: id, reader: reader)?.target.change
                    == .approveHere(name: Self.dependency.name, version: "1.0.0"))
        }

        rows[0].removeValue(forKey: "approval_here")
        let nestedApprovalOnly = try Self.installedResult(rows, updates: ["checked_at_ms": 700, "complete": true])
        let reader = Self.reader(a, nestedApprovalOnly)
        #expect(CatalogReviewOffer.approval(of: id, reader: reader) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, [reader], package: Self.dependency)?.target.change
                == .update(name: Self.dependency.name, version: "1.0.1"))
    }

@Test func malformedCheckOrRowOfferCannotEnableUpdating() throws {
        let a = Self.computer("a")
        let listing = try CatalogReviewOfferTestsHelpers.browse(package: Self.dependency)
        let validCheck: [String: Any] = ["checked_at_ms": 700, "complete": true]
        var rows = Self.dependencyRows()
        rows[0]["update"] = ["version": "1.0.1"]
        let invalidChecks: [[String: Any]] = [
            [:], ["complete": true], ["checked_at_ms": 700],
            ["checked_at_ms": 700, "complete": 1], ["checked_at_ms": 700, "complete": "true"],
            ["checked_at_ms": "700", "complete": true], ["checked_at_ms": true, "complete": true],
            ["checked_at_ms": -1, "complete": true], ["checked_at_ms": 0.5, "complete": true],
        ]
        let badEnvelopes: [Any?] = [nil, NSNull(), [] as [Any]] + invalidChecks.map { $0 as Any? }
        for updates in badEnvelopes {
            let snapshot = try Self.installedResult(rows, updates: updates)
            #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, snapshot)], package: Self.dependency) == nil, "updates: \(String(describing: updates))")
        }
        let badOffers: [Any?] = [nil, NSNull(), [] as [Any], [:] as [String: Any],
                                 ["approval_here": "needed"], ["version": 101], ["version": "1.0"]]
        for update in badOffers {
            rows[0]["update"] = update
            let snapshot = try Self.installedResult(rows, updates: validCheck)
            #expect(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, snapshot)], package: Self.dependency) == nil, "update: \(String(describing: update))")
        }
    }

@Test func revalidationIgnoresUnrelatedOffersAndCheckTimesButNotThePinnedOffer() throws {
        let a = Self.computer("a")
        let listing = try CatalogReviewOfferTestsHelpers.browse(package: Self.dependency)
        var rows = Self.dependencyRows()
        rows[0]["update"] = ["version": "1.0.1"]
        let original = try Self.installedResult(rows, updates: ["checked_at_ms": 700, "complete": true])
        let reader = Self.reader(a, original)
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [reader], package: Self.dependency))
        let lease = offer.makeBaselineLease()
        let approval = try #require(CatalogReviewOffer.approval(of: .init(package: Self.dependency, version: "1.0.0"), reader: reader))
        let approvalLease = approval.makeBaselineLease()

        rows[1]["update"] = ["version": "3.0.0"]
        let unrelated = try Self.installedResult(rows, updates: ["checked_at_ms": 600700, "complete": false])
        let unrelatedReader = Self.reader(a, unrelated)
        lease.observe(try Self.completed(unrelatedReader))
        #expect(lease.isCurrent)
        #expect(offer.enter(reader: unrelatedReader, browse: listing) == offer)

        for update in [["version": "1.0.2"], nil] as [[String: String]?] {
            rows[0]["update"] = update
            let changed = try Self.installedResult(rows, updates: ["checked_at_ms": 600700, "complete": true])
            let changedReader = Self.reader(a, changed)
            #expect(offer.enter(reader: changedReader, browse: listing) == nil)
            approvalLease.observe(try Self.completed(changedReader))
            #expect(approvalLease.isCurrent)
            #expect(approval.enter(reader: changedReader, browse: nil) == approval)
        }
    }

@Test func packageVersionsUseSemVerPrecedenceAndRejectInvalidPinsAndTargets() throws {
        let a = Self.computer("a")
        let pinned = try #require(Self.installedRows().first { $0["name"] as? String == CatalogReviewOfferTestsHelpers.flow.name })
        let empty = try Self.snapshot([])
        // Derived using the resolver's SemVer grammar. Numeric prerelease IDs
        // have no machine-integer limit, unlike the three core components.
        for (base, latest) in [
            ("1.9.0", "1.10.0"), ("1.0.0-alpha", "1.0.0"), ("1.0.0-alpha", "1.0.0-alpha.1"),
            ("1.0.0-beta.2", "1.0.0-beta.11"), ("1.0.0-999999999999999999999999999999", "1.0.0-alpha"),
            ("1.0.0-999999999999999999999999999999", "1.0.0-1000000000000000000000000000000"),
            ("9007199254740990.0.0", "9007199254740991.0.0"),
        ] {
            let before = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering(latest, on: Self.changedRow(pinned, version: base, pinned: true))])
            let newerPin = Self.changedRow(pinned, version: latest, pinned: true)
            let same = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering(latest, on: newerPin)])
            let downgrade = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering(base, on: newerPin)])
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(version: latest), [Self.reader(a, before)])?.target.installedVersion == base)
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(version: base), [Self.reader(a, downgrade)]) == nil)
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(version: latest), [Self.reader(a, same)]) == nil)
        }
        for invalid in ["1.0", "01.0.0", "1.01.0", "1.0.00", "1.0.0-rc.01", "1.0.0-", "1.0.0+build",
                        "1.0.0-rc+build", "9007199254740992.0.0", "999999999999999999999999.0.0"] {
            let badPin = try Self.snapshot([Self.changedRow(pinned, version: invalid, pinned: true)])
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(), [Self.reader(a, badPin)]) == nil, "pin: \(invalid)")
            let badUpdate = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering(invalid, on: pinned)])
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(), [Self.reader(a, badUpdate)]) == nil, "update: \(invalid)")
            #expect(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(version: invalid), [Self.reader(a, empty)]) == nil, "target: \(invalid)")
        }
    }

@Test func baselineChangeIsStickyAndCheckAgainOnlyKeepsTheSameChangeAndTarget() throws {
        let a = Self.computer("a"), b = Self.computer("b"), replacement = Self.computer("a")
        let rows = try Self.installedRows()
        let pinned = try #require(rows.first { $0["name"] as? String == CatalogReviewOfferTestsHelpers.flow.name })
        let original = try Self.snapshot(rows)
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(a, original)]))
        let lease = offer.makeBaselineLease()
        let beforeSend: @Sendable () -> Bool = { lease.isCurrent }

        // Derived: a different package's pin or a readiness change is not a new baseline.
        var waiting = pinned
        waiting["here"] = "waiting"
        let unrelatedChange = try Self.snapshot([waiting])
        let newer = Self.changedRow(pinned, version: "1.5.0", pinned: true)
        let changed = try Self.snapshot([newer])
        let aBinding = Self.reader(a, original).binding
        lease.observe(try Self.completed(Self.reader(b, changed)))
        lease.observe(try Self.completed(Self.reader(replacement, changed)))
        lease.observe(try Self.completed(Self.reader(a, changed, account: "different account")))
        lease.observe(try Self.completed(Self.reader(a, unrelatedChange)))
        #expect(beforeSend())
        #expect(lease.checkAgain(reader: Self.reader(a, changed), browse: listing) == nil)

        lease.observe(try Self.completed(Self.reader(a, changed)))
        #expect(!beforeSend())
        let staleChange = try Self.snapshot([newer], freshness: .stale)
        let fresh = try #require(lease.checkAgain(reader: Self.reader(a, staleChange), browse: listing))
        #expect(fresh.binding == aBinding)
        #expect(fresh.target.change == offer.target.change)
        #expect(fresh.target.installedVersion == "1.5.0")
        let request = CatalogReviewRequest.prepare(fresh.target.change)
        #expect(request.method == "catalog.review_prepare")
        #expect(Set(request.params.keys) == ["accepts", "change", "review"])
        #expect(request.params["accepts"] as? [String] == ["picks.packages", "picks.grant", "flow.growth_text", "package.changelog"])
        #expect(request.params["change"] as? [String: [String: String]] == [
            "update": ["name": CatalogReviewOfferTestsHelpers.flow.name, "version": "2.0.0"],
        ])
        #expect(fresh.makeBaselineLease().isCurrent)

        let ambiguous = try Self.snapshot([pinned, newer])
        let partial = try Self.snapshot([pinned, pinned])
        let absent = try Self.snapshot([])
        let offerRemoved = try Self.snapshot([newer.filter { $0.key != "update" }], freshness: .stale)
        let offerChanged = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering("3.0.0", on: newer)])
        for invalid in [ambiguous, partial, absent, offerRemoved, offerChanged] {
            #expect(lease.checkAgain(reader: Self.reader(a, invalid), browse: listing) == nil)
        }
        #expect(lease.checkAgain(reader: Self.reader(b, changed), browse: listing) == nil)
        #expect(lease.checkAgain(reader: Self.reader(a, changed), browse: try CatalogReviewOfferTestsHelpers.browse(version: "3.0.0")) == fresh)

        lease.observe(try Self.completed(Self.reader(a, original)))
        #expect(!beforeSend(), "a later matching answer cannot revive a retired review")

        let twoPins = offer.makeBaselineLease()
        twoPins.observe(try Self.completed(Self.reader(a, ambiguous)))
        #expect(!twoPins.isCurrent)
        let incomplete = offer.makeBaselineLease()
        incomplete.observe(try Self.completed(Self.reader(a, partial)))
        #expect(!incomplete.isCurrent)
        let newUnpinnedSibling = try Self.snapshot([pinned, Self.changedRow(newer, pinned: false)])
        let siblingChanged = offer.makeBaselineLease()
        siblingChanged.observe(try Self.completed(Self.reader(a, newUnpinnedSibling)))
        #expect(!siblingChanged.isCurrent)
    }

@Test func approvalBelongsToTheMarkedVersionOnTheTappedComputer() throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let row: [String: Any] = ["kind": Self.skill.kind, "name": Self.skill.name, "version": "1.0.0",
                                  "pinned": true, "here": "unknown", "approvalHere": "needed",
                                  "update": ["version": "2.0.0", "approvalHere": "needed"]]
        let id = CatalogInstalledVersion.ID(package: Self.skill, version: "1.0.0")
        let approved = try Self.snapshot([row.filter { $0.key != "approvalHere" }])
        let pending = try Self.snapshot([row])
        let reader = Self.reader(b, pending)
        let offer = try #require(CatalogReviewOffer.approval(of: id, reader: reader))
        #expect(offer.binding.computerKey == "b")
        #expect(offer.target.change == .approveHere(name: Self.skill.name, version: id.version))
        #expect(offer.target.installedVersion == id.version)
        #expect(!offer.canCompare)
        #expect(CatalogReviewRequest.prepare(offer.target.change).params["change"] as? [String: [String: String]] == [
            "approve_here": ["name": Self.skill.name, "version": id.version]
        ])
        #expect(offer.enter(reader: reader, browse: nil) == offer)
        let latest = try CatalogReviewOfferTestsHelpers.browse(package: Self.skill, version: "2.0.0")
        #expect(offer.enter(reader: reader, browse: latest) == offer)
        #expect(CatalogReviewOfferTestsHelpers.offer(latest, [reader], package: Self.skill)?.target.change == .update(name: Self.skill.name, version: "2.0.0"))
        #expect(offer.enter(reader: Self.reader(a, pending), browse: latest) == nil)
        #expect(offer.enter(reader: Self.reader(b, pending, account: "other"), browse: latest) == nil)
        #expect(offer.enter(reader: Self.reader(Self.computer("b"), pending), browse: latest) == nil)
        #expect(CatalogReviewOffer.approval(of: id, reader: Self.reader(a, approved)) == nil)
        #expect(CatalogReviewOffer.approval(of: id, reader: Self.reader(b, pending, support: .unavailable)) == nil)
        #expect(CatalogReviewOffer.approval(of: id, reader: Self.reader(b, pending, support: nil)) == nil)
        let barrier = CatalogReviewRefreshBarrier(package: Self.skill, accountID: Self.owner, computerKey: "b", outcomeAt: .now)
        #expect(CatalogReviewOffer.approval(of: id, reader: reader, barrier: barrier) == nil)

        var future = row
        future["approvalHere"] = "future"
        let stale = try Self.snapshot([row], freshness: .stale)
        let another = Self.changedRow(row, version: "2.0.0", pinned: true)
        for invalid in [approved, stale, try Self.snapshot([]), try Self.snapshot([future]),
                        try Self.snapshot([another]), try Self.snapshot([row, row]), try Self.snapshot([row, another]),
                        try Self.snapshot([Self.changedRow(row, pinned: false)]), try Self.snapshot([row, [:]]),
                        try Self.snapshot([row, Self.changedRow(another, pinned: nil)])] {
            #expect(offer.enter(reader: Self.reader(b, invalid), browse: latest) == nil)
        }

        let lease = offer.makeBaselineLease()
        lease.observe(try Self.completed(Self.reader(a, approved)))
        #expect(lease.isCurrent)
        lease.observe(try Self.completed(Self.reader(b, approved)))
        #expect(!lease.isCurrent)
        #expect(lease.checkAgain(reader: Self.reader(b, approved), browse: latest) == nil)
        #expect(lease.checkAgain(reader: Self.reader(b, stale), browse: latest) == nil)
        lease.observe(try Self.completed(reader))
        #expect(!lease.isCurrent)
        #expect(lease.checkAgain(reader: reader, browse: nil) == offer)
    }

@Test func recordedPrepareAndSuccessorsAreCheckedAgainstTheSameOffer() throws {
        let a = Self.computer("a")
        let snapshot = try Self.snapshot(Self.installedRows())
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(), [Self.reader(a, snapshot)]))
        let first = try Self.checkedFlowUpdate("phone.json", "phone-prepare-board-tidy-update")
        let replacement = try Self.checkedFlowUpdate("states.json", "replace-update")
        let initialReview = try Self.review(first, method: .catalogReviewPrepare)
        #expect(initialReview.packages.contains { $0.parents.contains("@example/persona-cto") })
        #expect(try initialReview.decision(for: offer.target, selections: [:], nowMilliseconds: 100).target == offer.target)

        // Derived: send the recorded successor body down the get and refusal
        // paths too, then change just one version while keeping it consistent.
        for (body, route) in [(first, Route.prepare), (replacement, .prepare), (replacement, .get), (replacement, .changed)] {
            let good = try Self.review(body, route: route)
            #expect(try good.decision(for: offer.target, selections: [:], nowMilliseconds: 100).target == offer.target)
            for (recorded, wrong) in [("1.0.0", "1.5.0"), ("2.0.0", "2.1.0")] {
                let altered = try #require(Self.replaceString(in: body, recorded, with: wrong) as? [String: Any])
                let review = try Self.review(altered, route: route)
                #expect(throws: CatalogReview.ShapeError.wrongBinding) {
                    try review.decision(for: offer.target, selections: [:], nowMilliseconds: 100)
                }
            }
        }

        let absent = try Self.snapshot([])
        let addition = try #require(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(package: Self.skill, version: "1.0.0"),
                                              [Self.reader(a, absent)], package: Self.skill))
        let addBody = try Self.recordedReview("states.json", "phone-prepare")
        let add = try Self.review(addBody, method: .catalogReviewPrepare)
        #expect(try add.decision(for: addition.target, selections: [:], nowMilliseconds: 100).target == addition.target)
        var withoutSubject = addBody
        withoutSubject["packages"] = [] as [Any]
        #expect(throws: CatalogReview.ShapeError.wrongBinding) { try Self.review(withoutSubject, method: .catalogReviewPrepare) }
    }

@Test func dependencyPatchPrepareBindsTheExactOfferedAndInstalledVersions() throws {
        let a = Self.computer("a")
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        // The inventory and prepare recordings use different package names.
        // Adapt the inventory name to join it to the prepare example.
        var rows = Self.dependencyRows()
        rows[0]["name"] = CatalogReviewOfferTestsHelpers.flow.name
        rows[0]["update"] = ["version": "1.0.1", "approval_here": "needed"]
        let snapshot = try Self.installedResult(rows, updates: ["checked_at_ms": 700, "complete": true])
        let reader = Self.reader(a, snapshot)
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(listing, [reader]))
        #expect(offer.binding == reader.binding)
        let request = CatalogReviewRequest.prepare(offer.target.change)
        #expect(request.method == "catalog.review_prepare")
        #expect(Set(request.params.keys) == ["accepts", "change", "review"])
        #expect(request.params["accepts"] as? [String] == ["picks.packages", "picks.grant", "flow.growth_text", "package.changelog"])
        #expect(request.params["review"] as? String == "v2")
        #expect(request.params["change"] as? [String: [String: String]] == [
            "update": ["name": CatalogReviewOfferTestsHelpers.flow.name, "version": "1.0.1"],
        ])

        // Derive the patch reply shape from the pinned prepare example. The
        // paired patch prepare also binds board-tidy from 1.0.0 to 1.0.1.
        let major = try Self.checkedFlowUpdate("phone.json", "phone-prepare-board-tidy-update")
        let patch = try #require(Self.replaceString(in: major, "2.0.0", with: "1.0.1") as? [String: Any])
        let review = try Self.review(patch, method: .catalogReviewPrepare)
        let target = try review.decision(for: offer.target, selections: [:], nowMilliseconds: 100).target
        #expect(target.installedVersion == "1.0.0")
        #expect(target.change == .update(name: CatalogReviewOfferTestsHelpers.flow.name, version: "1.0.1"))
        let wrongBase = try #require(Self.replaceString(in: patch, "1.0.0", with: "1.0.0-rc") as? [String: Any])
        for reply in [major, wrongBase] {
            let mismatched = try Self.review(reply, method: .catalogReviewPrepare)
            #expect(throws: CatalogReview.ShapeError.wrongBinding) {
                try mismatched.decision(for: offer.target, selections: [:], nowMilliseconds: 100)
            }
        }
    }

    private static func checkedFlowUpdate(_ file: String, _ name: String) throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: recordedReview(file, name))
        return try #require(JSONSerialization.jsonObject(with: CatalogReviewFixtureBody.withUnchangedFlowAccess(body)) as? [String: Any])
    }

@Test func offersAndDirectTargetsRequireExactASCIIRegistryNames() throws {
        let ascii = CatalogPackageID(kind: "skill", name: "@a/K")
        let kelvin = CatalogPackageID(kind: "skill", name: "@a/\u{212A}")
        let readers = [Self.reader(Self.computer("a"), try Self.snapshot([]))]
        let listing = try CatalogReviewOfferTestsHelpers.browse(package: kelvin, version: "1.0.0")
        let listedName = try #require(listing.packages.first?.name)
        #expect(listedName.utf8.elementsEqual(kelvin.name.utf8))
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, readers, package: kelvin) == nil)
        #expect(CatalogReviewOfferTestsHelpers.offer(listing, readers, package: ascii) == nil)

        let body = try Self.recordedReview("states.json", "phone-prepare")
        let renamed = try #require(Self.replaceString(in: body, Self.skill.name, with: ascii.name) as? [String: Any])
        let review = try Self.review(renamed, method: .catalogReviewPrepare)
        let exactListing = try CatalogReviewOfferTestsHelpers.browse(package: ascii, version: "1.0.0")
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(exactListing, readers, package: ascii))
        #expect(try review.decision(for: offer.target, selections: [:], nowMilliseconds: 100).target == offer.target)

        let mismatched = CatalogReview.DirectTarget(change: .add(name: kelvin.name, version: "1.0.0"),
                                                    kind: .skill, installedVersion: nil)
        #expect(throws: CatalogReview.ShapeError.wrongBinding) {
            try review.decision(for: mismatched, selections: [:], nowMilliseconds: 100)
        }
    }

@Test func inconsistentDependencyArchiveOrUnjustifiedTruncationCannotApprove() throws {
        let a = Self.computer("a")
        let skill = try Self.recordedReview("compare.json", "prepare-update")
        var packages = try #require(skill["packages"] as? [[String: Any]])
        var sections = try #require(skill["sections"] as? [[String: Any]])
        var update = try #require(skill["update"] as? [String: Any])
        var rows = try #require(update["rows"] as? [[String: Any]])
        var refs = try #require(sections[0]["packages"] as? [[String: Any]])
        let name = "@example/derived-skill-dependency"
        // Derived positive: give the dependency its own update row and retain the shared text section.
        var dependency = packages[0]
        dependency["name"] = name
        dependency["parents"] = [Self.skill.name]
        packages.append(dependency)
        var row = rows[0]
        row["package"] = name
        rows.append(row)
        var reference = refs[0]
        reference["package"] = name
        refs.append(reference)
        sections[0]["packages"] = refs
        update["rows"] = rows
        var derived = skill
        derived["packages"] = packages
        derived["sections"] = sections
        derived["update"] = update
        let installed = try Self.snapshot([CatalogReviewOfferTestsHelpers.offering("2.0.0", on:
            ["kind": "skill", "name": Self.skill.name, "pinned": true, "version": "1.0.0"])])
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(package: Self.skill), [Self.reader(a, installed)], package: Self.skill))
        let good = try Self.review(derived, method: .catalogReviewPrepare)
        #expect(good.update?.rows.count == 2)
        #expect(try good.decision(for: offer.target, selections: [:], nowMilliseconds: 100).target == offer.target)

        // Derived negative: change the dependency's archive base only, then omit its row entirely.
        var badFrom = try #require(row["from"] as? [String: Any])
        badFrom["version"] = "1.5.0"
        rows[1]["from"] = badFrom
        for badRows in [rows, Array(rows.prefix(1))] {
            update["rows"] = badRows
            derived["update"] = update
            #expect(throws: CatalogReview.ShapeError.invalid("update.rows")) { try Self.review(derived, method: .catalogReviewPrepare) }
        }

        var inUse = try Self.recordedReview("in-use.json", "phone-prepare-two-users")
        let complete = try Self.review(inUse, method: .catalogReviewPrepare)
        #expect(complete.update?.usage?.total == 2 && complete.update?.usage?.isPartial == false)
        var inUseUpdate = try #require(inUse["update"] as? [String: Any])
        inUseUpdate["truncated"] = true
        inUse["update"] = inUseUpdate
        #expect(throws: CatalogReview.ShapeError.invalid("update.truncated")) { try Self.review(inUse, method: .catalogReviewPrepare) }
    }

@Test func storeOnlyReportsCompletedReadsAndKeepsLeaseAcrossRebind() async throws {
        let watch = ScriptedWatch()
        let a = Self.computer("a", watch: watch)
        let aComputer = Self.installedComputer(a)
        let body = try Self.installedBody(Self.installedRows())
        let store = CatalogInstalledStore(pollInterval: .seconds(60))
        defer { store.stop(); Task { await a.client.releaseAll() } }
        store.bind(computers: [aComputer], accountID: Self.owner)
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(1) })
        await a.client.answer(1, body)
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .current })
        let offer = try #require(CatalogReviewOfferTestsHelpers.offer(try CatalogReviewOfferTestsHelpers.browse(), [Self.reader(a, store.snapshots["a"])]))
        let lease = offer.makeBaselineLease()
        var completions: [CatalogInstalledCompletion] = []
        store.didCompleteRead = { completion in
            completions.append(completion)
            lease.observe(completion)
        }
        let preSend: @Sendable () -> Bool = { lease.isCurrent }

        try #require(await WatchTestSupport.eventually { await a.client.openedWatch })
        watch.send(.notice(try #require(CatalogComputerSamples.watchNotices().first)))
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(2) })
        #expect(store.snapshots["a"]?.freshness == .awaitingRead)
        #expect(completions.isEmpty && preSend())
        await a.client.fail(2)
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .stale })
        #expect(completions.isEmpty && preSend())

        store.bind(computers: [aComputer], accountID: Self.owner)
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(3) })
        #expect(store.snapshots["a"]?.freshness == .stale)
        #expect(completions.isEmpty && preSend())
        let pinned = try #require(Self.installedRows().first { $0["name"] as? String == CatalogReviewOfferTestsHelpers.flow.name })
        await a.client.answer(3, try Self.installedBody([Self.changedRow(pinned, version: "1.5.0", pinned: true)]))
        try #require(await WatchTestSupport.eventually { completions.count == 1 })
        #expect(completions.first?.binding == aComputer.installedBinding(accountID: Self.owner))
        #expect(completions.first?.startedAt == store.snapshots["a"]?.readStartedAt)
        #expect(!preSend())
        store.stop()
        #expect(completions.count == 1)
    }

@Test func postApplyBarrierRejectsOldInFlightReadsAndFailedRefreshAcrossComputers() async throws {
        let a = Self.computer("a"), b = Self.computer("b")
        let store = CatalogInstalledStore(pollInterval: .seconds(60))
        defer { store.stop(); Task { await a.client.releaseAll(); await b.client.releaseAll() } }
        store.bind(computers: [Self.installedComputer(b), Self.installedComputer(a)], accountID: Self.owner)
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(1) })
        try #require(await WatchTestSupport.eventually { await b.client.isHolding(1) })
        let applied = ContinuousClock.now
        var barrier = CatalogReviewRefreshBarrier(package: CatalogReviewOfferTestsHelpers.flow, accountID: Self.owner,
                                                  computerKey: "a", outcomeAt: applied)
        let oldA = try #require(Self.snapshot(Self.installedRows()).answer)
        barrier.observe(.init(binding: Self.reader(a, nil).binding, startedAt: applied, answer: oldA))
        barrier.observe(.init(binding: Self.reader(a, nil, account: "different account").binding,
                              startedAt: applied + .seconds(1), answer: oldA))
        #expect(barrier.awaitingPreparingRead)
        var completed: [String] = []
        store.didCompleteRead = {
            completed.append($0.binding.computerKey)
            barrier.observe($0)
        }
        let listing = try CatalogReviewOfferTestsHelpers.browse()
        func offers() -> CatalogReviewOffer? {
            CatalogReviewOfferTestsHelpers.offer(listing, [Self.reader(b, store.snapshots["b"]), Self.reader(a, store.snapshots["a"])], barrier: barrier)
        }

        let empty = try Self.installedBody([])
        let recorded = try Self.recording("phone.json", "phone-installed").decodedBody()
        store.refreshInstalled(accountID: Self.owner, computerKey: "a", startedAfter: applied)
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(2) })
        await a.client.answer(1, recorded)
        await b.client.answer(1, empty)
        try #require(await WatchTestSupport.eventually { store.snapshots["b"]?.freshness == .current })
        #expect(completed == ["b"])
        #expect(offers() == nil && barrier.awaitingPreparingRead)

        await a.client.fail(2)
        try #require(await WatchTestSupport.eventually { store.snapshots["a"]?.freshness == .stale })
        #expect(offers() == nil && barrier.awaitingPreparingRead)
        store.refreshInstalled(accountID: Self.owner, computerKey: "a", startedAfter: applied)
        try #require(await WatchTestSupport.eventually { await a.client.isHolding(3) })
        #expect(offers() == nil)
        let pinned = try #require(Self.installedRows().first { $0["name"] as? String == CatalogReviewOfferTestsHelpers.flow.name })
        await a.client.answer(3, try Self.installedBody([Self.changedRow(pinned, version: "2.0.0", pinned: true)]))
        try #require(await WatchTestSupport.eventually { !barrier.awaitingPreparingRead })
        #expect(completed == ["b", "a"])
        #expect(offers() == nil, "B's old absence cannot offer an install after A catches up")

        store.refreshInstalled(accountID: Self.owner, computerKey: "b", startedAfter: applied)
        try #require(await WatchTestSupport.eventually { await b.client.isHolding(2) })
        await b.client.answer(2, empty)
        try #require(await WatchTestSupport.eventually { offers()?.binding.computerKey == "b" })
        #expect(offers()?.target.change == .add(name: CatalogReviewOfferTestsHelpers.flow.name, version: "2.0.0"))
    }

private struct Computer {
        let key: String
        let client: OfferComputer
    }

    private static func computer(_ key: String, watch: ScriptedWatch? = nil) -> Computer {
        Computer(key: key, client: OfferComputer(watch: watch))
    }

    private static func installedComputer(_ computer: Computer) -> CatalogInstalledStore.Computer {
        .init(publicKey: computer.key, client: computer.client)
    }

    private static func reader(_ computer: Computer, _ snapshot: CatalogInstalledSnapshot?, support: Support? = supported,
                               account: String = owner) -> CatalogReviewOfferTestsHelpers.Reader {
        .init(binding: installedComputer(computer).installedBinding(accountID: account), snapshot: snapshot, support: support)
    }

    private static func completed(_ reader: CatalogReviewOfferTestsHelpers.Reader) throws -> CatalogInstalledCompletion {
        let answer = try #require(reader.snapshot?.answer)
        return CatalogInstalledCompletion(binding: reader.binding, startedAt: .now, answer: answer)
    }

    private static func snapshot(_ rows: [[String: Any]], freshness: CatalogInstalledSnapshot.Freshness = .current) throws -> CatalogInstalledSnapshot {
        .init(answer: try CatalogInstalledAnswer.decode(installedBody(rows)), freshness: freshness)
    }

    private static func installedBody(_ rows: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["packages": rows, "updates": ["complete": true, "checkedAtMs": 700]])
    }

    // The dependency-updates recording pins the flow via persona-board.
    private static func dependencyRows() -> [[String: Any]] {
        [["kind": dependency.kind, "name": dependency.name, "version": "1.0.0", "pinned": true, "approval_here": "needed"],
         ["kind": "persona", "name": "@example/persona-board", "version": "1.0.0", "pinned": true, "selected": true]]
    }

    private static func installedResult(_ rows: [[String: Any]], updates: Any?) throws -> CatalogInstalledSnapshot {
        var object: [String: Any] = ["packages": rows]
        object["updates"] = updates
        let frame = try JSONSerialization.data(withJSONObject: ["result": object])
        let body = try FedManagementClient.decodeReply(body: frame, method: FedOperation.catalogInstalled.rawValue)
        return .init(answer: try CatalogInstalledAnswer.decode(body), freshness: .current)
    }

    private static func changedRow(_ row: [String: Any], version: String? = nil, pinned: Bool?) -> [String: Any] {
        var result = row
        if let version { result["version"] = version }
        result["pinned"] = pinned
        return result
    }

private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", request = "request_bytes", reply = "reply_bytes" }

        var frame: Data { Data(reply.utf8) }

        func decodedBody() throws -> Data {
            let request = try #require(try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
            let method = try #require(request["method"] as? String)
            return try CatalogReviewFixtureBody.decode(frame, method: method)
        }
    }

    private static func recording(_ file: String, _ name: String) throws -> Recording {
        let url = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(file)
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: url))
        return try #require(recordings.first { $0.name == name })
    }

    private static func installedRows() throws -> [[String: Any]] {
        let body = try recording("phone.json", "phone-installed").decodedBody()
        let withOffer = try CatalogReviewOfferTestsHelpers.addingUpdateOffer(to: body, for: CatalogReviewOfferTestsHelpers.flow, version: "2.0.0")
        let rows = try #require(try JSONSerialization.jsonObject(with: withOffer) as? [String: Any])
        return try #require(rows["packages"] as? [[String: Any]])
    }

    private static func recordedReview(_ file: String, _ name: String) throws -> [String: Any] {
        let recording = try recording(file, name)
        let decoder = JSONDecoder()
        let frame = try decoder.decode([String: FedJSONValue].self, from: recording.frame)
        let body = try recording.decodedBody()
        #expect(try decoder.decode(FedJSONValue.self, from: body) == frame["result"])
        let fixture = try CatalogReviewFixtureBody.restoringDigest(in: body)
        return try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
    }

private enum Route { case prepare, get, changed }

private enum Unexpected: Error { case noRefusal }

    private static func review(_ body: [String: Any], method: FedOperation) throws -> CatalogReview {
        let frame = try JSONSerialization.data(withJSONObject: ["result": body])
        return try CatalogReview.decode(FedManagementClient.decodeReply(body: frame, method: method.rawValue))
    }

    private static func review(_ body: [String: Any], route: Route) throws -> CatalogReview {
        switch route {
        case .prepare: return try review(body, method: .catalogReviewPrepare)
        case .get: return try review(body, method: .catalogReviewGet)
        case .changed:
            let frame = try JSONSerialization.data(withJSONObject: ["code": "review_changed", "detail": body, "message": "Changed"])
            do {
                _ = try FedManagementClient.decodeReply(body: frame, method: FedOperation.catalogReviewApplyChecked.rawValue)
            } catch {
                let refusal = try #require(CatalogReviewRefusal(error))
                return try refusal.successor()
            }
            throw Unexpected.noRefusal
        }
    }

    private static func replaceString(in value: Any, _ recorded: String, with replacement: String) -> Any {
        if let object = value as? [String: Any] { return object.mapValues { replaceString(in: $0, recorded, with: replacement) } }
        if let array = value as? [Any] { return array.map { replaceString(in: $0, recorded, with: replacement) } }
        if let string = value as? String, string == recorded { return replacement }
        return value
    }
}

private actor OfferComputer: ManagementClient {
    private var negatives: Set<String> = []
    private var watchToOpen: ScriptedWatch?
    private var held: [Int: CheckedContinuation<Data, any Error>] = [:]
    private(set) var probed: [String] = []
    private(set) var openedWatch = false
    private(set) var readCount = 0

    init(watch: ScriptedWatch?) { watchToOpen = watch }

    func setNegatives(_ methods: Set<String>) { negatives = methods }

    func isOperationAvailable(_ method: String) async -> Bool {
        probed.append(method)
        return !negatives.contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.catalogInstalled.rawValue, params.isEmpty else {
            Issue.record("Offer eligibility must not send \(method)")
            throw URLError(.unsupportedURL)
        }
        readCount += 1
        let number = readCount
        // Ignore cancellation to test that the store discards a superseded result.
        return try await withCheckedThrowingContinuation { held[number] = $0 }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.catalogInstalledWatch.rawValue && params.isEmpty)
        guard let watch = watchToOpen else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed) }
        watchToOpen = nil
        openedWatch = true
        return watch
    }

    func isHolding(_ number: Int) -> Bool { held[number] != nil }
    func answer(_ number: Int, _ body: Data) { held.removeValue(forKey: number)?.resume(returning: body) }
    func fail(_ number: Int) { held.removeValue(forKey: number)?.resume(throwing: URLError(.notConnectedToInternet)) }

    func releaseAll() {
        for continuation in held.values { continuation.resume(throwing: CancellationError()) }
        held.removeAll()
    }
}
