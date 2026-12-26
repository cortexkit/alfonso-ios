import Foundation

/// What the phone knows about one computer's vault, as the vault told it.
///
/// `secret.deposit_keys` answers both facts a deposit needs — the computer's own
/// member id and the deposit key to seal to — and the vault refuses a deposit
/// whose member id is not its own. Holding them together in one value is what
/// keeps a deposit from mixing a member id read from one computer with a key
/// read from another.
struct SecretDepositTarget: Equatable, Sendable {
    let memberID: String
    /// The 32-byte X25519 key the phone seals to. Only ever a `current` key.
    let publicKey: Data
    /// The key's own id, for a diagnostic that names a key without naming bytes.
    let keyID: String

    /// The target read from `secret.deposit_keys`.
    init(_ reply: SecretReply.DepositKeys) throws(SecretFault) {
        guard let current = reply.current else { throw .noRecipientKey }
        self.memberID = reply.memberID
        self.publicKey = current.publicKey
        self.keyID = current.keyID
    }
}

/// One secret ready to deposit: the request body and the values the deposit
/// digest is taken over.
///
/// Sealing and validation are one step because they cannot be separated safely.
/// The vault rebuilds the AAD from the request's own fields; sealing before those
/// fields are what the body says would produce a ciphertext the vault cannot
/// open, and refusing after sending would leave a deposit the computer has to
/// reconcile. So `prepare` checks everything locally, frames the AAD and the
/// plaintext from the same values it puts in the body, seals, checks the size,
/// and hands back a body that is ready to send.
enum SecretDeposit {
    struct Prepared: Sendable {
        /// The unchanged string fields. Extended array fields are kept in
        /// `extendedScope` and added only at the deposit transport boundary.
        let request: [String: String]
        let depositID: String
        /// The AAD the ciphertext is bound to, kept so a test and a diagnostic
        /// can rebuild the digest the vault records.
        let aad: Data
        var extendedScope: SecretExtendedScope? = nil
        var localScope: SecretLocalProgramScope? = nil
    }

    /// Prepares an API key's deposit.
    ///
    /// `depositID` is a canonical ULID the caller minted; the vault's tombstone
    /// makes a repeated id idempotent and a reused one a `deposit_conflict`, so
    /// a caller retrying after a lost reply must pass the same id.
    static func prepare(
        depositID: String,
        target: SecretDepositTarget,
        name: String,
        host: String,
        pathPrefix: String?,
        location: SecretLocation,
        key: String,
        sender: SecretDepositKey
    ) throws(SecretFault) -> Prepared {
        try CrockfordULID.requireCanonical(depositID, as: .depositID)
        let scope = SecretScope.apiKey(host: host, pathPrefix: pathPrefix, location: location)
        let material = SecretMaterial.apiKey(key)
        return try prepare(
            depositID: depositID, target: target, name: name, scope: scope, material: material,
            body: { (sealed) throws(SecretFault) in
                try SecretRequest.depositAPIKey(
                    depositID: depositID, memberID: target.memberID, name: name, scope: scope,
                    sealed: sealed)
            }, sender: sender)
    }

    /// Prepares a site login's deposit. `origin` is canonicalized first, so the
    /// text in the body is the text the vault stores and rebuilds the AAD from.
    static func prepare(
        depositID: String,
        target: SecretDepositTarget,
        name: String,
        origin: String,
        username: String,
        password: String,
        otpauth: String?,
        sender: SecretDepositKey
    ) throws(SecretFault) -> Prepared {
        try CrockfordULID.requireCanonical(depositID, as: .depositID)
        let canonicalOrigin = try SecretRules.canonicalOrigin(origin)
        let scope = SecretScope.siteLogin(origin: canonicalOrigin)
        let material = SecretMaterial.siteLogin(username: username, password: password, otpauth: otpauth)
        return try prepare(
            depositID: depositID, target: target, name: name, scope: scope, material: material,
            body: { sealed in
                SecretRequest.depositSiteLogin(
                    depositID: depositID, memberID: target.memberID, name: name,
                    origin: canonicalOrigin, sealed: sealed)
            }, sender: sender)
    }

    /// Prepares an extended scope without normalizing its sent order.
    static func prepare(
        depositID: String, target: SecretDepositTarget, name: String,
        scope: SecretExtendedScope, material: SecretMaterial, sender: SecretDepositKey
    ) throws(SecretFault) -> Prepared {
        try CrockfordULID.requireCanonical(depositID, as: .depositID)
        let scope = SecretScope.extended(scope)
        guard scope.kind == material.kind else { throw .locationNotUnderstood }
        return try prepare(
            depositID: depositID, target: target, name: name, scope: scope, material: material,
            body: { sealed in
                ["deposit_id": depositID, "member_id": target.memberID, "name": name,
                 "kind": scope.kind.rawValue, "enc_b64url": Base64URL.encode(sealed.enc),
                 "ciphertext_b64url": Base64URL.encode(sealed.ciphertext)]
            }, sender: sender)
    }

    private static func prepare(
        depositID: String,
        target: SecretDepositTarget,
        name: String,
        scope: SecretScope,
        material: SecretMaterial,
        body: (SealedDeposit) throws(SecretFault) -> [String: String],
        sender: SecretDepositKey
    ) throws(SecretFault) -> Prepared {
        try SecretRules.validateName(name)
        try SecretRules.validateMemberID(target.memberID)
        try scope.validate()
        try material.validate()
        let aad = SecretFraming.depositAAD(
            depositID: depositID, memberID: target.memberID, name: name, scope: scope)
        var plaintext = SecretFraming.depositPlaintext(material)
        // The framed plaintext is the secret itself; it is zeroed as soon as it
        // is sealed, whether or not the seal succeeded.
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        let sealed: SealedDeposit
        do {
            sealed = try sender.seal(plaintext: plaintext, aad: aad, recipientPublicKey: target.publicKey)
        } catch let fault as SecretFault {
            throw fault
        } catch {
            // Any other sealing error is reported as a recipient key that can't
            // be sealed to.
            throw SecretFault.noRecipientKey
        }
        // The vault's own cap is on the ciphertext, which is the plaintext plus
        // a 16-byte tag, so checking here refuses locally exactly what the vault
        // would refuse with `limit_exceeded`.
        guard sealed.ciphertext.count <= SecretModule.maximumCiphertextBytes else {
            throw SecretFault.ciphertextTooLong
        }
        return try Prepared(request: body(sealed), depositID: depositID, aad: aad, extendedScope: scope.extended)
    }

    static func prepareSudo(
        depositID: String, target: SecretDepositTarget, name: String,
        scope: SecretLocalProgramScope, password: String, sender: SecretDepositKey
    ) throws(SecretFault) -> Prepared {
        try CrockfordULID.requireCanonical(depositID, as: .depositID)
        var prepared = try prepare(
            depositID: depositID, target: target, name: name, scope: .localProgram(scope), material: .sudoPassword(password),
            body: { sealed in
                ["deposit_id": depositID, "member_id": target.memberID, "name": name, "kind": "local_program",
                 "program": "sudo", "use": "sudo_password", "enc_b64url": Base64URL.encode(sealed.enc),
                 "ciphertext_b64url": Base64URL.encode(sealed.ciphertext)]
            }, sender: sender)
        prepared.localScope = scope
        return prepared
    }
}

extension CrockfordULID {
    static func requireCanonical(
        _ text: String, as field: SecretFault.IDField
    ) throws(SecretFault) {
        guard isCanonical(text) else {
            switch field {
            case .depositID: throw .depositIDNotCanonicalULID(field)
            case .grantID: throw .grantIDNotCanonicalULID
            }
        }
    }
}
