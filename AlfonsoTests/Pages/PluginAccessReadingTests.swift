import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What a computer prepares for a plugin that is turned on for a Fonso, through the library's Swift side. The samples are Service
/// Connections' own. They lie beside the library's tests until Service Connections publishes them under a fixed tag.
struct PluginAccessReadingTests {
    private static let fonso = "agent_0000000000000001"
    private static let notes = "@example/plugin-notes"

    /// The bytes of the recorded reply, without the test's own frame around them.
    private func reply(_ file: String) throws -> Data {
        let folder = SignedSample.fixtures.appendingPathComponent("../../Packages/SignedKit/bridge/fixtures/shared-permissions-writing-v1")
        let recorded = try BatchFixtures.object(Data(contentsOf: folder.standardizedFileURL.appendingPathComponent("\(file).json")))
        let result = try #require((recorded["reply"] as? [String: Any])?["result"])
        return try JSONSerialization.data(withJSONObject: result)
    }

    private func read(_ prepared: [PluginAccess.Prepared], for fonso: String = fonso) throws -> PluginAccess {
        try PluginAccess(prepared, for: fonso, place: .init(
            thisComputer: "0000000000000000000000000000000a", fonsos: .known([.init(agentID: Self.fonso, name: "Ada")])))
    }

    @Test func eachReplyIsReadForItsOwnPlugin() throws {
        let shared = try reply("switch-prepare"), onlyHere = try reply("switch-prepare-only-this-computer")
        let access = try read([
            .init(package: "@example/plugin-old", reply: onlyHere), .init(package: "@example/plugin-cut", reply: Data()),
            .init(package: Self.notes, reply: shared), .init(package: "@example/plugin-mail", reply: shared),
        ])
        #expect(access.all.map(\.package) == ["@example/plugin-old", "@example/plugin-cut", Self.notes, "@example/plugin-mail"])
        #expect(access.all[0].access == .onlyHere)
        #expect(access.all[1].access == .onlyNo(why: .unreadable(part: "records")))
        let grant = try #require(access.all[2].grant)
        #expect(grant.lines.map(\.text) == ["Ada may read, and change things after asking you, with Notes (@example)."])
        // It's a permission for another plugin than the one that was asked about.
        #expect(access.all[3].access == .onlyNo(why: .contradiction(part: "subject")))

        let records = try #require(access.records)
        #expect(records.contents == .confirms(grants: [grant]))
        let toSign = try records.prepare(nowMs: 1_800_000_000_000, clock: .phone, key: SignedPhone.fingerprint)
        #expect(toSign.digests.count == 1 && toSign.bytes.contains(toSign.digests[0].utf8))
        #expect((1_000...4_000).contains(access.containersSize))
    }

    @Test func nothingToSignHasNoRecords() throws {
        let access = try read([.init(package: Self.notes, reply: reply("switch-prepare-only-this-computer"))])
        #expect(access.records == nil && access.containersSize == 0)
        let forSomebodyElse = try read([.init(package: Self.notes, reply: reply("switch-prepare"))], for: "agent_0000000000000002")
        #expect(forSomebodyElse.records == nil)
        #expect(forSomebodyElse.all[0].access == .onlyNo(why: .contradiction(part: "holder")))
    }
}
