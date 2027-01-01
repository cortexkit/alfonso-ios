import Foundation
import SignedKit
import SubcFed

protocol MailConnection: AnyObject, ModuleRoutingClient, ManagementCatalogSource {
    nonisolated func presenceSessionSerial() -> UInt64?
    func mailOffers() async -> MailOffers?
    func callMailReview(params: [String: any Sendable], module: String, session: UInt64) async throws -> Data
    func callTracked(method: FedOperation, params: [String: any Sendable], module: String, mailSession: UInt64,
                     atWrite: @escaping @Sendable (_ stillInstalled: Bool) -> Bool) async throws -> ManagementTrackedReply
}

struct MailOffers: Equatable, Sendable {
    let session: UInt64
    let parts: [MailPage.Part]
}

extension FedManagementClient: MailConnection {
    func mailOffers() async -> MailOffers? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        return .init(session: serial, parts: MailWire.parts.map { part in
            let operations = MailWire.operations(on: part).map(\.rawValue).filter {
                (try? catalog.lookupOperation(moduleID: part, method: $0))?.confirm == false
            }
            return .init(id: part, operations: operations, features: catalog.provides(moduleID: part).sorted())
        })
    }
}

@MainActor
protocol MailHands {
    func ask(_ ask: MailPage.Ask, on client: any MailConnection, computerKey: String, session: UInt64,
             mayLeave: @escaping @Sendable () -> Bool) async -> MailPage.Answer
    func watch(_ watch: MailPage.Watch, on client: any MailConnection, changed: @MainActor () -> Void) async
    func standing(on computerKey: String) -> ApprovalStanding.Standing
    func kept(for fonso: String) async -> String?
    func keep(_ text: String?, for fonso: String)
    func retain(only fonsos: Set<String>)
    func clear()
}

struct AppMailHands: MailHands {
    let standings: ApprovalStandings
    let lists: MailLists

    func ask(_ ask: MailPage.Ask, on client: any MailConnection, computerKey: String, session: UInt64,
             mayLeave: @escaping @Sendable () -> Bool) async -> MailPage.Answer {
        guard let (operation, params) = MailWire.request(operation: ask.operation, part: ask.part, body: ask.body, watch: false),
              client.presenceSessionSerial() == session, mayLeave(), !Task.isCancelled else { return .notSent }
        do {
            let body: Data
            if MailWire.changes.contains(operation) {
                let change = operation == .mailCommit
                    ? CheckedChanges.Change(computer: computerKey, session: session, module: ask.part, codes: MailWire.questions, isShown: ask.checks) : nil
                let dispatch = CheckedDispatch(change)
                body = try await dispatch.follow {
                    try await client.callTracked(method: operation, params: params, module: ask.part, mailSession: session) { stillInstalled in
                        dispatch.allows(stillInstalled && mayLeave() && client.presenceSessionSerial() == session)
                    }.body
                }
            } else if operation == .mailPrepare {
                body = try await client.callMailReview(params: params, module: ask.part, session: session)
            } else {
                body = try await client.call(method: operation.rawValue, params: params, module: ask.part)
            }
            return MailWire.answer(body)
        } catch { return MailWire.answer(error) }
    }

    func watch(_ watch: MailPage.Watch, on client: any MailConnection, changed: @MainActor () -> Void) async {
        guard let (operation, params) = MailWire.request(operation: watch.operation, part: watch.part, body: watch.body, watch: true),
              let open = try? await client.watch(method: operation.rawValue, params: params, module: watch.part) else { return }
        if !Task.isCancelled {
            changed()
            for await event in open.events {
                guard case .notice = event, !Task.isCancelled else { break }
                changed()
            }
        }
        await open.cancel()
    }

    func standing(on computerKey: String) -> ApprovalStanding.Standing { standings.owners[computerKey]?.standing ?? .notKnown }
    func kept(for fonso: String) async -> String? { await lists.text(for: fonso) }
    func keep(_ text: String?, for fonso: String) { lists.keep(text, for: fonso) }
    func retain(only fonsos: Set<String>) { lists.retain(only: fonsos) }
    func clear() { lists.clear() }
}
