import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum SpendingMediaCardTestsHelpers {
    enum Sample: String, CaseIterable, Sendable {
        case defaultAsk = "default-ask"
        case ruleAsk = "rule-ask"
        case allowance = "allowance-exhausted"
        case limitOnly = "ordinary-limit-only"
        case scopedLimit = "scoped-limit"

        var fixedPrice: Bool { self == .limitOnly || self == .scopedLimit }
        var recordedCheck: Bool { self == .allowance || self == .limitOnly || self == .scopedLimit }
    }

    static let set = "consent-requester-astrocyte-media-v1.3"

    static let directory = TestFolders.fixtures
        .appendingPathComponent("\(set)")

    /// The route whose recordings the phone replays.
    static let route = "phone"

    nonisolated static let filedAt = Date(timeIntervalSince1970: 10)

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("\(name).json"))
    }

    static func bytes(_ sample: Sample, _ name: String) throws -> Data {
        try bytes("\(sample.rawValue)-\(route)-\(name)")
    }

    /// The served card object inside a get reply, to change one field of.
    static func served(_ sample: Sample) throws -> [String: Any] {
        let reply = try #require(JSONSerialization.jsonObject(with: bytes(sample, "get-reply")) as? [String: Any])
        return try #require(reply["result"] as? [String: Any])
    }

    /// A list reply holding `card`, under a revision no other reply in the
    /// run shares, so the store reads it as new.
    static func listReply(_ card: [String: Any]) throws -> Data {
        revision += 1
        return try JSONSerialization.data(withJSONObject: ["result": ["records": [card], "revision": "pending-v1:\(revision):test"]])
    }

    static var revision = 100

    static func names() -> BudgetNames {
        let names = BudgetNames()
        names.agents["example-agent"] = .init(name: "CMO", creature: UIImage(systemName: "person.circle"))
        names.staffedProjects["example-project"] = .init(name: "spring-launch")
        return names
    }

    static func pending(_ body: Data, client: SpendingMediaConsentClient,
                        store: ElicitationStore) async throws -> ElicitationRecord {
        await client.enqueue(.consentListPending, body)
        try #require(await store.refresh())
        #expect(store.unreadable.isEmpty)
        try #require(store.pending.count == 1)
        return try #require(store.pending.first)
    }

    /// A recorded card made unreadable by served warnings the media card
    /// wouldn't draw, under its own id: with its exact decline, or with the
    /// decline under another id, so nothing can be answered here.
    static func damaged(_ sample: Sample, id: String, deny: Bool) throws -> [String: Any] {
        var card = try served(sample)
        card["warnings"] = ["This provider keeps uploads for 30 days."]
        card["elicitationId"] = id
        if !deny {
            card["options"] = [["id": "allow_once", "effect": "grant", "label": "Allow once"],
                               ["id": "no", "effect": "decline", "label": "Don't allow"]]
        }
        return card
    }
}
