import Foundation
import SubcFed

/// A fleet list authenticated under the caller's trusted root. It does not
/// expire. Consumers must still verify the product's signature and validity rules.
struct FleetKeyList {
    static let format = "cortexkit-keys/v1"

    /// The caller supplies a root from its own trust store, not from the envelope.
    /// A production caller must supply its pinned `fleet-root-1` key.
    struct Trust {
        let keyID: String
        let publicKey: Data
    }

    enum Purpose: String {
        case releaseIndex = "release-index"
        case deviceRecord = "device-record"
        case peerCheck = "peer-check"
        case harnessVersions = "harness-versions"
        case botPolicy = "bot-policy"
        case catalogRoot = "catalog-root"
        case publisherCert = "publisher-cert"
        case modelsRelease = "models-release"
        /// Signs the certificates that an account's signing key gets.
        case accountKey = "account-key"

        func accepts(_ kind: CatalogProof.Kind) -> Bool {
            switch self {
            case .catalogRoot: kind != .publisherCert
            case .publisherCert: kind == .publisherCert
            default: false
            }
        }
    }

    enum State: String {
        case active, retired, compromised
    }

    struct Identity: Hashable {
        let purpose: String
        let keyID: String
    }

    struct SequenceProof: Equatable {
        let sequence: UInt64
        let sha256: Data
    }

    struct CatalogProof: Hashable {
        enum Kind: String {
            case registryKey = "registry-key"
            case defaults, tombstone
            case publisherCert = "publisher-cert"
        }

        let kind: Kind
        let sha256: Data

        fileprivate func precedes(_ other: Self) -> Bool {
            if kind == other.kind { return sha256.lexicographicallyPrecedes(other.sha256) }
            return kind.rawValue.utf8.lexicographicallyPrecedes(other.kind.rawValue.utf8)
        }
    }

    struct ModelsCheckpoint: Equatable {
        let release: UInt64
        let stateHash: Data
        let snapshotSHA256: Data
        let historySHA256: Data
    }

    enum Cutoff: Equatable {
        case sequence(SequenceProof)
        case catalog([CatalogProof])
        case models(ModelsCheckpoint)
        case opaque(FleetKeyListJSON)
    }

    struct Entry: Equatable {
        let identity: Identity
        let publicKey: Data
        let state: State
        let cutoff: Cutoff?
    }

    enum Refusal: Error, Equatable {
        case envelopeTooLarge, documentTooLarge
        case envelopeJSON(FleetKeyListJSON.Failure), documentJSON(FleetKeyListJSON.Failure)
        case envelopeShape, wrongRoot, signatureEncoding, invalidRootKey, invalidSignature
        case documentShape, unsupportedFormat, sequence, issuedAt, emptyKeys
        case entryShape, purpose, keyID, publicKey, state, cutoff
        case duplicateIdentity, reusedPublicKey, rootUsedAsSigner, multipleActivePublisherIssuers
    }

    let envelope: Data
    let document: Data
    let documentSHA256: Data
    let sequence: UInt64
    let issuedAt: String
    let entries: [Entry]
    private let trust: Trust
    private let byIdentity: [Identity: Entry]

    private init(envelope: Data, document: Data, digest: Data, sequence: UInt64, issuedAt: String,
                 entries: [Entry], byIdentity: [Identity: Entry], trust: Trust) {
        self.envelope = envelope
        self.document = document
        self.documentSHA256 = digest
        self.sequence = sequence
        self.issuedAt = issuedAt
        self.entries = entries
        self.byIdentity = byIdentity
        self.trust = trust
    }

    static func verify(_ envelope: Data, trust: Trust) throws(Refusal) -> Self {
        guard envelope.count <= 1_048_576 else { throw .envelopeTooLarge }
        let signed: FleetKeyListJSON
        do { signed = try FleetKeyListJSON.parse(envelope) } catch { throw .envelopeJSON(error) }
        guard case .object(let fields) = signed, fields.hasExactly("document", "key_id", "signature"),
              case .string(let document) = fields["document"],
              case .string(let keyID) = fields["key_id"],
              case .string(let signatureHex) = fields["signature"] else { throw .envelopeShape }
        guard keyID == Data(trust.keyID.utf8) else { throw .wrongRoot }
        guard let signature = hex(signatureHex, byteCount: 64) else { throw .signatureEncoding }
        guard document.count <= 262_144 else { throw .documentTooLarge }
        guard validateEd25519Point(trust.publicKey) else { throw .invalidRootKey }

        // The digest covers the exact decoded string bytes, not canonical JSON.
        let digest = EnrollmentSignature.sha256(document)
        var message = Data(format.utf8)
        message.append(0)
        message.append(digest)
        guard EnrollmentSignature.verifies(signature, for: message, publicKey: trust.publicKey) else {
            throw .invalidSignature
        }

        let value: FleetKeyListJSON
        do { value = try FleetKeyListJSON.parse(document) } catch { throw .documentJSON(error) }
        return try read(value, envelope: envelope, document: document, digest: digest, trust: trust)
    }

    private static func read(_ value: FleetKeyListJSON, envelope: Data, document: Data, digest: Data,
                             trust: Trust) throws(Refusal) -> Self {
        guard case .object(let fields) = value, fields.hasExactly("format", "seq", "issued_at", "keys") else {
            throw .documentShape
        }
        guard fields["format"] == .string(Data(format.utf8)) else { throw .unsupportedFormat }
        guard case .integer(let sequence) = fields["seq"] else { throw .sequence }
        guard case .string(let stamp) = fields["issued_at"], isGregorianUTC(stamp) else { throw .issuedAt }
        guard case .array(let keys) = fields["keys"], !keys.isEmpty else { throw .emptyKeys }
        var entries: [Entry] = []
        var byIdentity: [Identity: Entry] = [:]
        var publicKeys: Set<Data> = []
        var activePublisher = false
        for key in keys {
            let entry = try readEntry(key)
            guard byIdentity[entry.identity] == nil else { throw .duplicateIdentity }
            guard entry.publicKey != trust.publicKey else { throw .rootUsedAsSigner }
            guard publicKeys.insert(entry.publicKey).inserted else { throw .reusedPublicKey }
            if entry.identity.purpose == Purpose.publisherCert.rawValue, entry.state == .active {
                guard !activePublisher else { throw .multipleActivePublisherIssuers }
                activePublisher = true
            }
            entries.append(entry)
            byIdentity[entry.identity] = entry
        }
        return Self(envelope: envelope, document: document, digest: digest, sequence: sequence,
                    issuedAt: String(decoding: stamp, as: UTF8.self), entries: entries,
                    byIdentity: byIdentity, trust: trust)
    }

    private static func readEntry(_ value: FleetKeyListJSON) throws(Refusal) -> Entry {
        guard case .object(let entry) = value,
              entry.hasExactly("purpose", "key_id", "public_key", "state") ||
              entry.hasExactly("purpose", "key_id", "public_key", "state", "cutoff") else { throw .entryShape }
        guard case .string(let purposeBytes) = entry["purpose"], validPurpose(purposeBytes) else { throw .purpose }
        guard case .string(let id) = entry["key_id"], validKeyID(id) else { throw .keyID }
        guard case .string(let encodedKey) = entry["public_key"], let publicKey = hex(encodedKey),
              validateEd25519Point(publicKey) else { throw .publicKey }
        guard case .string(let stateBytes) = entry["state"],
              let state = State(rawValue: String(decoding: stateBytes, as: UTF8.self)),
              state.rawValue.utf8.elementsEqual(stateBytes) else { throw .state }
        let purpose = String(decoding: purposeBytes, as: UTF8.self)
        let identity = Identity(purpose: purpose, keyID: String(decoding: id, as: UTF8.self))
        let cutoff: Cutoff?
        if let value = entry["cutoff"] {
            guard state != .active else { throw .cutoff }
            cutoff = try readCutoff(value, purpose: Purpose(rawValue: purpose))
        } else {
            cutoff = nil
        }
        return Entry(identity: identity, publicKey: publicKey, state: state, cutoff: cutoff)
    }

    private static func readCutoff(_ value: FleetKeyListJSON, purpose: Purpose?) throws(Refusal) -> Cutoff {
        switch purpose {
        case .releaseIndex, .deviceRecord, .peerCheck, .accountKey:
            throw .cutoff
        case .harnessVersions, .botPolicy:
            guard case .object(let fields) = value, fields.hasExactly("seq", "sha256"),
                  case .integer(let sequence) = fields["seq"], let sha256 = hash(fields["sha256"]) else { throw .cutoff }
            return .sequence(SequenceProof(sequence: sequence, sha256: sha256))
        case .catalogRoot, .publisherCert:
            guard let purpose, case .array(let array) = value, !array.isEmpty else { throw .cutoff }
            var proofs: [CatalogProof] = []
            for item in array {
                guard case .object(let fields) = item, fields.hasExactly("kind", "sha256"),
                      case .string(let kindBytes) = fields["kind"],
                      let kind = CatalogProof.Kind(rawValue: String(decoding: kindBytes, as: UTF8.self)),
                      kind.rawValue.utf8.elementsEqual(kindBytes),
                      purpose.accepts(kind), let sha256 = hash(fields["sha256"]) else { throw .cutoff }
                let proof = CatalogProof(kind: kind, sha256: sha256)
                if let previous = proofs.last, !previous.precedes(proof) { throw .cutoff }
                proofs.append(proof)
            }
            return .catalog(proofs)
        case .modelsRelease:
            guard case .object(let fields) = value,
                  fields.hasExactly("release", "state_hash", "snapshot_sha256", "history_sha256"),
                  case .integer(let release) = fields["release"], let state = hash(fields["state_hash"]),
                  let snapshot = hash(fields["snapshot_sha256"]), let history = hash(fields["history_sha256"]) else {
                throw .cutoff
            }
            return .models(ModelsCheckpoint(release: release, stateHash: state,
                                            snapshotSHA256: snapshot, historySHA256: history))
        case nil:
            switch value {
            case .object(let fields) where !fields.isEmpty: return .opaque(value)
            case .array(let elements) where !elements.isEmpty: return .opaque(value)
            default: throw .cutoff
            }
        }
    }

    private static func hash(_ value: FleetKeyListJSON?) -> Data? {
        guard case .string(let encoded) = value else { return nil }
        return hex(encoded)
    }

    private static func validateEd25519Point(_ bytes: Data) -> Bool {
        guard bytes.count == 32 else { return false }
        return (try? DeviceApprovalGrammar.ed25519(HexEncoding.encode(bytes), field: "public_key")) != nil
    }

    private static func hex(_ bytes: Data, byteCount: Int = 32) -> Data? {
        guard bytes.count == byteCount * 2, bytes.allSatisfy({ isDigit($0) || (0x61...0x66).contains($0) }) else {
            return nil
        }
        return HexEncoding.decode(String(decoding: bytes, as: UTF8.self))
    }

    private static func validPurpose(_ bytes: Data) -> Bool {
        guard bytes.count <= 64, let first = bytes.first, isLowercase(first) else { return false }
        return bytes.dropFirst().allSatisfy { isLowercase($0) || isDigit($0) || $0 == 0x2d }
    }

    private static func validKeyID(_ bytes: Data) -> Bool {
        guard bytes.count <= 64, let first = bytes.first, isLowercase(first) || isDigit(first) else { return false }
        return bytes.dropFirst().allSatisfy { byte in
            isLowercase(byte) || isDigit(byte) || [0x2e, 0x5f, 0x3a, 0x2d].contains(byte)
        }
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
    private static func isLowercase(_ byte: UInt8) -> Bool { (0x61...0x7a).contains(byte) }

    private static func isGregorianUTC(_ stamp: Data) -> Bool {
        let bytes = Array(stamp)
        guard bytes.count == 20, bytes[4] == 0x2d, bytes[7] == 0x2d, bytes[10] == 0x54,
              bytes[13] == 0x3a, bytes[16] == 0x3a, bytes[19] == 0x5a else { return false }

        func number(_ range: Range<Int>) -> Int? {
            let digits = bytes[range]
            guard digits.allSatisfy(isDigit) else { return nil }
            return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }
        guard let year = number(0..<4), year > 0, let month = number(5..<7), (1...12).contains(month),
              let day = number(8..<10), let hour = number(11..<13), hour < 24,
              let minute = number(14..<16), minute < 60, let second = number(17..<19), second < 60 else { return false }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let monthDays = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...monthDays[month - 1]).contains(day)
    }
}

extension FleetKeyList {
    enum Transition: String {
        case same, advance
    }

    enum TransitionRefusal: Error, Equatable {
        case rootChanged, sequenceConflict, lowerSequence, earlierIssueTime
        case missingIdentity, reboundIdentity, stateRegression, cutoffWidened
    }

    /// Compares authenticated lists without persisting either one. The caller
    /// must repeat the check against the latest committed list before a write.
    func transition(from previous: Self) throws(TransitionRefusal) -> Transition {
        guard trust.keyID.utf8.elementsEqual(previous.trust.keyID.utf8),
              trust.publicKey == previous.trust.publicKey else { throw .rootChanged }
        if sequence == previous.sequence {
            guard documentSHA256 == previous.documentSHA256 else { throw .sequenceConflict }
            return .same
        }
        guard sequence > previous.sequence else { throw .lowerSequence }
        // The fixed-width Gregorian UTC grammar sorts in chronological order.
        guard issuedAt >= previous.issuedAt else { throw .earlierIssueTime }
        for old in previous.entries {
            guard let entry = byIdentity[old.identity] else { throw .missingIdentity }
            guard entry.publicKey == old.publicKey else { throw .reboundIdentity }
            guard entry.state == old.state || old.state == .active ||
                    (old.state == .retired && entry.state == .compromised) else { throw .stateRegression }
            if old.state != .active, let updated = entry.cutoff, updated != old.cutoff {
                guard case .catalog(let oldProofs) = old.cutoff, case .catalog(let proofs) = updated,
                      Set(proofs).isSubset(of: Set(oldProofs)) else { throw .cutoffWidened }
            }
        }
        return .advance
    }

    enum StoredCopy {
        case neverStored
        case known(Data?)
    }

    enum StartupRefusal: Error, Equatable {
        case localStateDamaged, invalidBundle(Refusal), bundleTransition(TransitionRefusal)
    }

    /// Selects authenticated bytes for offline startup. The supplied store state
    /// must distinguish a clean install from loss of a previously committed list.
    /// This does not read or write storage, and the caller must commit advances.
    static func selectOffline(bundle: Data, stored: StoredCopy, trust: Trust) throws(StartupRefusal) -> Self {
        switch stored {
        case .neverStored:
            do { return try verify(bundle, trust: trust) } catch { throw .invalidBundle(error) }
        case .known(let bytes):
            guard let bytes, let local = try? verify(bytes, trust: trust) else { throw .localStateDamaged }
            guard let bundled = try? verify(bundle, trust: trust), bundled.sequence >= local.sequence else {
                return local
            }
            do { return try bundled.transition(from: local) == .advance ? bundled : local }
            catch { throw .bundleTransition(error) }
        }
    }
}

extension FleetKeyList {
    enum Strength: String {
        case active, history, installedPeer = "installed-peer", deny
    }

    enum SignerUse {
        case new
        case installedPeer
        case history(HistoryEvidence)
    }

    /// Values from product-specific verification, not claims from an unverified
    /// object. For models, a checkpoint match is not proof of prefix inclusion.
    enum HistoryEvidence: Equatable {
        case sequence(SequenceProof)
        case catalog(CatalogProof)
        case models(ModelsCheckpoint)
    }

    enum SignerRefusal: String, Error {
        case unknownKey = "unknown_key"
        case notActive = "not_active"
        case compromised
        case noHistoryException = "no_history_exception"
        case historyMismatch = "history_mismatch"
        case purposeMismatch = "purpose_mismatch"
    }

    func strongestUse(purpose: String, keyID: String) -> Strength {
        guard Self.validPurpose(Data(purpose.utf8)), let role = Purpose(rawValue: purpose),
              let entry = signer(role, keyID: keyID) else { return .deny }
        if entry.state == .active { return .active }
        if role == .peerCheck, entry.state == .retired { return .installedPeer }
        return entry.cutoff == nil ? .deny : .history
    }

    /// Applies only the list's signer restrictions, not the product's rules
    /// (such as the device record's one-hour lifetime or the policy opt-in).
    func eligibleKey(purpose: Purpose, keyID: String, for use: SignerUse) throws(SignerRefusal) -> Data {
        guard let entry = signer(purpose, keyID: keyID) else { throw .unknownKey }
        switch use {
        case .new:
            guard entry.state != .compromised else { throw .compromised }
            guard entry.state == .active else { throw .notActive }
        case .installedPeer:
            guard purpose == .peerCheck else { throw .purposeMismatch }
            guard entry.state != .compromised else { throw .compromised }
        case .history(let evidence):
            guard let cutoff = entry.cutoff else { throw .noHistoryException }
            let matches: Bool
            switch (cutoff, evidence) {
            case (.sequence(let expected), .sequence(let supplied)): matches = expected == supplied
            case (.catalog(let allowed), .catalog(let proof)):
                guard purpose.accepts(proof.kind) else { throw .purposeMismatch }
                matches = allowed.contains(proof)
            case (.models(let expected), .models(let supplied)): matches = expected == supplied
            default: throw .purposeMismatch
            }
            guard matches else { throw .historyMismatch }
        }
        return entry.publicKey
    }

    private func signer(_ purpose: Purpose, keyID: String) -> Entry? {
        guard Self.validKeyID(Data(keyID.utf8)) else { return nil }
        return byIdentity[Identity(purpose: purpose.rawValue, keyID: keyID)]
    }
}
