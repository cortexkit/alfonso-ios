import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A pending media card can change its deadline or its owner check without changing its id.
@MainActor @Suite(.serialized)
struct MediaAnswerTests {

    private enum Delivery: CaseIterable, Sendable { case direct, lost, retained }

    private actor Host: ManagementClient {
        let delivery: Delivery
        let reply: Data
        let detail: Data
        private(set) var writes = 0
        private(set) var reads = 0

        init(_ delivery: Delivery, reply: Data, detail: Data) {
            self.delivery = delivery
            self.reply = reply
            self.detail = detail
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try #require(method == FedOperation.consentGet.rawValue)
            reads += 1
            return try FedManagementClient.decodeReply(body: detail, method: method)
        }

        func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
            try #require(method == FedOperation.consentAnswer.rawValue)
            writes += 1
            if delivery == .direct {
                return .init(body: try FedManagementClient.decodeReply(body: reply, method: method), effect: "direct")
            }
            throw ManagementTrackedCallError(effect: delivery == .retained ? "saved" : nil, underlying: FedFailure.disconnected)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            try #require(effect == "saved" && method == FedOperation.consentAnswer.rawValue)
            return try FedManagementClient.decodeReply(body: reply, method: method)
        }
    }

    /// A price change normally gets another card id. Even a contradictory answer under
    /// the original id must not attribute another price to this phone's approval.
    @Test func theResultMustMatchTheReviewedPriceBeforeItCanBeOurs() async throws {
        let bytes = try SpendingMediaCardTestsHelpers.bytes(.defaultAsk, "answer-reply")
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        let submitted = try ElicitationRecord(wire: SpendingMediaCardTestsHelpers.served(.defaultAsk))
        let option = try #require(submitted.option(id: "allow_once"))
        for changed in [true, false] {
            var returned = try #require(result["elicitation"] as? [String: Any])
            var scope = try #require(returned["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            if changed { media["max_cost_nanos"] = 1_680_000_001 }
            scope["media"] = media
            returned["scope"] = scope
            let recordingDevice = try #require(returned["answeredDevice"] as? String)
            let detail = try JSONSerialization.data(withJSONObject: ["result": returned])
            let reply = try JSONSerialization.data(withJSONObject: ["result": result.merging(["elicitation": returned]) { _, card in card }])
            for delivery in Delivery.allCases {
                let host = Host(delivery, reply: reply, detail: detail)
                let phone = try ApprovalPageTestsHelpers.Phone(submitted, at: 10_000, ownDevice: recordingDevice)
                phone.advance(1_000)
                try phone.tap(option.id)
                if case let .check(number, _)? = phone.asked.last {
                    phone.tell(.checked(number: number, end: .verified, at: phone.now.steady))
                }
                guard case let .answer(number, call, _, _, _, _)? = phone.asked.last else {
                    Issue.record("No answer went out for the reviewed price")
                    continue
                }
                let now = phone.now
                let calls = ApprovalCalls(client: { _ in host }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
                let end = await calls.answer(call, mayLeave: { true })
                phone.tell(.answered(number: number, end: end))
                #expect(await host.writes == 1)
                if delivery == .lost { #expect(await host.reads == 1) }
                guard case let .settled(outcome)? = phone.page?.state else {
                    Issue.record("The approval did not show the settled request")
                    continue
                }
                #expect((outcome.by == .thisPhone) == !changed)
            }
        }
    }
}
