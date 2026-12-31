import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A worker the runner paused at a spending limit keeps its execution open,
/// so it stays in the Running list, but it reads Paused everywhere, with the
/// same words as the chat's line. Prefrontal's `agent-details-vectors-v1.20`
/// samples, one with the person's approval card open and one without.
@MainActor
struct WorkSpendLimitTests {
    private static let locale = Locale(identifier: "en_GB")

    /// A sample's served reply as the live client returns it: `agent.details`
    /// is kept verbatim, so the limit's members keep their snake_case names.
    private static func result(_ name: String) throws -> Data {
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf:
            AgentDetailsSampleTestsHelpers.directory.appendingPathComponent("\(name).json"))) as? [String: Any])
        let reply = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        return try FedManagementClient.decodeReply(body: reply, method: FedOperation.agentDetails.rawValue)
    }

    @Test(arguments: ["spend-limit-with-card", "spend-limit-no-card"])
    func aSpendPausedWorkerReadsPausedWithItsLimit(sample: String) throws {
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: Self.result(sample))
        let entry = try #require(page.work.first { $0.id == "wi_bg_broca" })
        #expect(AgentHistoryPresentation.isRunning(entry), "the execution stays open")
        #expect(AgentHistoryPresentation.status(of: entry) == "Paused")
        #expect(AgentHistoryPresentation.tone(of: entry) == .paused)
        #expect(AgentHistoryPresentation.pausedReason(entry, locale: Self.locale)
            == "The next step could cost more than the project's $0.20 daily spending limit has left. $0.19 is spent or held back today.")
        #expect(entry.spendLimit?.cardId == (sample == "spend-limit-with-card" ? "example-card" : nil))
        let other = try #require(page.work.first { $0.id == "wi_bg_native" })
        #expect(AgentHistoryPresentation.status(of: other) == "Running")
    }

    /// A person can have two keys of the same provider, so the reason names the one whose limit it is.
    @Test func theReasonNamesTheKeyWhoseLimitIsReached() throws {
        let page = try #require(String(bytes: Self.result("spend-limit-no-card"), encoding: .utf8))
        let named = page.replacingOccurrences(of: #""scope":"project""#, with: #""scope":"sign_in""#)
            .replacingOccurrences(of: #""id":"example-project""#, with: #""id":"apikey:example-provider:Second key""#)
        let entry = try #require(JSONDecoder().decode(AgentDetailsPage.self, from: Data(named.utf8)).work.first { $0.id == "wi_bg_broca" })
        #expect(AgentHistoryPresentation.pausedReason(entry, locale: Self.locale)
            == "The next step could cost more than the $0.20 daily spending limit of the sign-in “Second key” has left. $0.19 is spent or held back today.")
    }

    /// The card a person opens from the list says Paused and why, not Running.
    @Test func theWorkCardShowsThePauseAndItsLimit() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = AgentDetailsModel(agentID: "spend-fixture",
                                      client: SpendLimitDetailsClient(result: try Self.result("spend-limit-with-card")))
        await model.refresh()
        try #require(model.entry(id: "wi_bg_broca") != nil)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        let card = AgentWorkCard(entryID: "wi_bg_broca", entryKind: "mason", model: model, tint: .neutral)
        window.rootViewController = card
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
        #expect(labels.contains("Paused"), "\(labels)")
        #expect(!labels.contains("Running"), "\(labels)")
        #expect(labels.contains { $0.contains("could cost more than") && $0.contains("daily spending limit") }, "\(labels)")
    }
}

private struct SpendLimitDetailsClient: ManagementClient {
    let result: Data
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.agentDetails.rawValue else {
            throw ManagementCallError(message: "Unexpected fixture method: \(method)")
        }
        return result
    }
}
