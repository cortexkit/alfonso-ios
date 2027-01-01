import Foundation
import Observation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

enum MailSamples {
    static let machine = "01010101010101010101010101010101"
    static let key = String(repeating: "07", count: 32)
    static let fonso = MailPage.Fonso(id: "agent_0123456789abcdef", name: "Mira")
    static let wall = Date(timeIntervalSince1970: 1_798_553_160)

    static let parts: [MailPage.Part] = [
        .init(id: "entorhinal", operations: MailWire.registry.map(\.rawValue), features: []),
        .init(id: "plexus", operations: MailWire.provider.map(\.rawValue), features: ["gmail-addresses/v1"]),
        .init(id: "cerebellum", operations: MailWire.provider.map(\.rawValue), features: []),
        .init(id: "basal", operations: [], features: ["mail-delivery/v1"]),
        .init(id: "prefrontal", operations: [], features: ["mail-notices/v1"]),
    ]

    struct Tape: Decodable {
        struct Step: Decodable {
            struct Event: Decodable {
                struct Answer: Decodable {
                    struct Value: Decodable { struct Body: Decodable { let text: String }; let body: Body? }
                    let answer: Value
                }
                let answer: Answer?
            }
            let event: Event

            init(from decoder: any Decoder) throws {
                var fields = try decoder.unkeyedContainer()
                _ = try fields.decode(UInt64.self)
                _ = try fields.decode(Int64.self)
                event = try fields.decode(Event.self)
            }
        }
        let steps: [Step]
    }

    static func taped(_ contains: String...) throws -> Data {
        let file = TestFolders.repository.appending(path: "Packages/SignedKit/bridge/fixtures/mail-page-pages/tapes.json")
        let tape = try JSONDecoder().decode(Tape.self, from: Data(contentsOf: file))
        let texts = tape.steps.compactMap { $0.event.answer?.answer.body?.text }
        return Data(try #require(texts.first { text in contains.allSatisfy { text.contains($0) } }).utf8)
    }

    static func registry(_ file: String) throws -> Data {
        let url = TestFolders.repository.appending(path: "Packages/SignedKit/bridge/fixtures/mail-page/mail-assignments-v1-lift/\(file).json")
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(envelope["reply"]))
    }
}

actor RecordedMailPeer: MailConnection {
    enum Commit: Equatable { case held, lost, done }

    private let serial = LockedValue<UInt64?>(1)
    private let empty: Data
    private let assigned: Data
    private let fleet: Data
    private let addresses: Data
    private let review: Data
    private let appleAddresses: Data
    private let state: Data
    private let committed: Data
    private let result: Data
    private var useAssigned: Bool
    private var commit: Commit
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var admission: CheckedContinuation<Void, Never>?
    private(set) var commits: [UInt64] = []
    private(set) var attempts: [UInt64] = []
    private(set) var resultReads = 0
    private(set) var watchOpens = 0
    private(set) var reviewReads = 0
    private(set) var assignmentReads = 0
    private(set) var openedWatches: [ScriptedWatch] = []

    init(commit: Commit = .done, withAssignments: Bool = false) throws {
        empty = try MailSamples.taped(#""log_position":"0","assignments":[],"agent_id""#, #""sync_state":"current""#)
        assigned = try MailSamples.taped(#""normalized_address":"billing@example.com""#, #""assignment_id":"00000000000000000000000000000001""#)
        fleet = try MailSamples.taped(#""log_position":"0","assignments":[]}}"#, #""sync_state":"current""#)
        addresses = try MailSamples.taped(#""source":"gmail","addresses":[{"address_id":"gmail billing@example.com","address":"billing@example.com","account_name":"","can_assign":true}]}"#)
        appleAddresses = try MailSamples.taped(#""source":"apple_mail","addresses":[{"address_id":"apple_mail repairs@example.com""#)
        review = try MailSamples.taped(#""review_id":"review-1""#, #""address_id":"gmail billing@example.com""#)
        state = try MailSamples.taped(#""last_checked_ms""#, #""state":{"code":"ok"}"#)
        committed = try MailSamples.registry("commit-active")
        result = try MailSamples.registry("result-done")
        self.commit = commit
        useAssigned = withAssignments
    }

    nonisolated func presenceSessionSerial() -> UInt64? { serial.withLock { $0 } }
    func mailOffers() async -> MailOffers? { presenceSessionSerial().map { .init(session: $0, parts: MailSamples.parts) } }

    func install(_ session: UInt64?, publish: Bool = true) {
        serial.withLock { $0 = session }
        if publish { for listener in listeners.values { listener.yield() } }
    }

    func releaseCommit(as finish: Commit) {
        commit = finish
        admission?.resume()
        admission = nil
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        #expect(includeSessionReplacements && includeCatalogChanges)
        let id = UUID()
        let (values, input) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        listeners[id] = input
        input.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        input.yield()
        return values
    }

    private func remove(_ id: UUID) { listeners[id] = nil }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw URLError(.unsupportedURL)
    }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .mailAssignmentsRead:
            assignmentReads += 1
            return try unwrap(params["agent_id"] == nil ? fleet : (useAssigned ? assigned : empty), method: method)
        case .mailSourceAddresses: return try unwrap(module == "cerebellum" ? appleAddresses : addresses, method: method)
        case .mailSourceState: return try unwrap(state, method: method)
        case .mailResult:
            resultReads += 1
            useAssigned = true
            return try unwrap(result, method: method)
        default: throw URLError(.unsupportedURL)
        }
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool { MailWire.contains(method) }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        watchOpens += 1
        let watch = ScriptedWatch()
        openedWatches.append(watch)
        return watch
    }

    func callMailReview(params: [String: any Sendable], module: String, session: UInt64) async throws -> Data {
        reviewReads += 1
        return try unwrap(review, method: FedOperation.mailPrepare.rawValue)
    }

    func callTracked(method: FedOperation, params: [String: any Sendable], module: String, mailSession: UInt64,
                     atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply {
        attempts.append(mailSession)
        if commit == .held { await withCheckedContinuation { admission = $0 } }
        guard atWrite(presenceSessionSerial() == mailSession) else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        commits.append(mailSession)
        if commit == .lost {
            throw ManagementTrackedCallError(effect: "recorded", underlying: FedFailure.indeterminateMutation)
        }
        useAssigned = true
        return .init(body: try unwrap(committed, method: method.rawValue), effect: "recorded")
    }

    private func unwrap(_ data: Data, method: String) throws -> Data {
        try FedManagementClient.decodeReply(body: data, method: method)
    }
}

@MainActor @Observable
final class MailTestHands: MailHands {
    let app: AppMailHands
    let folder: URL
    var ends: [String: [MailPage.Answer]] = [:]
    var readsOfKept = 0
    var approvalStanding: ApprovalStanding.Standing = .counts
    @ObservationIgnored private(set) var standingReads = 0

    init() {
        folder = AppStores.current.places.caches.appending(path: "mail-tests-\(UUID().uuidString)")
        app = AppMailHands(standings: ApprovalStandings(), lists: MailLists(folder: folder))
    }

    func ask(_ ask: MailPage.Ask, on client: any MailConnection, computerKey: String, session: UInt64,
             mayLeave: @escaping @Sendable () -> Bool) async -> MailPage.Answer {
        let answer = await app.ask(ask, on: client, computerKey: computerKey, session: session, mayLeave: mayLeave)
        ends[ask.operation, default: []].append(answer)
        return answer
    }

    func watch(_ watch: MailPage.Watch, on client: any MailConnection, changed: @MainActor () -> Void) async {
        await app.watch(watch, on: client, changed: changed)
    }

    func standing(on computerKey: String) -> ApprovalStanding.Standing {
        #expect(computerKey == MailSamples.key)
        standingReads += 1
        return approvalStanding
    }
    func kept(for fonso: String) async -> String? { readsOfKept += 1; return await app.kept(for: fonso) }
    func keep(_ text: String?, for fonso: String) { app.keep(text, for: fonso) }
    func retain(only fonsos: Set<String>) { app.retain(only: fonsos) }
    func clear() { app.clear() }
}

@MainActor
struct MailTestRig {
    let peer: RecordedMailPeer
    let hands: MailTestHands
    let mails: Mails
    let driver: MailDriver
    let visit: UUID
    let tick = LockedValue<Int64>(1000)

    init(commit: RecordedMailPeer.Commit = .done, withAssignments: Bool = false, languages: [String] = ["en"], tablet: Bool = false) throws {
        peer = try RecordedMailPeer(commit: commit, withAssignments: withAssignments)
        hands = MailTestHands()
        let tick = self.tick
        let clock = SendingClock(steady: { tick.withLock { $0 } }, real: { MailSamples.wall })
        mails = Mails(hands: hands, clock: clock, languages: languages, tablet: tablet)
        visit = UUID()
        mails.know([.init(key: MailSamples.key, machine: MailSamples.machine, name: "Birch", signsIn: true, client: peer, isLive: { true })])
        mails.fleet([MailSamples.fonso], homes: [MailSamples.fonso.id: MailSamples.key], complete: true)
        driver = try #require(mails.visit(MailSamples.fonso, token: visit))
    }

    /// Opens the page and waits until its button takes a press, as a person does.
    func open() async throws -> MailPage.List {
        try #require(await WatchTestSupport.eventually { driver.turn.row.isShown })
        driver.open()
        try #require(await WatchTestSupport.eventually { driver.list.map { $0.assign.works && !$0.assign.waits } == true })
        return try #require(driver.list)
    }

    func edit() async throws -> MailPage.Rule {
        let list = try await open()
        driver.send(.pressed(button: list.assign.number))
        try #require(await WatchTestSupport.eventually { driver.pick?.rows.contains(where: \.canPick) == true })
        let pick = try #require(driver.pick?.rows.first { $0.canPick && $0.source == .gmail })
        driver.send(.picked(address: pick.number))
        try #require(await WatchTestSupport.eventually { driver.rule?.boxes != nil })
        let boxes = try #require(driver.rule?.boxes)
        driver.send(.sawEnd(boxes: boxes))
        try #require(await WatchTestSupport.eventually { driver.rule?.main?.works == true && driver.rule?.main?.waits == false })
        return try #require(driver.rule)
    }

    func checkLostResult() async throws {
        try #require(await WatchTestSupport.eventually { hands.ends[FedOperation.mailCommit.rawValue] == [.mayHaveArrived] })
        // The rules ask for it at once. A jump of the clock now could make them give up that question, and the next one needs a clock that runs.
        try #require(await WatchTestSupport.eventually { await peer.resultReads > 0 })
    }
}

extension MailDriver {
    var list: MailPage.List? { if case .list(let list) = turn.page { list } else { nil } }
    var pick: MailPage.Pick? { if case .pick(let pick) = turn.page { pick } else { nil } }
    var rule: MailPage.Rule? { if case .rule(let rule) = turn.page { rule } else { nil } }
}
