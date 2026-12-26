import Foundation

/// Keeps the exact request and its parent binding alive through a delayed
/// response. Closing the child hides its content, not a bound invalidation.
@MainActor struct CatalogReviewChildBinding {
    let tag: CatalogReviewReadTag
    let review: CatalogReview
    let forSource: Bool
    let authorization: CatalogReviewStore.Authorization
    let nowMilliseconds: @Sendable () -> Int
    let invalidated: (CatalogReviewReadFailure) -> Void

    func source(_ sourceRef: String) throws -> CatalogReviewSourceReader {
        guard forSource else { throw CatalogReview.ShapeError.wrongBinding }
        return try CatalogReviewSourceReader(tag: tag, review: review, sourceRef: sourceRef, nowMilliseconds: nowMilliseconds())
    }

    func compare(_ package: String) throws -> CatalogReviewCompareReader {
        guard !forSource else { throw CatalogReview.ShapeError.wrongBinding }
        return try CatalogReviewCompareReader(tag: tag, review: review, package: package, nowMilliseconds: nowMilliseconds())
    }

    private var canStartRead: Bool {
        authorization.canStartRead && nowMilliseconds() < review.identity.expiresAtMilliseconds
    }

    func read(_ request: CatalogReviewSourceReader.Request, using reader: CatalogReviewSourceReader,
              pageIsOpen: () -> Bool) async -> (CatalogReviewSourceReader, CatalogReviewReadOutcome<CatalogReviewSourceReader.Progress>) {
        guard forSource, request.tag == tag, reader.expects(request), canStartRead, pageIsOpen() else { return (reader, .discarded) }
        let reply = await read(request.wire)
        guard authorization.binding.isLive else { return (reader, .discarded) }
        var reader = reader
        let outcome = reader.receive(reply, for: request, pageIsOpen: pageIsOpen() && authorization.canStartRead,
                                     nowMilliseconds: nowMilliseconds())
        receive(outcome)
        return (reader, outcome)
    }

    func read(_ reader: CatalogReviewCompareReader, pageIsOpen: () -> Bool) async
        -> CatalogReviewReadOutcome<CatalogReviewCompareReader.Comparison> {
        let request = reader.request
        guard !forSource, request.tag == tag, canStartRead, pageIsOpen() else { return .discarded }
        let reply = await read(request.wire)
        guard authorization.binding.isLive else { return .discarded }
        let outcome = reader.receive(reply, for: request, pageIsOpen: pageIsOpen() && authorization.canStartRead,
                                     nowMilliseconds: nowMilliseconds())
        receive(outcome)
        return outcome
    }

    private func receive<T: Sendable>(_ outcome: CatalogReviewReadOutcome<T>) {
        if case .failure(let failure) = outcome, authorization.invalidateFromRead(failure) {
            invalidated(failure)
        }
    }

    private func read(_ request: CatalogReviewRequest.Read) async -> Result<Data, any Error> {
        do { return .success(try await CatalogReviewClient(management: authorization.binding.client).read(request)) }
        catch { return .failure(error) }
    }
}
