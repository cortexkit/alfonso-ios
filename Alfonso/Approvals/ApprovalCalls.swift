import Foundation
import SignedKit
import SubcFed

/// The calls of an approval page to the request's computer: it's read, its text is opened, and an answer goes out once.
struct ApprovalCalls: Sendable {
    typealias Rules = ApprovalMachine

    /// Nil when this phone isn't paired with that computer any more.
    let client: @Sendable (_ computer: String) async -> (any ManagementClient)?
    /// The computer's own clock, which every card that it serves sets.
    let clock: @Sendable (_ computer: String) async -> ServedClock?
    let now: @Sendable () -> Rules.Now
    /// By how much the right time is ahead of this phone's, in milliseconds, if a service of ours has said it.
    let clockAhead: @Sendable () -> Int64?

    func read(_ call: Rules.Call) async -> Rules.Reading {
        let age = age()
        switch await reply(to: call) {
        case let .success(body): return .answered(body: body, age: age)
        case let .failure(error): return error.managementCode.map { .refused(code: $0, age: age) } ?? .failed
        }
    }

    func openText(_ call: Rules.Call) async -> Rules.TextEnd {
        guard call.operation == FedOperation.consentPreviewOpen.rawValue else { return .failed }
        return switch await reply(to: call) {
        case let .success(body): .answered(body: body)
        case let .failure(error): error.managementCode.map { .refused(code: $0) } ?? .failed
        }
    }

    /// Nothing here sends an answer a second time. When its reply is lost, the connection may still have written down what became of it;
    /// only if that can't be said either, the request itself is read, and the rules decide from both.
    func answer(_ call: Rules.Call, mayLeave: @escaping @Sendable () -> Bool) async -> Rules.Answered {
        guard let (client, method, params) = await target(of: call) else { return .notSent }
        let age = age(), clock = await clock(call.computer), sent = clock?.moment()
        do {
            let reply = try await client.callTracked(method: method, params: params, dispatchAllowed: mayLeave)
            if let clock, let sent { ElicitationReplyParser.set(clock, fromAnswer: reply.body, sentAt: sent) }
            return .answered(body: Self.ordered(reply.body), age: age)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let cause = tracked?.underlying ?? error
            if cause.provedNotSent { return .notSent }
            if let code = cause.managementCode { return .refused(code: code, message: cause.refusalText) }
            if let effect = tracked?.lostReplyEffect {
                switch await client.settledMutation(effect: effect, method: method) {
                case let .reply(body): return .answered(body: Self.ordered(body), age: age)
                case let .refused(error): return .refused(code: error.managementCode ?? "", message: error.refusalText)
                case .notSent: return .notSent
                // It can still be on its way, so a request that waits now says nothing yet.
                case .unknown: return .notKnown(card: nil)
                case .indeterminate: break
                }
            }
            return .notKnown(card: await card(for: call, params, from: client))
        }
    }

    /// The connection takes a reply out of its envelope and writes it anew, with its members in any order. The rules compare what they hold with
    /// what comes, so the same request always has to be the same bytes.
    static func ordered(_ body: Data) -> Data {
        guard let value = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return body }
        return data
    }

    private func age() -> Rules.Age { .init(asked: now().steady, clockAhead: clockAhead()) }

    private func reply(to call: Rules.Call) async -> Result<Data, any Error> {
        guard let (client, method, params) = await target(of: call) else { return .failure(CancellationError()) }
        let clock = await clock(call.computer), sent = clock?.moment()
        do {
            let body = try await client.call(method: method, params: params)
            if let clock, let sent, let card = try? JSONSerialization.jsonObject(with: body) { clock.set(from: [card], at: sent) }
            return .success(Self.ordered(body))
        } catch { return .failure(error) }
    }

    private static let operations: Set<String> = [
        FedOperation.consentGet.rawValue, FedOperation.consentAnswer.rawValue, FedOperation.consentPreviewOpen.rawValue,
        FedOperation.consentPickedGrants.rawValue,
    ]

    /// The rules name the service and the operation. Only what the page of an approval needs is let through.
    private func target(of call: Rules.Call) async -> (client: any ManagementClient, method: String, params: [String: any Sendable])? {
        guard Self.operations.contains(call.operation), CingulateWire.moduleOverrides[call.operation] == call.service,
              let json = try? JSONSerialization.jsonObject(with: Data(call.params.utf8)),
              let params = try? CingulateListReply.sendableJSON(json) as? [String: any Sendable], let client = await client(call.computer) else { return nil }
        return (client, call.operation, params)
    }

    private func card(for call: Rules.Call, _ params: [String: any Sendable], from client: any ManagementClient) async -> Rules.Came? {
        var asks: [String: any Sendable] = [:]
        for name in [ElicitationWireKeys.paramElicitationID, ElicitationWireKeys.paramClientFeatures] { asks[name] = params[name] }
        let age = age()
        guard let body = try? await client.call(method: FedOperation.consentGet.rawValue, params: asks),
              (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else { return nil }
        return .init(computer: call.computer, card: Self.ordered(body), age: age)
    }
}

private extension Error {
    /// What the service has written to its refusal. When the choices in one list of the request weren't valid, it names that list, so the rules
    /// look for it there. Nobody sees the text itself.
    var refusalText: String {
        if let call = unwrappingUndispatched as? ManagementCallError { return call.message }
        if case let .moduleError(_, message, _, _)? = unwrappingUndispatched.managementFedFailure { return message ?? "" }
        return ""
    }
}
