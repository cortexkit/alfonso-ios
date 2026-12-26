import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// The account's held-merge list as the account service really sends it,
/// recorded in its own repository (cortexkit-cloud) at
/// `test-vectors/device-approval-server/merge-list-replies.json` and copied
/// here byte for byte, pinned by digest. The phone reads the list through the
/// production path — the fake service, the library's closed decoder, the
/// center and the model — so these tests fail if the service's shape drifts.
///
/// When the account isn't enforcing approvals the service answers 200 with an
/// empty list, so "no card" falls out of the empty list with no special code.
private enum MergeListCorpus {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/device-approval-merge-list-v1/merge-list-replies.json")

    struct CaseReply {
        var route: String
        var name: String
        var status: Int
        var body: Data
    }

    static func replies() throws -> [CaseReply] {
        let data = try Data(contentsOf: file)
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        return try array.map { entry in
            CaseReply(
                route: try #require(entry["route"] as? String),
                name: try #require(entry["case"] as? String),
                status: try #require(entry["status"] as? Int),
                body: Data(try #require(entry["reply_bytes"] as? String).utf8))
        }
    }

    static func reply(named name: String) throws -> CaseReply {
        let matches = try replies().filter { $0.route == "/v1/device/merges" && $0.name == name }
        return try #require(matches.first, "no /v1/device/merges reply named \(name)")
    }
}

@MainActor
struct DeviceApprovalMergeListTests {
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func theSamplesMatchThePinnedDigest() throws {
        #expect(Self.sha256(try Data(contentsOf: MergeListCorpus.file))
            == "120b91e7a156c88109d8d056c855626d6b0dc549487b5394b9418ffc345392d1")
    }

    /// Refreshes the model with the named device-route case queued on the
    /// fake service. Returns whether the center read every list.
    private func refresh(
        _ name: String, model: DeviceApprovalModel = DeviceApprovalModel(),
        service: FakeDeviceApprovalService = FakeDeviceApprovalService()
    ) async throws -> Bool {
        let reply = try MergeListCorpus.reply(named: name)
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        await service.reply(
            "GET", "/v1/device/merges",
            .json(String(decoding: reply.body, as: UTF8.self), status: reply.status))
        let center = DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(), model: model)
        return await center.refresh()
    }

    /// The two-item list draws two cards: the pending merge offers Stop
    /// linking, and the closing one says the accounts were linked.
    @Test func theTwoItemListDrawsTwoCards() async throws {
        let model = DeviceApprovalModel()
        #expect(try await refresh("two-item", model: model))
        #expect(model.merges.map(\.id) == ["01ARZ3NDEKTSV4RRFFQ69G5FAY", "01ARZ3NDEKTSV4RRFFQ69G5FAX"])
        let pending = try #require(model.merges.last)
        #expect(pending.actions == [.vetoMerge])
        let presentation = DeviceApprovalCardPresentation.make(
            .merge(pending), keyStatus: .ready(phoneKeyID: "01ARZ3NDEKTSV4RRFFQ69G5FAW"),
            clock: DeviceApprovalClock(now: Date()))
        #expect(presentation.title == "Two accounts are being linked")
        #expect(presentation.actions.map(\.title) == ["Stop linking"])
        let closing = try #require(model.merges.first)
        #expect(closing.actions.isEmpty)
        let closingPresentation = DeviceApprovalCardPresentation.make(
            .merge(closing), keyStatus: .ready(phoneKeyID: "01ARZ3NDEKTSV4RRFFQ69G5FAW"),
            clock: DeviceApprovalClock(now: Date()))
        #expect(closingPresentation.resolved == "The accounts were linked.")
    }

    @Test func theEmptyListDrawsNone() async throws {
        let model = DeviceApprovalModel()
        #expect(try await refresh("empty", model: model))
        #expect(model.merges.isEmpty)
    }

    @Test func theNotEnforcedListDrawsNone() async throws {
        let model = DeviceApprovalModel()
        #expect(try await refresh("non-enforced", model: model))
        #expect(model.merges.isEmpty)
    }

    /// A failed read keeps the last successful cards and reports the refresh
    /// as incomplete, so the next refresh tries again.
    @Test func aFailedReadKeepsTheLastCards() async throws {
        let model = DeviceApprovalModel()
        let service = FakeDeviceApprovalService()
        #expect(try await refresh("two-item", model: model, service: service))
        #expect(model.merges.count == 2)

        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [], "cursor": NSNull()])
        await service.reply("GET", "/v1/device/merges", .failure(.notSent))
        let center = DeviceApprovalHarness.center(
            service: service, signer: try SoftwareDeviceApprovalSigner.vectors(), model: model)
        #expect(await center.refresh() == false)
        #expect(model.merges.map(\.id) == ["01ARZ3NDEKTSV4RRFFQ69G5FAY", "01ARZ3NDEKTSV4RRFFQ69G5FAX"])
        #expect(await service.requests(to: "/v1/device/merges").count == 2)
    }
}
