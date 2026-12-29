import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The folder `demo-world/alfonso`: the invented computer that the app shows
/// to somebody who hasn't added a computer of their own.
enum StudioWorld {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("demo-world/alfonso")
    static let computer = "studio"
    static let now: Int64 = 1_900_000_000_000

    /// Nobody has to wait in it, and no time passes.
    static let still = DemoClock(startedAt: now, elapsed: { 0 }, sleep: { _ in })

    private static let loaded = Result { try DemoWorld.load(from: folder, clock: still) }
    static func world() throws -> DemoWorld { try loaded.get() }

    static func index() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("index.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func files() throws -> [String] {
        let all = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]))
        return try all.compactMap { $0 as? URL }.filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
            .map { String($0.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)) }.sorted()
    }

    /// The thing that a call of this operation is for, when only one is in the
    /// world: the question, the card, the room.
    static func onlyThing(of operation: String) throws -> String {
        let changes = try #require(try index()["changes"] as? [[String: Any]])
        let things = Set(changes.compactMap { $0["call"] as? String }.filter { $0.hasPrefix(operation + " ") }
            .map { String($0.dropFirst(operation.count + 1)) })
        #expect(things.count == 1, "\(operation)")
        return try #require(things.first)
    }

    struct Fonso: Sendable { let id: String; let name: String; let session: String }

    static func fonsos() throws -> [Fonso] {
        var play = DemoPlay(world: try world(), computer: computer)
        _ = play.goOn(to: 0)
        let names = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: answer(&play, .agentFleetIdentity))
        let rows = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: answer(&play, .fleetStatus))
        return try #require(names.agents).map { row in
            Fonso(id: row.agentId, name: row.displayName,
                  session: try #require(rows.agents?.first { $0.agentId == row.agentId }?.residence?.session))
        }
    }

    static func fonso(_ name: String) throws -> Fonso { try #require(try fonsos().first { $0.name == name }) }

    /// What a call gets, as the app's client hands it on.
    static func answer(_ play: inout DemoPlay, _ operation: FedOperation, _ params: [String: FedJSONValue] = [:]) throws -> Data {
        guard case .body(let body) = play.answer(operation.rawValue, params).0 else {
            throw FedFailure.catalogTargetUnavailable
        }
        return try decoded(body, operation.rawValue)
    }

    static func decoded(_ body: Data, _ method: String) throws -> Data {
        try FedManagementClient.decodeReply(body: body, method: method, source: FedManagementClient.moduleSource(for: method))
    }

    static func heard(_ body: Data, _ method: String) -> Data {
        FedManagementWatch.normalised(body, verbatim: FedManagementClient.verbatimReplyOperations.contains(method))
    }
}
