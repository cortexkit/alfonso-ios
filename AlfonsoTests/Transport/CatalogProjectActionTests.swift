import Foundation
import Observation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Project page's kind and pack changes. Requests go through the real
/// wire builder and replies through the production decoder; every device
/// check here is a synthetic reply, and every account is simulated.
@MainActor struct CatalogProjectActionTests {
    fileprivate typealias Action = CatalogProjectAction
    fileprivate static let project = "served-project"
    fileprivate static let software = "@example/software"

    // MARK: Kind

    @Test(arguments: ["kind-with-default", "kind-without-default", "kind-with-conflicting-defaults", "no-kind",
                      "kind-count-unavailable"])
    func aKindChangeChecksTheProposedKindsDefaultBeforeConfirming(_ sample: String) async throws {
        let fixture = try ActionFixture.phone("kind-preview", "phone-\(sample)")
        let domain = fixture.request["domain"] as? String
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [.projectPackChangePreview: [fixture.reply]])
        let harness = try await ActionHarness(probe)
        let model = harness.model
        #expect(model.openKinds())
        let choice = try #require(kindChoice(model, domain))
        await model.chooseKind(choice, displayed: model.displayID)?.value
        let review = try #require(reviewing(model))
        #expect(await probe.writes.isEmpty)
        try await expectFrame(probe.frames(.projectPackChangePreview).first, equals: fixture.request)
        switch sample {
        case "kind-with-default":
            let pack = try Action.Package(name: "@example/memory-clear", version: "1.0.0")
            #expect(review.effect == .kind(.uses(pack, affected: 3)))
        case "no-kind":
            #expect(review.subject == .kind(domain: nil, title: "Not set"))
            #expect(CatalogProjectSheet.question(review.subject) == "Clear the project kind?")
            #expect(CatalogProjectSheet.confirmTitle(review.subject) == "Clear kind, then verify it’s you")
        case "kind-count-unavailable": #expect(review.effect == .kind(.unknown))
        default: #expect(review.effect == .kind(.stopsSaving))
        }

        await probe.setReplies(.projectSetDomain, [catalogData(["result": [
            "project_id": Self.project, "domain": domain.map { $0 as Any } ?? NSNull(), "noop": false,
        ]])])
        let readsBefore = await probe.frames(.projectGetPack).count
        await model.confirm(displayed: model.displayID)?.value
        #expect(model.step == nil)
        let writes = await probe.writes
        #expect(writes.map(\.method) == [FedOperation.projectSetDomain.rawValue])
        try expectFrame(writes.first, equals: ["project_id": Self.project, "domain": domain.map { $0 as Any } ?? NSNull(),
                                               "request_key": "decision-1"])
        #expect(await probe.trackedAttempts == 1)
        // A kind change never touches the explicit pack, and the page reads both facts again.
        try #require(await WatchTestSupport.eventually { await probe.frames(.projectGetPack).count == readsBefore + 1 })
    }

    @Test func anExplicitPackSkipsTheDefaultCheckAndStaysVisible() async throws {
        let probe = ActionProbe(Self.reads(pack: .explicit(status: ["state": "available", "blocked": true])))
        let model = try await ActionHarness(probe).model
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        let review = try #require(reviewing(model))
        guard case .kind(.keepsPack(let pack)) = review.effect else { Issue.record("The kept pack isn't shown"); return }
        #expect(pack.name == "@example/project-memory" && pack.version == "1.0.0")
        #expect(pack.status == .unavailable)
        #expect(await probe.frames(.projectPackChangePreview).isEmpty)
        let words = sheetWords(model)
        #expect(words.contains("Change the kind to Clear kind?"))
        #expect(words.contains("Unavailable on Desk"))
        #expect(!words.contains(CatalogProjectSheet.stopsSaving) && !words.contains(CatalogProjectSheet.uncheckedKind))
        #expect(words.contains("Change kind, then verify it’s you"))
    }

    @Test func aFailedPackReadNeverMeansTheProjectFollowsItsDefault() async throws {
        let probe = ActionProbe(Self.reads(pack: nil))
        let model = try await ActionHarness(probe).model
        #expect(model.packChoices == nil)
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        #expect(try #require(reviewing(model)).effect == .kind(.unknown))
        #expect(await probe.frames(.projectPackChangePreview).isEmpty)
        #expect(sheetWords(model).contains(CatalogProjectSheet.uncheckedKind))
    }

    @Test func anOlderComputerRefusingTheProposedKindGetsTheUnknownWarningOnce() async throws {
        let refusal = try ActionFixture.phone("kind-preview", "phone-kind-with-pack-name")
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [.projectPackChangePreview: [refusal.reply]])
        let model = try await ActionHarness(probe).model
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        #expect(try #require(reviewing(model)).effect == .kind(.unknown))
        #expect(await probe.frames(.projectPackChangePreview).count == 1)
        #expect(model.canConfirm)
    }

    @Test func withoutThePreviewOperationTheKindReviewWarnsWithoutAsking() async throws {
        let probe = ActionProbe(Self.reads(pack: .unset), offered: [.projectSetDomain, .projectSetPack, .projectClearPack])
        let model = try await ActionHarness(probe).model
        #expect(model.packChoices == nil)
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        #expect(try #require(reviewing(model)).effect == .kind(.unknown))
        #expect(await probe.frames(.projectPackChangePreview).isEmpty)
    }

    @Test func aPreviewForAnotherAssignmentIsStaleAndOnlyRefreshes() async throws {
        let direct = try ActionFixture.phone("kind-preview", "direct-kind-with-default")
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [.projectPackChangePreview: [direct.reply]])
        let model = try await ActionHarness(probe).model
        let reads = await probe.frames(.projectGetPack).count
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        #expect(model.step == .finished(.stale, subject: .kind(domain: "@example/domain-clear", title: "Clear kind")))
        #expect(!model.canConfirm)
        try #require(await WatchTestSupport.eventually { await probe.frames(.projectGetPack).count == reads + 1 })
        #expect(await probe.writes.isEmpty)

        // The same holds for a pack preview whose target isn't the pack that was asked for.
        let wrongTarget = catalogData(["result": [
            "project_id": Self.project, "current_pack": NSNull(), "affected": 0,
            "target_pack": ["name": "@acme/memory-monorepo", "version": "0.2.0"],
        ]])
        let packProbe = ActionProbe(Self.reads(pack: .unset), extra: [.projectPackChangePreview: [wrongTarget]])
        let packs = try await ActionHarness(packProbe).model
        #expect(packs.openPacks())
        await packs.choosePack(try #require(packChoice(packs, "@acme/memory-monorepo")), displayed: packs.displayID)?.value
        #expect(packs.step == .finished(.stale, subject: monorepoSubject()))
        #expect(await packProbe.writes.isEmpty)
    }

    @Test func declinedAndStaleKindWritesKeepTheFormerChoiceAndAreNotResent() async throws {
        for (fixture, finish) in [(try ActionFixture.phone("phone-refusals", "declined"), Action.Finish.declined),
                                  (try ActionFixture.domain("domain-cancel"), .declined),
                                  (try ActionFixture.domain("domain-stale"), .stale)] {
            let probe = ActionProbe(Self.reads(pack: .explicit()), extra: [.projectSetDomain: [fixture.reply]])
            let model = try await ActionHarness(probe).model
            let reads = await probe.frames(.projectGetDomain).count
            #expect(model.openKinds())
            await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
            await model.confirm(displayed: model.displayID)?.value
            #expect(model.step == .finished(finish, subject: .kind(domain: "@example/domain-clear", title: "Clear kind")))
            #expect(model.kindLine == "Software engineering")
            #expect(await probe.trackedAttempts == 1)
            #expect(await probe.writes.count == 1)
            if finish == .stale {
                try #require(await WatchTestSupport.eventually { await probe.frames(.projectGetDomain).count == reads + 1 })
            }
            // Nothing on the finished sheet can send the write again.
            #expect(model.confirm(displayed: model.displayID) == nil)
            #expect(model.checkStatus(displayed: model.displayID) == nil)
        }
    }

    @Test func refusalCodesAreNeverShown() async throws {
        let refusal = try ActionFixture.phone("phone-refusals", "claimed-route")
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [
            .projectPackChangePreview: [Self.previewReply(target: Self.monorepo, affected: 0)], .projectSetPack: [refusal.reply],
        ])
        let model = try await ActionHarness(probe).model
        #expect(model.openPacks())
        await model.choosePack(try #require(packChoice(model, "@acme/memory-monorepo")), displayed: model.displayID)?.value
        await model.confirm(displayed: model.displayID)?.value
        #expect(model.step == .finished(.refused(code: "caller_forbidden"), subject: monorepoSubject()))
        let words = sheetWords(model)
        #expect(words.contains("The computer refused this change."))
        #expect(!words.contains("Details") && !words.contains("Hide details") && !words.contains("caller_forbidden"))
    }
}

// MARK: - Packs

extension CatalogProjectActionTests {
    @Test(arguments: [214, 1, 0, -1])
    func aPackReviewShowsTheComputersCountAndConfirmsThePreviewedVersion(_ affected: Int) async throws {
        let count: Int? = affected < 0 ? nil : affected
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [
            .projectPackChangePreview: [Self.previewReply(target: Self.monorepo, affected: count)],
            .projectSetPack: [Self.setReceipt(Self.monorepo)],
        ])
        let model = try await ActionHarness(probe).model
        #expect(model.openPacks())
        guard case .packs(let rows)? = model.step else { Issue.record("No pack choices"); return }
        // The current row comes from project.get_pack, never from the kind's default.
        #expect(rows.first == Action.PackChoice(target: nil, title: "Use the default", name: nil, version: nil, scope: nil,
                                                isCertified: false, isCurrent: true))
        #expect(rows.compactMap(\.target) == [.pack(Self.monorepo), .pack(Self.projectMemory)])
        await model.choosePack(try #require(packChoice(model, "@acme/memory-monorepo")), displayed: model.displayID)?.value
        let review = try #require(reviewing(model))
        let expected: CatalogProjectWire.Preview.Count = count.map { .affected($0) } ?? .unavailable(reason: "capability_absent")
        #expect(review.effect == .count(expected))
        try await expectFrame(probe.frames(.projectPackChangePreview).first, equals: [
            "project_id": Self.project, "name": Self.monorepo.name, "version": Self.monorepo.version,
        ])
        let words = sheetWords(model)
        #expect(words.contains("Use this memory pack?"))
        #expect(words.contains("Use Monorepo, then verify it’s you"))
        switch count {
        case nil: #expect(words.contains { $0.hasPrefix("The number of memories this leaves behind can’t be read right now.") })
        case 0?: #expect(words.contains("None of this project’s memories are in categories that pack doesn’t have."))
        case let count?: #expect(words.contains(CatalogProjectSheet.leftBehind(count)))
        }
        #expect(model.canConfirm)
        #expect(await probe.writes.isEmpty)

        await model.confirm(displayed: model.displayID)?.value
        #expect(model.step == nil)
        let writes = await probe.writes
        #expect(writes.map(\.method) == [FedOperation.projectSetPack.rawValue])
        try expectFrame(writes.first, equals: ["project_id": Self.project, "name": Self.monorepo.name,
                                               "version": Self.monorepo.version, "request_key": "decision-1"])
    }

    @Test func aNamedPackStaysDistinctFromTheSameVersionsAutomaticDefault() async throws {
        let package = Self.projectMemory
        var replies = Self.reads(pack: .unset)
        replies[.projectKinds] = [catalogData(["result": ["kinds": [[
            "domain": Self.software, "default_pack": ["name": package.name],
        ]]]])]
        replies[.projectGetPack] = [Self.packReply(.unset), Self.packReply(.explicit()), Self.packReply(.unset)]
        replies[.projectPackChangePreview] = [
            try ActionFixture.phone("phone-preview", "preview-version").reply,
            catalogData(["result": [
                "project_id": Self.project, "affected": 0, "target_pack": NSNull(),
                "current_pack": ["name": package.name, "version": package.version],
                "default": ["state": "chosen", "selected_by": "domain_default", "name": package.name, "version": package.version],
            ]]),
        ]
        replies[.projectSetPack] = [try ActionFixture.phone("phone-preview", "set-previewed-version").reply]
        replies[.projectClearPack] = [try ActionFixture.phone("phone-pack", "clear-pack").reply]
        let probe = ActionProbe(replies)
        let model = try await ActionHarness(probe).model
        try #require(model.openPacks())
        #expect(model.packChoices?.filter(\.isCurrent).map(\.title) == ["Use the default"])
        let named = try #require(packChoice(model, package.name))
        await model.choosePack(named, displayed: model.displayID)?.value
        #expect(try #require(reviewing(model)).change == .setPack(package))
        #expect(await probe.writes.isEmpty)
        await model.confirm(displayed: model.displayID)?.value
        try #require(await WatchTestSupport.eventually { model.packLine?.name == package.name })

        try #require(model.openPacks())
        #expect(model.packChoices?.filter(\.isCurrent).map(\.title) == ["Project memory"])
        let automatic = try #require(packChoice(model, nil))
        #expect(automatic.title == "Use the default")
        await model.choosePack(automatic, displayed: model.displayID)?.value
        let review = try #require(reviewing(model))
        #expect(review.change == .clearPack)
        #expect(review.subject == .followDefault(.init(package: package, selectedBy: .domainDefault)))
        #expect(sheetWords(model).contains("Use the default, then verify it’s you"))
        #expect(await probe.writes.count == 1)
        await model.confirm(displayed: model.displayID)?.value
        let writes = await probe.writes
        #expect(writes.map(\.method) == [FedOperation.projectSetPack.rawValue, FedOperation.projectClearPack.rawValue])
        try expectFrame(writes.first, equals: ["project_id": Self.project, "name": package.name,
                                               "version": package.version, "request_key": "decision-1"])
        try expectFrame(writes.last, equals: ["project_id": Self.project, "request_key": "decision-2"])
        #expect(await WatchTestSupport.eventually { model.packChoices?.first?.title == "Use the default" })
    }

    @Test func returningAfterAClearPreviewsTheFormerPackAndAsksForASecondCheck() async throws {
        let clearPreview = try ActionFixture.phone("phone-preview", "preview-clear-fallback")
        let clear = try ActionFixture.phone("phone-pack", "clear-pack")
        let returnPreview = try ActionFixture.phone("phone-preview", "preview-version")
        let returnWrite = try ActionFixture.phone("phone-preview", "set-previewed-version")
        var replies = Self.reads(pack: .explicit())
        replies[.projectGetPack] = [Self.packReply(.explicit()), Self.packReply(.unset), Self.packReply(.explicit())]
        replies[.projectPackChangePreview] = [clearPreview.reply, returnPreview.reply]
        replies[.projectClearPack] = [clear.reply]
        replies[.projectSetPack] = [returnWrite.reply]
        let probe = ActionProbe(replies)
        let harness = try await ActionHarness(probe)
        let model = harness.model
        #expect(model.backTo == nil)

        #expect(model.openPacks())
        await model.choosePack(try #require(packChoice(model, nil)), displayed: model.displayID)?.value
        let review = try #require(reviewing(model))
        let fallback = try Action.Package(name: "@cortexkit/memory-swe", version: "1.1.0")
        #expect(review.subject == .followDefault(.init(package: fallback, selectedBy: .bundledDefault)))
        #expect(review.effect == .count(.affected(1)))
        try await expectFrame(probe.frames(.projectPackChangePreview).first, equals: clearPreview.request)
        await model.confirm(displayed: model.displayID)?.value
        #expect(model.step == nil)
        try #require(await WatchTestSupport.eventually { model.packLine == .init(status: .unset) })

        // The link opens a new review of the former pack. It never writes on its own.
        let back = try #require(model.backTo)
        #expect(back.target == .pack(Self.projectMemory))
        #expect(pageWords(harness).contains("Back to Project memory…"))
        await model.returnToFormer(displayed: model.displayID)?.value
        #expect(try #require(reviewing(model)).change == .setPack(Self.projectMemory))
        #expect(await probe.writes.count == 1)
        try await expectFrame(probe.frames(.projectPackChangePreview).last, equals: returnPreview.request)
        await model.confirm(displayed: model.displayID)?.value
        #expect(model.step == nil)

        let writes = await probe.writes
        #expect(writes.map(\.method) == [FedOperation.projectClearPack.rawValue, FedOperation.projectSetPack.rawValue])
        try expectFrame(writes.first, equals: ["project_id": Self.project, "request_key": "decision-1"])
        try expectFrame(writes.last, equals: returnWrite.request.merging(["request_key": "decision-2"]) { _, new in new })
        #expect(await probe.trackedAttempts == 2)
        try #require(await WatchTestSupport.eventually { model.backTo?.target == .followDefault })
    }

    @Test func clearingWithoutANamedDefaultCannotBeConfirmed() async throws {
        let preview = try ActionFixture.memory("pack-change-preview-clear-old-module")
        let probe = ActionProbe(Self.reads(pack: .explicit()), extra: [.projectPackChangePreview: [preview.reply]])
        let model = try await ActionHarness(probe).model
        #expect(model.openPacks())
        await model.choosePack(try #require(packChoice(model, nil)), displayed: model.displayID)?.value
        #expect(model.step == .finished(.noReplacement, subject: nil))
        #expect(!model.canConfirm)
        try expectFrame(await probe.frames(.projectPackChangePreview).first, equals: preview.request)
        #expect(await probe.writes.isEmpty)
    }

    @Test func aRefusedOrLostPreviewOffersAFreshCheckWithoutAWrite() async throws {
        let refused = try ActionFixture.served("wrong-version")
        for replies in [[refused.reply], []] {
            let probe = ActionProbe(Self.reads(pack: .unset), extra: [.projectPackChangePreview: replies])
            let model = try await ActionHarness(probe).model
            #expect(model.openPacks())
            await model.choosePack(try #require(packChoice(model, "@acme/memory-monorepo")), displayed: model.displayID)?.value
            #expect(model.step == .finished(.notChecked(.pack(Self.monorepo)), subject: monorepoSubject()))
            #expect(sheetWords(model).contains("Check again"))
            await model.checkAgain(displayed: model.displayID)?.value
            #expect(await probe.frames(.projectPackChangePreview).count == 2)
            #expect(await probe.writes.isEmpty)
        }
    }

    @Test func theSameProjectOnTwoComputersUsesEachComputersOwnAssignment() async throws {
        let first = ActionProbe(Self.reads(pack: .explicit()), extra: [
            .projectPackChangePreview: [Self.previewReply(target: Self.monorepo, current: Self.projectMemory, affected: 2)],
            .projectSetPack: [Self.setReceipt(Self.monorepo)],
        ])
        var secondReplies = Self.reads(pack: .explicit(version: "2.0.0"))
        // The second computer answers with the first computer's assignment.
        secondReplies[.projectPackChangePreview] = [Self.previewReply(target: Self.monorepo, current: Self.projectMemory, affected: 2)]
        let second = ActionProbe(secondReplies)
        let one = try await ActionHarness(first).model
        let two = try await ActionHarness(second).model
        for model in [one, two] {
            #expect(model.openPacks())
            await model.choosePack(try #require(packChoice(model, "@acme/memory-monorepo")), displayed: model.displayID)?.value
        }
        #expect(reviewing(one) != nil)
        #expect(two.step == .finished(.stale, subject: monorepoSubject()))
        await one.confirm(displayed: one.displayID)?.value
        #expect(await first.writes.count == 1)
        #expect(await second.writes.isEmpty)
    }
}

// MARK: - Ownership and outcomes

extension CatalogProjectActionTests {
    @Test func aLostReplyIsReadBackOnTheOriginalClientAndNeverResent() async throws {
        let receipt = catalogData(["result": ["project_id": Self.project, "domain": "@example/domain-clear", "noop": false]])
        let probe = ActionProbe(Self.reads(pack: .explicit()))
        await probe.loseReplies(to: .projectSetDomain, readBack: [.failure(FedSettledOutcomeError.timedOut), .success(receipt)])
        let harness = try await ActionHarness(probe)
        let model = harness.model
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        await model.confirm(displayed: model.displayID)?.value
        try #require(await WatchTestSupport.eventually {
            model.step == .finished(.unknown(canCheck: true), subject: .kind(domain: "@example/domain-clear", title: "Clear kind"))
        })
        #expect(sheetWords(model).contains("Check status"))

        // Closing keeps the unknown outcome checkable from the page.
        model.dismissSheet()
        #expect(model.sheetHidden && model.step != nil)
        #expect(pageWords(harness).contains("The last change needs attention."))
        model.showSheet()
        await model.checkStatus(displayed: model.displayID)?.value
        #expect(model.step == nil)
        #expect(await probe.readBacks == 2)
        #expect(await probe.trackedAttempts == 1)
        #expect(await probe.writes.count == 1)
    }

    @Test(arguments: [false, true])
    func replacingTheAccountOrClientBeforeDispatchSendsNothing(_ replacesClient: Bool) async throws {
        let probe = ActionProbe(Self.reads(pack: .explicit()))
        let other = ActionProbe(Self.reads(pack: .explicit()))
        let harness = try await ActionHarness(probe)
        let model = harness.model
        #expect(model.openKinds())
        await model.chooseKind(try #require(kindChoice(model, "@example/domain-clear")), displayed: model.displayID)?.value
        await probe.holdDispatch()
        let sending = try #require(model.confirm(displayed: model.displayID))
        try #require(await WatchTestSupport.eventually { await probe.dispatchIsHeld })
        // The Catalog binding is revoked synchronously, before any observer of the change runs.
        harness.live.revoke()
        if replacesClient { harness.owner.computer = .init(publicKey: "paired-owner", client: other) }
        await probe.releaseDispatch()
        await sending.value
        await WatchTestSupport.settle()
        #expect(await probe.trackedAttempts == 1)
        #expect(await probe.writes.isEmpty)
        #expect(await other.requests == 0)
        if replacesClient { #expect(model.step == nil && model.kindLine == nil) }
        else { #expect(model.step == .finished(.notSent, subject: .kind(domain: "@example/domain-clear", title: "Clear kind"))) }
    }

    @Test func narrowProjectRowsKeepTheChangeLabelAndEachHeadingWordWhole() async throws {
        let harness = try await ActionHarness(ActionProbe(Self.reads(pack: .explicit())))
        let route = CatalogProjectRoute(computerKey: "paired-owner", agentID: "head", projectID: Self.project,
                                        name: "Reef", roots: [], members: [])
        let page = CatalogProjectPage(route: route, model: harness.model, computerName: "Desk", creature: { _ in nil },
                                      openAlfonso: { _ in }, onBack: {})
        for width in [CGFloat(280), 362, 780] {
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let views = page.render(width: width, category: category).map { $0.make() }.flatMap(Self.views)
                for (title, action) in [("Kind", "Change kind"), ("Memory pack", "Change memory pack")] {
                    let button = try #require(views.compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == action })
                    let labels = Self.views(button).compactMap { $0 as? UILabel }
                    let link = try #require(labels.first { $0.text == "Change…" })
                    let heading = try #require(labels.first { $0.text == title })
                    let linkWidth = ("Change…" as NSString).size(withAttributes: [.font: link.font as Any]).width
                    #expect(link.bounds.width + 1 >= linkWidth)
                    #expect(link.bounds.height <= ceil(link.font.lineHeight) + 1)
                    for word in title.split(separator: " ") {
                        let width = (String(word) as NSString).size(withAttributes: [.font: heading.font as Any]).width
                        #expect(heading.bounds.width + 1 >= width)
                    }
                    let linkFrame = link.convert(link.bounds, to: button)
                    let titleFrame = heading.convert(heading.bounds, to: button)
                    #expect(!linkFrame.intersects(titleFrame))
                    if category == .large || width == 780 { #expect(linkFrame.minX >= titleFrame.maxX) }
                }
            }
        }
        #expect(await harness.probe.writes.isEmpty)
    }

    @Test func noControlIsOfferedWithoutTheWriteBindingOrTheComputersOperations() async throws {
        let unbound = try await ActionHarness(ActionProbe(Self.reads(pack: .explicit())), liveness: false)
        let unoffered = try await ActionHarness(ActionProbe(Self.reads(pack: .explicit()), offered: []))
        let revoked = try await ActionHarness(ActionProbe(Self.reads(pack: .explicit())))
        revoked.live.revoke()
        for harness in [unbound, unoffered, revoked] {
            let model = harness.model
            #expect(model.kindLine == "Software engineering")
            #expect(model.kindChoices == nil && model.packChoices == nil)
            #expect(!model.openKinds() && !model.openPacks())
            let words = pageWords(harness)
            #expect(words.contains("Change the kind or memory pack in Alfonso on a computer."))
            #expect(!words.contains("Change kind") && !words.contains("Change memory pack"))
            #expect(await harness.probe.frames(.projectPackChangePreview).isEmpty)
            #expect(await harness.probe.writes.isEmpty)
        }

        let offered = try await ActionHarness(ActionProbe(Self.reads(pack: .explicit())))
        let words = pageWords(offered)
        #expect(words.contains("Change kind") && words.contains("Change memory pack"))
        #expect(!words.contains("Change the kind or memory pack in Alfonso on a computer."))
    }

    @Test func twoRapidPicksStartOneCheck() async throws {
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [
            .projectPackChangePreview: [Self.previewReply(target: Self.monorepo, affected: 1)],
        ])
        let model = try await ActionHarness(probe).model
        #expect(model.openPacks())
        let displayed = model.displayID
        let monorepo = try #require(packChoice(model, "@acme/memory-monorepo"))
        let projectMemory = try #require(packChoice(model, "@example/project-memory"))
        await probe.hold(.projectPackChangePreview)
        let first = try #require(model.choosePack(monorepo, displayed: displayed))
        #expect(model.choosePack(projectMemory, displayed: displayed) == nil)
        #expect(!model.openKinds() && !model.openPacks())
        await probe.release(.projectPackChangePreview)
        await first.value
        #expect(reviewing(model)?.change == .setPack(Self.monorepo))
        #expect(await probe.frames(.projectPackChangePreview).count == 1)
    }

    @Test func cancellingACheckOrAReviewSendsNothing() async throws {
        let probe = ActionProbe(Self.reads(pack: .unset), extra: [
            .projectPackChangePreview: [Self.previewReply(target: Self.monorepo, affected: 1)],
        ])
        let model = try await ActionHarness(probe).model
        #expect(model.openPacks())
        await probe.hold(.projectPackChangePreview)
        let choice = try #require(packChoice(model, "@acme/memory-monorepo"))
        let checking = try #require(model.choosePack(choice, displayed: model.displayID))
        try #require(await WatchTestSupport.eventually { await probe.isHeld(.projectPackChangePreview) })
        model.dismissSheet()
        #expect(model.step == nil)
        await probe.release(.projectPackChangePreview)
        await checking.value
        #expect(model.step == nil)

        #expect(model.openPacks())
        await model.choosePack(try #require(packChoice(model, "@acme/memory-monorepo")), displayed: model.displayID)?.value
        let displayed = model.displayID
        model.dismissSheet()
        #expect(model.confirm(displayed: displayed) == nil)
        #expect(await probe.writes.isEmpty)
        #expect(await probe.trackedAttempts == 0)
    }

    @Test func anOlderReadThatAnswersLateCannotReplaceTheReadAfterAWrite() async throws {
        var replies = Self.reads(pack: .explicit())
        replies[.projectGetDomain] = [Self.domainReply("@example/domain-clear"), Self.domainReply(Self.software)]
        replies[.projectPackChangePreview] = [try ActionFixture.phone("phone-preview", "preview-clear-fallback").reply]
        replies[.projectClearPack] = [try ActionFixture.phone("phone-pack", "clear-pack").reply]
        let probe = ActionProbe(replies)
        await probe.hold(.projectGetDomain)
        let model = try await ActionHarness(probe, waitForReads: false).model
        try #require(await WatchTestSupport.eventually { model.packChoices != nil })
        #expect(model.kindLine == nil)
        #expect(model.openPacks())
        await model.choosePack(try #require(packChoice(model, nil)), displayed: model.displayID)?.value
        await model.confirm(displayed: model.displayID)?.value
        try #require(await WatchTestSupport.eventually { model.kindLine == "Software engineering" })
        await probe.release(.projectGetDomain)
        await WatchTestSupport.settle()
        #expect(model.kindLine == "Software engineering")
    }

    @Test func theKindSheetUsesThePagesWordsAndTheDeviceCheckName() async throws {
        let model = try await ActionHarness(ActionProbe(Self.reads(pack: .unset))).model
        #expect(model.openKinds())
        guard case .kinds(let choices)? = model.step else { Issue.record("No kind choices"); return }
        #expect(choices.map(\.title) == ["Software engineering", "Clear kind", "@example/domain-clear-unknown",
                                         "@example/domain-clear-conflict", "Not set"])
        #expect(choices.filter(\.isCurrent).map(\.domain) == [Self.software])
        let words = sheetWords(model, check: .passcode)
        for expected in ["Kind", "Software engineering", "Not set", "Pick one to review the change before you verify it’s you.", "Cancel"] {
            #expect(words.contains(expected), "missing \(expected)")
        }
        // Choosing the current kind does nothing.
        #expect(model.chooseKind(choices[0], displayed: model.displayID) == nil)
        #expect(model.step == .kinds(choices))
    }
}

// MARK: - Support

fileprivate extension CatalogProjectActionTests {
    enum PackRead {
        case unset
        case explicit(status: [String: Any] = ["state": "available", "blocked": false], version: String = "1.0.0")
    }

    static let monorepo = try! Action.Package(name: "@acme/memory-monorepo", version: "0.3.0")
    static let projectMemory = try! Action.Package(name: "@example/project-memory", version: "1.0.0")

    static func reads(pack: PackRead?) -> [FedOperation: [Data]] {
        var replies: [FedOperation: [Data]] = [
            .projectKinds: [catalogData(["result": ["kinds": [
                ["domain": software, "title": "Software engineering", "default_pack": ["name": "@cortexkit/memory-swe"]],
                ["domain": "@example/domain-clear", "title": "Clear kind"],
                ["domain": "@example/domain-clear-unknown"],
                ["domain": "@example/domain-clear-conflict"],
                ["domain": software, "title": "A repeated entry"],
            ]]])],
            .projectGetDomain: [domainReply(software)],
            .catalogInstalled: [catalogData(["result": ["packages": [
                installedRow(projectMemory, title: "Project memory", scope: "@example"),
                installedRow(monorepo, title: "Monorepo", scope: "@acme"),
                ["kind": "memory-profile", "name": "@acme/agent-memory", "version": "1.0.0", "pinned": true,
                 "memory_profile": ["role": "agent", "serves": [software]]],
            ]]])],
        ]
        if let pack { replies[.projectGetPack] = [packReply(pack)] }
        return replies
    }

    static func installedRow(_ package: Action.Package, title: String, scope: String) -> [String: Any] {
        ["kind": "memory-profile", "name": package.name, "version": package.version, "title": title, "pinned": true,
         "publisher": ["scope": scope, "first_party": false],
         "memory_profile": ["role": "project", "serves": [software]]]
    }

    static func domainReply(_ domain: String) -> Data {
        catalogData(["result": ["project_id": project, "domain": domain]])
    }

    static func packReply(_ pack: PackRead) -> Data {
        switch pack {
        case .unset:
            catalogData(["result": ["project_id": project, "state": "unset"]])
        case .explicit(let status, let version):
            catalogData(["result": ["project_id": project, "state": "set", "local": true, "status": status,
                                    "pack": ["name": projectMemory.name, "version": version]]])
        }
    }

    static func previewReply(target: Action.Package?, current: Action.Package? = nil, affected: Int?) -> Data {
        func fields(_ package: Action.Package?) -> Any {
            package.map { ["name": $0.name, "version": $0.version] as [String: Any] } ?? NSNull()
        }
        var result: [String: Any] = ["project_id": project, "current_pack": fields(current), "target_pack": fields(target)]
        if let affected { result["affected"] = affected }
        else { result["count_unavailable"] = ["reason": "capability_absent"] }
        return catalogData(["result": result])
    }

    static func setReceipt(_ package: Action.Package) -> Data {
        catalogData(["result": ["project_id": project, "state": "set", "noop": false,
                                "pack": ["name": package.name, "version": package.version]]])
    }

    func kindChoice(_ model: CatalogProjectModel, _ domain: String?) -> Action.KindChoice? {
        guard case .kinds(let choices)? = model.step else { return nil }
        return choices.first { Action.sameDomain($0.domain, domain) }
    }

    /// Nil names the choice of following the kind's default.
    func packChoice(_ model: CatalogProjectModel, _ name: String?) -> Action.PackChoice? {
        guard case .packs(let choices)? = model.step else { return nil }
        return choices.first { choice in
            switch choice.target {
            case nil: false
            case .followDefault?: name == nil
            case .pack(let package)?: package.name == name
            }
        }
    }

    func reviewing(_ model: CatalogProjectModel) -> Action.Review? {
        guard case .review(let review)? = model.step else { return nil }
        return review
    }

    func monorepoSubject() -> Action.Subject {
        .pack(Self.monorepo, title: "Monorepo", scope: "@acme", isCertified: false)
    }

    func sheetWords(_ model: CatalogProjectModel, check: DeviceOwnerCheck = .faceID) -> [String] {
        let sheet = CatalogProjectSheet(model: model, computerName: "Desk", ownerCheck: { check })
        return sheet.render(width: 390, category: .large).map { $0.make() }.flatMap(Self.views).compactMap(Self.words)
    }

    func pageWords(_ harness: ActionHarness) -> [String] {
        let route = CatalogProjectRoute(computerKey: "paired-owner", agentID: "head", projectID: Self.project, name: "Reef",
                                        roots: [], members: [])
        let page = CatalogProjectPage(route: route, model: harness.model, computerName: "Desk", creature: { _ in nil },
                                      openAlfonso: { _ in }, ownerCheck: { .faceID }, onBack: {})
        return page.render(width: 390, category: .large).map { $0.make() }.flatMap(Self.views).compactMap(Self.words)
    }

    static func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
    static func words(_ view: UIView) -> String? { (view as? UILabel)?.text ?? view.accessibilityLabel }

    func expectFrame(_ frame: ActionProbe.Frame?, equals expected: [String: Any],
                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        let frame = try #require(frame, sourceLocation: sourceLocation)
        #expect(frame.module == "entorhinal", sourceLocation: sourceLocation)
        let sent = try #require(JSONSerialization.jsonObject(with: frame.params) as? NSDictionary, sourceLocation: sourceLocation)
        #expect(sent == expected as NSDictionary, sourceLocation: sourceLocation)
    }
}

@MainActor @Observable fileprivate final class ActionOwner {
    var computer: CatalogInstalledStore.Computer?
    init(_ computer: CatalogInstalledStore.Computer?) { self.computer = computer }
}

/// A model bound to one simulated account and paired computer.
@MainActor fileprivate final class ActionHarness {
    final class Keys {
        private var count = 0
        func next() -> String {
            count += 1
            return "decision-\(count)"
        }
    }

    let probe: ActionProbe
    let owner: ActionOwner
    /// Stands for the Catalog binding the app revokes before an account or client changes.
    let live: CatalogReviewLifetime
    let model: CatalogProjectModel

    init(_ probe: ActionProbe, liveness: Bool = true, waitForReads: Bool = true) async throws {
        self.probe = probe
        let owner = ActionOwner(.init(publicKey: "paired-owner", client: probe))
        let live = CatalogReviewLifetime()
        let keys = Keys()
        self.owner = owner
        self.live = live
        model = CatalogProjectModel(projectID: CatalogProjectActionTests.project, owner: { owner.computer }, writeLiveness: { computer in
            guard liveness, computer.client === probe else { return nil }
            return { live.isLive }
        }, markFolderPath: FolderPathMarks.steps, makeRequestKey: { keys.next() })
        if waitForReads { await model.start(on: "paired-owner")?.value }
        else { model.start(on: "paired-owner") }
    }
}

fileprivate struct ActionFixture {
    let request: [String: Any]
    let reply: Data

    private init(_ record: [String: Any]) throws {
        let request = try #require(record["request"] as? [String: Any])
        self.request = request["params"] as? [String: Any] ?? request
        reply = try JSONSerialization.data(withJSONObject: #require(record["reply"]))
    }

    static func phone(_ file: String, _ name: String) throws -> Self { try .init(record("project-pack-v1.3/\(file)", name)) }
    static func served(_ name: String) throws -> Self { try .init(record("project-pack-v1.3/served", name)) }
    static func memory(_ file: String) throws -> Self { try .init(record("memory-pack-v1.6/\(file)", nil)) }
    static func domain(_ name: String) throws -> Self { try .init(record("projects-place-v1.13/domain-writes", name)) }

    private static func record(_ file: String, _ name: String?) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent("\(file).json")
        let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        if let name { return try #require(records.first { $0["case"] as? String == name }) }
        try #require(records.count == 1)
        return try #require(records.first)
    }
}

/// Builds every frame with the production wire builder and decodes every
/// reply with the production decoder. A tracked call stands for a write the
/// computer confirmed with a synthetic device check.
fileprivate actor ActionProbe: ManagementClient {
    struct Frame: Sendable {
        let method: String
        let module: String
        let params: Data
        let tracked: Bool
    }

    struct Unavailable: Error {}
    struct LostReply: Error {}

    private var replies: [String: [Data]]
    private let offered: Set<String>?
    private var held: Set<String> = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    private var holdsDispatch = false
    private var dispatchWaiter: CheckedContinuation<Void, Never>?
    private var lost: Set<String> = []
    private var retained: [Result<Data, any Error>] = []
    private(set) var frames: [Frame] = []
    private(set) var trackedAttempts = 0
    private(set) var readBacks = 0

    init(_ replies: [FedOperation: [Data]], extra: [FedOperation: [Data]] = [:], offered: Set<FedOperation>? = nil) {
        self.replies = Dictionary(uniqueKeysWithValues: replies.merging(extra) { _, new in new }.map { ($0.rawValue, $1) })
        self.offered = offered.map { Set($0.map(\.rawValue)) }
    }

    var requests: Int { frames.count }
    var writes: [Frame] { frames.filter(\.tracked) }
    var dispatchIsHeld: Bool { dispatchWaiter != nil }
    func frames(_ operation: FedOperation) -> [Frame] { frames.filter { $0.method == operation.rawValue } }
    func isHeld(_ operation: FedOperation) -> Bool { waiting[operation.rawValue] != nil }
    func setReplies(_ operation: FedOperation, _ data: [Data]) { replies[operation.rawValue] = data }
    func hold(_ operation: FedOperation) { held.insert(operation.rawValue) }
    func holdDispatch() { holdsDispatch = true }

    func release(_ operation: FedOperation) {
        held.remove(operation.rawValue)
        waiting.removeValue(forKey: operation.rawValue)?.resume()
    }

    func releaseDispatch() {
        holdsDispatch = false
        dispatchWaiter?.resume()
        dispatchWaiter = nil
    }

    func loseReplies(to operation: FedOperation, readBack: [Result<Data, any Error>]) {
        lost.insert(operation.rawValue)
        retained = readBack
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered?.contains(method) ?? true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await execute(method: method, params: params, tracked: false)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        trackedAttempts += 1
        let effect = "effect-\(trackedAttempts)"
        // Stands for connection preparation, which can outlast a change of account or client.
        if holdsDispatch { await withCheckedContinuation { dispatchWaiter = $0 } }
        guard let dispatchAllowed, dispatchAllowed() else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        do {
            return .init(body: try await execute(method: method, params: params, tracked: true), effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        readBacks += 1
        guard !retained.isEmpty else { throw FedSettledOutcomeError.unknownEffect }
        return try FedManagementClient.decodeReply(body: retained.removeFirst().get(), method: method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        Issue.record("Project changes must not open a watch for \(method)")
        throw Unavailable()
    }

    private func execute(method: String, params: [String: any Sendable], tracked: Bool) async throws -> Data {
        let module = FedManagementClient.moduleOverrides[method] ?? FedManagementClient.moduleID
        let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "/unused", method: method).jsonData()
        frames.append(.init(method: method, module: module, params: wire, tracked: tracked))
        var queue = replies[method] ?? []
        let reply = queue.first
        if queue.count > 1 { queue.removeFirst() }
        replies[method] = queue
        if held.remove(method) != nil { await withCheckedContinuation { waiting[method] = $0 } }
        if tracked, lost.contains(method) { throw LostReply() }
        guard let reply else { throw Unavailable() }
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }
}
