import Foundation
import SignedCore

/// Permissions that are confirmed, or refusals that are lifted, as a computer has prepared them (`permissions.prepare`).
///
/// No card is behind them. The app says what its list of permissions has about the rows that the person has pressed on, and
/// the library refuses a reply that isn't exactly about these. Everything in `contents` comes from the bytes that get
/// signed. The computer's own sentences are neither shown nor signed. Plugins that are turned on for a Fonso come in the same
/// form (`PluginAccess`).
public final class PreparedRecords: Sendable {
    public enum Action: String, Encodable, Sendable {
        case confirm, lift
    }

    /// What the list says of one record behind the pressed rows.
    public struct Pressed: Encodable, Sendable, Equatable {
        /// The id of the permission or the refusal, 32 hex digits.
        public let id: String
        /// The digest of its record, 64 hex digits.
        public let digest: String
        /// The module that lists it.
        public let issuer: String
        /// The keys of its rows, as far as the list has them, in any order. For a confirmation those have to be all.
        public let rowKeys: [String]
        /// The machine ids of its computers, or nil for all that the person has.
        public let computers: [String]?
        /// A permission's own end. A refusal has none.
        public let endsAtMs: Int64?

        public init(id: String, digest: String, issuer: String, rowKeys: [String], computers: [String]?, endsAtMs: Int64?) {
            self.id = id
            self.digest = digest
            self.issuer = issuer
            self.rowKeys = rowKeys
            self.computers = computers
            self.endsAtMs = endsAtMs
        }
    }

    public enum Contents: Decodable, Sendable, Equatable {
        /// Each one is the same permission once more and takes the place of the old one, in the order in which they were asked for.
        case confirms(grants: [ChoiceGrants.Grant])
        /// What stays forbidden until this is signed. `computers` is nil if that's on all of the person's computers.
        case lifts(lines: [ChoiceGrants.Line], rows: [LiftedRow], computers: [SignedCard.Computer]?, refusals: [String])
    }

    /// Whose refusal a sentence of a lift is about, and what: one for each line, in their order.
    public struct LiftedRow: Decodable, Sendable, Equatable {
        /// Nil if the refusal is for everybody.
        public let holder: SignedCard.Holder?
        public let subject: SignedCard.Subject

        public init(holder: SignedCard.Holder?, subject: SignedCard.Subject) {
            self.holder = holder
            self.subject = subject
        }
    }

    public let contents: Contents

    // As in `SignedCard`: the library never changes what's behind it, and only `deinit` frees it.
    private nonisolated(unsafe) let handle: OpaquePointer

    /// `prepared` is the computer's reply. Throws if anything in it isn't clear, or isn't what was pressed on. `place` has to name the
    /// Fonsos that this phone knows (`Fonsos.known`). The sentences then have the id behind every other name.
    public convenience init(_ prepared: Data, action: Action, pressed: [Pressed], place: SignedCard.Place) throws(Refusal) {
        let request = try Bridge.encode(Asked(action: action, pressed: pressed, place: place))
        let (handle, contents): (OpaquePointer, Contents) = try Self.call { reply in
            Bridge.withBytes(prepared) { prepared, preparedLength in
                Bridge.withBytes(request) { signed_kit_records(prepared, preparedLength, $0, $1, reply) }
            }
        }
        self.init(handle: handle, contents: contents)
    }

    private init(handle: OpaquePointer, contents: Contents) {
        self.handle = handle
        self.contents = contents
    }

    /// For a reply that says it in another form. `contents` finds what is signed in it.
    static func read<Says: Decodable>(_ read: (UnsafeMutablePointer<SignedKitReply>) -> OpaquePointer?,
                                      contents: (Says) -> Contents) throws(Refusal) -> (PreparedRecords, Says) {
        let (handle, says): (OpaquePointer, Says) = try call(read)
        return (PreparedRecords(handle: handle, contents: contents(says)), says)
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
            signed_kit_free_records(handle)
            throw error
        }
    }

    deinit { signed_kit_free_records(handle) }

    /// Whether another reading shows the same and gives the same bytes to sign. Names count, too.
    public func isSame(as other: PreparedRecords) throws(Refusal) -> Bool {
        let (_, says): (Void, Result<Bool, Refusal>) = Bridge.call { signed_kit_is_same_records(handle, other.handle, $0) }
        return try says.get()
    }

    /// Whether all of it can be signed at a moment.
    public func timing(nowMs: Int64, clock: SignedCard.Yes.Clock) throws(Refusal) -> SignedCard.Timing {
        let request = try Bridge.encode(At(nowMs: nowMs, clock: clock, key: nil))
        let (_, says): (Void, Result<SignedCard.Timing, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_records_timing(handle, $0, $1, reply) }
        }
        return try says.get()
    }

    /// Makes the bytes for one signature over all of it. `key` is the fingerprint of the key that signs, 64 hex digits. Do it
    /// before the person is asked, and throw the result away when that is cancelled or the list has changed.
    public func prepare(nowMs: Int64, clock: SignedCard.Yes.Clock, key: String) throws(Refusal) -> RecordsToSign {
        try RecordsToSign.make(nowMs: nowMs, clock: clock, key: key) { signed_kit_sign_records(handle, $0, $1, $2) }
    }

    private struct Asked: Encodable {
        let action: Action
        let pressed: [Pressed]
        let place: SignedCard.Place
    }

    fileprivate struct At: Encodable {
        let nowMs: Int64
        let clock: SignedCard.Yes.Clock
        /// Nil for the question about the time.
        let key: String?
    }
}

/// Prepared records made ready to sign.
public final class RecordsToSign: Sendable {
    struct Contents: Decodable {
        let bytes: Data
        let digests: [String]
    }

    /// Exactly the bytes to sign, with ECDSA on P-256 and SHA-256. They never go into a log.
    public let bytes: Data
    /// The digests of the new records, in their order.
    public let digests: [String]

    // As in `SignedCard`.
    private nonisolated(unsafe) let handle: OpaquePointer

    private init(handle: OpaquePointer, contents: Contents) {
        self.handle = handle
        bytes = contents.bytes
        digests = contents.digests
    }

    /// `sign` is the call that makes something ready for this key at this moment.
    static func make(
        nowMs: Int64, clock: SignedCard.Yes.Clock, key: String,
        _ sign: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<SignedKitReply>) -> OpaquePointer?
    ) throws(Refusal) -> RecordsToSign {
        let request = try Bridge.encode(PreparedRecords.At(nowMs: nowMs, clock: clock, key: key))
        let (signing, says): (OpaquePointer?, Result<Contents, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { sign($0, $1, reply) }
        }
        guard let signing else {
            _ = try says.get()
            throw .unreadableReply
        }
        do throws(Refusal) {
            return RecordsToSign(handle: signing, contents: try says.get())
        } catch {
            signed_kit_free_signing(signing)
            throw error
        }
    }

    deinit { signed_kit_free_signing(handle) }

    /// Makes the call that brings the signed records to the computer, after checking the signature. `signature` and
    /// `publicKey` are as in `ToSign.answer`.
    public func publish(signature: Data, publicKey: Data) throws(Refusal) -> RecordsToPublish {
        let request = try Bridge.encode(Signed(signature: signature, publicKey: publicKey))
        let (_, says): (Void, Result<RecordsToPublish, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { signed_kit_publish(handle, $0, $1, reply) }
        }
        return try says.get()
    }

    private struct Signed: Encodable {
        let signature: Data
        let publicKey: Data
    }
}

/// Signed records on their way to a computer. The same ones go out each time that they're sent.
public struct RecordsToPublish: Decodable, Sendable, Equatable {
    /// The parameters of `fleet.record_publish`, as JSON.
    public let params: String
    /// The ids of the new records, in their order.
    public let ids: [String]
    /// The same signed records one by one, in the same order and as base64url, for a service that takes a single one directly.
    public let containers: [String]
    /// Until when it makes sense to send them, by the clock of the computer that has prepared them.
    public let deliverUntilMs: Int64
}
