import Foundation
import SubcFed

enum CatalogReviewRequest {
    enum Change: Equatable, Sendable {
        case add(name: String, version: String)
        case update(name: String, version: String)
        case approveHere(name: String, version: String)

        var binding: (name: String, version: String) {
            switch self {
            case .add(let name, let version), .update(let name, let version),
                 .approveHere(let name, let version): (name, version)
            }
        }

        var isUpdate: Bool {
            if case .update = self { return true }
            return false
        }
    }

    enum StatusSelector: Sendable { case requestKey(String), reviewID(String) }

    struct Read: Sendable {
        let method: String
        let params: [String: any Sendable]

        fileprivate init(_ method: String, _ params: [String: any Sendable]) {
            self.method = method
            self.params = params
        }
    }

    static func prepare(_ change: Change, replacing reviewID: String? = nil) -> Read {
        let (name, version) = change.binding
        let kind = switch change {
        case .add: "add"
        case .update: "update"
        case .approveHere: "approve_here"
        }
        var params: [String: any Sendable] = [
            "change": [kind: ["name": name, "version": version]], "review": "v2", "accepts": acceptedFeatures,
        ]
        if let reviewID { params["replaces"] = reviewID }
        return Read(FedOperation.catalogReviewPrepare.rawValue, params)
    }

    static func get(_ reviewID: String) -> Read {
        Read(FedOperation.catalogReviewGet.rawValue, ["review_id": reviewID, "accepts": acceptedFeatures])
    }

    /// Always all of them, also on a phone that can't sign: without `picks.grant` the computer refuses the whole review, although the
    /// plugin could be installed without ticks. A computer ignores names it doesn't know.
    static let acceptedFeatures = ["picks.packages", "picks.grant", "flow.growth_text", "package.changelog"]

    static let sourceChunkLength = 16_384

    static func source(reviewID: String, sourceRef: String, offset: Int) -> Read {
        Read(FedOperation.catalogReviewSource.rawValue, [
            "review_id": reviewID, "source_ref": sourceRef, "offset": offset, "length": sourceChunkLength,
        ])
    }

    static func compare(reviewID: String, package: String) -> Read {
        Read(FedOperation.catalogReviewCompare.rawValue, ["review_id": reviewID, "package": package])
    }

    /// What stands behind these ticks. `selections` has an entry for each section of the review, as an apply does.
    static func pickedGrants(_ review: CatalogReview.Identity, selections: [String: [String]]) -> Read {
        Read(FedOperation.catalogReviewPickedGrants.rawValue, [
            "review_id": review.id, "review_digest": review.digest, "selections": selections,
        ])
    }

    static func status(_ selector: StatusSelector) -> Read {
        let params: [String: any Sendable]
        switch selector {
        case .requestKey(let key): params = ["request_key": key]
        case .reviewID(let id): params = ["review_id": id]
        }
        return Read(FedOperation.catalogReviewStatus.rawValue, params)
    }

    struct Apply: Sendable {
        /// The most bytes that a call to a computer can have.
        static let mostBytes = 1_048_576

        let method = FedOperation.catalogReviewApplyChecked.rawValue
        let requestKey: String
        let params: [String: any Sendable]

        /// `signed` are the permissions behind the ticks. Without any the request is what it was before there were some.
        init(reviewID: String, digest: String, selections: [String: [String]], signed: [SignedReviewGrants.Container] = [],
             makeRequestKey: () -> String = { UUID().uuidString }) {
            requestKey = makeRequestKey()
            var params: [String: any Sendable] = [
                "review_id": reviewID, "review_digest": digest, "request_key": requestKey,
            ]
            if !selections.isEmpty { params["selections"] = selections }
            if !signed.isEmpty { params["grant_containers"] = signed.map(\.params) }
            self.params = params
        }
    }
}

struct CatalogReviewClient: Sendable {
    let management: any ManagementClient

    func read(_ request: CatalogReviewRequest.Read) async throws -> Data {
        try await management.call(method: request.method, params: request.params)
    }

    func apply(_ decision: CatalogReview.Decision, requestKey: String,
               dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ManagementTrackedReply {
        let request = decision.applyRequest(makeRequestKey: { requestKey })
        return try await management.callTracked(method: request.method, params: request.params, dispatchAllowed: dispatchAllowed)
    }
}

struct CatalogReviewRefusal: Sendable, Equatable {
    enum Kind: String, Sendable {
        case changed = "review_changed"
        case replaced = "review_replaced"
        case expired = "review_expired"
        case applying = "review_applying"
        case incomplete = "review_incomplete"
        case proposalBound = "review_bound_to_proposal"
        case keyConflict = "request_key_conflict"
        case replaceMismatch = "replace_mismatch"
        case sourceMismatch = "source_mismatch"
        case sourceUnknown = "source_unknown"
        case notInReview = "not_in_review"
        case consumerContractViolation = "consumer_contract_violation"
        case consumerUnavailable = "consumer_unavailable"
        case tooLarge = "review_too_large"
        case invalidRequest = "invalid_request"
        case reviewRequired = "review_required"
        case approvalNotNeeded = "approval_not_needed"
        case requiresNewerApp = "review_requires_newer_app"
        /// The signed permissions aren't exactly those of the ticks, as the computer sees them now.
        case containersMismatch = "grant_containers_mismatch"
    }

    let code: String
    let detail: FedJSONValue?
    var kind: Kind? { Kind(rawValue: code) }

    init?(_ error: any Error) {
        let underlying = (error as? ManagementTrackedCallError)?.underlying ?? error
        guard let code = underlying.managementCode, !code.isEmpty else { return nil }
        self.code = code
        self.detail = underlying.managementDetail
    }

    var replacementID: String? {
        guard kind == .replaced, case let .object(fields)? = detail,
              case let .string(id)? = fields["review_id"], CatalogJSON.isNotBlank(id) else { return nil }
        return id
    }

    var incompleteChecks: [CatalogReview.IncompleteCheck] {
        guard kind == .incomplete, case .object(let fields)? = detail,
              case .array(let rows)? = fields["incomplete"],
              let data = try? JSONEncoder().encode(rows),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return (try? raw.map(CatalogReview.IncompleteCheck.init)) ?? []
    }

    /// The new review, as far as a detail can say it. What its ticks promise is never read from here, because the detail has been
    /// read and written out again. So one that promises something isn't `isReadWhole`, and has to be read from the computer.
    func successor() throws -> CatalogReview {
        guard kind == .changed, let detail else { throw CatalogReview.ShapeError.invalid("review_changed.detail") }
        return try CatalogReview.decodeWithoutPromises(JSONEncoder().encode(detail))
    }
}
