import Foundation
import SignedKit
import SubcFed

/// Carries the calls of the shared rules for permissions, for folders and for the history of answers to a computer. It reads no answer.
enum RuleManagement {
    /// The part of a refusal that says why. When the person has cancelled the check, the rules' own sentence is the reason already.
    private static func reason(of refusal: any Error) -> Data? {
        refusal.managementCode == "operator_confirmation_declined" ? nil : Trouble.Causes(refusal: refusal)?.object
    }

    static func object(_ params: String) -> [String: any Sendable]? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(params.utf8)) else { return nil }
        return try? CingulateListReply.sendableJSON(json) as? [String: any Sendable]
    }

    /// `notOffered` is for a computer that is there and doesn't offer this call to this phone, or not at all.
    static func read(_ client: any ManagementClient, method: String, params: String,
                     notOffered: PermissionRules.ReadEnd = .noAnswer) async -> PermissionRules.ReadEnd {
        guard let fields = object(params) else { return .noAnswer }
        do { return .answer(body: try await client.call(method: method, params: fields)) } catch {
            if case .catalogTargetUnavailable? = error.unwrappingUndispatched.managementFedFailure { return notOffered }
            return error.managementCode.map { .refused(code: $0, detail: reason(of: error)) } ?? .noAnswer
        }
    }

    static func change(_ client: any ManagementClient, method: String, params: String,
                       timeout: Duration = SettledMutation.lookupTimeout,
                       dispatchAllowed: (@Sendable () -> Bool)? = nil) async -> PermissionRules.CallEnd {
        guard let fields = object(params), dispatchAllowed?() != false else { return .notSent }
        do {
            let reply = if let dispatchAllowed {
                try await client.callTracked(method: method, params: fields, dispatchAllowed: dispatchAllowed)
            } else {
                try await client.callTracked(method: method, params: fields)
            }
            return .answer(body: reply.body)
        } catch {
            switch CallEnd(error) {
            case let .answered(body): return .answer(body: body)
            case let .refused(code, _, _): return .refused(code: code, detail: reason(of: error))
            case .didNotRun: return .notSent
            case .leftOut: return .notKnown
            case .unknown: break
            }
            guard let effect = (error as? ManagementTrackedCallError)?.lostReplyEffect else { return .notKnown }
            return switch await client.settledMutation(effect: effect, method: method, timeout: timeout) {
            case let .reply(body): .answer(body: body)
            case let .refused(error): error.managementCode.map { .refused(code: $0, detail: reason(of: error)) } ?? .notKnown
            case .notSent: .notSent
            case .indeterminate, .unknown: .notKnown
            }
        }
    }
}
