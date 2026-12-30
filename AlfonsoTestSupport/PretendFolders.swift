import Foundation
import SignedKit
import Testing
@testable import Alfonso

/// A paired computer whose list, connection and tracked replies the folder tests can advance independently.
actor PretendFolders: FolderConnection {
    enum Failure: Error { case noReply }
    enum Point: Hashable, Sendable { case read(Int), frame(Int), reply(Int), lookup(Int) }

    struct Frame: Equatable, Sendable {
        let session: UInt64?
        let method: String
        let params: [String: Data]
    }

    struct Lookup: Equatable, Sendable {
        let effect: String
        let method: String
        let timeout: Duration
    }

    static let root = "/work/spruce"
    static let epoch = "00000000000000000000000000000007"
    static let projectID = "pj-spruce"
    static let key = String(repeating: "a", count: 64)
    static let account = "folder-account"
    static let approved = Data(#"{"canonicalRoot":"/work/spruce","registrationEpoch":"00000000000000000000000000000007","generation":1,"noop":false}"#.utf8)

    private nonisolated let serial: LockedValue<UInt64?>
    private var allowsApproval: Bool
    private var inventory: Data
    private var reply: Result<Data, any Error> = .success(PretendFolders.approved)
    private var settled: Result<Data, any Error> = .success(PretendFolders.approved)
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var held: Set<Point> = []
    private var stopped: [Point: CheckedContinuation<Void, Never>] = [:]
    private(set) var sessions = 0
    private(set) var reads = 0
    private(set) var calls = 0
    private(set) var frames: [Frame] = []
    private(set) var lookups: [Lookup] = []
    private(set) var reached: Set<Point> = []

    init(_ inventory: Data, session: UInt64? = 7, offersApproval: Bool = true) {
        self.inventory = inventory
        serial = LockedValue(session)
        allowsApproval = offersApproval
    }

    nonisolated func presenceSessionSerial() -> UInt64? { serial.withLock { $0 } }
    func folderSession() async -> FolderRules.Session? {
        sessions += 1
        return presenceSessionSerial().map {
            .init(number: $0, lists: true, approvesProjects: allowsApproval, approvesWorkspaces: allowsApproval)
        }
    }

    func reach() async {}

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        #expect(includeSessionReplacements && includeCatalogChanges)
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        observers[id] = continuation
        continuation.yield()
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
    func changeSession(_ number: UInt64?, offersApproval: Bool = true) {
        serial.withLock { $0 = number }
        allowsApproval = offersApproval
        for observer in observers.values { observer.yield() }
    }

    func setInventory(_ data: Data) { inventory = data }
    func setReply(_ result: Result<Data, any Error>) { reply = result }
    func setLookup(_ result: Result<Data, any Error>) { settled = result }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == "enumerate")
        #expect(params.isEmpty)
        reads += 1
        let answer = inventory
        await pause(at: .read(reads))
        return answer
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let allowed = try #require(dispatchAllowed)
        calls += 1
        let index = calls
        await pause(at: .frame(index))
        guard allowed() else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        let bytes = try params.mapValues { Data(try #require($0 as? String).utf8) }
        frames.append(.init(session: presenceSessionSerial(), method: method, params: bytes))
        let answer = reply
        await pause(at: .reply(index))
        return .init(body: try answer.get(), effect: "effect")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookups.append(.init(effect: effect, method: method, timeout: timeout))
        let answer = settled
        await pause(at: .lookup(lookups.count))
        return try answer.get()
    }

    func hold(_ point: Point) { held.insert(point) }
    func release(_ point: Point) {
        held.remove(point)
        stopped.removeValue(forKey: point)?.resume()
    }

    private func pause(at point: Point) async {
        reached.insert(point)
        if held.contains(point) { await withCheckedContinuation { stopped[point] = $0 } }
    }

    static func project(_ id: String = PretendFolders.projectID, name: String = "Spruce", root: String = PretendFolders.root,
                        epoch: String = PretendFolders.epoch, state: String = "unapproved") -> [String: Any] {
        ["projectId": id, "name": name, "roots": [root], "rootRecords": [
            ["root": root, "identity": "bound", "registrationEpoch": epoch, "approval": ["state": state]],
        ]]
    }

    static func workspace(_ root: String = "/work/fern", state: String = "unapproved") -> [String: Any] {
        ["workspaceId": "wk-fern", "name": "Fern", "fileId": "unix:1:7", "root": root, "approval": ["state": state]]
    }

    static func list(projects: [[String: Any]] = [], workspaces: [[String: Any]] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["projects": projects, "workspaces": workspaces])
    }
}
