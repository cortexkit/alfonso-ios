import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Why a worker failed, on its row and on its card. Prefrontal sends an English sentence (`failure`) and the same as causes, which the app
/// says in its own language. Played with prefrontal's recordings.
@MainActor
struct WorkFailureTests {
    private static func reply(_ path: String) throws -> [String: Any] {
        let url = TestFolders.fixtures.appendingPathComponent(path)
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try #require(sample["reply"] as? [String: Any])
    }

    private static func failedWork() throws -> [AgentWorkEntry] {
        let reply = try JSONSerialization.data(withJSONObject: reply("agent-details-v2/failed-work.json"))
        let result = try FedManagementClient.decodeReply(body: reply, method: FedOperation.agentDetails.rawValue)
        return try JSONDecoder().decode(AgentDetailsPage.self, from: result).work.filter { $0.failure != nil }
    }

    /// One row of `work.row`, which is a row of `agent.details`, too.
    private static func row(_ name: String) throws -> AgentWorkEntry {
        let row = try #require(try reply("work-row-project-providers-pretag/\(name).json")["result"])
        return try JSONDecoder().decode(AgentWorkEntry.self, from: JSONSerialization.data(withJSONObject: row))
    }

    @Test func everyFailedWorkSaysWhyInTheAppsOwnWords() throws {
        let failed = try Self.failedWork()
        #expect(failed.count == 2)
        for entry in failed {
            let trouble = try #require(AgentHistoryPresentation.failure(of: entry, on: "Studio")?.trouble(languages: ["en"]), "\(entry.id)")
            #expect(trouble.first.isKnown)
            let turkish = try #require(AgentHistoryPresentation.failure(of: entry, on: "Studio")?.trouble(languages: ["tr"]))
            #expect(turkish.first.says != trouble.first.says)
        }
    }

    /// The project's own settings left no model. Prefrontal says that none was available, and passes on why from AI Model Routing.
    @Test(arguments: ["worker-failed-project-provider-not-allowed", "worker-failed-project-provider-rule-unusable"])
    func theReasonOfAnotherPartStandsBehindTheFirst(_ name: String) throws {
        let trouble = try #require(AgentHistoryPresentation.failure(of: try Self.row(name), on: "Studio")?.trouble(languages: ["en"]))
        #expect(trouble.first.module == "prefrontal" && trouble.first.isKnown)
        #expect(trouble.reason?.module == "striatum" && trouble.reason?.isKnown == true)
    }

    /// An older computer sends only its sentence, and a newer one may send a cause that this app doesn't know.
    @Test func withoutWordsForItTheComputersSentenceStands() throws {
        var entry = try Self.row("worker-failed-project-provider-not-allowed")
        entry.causes = nil
        #expect(AgentHistoryPresentation.failure(of: entry, on: nil)?.short == entry.failure)
        entry.causes = Trouble.Causes(object: Data(#"{"causes":[{"code":"from_a_later_version","group":"other"}]}"#.utf8))
        #expect(AgentHistoryPresentation.failure(of: entry, on: nil)?.short == entry.failure)
        entry.failure = nil
        entry.causes = nil
        #expect(AgentHistoryPresentation.failure(of: entry, on: nil) == nil)
    }

    @Test func theCardShowsBothReasons() async throws {
        let entry = try Self.row("worker-failed-project-provider-not-allowed")
        let row = try #require(try Self.reply("work-row-project-providers-pretag/worker-failed-project-provider-not-allowed.json")["result"])
        let model = AgentDetailsModel(agentID: "agent_99999999", client: FailedWorkClient(row: try JSONSerialization.data(withJSONObject: row)))
        await model.refresh()
        try #require(model.entry(id: entry.id) != nil)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.rootViewController = AgentWorkCard(entryID: entry.id, entryKind: "mason", model: model, tint: .neutral, names: .init(computer: "Studio"))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let trouble = try #require(AgentHistoryPresentation.failure(of: entry, on: "Studio")?.trouble())
        let (first, reason) = (CauseText().string(trouble.first.says), CauseText().string(try #require(trouble.reason).says))
        #expect(await WatchTestSupport.eventually {
            let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
            return labels.contains { $0.contains(first) && $0.contains(reason) }
        }, "\(UIKitComparison.accessibility(in: window).compactMap(\.label))")
        if let folder = try TestRenders.folder("work-failure") {
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: "work-failure-card")
        }
    }
}

private struct FailedWorkClient: ManagementClient {
    let row: Data
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.agentDetails.rawValue else { throw ManagementCallError(message: "Unexpected fixture method: \(method)") }
        return try JSONSerialization.data(withJSONObject: ["work": [try JSONSerialization.jsonObject(with: row)], "timeline": ["events": []]])
    }
}
