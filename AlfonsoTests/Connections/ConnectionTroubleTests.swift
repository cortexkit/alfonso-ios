import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Reasons on the pages of connections, from the recorded answers of Service Connections.
@MainActor @Suite(.serialized)
struct ConnectionTroubleTests {
    private static let proxy = "Your network’s proxy doesn’t answer, so there’s no connection."
    private static let mail = "Sending email can’t be allowed here."

    private static func broken() throws -> [[String: Any]] {
        let overview = try CausesBesideTestsHelpers.object("connections-app-v1/overview-problems.json")
        return try #require(overview["connections"] as? [[String: Any]]).filter { $0["causes"] != nil }
    }

    private static func connections(_ rows: Any) throws -> [ConnectionsWire.Connection] {
        try JSONDecoder().decode(ConnectionsWire.Overview.self, from: CausesBesideTestsHelpers.data(["connections": rows])).connections
    }

    @Test func aBrokenConnectionSaysWhy() throws {
        let rows = try Self.broken()
        let now = try Self.connections(rows), before = try Self.connections(CausesBesideTestsHelpers.withoutCauses(rows))
        #expect(now.map { $0.problemNote(on: "Studio")?.reasonSaid }
            == [Self.proxy, "The certificate of this service isn’t trusted, so there’s no connection."])
        #expect(before.count == 2 && before.allSatisfy { $0.problem != nil && $0.problemNote(on: "Studio")?.reason == nil })
        #expect(now.map(\.problem) == before.map(\.problem) && now.map(\.state) == before.map(\.state))
    }

    @Test func aCodeWithoutWordsGetsTheGeneralSentence() throws {
        var row = try #require(try Self.broken().first)
        row["causes"] = try RefusedReasons.detail(RefusedReasons.unknown)["causes"]
        let note = try #require(try Self.connections([row]).first?.problemNote(on: "Studio"))
        #expect(note.trouble(languages: ["en"])?.unknownCode == "moon_too_close" && note.reasonSaid != nil)
        row["causes"] = "no list"
        #expect(try Self.connections([row]).first?.problemNote(on: "Studio")?.trouble() == nil)
    }

    // MARK: Refused changes

    /// The recorded refusal of a setting that allows an email.
    private static func refusal(_ name: String) throws -> Any {
        let cases = try #require(try CausesBesideTestsHelpers.object("email-send-v1/calls.json")["refusals"] as? [String: Any])
        return try #require((cases[name] as? [String: Any])?["reply"])
    }

    private static func refused(_ body: Any) async throws -> ConnectionsModel {
        let client = ConnectionsFixtureClient()
        await client.respond(.policiesSet, .refusal(try CausesBesideTestsHelpers.data(body)))
        let model = try await ConnectionsFixture.open(client)
        let page = try #require(model.presentation)
        let allow = try #require(model.policyDecision("send", effect: .allow, in: page))
        try #require(model.submit(allow))
        try await readTestProgress { if case .failed? = model.feedback { true } else { false } }
        return model
    }

    @Test func aRefusedSettingKeepsItsOutcomeBeforeTheReason() async throws {
        let recorded = try Self.refusal("policy_email_rule_required")
        func result(_ body: Any) async throws -> (code: String?, field: ConnectionWire.Refusal.Field?, note: TroubleNote) {
            let model = try await Self.refused(body)
            defer { model.close() }
            guard case let .failed(code, field, _)? = model.feedback else { throw Missing.refusal }
            let words = ConnectionPageCopy.feedback(try #require(model.feedback), operation: model.feedbackOperation, computer: "Home")
            return (code, field, try #require(words).note)
        }
        let now = try await result(recorded), before = try await result(CausesBesideTestsHelpers.withoutCauses(recorded))
        #expect(now.code == "email_rule_required" && now.code == before.code && now.field == before.field)
        #expect(now.note.short == "Not changed. \(Self.mail)")
        #expect(before.note.reason == nil && now.note.text == before.note.text)
    }

    private enum Missing: Error { case refusal }

    @Test func aRefusedRuleKeepsItsOutcomeBeforeTheReason() throws {
        let detail = try #require((try Self.refusal("email_rule_required") as? [String: Any])?["detail"] as? [String: Any])
        let causes = try #require(Trouble.Causes(in: detail))
        let words = ConnectionPageCopy.feedback(.failed(code: "email_rule_required", field: nil, causes: causes), operation: .rulesAdd, computer: "Home")
        #expect(words?.note.short == "Not added. \(Self.mail)")
    }

    /// Refusals as version 0.1.5 of Service Connections records them.
    @Test(arguments: [
        ("rules-add-stopped", "stopped_by_deny", "You have forbidden example.com."),
        ("plugin-access-refusal", "plugin_not_installed", "@example/plugin-demo isn’t installed any more."),
        // The reason belongs to the part that stores things, whose words may still be missing. Its group says enough.
        ("rules-add-disk-full", "store_failure", nil),
    ] as [(String, String, String?)])
    func aRecordedRefusalSaysWhy(_ file: String, code: String, sentence: String?) throws {
        let body = try #require((try CausesBesideTestsHelpers.object("reasons-v1.3/\(file).json")["reply"] as? [String: Any])?["body"] as? [String: Any])
        let refusal = body["error"] as? [String: Any] ?? body
        #expect(refusal["code"] as? String == code)
        let causes = try #require(Trouble.Causes(in: refusal["detail"] as? [String: Any]))
        let note = TroubleNote("Not changed.", .init(causes: causes, module: "plexus", computer: "Home", changes: true))
        let said = try #require(note.reasonSaid)
        #expect(said == sentence ?? said && !said.isEmpty)
    }

    @Test func aConnectionWithoutATrustedCertificateSaysSo() throws {
        let rows = try #require(try CausesBesideTestsHelpers.object("reasons-v1.3/overview-certificate.json")["connections"] as? [[String: Any]])
        let broken = try Self.connections(rows).filter { $0.problem != nil }
        #expect(broken.map { $0.problemNote(on: "Home")?.reasonSaid }
            == [Self.proxy, "The certificate of this service isn’t trusted, so there’s no connection."])
    }

    /// Beside the button that approves new tools the page says only what the app knows itself.
    @Test func noReasonStandsBesideTheApprovalOfTools() throws {
        let sample = try CausesBesideTestsHelpers.object("connections-app-v1/phone-tools-stale-revision.json")
        let body = try #require(((sample["reply"] as? [String: Any])?["body"] as? [String: Any]))
        let causes = try #require(Trouble.Causes(in: body["detail"] as? [String: Any]))
        for code in ["tool_revision_changed", "caller_not_allowed", nil] {
            let now = ConnectionPageCopy.feedback(.failed(code: code, field: nil, causes: causes), operation: .connectionsToolsApprove, computer: "Home")
            #expect(now != nil && now?.note.reason == nil)
            #expect(now?.line == ConnectionPageCopy.feedback(.failed(code: code, field: nil), operation: .connectionsToolsApprove, computer: "Home")?.line)
        }
    }

    // MARK: Pictures

    enum State: String, CaseIterable { case broken, unknownCode = "unknown-code", setting }

    @Test(arguments: State.allCases, TroubleDrawing.sizes)
    func everyReasonIsDrawnInFull(_ state: State, _ category: UIContentSizeCategory) async throws {
        let sentences = switch state {
        case .broken: [Self.proxy, "Check its address in the network settings of Home"]
        case .unknownCode: ["The disk may be full.", "moon_too_close", "Copy details"]
        case .setting: ["Not changed. \(Self.mail)", "Allow it on the approval card of an email, or forbid it here."]
        }
        var opened: [ConnectionsModel] = []
        defer { opened.forEach { $0.close() } }
        try await TroubleDrawing.check("connections-\(state.rawValue)", category, shows: sentences) {
            let model: ConnectionsModel
            if state == .setting {
                model = try await Self.refused(Self.refusal("policy_email_rule_required"))
            } else {
                var row = try #require(try Self.broken().first)
                row["connection_id"] = ConnectionsFixture.key.connectionID
                if state == .unknownCode { row["causes"] = try RefusedReasons.detail(RefusedReasons.unknown)["causes"] }
                let client = ConnectionsFixtureClient()
                await client.respond(.connectionsOverview, .body(try CausesBesideTestsHelpers.data(["connections": [row]])))
                model = try await ConnectionsFixture.open(client)
            }
            opened.append(model)
            return ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
        }
    }
}
