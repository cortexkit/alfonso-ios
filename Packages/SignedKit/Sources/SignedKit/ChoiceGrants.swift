import Foundation
import SignedCore

/// The permissions that stand behind the choices of an ordinary card, from one reading: those behind its options, or those
/// behind what is ticked in its sections. Those behind the ticks of an installation's review have the same form (`ReviewGrants`).
///
/// An ordinary card isn't signed. But a choice with a permission behind it is never answered without its signature, and what
/// the person reads about it, `Grant.lines` and the computers in `Grant.permission`, comes from the bytes that get signed. The
/// option's own label doesn't, and the library doesn't look at it.
public final class ChoiceGrants: Sendable {
    /// The most permissions that one signature can be over when the person has put them together, by ticks or for "Confirm…".
    ///
    /// The library takes more, but every module checks such a signature itself, and one that was built with
    /// `cortexkit-fleet-records` older than 0.2.5 refuses a list of more than 32 for good. The person would have signed
    /// permissions that don't work there. So this can only rise when no computer runs such a module any more.
    public static let mostPicked = min(32, Int(signed_kit_max_picked()))

    /// What stands behind one option, or one of the permissions behind a section.
    public struct Behind: Decodable, Sendable, Equatable {
        /// The option's id or the section's key.
        public let behind: String
        /// Nil if it can't be signed.
        public let grant: Grant?
        /// Why it can't be.
        public let onlyNo: SignedCard.OnlyNo?
    }

    public struct Grant: Decodable, Sendable, Equatable {
        /// It has one record.
        public let permission: SignedCard.Permission
        /// One for each row of `permission`, in their order. They name neither the computers nor how long it lasts.
        public let lines: [Line]
        public let lasts: SignedCard.Lasts
        /// A tap is enough for it, if it's the only thing that is signed: the phone's second key signs it without asking the person
        /// to verify it's them. The computer has to say so, and the library has to read in the permission that it's an everyday
        /// one, such as to use a plugin or a single website.
        public let takesATap: Bool
    }

    public struct Line: Decodable, Sendable, Equatable {
        /// "Cedar may send email with Gmail to anna@example.com."
        public let text: String
        /// What the row allows, too, and the sentence leaves out because it would be too long. It has to stand below it.
        public let leavesOut: [String]
    }

    /// The ticked options of one section, by their ids.
    public struct Ticked: Encodable, Sendable, Equatable {
        public let key: String
        public let options: [String]

        public init(key: String, options: [String]) {
            self.key = key
            self.options = options
        }
    }

    /// An option that has a permission and isn't here can't be read at all. It's never answered.
    public let all: [Behind]

    // As in `SignedCard`: the library never changes what's behind it, and only `deinit` frees it.
    nonisolated(unsafe) let handle: OpaquePointer

    /// Reads what stands behind the options of a card, as the computer served it.
    public convenience init(optionsOf card: Data, place: SignedCard.Place) throws(Refusal) {
        let place = try Bridge.encode(place)
        try self.init { reply in
            Bridge.withBytes(card) { card, cardLength in
                Bridge.withBytes(place) { place, placeLength in
                    signed_kit_choice_grants(card, cardLength, place, placeLength, reply)
                }
            }
        }
    }

    /// Reads what stands behind these ticks. `picked` is the computer's reply to `consent.picked_grants` for exactly them, and
    /// `ticked` has an entry for each section of the card.
    ///
    /// Empty if none of them has a permission. Throws if anything in the reply isn't clear or doesn't belong to these ticks.
    public convenience init(picked: Data, on card: Data, ticked: [Ticked], place: SignedCard.Place) throws(Refusal) {
        let request = try Bridge.encode(Asked(sections: ticked, place: place))
        try self.init { reply in
            Bridge.withBytes(picked) { picked, pickedLength in
                Bridge.withBytes(card) { card, cardLength in
                    Bridge.withBytes(request) { request, requestLength in
                        signed_kit_section_grants(picked, pickedLength, card, cardLength, request, requestLength, reply)
                    }
                }
            }
        }
    }

    private convenience init(_ read: (UnsafeMutablePointer<SignedKitReply>) -> OpaquePointer?) throws(Refusal) {
        let (handle, all): (OpaquePointer, [Behind]) = try Self.call(read)
        self.init(handle: handle, all: all)
    }

    private init(handle: OpaquePointer, all: [Behind]) {
        self.handle = handle
        self.all = all
    }

    /// For a reply that says more than the permissions. `all` finds them in it.
    static func read<Says: Decodable>(_ read: (UnsafeMutablePointer<SignedKitReply>) -> OpaquePointer?,
                                      all: (Says) -> [Behind]) throws(Refusal) -> (ChoiceGrants, Says) {
        let (handle, says): (OpaquePointer, Says) = try call(read)
        return (ChoiceGrants(handle: handle, all: all(says)), says)
    }

    private static func call<Says: Decodable>(
        _ read: (UnsafeMutablePointer<SignedKitReply>) -> OpaquePointer?
    ) throws(Refusal) -> (OpaquePointer, Says) {
        let (handle, says): (OpaquePointer?, Result<Says, Refusal>) = Bridge.call(read)
        guard let handle else {
            _ = try says.get()
            throw .unreadableReply
        }
        do throws(Refusal) {
            return (handle, try says.get())
        } catch {
            signed_kit_free_grants(handle)
            throw error
        }
    }

    deinit { signed_kit_free_grants(handle) }

    /// Whether another reading shows the same permissions and gives the same bytes to sign. Names count, too.
    public func isSame(as other: ChoiceGrants) throws(Refusal) -> Bool {
        let (_, says): (Void, Result<Bool, Refusal>) = Bridge.call { signed_kit_is_same_grants(handle, other.handle, $0) }
        return try says.get()
    }

    /// A yes to an ordinary card. It signs what stands behind the option and all that stands behind the ticks.
    public struct Yes: Sendable {
        /// The option's id, or nil if nothing stands behind it.
        public let option: String?
        /// The reading of the card's options. Only needed with `option`.
        public let options: ChoiceGrants?
        /// The reading of the ticks. Nil if nothing stands behind any of them.
        public let ticks: ChoiceGrants?

        public init(option: String?, of options: ChoiceGrants?, ticks: ChoiceGrants?) {
            self.option = option
            self.options = options
            self.ticks = ticks
        }

        /// Makes the bytes to sign. `key` is the fingerprint of the key that signs, 64 hex digits.
        ///
        /// `ToSign.answer` then has only what the signature adds to the answer. All else in it is the card's own: the option, the
        /// ticks and their digest.
        public func prepare(nowMs: Int64, clock: SignedCard.Yes.Clock, key: String) throws(Refusal) -> ToSign {
            let request = try Bridge.encode(Choose(option: option, nowMs: nowMs, clock: clock, key: key))
            let (prepared, says): (OpaquePointer?, Result<ToSign.Contents, Refusal>) = Bridge.call { reply in
                Bridge.withBytes(request) { signed_kit_sign_choice(options?.handle, ticks?.handle, $0, $1, reply) }
            }
            guard let prepared else {
                _ = try says.get()
                throw .unreadableReply
            }
            do throws(Refusal) {
                return ToSign(handle: prepared, contents: try says.get())
            } catch {
                signed_kit_free_prepared(prepared)
                throw error
            }
        }

        /// Whether all of it can be signed at a moment.
        public func timing(nowMs: Int64, clock: SignedCard.Yes.Clock) throws(Refusal) -> SignedCard.Timing {
            let request = try Bridge.encode(Choose(option: option, nowMs: nowMs, clock: clock, key: nil))
            let (_, says): (Void, Result<SignedCard.Timing, Refusal>) = Bridge.call { reply in
                Bridge.withBytes(request) { signed_kit_choice_timing(options?.handle, ticks?.handle, $0, $1, reply) }
            }
            return try says.get()
        }
    }

    struct Asked: Encodable {
        let sections: [Ticked]
        let place: SignedCard.Place
    }

    private struct Choose: Encodable {
        let option: String?
        let nowMs: Int64
        let clock: SignedCard.Yes.Clock
        /// Nil for the question about the time.
        let key: String?
    }
}
