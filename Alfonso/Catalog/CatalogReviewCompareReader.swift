import Foundation

struct CatalogReviewCompareReader: Sendable {
    struct Request: Equatable, Sendable {
        let tag: CatalogReviewReadTag
        let archives: CatalogReview.Update.Row

        var wire: CatalogReviewRequest.Read {
            CatalogReviewRequest.compare(reviewID: tag.reviewID, package: archives.package)
        }
    }

    struct Comparison: Equatable, Sendable {
        enum Completeness: Equatable, Sendable {
            case verified
            case incomplete(fileChangesArePartial: Bool)
        }

        let files: [FileChange]
        let usage: CatalogReview.Usage?
        let completeness: Completeness
    }

    struct FileChange: Equatable, Sendable {
        enum Kind: String, Sendable { case added, changed, removed }

        struct File: Equatable, Sendable {
            let size: Int
            let sha256: String
        }

        let path: String
        let kind: Kind
        let oldFile: File?
        let newFile: File?
        let textDiff: String?

        fileprivate init(_ raw: Any) throws {
            let fields = try CatalogReviewFields(raw, at: "compare.diff", allowing: [
                "path", "change", "old_size", "new_size", "old_sha256", "new_sha256", "text_diff",
            ])
            path = try fields.string("path")
            guard let kind = Kind(rawValue: try fields.string("change")) else { throw fields.invalid("change") }
            self.kind = kind
            oldFile = try Self.file(fields, side: "old", present: kind != .added)
            newFile = try Self.file(fields, side: "new", present: kind != .removed)
            textDiff = try fields.nullableString("text_diff")
        }

        private static func file(_ fields: CatalogReviewFields, side: String, present: Bool) throws -> File? {
            let size = "\(side)_size"
            let hash = "\(side)_sha256"
            if present { return try File(size: fields.count(size), sha256: fields.digest(hash)) }
            guard fields[size] is NSNull else { throw fields.invalid(size) }
            guard fields[hash] is NSNull else { throw fields.invalid(hash) }
            return nil
        }
    }

    let request: Request
    private let expiresAtMilliseconds: Int
    private let usageOwners: [String: String]

    init(tag: CatalogReviewReadTag, review: CatalogReview, package: String, nowMilliseconds: Int) throws {
        guard tag.reviewID == review.identity.id, case .update = review.change,
              let archives = review.update?.rows.first(where: { $0.package == package }) else {
            throw CatalogReview.ShapeError.wrongBinding
        }
        guard nowMilliseconds < review.identity.expiresAtMilliseconds else { throw CatalogReviewReadFailure.expired }
        // The review decoder has already checked both archive digests and versions.
        // The reply carries neither archive identity, so retain the pair with the request.
        request = Request(tag: tag, archives: archives)
        expiresAtMilliseconds = review.identity.expiresAtMilliseconds
        usageOwners = Dictionary(uniqueKeysWithValues: review.packages.filter { $0.status == .updated }
            .map { ($0.package.name, $0.kind.consumer) })
    }

    func receive(_ reply: Result<Data, any Error>, for request: Request, pageIsOpen: Bool,
                 nowMilliseconds: Int) -> CatalogReviewReadOutcome<Comparison> {
        guard request == self.request else { return .discarded }
        return .receiving(reply, pageIsOpen: pageIsOpen) { body in
            guard nowMilliseconds < expiresAtMilliseconds else { throw CatalogReviewReadFailure.expired }
            return try decode(body)
        }
    }

    private func decode(_ body: Data) throws -> Comparison {
        let fields = try CatalogReviewFields(try? JSONSerialization.jsonObject(with: body), at: "compare", allowing: [
            "diff", "diff_sha256", "truncated", "used_by", "used_by_total",
        ])
        let rawDiff = try fields.array("diff")
        let reportedHash = try fields.digest("diff_sha256")
        let hashMatches = try Self.diffSHA256(rawDiff) == reportedHash
        let truncated = try fields.bool("truncated")
        guard truncated || hashMatches else { throw fields.invalid("diff_sha256") }
        let usage = try CatalogReview.Usage.decode(fields, truncated: truncated, owners: usageOwners)
        let completeness: Comparison.Completeness = truncated ? .incomplete(fileChangesArePartial: !hashMatches) : .verified
        return try Comparison(files: rawDiff.map(FileChange.init), usage: usage, completeness: completeness)
    }

    static func diffSHA256(_ rawDiff: [Any]) throws -> String {
        guard let canonical = SecretCanonicalJSON.encode(rawDiff) else { throw CatalogReview.ShapeError.invalid("compare.diff") }
        return CatalogReviewReadSHA256.hexDigest(of: canonical)
    }
}
