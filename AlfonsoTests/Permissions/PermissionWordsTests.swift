import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct PermissionWordsTests {
    private func sample() throws -> [String: Any] {
        let url = SignedSample.fixtures.appendingPathComponent("permission-words-v1/list.json")
        let reply = try BatchFixtures.object(Data(contentsOf: url))
        let rows = try #require((reply["result"] as? [String: Any])?["grants"] as? [[String: Any]])
        return try #require(rows.first { $0["id"] as? String == "plxr_sample_0" })
    }

    private func show(_ grant: PermissionGrant, on name: String = "Studio", languages: [String]) -> PermissionRowPresentation {
        let client = ConfigConsentClient(computerID: "source-id")
        let model = PermissionsFleetViewModel(computers: [.init(id: "source-id", name: name, client: client)],
                                              resolveAgentNames: { _ in [:] }, machineIDs: { [:] })
        let row = LocatedPermissionGrant(computerID: "source-id", computerName: "Old served name", grant: grant)
        return model.rowPresentation(row, now: .distantPast, namesHolder: true, languages: languages)
    }

    @Test func aPermissionRowSpeaksTurkish() throws {
        let grant = try #require(try PermissionsReplyParser.grant(sample(), in: "plexus"))
        let row = show(grant, languages: ["tr-TR"])
        #expect(row.details.contains { $0.contains("size sormadan") })
        #expect(!row.details.contains(grant.scopeLabel))
        #expect(row.detailLanguages.values.contains("tr"))
    }

    @Test func searchUsesWhatTheTurkishRowShows() throws {
        let grant = try #require(try PermissionsReplyParser.grant(sample(), in: "plexus"))
        let row = show(grant, languages: ["tr"])
        #expect(row.matches(PermissionSearch("sormadan")))
        #expect(!row.matches(PermissionSearch("without asking")))
    }

    @Test func anUnreadablePhraseKeepsTheWholeRowAsServed() throws {
        var served = try sample()
        var words = try #require(served["words"] as? [String: Any])
        words["subject_label"] = ["code": "from-a-newer-computer"]
        served["words"] = words
        let grant = try #require(PermissionsReplyParser.grant(served, in: "plexus"))
        let row = show(grant, languages: ["tr"])
        #expect(row.subject == grant.subjectLabel)
        #expect(row.details.contains(grant.scopeLabel))
        #expect(row.detailLanguages.values.contains("en"))
    }

    @Test func anEnglishCachedRowUsesTheCurrentComputerName() throws {
        let served: [String: Any] = [
            "id": "rooms", "module": "prefrontal", "holder": ["kind": "operator"],
            "scope": "chats", "granted_at_ms": 1,
            "subject_label": "Chats", "scope_label": "Messages in shared rooms don’t leave this computer.",
            "words": ["subject_label": "as_written", "scope_label": ["code": "rooms_stuck"]],
        ]
        let grant = try #require(PermissionsReplyParser.grant(served, in: "prefrontal"))
        let cached = try JSONDecoder().decode(PermissionGrant.self, from: JSONEncoder().encode(grant))
        let row = show(cached, on: "Workshop", languages: ["en"])
        #expect(row.details.contains("Messages in shared rooms don’t leave Workshop."))
        #expect(cached.scopeLabel == "Messages in shared rooms don’t leave this computer.")
    }
}
