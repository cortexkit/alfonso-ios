import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

@MainActor
struct PermissionHandsTests {
    private typealias Rules = PermissionRules
    private static let computer = "desk"
    private nonisolated static let effect = "one-revoke"
    private nonisolated static let reply = Data(#"{"outcome":"revoked"}"#.utf8)

    // Decode each call from the JSON shape passed to the hands by the rules.
    private func call(_ operation: String, params: String) throws -> Rules.Call {
        let body = try JSONSerialization.data(withJSONObject: [
            "id": 1, "computer": Self.computer, "operation": operation, "params": params
        ])
        return try JSONDecoder().decode(Rules.Call.self, from: body)
    }

    private func hands(_ client: Computer?) throws -> AppPermissionHands {
        let (registry, _) = try ConfigConsentKeyTestsHelpers.registry()
        return AppPermissionHands(client: { $0 == Self.computer ? client : nil }, clock: { _ in nil }, registry: registry)
    }

    @Test func listReturnsTheBodyAndPreservesARefusalCode() async throws {
        let body = try PretendPermissions.recorded("permissions-v1/list-all-ok.json", "reply")
        let list = try call("permissions.list_all", params: #"{"since_version":"v1"}"#)
        let answering = Computer(.answer(body))
        let answeringHands = try hands(answering)
        #expect(await answeringHands.read(list) == .answer(body: body))
        let refusing = Computer(.refused("permissions_unavailable"))
        let refusingHands = try hands(refusing)
        #expect(await refusingHands.read(list) == .refused(code: "permissions_unavailable"))
        let expected = [Request(method: "permissions.list_all", params: ["since_version": "v1"])]
        #expect(await answering.reads == expected)
        #expect(await refusing.reads == expected)
        #expect(await answering.writes.isEmpty)
        #expect(await refusing.writes.isEmpty)
    }

    @Test func missingConnectionDoesNotSend() async throws {
        let list = try call("permissions.list_all", params: "{}")
        let revoke = try call("permissions.revoke", params: #"{"module":"calendar","id":"garden"}"#)
        let disconnected = try hands(nil)
        #expect(await disconnected.read(list) == .noAnswer)
        #expect(await disconnected.end(revoke) == .notSent)
    }

    @Test(arguments: Scenario.allCases)
    private func revokeIsNeverRetried(_ scenario: Scenario) async throws {
        let computer = Computer(scenario.send, settlement: scenario.settlement)
        let revoke = try call("permissions.revoke", params: #"{"module":"calendar","id":"garden"}"#)
        let hands = try hands(computer)
        #expect(await hands.end(revoke) == scenario.end)
        #expect(await computer.writes == [Request(method: "permissions.revoke", params: ["module": "calendar", "id": "garden"])])
        #expect(await computer.reads.isEmpty)
        let wanted = scenario.settlement == nil ? [] : [Lookup(effect: Self.effect, method: "permissions.revoke", timeout: .seconds(300))]
        #expect(await computer.lookups == wanted)
    }

    /// The rules get the reason with the code. When the person cancelled the check, their own sentence is the reason already.
    @Test(arguments: [("store_error", true), ("operator_confirmation_declined", false)])
    func aRefusalBringsItsReason(_ code: String, _ hasReason: Bool) async throws {
        let causes = #"[{"code":"disk_full","group":"disk"}]"#
        let computer = Computer(.refused(code, causes: causes))
        guard case let .refused(revoked, revokeDetail) = await RuleManagement.change(computer, method: "permissions.revoke", params: "{}"),
              case let .refused(read, readDetail) = await RuleManagement.read(computer, method: "permissions.list_all", params: "{}") else {
            Issue.record("Both had to be refused")
            return
        }
        #expect(revoked == code && read == code)
        for detail in [revokeDetail, readDetail] {
            let sent = try detail.map { try JSONSerialization.jsonObject(with: $0) as? [String: [[String: String]]] }
            #expect(sent == (hasReason ? ["causes": [["code": "disk_full", "group": "disk"]]] : nil))
        }
    }

    private enum Scenario: CaseIterable, Sendable {
        case answer, refused, notSent, lostButRecorded, lostAndUnknown, lostWithoutEffect

        var send: Reply {
            switch self {
            case .answer: .answer(PermissionHandsTests.reply)
            case .refused: .refused("operator_declined")
            case .notSent: .notSent
            case .lostButRecorded, .lostAndUnknown: .lost(PermissionHandsTests.effect)
            case .lostWithoutEffect: .lost(nil)
            }
        }

        var settlement: Reply? {
            switch self {
            case .lostButRecorded: .answer(PermissionHandsTests.reply)
            case .lostAndUnknown: .unknown
            default: nil
            }
        }

        var end: Rules.CallEnd {
            switch self {
            case .answer, .lostButRecorded: .answer(body: PermissionHandsTests.reply)
            case .refused: .refused(code: "operator_declined")
            case .notSent: .notSent
            case .lostAndUnknown, .lostWithoutEffect: .notKnown
            }
        }
    }

    private enum Reply: Sendable {
        case answer(Data), refused(String, causes: String? = nil), notSent, lost(String?), unknown

        func get() throws -> Data {
            switch self {
            case .answer(let body): return body
            case let .refused(code, causes):
                let detail = try causes.map { try JSONSerialization.jsonObject(with: Data(#"{"causes":\#($0)}"#.utf8)) }
                throw ManagementCallError(message: "not for display", code: code, detail: detail.flatMap(ManagementCallError.decodeDetail))
            case .notSent: throw UndispatchedCallError(FedFailure.disconnected)
            case .lost(let effect): throw ManagementTrackedCallError(effect: effect, underlying: FedFailure.disconnected)
            case .unknown: throw FedSettledOutcomeError.unknownEffect
            }
        }
    }

    private struct Request: Equatable, Sendable {
        let method: String
        let params: [String: String]?
    }

    private struct Lookup: Equatable, Sendable {
        let effect: String
        let method: String
        let timeout: Duration
    }

    private actor Computer: ManagementClient {
        let reply: Reply
        let settlement: Reply?
        private(set) var reads: [Request] = [], writes: [Request] = [], lookups: [Lookup] = []

        init(_ reply: Reply, settlement: Reply? = nil) {
            (self.reply, self.settlement) = (reply, settlement)
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            reads.append(.init(method: method, params: params as? [String: String]))
            return try reply.get()
        }

        func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
            writes.append(.init(method: method, params: params as? [String: String]))
            return .init(body: try reply.get(), effect: PermissionHandsTests.effect)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            lookups.append(.init(effect: effect, method: method, timeout: timeout))
            return try (settlement ?? .unknown).get()
        }
    }
}
