import Foundation

/// The stamp a runner puts on assistant text it taught in the reply
/// dialect: which execution dialect the reply was written in and which
/// catalog it was written against. Occipital serves it as
/// `richUi: {dialect, catalogDigest}` on assistant transcript rows and
/// text-bearing display frames. The producer recordings held under
/// `AlfonsoTests/Fixtures/phone-reader-head-rich-v1` carry both forms.
/// A stored row also carries its store-time network in the row's own
/// `network` field; live text has no network fact.
///
/// Unknown fields are ignored: the producer owns this vocabulary and may
/// extend it, and a turn that stops decoding over a field this build has
/// never heard of hides a reply that is otherwise readable.
struct RichReplyStamp: Equatable, Sendable, Hashable, Codable {
    /// The execution dialect the reply was written in, such as `"1.0"`.
    var dialect: String
    /// The digest of the catalog it was written against, in hex.
    var catalogDigest: String

    /// Reads the stamp from a served row, or nil when the row carries none
    /// or carries one this build cannot use. A half stamp is no stamp: a
    /// dialect without a digest (or the reverse) cannot be checked against
    /// the embedded catalog, and drawing rich from it would mix a reply
    /// with geometry from another catalog.
    static func decode(_ raw: Any?) -> RichReplyStamp? {
        guard let object = raw as? [String: Any],
              let dialect = object["dialect"] as? String, !dialect.isEmpty,
              let catalogDigest = object["catalogDigest"] as? String, !catalogDigest.isEmpty
        else { return nil }
        return RichReplyStamp(dialect: dialect, catalogDigest: catalogDigest)
    }
}

extension AgentTranscriptMessage {
    /// The row's store-time network, as Occipital served it. `unknown`
    /// covers every other value on purpose: a missing field, a spelling
    /// this build does not know, or a non-string all mean the phone cannot
    /// say what the network was when the reply was stored, and only `no`
    /// is allowed to take links away.
    var richNetwork: RichNetwork {
        guard let raw = network, let parsed = RichNetwork(rawValue: raw) else { return .unknown }
        return parsed
    }
}

/// Whether an assistant turn draws as a rich row.
///
/// A turn draws rich only when it carries a stamp with the execution
/// dialect the embedded catalog teaches (`"1.0"`) and its digest or a
/// published reply alias. A known dialect with another catalog uses the
/// library's readable-text export; an unknown dialect or no stamp keeps Markdown.
enum RichReplyEligibility {
    static func knownDialect(_ stamp: RichReplyStamp?) -> RichReplyStamp? {
        guard let stamp, stamp.dialect == RichReplyStrings.dialect else { return nil }
        return stamp
    }

    /// Parsing a known language does not authorize drawing its components.
    static func preparationStamp(for message: AgentTranscriptMessage, expectedDigest: String?) -> RichReplyStamp? {
        guard message.role == "assistant" else { return nil }
        return stamp(for: message, expectedDigest: expectedDigest) ?? knownDialect(message.richUi)
    }

    /// The stamp that authorises rich drawing for `message`, or nil when
    /// the turn stays Markdown. User turns never qualify: the producer
    /// stamps only assistant rows.
    static func stamp(
        for message: AgentTranscriptMessage, expectedDigest: String?
    ) -> RichReplyStamp? {
        guard message.role == "assistant" else { return nil }
        if let stamp = validated(message.richUi, expectedDigest: expectedDigest) {
            return stamp
        }
        // The simulator has no stamped replies until runners stamp them,
        // so a debug-only toggle treats unstamped assistant replies as
        // dialect 1.0 with an unknown network. It exists only in debug
        // builds and never reaches TestFlight.
        guard RichReplyDebug.treatsUnstampedAsRich,
              PushAppDelegate.richUIVersion?.catalog.version == "1.0",
              let expectedDigest,
              message.richUi == nil
        else { return nil }
        return RichReplyStamp(dialect: RichReplyStrings.dialect, catalogDigest: expectedDigest)
    }

    /// Live display text uses the same catalog gate, without the debug-only
    /// override for stored rows. Reasoning never enters the rich renderer.
    static func validated(_ stamp: RichReplyStamp?, expectedDigest: String?) -> RichReplyStamp? {
        guard let stamp, stamp.dialect == RichReplyStrings.dialect,
              let expectedDigest, let catalog = PushAppDelegate.richUIVersion?.catalog,
              expectedDigest == catalog.digest,
              catalog.acceptsReplyDigest(stamp.catalogDigest) else { return nil }
        return stamp
    }

    /// The network a rich row draws under: the row's own stored value, or
    /// unknown for a toggle-authorised turn, which was stored before any
    /// network was recorded.
    static func network(for message: AgentTranscriptMessage) -> RichNetwork {
        message.richUi == nil ? .unknown : message.richNetwork
    }
}

/// The one dialect this app draws. Kept in one place so the stamp check
/// and the session stamp JSON cannot drift apart.
enum RichReplyStrings {
    static let dialect = "1.0"
    /// The records stamped at store time, when a reply has none. Both
    /// members are required by the library's closed envelope, so an empty
    /// object is refused where this empty pair is accepted.
    static let emptyRecords = #"{"references":{},"handles":[]}"#
}
