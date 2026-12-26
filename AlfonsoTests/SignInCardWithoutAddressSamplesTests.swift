import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What Approvals recorded for a card whose button opens a Google or Slack
/// sign-in again. Such a sign-in names no address, because the vault knows it.
/// `SignInCardTests` covers the page itself with the older recording.
@MainActor @Suite(.serialized)
struct SignInCardWithoutAddressSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "consent-sign-in-v2",
                                         manifest: "db4a45cf58c668241092ab99304a3e6f3e333e5144102eb478bb131263425cbd")
    private static let place = "Sign in on studio"
    nonisolated private static let modify = "https://www.googleapis.com/auth/gmail.modify"

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    private static func texts(of card: ElicitationRecord, in store: ElicitationStore) -> [String] {
        let view = ElicitationCardView(store: store, record: card, factsExpanded: true, computerNames: ["studio"])
        view.refreshContent()
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: view)
    }

    @Test(arguments: [("filed", "google-workspace", "oauth:google-workspace", modify, "Gmail needs more access"),
                      ("slack-labelled", "slack", "oauth:slack:acme", "chat:write", "Slack needs more access")])
    func theCardSaysWhereTheButtonIs(file: String, provider: String, id: String, scope: String, title: String) async throws {
        let card = try Samples.card(watch: Self.samples.object(file, ["watch_item"]))
        for app in ["phone", "paired_desktop", "local_desktop"] {
            #expect(try Samples.card(get: Self.samples.object(file, ["apps", app, "get", "reply"])) == card, "\(app)")
            #expect(try Samples.cards(list: Self.samples.object(file, ["apps", app, "list", "reply"])) == [card], "\(app)")
        }
        #expect(card.signIn == .init(label: "Add permission…", provider: provider, id: id, resource: nil, scopes: [scope]))

        let list = try Samples.bytes(Self.samples.object(file, ["apps", "phone", "list", "reply"]))
        let store = ElicitationStore(clients: [ServedCardComputer(list: list)])
        await store.refresh()
        #expect(store.pending == [card])
        let texts = Self.texts(of: card, in: store)
        for text in [title, card.prompt, Self.place, ElicitationCardPresentation.signInButtonNote, "Not now", "Don't ask again"] {
            #expect(texts.contains(text), "missing \(text)")
        }
        // The provider, the id and the scopes are for the computer only.
        #expect(!texts.contains { $0.contains(id) || $0.contains(provider) || $0.contains("googleapis") })
    }

    @Test func anotherMissingPermissionChangesTheCardInPlace() async throws {
        let before = try Self.samples.object("change-in-place", ["phone_get_before", "reply"])
        let first = try Samples.card(get: before)
        let computer = ServedCardComputer(list: try Samples.bytes(Self.samples.object("filed", ["apps", "phone", "list", "reply"])))
        let store = ElicitationStore(clients: [computer])
        await store.refresh()
        #expect(store.pending == [first])

        let after = try Samples.card(watch: Self.samples.object("change-in-place", ["watch_item"]))
        #expect(try Samples.card(get: Self.samples.object("change-in-place", ["apps_after", "phone", "get", "reply"])) == after)
        await computer.serve(list: try Samples.bytes(Self.samples.object("change-in-place", ["apps_after", "phone", "list", "reply"])))
        await store.refresh()
        #expect(store.pending == [after] && after.id == first.id && !after.hasSameTerms(as: first))
        #expect(after.signIn?.scopes == [Self.modify, "https://www.googleapis.com/auth/gmail.labels"])
        #expect(Self.texts(of: after, in: store).contains("gmail.modify, gmail.labels"))
    }

    @Test func theCardEndsWhenThePermissionIsThere() async throws {
        let computer = ServedCardComputer(list: try Samples.bytes(Self.samples.object("filed", ["apps", "phone", "list", "reply"])))
        let store = ElicitationStore(clients: [computer])
        await store.refresh()
        let open = try #require(store.pending.first)
        let get = try Self.samples.object("closed-access-added", ["apps_get", "phone", "reply"])
        #expect(try Samples.card(watch: Self.samples.object("closed-access-added", ["watch_item"])) == Samples.card(get: get))
        await computer.serve(card: try Samples.bytes(get))
        let ended = try #require(await store.loadRecord(id: open.id))
        #expect(store.pending.isEmpty)
        let texts = Self.texts(of: ended, in: store)
        #expect(texts.contains("Access added") && !texts.contains(Self.place) && !texts.contains("Not now"))
    }
}
