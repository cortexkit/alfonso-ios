import Foundation
import SubcFed
import Synchronization

/// One computer of a `DemoWorld`, for the pages of the app the same as a real
/// one: `DemoPlay` says what it answers, and this gives that to whoever asks
/// or watches. It opens no connection and keeps nothing.
///
/// A caller may name the module that serves an operation, as a chat always
/// does. The answer is the same whichever module is named.
actor DemoComputer: ModuleRoutingClient {
    nonisolated let computerID: String?

    private struct Watch {
        let call: String
        let method: String
        let continuation: AsyncStream<ManagementWatchEvent>.Continuation
    }

    private nonisolated let pairing = UUID()
    private let clock: DemoClock
    private let delay: Int64
    private let operations: Set<String>
    private var play: DemoPlay
    private var isStopped = false
    private var lastID = 0
    private var watches: [Int: Watch] = [:]
    /// Replies that are on their way to the phone.
    private var arrivals: [Int: Task<Void, any Error>] = [:]
    /// Wakes the computer when something is due that an open watch, or somebody
    /// who follows whether it can be reached, may hear about. Without either
    /// nobody can see it before the next call, which plays everything that was
    /// due until then.
    private var timer: (id: Int, due: Int64, task: Task<Void, Never>)?
    /// Whoever wants to hear when it can or can't be reached.
    private var reachabilityObservers: [Int: AsyncStream<Void>.Continuation] = [:]

    private struct Connection {
        var reachability = FedManagementClient.Reachability()
        /// How often it could be reached anew. Each time is a session of its own.
        var sessions: UInt64 = 0

        var session: UInt64? { reachability.state == .ready ? sessions : nil }

        /// Whether that was news.
        mutating func note(isReachable: Bool) -> Bool {
            guard isReachable != (reachability.state == .ready) else { return false }
            reachability = .init(state: isReachable ? .ready : .closed, lastAnswer: .now)
            if isReachable { sessions += 1 }
            return true
        }
    }

    /// Whether it can be reached, for callers that can't wait for the actor.
    private let connection = Mutex(Connection())

    init(world: DemoWorld, computer: DemoWorld.Computer) {
        computerID = computer.key
        clock = world.clock
        delay = world.delay
        operations = world.operations(of: computer.id)
        // Its screens read at once whether it is connected.
        var play = DemoPlay(world: world, computer: computer.id)
        _ = play.goOn(to: world.clock.elapsed())
        self.play = play
        let isReachable = play.isReachable
        connection.withLock { _ = $0.note(isReachable: isReachable) }
    }

    deinit {
        timer?.task.cancel()
        arrivals.values.forEach { $0.cancel() }
        watches.values.forEach { $0.continuation.finish() }
        reachabilityObservers.values.forEach { $0.finish() }
    }

    /// Ends every watch, every reply on its way and all that is still to come.
    /// From then on it can't be reached.
    func stop() {
        isStopped = true
        timer?.task.cancel()
        timer = nil
        arrivals.values.forEach { $0.cancel() }
        arrivals = [:]
        endWatches()
        play.end()
        noteConnection()
        reachabilityObservers.values.forEach { $0.finish() }
        reachabilityObservers = [:]
    }

    // MARK: Calls

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await call(method: method, params: params, routedTo: nil)
    }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        try await call(method: method, params: params, routedTo: module)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: nil)
    }

    func callTracked(method: String, params: [String: any Sendable], module: String) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, routedTo: module)
    }

    private func callTracked(
        method: String, params: [String: any Sendable], routedTo module: String?
    ) async throws -> ManagementTrackedReply {
        do {
            return ManagementTrackedReply(body: try await call(method: method, params: params, routedTo: module), effect: nil)
        } catch FedFailure.catalogTargetUnavailable {
            // `FedManagementClient` marks this as never sent only in a tracked call.
            throw ManagementTrackedCallError(
                effect: nil, underlying: UndispatchedCallError(FedFailure.catalogTargetUnavailable))
        } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    private func call(method: String, params: [String: any Sendable], routedTo module: String?) async throws -> Data {
        let fields: FedJSONObject
        do {
            try Task.checkCancellation()
            fields = try FedJSONObject.snapshot(params)
        } catch {
            throw UndispatchedCallError(error)
        }
        let now = goOn()
        guard !isStopped, play.isReachable else { throw UndispatchedCallError(FedFailure.disconnected) }
        let (answer, news) = play.answer(method, fields.dictionary)
        tell(news)
        setTimer()
        if case .notOffered = answer { throw FedFailure.catalogTargetUnavailable }
        try await arrive(at: now + delay)
        guard case let .body(body) = answer else {
            // What a real computer says while its service is starting. The app
            // then knows that the change hasn't run.
            throw FedFailure.mutationNotSent(code: "fed_busy")
        }
        return try FedManagementClient.decodeReply(
            body: body, method: method, source: FedManagementClient.moduleSource(for: method, module: module))
    }

    /// Waits as long as a reply needs to the phone.
    private func arrive(at moment: Int64) async throws {
        guard delay > 0 else { return }
        lastID += 1
        let id = lastID
        let sleep = clock.sleep
        let arrival = Task { try await sleep(moment) }
        arrivals[id] = arrival
        defer { arrivals[id] = nil }
        do {
            try await withTaskCancellationHandler { try await arrival.value } onCancel: { arrival.cancel() }
        } catch {
            throw isStopped ? FedFailure.disconnected : error
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        _ = goOn()
        setTimer()
        // As with a real computer, only one that can be asked can say no.
        return isStopped || !play.isReachable || operations.contains(method)
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool {
        await isOperationAvailable(method)
    }

    // MARK: Watches

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        try await watch(method: method, params: params)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard let fields = try? FedJSONObject.snapshot(params) else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.invalidRequest)
        }
        _ = goOn()
        setTimer()
        guard !isStopped, play.isReachable else { throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost) }
        let call = play.call(method, fields.dictionary)
        guard let opening = play.opening(call) else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }

        lastID += 1
        let id = lastID
        let (events, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        let watch = Watch(call: call, method: method, continuation: continuation)
        opening.forEach { Self.send($0, to: watch) }
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(id) }
        }
        watches[id] = watch
        setTimer()
        return DemoWatch(events: events) { [weak self] in await self?.cancelWatch(id) }
    }

    private func forget(_ id: Int) {
        watches[id] = nil
        setTimer()
    }

    private func cancelWatch(_ id: Int) {
        guard let watch = watches.removeValue(forKey: id) else { return }
        Self.end(watch, ManagementWatchEnd.unsubscribed)
        setTimer()
    }

    private func endWatches() {
        let open = watches.values
        watches = [:]
        open.forEach { Self.end($0, ManagementWatchEnd.sessionLost) }
    }

    private static func end(_ watch: Watch, _ reason: String) {
        watch.continuation.yield(.ended(ManagementWatchEnd(reason: reason)))
        watch.continuation.finish()
    }

    private static func send(_ body: Data, to watch: Watch) {
        let isVerbatim = FedManagementClient.keepsServedKeys(watch.method)
        watch.continuation.yield(.notice(
            FedManagementWatch.normalised(body, verbatim: isVerbatim)))
    }

    private func tell(_ news: [DemoPlay.News]) {
        for one in news {
            switch one {
            case .unreachable: endWatches()
            case let .notice(call, body):
                for watch in watches.values where watch.call == call { Self.send(body, to: watch) }
            }
        }
    }

    // MARK: Time

    /// Plays everything that was due until now, and returns the moment.
    private func goOn() -> Int64 {
        let now = clock.elapsed()
        if !isStopped { tell(play.goOn(to: now)) }
        noteConnection()
        return now
    }

    private func noteConnection() {
        let isReachable = !isStopped && play.isReachable
        guard connection.withLock({ $0.note(isReachable: isReachable) }) else { return }
        reachabilityObservers.values.forEach { $0.yield() }
    }

    private func setTimer() {
        let nobodyLooks = watches.isEmpty && reachabilityObservers.isEmpty
        let due = isStopped || nobodyLooks ? nil : play.nextDue
        guard timer?.due != due else { return }
        timer?.task.cancel()
        timer = nil
        guard let due else { return }
        lastID += 1
        let id = lastID
        let sleep = clock.sleep
        timer = (id, due, Task { [weak self] in
            do { try await sleep(due) } catch { return }
            await self?.wake(id)
        })
    }

    private func wake(_ id: Int) {
        // One that was replaced can still wake up.
        guard timer?.id == id else { return }
        timer = nil
        _ = goOn()
        setTimer()
    }
}

/// It is part of the phone, so whenever it can be reached it is connected, on
/// the phone's own network. There is no session to end, no account behind it
/// and no other phone, so everything about those is empty or does nothing.
extension DemoComputer: PairedComputerClient {
    nonisolated var reachabilitySnapshot: FedManagementClient.Reachability { connection.withLock { $0.reachability } }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) -> AsyncStream<Void> {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Like a real computer's: the first tells how it is now.
        continuation.yield()
        guard !isStopped else { continuation.finish(); return changes }
        lastID += 1
        let id = lastID
        continuation.onTermination = { [weak self] _ in Task { await self?.forgetObserver(id) } }
        reachabilityObservers[id] = continuation
        _ = goOn()
        setTimer()
        return changes
    }

    private func forgetObserver(_ id: Int) {
        reachabilityObservers[id] = nil
        setTimer()
    }

    nonisolated func presenceSessionSerial() -> UInt64? { connection.withLock { $0.session } }
    func liveSessionSerial() -> UInt64? { presenceSessionSerial() }

    func sendingSession() -> SendingSession? {
        presenceSessionSerial().map { SendingSession(serial: $0, wakesSleeping: true) }
    }

    func reach() {}

    func connectionSnapshot() -> ComputerConnectionSnapshot {
        presenceSessionSerial() == nil ? .disconnected : .init(isReady: true, connectedVia: .lanDirect)
    }

    func diagnosticsReading() -> DiagnosticsComputerReading {
        DiagnosticsComputerReading(
            snapshot: connectionSnapshot(),
            readySession: presenceSessionSerial().map {
                DiagnosticsReadySession(serial: $0, transport: ObjectIdentifier(self), readyID: "")
            }, timings: DiagnosticsConnectionTimings(trace: nil, slowCalls: [], setup: nil, read: nil, change: nil))
    }

    func offersProfileOperation(_ method: String) -> Bool {
        _ = goOn()
        setTimer()
        return !isStopped && play.isReachable && operations.contains(method)
    }

    func presenceWatchAvailability() -> OperatorPresenceWatchAvailability { .notOffered }
    func openPresenceWatch() throws -> OperatorPresenceSubscription {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
    }

    func pairingBatchSession(confirmer name: String) -> PairingBatchSession? { nil }
    func accountDevices() -> [RdvRegistryRow] { [] }

    nonisolated var shareFactsChanged: AsyncStream<Void> { AsyncStream { $0.finish() } }
    func shareFacts() -> ShareDirectoryPublisher.Facts { .init() }
    func installedSessionUploadPayloadLimit(module: String) -> Int? { nil }

    /// The same pairing for as long as it lives.
    nonisolated var pushPairingGeneration: UUID { pairing }

    func disconnect(initiator: ConnectionLog.Initiator, cause: ConnectionLog.Cause) {}
    func disconnectForAccountDeletion() {}
    func networkPathDidChange() {}
    func acknowledgeReenrollment(enrollmentID: String) {}
}

private final class DemoWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>
    private let end: @Sendable () async -> Void

    init(events: AsyncStream<ManagementWatchEvent>, end: @escaping @Sendable () async -> Void) {
        self.events = events
        self.end = end
    }

    func cancel() async { await end() }
}

/// What one computer of the world says at a moment, and how that changes. It
/// has no clock: whoever plays it says how far the time has come.
struct DemoPlay: Sendable {
    enum Answer: Sendable, Equatable { case body(Data), notReady, notOffered }

    /// What open watches hear.
    enum News: Sendable, Equatable {
        case notice(call: String, body: Data)
        case unreachable
    }

    private typealias Params = [String: FedJSONValue]

    /// A `then` that isn't over. Those for the same call run one after the
    /// other, and only the first of them has a beginning.
    private struct Sequel {
        let call: String
        let params: Params
        var entries: ArraySlice<DemoWorld.Later>
        var begin: Int64?

        var due: Int64? {
            guard let begin, let next = entries.first else { return nil }
            return begin + next.after
        }
    }

    private let world: DemoWorld
    private let computer: String
    private var steps: ArraySlice<DemoWorld.Step>
    private let changes: [DemoWorld.Change]
    /// In the order of their changes.
    private var sequels: [Sequel] = []
    private(set) var isReachable = false
    /// How far the time has come, in milliseconds from the start.
    private var moment: Int64 = 0
    /// How often something has changed here.
    private var count = 0
    private var answers: [String: String] = [:]
    private var opens: [String: [String]] = [:]
    /// What holds because of the person, with the parameters of the call that
    /// has made it so.
    private var facts: [String: Params] = [:]
    /// The values of each list, already filled in.
    private var lists: [String: [Data]] = [:]
    private var lastNewID = 0
    /// How often each operation and thing was called.
    private var calls: [String: Int] = [:]

    init(world: DemoWorld, computer: String) {
        self.world = world
        self.computer = computer
        steps = world.steps.filter { $0.computer == computer }[...]
        changes = world.changes.filter { $0.computer == computer }
        add(world.lists[computer] ?? [:], [:])
    }

    /// How the index names a call: `ask.get ask_soup`, or only the operation.
    func call(_ method: String, _ params: [String: FedJSONValue]) -> String {
        let value = world.names[method].flatMap { params[$0] }
        switch value {
        case let .string(thing)?: return "\(method) \(thing)"
        case let .array(things)?:
            if things.count == 1, case let .string(thing)? = things.first { return "\(method) \(thing)" }
            return method
        default: return method
        }
    }

    // MARK: Time

    var nextDue: Int64? {
        [steps.first?.at, sequels.compactMap(\.due).min()].compactMap(\.self).min()
    }

    /// Plays everything up to this moment, each at its own, so a late look
    /// finds the same as one in time.
    mutating func goOn(to now: Int64) -> [News] {
        var news: [News] = []
        while let due = nextDue, due <= now {
            moment = due
            if let step = steps.first, step.at == due {
                steps.removeFirst()
                if let reachable = step.reachable {
                    isReachable = reachable
                    if !reachable { news.append(.unreachable) }
                }
                news += happens(step.effects, [:])
            } else if let index = sequels.firstIndex(where: { $0.due == due }), let entry = sequels[index].entries.popFirst() {
                let sequel = sequels[index]
                news += happens(entry.effects, sequel.params)
                if sequel.entries.isEmpty {
                    sequels.remove(at: index)
                    if let next = sequels.firstIndex(where: { $0.call == sequel.call }) { sequels[next].begin = due }
                }
            }
        }
        moment = max(moment, now)
        return news
    }

    /// Nothing follows any more.
    mutating func end() {
        steps = []
        sequels = []
    }

    // MARK: What it says

    mutating func answer(_ method: String, _ params: [String: FedJSONValue]) -> (Answer, [News]) {
        let call = call(method, params)
        let number = (calls[call] ?? 0) + 1
        calls[call] = number
        let change = changes.first { change in
            change.call == call && (change.nth ?? number) == number
                && change.when.allSatisfy { params[$0.key] == $0.value }
        }
        guard let change else {
            guard let file = answers[call] else { return (.notOffered, []) }
            return (.body(text(file)), [])
        }
        guard let reply = change.reply else { return (.notReady, []) }
        let news = happens(change.effects, params)
        if !change.then.isEmpty {
            let isFirst = !sequels.contains { $0.call == call }
            sequels.append(Sequel(call: call, params: params, entries: change.then[...], begin: isFirst ? moment : nil))
        }
        return (.body(text(reply, params)), news)
    }

    /// What a new watch begins with. Nil when the computer doesn't offer it.
    func opening(_ call: String) -> [Data]? {
        opens[call]?.map { text($0) }
    }

    private mutating func happens(_ effects: DemoWorld.Effects, _ params: Params) -> [News] {
        count += 1
        for fact in effects.ends { facts[fact] = nil }
        for fact in effects.makes { facts[fact] = params }
        add(effects.adds, params)
        answers.merge(effects.answers) { _, new in new }
        opens.merge(effects.opens) { _, new in new }
        var news: [News] = []
        for call in DemoWorld.inOrder(effects.notices.keys) {
            news += (effects.notices[call] ?? []).map { .notice(call: call, body: text($0, params)) }
        }
        for call in effects.tells {
            news += (opening(call) ?? []).map { .notice(call: call, body: $0) }
        }
        return news
    }

    private mutating func add(_ files: [String: [String]], _ params: Params) {
        for list in DemoWorld.inOrder(files.keys) {
            for file in files[list] ?? [] {
                guard let body = world.body(file) else { continue }
                if body.has("id") { lastNewID += 1 }
                let place = (lists[list]?.count ?? 0) + 1
                lists[list, default: []].append(fill(body, params, added: (place, "demo-\(lastNewID)")))
            }
        }
    }

    /// The file, or the one that takes its place now. The world has no circle
    /// of files that take each other's place, so this comes to an end.
    private func text(_ file: String, _ params: Params = [:]) -> Data {
        var (file, params) = (file, params)
        while let (fact, other) = world.instead[file]?.first(where: { facts[$0.fact] != nil }) {
            params.merge(facts[fact] ?? [:]) { _, new in new }
            file = other
        }
        return world.body(file).map { fill($0, params) } ?? Data()
    }

    private func fill(_ body: DemoBody, _ params: Params, added: (place: Int, id: String)? = nil) -> Data {
        var filled = Data()
        for piece in body.pieces {
            switch piece {
            case let .bytes(bytes): filled += bytes
            case let .mark(mark): filled += value(of: mark, params, added: added)
            }
        }
        return filled
    }

    private func value(of mark: [String], _ params: Params, added: (place: Int, id: String)?) -> Data {
        if let list = DemoBody.list(in: mark) {
            return Data("[".utf8) + Data((lists[list] ?? []).joined(separator: Data(",".utf8))) + Data("]".utf8)
        }
        switch (mark, added) {
        case (["count"], _): return Data(String(count).utf8)
        case (["now"], _): return Data(String(world.startsAt + moment).utf8)
        // The demo's phone never has an account.
        case (["phone"], _): return Data("null".utf8)
        case (["n"], let added?): return Data(String(added.place).utf8)
        case (["id"], let added?): return Data("\"\(added.id)\"".utf8)
        default:
            let value = mark.dropFirst().reduce(mark.first.flatMap { params[$0] }) { value, name in
                guard case let .object(members)? = value else { return nil }
                return members[name]
            }
            // The parameters were checked when the call came in, so each can be written.
            return value.flatMap { try? JSONEncoder().encode($0) } ?? Data("null".utf8)
        }
    }
}
