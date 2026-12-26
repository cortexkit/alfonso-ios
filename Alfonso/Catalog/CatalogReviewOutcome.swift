import Foundation

enum CatalogReviewOutcome: Equatable, Sendable {
    case applied(generation: Int)
    case refused(code: String)

    static func receipt(_ body: Data) -> Self? {
        guard let object = fields(body), object["state"] as? String == "applied",
              let receipt = try? CatalogReviewFields(object, at: "apply", allowing: ["state", "generation", "pin_digest"]),
              (try? receipt.digest("pin_digest")) != nil,
              let generation = try? receipt.count("generation") else { return nil }
        return .applied(generation: generation)
    }

    static func status(_ body: Data) -> Self? {
        guard let fields = fields(body) else { return nil }
        switch fields["state"] as? String {
        case "applied":
            guard Set(fields.keys) == ["state", "generation"] else { return nil }
            return CatalogJSON.nonNegativeInt(fields["generation"]).map { .applied(generation: $0) }
        case "refused":
            guard Set(fields.keys) == ["state", "code"], let code = fields["code"] as? String, !code.isEmpty else { return nil }
            return .refused(code: code)
        default:
            return nil
        }
    }

    private static func fields(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }
}

enum CatalogReviewDispatch {
    enum Result: Sendable {
        case notSent
        case terminal(CatalogReviewOutcome, refusal: CatalogReviewRefusal? = nil)
        case ambiguous(effect: String?, lookupUnknown: Bool)
    }

    static func apply(_ decision: CatalogReview.Decision, key: String, client: CatalogReviewClient,
                      didReturn: @Sendable () -> Void,
                      dispatchAllowed: @escaping @Sendable () -> Bool) async -> Result {
        do {
            let reply = try await client.apply(decision, requestKey: key, dispatchAllowed: dispatchAllowed)
            didReturn()
            return receipt(reply.body, effect: reply.effect)
        } catch {
            didReturn()
            let tracked = error as? ManagementTrackedCallError
            let underlying = tracked?.underlying ?? error
            if underlying.provedNotSent { return .notSent }
            if let refusal = CatalogReviewRefusal(underlying) { return terminal(refusal) }
            return .ambiguous(effect: tracked?.effect, lookupUnknown: tracked?.lostReplyEffect != nil)
        }
    }

    static func lookup(_ effect: String, client: CatalogReviewClient) async -> (result: Result, readKeyNow: Bool) {
        let settlement: SettledMutation
        do {
            let body = try await client.management.settledOutcome(
                ofEffect: effect, method: FedOperation.catalogReviewApplyChecked.rawValue, timeout: SettledMutation.lookupTimeout)
            settlement = .reply(body)
        } catch {
            settlement = SettledMutation(failure: error)
        }
        let result = inspect(settlement, effect: effect)
        if case .indeterminate = settlement { return (result, true) }
        return (result, false)
    }

    private static func inspect(_ result: SettledMutation, effect: String) -> Result {
        switch result {
        case .reply(let body): return receipt(body, effect: effect)
        case .notSent: return .notSent
        case .refused(let error):
            if let refusal = CatalogReviewRefusal(error) { return terminal(refusal) }
            return .ambiguous(effect: effect, lookupUnknown: false)
        case .indeterminate: return .ambiguous(effect: effect, lookupUnknown: false)
        case .unknown: return .ambiguous(effect: effect, lookupUnknown: true)
        }
    }

    private static func terminal(_ refusal: CatalogReviewRefusal) -> Result {
        .terminal(.refused(code: refusal.code), refusal: refusal)
    }

    private static func receipt(_ body: Data, effect: String?) -> Result {
        if let outcome = CatalogReviewOutcome.receipt(body) { return .terminal(outcome) }
        return .ambiguous(effect: effect, lookupUnknown: false)
    }
}
