import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoBase
@testable import SignedKit

/// A registry and paired computers that hold their answers wherever the test needs to look first.
final class PretendCatalog: CatalogHands {
    typealias Rules = CatalogRules

    actor Computer: CatalogConnection {
        nonisolated let computerID: String?
        nonisolated let session: UInt64
        private var offers: CatalogOffers?
        private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
        private(set) var reaches = 0

        init(_ id: String = "studio", session: UInt64 = 1, online: Bool = true, reviews: Bool = true) {
            computerID = id
            self.session = session
            offers = online ? .init(session: session, reviews: reviews) : nil
        }

        func catalogOffers() async -> CatalogOffers? { offers }
        /// Its sign-ins aren't what these tests look at.
        func isOperationAvailable(_ method: String) async -> Bool { method != FedOperation.connectDescribe.rawValue }
        func reach() async { reaches += 1 }

        func connect(_ session: UInt64?, reviews: Bool = true) {
            offers = session.map { .init(session: $0, reviews: reviews) }
            for listener in listeners.values { listener.yield() }
        }

        func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
            #expect(includeSessionReplacements && includeCatalogChanges)
            let id = UUID()
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            listeners[id] = continuation
            continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
            continuation.yield()
            return stream
        }

        private func remove(_ id: UUID) { listeners[id] = nil }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            Issue.record("An unscripted call bypassed the Catalog hands: \(method)")
            throw URLError(.unsupportedURL)
        }
    }

    struct Read: Sendable {
        let ask: Rules.Ask
        let connection: ObjectIdentifier
    }

    struct State: Sendable {
        var fetches: [Rules.Fetch] = []
        var reads: [Read] = []
        var returnedReads: [Read] = []
        var calls: [Rules.Call] = []
        var declined: [Rules.Call] = []
        var signatures: [(computer: String, bytes: Data, reason: String)] = []
        var returnedSignatures = 0
        var notes: [Rules.Unexpected] = []
    }

    let clock = TurnedClock()
    let key: P256.Signing.PrivateKey
    let fetchAnswer: @Sendable (Rules.Fetch) async -> Rules.FetchEnd
    let readAnswer: @Sendable (Rules.Ask, ObjectIdentifier) async -> Rules.ReadEnd
    struct Script: Sendable {
        var beforeDispatch: @Sendable (Rules.Call) async -> Void = { _ in }
        var callAnswer: @Sendable (Rules.Call) async -> Rules.CallEnd = { _ in .notKnown }
        var signAnswer: @Sendable () async -> ApprovalMachine.SignEnd = { .cancelled }
        var signingHere: ApprovalMachine.SigningHere = .not(why: .notAccepted)
    }
    private let script = LockedValue(Script())
    private let state = LockedValue(State())

    var did: State { state.withLock { $0 } }
    func arrange(_ update: (inout Script) -> Void) { script.withLock { update(&$0) } }

    init(fetch: @escaping @Sendable (Rules.Fetch) async -> Rules.FetchEnd,
         read: @escaping @Sendable (Rules.Ask, ObjectIdentifier) async -> Rules.ReadEnd) throws {
        key = try P256.Signing.PrivateKey(rawRepresentation: Data(repeating: 7, count: 32))
        fetchAnswer = fetch
        readAnswer = read
    }

    @MainActor func driver(computers: [CatalogDriver.Computer], lists: KeptLists? = nil, requests: CatalogRequestStore? = nil,
                           language: String = "en") -> CatalogDriver {
        var sending = clock.sending
        let steady = sending.steady
        // The producer's recorded reviews expire relative to this clock.
        sending.real = { Date(timeIntervalSince1970: Double(steady() + 100) / 1_000) }
        return CatalogDriver(computers: computers, hands: self, lists: lists, requests: requests, clock: sending,
                             clockAhead: { _ in 0 }, languages: [language])
    }

    func fetch(_ fetch: Rules.Fetch) async -> Rules.FetchEnd {
        state.withLock { $0.fetches.append(fetch) }
        return await fetchAnswer(fetch)
    }

    func read(_ ask: Rules.Ask, at computer: any CatalogConnection) async -> Rules.ReadEnd {
        let connection = ObjectIdentifier(computer)
        let read = Read(ask: ask, connection: connection)
        state.withLock { $0.reads.append(read) }
        let answer = await readAnswer(ask, connection)
        state.withLock { $0.returnedReads.append(read) }
        return answer
    }

    func change(_ call: Rules.Call, at computer: any CatalogConnection, mayLeave: @escaping @Sendable () -> Bool) async -> Rules.CallEnd {
        await script.withLock { $0.beforeDispatch }(call)
        guard !Task.isCancelled, mayLeave() else {
            state.withLock { $0.declined.append(call) }
            return .notSent
        }
        state.withLock { $0.calls.append(call) }
        return await script.withLock { $0.callAnswer }(call)
    }

    func watch(_ watch: Rules.Watch, at computer: any CatalogConnection, notice: @MainActor (Data) -> Void) async {
        let (events, keepOpen) = AsyncStream<Void>.makeStream()
        defer { keepOpen.finish() }
        for await _ in events {}
    }

    @MainActor func signing(on computer: String) -> AsyncStream<ApprovalMachine.SigningHere> {
        let here = script.withLock { $0.signingHere }
        return AsyncStream { stream in stream.yield(here); stream.finish() }
    }

    @MainActor func sign(_ bytes: Data, reason: String, on computer: String) async -> ApprovalMachine.SignEnd {
        state.withLock { $0.signatures.append((computer, bytes, reason)) }
        let answer = await script.withLock { $0.signAnswer }()
        state.withLock { $0.returnedSignatures += 1 }
        return answer
    }

    func note(_ unexpected: Rules.Unexpected) { state.withLock { $0.notes.append(unexpected) } }

    static let skill = Rules.PackageKey(kind: "skill", name: "@example/hello-skill")
    static let mail = Rules.PackageKey(kind: "plugin", name: "@cortexkit/plugin-mail")
    static let machine = "10000000000000000000000000000000"
    static let ada = "agent_000000000000000a"

    static func place(_ computer: Computer, name: String = "Studio", isLive: @escaping @Sendable () -> Bool = { true }) -> CatalogDriver.Computer {
        .init(id: computer.computerID ?? "studio", name: name, machine: machine, client: computer, isLive: isLive)
    }

    static func listing(_ key: Rules.PackageKey, title: String = "Hello skill") -> Data {
        catalogPage(rows: [catalogRow(kind: key.kind, name: key.name, firstParty: false, title: title)
            .merging(["category": "other"]) { _, second in second }])
    }

    private struct Producer: Decodable {
        let `case`: String
        let request_bytes: String
        let reply_bytes: String
    }

    static func recording(_ name: String, file: String = "catalog-review-v2/plain-skill.json", request: Bool = false) throws -> Data {
        let path = TestFolders.fixtures.appendingPathComponent(file)
        let recordings = try JSONDecoder().decode([Producer].self, from: Data(contentsOf: path))
        let one = try #require(recordings.first { $0.case == name })
        return Data((request ? one.request_bytes : one.reply_bytes).utf8)
    }

    static func object(_ bytes: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    static func result(_ name: String, file: String = "catalog-review-v2/plain-skill.json",
                       change: (inout [String: Any]) throws -> Void) throws -> Data {
        var reply = try object(recording(name, file: file))
        var body = try #require(reply["result"] as? [String: Any])
        if let digest = body["review_digest"] as? String, digest.hasPrefix("<review-digest-") {
            body["review_digest"] = String(repeating: "b", count: 64)
        }
        try change(&body)
        reply["result"] = body
        return catalogData(reply)
    }

    static let emptyInstalled = Data(#"{"packages":[]}"#.utf8)

    static func installed(_ index: Int = 0, file: String = "readiness.json") throws -> Data {
        let url = TestFolders.fixtures.appendingPathComponent("catalog-installed-v1.11/\(file)")
        let replies = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        return catalogData(try #require(replies[index]["reply"] as? [String: Any]))
    }

    static func turns(_ story: String) throws -> [Rules.Turn] {
        struct Story: Decodable { let turns: [Rules.Turn] }
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/catalog/replies.json")
        let stories = try Bridge.decoder().decode([String: Story].self, from: Data(contentsOf: url))
        return try #require(stories[story]).turns
    }

    static func mailReview() throws -> Data {
        let facts = try result("agent-plugin-server-prepare", file: "catalog-review-v2/agent-plugin-server.json") { body in
            var sections = try #require(body["sections"] as? [[String: Any]])
            var first = try #require(sections[0]["facts"] as? [[String: Any]])
            first[0]["package"] = mail.name
            first[0]["version"] = "1.0.0"
            sections[0]["facts"] = first
            body["sections"] = sections
            var needs = try #require(body["needs"] as? [[String: Any]])
            needs[0]["package"] = mail.name
            needs[0]["version"] = "1.0.0"
            body["needs"] = needs
        }
        let connector = try #require(object(facts)["result"] as? [String: Any])
        return try result("two-sections-with-grants", file: "catalog-option-grants-v1/review.json") { body in
            body["needs"] = connector["needs"]
            body["sections"] = connector["sections"]
            var picks = try #require(body["picks"] as? [String: Any])
            let sections = try #require(picks["sections"] as? [[String: Any]])
            picks["sections"] = Array(sections.prefix(1))
            body["picks"] = picks
            var packages = try #require(body["packages"] as? [[String: Any]])
            var publisher = try #require(packages[0]["publisher"] as? [String: Any])
            publisher["first_party"] = false
            packages[0]["publisher"] = publisher
            body["packages"] = packages
        }
    }

    static func mailGrants(_ ask: Rules.Ask) throws -> Data {
        let params = try object(Data(ask.params.utf8))
        return try result("ticked-fonsos", file: "catalog-option-grants-v1/picked-grants.json") { body in
            #expect(body["review_digest"] as? String == params["review_digest"] as? String)
            body["selections"] = params["selections"]
            let grants = try #require(body["grants"] as? [[String: Any]])
            body["grants"] = Array(grants.prefix(1))
        }
    }
}
