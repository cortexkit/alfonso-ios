import Foundation
import Observation

/// A read-only visit. The projection never supplies a client for a change.
@MainActor @Observable
final class UnifiedSignInsModel: Hashable {
    struct Source: Sendable {
        let computer: SignInsComputer
        let client: any ManagementClient

        var identity: SourceIdentity {
            let fed = client as? FedManagementClient
            return .init(key: computer.key, client: fed.map { ObjectIdentifier($0) }, pairing: fed?.pushPairingGeneration)
        }
    }

    struct SourceIdentity: Hashable, Sendable {
        let key: String
        let client: ObjectIdentifier?
        let pairing: UUID?
    }

    struct Scope {
        struct Identity: Hashable {
            let account: String
            let accountVisit: ObjectIdentifier
            let sources: Set<SourceIdentity>

            func requiring(_ keys: Set<String>) -> Self {
                Self(account: account, accountVisit: accountVisit, sources: Set(sources.filter { keys.contains($0.key) }))
            }

            func includes(_ required: Self) -> Bool {
                account == required.account && accountVisit == required.accountVisit && required.sources.isSubset(of: sources)
            }
        }

        let account: String
        let accountVisit: ObjectIdentifier
        let sources: [Source]

        var identity: Identity { Identity(account: account, accountVisit: accountVisit, sources: Set(sources.map(\.identity))) }
    }

    struct RowIdentity: Hashable, Sendable {
        let computerKey: String
        private let id: Data
        private let incarnation: Data
        private let home: Data?

        init(computerKey: String, row: SignInRow) {
            self.computerKey = computerKey
            id = Data(row.id.utf8)
            incarnation = Data(row.incarnation.utf8)
            home = row.homeComputer.map { Data($0.utf8) }
        }

        func hasSameID(as row: SignInRow) -> Bool { id.elementsEqual(row.id.utf8) }

        func matches(_ row: SignInRow) -> Bool {
            hasSameID(as: row) && incarnation.elementsEqual(row.incarnation.utf8) && home == row.homeComputer.map { Data($0.utf8) }
        }
    }

    struct RowBinding: Hashable {
        let scope: Scope.Identity
        let row: RowIdentity
    }

    struct EntryID: Hashable {
        let scope: Scope.Identity
        let rows: Set<RowIdentity>
    }

    private enum Read<Value: Sendable>: Sendable {
        case answer(Value), offline, incomplete(Trouble.Causes? = nil), phoneAccessOff

        var value: Value? { if case let .answer(value) = self { value } else { nil } }
        /// Why the computer didn't give the whole answer.
        var causes: Trouble.Causes? { if case let .incomplete(causes) = self { causes } else { nil } }
        var isOffline: Bool { if case .offline = self { true } else { false } }
        var isPhoneAccessOff: Bool { if case .phoneAccessOff = self { true } else { false } }
    }

    private struct Answer: Sendable {
        let signIns: Read<SignInList>
        let services: Read<ConnectionsWire.Overview>
        /// The computer offers neither because it hasn't confirmed this app.
        let appNotConfirmed: Bool

        var isOffline: Bool { signIns.isOffline && services.isOffline }

        /// What is missing stays, and the reason follows it: the vault's for its sign-ins and keys, or else that of Service Connections.
        func incomplete(on computer: String) -> TroubleNote {
            let text = SignInsWords.sourceIncomplete(computer)
            let reason = signIns.causes.map { ($0, SignInsWire.moduleID) } ?? services.causes.map { ($0, ConnectionWire.moduleID) }
            return TroubleNote(text, reason.map { .init(causes: $0.0, module: $0.1, computer: computer, lead: text + " ") })
        }

        /// Whether the services were read completely, whatever became of the
        /// vault's sign-ins and keys.
        var servicesAreWhole: Bool {
            guard let overview = services.value else { return false }
            return !overview.hasUnreadableRows && !overview.hasUnreadableSearchRows
                && Set(overview.connections.map { Data($0.id.utf8) }).count == overview.connections.count
        }

        var isIncomplete: Bool {
            guard let list = signIns.value, let overview = services.value else { return true }
            let ids = list.rows.map { Data($0.id.utf8) }
            let services = overview.connections.map { Data($0.id.utf8) }
            return list.unreadable > 0 || overview.hasUnreadableRows || overview.hasUnreadableSearchRows
                || Set(ids).count != ids.count || Set(services).count != services.count
        }
    }

    private let currentScope: () -> Scope
    private var loadedScope: Scope.Identity?
    private var answers: [String: Answer] = [:]
    private var reading: Set<String> = []
    @ObservationIgnored private var readID = UUID()
    private(set) var projection = SignInsProjection([])
    private(set) var revision = UUID()

    init(currentScope: @escaping () -> Scope) { self.currentScope = currentScope }

    nonisolated static func == (lhs: UnifiedSignInsModel, rhs: UnifiedSignInsModel) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var scope: Scope { currentScope() }
    var isCurrent: Bool { scope.identity == loadedScope }
    var isRefreshing: Bool { !reading.isEmpty }
    var isLoading: Bool { scope.sources.contains { !isCurrent || answers[$0.computer.key] == nil } }
    var isEmpty: Bool {
        isCurrent && !scope.sources.isEmpty && !isLoading && !isRefreshing && issues.isEmpty
            && projection.entries.isEmpty && projection.standaloneServices.isEmpty
    }

    /// What is missing from the list, one or two sentences a computer.
    var issues: [TroubleNote] {
        guard isCurrent else { return [] }
        return scope.sources.flatMap { source -> [TroubleNote] in
            guard let answer = answers[source.computer.key], answer.isIncomplete else { return [] }
            let name = source.computer.name
            if answer.signIns.isPhoneAccessOff {
                return [TroubleNote(SignInsWords.phoneAccessOff(name))] + (answer.servicesAreWhole ? [] : [answer.incomplete(on: name)])
            }
            if answer.appNotConfirmed { return [TroubleNote(UnconfirmedAppWords.sentence(name))] }
            return [answer.isOffline ? TroubleNote(SignInsWords.sourceOffline(name)) : answer.incomplete(on: name)]
        }
    }

    /// Whether reading again can bring something that is missing now.
    var canRetry: Bool {
        isCurrent && scope.sources.contains { source in
            guard let answer = answers[source.computer.key], answer.isIncomplete else { return false }
            return !(answer.signIns.isPhoneAccessOff && answer.servicesAreWhole)
        }
    }

    func reload() async {
        let scope = scope
        let identity = scope.identity
        let scopeChanged = loadedScope != identity
        if scopeChanged {
            let previous = loadedScope
            answers = answers.filter { key, _ in
                let source = identity.requiring([key])
                return !source.sources.isEmpty && previous?.includes(source) == true
            }
            loadedScope = identity
            publish(scope)
        }
        // Keep the last drawing during a refresh, but it may not open a destination.
        let batch = UUID()
        readID = batch
        revision = UUID()
        let sources = scope.sources.filter { !scopeChanged || answers[$0.computer.key] == nil }
        reading = Set(sources.map(\.computer.key))
        await withTaskGroup(of: (String, Answer).self) { group in
            for source in sources {
                group.addTask { (source.computer.key, await Self.read(source.client)) }
            }
            for await (key, answer) in group {
                guard !Task.isCancelled, readID == batch, isCurrent else { group.cancelAll(); return }
                answers[key] = answer
                reading.remove(key)
                publish(self.scope)
            }
        }
    }

    /// Reads a computer's list again when its connected services have changed, for as long as the calling task runs. It follows a `reload`.
    /// What is listed stays and can be used until the new answer is here.
    func follow(retry: Duration = .seconds(60), gap: Duration = .seconds(5)) async {
        let batch = readID
        await withTaskGroup(of: Void.self) { group in
            for source in scope.sources {
                group.addTask { await self.follow(source, batch: batch, retry: retry, gap: gap) }
            }
        }
    }

    private func follow(_ source: Source, batch: UUID, retry: Duration, gap: Duration) async {
        let key = source.computer.key
        // An answer without one is from a Service Connections that doesn't tell about changes, or there is none.
        while !Task.isCancelled, readID == batch, let held = answers[key]?.services.value?.digest {
            let opened = ContinuousClock.now
            if let watch = try? await source.client.watch(method: FedOperation.connectionsWatch.rawValue, params: ["digest": held]) {
                for await event in watch.events {
                    guard case let .notice(body) = event, !Task.isCancelled, readID == batch else { break }
                    let news = (try? JSONDecoder().decode(Changed.self, from: body))?.digest
                    guard news != answers[key]?.services.value?.digest else { continue }
                    let answer = await ManagementReadPriority.withBackground { await Self.read(source.client) }
                    guard !Task.isCancelled, readID == batch, isCurrent else { break }
                    // The person didn't ask for this read. If half of the answer is missing, the rows from before stay.
                    if answer.signIns.value != nil, answer.services.value != nil {
                        answers[key] = answer
                        publish(scope)
                    }
                    try? await Task.sleep(for: gap)
                }
                await watch.cancel()
            }
            // Tried again at once, a computer that refuses or has gone would be asked without end.
            if ContinuousClock.now - opened < retry { try? await Task.sleep(for: retry) }
        }
    }

    private struct Changed: Decodable { let digest: String }

    func entryID(_ entry: SignInsProjection.Entry) -> EntryID? {
        guard let loadedScope else { return nil }
        let rows = Set(entry.sources.map(Self.rowIdentity))
        return EntryID(scope: loadedScope.requiring(Set(rows.map(\.computerKey))), rows: rows)
    }

    func entry(_ id: EntryID) -> SignInsProjection.Entry? {
        let scope = scope
        guard scope.identity.includes(id.scope), loadedScope?.includes(id.scope) == true,
              !id.rows.isEmpty, id.rows.allSatisfy({ identity in
            guard let list = answers[identity.computerKey]?.signIns.value else { return false }
            let rows = list.rows.filter { identity.hasSameID(as: $0) }
            return rows.count == 1 && rows.first.map { identity.matches($0) } == true
        }) else { return nil }
        // A later reply may add proven sources to the group. It cannot replace
        // any row the person opened, or make an ambiguous original row usable.
        let currentProjection = scope.identity == loadedScope ? projection : makeProjection(scope)
        let matches = currentProjection.entries.filter { entry in
            id.rows.isSubset(of: Set(entry.sources.map(Self.rowIdentity)))
        }
        return matches.count == 1 ? matches.first : nil
    }

    func openEntry(_ id: EntryID, revision: UUID) -> SignInsRoute? {
        guard self.revision == revision, reading.isDisjoint(with: id.rows.map(\.computerKey)), let entry = entry(id) else { return nil }
        if entry.services.isEmpty, entry.sources.count == 1, let source = entry.sources.first,
           let route = manage(source, revision: revision) { return route }
        return .entry(self, id)
    }

    func manage(_ source: SignInsProjection.SignInSource, revision: UUID) -> SignInsRoute? {
        guard self.revision == revision, let loadedScope, canManage(source) else { return nil }
        let row = Self.rowIdentity(source)
        let required = loadedScope.requiring([source.computer.key])
        return .signIn(computerKey: source.computer.key, rowID: source.row.id, binding: RowBinding(scope: required, row: row))
    }

    func canManage(_ source: SignInsProjection.SignInSource) -> Bool {
        guard !reading.contains(source.computer.key), let list = answers[source.computer.key]?.signIns.value else { return false }
        guard let required = loadedScope?.requiring([source.computer.key]), !required.sources.isEmpty,
              scope.identity.includes(required) else { return false }
        let rows = list.rows.filter { $0.id.utf8.elementsEqual(source.row.id.utf8) }
        return rows.count == 1 && rows.first == source.row && rows.first.map { Self.rowIdentity(source).matches($0) } == true
    }

    func openService(_ source: SignInsProjection.ServiceSource, revision: UUID) -> ConnectionsRoute? {
        guard accepts(revision, keys: [source.computer.key]), canOpenService(source) else { return nil }
        return .listedConnection(source.listing)
    }

    func canOpenService(_ source: SignInsProjection.ServiceSource) -> Bool {
        let key = source.computer.key
        let sources = scope.sources.filter { $0.computer.key == key }
        guard isCurrent, !reading.contains(key), sources.count == 1,
              sources[0].computer.key.utf8.elementsEqual(key.utf8),
              let overview = answers[key]?.services.value else { return false }
        let rows = ConnectionListing.rows(computerID: key, in: overview).filter { $0.id == source.listing.key }
        return rows.count == 1 && rows.first.map {
            $0.connection.state == source.connection.state && $0.listing == source.listing
        } == true
    }

    private func accepts(_ value: UUID, keys: [String]) -> Bool {
        isCurrent && revision == value && reading.isDisjoint(with: keys)
    }

    private func publish(_ scope: Scope) {
        projection = makeProjection(scope)
        revision = UUID()
    }

    private func makeProjection(_ scope: Scope) -> SignInsProjection {
        let current = scope.identity
        return SignInsProjection(scope.sources.map { source in
            let required = current.requiring([source.computer.key])
            let answer = loadedScope?.includes(required) == true ? answers[source.computer.key] : nil
            return .init(computer: source.computer, signIns: answer?.signIns.value, overview: answer?.services.value)
        })
    }

    private nonisolated static func rowIdentity(_ source: SignInsProjection.SignInSource) -> RowIdentity {
        RowIdentity(computerKey: source.computer.key, row: source.row)
    }

    private nonisolated static func read(_ client: any ManagementClient) async -> Answer {
        async let signIns = readSignIns(client)
        async let services = readServices(client)
        let (list, overview) = await (signIns, services)
        let unanswered = list.value == nil && !list.isPhoneAccessOff && overview.value == nil
        return Answer(signIns: list, services: overview,
                      appNotConfirmed: unanswered && client.ownProofReading?.leavesAppUnconfirmed == true)
    }

    private nonisolated static func readSignIns(_ client: any ManagementClient) async -> Read<SignInList> {
        do { return .answer(try await SignInsClient(client: client).list()) }
        catch let refusal as SignInRefusal { return refusal.code == .phoneAccessOff ? .phoneAccessOff : .incomplete(refusal.causes) }
        catch {
            return SignInRefusal(error: error)?.code == .phoneAccessOff ? .phoneAccessOff : readFailure(error)
        }
    }

    private nonisolated static func readServices(_ client: any ManagementClient) async -> Read<ConnectionsWire.Overview> {
        let request = ConnectionWire.Request.overview
        guard await client.isOperationAvailable(request.method), !Task.isCancelled else { return .incomplete() }
        let data: Data
        do { data = try await client.call(method: request.method, params: request.checkedParams()) }
        catch { return readFailure(error) }
        guard let overview = try? JSONDecoder().decode(ConnectionsWire.Overview.self, from: data) else { return .incomplete() }
        return .answer(overview)
    }

    private nonisolated static func readFailure<Value: Sendable>(_ error: any Error) -> Read<Value> {
        if error is ManagementCallError || error.managementCode != nil { return .incomplete(Trouble.Causes(refusal: error)) }
        return .offline
    }
}
