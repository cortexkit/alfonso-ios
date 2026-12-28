import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

struct CatalogDirectorySessionTests {
    @Test func reconnectUpdatesReviewSupportAndThePendingStatusButtonOnTheSameClient() async throws {
        try await withCatalogNetwork { @MainActor in
            let package = CatalogPackageID(kind: "skill", name: "@example/garden")
            let waiting = CatalogPackageID(kind: "skill", name: "@example/waiting")
            let listing = catalogPage(rows: [catalogRow(kind: package.kind, name: package.name)])
            CatalogURLStub.install([.init(url: browseURL, body: listing)])
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile,
                readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
            let computer = ReviewProbeComputer(answers: true)
            await computer.permitReview(false)
            let computers = [CatalogInstalledStore.Computer(publicKey: "one", client: computer)]
            let connected = LockedValue(true)
            let reviews = CatalogReviewStore(connectionAvailable: { _ in connected.withLock { $0 } })
            reviews.setLiveBindings(accountID: "test", computers: computers)
            model.useReviewStore(reviews)
            model.start(computers: computers)
            defer { model.stop() }
            try #require(await catalogEventually { await computer.probes.contains(FedOperation.catalogReviewApplyChecked.rawValue) })
            #expect(model.reviewOffer(for: package) == nil)
            connected.withLock { $0 = false }
            let binding = try #require(reviews.binding(accountID: "test", computerKey: "one"))
            let link = CatalogReviewStore.Link(package: waiting, title: "Waiting")
            reviews.rememberApplyingReview("r1", on: binding, link: link,
                target: .init(change: .add(name: waiting.name, version: "1.0.0"), kind: .skill, installedVersion: nil))
            let decision = try #require(model.reviewModel(for: link))
            decision.openPending()
            let changed = LockedValue(false)
            let before = withObservationTracking { decision.state } onChange: { changed.withLock { $0 = true } }
            try #require(before == .pending(.ambiguous(computerKey: "one", origin: .reviewOnly,
                                                       canCheck: false, checking: false, readFailed: false)))
            // The button is pale because the computer is away, and the page says so.
            let sheet = CatalogReviewSheet(model: decision, names: { CatalogUseNames(computers: ["one": "Studio"]) })
            func words(in view: UIView) -> [String] { ((view as? UILabel)?.text).map { [$0] } ?? view.subviews.flatMap(words) }
            let page = try #require(sheet.topViewController)
            page.loadViewIfNeeded()
            page.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            page.view.layoutIfNeeded()
            #expect(words(in: page.view).contains("We haven’t heard back yet, and Studio isn’t connected. Check the status when it is."))
            connected.withLock { $0 = true }
            await computer.permitReview(true)
            #expect(await catalogEventually { changed.withLock { $0 } })
            #expect(decision.state == .pending(.ambiguous(computerKey: "one", origin: .reviewOnly,
                                                          canCheck: true, checking: false, readFailed: false)))
            #expect(await catalogEventually { model.reviewOffer(for: package)?.binding.computerKey == "one" })
            #expect(await computer.reads.allSatisfy { $0 == FedOperation.catalogInstalled.rawValue })
        }
    }

    @Test func aPreviouslyAvailableComputerThatDisconnectsCannotBlockTheSecondComputer() async throws {
        try await withCatalogNetwork { @MainActor in
            let package = CatalogPackageID(kind: "skill", name: "@example/garden")
            let listing = catalogPage(rows: [catalogRow(kind: package.kind, name: package.name)])
            CatalogURLStub.install([.init(url: browseURL, body: listing)])
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile,
                readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
            let first = ReviewProbeComputer(answers: true), second = ReviewProbeComputer(answers: true)
            let computers: [CatalogInstalledStore.Computer] = [
                .init(publicKey: "first", client: first), .init(publicKey: "second", client: second),
            ]
            let connected = LockedValue(true)
            let reviews = CatalogReviewStore(connectionAvailable: { client in
                (client as? ReviewProbeComputer) !== first || connected.withLock { $0 }
            })
            reviews.setLiveBindings(accountID: "test", computers: computers)
            model.useReviewStore(reviews)
            model.start(computers: computers)
            defer { model.stop() }
            try #require(await catalogEventually { model.reviewOffer(for: package)?.binding.computerKey == "first" })
            let initial = await first.probes
            connected.withLock { $0 = false }
            await first.permitReview(true)
            try #require(await catalogEventually { model.reviewOffer(for: package)?.binding.computerKey == "second" })
            #expect(await first.probes == initial, "A closed session must not dial just to test an operation")
            connected.withLock { $0 = true }
            await first.permitReview(true)
            #expect(await catalogEventually { model.reviewOffer(for: package)?.binding.computerKey == "first" })
            #expect(await first.probes == initial + initial)
        }
    }

    @Test func aComputerWithoutAnInstalledAnswerCannotDelayAnotherComputersOffer() async throws {
        try await withCatalogNetwork { @MainActor in
            let package = CatalogPackageID(kind: "skill", name: "@example/garden")
            let listing = catalogPage(rows: [catalogRow(kind: package.kind, name: package.name)])
            CatalogURLStub.install([.init(url: browseURL, body: listing)])
            let profile = UserProfileStore(computers: { [] }, permitsWrites: false)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile,
                readers: .init(publicClient: CatalogURLStub.client()), machineIDs: { [:] })
            let first = ReviewProbeComputer(answers: false), second = ReviewProbeComputer(answers: true)
            let computers: [CatalogInstalledStore.Computer] = [
                .init(publicKey: "first", client: first), .init(publicKey: "second", client: second),
            ]
            let reviews = CatalogReviewStore()
            reviews.setLiveBindings(accountID: "test", computers: computers)
            model.useReviewStore(reviews)
            model.start(computers: computers)
            defer { model.stop() }
            try #require(await catalogEventually {
                guard await first.reads == [FedOperation.catalogInstalled.rawValue] else { return false }
                return model.reviewOffer(for: package)?.binding.computerKey == "second"
            })
            #expect(await first.probes.isEmpty, "An operation lookup can start a dial to an offline computer")
            #expect(await second.probes.contains(FedOperation.catalogReviewApplyChecked.rawValue))
            #expect(await second.reads == [FedOperation.catalogInstalled.rawValue])

            // An answer from before the app went to sleep cannot offer a review on return.
            let firstLookups = await second.probes
            model.setForeground(false)
            #expect(model.reviewOffer(for: package) == nil)
            model.setForeground(true)
            #expect(model.reviewOffer(for: package) == nil)
            try #require(await catalogEventually { model.reviewOffer(for: package)?.binding.computerKey == "second" })
            #expect(await second.probes == firstLookups + firstLookups)
            #expect(await first.probes.isEmpty)
            #expect(await second.reads == Array(repeating: FedOperation.catalogInstalled.rawValue, count: 2))
        }
    }

    @Test func pluginsDirectoryBackKeepsListAndSelectionWithoutRefetchOrBorrowedFacts() async throws {
        try await withCatalogNetwork { @MainActor in
            let summary = "**Literal** [site](https://example.test/) %_!"
            let name = "@vendor/plugin-Exact"
            let continuationURL = "https://catalog.cortexkit.io/v1/browse?limit=50&cursor=keep%2Bliteral"
            let browse = catalogPage(rows: [catalogRow(kind: "plugin", name: name, summary: summary, firstParty: false,
                                                        title: "Sample plugin")], cursor: "keep+literal")
            CatalogURLStub.install([
                .init(url: browseURL, body: browse),
                .init(url: continuationURL, body: catalogPage(rows: [])),
                .init(url: snapshotURL, body: snapshot(plugin: name)),
            ])
            let (model, _) = makeModel(savviness: 2)
            defer { model.stop() }
            try #require(await catalogEventually { model.browse?.state == .complete && model.directoryEligible })
            @MainActor func list() -> CatalogListPage { CatalogListPage(model: model, onBack: {}, onSelection: { _ in }) }
            try await capture(list(), named: "a2-catalog-all")
            #expect(!model.canOfferDirectory)
            #expect(model.setDirectoryEnabled(true) == nil)
            model.setFilter(.plugins)
            #expect(model.canOfferDirectory && !model.directoryEnabled)
            try await capture(list(), named: "a3-plugins")

            let id = CatalogPackageID(kind: "plugin", name: name)
            let packagePage = CatalogPackagePage(model: model, packageID: id, onBack: {})
            packagePage.loadViewIfNeeded()
            let before = pageText(packagePage)
            #expect(before.contains(summary))
            #expect(before.contains(name))
            let packageBar = try #require(packagePage.view.subviews.first { $0 is PaperPageTopBar })
            let titles = packageBar.subviews.compactMap { ($0 as? UILabel)?.text }
            #expect(titles.contains("Sample plugin · @vendor"))
            #expect(!before.contains { $0.contains("verified first-party version") || $0.contains("Install packages") })
            try await capture(packagePage, named: "a6-other-publisher")

            model.query = "EXACT"
            let read = try #require(model.setDirectoryEnabled(true))
            await read.value
            try await capture(list(), named: "a4-plugins-directory")
            model.rememberScroll(135)
            #expect(model.select(.directory(0)))
            var wentBack = false
            let directoryPage = CatalogDirectoryPage(model: model, index: 0, onBack: { wentBack = true })
            directoryPage.loadViewIfNeeded()
            try await capture(directoryPage, named: "a8-directory-entry")
            let directory = pageText(directoryPage)
            #expect(directory.contains("Exact directory entry"))
            #expect(directory.contains(CatalogDirectoryEntry.reviewWarning))
            #expect(!directory.contains { $0.contains("Sample plugin") })
            #expect(!directory.contains { $0.contains("example.test") || $0.contains(name) || $0.contains("verified") })
            directoryPage.close?()
            #expect(wentBack)
            #expect(model.selection == .directory(0) && model.directoryEnabled)
            #expect(model.query == "EXACT" && model.scrollOffset == 135)
            #expect(model.directoryEntry(0)?.name == "Exact directory entry")
            #expect(pageText(packagePage) == before)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL, continuationURL, snapshotURL])
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
            #expect(CatalogURLStub.forbiddenRequestCount() == 0)
        }
    }

    @Test func offDuringAndAfterAReadDiscardsResultsAndLeavingTheFilterClearsSelection() async throws {
        try await withCatalogNetwork { @MainActor in
            let gate = CatalogReplyGate()
            CatalogURLStub.install([
                .init(url: browseURL, body: catalogPage(rows: [])),
                .init(url: snapshotURL, body: snapshot(), gate: gate),
                .init(url: snapshotURL, body: snapshot()),
                .init(url: snapshotURL, body: snapshot()),
            ])
            let (model, _) = makeModel(savviness: 3)
            defer { model.stop(); gate.release() }
            try #require(await catalogEventually { model.browse != nil && model.directoryEligible })
            model.setFilter(.plugins)
            let first = try #require(model.setDirectoryEnabled(true))
            try #require(await gate.waitUntilHeld())
            model.setDirectoryEnabled(false)
            #expect(model.directoryState == .off)
            #expect(first.isCancelled)
            let cancelledBeforeStart = try #require(model.setDirectoryEnabled(true))
            model.setDirectoryEnabled(false)
            #expect(cancelledBeforeStart.isCancelled)
            let second = try #require(model.setDirectoryEnabled(true))
            gate.release()
            await first.value
            await cancelledBeforeStart.value
            await second.value
            #expect(model.select(.directory(0)))
            model.setDirectoryEnabled(false)
            #expect(model.directoryEntry(0) == nil && model.selection == nil && model.directoryState == .off)

            let third = try #require(model.setDirectoryEnabled(true))
            await third.value
            #expect(model.select(.directory(0)))
            model.setFilter(.all)
            #expect(model.directoryEntry(0) == nil && model.selection == nil && model.directoryState == .off)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL, snapshotURL, snapshotURL, snapshotURL])
        }
    }

    @Test func downgradeClearsTheVisibleEntryAndFreshVisitStartsOff() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([
                .init(url: browseURL, body: catalogPage(rows: [])),
                .init(url: snapshotURL, body: snapshot()),
                .init(url: browseURL, body: catalogPage(rows: [])),
            ])
            let (model, source, profile) = makeSession(savviness: 2)
            defer { model.stop() }
            try #require(await catalogEventually { model.browse != nil && model.directoryEligible })
            model.setFilter(.plugins)
            let read = try #require(model.setDirectoryEnabled(true))
            await read.value
            #expect(model.select(.directory(0)))
            let view = CatalogDirectoryPage(model: model, index: 0, onBack: {})
            view.loadViewIfNeeded()
            #expect(!pageText(view).isEmpty)
            await source.setRead(profileReply(1))
            profile.refresh()
            try #require(await catalogEventually { !model.directoryEligible })
            #expect(model.directoryState == .off && model.selection == nil)
            #expect(pageText(view).isEmpty)
            model.stop()
            #expect(model.browse == nil && model.selection == nil)

            await source.setRead(profileReply(2))
            profile.refresh()
            let reopened = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()))
            defer { reopened.stop() }
            reopened.start()
            reopened.setFilter(.plugins)
            try #require(await catalogEventually { reopened.browse != nil && reopened.canOfferDirectory })
            #expect(reopened.directoryState == .off && reopened.selection == nil && reopened.scrollOffset == 0)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL, snapshotURL, browseURL])
        }
    }

    @Test func unreadOfflineEverydayAndPendingOnlyProfilesDoNotRequestDirectory() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([.init(url: browseURL, body: catalogPage(rows: []))])
            let source = ProfileComputer(read: profileReply(1), operations: [.userGet, .userSet],
                                         write: .loseReplyThenRead(profileReply(2)))
            let profile = UserProfileStore(computers: { [.init(id: "one", client: source)] }, permitsWrites: true)
            let model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()))
            defer { model.stop() }
            model.start()
            model.setFilter(.plugins)
            #expect(!model.canOfferDirectory && model.setDirectoryEnabled(true) == nil)
            profile.refresh()
            try #require(await catalogEventually { profile.canEdit && profile.hasRead && model.browse != nil })
            #expect(!model.canOfferDirectory && model.setDirectoryEnabled(true) == nil)

            let save = Task { await profile.save(.init(field: .computerSavviness), value: .number(2)) }
            let pending = await catalogEventually { await source.writes.count == 1 }
            #expect(pending)
            #expect(profile.value(for: .init(field: .computerSavviness)) == .number(2))
            #expect(!model.canOfferDirectory && model.setDirectoryEnabled(true) == nil)
            await source.loseReply()
            _ = await save.value
            try #require(await catalogEventually { model.canOfferDirectory })

            await source.setRead(nil)
            profile.refresh()
            try #require(await catalogEventually { profile.offline && !model.directoryEligible })
            #expect(!model.canOfferDirectory && model.setDirectoryEnabled(true) == nil)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL])
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test func refusedAndMalformedDirectoryKeepThePluginListAndRetryLocally() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([
                .init(url: browseURL, body: catalogPage(rows: [catalogRow(kind: "plugin", name: "@x/plugin")])),
                .init(url: snapshotURL, status: 404, body: Data()),
                .init(url: snapshotURL, body: catalogData(["entries": false])),
                .init(url: snapshotURL, body: snapshot()),
            ])
            let (model, _) = makeModel(savviness: 3)
            defer { model.stop() }
            try #require(await catalogEventually { model.browse != nil && model.directoryEligible })
            model.setFilter(.plugins)
            let page = CatalogListPage(model: model, onBack: {}, onSelection: { _ in })
            page.loadViewIfNeeded()
            let first = try #require(model.setDirectoryEnabled(true))
            await first.value
            for _ in 0..<2 {
                #expect(model.directoryEnabled && model.directoryState == .failed)
                #expect(model.content.packages.map(\.id.name) == ["@x/plugin"])
                #expect(pageText(page).contains("Couldn't load the open directory."))
                #expect(pageText(page).contains("Try again"))
                let retry = try #require(model.retryDirectory())
                await retry.value
            }
            #expect(model.directoryEntry(0) != nil)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL, snapshotURL, snapshotURL, snapshotURL])
        }
    }

    @Test func exitCancelsBothReadsAndOldRepliesCannotRestoreEitherState() async throws {
        try await withCatalogNetwork { @MainActor in
            let publicGate = CatalogReplyGate(), directoryGate = CatalogReplyGate()
            CatalogURLStub.install([
                .init(url: browseURL, body: catalogPage(rows: [catalogRow(kind: "plugin", name: "@x/not-returned")]), gate: publicGate),
                .init(url: snapshotURL, body: snapshot(), gate: directoryGate),
            ])
            let (model, _) = makeModel(savviness: 2)
            defer { model.stop(); publicGate.release(); directoryGate.release() }
            try #require(await publicGate.waitUntilHeld())
            try #require(await catalogEventually { model.directoryEligible })
            model.setFilter(.plugins)
            let read = try #require(model.setDirectoryEnabled(true))
            try #require(await directoryGate.waitUntilHeld())
            model.stop()
            #expect(read.isCancelled)
            publicGate.release()
            directoryGate.release()
            await read.value
            #expect(model.browse == nil && model.directoryState == .off && !model.refreshingBrowse)
            #expect(model.content.packages.isEmpty && model.selection == nil)
            #expect(CatalogURLStub.sent().map(\.url) == [browseURL, snapshotURL])
        }
    }
}

private actor ReviewProbeComputer: ManagementCatalogSource {
    private let answers: Bool
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var permitted = true
    private(set) var probes: [String] = []
    private(set) var reads: [String] = []

    init(answers: Bool) { self.answers = answers }

    func permitReview(_ value: Bool) {
        permitted = value
        events.continuation.yield(())
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        #expect(includeSessionReplacements && includeCatalogChanges)
        return events.stream
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        reads.append(method)
        guard answers, method == FedOperation.catalogInstalled.rawValue else { throw URLError(.notConnectedToInternet) }
        return Data(#"{"packages":[]}"#.utf8)
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        probes.append(method)
        return permitted || method != FedOperation.catalogReviewApplyChecked.rawValue
    }
}

private var browseURL: String { CatalogURLStub.browseURL(cursor: nil) }

private let snapshotURL = "https://catalog.cortexkit.io/v1/connectors/snapshot"

private func snapshot(plugin: String = "@vendor/not-a-package-fact") -> Data {
    catalogData(["entries": [["id": "directory-id", "status": "active", "state": "listed", "name": "Exact directory entry",
                              "category": "documents", "plugin": plugin, "publisher": ["verified": false],
                              "connect": ["platforms": ["macos"], "auth": ["method": "oauth"], "url": "https://example.test/"]]],
                 "next_cursor": "not-followed"])
}

private func profileReply(_ savviness: Int) -> Data {
    catalogData(["token": "test-\(savviness)", "unchanged": false, "user": ["computerSavviness": savviness], "expertise": []])
}

@MainActor private func makeSession(savviness: Int) -> (CatalogSessionModel, ProfileComputer, UserProfileStore) {
    let source = ProfileComputer(read: profileReply(savviness), operations: [.userGet])
    let profile = UserProfileStore(computers: { [.init(id: "one", client: source)] }, permitsWrites: false)
    profile.refresh()
    let model = CatalogSessionModel(accountID: "test", profileStore: profile, readers: .init(publicClient: CatalogURLStub.client()))
    model.start()
    return (model, source, profile)
}

@MainActor private func makeModel(savviness: Int) -> (CatalogSessionModel, UserProfileStore) {
    let (model, _, profile) = makeSession(savviness: savviness)
    return (model, profile)
}

@MainActor private func catalogEventually(_ ready: @MainActor () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await ready() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor private func pageText(_ page: MenuScrollPage) -> [String] {
    func labels(_ view: UIView) -> [String] {
        [(view as? UILabel)?.text ?? view.accessibilityLabel].compactMap { $0 } + view.subviews.flatMap { labels($0) }
    }
    return page.render(width: 350, category: .large).flatMap { labels($0.make()) }
}

@MainActor private func capture(_ page: MenuScrollPage, named name: String) async throws {
    guard let folder = try TestRenders.folder("phone") else { return }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    try await AppearanceProbe.withWindow(in: scene, style: .light, category: .large, make: { page }) { window, _ in
        let capture = try UIKitComparison.capture(window)
        try capture.png.write(to: folder.appendingPathComponent(name + ".png"))
        // Finish the list's disappearance while the capture still owns the
        // window. Its last scroll callback must precede the next navigation.
        let parent = try #require(page.parent)
        page.willMove(toParent: nil)
        page.view.removeFromSuperview()
        page.removeFromParent()
        try #require(!parent.children.contains(page))
    }
}
