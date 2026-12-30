import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reasons on the pages of permissions, from the recorded answers of Approvals (`causes-cingulate-v1`).
@MainActor @Suite(.serialized)
struct PermissionTroubleTests {
    private static let folder = "causes-cingulate-v1"

    /// The recordings are about a made-up module, for which there are no words. `known` puts a real one in its place.
    private static func recorded(_ file: String, known: Bool = false) throws -> Any {
        let data = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent("\(folder)/\(file).json"))
        let text = String(decoding: data, as: UTF8.self)
        return try JSONSerialization.jsonObject(with: Data((known ? text.replacingOccurrences(of: "example-module", with: "cerebellum") : text).utf8))
    }

    @Test func aRecordedUnreadableModuleIsDrawnAtBothTextSizes() async throws {
        let sample = try #require(Self.recorded("module-list-unread", known: true) as? [String: Any])
        let reply = try #require((sample["reply"] as? [String: Any])?["result"])
        let body = try JSONSerialization.data(withJSONObject: reply)
        let input = await PermissionsDesignFixture.recorded(body, now: .now,
            computer: .init(id: "studio", name: "Linden Studio Where the Research Archive Is Kept"))
        let notes = try #require(input.driver.page()?.notes)
        let says = PermissionSays(now: input.hands.now)
        let why = "Your saved permissions can’t be read, so your Fonsos ask again for what you had allowed."
        #expect(notes.flatMap { TroubleNote.of($0.reasons) }.map(\.reasonSaid) == [why])
        let sentences = notes.flatMap { [$0.title, $0.text].compactMap { $0 }.map { says($0).text } } + [why]
        try #require(!sentences.isEmpty)
        #expect(sentences.contains { $0.contains("Linden Studio") })
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            try await TroubleDrawing.check("permissions-module", size, shows: sentences) {
                PermissionsScreen(driver: input.driver, fleet: input.fleet, sceneState: .foregroundInactive)
            }
        }
    }

    /// The note about the computer is the same with and without a reason, and the reason stands below it.
    @Test(arguments: ["database_damaged", "database_in_use", "database_newer", "disk_full"])
    func aRefusedListSaysWhy(_ file: String) async throws {
        let refusal = try #require(Self.recorded(file) as? [String: Any])
        let code = try #require(refusal["code"] as? String), detail = try CausesBesideTestsHelpers.data(#require(refusal["detail"]))
        func notes(_ end: PermissionRules.ReadEnd) async throws -> [PermissionRules.Heading] {
            let driver = PermissionDriver(computers: [.init(id: "studio", name: "Studio")], hands: PretendPermissions(["studio": end]))
            await driver.readForTest()
            return try #require(driver.page()?.notes)
        }
        let now = try await notes(.refused(code: code, detail: detail)), before = try await notes(.refused(code: code))
        #expect(!now.isEmpty && now.map(\.title) == before.map(\.title) && now.map(\.text) == before.map(\.text))
        #expect(before.allSatisfy { $0.reasons.isEmpty })
        #expect(now.flatMap { TroubleNote.of($0.reasons) }.map(\.reasonSaid)
            == ["Nothing can be approved on Studio at the moment. Your permissions stay as they are."])
    }

    @Test func aReasonWithoutWordsHereAddsNothing() {
        #expect(TroubleNote.of(#"[{"code":"moon_too_close","group":"other","module":"cingulate"}]"#, module: "cingulate", on: "Studio", changes: false) == nil)
        #expect(TroubleNote.of("no list", module: "cingulate", on: "Studio", changes: false) == nil)
    }

    @Test func thePluginRevokeReaderKeepsRecordedCausesBesideItsOutcome() throws {
        let cases = try #require(Self.recorded("module-removals", known: true) as? [[String: Any]])
        try #require(cases.count > 3)
        for sample in cases {
            let reply = try #require(sample["reply"])
            let body = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(reply), method: FedOperation.permissionsRevoke.rawValue)
            let before = try FedManagementClient.decodeReply(body: CausesBesideTestsHelpers.data(CausesBesideTestsHelpers.withoutCauses(reply)),
                                                           method: FedOperation.permissionsRevoke.rawValue)
            let originalOutcome = try PermissionsReplyParser.revokeOutcome(from: before)
            #expect(try PermissionsReplyParser.revokeOutcome(from: body) == originalOutcome)
            #expect(PermissionsReplyParser.revokeCauses(from: body) != nil)
            #expect(PermissionsReplyParser.revokeCauses(from: before) == nil)
        }
    }

}
