import Foundation
import SignedKit
import SubcFed
import UIKit

protocol BotLinksConnection: AnyObject, ManagementClient {
    nonisolated func presenceSessionSerial() -> UInt64?
    func botLinksOffers() async -> BotLinksOffers?
    func botLinksConnectionChanges() async -> AsyncStream<Void>
    func reach() async
    func callBotLinksRead(_ method: FedOperation, params: [String: any Sendable], session: UInt64) async throws -> Data
    func callBotLinksChange(_ change: BotLinksWire.Change, session: UInt64,
                            atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply
    func callBotKeyRemoval(params: [String: any Sendable], session: UInt64,
                           atWrite: @escaping @Sendable (Bool) -> Bool) async throws -> ManagementTrackedReply
    func watchBotLinks(session: UInt64) async throws -> any ManagementWatch
}

struct BotLinksOffers: Equatable, Sendable {
    let session: UInt64
    let github: Bool
    let chats: Bool
    let watch: Bool
    let takeBack: Bool

    var anyPage: Bool { github || chats }
}

extension FedManagementClient: BotLinksConnection {
    func botLinksOffers() async -> BotLinksOffers? {
        guard let serial = presenceSessionSerial(), let session = await installedPairingSession(),
              let catalog = try? await session.fed.appliedCatalog(), presenceSessionSerial() == serial else { return nil }
        func offers(_ op: FedOperation) -> Bool {
            guard let module = BotLinksWire.modules[op.rawValue] else { return false }
            return (try? catalog.lookupOperation(moduleID: module, method: op.rawValue))?.confirm == false
        }
        let chats = catalog.provides(moduleID: "wernicke").contains("chat-bots.page/v1") && offers(FedOperation.chatBotsList)
        return BotLinksOffers(session: serial, github: offers(FedOperation.githubBot), chats: chats,
                              watch: chats && offers(.chatBotsWatch),
                              takeBack: catalog.provides(moduleID: "claustrum").contains("key-take-back/v1"))
    }

    func botLinksConnectionChanges() -> AsyncStream<Void> {
        reachabilityChanges(includeSessionReplacements: true, includeCatalogChanges: true)
    }

    func watchBotLinks(session: UInt64) async throws -> any ManagementWatch {
        guard presenceSessionSerial() == session, let installed = await installedPairingSession() else {
            throw ManagementDispatchVeto()
        }
        return try await openWatch(on: installed.fed, method: FedOperation.chatBotsWatch.rawValue, params: [:],
                                   routedTo: "wernicke") { [weak self] in
            self?.presenceSessionSerial() == session && self?.pairingLifetime.isCurrent == true && !Task.isCancelled
        }
    }
}

@MainActor
protocol BotLinksHands {
    func offers(on client: any BotLinksConnection) async -> BotLinksOffers?
    func read(_ operation: FedOperation, fonso: String, on client: any BotLinksConnection, session: UInt64) async -> BotLinks.Heard
    func watch(on client: any BotLinksConnection, session: UInt64, ready: @MainActor () -> Void,
               changed: @MainActor () -> Void) async
    func send(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
              mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer
    func sendIfDispatched(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
                          mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer?
    func keyLabels(_ provider: String, on client: any BotLinksConnection) async -> [String]?
    func save(_ save: BotLinks.Save, material: @MainActor () -> SealedKey.Material?, computer: String, on client: any BotLinksConnection,
              mayLeave: @escaping @Sendable () -> Bool) async -> BotTokenDeposit
    func delete(_ id: String, on client: any BotLinksConnection, mayLeave: @escaping @Sendable () -> Bool) async -> Bool
    func open(_ address: String) async -> Bool
}

extension BotLinksHands {
    func sendIfDispatched(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
                          mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer? {
        guard mayLeave() else { return nil }
        return await self.send(send, on: client, session: session, mayLeave: mayLeave)
    }
}

enum BotTokenDeposit: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case saved(BotLinks.Saved)
    case refused(KeyDepositClient.Refusal)
    case invalidField(String)
    case invalidInput, setupRequired, notSent, unconfirmed

    var description: String { String(describing: Self.self) }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

struct AppBotLinksHands: BotLinksHands {
    var loadKey: () throws -> SecretDepositKey? = { try SecretPhoneKeyStore.device.existingDeposit() }

    func offers(on client: any BotLinksConnection) async -> BotLinksOffers? {
        await client.botLinksOffers()
    }

    func read(_ operation: FedOperation, fonso: String, on client: any BotLinksConnection, session: UInt64) async -> BotLinks.Heard {
        let params = operation == .githubBot ? ["agent_id": fonso] : [:]
        guard let body = try? await client.callBotLinksRead(operation, params: params, session: session) else { return .noAnswer }
        return BotLinksWire.heard(body)
    }

    func watch(on client: any BotLinksConnection, session: UInt64, ready: @MainActor () -> Void,
               changed: @MainActor () -> Void) async {
        guard let watch = try? await client.watchBotLinks(session: session) else { return }
        if !Task.isCancelled && client.presenceSessionSerial() == session {
            ready()
            for await event in watch.events {
                guard case .notice = event, !Task.isCancelled, client.presenceSessionSerial() == session else { break }
                changed()
            }
        }
        await watch.cancel()
    }

    func send(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
              mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer {
        await sendIfDispatched(send, on: client, session: session, mayLeave: mayLeave) ?? .lost
    }

    func sendIfDispatched(_ send: BotLinks.Send, on client: any BotLinksConnection, session: UInt64,
                          mayLeave: @escaping @Sendable () -> Bool) async -> BotLinks.Answer? {
        guard let computer = client.computerID, let change = BotLinksWire.Change(send),
              mayLeave(), !Task.isCancelled else { return nil }
        let dispatch = CheckedDispatch(change.check.map {
            .init(computer: computer, session: session, module: change.module, codes: [$0])
        })
        do {
            let reply = try await dispatch.follow {
                try await client.callBotLinksChange(change, session: session) { installed in
                    dispatch.allows(installed && mayLeave() && client.presenceSessionSerial() == session)
                }
            }
            return BotLinksWire.answer(reply.body)
        } catch {
            if error is ManagementDispatchVeto { return nil }
            if case .didNotRun = CallEnd(error) { return nil }
            return BotLinksWire.answer(error)
        }
    }
}

extension AppBotLinksHands {
    func keyLabels(_ provider: String, on client: any BotLinksConnection) async -> [String]? {
        guard let list = try? await SignInsClient(client: client).list(), list.unreadable == 0 else { return nil }
        return list.rows.compactMap { $0.providerID == provider ? $0.label : nil }
    }

    func save(_ save: BotLinks.Save, material: @MainActor () -> SealedKey.Material?, computer: String, on client: any BotLinksConnection,
              mayLeave: @escaping @Sendable () -> Bool) async -> BotTokenDeposit {
        guard mayLeave(), !Task.isCancelled, client.computerID == computer else { return .notSent }
        let clientDeposit = KeyDepositClient(management: client)
        let target: SecretDepositTarget
        do { target = try await clientDeposit.depositTarget(computerID: computer) }
        catch is KeyDepositClient.Unreachable { return .notSent }
        catch { return .setupRequired }
        guard mayLeave(), !Task.isCancelled else { return .notSent }
        guard let key = try? loadKey() else { return .setupRequired }
        guard let prepared = try? prepare(save, target: target, material: material, key: key) else { return .invalidInput }
        // The target key and the deposit recipient belong to the same computer.
        // Account vault placement doesn't decide where a bot's token goes.
        let result = await clientDeposit.depositWithReceipt(prepared) { mayLeave() && !Task.isCancelled }
        let resolved: KeyDepositClient.ReceiptOutcome
        if case .other(.checkable(let effect)) = result, mayLeave(), !Task.isCancelled {
            resolved = await clientDeposit.checkReceipt(effect: effect)
        } else {
            resolved = result
        }
        switch resolved {
        case .saved(let id, let incarnation):
            let takeBack = await offers(on: client)?.takeBack == true
            return .saved(.init(id: id, incarnation: takeBack ? incarnation : nil))
        case .invalidField(let field): return .invalidField(field)
        case .other(.refused(let cause)): return .refused(cause)
        case .other(.notSent): return .notSent
        default: return .unconfirmed
        }
    }

    private func prepare(_ save: BotLinks.Save, target: SecretDepositTarget, material: () -> SealedKey.Material?,
                         key: SecretDepositKey) throws -> SealedKey.Prepared {
        guard let input = material() else { throw SealedKey.Fault.blankField }
        return try SealedKey.prepare(target: target, provider: save.provider, label: save.label, material: input, sender: key)
    }

    func delete(_ id: String, on client: any BotLinksConnection, mayLeave: @escaping @Sendable () -> Bool) async -> Bool {
        guard mayLeave(), let list = try? await SignInsClient(client: client).list() else { return false }
        guard let row = list.rows.first(where: { $0.id == id }) else { return list.unreadable == 0 }
        return await Self.removeShownKey(row, on: client, mayLeave: mayLeave) == .done
    }

    static func removeShownKey(_ row: SignInRow, on client: any BotLinksConnection,
                               mayLeave: @escaping @Sendable () -> Bool) async -> SignInChangeResult {
        guard let computer = client.computerID, let session = client.presenceSessionSerial(), mayLeave() else { return .stale }
        let dispatch = CheckedDispatch(.init(computer: computer, session: session, module: "claustrum",
                                             codes: ["ask_delete_everywhere", "ask_delete_here"]))
        let result = await SignInsClient(client: client).send(row.remove, dispatchAllowed: mayLeave) { method, params in
            guard method == FedOperation.manageRemove.rawValue else { throw ManagementDispatchVeto() }
            return try await client.callBotKeyRemoval(params: params, session: session) { installed in
                dispatch.allows(installed && mayLeave() && client.presenceSessionSerial() == session && !Task.isCancelled)
            }
        }
        if case .failed = result { dispatch.end(isKnown: false) } else { dispatch.end() }
        return result
    }

    func open(_ address: String) async -> Bool {
        guard let url = URL(string: address), url.scheme == "https", url.host() != nil else { return false }
        return await UIApplication.shared.open(url)
    }
}
