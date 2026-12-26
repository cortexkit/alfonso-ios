import Foundation
import SignedCore

/// What the ticks in the review of an installation can allow for good, from one reading of the review.
///
/// A section says it itself (`grant`), and that's only a promise: its words are never shown. It says which options need a
/// signature, and what has to be in the computer's answer for the ticks. `ReviewGrants` reads that answer.
public final class ReviewPromises: Sendable {
    /// A section that promises something.
    public struct Section: Decodable, Sendable, Equatable {
        public let key: String
        /// The options that can allow something for good. Each of them is the id of a Fonso. The section can have others.
        public let options: [String]
    }

    struct Contents: Decodable {
        let reviewID: String
        let reviewDigest: String
        let sections: [Section]
    }

    public let reviewID: String
    public let reviewDigest: String
    /// Only those that promise something, in the order of the review.
    public let sections: [Section]

    // As in `SignedCard`: the library never changes what's behind it, and only `deinit` frees it.
    fileprivate nonisolated(unsafe) let handle: OpaquePointer

    /// `review` is the reply of the computer as it came, never a value that was read and written out again. Throws if one of its
    /// promises isn't clear, and then the whole review can't be read.
    public init(_ review: Data) throws(Refusal) {
        let (handle, says): (OpaquePointer?, Result<Contents, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(review) { signed_kit_review($0, $1, reply) }
        }
        guard let handle else {
            _ = try says.get()
            throw .unreadableReply
        }
        do throws(Refusal) {
            let contents = try says.get()
            reviewID = contents.reviewID
            reviewDigest = contents.reviewDigest
            sections = contents.sections
        } catch {
            signed_kit_free_review(handle)
            throw error
        }
        self.handle = handle
    }

    deinit { signed_kit_free_review(handle) }

    /// To how many permissions these ticks lead. With none they need no signature. One signature is over at most
    /// `ChoiceGrants.mostPicked`.
    public func permissions(_ ticked: [ChoiceGrants.Ticked]) throws(Refusal) -> Int {
        let request = try Bridge.encode(["sections": ticked])
        let (_, says): (Void, Result<Int, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_review_permissions(handle, $0, $1, reply) }
        }
        return try says.get()
    }
}

/// The permissions behind the ticks of a review, in the order in which their signed containers go back.
public struct ReviewGrants: Sendable {
    /// Each with its section's key, as behind the ticks of a card.
    public let grants: ChoiceGrants
    /// Everybody at the computer who checks signatures accepts a single one over several permissions. If not, two or more can't
    /// be signed.
    public let takesAList: Bool
    /// The most bytes that the signed containers can have together in a call.
    public let containersSize: Int

    struct Contents: Decodable {
        let grants: [ChoiceGrants.Behind]
        let takesAList: Bool
        let containersSize: Int
    }

    /// `picked` is the computer's reply to `catalog.review_picked_grants` for exactly these ticks, as it came. `ticked` has an entry
    /// for each section of the review, also for one that promises nothing. Throws if anything in the reply isn't clear, is
    /// missing, or belongs to another review or other ticks.
    public init(picked: Data, on review: ReviewPromises, ticked: [ChoiceGrants.Ticked], place: SignedCard.Place) throws(Refusal) {
        let request = try Bridge.encode(ChoiceGrants.Asked(sections: ticked, place: place))
        let contents: Contents
        (grants, contents) = try ChoiceGrants.read { reply in
            Bridge.withBytes(picked) { picked, pickedLength in
                Bridge.withBytes(request) { signed_kit_review_grants(review.handle, picked, pickedLength, $0, $1, reply) }
            }
        } all: { (contents: Contents) in contents.grants }
        takesAList = contents.takesAList
        containersSize = contents.containersSize
    }

    /// Makes the bytes for one signature over all of them. `key` is the fingerprint of the key that signs, 64 hex digits. Do it
    /// before the person is asked. `RecordsToSign.publish` then gives the signed containers in the order of `grants`.
    public func prepare(nowMs: Int64, clock: SignedCard.Yes.Clock, key: String) throws(Refusal) -> RecordsToSign {
        try RecordsToSign.make(nowMs: nowMs, clock: clock, key: key) { signed_kit_sign_grants(grants.handle, $0, $1, $2) }
    }

    /// Whether all of them can be signed at a moment.
    public func timing(nowMs: Int64, clock: SignedCard.Yes.Clock) throws(Refusal) -> SignedCard.Timing {
        try ChoiceGrants.Yes(option: nil, of: nil, ticks: grants).timing(nowMs: nowMs, clock: clock)
    }

    /// Whether another reading shows the same permissions and gives the same bytes to sign. Names count, too.
    public func isSame(as other: ReviewGrants) throws(Refusal) -> Bool {
        guard takesAList == other.takesAList else { return false }
        return try grants.isSame(as: other.grants)
    }
}
