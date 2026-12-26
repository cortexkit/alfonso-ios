import Foundation

/// The refusal codes of the agent-secrets phone channel, each with the class the
/// vault gives it.
///
/// A class is read from the code, never from a message: the vault's wording is
/// for its own logs and may change without notice, while the code is the part
/// its contract fixes. The class decides what a caller may do next — a permanent
/// refusal will answer the same until something changes, a transient one is
/// worth asking again, and a context overflow means the request itself was too
/// large to carry.
///
/// `invalid_params` and `permissions_operator_required` arrive as a transport
/// error frame with no class at all. Each has a case here so a screen can name
/// it, and both are classified permanent: neither a malformed request nor a
/// missing operator permission changes by asking again.
///
/// A code this build does not know stays a plain string (`SecretRefusal.unknown`)
/// and is never retried: the vault grew a refusal this app has not been taught,
/// and guessing what it means is how a hopeless request turns into a loop.
enum SecretCode: String, CaseIterable, Sendable {
    case approvalInvalid = "approval_invalid"
    case phoneNotRegistered = "phone_not_registered"
    case phoneKeyConflict = "phone_key_conflict"
    case depositConflict = "deposit_conflict"
    case grantConflict = "grant_conflict"
    case credentialReplaced = "credential_replaced"
    case providerNotFlowUsable = "provider_not_flow_usable"
    case nameExists = "name_exists"
    case secretSetupIncomplete = "secret_setup_incomplete"
    case pairingUnavailable = "pairing_unavailable"
    case pendingLimit = "pending_limit"
    case limitExceeded = "limit_exceeded"
    case permissionsOperatorRequired = "permissions_operator_required"
    /// Arrives as a transport error frame with no class.
    case invalidParams = "invalid_params"
    /// A storage or audit failure; the vault rolled the mutation back.
    case storeError = "store_error"
    /// The vault's uniform answer to a caller it does not serve. Not in the
    /// secrets table, but the one every refused route gets.
    case notFound = "not_found"
    /// A secret call on a vault that doesn't keep the account's secrets: they
    /// live on another computer, which the refusal names.
    case secretHomeElsewhere = "secret_home_elsewhere"
    /// A home whose own setting names a computer it can't place, so nothing
    /// can say where the secrets live.
    case remoteSetupIncomplete = "remote_setup_incomplete"
    case secretMultiHostDisabled = "secret_multi_host_disabled"
    case secretLocalProgramsDisabled = "secret_local_programs_disabled"
    case secretBasicAuthDisabled = "secret_basic_auth_disabled"
    /// Approvals on the computer is too old to show a key's port or IP address.
    case secretPortUnsupported = "secret_port_unsupported"
    /// A service key that no Fonso could use. The refusal's `reason` says why.
    case secretKeyUnusable = "secret_key_unusable"

    /// How the vault classes this code, or nil when it sends no class.
    var codeClass: SecretCodeClass? {
        switch self {
        case .secretLocalProgramsDisabled, .secretBasicAuthDisabled, .secretKeyUnusable, .secretPortUnsupported:
            .permanent
        case .limitExceeded:
            .contextOverflow
        case .pairingUnavailable, .pendingLimit, .storeError:
            .transient
        case .permissionsOperatorRequired:
            nil
        case .approvalInvalid, .phoneNotRegistered, .phoneKeyConflict, .depositConflict,
             .grantConflict, .credentialReplaced, .providerNotFlowUsable,
             .nameExists, .secretSetupIncomplete, .invalidParams, .notFound,
             .secretHomeElsewhere, .remoteSetupIncomplete, .secretMultiHostDisabled:
            .permanent
        }
    }

    /// Whether asking again could ever get a different answer. Only a transient
    /// refusal can.
    var isRetryable: Bool { self.codeClass == .transient }

    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case .secretBasicAuthDisabled:
            "\(computer ?? HiringWords.unnamedComputer) doesn't accept sign-in tokens yet."
        case .secretLocalProgramsDisabled:
            "\(computer ?? HiringWords.unnamedComputer) doesn't accept sudo passwords yet."
        case .approvalInvalid:
            "The computer didn't accept the approval. It may have expired or been answered already."
        case .phoneNotRegistered:
            "The computer doesn't have this phone's keys yet. Try again."
        case .phoneKeyConflict:
            "The computer holds other keys for this phone. This phone can't store or approve secrets until it's paired again."
        case .depositConflict:
            "The computer already used this deposit for something else. Start again to store the secret."
        case .grantConflict:
            "This flow already uses this service with a different name, key or connection."
        case .credentialReplaced:
            "The saved key changed or was removed."
        case .providerNotFlowUsable:
            "This service doesn't support the access the flow requested."
        case .nameExists:
            "The computer already has a secret with this name. Choose another name."
        case .secretSetupIncomplete:
            "The computer isn't set up to store secrets yet."
        case .pairingUnavailable:
            "The computer couldn't check this phone's pairing just now. Try again."
        case .pendingLimit:
            "Too many requests are waiting for an answer. Answer one, then try again."
        case .limitExceeded:
            "This is larger than the computer accepts."
        case .permissionsOperatorRequired:
            "Listing or revoking permissions needs the computer's operator route."
        case .invalidParams:
            "The computer didn't accept the request. This version of Alfonso may not match the computer's."
        case .storeError:
            "The computer couldn't save that. Nothing changed. Try again."
        case .notFound:
            "The computer has no such secret, or doesn't let this phone use secrets."
        case .secretHomeElsewhere:
            "The secrets are kept on another computer."
        case .remoteSetupIncomplete:
            "The computer can't tell which computer keeps the secrets."
        case .secretMultiHostDisabled:
            "The vault can't save a key for several hosts yet."
        case .secretPortUnsupported:
            "Update Alfonso on \(computer ?? HiringWords.unnamedComputer) to save a key for this address."
        case .secretKeyUnusable: sentence(reason: nil)
        }
    }

    /// Why a key can't be used. Only `secretKeyUnusable` comes with a reason.
    func sentence(reason: String?) -> String {
        guard self == .secretKeyUnusable else { return sentence }
        return switch reason {
        case "too_short":
            "This key is too short. A Fonso can only use service keys with at least \(SecretModule.minimumAPIKeyBytes) characters."
        case "placeholder_text": "This isn't a real key. Paste the key itself."
        case "unsendable_character":
            "This key has a character that can't be sent, such as a line break or an accent. Copy it again."
        default: "A Fonso couldn't use this key."
        }
    }
}

/// The vault's three error classes.
enum SecretCodeClass: String, Sendable {
    /// The answer will be the same until something else changes.
    case permanent
    /// Worth asking again.
    case transient
    /// The request carried more than the vault accepts.
    case contextOverflow = "context_overflow"
}

/// What a phone-channel call came back as.
///
/// Kept apart from the thrown transport errors so a screen never has to read an
/// error's text to know whether to retry: a refusal is a value with a code, and
/// a failure without one is a transport problem, which is a different question.
enum SecretCallOutcome<Success: Sendable>: Sendable {
    case success(Success)
    case refused(SecretRefusal)
}

/// One refusal from the vault: the code it named and, when it sent one, the
/// class.
///
/// The class is checked against the code rather than trusted unconditionally: a
/// class that contradicts the code is the code's, because the code is what the
/// contract fixes and a class is derived from it. A code this build doesn't know
/// keeps the class it was sent with, so a newer vault's transient refusal can
/// still be retried, but only when the class says so.
struct SecretRefusal: Equatable, Sendable {
    let code: String
    let sentClass: String?
    /// The member id named as the remedy for `secret_home_elsewhere` or
    /// `remote_setup_incomplete`. Reply decoding accepts only `fed-computer:`
    /// followed by 32 lowercase hex digits. The id is stored, not mapped back
    /// to a paired computer or shown.
    var remedyMemberID: String?
    /// What `secret_key_unusable` found wrong with the key.
    var reason: String?

    init(code: String, sentClass: String? = nil, remedyMemberID: String? = nil) {
        self.code = code
        self.sentClass = sentClass
        self.remedyMemberID = remedyMemberID
    }

    /// The refusal a reply body carries, or nil when the body is the
    /// operation's own result. Reads only the body's shape: `{error: {code,
    /// class?, remedy_member?}}`.
    init?(reply data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = root["error"] as? [String: Any],
              let code = error["code"] as? String
        else { return nil }
        // Keep only a member-shaped id so arbitrary vault text isn't stored here.
        let remedy = (error["remedy_member"] as? String).flatMap {
            SecretRules.isMemberID($0) ? $0 : nil
        }
        self.init(code: code, sentClass: error["class"] as? String, remedyMemberID: remedy)
        reason = error["reason"] as? String
    }

    /// The code as a value this build knows, or nil for one it does not.
    var known: SecretCode? { SecretCode(rawValue: code) }

    /// The class the caller acts on.
    var codeClass: SecretCodeClass? {
        if let known { return known.codeClass }
        return sentClass.flatMap(SecretCodeClass.init(rawValue:))
    }

    /// Whether asking again could get a different answer. An unknown code is
    /// never retried, and a known one only when it is transient.
    var isRetryable: Bool {
        guard let known else { return false }
        return known.isRetryable
    }

    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        if known == .secretKeyUnusable { return SecretCode.secretKeyUnusable.sentence(reason: reason) }
        if let known { return known.sentence(computer: computer) }
        // An unknown code is named only when it looks like a code, so text a
        // computer put in the code field never reaches the screen as it is.
        guard Self.isPlainCode(code) else { return "The computer refused the request." }
        return "The computer refused the request (\(code))."
    }

    /// Whether `text` is shaped like a vault code: 1 to 64 characters of
    /// lowercase ASCII letters, digits and underscores.
    static func isPlainCode(_ text: String) -> Bool {
        let bytes = text.utf8
        return (1...64).contains(bytes.count) && bytes.allSatisfy { byte in
            (byte >= 0x61 && byte <= 0x7a) || (byte >= 0x30 && byte <= 0x39) || byte == 0x5f
        }
    }
}

/// A failed phone-channel call, as a caller hands it to a screen.
enum SecretCallFailure: Error, Equatable, Sendable {
    /// The vault refused, with a code.
    case refused(SecretRefusal)
    /// The request never left this phone: a local validation or sealing fault.
    case local(SecretFault)
    /// No answer arrived: no connection or a lost reply. Whether anything
    /// happened is unknown. The text is always this app's own sentence, never
    /// the transport's.
    case transport(String)
    /// An answer arrived but this build couldn't read it. The text is always
    /// this app's own sentence, never the reply's.
    case unreadable(String)

    var sentence: String { sentence(computer: nil) }

    func sentence(computer: String?) -> String {
        switch self {
        case let .refused(refusal): refusal.sentence(computer: computer)
        case let .local(fault): fault.sentence(computer: computer)
        case let .transport(detail), let .unreadable(detail): detail
        }
    }

    /// Whether repeating the call could change the answer. A transport failure
    /// might, because the first copy may never have arrived; an unreadable
    /// reply is treated the same way. A refusal only when the vault called it
    /// transient; a local fault never.
    var isRetryable: Bool {
        switch self {
        case let .refused(refusal): refusal.isRetryable
        case .local: false
        case .transport, .unreadable: true
        }
    }
}
