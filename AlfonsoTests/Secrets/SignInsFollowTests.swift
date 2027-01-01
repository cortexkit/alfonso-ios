import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The open list of Sign-ins & keys follows what changes in its connected services, by Service Connections' own recording: somebody signs in
/// to a plugin's server while the list is open.
@MainActor
struct SignInsFollowTests {
    @Test func aSignInElsewhereShowsOnTheOpenList() async throws {
        let recorded = try Recorded(), computer = ChangingServices(try ManageSamples.listBody(), overview: try recorded.overview(0))
        let model = Self.model(computer)
        await model.reload()
        #expect(Self.states(model) == [.authRequired])
        let following = Task { await model.follow(retry: .milliseconds(5), gap: .zero) }
        defer { following.cancel() }
        try #require(await WatchTestSupport.eventually { await computer.watches.count == 1 })
        #expect(await computer.digests == [try recorded.digest(0)])

        // The state that the list already has is no news.
        let watch = try #require(await computer.watches.first)
        watch.send(.notice(try recorded.frame(0)))
        await computer.now(try recorded.overview(1))
        watch.send(.notice(try recorded.frame(1)))
        try #require(await WatchTestSupport.eventually { Self.states(model) == [.active] })
        #expect(await computer.reads == 2)
        #expect(!model.isRefreshing)

        // Begun again after the watch has ended, it goes on from what the list shows now.
        watch.send(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.unsubscribed)))
        try #require(await WatchTestSupport.eventually { await computer.watches.count == 2 })
        let digest = try recorded.digest(1)
        #expect(await computer.digests.last == digest)

        following.cancel()
        let last = try #require(await computer.watches.last)
        #expect(await WatchTestSupport.eventually { last.readerStopped || last.cancelCalled })
    }

    @Test func aReadThatFailsLeavesTheListAsItWas() async throws {
        let recorded = try Recorded(), computer = ChangingServices(try ManageSamples.listBody(), overview: try recorded.overview(0))
        let model = Self.model(computer)
        await model.reload()
        let following = Task { await model.follow(retry: .milliseconds(5), gap: .zero) }
        defer { following.cancel() }
        try #require(await WatchTestSupport.eventually { await computer.watches.count == 1 })
        await computer.now(nil)
        await computer.watches[0].send(.notice(try recorded.frame(1)))
        try #require(await WatchTestSupport.eventually { await computer.reads == 2 })
        await WatchTestSupport.settle()
        #expect(Self.states(model) == [.authRequired])
        #expect(model.issues.isEmpty)
    }

    @Test func anOlderComputerIsNotWatched() async throws {
        var older = try #require(JSONSerialization.jsonObject(with: try Recorded().overview(0)) as? [String: Any])
        older["digest"] = nil
        let computer = ChangingServices(try ManageSamples.listBody(), overview: try JSONSerialization.data(withJSONObject: older))
        let model = Self.model(computer)
        await model.reload()
        await model.follow(retry: .zero, gap: .zero)
        #expect(await computer.watches.isEmpty)
        #expect(Self.states(model) == [.authRequired])
    }

    private static func model(_ computer: ChangingServices) -> UnifiedSignInsModel {
        let visit = ObjectIdentifier(computer)
        let studio = SignInsComputer(key: String(repeating: "11", count: 32), name: "Studio")
        return UnifiedSignInsModel {
            .init(account: "signed-in", accountVisit: visit, sources: [.init(computer: studio, client: computer)])
        }
    }

    private static func states(_ model: UnifiedSignInsModel) -> [ConnectionsWire.Connection.State] {
        (model.projection.standaloneServices.map(\.source.connection) + model.projection.entries.flatMap { $0.services.map(\.source.connection) })
            .map(\.state)
    }

    private struct Recorded {
        private let root: [String: Any]

        init() throws {
            let file = SignedSample.fixtures.appendingPathComponent("connections-app-v1/plugin-sign-in-watch.json")
            root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        }

        /// What the list says before the first change, and then after each one.
        func overview(_ step: Int) throws -> Data {
            let reply = step == 0 ? (root["overview"] as? [String: Any])?["reply"] : try change(step)["overview"]
            return try ManageSamples.body(try #require(reply as? [String: Any]), method: FedOperation.connectionsOverview.rawValue)
        }

        func digest(_ step: Int) throws -> String {
            try #require((JSONSerialization.jsonObject(with: overview(step)) as? [String: Any])?["digest"] as? String)
        }

        func frame(_ step: Int) throws -> Data {
            guard step > 0 else { return try JSONSerialization.data(withJSONObject: ["digest": digest(0)]) }
            return try JSONSerialization.data(withJSONObject: try #require((change(step)["frame"] as? [String: Any])?["body"]))
        }

        private func change(_ step: Int) throws -> [String: Any] { try #require((root["steps"] as? [[String: Any]])?[step - 1]) }
    }
}

private actor ChangingServices: ManagementClient {
    private let list: Data
    private var overview: Data?
    private(set) var reads = 0
    private(set) var digests: [String?] = []
    private(set) var watches: [ScriptedWatch] = []

    init(_ list: Data, overview: Data) {
        self.list = list
        self.overview = overview
    }

    func now(_ overview: Data?) { self.overview = overview }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.connectorsList.rawValue { return list }
        #expect(method == FedOperation.connectionsOverview.rawValue)
        reads += 1
        guard let overview else { throw FedFailure.disconnected }
        return overview
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.connectionsWatch.rawValue)
        digests.append(params["digest"] as? String)
        let watch = ScriptedWatch()
        watches.append(watch)
        return watch
    }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool { true }
}
