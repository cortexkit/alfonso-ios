import Foundation
import os
@testable import EnrollmentCLI
@testable import UploaderEnrollment

/// Three parts of invented text, in the shape of a signed token.
let syntheticToken = "synthetic-header.synthetic_claims.synthetic-signature"
let enrollmentToken = EnrollmentToken(value: String(repeating: "7d", count: 32))
let publicRequestID = String(repeating: "1c", count: 32)

func milliseconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

func storedState(_ state: EnrollmentState?) -> Data? { state.map { try! $0.encoded() } }

let approvedState = EnrollmentState.approved(requestID: publicRequestID, token: enrollmentToken.value, tokenGeneration: 1)

/// The vault's own recorded replies, copied unchanged from claustrum's tag
/// `token-key-v1.1` (crates/credentials-module/tests/fixtures/token-key-v1).
func sample(_ name: String) throws -> [String: Any] {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/token-key-v1/\(name).json")
    return try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] ?? [:]
}

/// A recorded reply with its placeholders filled in: the samples replace the
/// token with a marker, use another credential id and a fixed old expiry.
func servedResult(_ sampleCase: String = "unscoped", now: Date = Date()) throws -> [String: Any] {
    guard let recorded = try sample("scoped-read")[sampleCase] as? [String: Any],
          var result = recorded["result"] as? [String: Any] else { return [:] }
    result["credential_id"] = UploaderEnrollmentIdentity.credential
    result["payload"] = Array(syntheticToken.utf8).map(Int.init)
    result["expires_at_ms"] = milliseconds(now) + 1_140_000
    return result
}

/// Holds one state and counts the attempts to change it.
final class StoredState: EnrollmentStateStore {
    private let data: Data?
    private let failure: EnrollmentStoreError?
    private let _writes = OSAllocatedUnfairLock(initialState: 0)
    var writes: Int { _writes.withLock { $0 } }

    init(_ data: Data?, failure: EnrollmentStoreError? = nil) {
        self.data = data
        self.failure = failure
    }

    func load() throws -> Data? {
        if let failure { throw failure }
        return data
    }
    func create(_ state: Data) throws { _writes.withLock { $0 += 1 } }
    func replace(_ state: Data) throws { _writes.withLock { $0 += 1 } }
}

struct NoSecret: EnrollmentSecretSource {
    func randomBytes() throws -> [UInt8] { throw EnrollmentStoreError.unavailable }
}

/// A folder of its own for the real lock file, below the system's temporary
/// folder with any links in that path resolved.
struct LockFolder {
    let path: String

    init() throws {
        var name = [CChar]((FileManager.default.temporaryDirectory.path + "/uploader-lock-XXXXXX").utf8CString)
        guard mkdtemp(&name) != nil, let resolved = realpath(name, nil) else { throw EnrollmentStoreError.unavailable }
        path = String(cString: resolved)
        free(resolved)
    }

    func lock(waitUpTo: Duration = .zero) -> FileEnrollmentLock {
        FileEnrollmentLock(parentDirectory: path, waitUpTo: waitUpTo)
    }

    func remove() { try? FileManager.default.removeItem(atPath: path) }
}

/// Answers without a vault and counts how often it was asked.
final class CountingSource: AppleTokenSource {
    private let answer: @Sendable (EnrollmentToken) throws -> [UInt8]
    private let _asked = OSAllocatedUnfairLock(initialState: 0)
    var asked: Int { _asked.withLock { $0 } }

    init(_ answer: @escaping @Sendable (EnrollmentToken) throws -> [UInt8] = { _ in Array(syntheticToken.utf8) }) {
        self.answer = answer
    }

    func appleToken(enrollmentToken: EnrollmentToken) async throws -> [UInt8] {
        _asked.withLock { $0 += 1 }
        return try answer(enrollmentToken)
    }
}

struct NoVault: EnrollmentTransport {
    func connect() async throws -> any EnrollmentConnection { throw EnrollmentStoreError.unavailable }
}

func runner(store: StoredState, lock: any EnrollmentLock, source: any AppleTokenSource,
            transport: any EnrollmentTransport = NoVault(), pipeTimeout: Duration = .seconds(5)) -> CommandRunner {
    CommandRunner(enrollment: UploaderEnrollment(transport: transport, store: store, lock: lock, secretSource: NoSecret()),
                  reader: EnrollmentReader(store: store, lock: lock), appleTokens: source, pipeTimeout: pipeTimeout)
}

func statusLine(_ word: String) -> CommandOutcome {
    CommandOutcome(lines: [#"{"status":"\#(word)"}"#], succeeded: false)
}
