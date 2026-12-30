import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct CatalogDirectorySessionTests {
    @Test func turningOffDuringAReadDiscardsTheOldAnswerAndTurningOnAgainRefetches() async throws {
        try await withCatalogNetwork { @MainActor in
            let gate = CatalogReplyGate()
            defer { gate.release() }
            CatalogURLStub.install([
                .init(url: snapshotURL, body: catalogData(["entries": []]), gate: gate),
                .init(url: snapshotURL, body: snapshot()),
                .init(url: snapshotURL, body: snapshot()),
            ])
            let (directory, profile, _) = makeDirectory(savviness: 3)
            profile.refresh()
            try await readTestProgress { directory.canOffer }
            directory.turn(true)
            try #require(await gate.waitUntilHeld())
            directory.turn(false)
            #expect(directory.state == .off && directory.entry(0) == nil)
            directory.turn(true)
            gate.release()
            try await readTestProgress { directory.entry(0)?.name == "Exact directory entry" }
            directory.turn(false)
            #expect(directory.entry(0) == nil && directory.state == .off)
            directory.turn(true)
            try await readTestProgress { directory.entry(0) != nil }
            #expect(CatalogURLStub.sent().map(\.url) == [snapshotURL, snapshotURL, snapshotURL])
        }
    }

    @Test func downgradeWithdrawsTheEntryAndAFreshVisitStartsOff() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([.init(url: snapshotURL, body: snapshot())])
            let (directory, profile, source) = makeDirectory(savviness: 2)
            profile.refresh()
            try await readTestProgress { directory.canOffer }
            directory.turn(true)
            try await readTestProgress { directory.entry(0) != nil }
            await source.setRead(profileReply(1))
            profile.refresh()
            try await readTestProgress { !directory.canOffer && directory.state == .off }
            #expect(directory.entry(0) == nil)
            await source.setRead(profileReply(2))
            profile.refresh()
            let fresh = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)
            try await readTestProgress { fresh.canOffer }
            #expect(fresh.state == .off && fresh.entry(0) == nil)
            #expect(CatalogURLStub.sent().map(\.url) == [snapshotURL])
        }
    }

    @Test func unreadOfflineEverydayAndPendingOnlyProfilesDoNotRequestDirectory() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([])
            let source = ProfileComputer(read: profileReply(1), operations: [.userGet, .userSet],
                                         write: .loseReplyThenRead(profileReply(2)))
            let profile = UserProfileStore(computers: { [.init(id: "one", client: source)] }, permitsWrites: true)
            let directory = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)
            directory.turn(true)
            #expect(!directory.canOffer && directory.state == .off)
            profile.refresh()
            try await readTestProgress { profile.canEdit && profile.hasRead }
            directory.turn(true)
            #expect(!directory.canOffer && directory.state == .off)

            let save = Task { await profile.save(.init(field: .computerSavviness), value: .number(2)) }
            try await readTestProgress { await source.writes.count == 1 }
            #expect(profile.value(for: .init(field: .computerSavviness)) == .number(2))
            directory.turn(true)
            #expect(!directory.canOffer && directory.state == .off)
            await source.loseReply()
            _ = await save.value
            try await readTestProgress { directory.canOffer }

            await source.setRead(nil)
            profile.refresh()
            try await readTestProgress { profile.offline && !directory.canOffer }
            directory.turn(true)
            #expect(directory.state == .off)
            #expect(CatalogURLStub.sent().isEmpty)
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test func refusedAndMalformedDirectoryKeepThePluginListAndRetryLocally() async throws {
        try await withCatalogNetwork { @MainActor in
            CatalogURLStub.install([
                .init(url: snapshotURL, status: 404, body: Data()),
                .init(url: snapshotURL, body: catalogData(["entries": false])),
                .init(url: snapshotURL, body: snapshot()),
            ])
            let (directory, profile, _) = makeDirectory(savviness: 3)
            profile.refresh()
            let package = CatalogRules.PackageKey(kind: "plugin", name: "@x/plugin")
            let listing = PretendCatalog.listing(package, title: "Sample plugin")
            let hands = try PretendCatalog(fetch: { _ in .answer(status: 200, body: listing) }, read: { _, _ in .noAnswer })
            let driver = hands.driver(computers: [])
            defer { driver.stop() }
            driver.appears()
            driver.look(filter: .plugins, search: "Sample")
            try await readTestProgress { directory.canOffer && driver.list?.rows.contains { $0.key == package } == true }
            let page = CatalogListPage(driver: driver, directory: directory, onBack: {})
            page.loadViewIfNeeded()
            directory.turn(true)
            for _ in 0..<2 {
                try await readTestProgress { directory.state == .failed }
                #expect(directory.isOn && driver.list?.rows.map(\.key) == [package])
                #expect(pageText(page).contains("Couldn't load the open directory."))
                #expect(pageText(page).contains("Try again"))
                directory.retry()
            }
            try await readTestProgress { directory.entry(0) != nil }
            #expect(CatalogURLStub.sent().map(\.url) == [snapshotURL, snapshotURL, snapshotURL])
        }
    }

    private func makeDirectory(savviness: Int) -> (CatalogDirectoryModel, UserProfileStore, ProfileComputer) {
        let source = ProfileComputer(read: profileReply(savviness), operations: [.userGet])
        let profile = UserProfileStore(computers: { [.init(id: "one", client: source)] }, permitsWrites: false)
        let directory = CatalogDirectoryModel(reader: .init(client: CatalogURLStub.client()), profile: profile)
        return (directory, profile, source)
    }

    private func pageText(_ page: MenuScrollPage) -> [String] {
        func labels(_ view: UIView) -> [String] {
            [(view as? UILabel)?.text ?? view.accessibilityLabel].compactMap { $0 } + view.subviews.flatMap { labels($0) }
        }
        return page.render(width: 350, category: .large).flatMap { labels($0.make()) }
    }
}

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
