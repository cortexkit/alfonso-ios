import AlfonsoBase
import Foundation
import os
import SignedKit
import SubcFed

/// A paired connection as the Catalog sees it. Looking at what it offers never starts a connection.
protocol CatalogConnection: AnyObject, ManagementCatalogSource {
    /// Nil without an open connection.
    func catalogOffers() async -> CatalogOffers?
    func reach() async
}

/// What a computer lets this phone do about packages.
struct CatalogOffers: Equatable, Sendable {
    /// Another number is another connection, also with the same offers.
    let session: UInt64
    /// It makes a review and installs what was approved.
    var reviews = false
    var changesSwitch = false
}

extension FedManagementClient: CatalogConnection {
    func catalogOffers() async -> CatalogOffers? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        func offers(_ operation: FedOperation) -> Bool {
            let method = operation.rawValue
            return (try? catalog.lookupOperation(moduleID: Self.moduleSource(for: method).moduleID, method: method))?.confirm == false
        }
        return .init(session: serial,
                     reviews: [.catalogReviewPrepare, .catalogReviewGet, .catalogReviewStatus, .catalogReviewApplyChecked].allSatisfy(offers),
                     changesSwitch: offers(.catalogAutoUpdatesSet))
    }
}

/// What the shared rules for the Catalog can't do themselves. Everything but a watch ends once.
protocol CatalogHands: Sendable {
    /// Asks the public registry, without anything about the person, the phone or a computer.
    func fetch(_ fetch: CatalogRules.Fetch) async -> CatalogRules.FetchEnd
    /// Asks a computer something that changes nothing there.
    func read(_ ask: CatalogRules.Ask, at computer: any CatalogConnection) async -> CatalogRules.ReadEnd
    /// Asks a computer to change something, once. A lost answer is looked for, and the call never goes again. `mayLeave` is asked right before it
    /// leaves.
    func change(_ call: CatalogRules.Call, at computer: any CatalogConnection, mayLeave: @escaping @Sendable () -> Bool) async -> CatalogRules.CallEnd
    /// Comes back when the watch has ended, or at once when it couldn't be opened.
    func watch(_ watch: CatalogRules.Watch, at computer: any CatalogConnection, notice: @MainActor (Data) -> Void) async
    /// Whether this phone can sign at that computer, now and each time that it changes.
    @MainActor func signing(on computer: String) -> AsyncStream<ApprovalMachine.SigningHere>
    /// Asks who is there, once, for one signature.
    @MainActor func sign(_ bytes: Data, reason: String, on computer: String) async -> ApprovalMachine.SignEnd
    /// For the app's own record. It holds no word of an answer.
    func note(_ unexpected: CatalogRules.Unexpected)
}

/// The hands of the shared rules for the Catalog in this app.
struct AppCatalogHands: CatalogHands {
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "catalog")

    /// Nil in the demo, which asks nobody.
    let registry: CatalogPublicClient?
    /// Nil where nothing can be signed.
    let keys: ApprovalKeys?

    func fetch(_ fetch: CatalogRules.Fetch) async -> CatalogRules.FetchEnd {
        await registry?.answer(to: fetch.path, within: .milliseconds(fetch.longestMs)) ?? .noAnswer
    }

    func read(_ ask: CatalogRules.Ask, at computer: any CatalogConnection) async -> CatalogRules.ReadEnd {
        guard ask.service == .entorhinal else { return .noAnswer }
        // Otherwise a computer that Home shows as connected would stand here as one that doesn't answer.
        func read() async -> CatalogRules.ReadEnd {
            await RuleManagement.read(computer, method: ask.operation.wireName, params: ask.params, notOffered: .refused(code: "not_exposed"))
        }
        // The lists are read by themselves, so they let go first what the person waits for.
        return ask.operation == .installed ? await ManagementReadPriority.withBackground { await read() } : await read()
    }

    func change(_ call: CatalogRules.Call, at computer: any CatalogConnection,
                mayLeave: @escaping @Sendable () -> Bool) async -> CatalogRules.CallEnd {
        guard call.service == .entorhinal else { return .notSent }
        let end = await RuleManagement.change(computer, method: call.operation.wireName, params: call.params,
                                              timeout: .milliseconds(call.longestMs), dispatchAllowed: mayLeave)
        return .init(end)
    }

    func watch(_ watch: CatalogRules.Watch, at computer: any CatalogConnection, notice: @MainActor (Data) -> Void) async {
        guard watch.service == .entorhinal, let params = RuleManagement.object(watch.params),
              let open = try? await computer.watch(method: watch.operation.wireName, params: params) else { return }
        for await event in open.events {
            guard case let .notice(body) = event else { break }
            await notice(body)
        }
        await open.cancel()
    }

    func signing(on computer: String) -> AsyncStream<ApprovalMachine.SigningHere> {
        let (states, tell) = AsyncStream.makeStream(of: ApprovalMachine.SigningHere.self, bufferingPolicy: .bufferingNewest(1))
        guard let keys else {
            tell.yield(.not(why: .notAccepted))
            return states
        }
        let task = Task { await keys.follow(computer) { tell.yield($0) } }
        tell.onTermination = { _ in task.cancel() }
        return states
    }

    func sign(_ bytes: Data, reason: String, on computer: String) async -> ApprovalMachine.SignEnd {
        await keys?.sign(bytes, reason: reason, on: computer).end ?? .keyGone
    }

    func note(_ unexpected: CatalogRules.Unexpected) {
        Self.log.error("an answer about packages couldn't be read: \(unexpected.part, privacy: .public)")
    }
}

private extension CatalogRules.CallEnd {
    init(_ end: PermissionRules.CallEnd) {
        self = switch end {
        case let .answer(body): .answer(body: body)
        case let .refused(code, detail): .refused(code: code, detail: detail)
        case .notSent: .notSent
        case .notKnown: .notKnown
        }
    }
}
