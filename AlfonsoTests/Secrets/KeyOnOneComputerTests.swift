import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Keeping a saved key on one computer, on the real page of that computer.
@MainActor
@Suite struct KeyOnOneComputerTests {
    private typealias Rows = OneComputerRows
    private static let studioPlace = SignInsComputer(key: String(repeating: "aa", count: 32), name: "Studio")
    private static let laptopPlace = SignInsComputer(key: String(repeating: "bb", count: 32), name: "Laptop")
    private static let id = "apikey:tides:work"

    private let studio = OneComputerVault(key: studioPlace.key, member: "1")
    private let laptop = OneComputerVault(key: laptopPlace.key, member: "2")
    private let kept = KeptOnOneComputer()

    private func model(_ place: SignInsComputer, _ vault: OneComputerVault) -> SignInsModel {
        SignInsModel(computer: place, paired: [Self.studioPlace, Self.laptopPlace], client: vault, kept: kept)
    }

    private func page(_ model: SignInsModel) -> SignInPage {
        SignInPage(model: model, rowID: Self.id, openAccess: { _ in }, openComputer: { _ in }, close: {})
    }

    private func press(_ title: String, on model: SignInsModel, _ vault: OneComputerVault, requests: Int) async throws {
        try DrawnPage.press(title, on: page(model))
        try await readTestProgress { await vault.changes.count == requests && model.sending == nil }
    }

    private func request(_ incarnation: String, only: Bool, items: [(String, Int)]? = nil) -> OneComputerRequest {
        var body: [String: Any] = ["credential_id": Self.id, "incarnation": incarnation, "this_computer_only": only]
        if let items { body["items"] = items.map { ["item_id": $0.0, "version": $0.1] as [String: Any] } }
        return OneComputerRequest(body)
    }

    @Test func aKeyIsKeptAndSharedOnThePagesOwnComputer() async throws {
        try await studio.setRows([Rows.key(Self.id, incarnation: "studio-1", items: [("item", 4)])])
        try await laptop.setRows([Rows.key(Self.id, incarnation: "laptop-1", items: [("item", 4)])])
        let model = model(Self.studioPlace, studio)
        await model.load()
        let page = page(model)
        #expect(DrawnPage.titles(page).suffix(3) == ["Sign out", "Keep only on Studio", "Delete Tides…"])

        await studio.answer(Rows.kept, then: try Rows.data([Rows.key(Self.id, incarnation: "studio-1", only: true)]))
        try await press("Keep only on Studio", on: model, studio, requests: 1)
        #expect(DrawnPage.titles(page).suffix(2) == ["Share with all your computers", "Delete Tides…"])
        #expect(DrawnPage.texts(page).contains("Only on Studio"))
        await studio.answer(Rows.shared)
        try await press("Share with all your computers", on: model, studio, requests: 2)

        #expect(await studio.calls(.manageSetThisComputerOnly)
            == [request("studio-1", only: true, items: [("item", 4)]), request("studio-1", only: false)])
        #expect(await laptop.sent.isEmpty, "a request went to another computer than the page's")
    }

    @Test func aKeyWithoutSyncIsKeptWithoutItems() async throws {
        try await studio.setRows([Rows.key(Self.id, incarnation: "one")])
        let model = model(Self.studioPlace, studio)
        await model.load()
        await studio.answer(Rows.kept)
        try await press("Keep only on Studio", on: model, studio, requests: 1)
        #expect(await studio.calls(.manageSetThisComputerOnly) == [request("one", only: true)])
    }

    @Test(arguments: ["not listed", "not known", "browser", "copy", "conflict", "unreadable", "unknown state"])
    func nothingIsOfferedWhereItMustNotBe(_ reason: String) async throws {
        var more: [String: Any] = [:]
        switch reason {
        case "browser": more["kind"] = "account"
        case "copy": more["home_computer"] = SecretHomesMember.id("2")
        case "conflict": more["sync_conflict"] = Rows.sync([("item", 1), ("other", 1)]).merging(["candidates": [
            ["item_id": "item", "version": 1], ["item_id": "other", "version": 1],
        ]]) { $1 }
        case "unreadable": more["status"] = ["state": "damaged"]
        case "unknown state": more["status"] = ["state": "resting"]
        default: break
        }
        await studio.lists(reason == "not listed" ? false : reason == "not known" ? nil : true)
        for only in [false, true] {
            try await studio.setRows([Rows.key(Self.id, incarnation: "one", items: [("item", 1)], only: only, more)])
            let model = model(Self.studioPlace, studio)
            await model.load()
            #expect(model.row(Self.id) != nil, "\(reason)")
            let titles = DrawnPage.titles(page(model))
            #expect(!titles.contains { $0.hasPrefix("Keep") || $0.hasPrefix("Share") }, "\(reason), kept: \(only)")
            #expect(titles.contains("Delete Tides…") == (reason != "copy"))
        }
    }

    @Test(arguments: [true, false]) func aLostAnswerIsSettledByTheListBeforeTheSameRequestGoesAgain(wasMade: Bool) async throws {
        try await studio.setRows([Rows.key(Self.id, incarnation: "one", items: [("item", 1)])])
        let model = model(Self.studioPlace, studio)
        await model.load()
        await studio.loseAnswers(true)
        try await press("Keep only on Studio", on: model, studio, requests: 1)
        #expect(model.note?.line == "Couldn’t confirm the change.")
        let keptRows = try Rows.data([Rows.key(Self.id, incarnation: "one", only: true)])
        // The vault made the change only now, so the page still shows the old row.
        if wasMade { await studio.setRows(keptRows) }
        await studio.loseAnswers(false)
        await studio.answer(Rows.kept, then: keptRows)
        try DrawnPage.press("Keep only on Studio", on: page(model))
        try await readTestProgress { model.sending == nil && model.note == nil && model.row(Self.id)?.isKeptOnOneComputer == true }

        let requests = await studio.calls(.manageSetThisComputerOnly)
        #expect(requests.count == (wasMade ? 1 : 2), "the person was asked again although the list already had the answer")
        #expect(Set(requests).count == 1)
        let methods = await studio.sent.map(\.method)
        #expect(methods == (wasMade
            ? ["connectors.list", "manage.set_this_computer_only", "connectors.list", "connectors.list"]
            : ["connectors.list", "manage.set_this_computer_only", "connectors.list", "connectors.list",
               "manage.set_this_computer_only", "connectors.list"]))
    }

    @Test func aRefusalSaysItsSentenceUnderTheActions() async throws {
        try await studio.setRows([Rows.key(Self.id, incarnation: "one", only: true)])
        let model = model(Self.studioPlace, studio)
        await model.load()
        await studio.answer(try OneComputerSamples.body(.manageSetThisComputerOnly, "sync_not_ready"))
        try await press("Share with all your computers", on: model, studio, requests: 1)
        #expect(DrawnPage.texts(page(model)).contains("Sharing between your computers is off on Studio, so this stays there."))
        #expect(await studio.calls(.connectorsList).count == 2, "the list wasn't read again")
    }

    /// Studio keeps the key alone now, and Laptop's vault hasn't heard of it.
    @Test func anOldCopyOffersNeitherKeepingNorDeletingUntilItsRowChanges() async throws {
        try await studio.setRows([Rows.key(Self.id, incarnation: "studio-1", items: [("item", 1)])])
        try await laptop.setRows([Rows.key(Self.id, incarnation: "laptop-1", items: [("item", 1)])])
        let studioModel = model(Self.studioPlace, studio)
        await studioModel.load()
        await studio.answer(Rows.kept, then: try Rows.data([Rows.key(Self.id, incarnation: "studio-1", only: true)]))
        try await press("Keep only on Studio", on: studioModel, studio, requests: 1)

        let laptopModel = model(Self.laptopPlace, laptop)
        await laptopModel.load()
        #expect(DrawnPage.titles(page(laptopModel)).contains("Sign out"))
        #expect(!DrawnPage.titles(page(laptopModel)).contains { $0.hasPrefix("Keep") || $0.hasPrefix("Delete") })
        let row = try #require(laptopModel.row(Self.id))
        await laptopModel.perform(row.remove, rowID: row.id, place: .actions, reviewed: row)
        #expect(await laptop.changes.isEmpty)

        try await laptop.setRows([Rows.key(Self.id, incarnation: "laptop-2", items: [("other", 1)])])
        await laptopModel.load()
        #expect(DrawnPage.titles(page(laptopModel)).suffix(2) == ["Keep only on Laptop", "Delete Tides…"])
    }
}

/// What is remembered of a change until the other computers have heard of it.
@MainActor
@Suite struct KeptOnOneComputerTests {
    private typealias Copy = KeptOnOneComputer.Copy
    private let item = KeptOnOneComputer.Item.secret("atlas-api")
    private let version = [SignInVersion(itemID: "item", version: 1)]

    @Test func onlyAnUnchangedCopyIsHeldBack() {
        let kept = KeptOnOneComputer()
        let old = Copy(incarnation: "one", versions: version)
        #expect(!kept.isOldCopy(item, on: "laptop", copy: old))
        kept.kept(item, on: "studio", versions: version)
        #expect(kept.isOldCopy(item, on: "laptop", copy: old))
        #expect(!kept.isOldCopy(item, on: "studio", copy: old), "the computer that keeps it holds the real one")
        kept.read(item, on: "laptop", copy: old)
        #expect(kept.isOldCopy(item, on: "laptop", copy: old))
        #expect(!kept.isOldCopy(item, on: "laptop", copy: Copy(incarnation: "two", versions: version)))
        kept.read(item, on: "laptop", copy: nil)
        #expect(!kept.isOldCopy(item, on: "laptop", copy: old), "it was gone from the list in between")
    }

    @Test func nothingIsHeldBackWithoutCopiesOrOnceItIsShared() {
        let kept = KeptOnOneComputer()
        let copy = Copy(incarnation: "one", versions: version)
        kept.kept(item, on: "studio", versions: nil)
        #expect(!kept.isOldCopy(item, on: "laptop", copy: copy))
        kept.kept(item, on: "studio", versions: version)
        #expect(!kept.isOldCopy(item, on: "laptop", copy: Copy(incarnation: "one", versions: [SignInVersion(itemID: "other", version: 1)])))
        kept.shared(item)
        #expect(!kept.isOldCopy(item, on: "laptop", copy: copy))
    }
}
