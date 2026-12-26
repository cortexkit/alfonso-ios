import CryptoKit
import Foundation

/// The dual-PoP enrollment proof construction for rdv-v1 device enrollment.
///
/// Everything here must stay BYTE-EXACT with the server's verifier — a single
/// key-order or escaping divergence fails enrollment closed. The construction
/// is locked by a vendored cross-language known-answer vector in
/// EnrollmentCryptoTests; do not change this file without re-running that gate.
enum EnrollmentCrypto {
    struct Proofs: Equatable {
        let canonicalContext: Data
        let contextHashHex: String
        let ed25519SignatureHex: String
        let x25519ProofHex: String
    }

    /// The enroll context fields, canonicalized as a flat JSON object with keys
    /// in UTF-8 byte order. All values are strings by construction.
    struct EnrollContext {
        let accountID: String
        let challengeID: String
        let deviceName: String
        let ed25519PublicKeyHex: String
        let nonceHex: String
        let platform: String
        /// The public half of the key notifications are sealed to.
        ///
        /// Signed as part of this context rather than merely sent alongside it,
        /// because the proofs are what bind a key to this device. A sealing key
        /// carried outside the signed material could be substituted in flight,
        /// and every notification would then seal to the substituter while every
        /// other check in the design still passed.
        ///
        /// Optional because the context must still reproduce byte-exactly for an
        /// enrollment that carries no sealing key — which is what the vendored
        /// cross-language vector pins. Absent means absent from the canonical
        /// bytes entirely, not present-and-empty: an empty string is a value the
        /// server would have to agree to hash.
        let pushSealPublicKeyHex: String?
        let serverEphemeralX25519PublicKeyHex: String
        let x25519PublicKeyHex: String

        /// Field order is the sorted UTF-8 byte order of the key names; the
        /// domain tag is a fixed member of the signed context.
        var sortedFields: [(String, String)] {
            var fields: [(String, String)] = [
                ("account_id", accountID),
                ("challenge_id", challengeID),
                ("device_name", deviceName),
                ("domain", "rdv-v1/enroll"),
                ("ed25519_pubkey_hex", ed25519PublicKeyHex),
                ("nonce", nonceHex),
                ("platform", platform),
            ]
            // Sorts between `platform` and `server_eph_...` — inserted in place
            // rather than appended, since the canonical bytes are defined by key
            // order and appending would put it after `x25519_pubkey_hex`.
            if let pushSealPublicKeyHex {
                fields.append(("push_seal_pubkey_hex", pushSealPublicKeyHex))
            }
            fields.append(("server_eph_x25519_pubkey", serverEphemeralX25519PublicKeyHex))
            fields.append(("x25519_pubkey_hex", x25519PublicKeyHex))
            return fields
        }
    }

    /// Computes canonical bytes, context hash, Ed25519 signature over the hash,
    /// and the X25519 DH-derived HMAC proof.
    static func proofs(
        context: EnrollContext,
        x25519PrivateKey: Curve25519.KeyAgreement.PrivateKey,
        ed25519PrivateKey: Curve25519.Signing.PrivateKey
    ) throws -> Proofs {
        let canonical = canonicalJSON(context)
        let contextHash = Data(SHA256.hash(data: canonical))

        // Ed25519 signs the 32-byte hash itself, not the canonical JSON.
        let signature = try ed25519PrivateKey.signature(for: contextHash)

        // pop_key = SHA-256("rdv-v1 pop" || X25519(device_priv, server_eph_pub));
        // proof = HMAC-SHA256(pop_key, context_hash).
        guard let serverEphemeral = HexEncoding.decode(context.serverEphemeralX25519PublicKeyHex),
              serverEphemeral.count == 32
        else {
            throw EnrollmentError.invalidServerChallenge("server ephemeral key is not 32 bytes")
        }
        let serverKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverEphemeral)
        let shared = try x25519PrivateKey.sharedSecretFromKeyAgreement(with: serverKey)
        var popKeyInput = Data("rdv-v1 pop".utf8)
        shared.withUnsafeBytes { popKeyInput.append(contentsOf: $0) }
        let popKey = SymmetricKey(data: Data(SHA256.hash(data: popKeyInput)))
        let proof = HMAC<SHA256>.authenticationCode(for: contextHash, using: popKey)

        return Proofs(
            canonicalContext: canonical,
            contextHashHex: HexEncoding.encode(contextHash),
            ed25519SignatureHex: HexEncoding.encode(Data(signature)),
            x25519ProofHex: HexEncoding.encode(Data(proof)))
    }

    /// Minimal canonical JSON for the flat, all-string enroll context: sorted
    /// keys, no whitespace, standard JSON string escaping. Kept private so
    /// nothing else can feed unsorted or non-string material through it.
    private static func canonicalJSON(_ context: EnrollContext) -> Data {
        var out = "{"
        var first = true
        for (key, value) in context.sortedFields {
            if !first { out += "," }
            first = false
            out += "\"\(escape(key))\":\"\(escape(value))\""
        }
        out += "}"
        return Data(out.utf8)
    }

    /// JSON string escaping per RFC 8259: quote, backslash, and control
    /// characters. Non-ASCII passes through as UTF-8 (canonical form does not
    /// use \u escapes for printable characters).
    private static func escape(_ string: String) -> String {
        var out = ""
        out.reserveCapacity(string.count)
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let scalar where scalar.value < 0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

enum EnrollmentError: LocalizedError, Equatable {
    case invalidServerChallenge(String)
    case notPersonalAccount(httpStatus: Int? = nil)
    case server(String, httpStatus: Int? = nil)
    case loginVerificationFailed(status: String)
    case accountMismatch(recorded: String, signingIn: String)
    case accountUnverifiable
    case accountSettingsUnreadable
    case accountPinMalformed
    case accountChanged
    /// The service refused the request and named why with a code. Kept as its own
    /// case so a caller that must act on a particular refusal compares the code
    /// rather than parsing the sentence, which the service may reword.
    case refused(code: String, message: String, httpStatus: Int? = nil)
    /// `503 approval_unavailable`: the account is part way through changing
    /// how it approves new devices and is not enrolling any for now. Try the
    /// whole enrollment again after the delay.
    case approvalUnavailable(retryAfterSeconds: UInt64)
    /// `429` while a device is being added: the account takes no request from
    /// this phone for now. Without a date the service gave no time.
    case notYet(code: String, until: Date?)

    /// The service can't send email to the address, so it sent no code.
    var isUndeliverableEmail: Bool {
        if case .refused(code: "email_undeliverable", _, httpStatus: 422) = self { return true }
        return false
    }

    /// The service's refusal code, when it gave one.
    var refusalCode: String? {
        if case let .refused(code, _, _) = self { return code }
        if case .approvalUnavailable = self { return "approval_unavailable" }
        if case let .notYet(code, _) = self { return code }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case let .refused(_, message, _):
            return message
        case .approvalUnavailable:
            return "Your account is changing how it approves new devices. Try again in a minute."
        case let .notYet(code, until):
            return Self.notYetSentence(code, until: until)
        case let .invalidServerChallenge(message):
            return "enrollment challenge invalid: \(message)"
        case .notPersonalAccount:
            return Self.notPersonalAccountSentence
        case let .loginVerificationFailed(status):
            return Self.loginVerificationSentence(status) ?? "Sign-in failed (\(status))."
        case let .accountMismatch(recorded, signingIn):
            return "This device is recorded under account \(recorded), and this sign-in "
                + "is for \(signingIn). Moving it would hide the computer from this device."
        case .accountUnverifiable: return "The account could not be verified."
        case .accountSettingsUnreadable: return "The stored account settings could not be read."
        case .accountPinMalformed: return "The recorded account is invalid."
        case .accountChanged: return "The recorded account changed during sign-in."
        case let .server(message, _):
            return message
        }
    }

    static let notPersonalAccountSentence = "This isn't a personal account. Sign in with your own CortexKit account."

    static func notYetSentence(_ code: String, until: Date?, clock: DeviceApprovalClock = .init(now: .now)) -> String {
        // The minute in which the pause ends would still be refused.
        let moment = until.map { clock.moment($0.addingTimeInterval(59)) }
        switch code {
        case "enrollment_cooldown":
            // It lasts a day after a request of this phone was withdrawn or declined.
            return "The last request from this phone was cancelled. You can ask again " + (moment ?? "in a day") + "."
        case "pending_limit":
            // Waiting doesn't help here, so the time isn't told.
            return "Too many devices are already waiting for your approval. Answer one of them on another device, then try again."
        default:
            return "Too many tries just now. Try again " + (moment ?? "in a few minutes") + "."
        }
    }

    static func loginVerificationSentence(_ status: String) -> String? {
        switch status {
        case "invalid": return "That code didn't match. Check the digits and try again."
        case "expired": return "That code expired. Request a new one."
        case "too_many_attempts": return "Too many attempts. Request a new code."
        default: return nil
        }
    }
}
