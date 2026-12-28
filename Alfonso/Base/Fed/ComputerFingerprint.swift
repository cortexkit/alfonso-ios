import CryptoKit
import Foundation

/// The short names that others give a computer after its static public key.
package enum ComputerFingerprint {
    /// How an advertisement on the local network names WHICH peer it belongs to.
    ///
    /// A truncated digest of the peer's transport key rather than the key itself:
    /// this device holds the pinned key and can compute the same value to match,
    /// while anything else listening learns that a host is present without
    /// gaining identity material. Eight bytes is the shape the push envelope
    /// already uses to name a sender's key.
    ///
    /// It identifies; it does not authenticate. Any machine can advertise any
    /// digest. What it cannot do is complete a Noise handshake as a key it does
    /// not hold, and that is what decides who this device ends up talking to.
    /// Sixteen bytes, the same fingerprint the federation layer already uses for
    /// a transport key — the value the daemon's own audit rows carry. Not the
    /// push envelope's eight-byte key id, which names a key in the SEALING domain;
    /// borrowing that truncation here would be a second scheme for one identity,
    /// wearing reuse as its justification.
    ///
    /// A wrong length does not fail loudly. It matches nothing, and a browse that
    /// recognises nothing looks exactly like a network with nothing on it.
    package static func of(_ staticPublicKey: Data) -> String {
        SHA256.hash(data: staticPublicKey).prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The id that approval statements give the vault of the computer whose
    /// pinned static public key is `computerID` (`PairedComputer.id`, the key
    /// in hex), or nil when that isn't a whole 32-byte key.
    package static func vaultMember(computerID: String?) -> String? {
        guard let computerID, let key = HexEncoding.decode(computerID), key.count == 32 else { return nil }
        return "fed-computer:" + of(key)
    }
}
