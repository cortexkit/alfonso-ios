import Foundation

struct CatalogReviewSourceReader: Sendable {
    static let maximumBytes = 1_048_576

    struct Request: Equatable, Sendable {
        let tag: CatalogReviewReadTag
        let sourceRef: String
        let offset: Int

        var wire: CatalogReviewRequest.Read {
            CatalogReviewRequest.source(reviewID: tag.reviewID, sourceRef: sourceRef, offset: offset)
        }
    }

    enum Progress: Equatable, Sendable {
        case next(Request)
        case finished(String)
    }

    let firstRequest: Request
    private let descriptor: CatalogReview.SourceDescriptor
    private let expiresAtMilliseconds: Int
    private var bytes = Data()
    private var isFinished = false

    init(tag: CatalogReviewReadTag, review: CatalogReview, sourceRef: String, nowMilliseconds: Int) throws {
        guard tag.reviewID == review.identity.id,
              let source = review.sources.first(where: { $0.descriptor.ref == sourceRef }) else {
            throw CatalogReview.ShapeError.wrongBinding
        }
        guard nowMilliseconds < review.identity.expiresAtMilliseconds else { throw CatalogReviewReadFailure.expired }
        guard source.descriptor.bytes <= Self.maximumBytes else {
            throw CatalogReviewReadFailure.invalidContent(.invalid("source.total"))
        }
        firstRequest = Request(tag: tag, sourceRef: sourceRef, offset: 0)
        descriptor = source.descriptor
        expiresAtMilliseconds = review.identity.expiresAtMilliseconds
    }

    func expects(_ request: Request) -> Bool {
        !isFinished && request.tag == firstRequest.tag && request.sourceRef == firstRequest.sourceRef && request.offset == bytes.count
    }

    mutating func receive(_ reply: Result<Data, any Error>, for request: Request, pageIsOpen: Bool,
                          nowMilliseconds: Int) -> CatalogReviewReadOutcome<Progress> {
        guard expects(request) else { return .discarded }

        let outcome = CatalogReviewReadOutcome.receiving(reply, pageIsOpen: pageIsOpen) { body in
            try consume(body, for: request, nowMilliseconds: nowMilliseconds)
        }
        if case .value(.next) = outcome { return outcome }
        isFinished = true
        bytes.removeAll()
        return outcome
    }

    private mutating func consume(_ body: Data, for request: Request, nowMilliseconds: Int) throws -> Progress {
        let fields = try CatalogReviewFields(try? JSONSerialization.jsonObject(with: body), at: "source", allowing: [
            "bytes", "expires_at_ms", "language", "offset", "sha256", "total",
        ])
        let chunkExpiry = try fields.count("expires_at_ms")
        guard nowMilliseconds < expiresAtMilliseconds, nowMilliseconds < chunkExpiry else {
            throw CatalogReviewReadFailure.expired
        }
        guard try fields.string("language") == descriptor.language else { throw fields.invalid("language") }
        guard try fields.count("total") == descriptor.bytes else { throw fields.invalid("total") }
        guard try fields.digest("sha256") == descriptor.sha256 else { throw fields.invalid("sha256") }
        guard try fields.count("offset") == request.offset else { throw fields.invalid("offset") }

        let expected = min(CatalogReviewRequest.sourceChunkLength, descriptor.bytes - request.offset)
        let encoded = try fields.string("bytes", nonblank: false)
        guard encoded.utf8.count == ((expected + 2) / 3) * 4,
              let chunk = Data(base64Encoded: encoded), chunk.count == expected else { throw fields.invalid("bytes") }
        bytes.append(chunk)
        if bytes.count < descriptor.bytes {
            return .next(Request(tag: request.tag, sourceRef: request.sourceRef, offset: bytes.count))
        }

        guard CatalogReviewReadSHA256.hexDigest(of: bytes) == descriptor.sha256 else { throw fields.invalid("sha256") }
        guard let text = String(data: bytes, encoding: .utf8) else { throw fields.invalid("bytes") }
        return .finished(text)
    }
}
