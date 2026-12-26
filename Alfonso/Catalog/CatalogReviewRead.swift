import CryptoKit
import Foundation

struct CatalogReviewReadTag: Equatable, Sendable {
    let accountID: String
    let computerKey: String
    let reviewID: String
    let pageID: UUID
}

enum CatalogReviewReadFailure: Error, Equatable, Sendable {
    case expired
    case invalidContent(CatalogReview.ShapeError)
    case refused(CatalogReviewRefusal)
    case unavailable

    var invalidatesReview: Bool {
        switch self {
        case .expired, .invalidContent: true
        case .refused(let refusal):
            switch refusal.kind {
            case .sourceMismatch, .replaced, .expired, .changed: true
            default: false
            }
        case .unavailable: false
        }
    }
}

enum CatalogReviewReadOutcome<Value: Sendable>: Sendable {
    case value(Value)
    case failure(CatalogReviewReadFailure)
    case discarded

    /// Once the page has closed, only failures that invalidate the review are
    /// returned. The caller must still check the original review tag.
    static func receiving(_ reply: Result<Data, any Error>, pageIsOpen: Bool,
                          decode: (Data) throws -> Value) -> Self {
        let failure: CatalogReviewReadFailure
        switch reply {
        case .failure(let error):
            failure = CatalogReviewRefusal(error).map(CatalogReviewReadFailure.refused) ?? .unavailable
        case .success(let body):
            do {
                let value = try decode(body)
                return pageIsOpen ? .value(value) : .discarded
            } catch let error as CatalogReviewReadFailure {
                failure = error
            } catch let error as CatalogReview.ShapeError {
                failure = .invalidContent(error)
            } catch {
                failure = .unavailable
            }
        }
        return pageIsOpen || failure.invalidatesReview ? .failure(failure) : .discarded
    }
}

extension CatalogReviewReadOutcome: Equatable where Value: Equatable {}

enum CatalogReviewReadSHA256 {
    static func hexDigest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
