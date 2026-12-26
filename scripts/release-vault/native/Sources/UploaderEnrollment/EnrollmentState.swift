import CryptoKit
import Foundation
import Security

/// The enrollment state kept in the Keychain. Phases only move forward,
/// except that an explicit pending poll reply returns `collecting` to
/// `pending`.
enum EnrollmentState: Equatable {
    /// A fresh secret is stored but the vault has not yet acknowledged a
    /// proposal for it.
    case prepared(secret: String)
    /// The vault acknowledged the proposal under `requestID`.
    case pending(secret: String, requestID: String)
    /// A poll started; the secret was dropped before polling because the poll
    /// may consume the one-time token even if no reply arrives.
    case collecting(requestID: String)
    case denied(requestID: String)
    case approved(requestID: String, token: String, tokenGeneration: Int64)

    static let version = 1

    /// The stored form. Every phase stores the version, consumer and
    /// credential so a state written for another consumer, credential or
    /// schema is refused instead of reused.
    private struct Stored: Codable {
        var version: Int
        var consumer: String
        var credential: String
        var phase: String
        var requestId: String?
        var requestSecret: String?
        var token: String?
        var tokenGeneration: Int64?
    }

    enum DecodeError: Error { case invalid }

    func encoded() throws -> Data {
        var stored = Stored(
            version: Self.version,
            consumer: UploaderEnrollmentIdentity.consumer,
            credential: UploaderEnrollmentIdentity.credential,
            phase: ""
        )
        switch self {
        case .prepared(let secret):
            stored.phase = "prepared"
            stored.requestSecret = secret
        case .pending(let secret, let requestID):
            stored.phase = "pending"
            stored.requestSecret = secret
            stored.requestId = requestID
        case .collecting(let requestID):
            stored.phase = "collecting"
            stored.requestId = requestID
        case .denied(let requestID):
            stored.phase = "denied"
            stored.requestId = requestID
        case .approved(let requestID, let token, let generation):
            stored.phase = "approved"
            stored.requestId = requestID
            stored.token = token
            stored.tokenGeneration = generation
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(stored)
    }

    /// Accepts only the exact bytes `encoded()` would write for a valid state:
    /// unknown keys, missing or extra fields, other number or string spellings
    /// and invalid values are all refused.
    static func decode(_ data: Data) throws -> EnrollmentState {
        let stored: Stored
        do {
            stored = try JSONDecoder().decode(Stored.self, from: data)
        } catch {
            throw DecodeError.invalid
        }
        guard stored.version == version,
              stored.consumer == UploaderEnrollmentIdentity.consumer,
              stored.credential == UploaderEnrollmentIdentity.credential
        else { throw DecodeError.invalid }

        let state: EnrollmentState
        switch (stored.phase, stored.requestSecret, stored.requestId, stored.token, stored.tokenGeneration) {
        case ("prepared", let secret?, nil, nil, nil):
            state = .prepared(secret: secret)
        case ("pending", let secret?, let requestID?, nil, nil):
            state = .pending(secret: secret, requestID: requestID)
        case ("collecting", nil, let requestID?, nil, nil):
            state = .collecting(requestID: requestID)
        case ("denied", nil, let requestID?, nil, nil):
            state = .denied(requestID: requestID)
        case ("approved", nil, let requestID?, let token?, let generation?):
            state = .approved(requestID: requestID, token: token, tokenGeneration: generation)
        default:
            throw DecodeError.invalid
        }
        guard state.isValid, (try? state.encoded()) == data else { throw DecodeError.invalid }
        return state
    }

    var isValid: Bool {
        switch self {
        case .prepared(let secret):
            return EnrollmentFormat.isID(secret)
        case .pending(let secret, let requestID):
            guard EnrollmentFormat.isID(secret), EnrollmentFormat.isID(requestID),
                  let bytes = EnrollmentFormat.bytes(fromHex: secret)
            else { return false }
            return requestID != secret && requestID != EnrollmentFormat.sha256Hex(bytes)
        case .collecting(let requestID), .denied(let requestID):
            return EnrollmentFormat.isID(requestID)
        case .approved(let requestID, let token, let generation):
            return EnrollmentFormat.isID(requestID) && EnrollmentFormat.isID(token)
                && token != requestID && EnrollmentFormat.isTokenGeneration(generation)
        }
    }
}

/// Formats shared with the vault.
enum EnrollmentFormat {
    static let secretByteCount = 32

    /// The vault encodes request secrets, request IDs and tokens as 32 bytes
    /// of lowercase hex.
    static func isID(_ value: String) -> Bool {
        let utf8 = value.utf8
        return utf8.count == 64 && utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// The vault keeps generations as JSON numbers, so the largest value that
    /// survives the round trip exactly is 2^53 - 1.
    static let maximumTokenGeneration: Int64 = 9_007_199_254_740_991

    static func isTokenGeneration(_ value: Int64) -> Bool {
        (1...maximumTokenGeneration).contains(value)
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func bytes(fromHex value: String) -> [UInt8]? {
        guard isID(value) else { return nil }
        func nibble(_ c: UInt8) -> UInt8 { c <= 0x39 ? c - 0x30 : c - 0x61 + 10 }
        let chars = Array(value.utf8)
        return stride(from: 0, to: chars.count, by: 2).map { nibble(chars[$0]) << 4 | nibble(chars[$0 + 1]) }
    }

    /// The vault identifies a proposal by the SHA-256 of the raw secret
    /// bytes, not of their hex text.
    static func sha256Hex(_ bytes: [UInt8]) -> String {
        hex(SHA256.hash(data: bytes))
    }
}

/// Draws request secrets from the system's cryptographic random generator.
public struct SystemEnrollmentSecretSource: EnrollmentSecretSource {
    public init() {}

    public func randomBytes() throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: EnrollmentFormat.secretByteCount)
        let status = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw EnrollmentSecretError.unavailable }
        return bytes
    }
}

enum EnrollmentSecretError: Error { case unavailable }
