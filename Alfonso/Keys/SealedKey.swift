import Foundation

enum SealedKey {
    enum Material: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        case apiKey(String)
        case appStoreConnect(issuerID: String, keyID: String, privateKey: String)
        case namedFields([String: String])

        var description: String { "SealedKey.Material" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }

        var form: SignInStatuses.KeyForm? {
            switch self {
            case .apiKey: .apiKey
            case .appStoreConnect: .appStoreConnect
            case .namedFields: nil
            }
        }

        fileprivate func validatedFields() throws -> [String: String] {
            switch self {
            case .apiKey(let key):
                guard key.utf8.count <= maximumPlaintextBytes else { throw Fault.plaintextTooLong }
                guard CatalogJSON.isNotBlank(key) else { throw Fault.blankField }
                return ["key": key]
            case let .appStoreConnect(issuerID, keyID, privateKey):
                var fields: [String: String] = [:]
                for (field, value) in zip(SignInStatuses.KeyForm.appStoreConnectFields, [issuerID, keyID, privateKey]) {
                    guard value.utf8.count <= field.maxBytes else { throw Fault.fieldTooLong }
                    guard CatalogJSON.isNotBlank(value) else { throw Fault.blankField }
                    fields[field.name] = value
                }
                return fields
            case .namedFields(let fields):
                for value in fields.values {
                    guard value.utf8.count <= 512 else { throw Fault.fieldTooLong }
                    guard CatalogJSON.isNotBlank(value) else { throw Fault.blankField }
                }
                return fields
            }
        }
    }

    struct Prepared: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        let request: [String: String]
        let depositID: String
        let aad: Data

        var description: String { String(describing: Self.self) }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [:]) }

        fileprivate init(request: [String: String], depositID: String, aad: Data) {
            self.request = request
            self.depositID = depositID
            self.aad = aad
        }
    }

    enum Fault: Error, Equatable {
        case invalidProvider, invalidLabel, invalidConnectRef, materialDoesNotMatchProvider
        case blankField, fieldTooLong, plaintextTooLong, invalidEncoding, invalidEncapsulation, ciphertextTooLong
    }

    private static let info = Data("ck-key-deposit/v1".utf8)
    private static let maximumPlaintextBytes = SecretModule.maximumCiphertextBytes - 16

    static func prepare(
        target: SecretDepositTarget, provider: String, label: String?, connectRef: String,
        material: Material, sender: SecretDepositKey
    ) throws -> Prepared {
        guard SignInStatuses.isProviderID(provider) else { throw Fault.invalidProvider }
        guard material.form == (provider == "appstoreconnect" ? .appStoreConnect : .apiKey) else {
            throw Fault.materialDoesNotMatchProvider
        }
        guard isValidReference(connectRef) else { throw Fault.invalidConnectRef }
        return try seal(target: target, provider: provider, label: label, connectRef: connectRef, material: material, sender: sender)
    }

    static func prepare(
        target: SecretDepositTarget, provider: String, label: String, material: Material, sender: SecretDepositKey
    ) throws -> Prepared {
        guard case .namedFields(let fields) = material, let names = botFieldNames(provider), Set(fields.keys) == names else {
            throw Fault.materialDoesNotMatchProvider
        }
        return try seal(target: target, provider: provider, label: label, connectRef: nil, material: material, sender: sender)
    }

    static func botFieldNames(_ provider: String) -> Set<String>? {
        switch provider {
        case "telegram-bot", "discord-bot": ["bot_token"]
        case "slack-bot": ["user_token", "bot_token", "app_token"]
        default: nil
        }
    }

    private static func seal(
        target: SecretDepositTarget, provider: String, label: String?, connectRef: String?,
        material: Material, sender: SecretDepositKey
    ) throws -> Prepared {
        try SecretRules.validateMemberID(target.memberID)
        let depositID = CrockfordULID.makeNow()
        var request = ["deposit_id": depositID, "member_id": target.memberID, "provider": provider]
        request["connect_ref"] = connectRef
        guard isValidLabel(label) else { throw Fault.invalidLabel }
        if let label, !label.isEmpty {
            request["label"] = label
        }

        // The fixed ASCII member names sort in byte order in the canonical writer.
        // Encode the metadata before adding the two binary fields so the request
        // and the data authenticated by the seal cannot diverge.
        guard let aad = SecretCanonicalJSON.encode(request),
              var plaintext = SecretCanonicalJSON.encode(try material.validatedFields()) else { throw Fault.invalidEncoding }
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        guard plaintext.count <= maximumPlaintextBytes else { throw Fault.plaintextTooLong }
        let sealed = try sender.seal(plaintext: plaintext, aad: aad, recipientPublicKey: target.publicKey, info: info)
        let binary = try encodeSeal(sealed)
        request["enc_b64url"] = binary.enc
        request["ciphertext_b64url"] = binary.ciphertext
        return Prepared(request: request, depositID: depositID, aad: aad)
    }

    static func encodeSeal(_ sealed: SealedDeposit) throws -> (enc: String, ciphertext: String) {
        guard sealed.enc.count == 32 else { throw Fault.invalidEncapsulation }
        guard sealed.ciphertext.count <= SecretModule.maximumCiphertextBytes else { throw Fault.ciphertextTooLong }
        return (Base64URL.encode(sealed.enc), Base64URL.encode(sealed.ciphertext))
    }

    /// The connection reference the vault accepts: 1 to 128 bytes of ASCII
    /// letters, digits, periods, hyphens, underscores or colons.
    static func isValidReference(_ value: String) -> Bool {
        isToken(value, limit: 128, permitsColon: true)
    }

    /// A missing or empty label is left out of the request. Any other label,
    /// including one made only of spaces, must be 1 to 64 bytes of ASCII
    /// letters, digits, periods, hyphens or underscores.
    static func isValidLabel(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return true }
        return isToken(value, limit: 64, permitsColon: false)
    }

    private static func isToken(_ value: String, limit: Int, permitsColon: Bool) -> Bool {
        (1...limit).contains(value.utf8.count) && value.utf8.allSatisfy {
            switch $0 {
            case 65...90, 97...122, 48...57, 45, 46, 95: true
            case 58: permitsColon
            default: false
            }
        }
    }
}
