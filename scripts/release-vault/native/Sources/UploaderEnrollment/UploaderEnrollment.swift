import Foundation

/// Runs one propose or collect step for the fixed uploader consumer.
///
/// Each run holds the exclusive lock from before it reads the state until
/// after its last write, across every await, so two runs never interleave.
/// Every failure is reduced to a sanitized `EnrollmentResult`; no error detail
/// is returned or logged.
public struct UploaderEnrollment: Sendable {
    private let transport: any EnrollmentTransport
    private let store: any EnrollmentStateStore
    private let lock: any EnrollmentLock
    private let secretSource: any EnrollmentSecretSource

    public init(
        transport: any EnrollmentTransport,
        store: any EnrollmentStateStore,
        lock: any EnrollmentLock,
        secretSource: any EnrollmentSecretSource
    ) {
        self.transport = transport
        self.store = store
        self.lock = lock
        self.secretSource = secretSource
    }

    /// The production wiring: the data protection Keychain item, the lock
    /// file under the user's home directory, and system randomness.
    public static func live(transport: any EnrollmentTransport) -> UploaderEnrollment {
        UploaderEnrollment(
            transport: transport,
            store: KeychainEnrollmentStore(),
            lock: FileEnrollmentLock(),
            secretSource: SystemEnrollmentSecretSource()
        )
    }

    /// Runs the mode named by the command-line arguments (without the program
    /// name). Anything other than exactly `propose` or `collect` is refused
    /// before the lock or the state is touched.
    public func run(arguments: [String]) async -> EnrollmentResult {
        guard let mode = EnrollmentMode(arguments: arguments) else { return EnrollmentResult(.invalidMode) }
        return await run(mode)
    }

    public func run(_ mode: EnrollmentMode) async -> EnrollmentResult {
        do {
            let handle = try lock.acquire()
            defer { handle.release() }
            return try await runLocked(mode)
        } catch EnrollmentStoreError.missingEntitlement {
            return EnrollmentResult(.keychainEntitlementMissing)
        } catch EnrollmentStoreError.locked {
            return EnrollmentResult(.keychainLocked)
        } catch {
            return EnrollmentResult(.failed)
        }
    }

    private func runLocked(_ mode: EnrollmentMode) async throws -> EnrollmentResult {
        // A read error is never treated as missing state: that would replace
        // a stored request with a new one.
        let state = try store.load().map(EnrollmentState.decode)
        switch (state, mode) {
        case (.approved(let requestID, _, _)?, _):
            return EnrollmentResult(.approved, requestID: requestID)
        case (.denied(let requestID)?, _):
            return EnrollmentResult(.denied, requestID: requestID)
        case (.collecting(let requestID)?, _):
            // A previous poll's outcome is unknown; polling again is unsafe.
            return EnrollmentResult(.recoveryRequired, requestID: requestID)
        case (.pending(_, let requestID)?, .propose):
            return EnrollmentResult(.proposed, requestID: requestID)
        case (.pending(let secret, let requestID)?, .collect):
            return try await collect(secret: secret, requestID: requestID)
        case (.prepared(let secret)?, .propose):
            return try await propose(storedSecret: secret)
        case (nil, .propose):
            return try await propose(storedSecret: nil)
        case (.prepared?, .collect), (nil, .collect):
            return EnrollmentResult(.failed)
        }
    }

    private func propose(storedSecret: String?) async throws -> EnrollmentResult {
        let secretBytes: [UInt8]
        if let storedSecret {
            // Only a proposal that never reached `pending` is resent, with the
            // same secret: the vault answers a repeated proposal for one secret
            // with its original request ID.
            guard let bytes = EnrollmentFormat.bytes(fromHex: storedSecret) else { throw EnrollmentState.DecodeError.invalid }
            secretBytes = bytes
        } else {
            secretBytes = try secretSource.randomBytes()
            guard secretBytes.count == EnrollmentFormat.secretByteCount else { throw EnrollmentSecretError.unavailable }
            // Store the secret before the vault can learn its hash, so a lost
            // reply can be resumed instead of leaving an orphaned request.
            try store.create(EnrollmentState.prepared(secret: EnrollmentFormat.hex(secretBytes)).encoded())
        }
        let secret = EnrollmentFormat.hex(secretBytes)
        let secretHash = EnrollmentFormat.sha256Hex(secretBytes)
        let proposal = EnrollmentProposal(
            name: UploaderEnrollmentIdentity.consumer,
            displayName: UploaderEnrollmentIdentity.displayName,
            requestSecretHash: secretHash,
            requestedGrants: [EnrollmentGrant(exactSelector: UploaderEnrollmentIdentity.credential, operation: .read)]
        )
        return try await withConnection { connection in
            let requestID = try await connection.propose(proposal)
            let pending = EnrollmentState.pending(secret: secret, requestID: requestID)
            guard pending.isValid else { throw EnrollmentState.DecodeError.invalid }
            try store.replace(pending.encoded())
            return EnrollmentResult(.proposed, requestID: requestID)
        }
    }

    private func collect(secret: String, requestID: String) async throws -> EnrollmentResult {
        try await withConnection { connection in
            // Drop the secret before polling. Only an explicit pending reply
            // puts it back; any other outcome leaves no way to poll again.
            try store.replace(EnrollmentState.collecting(requestID: requestID).encoded())
            let recovery = EnrollmentResult(.recoveryRequired, requestID: requestID)
            let reply: EnrollmentPollReply
            do {
                reply = try await connection.poll(EnrollmentPoll(requestID: requestID, requestSecret: secret))
            } catch {
                return recovery
            }
            do {
                switch reply {
                case .pending:
                    try store.replace(EnrollmentState.pending(secret: secret, requestID: requestID).encoded())
                    return EnrollmentResult(.pending, requestID: requestID)
                case .denied:
                    try store.replace(EnrollmentState.denied(requestID: requestID).encoded())
                    return EnrollmentResult(.denied, requestID: requestID)
                case .approved(let name, let token, let generation):
                    let approved = EnrollmentState.approved(requestID: requestID, token: token, tokenGeneration: generation)
                    let secretHash = EnrollmentFormat.bytes(fromHex: secret).map(EnrollmentFormat.sha256Hex)
                    guard name == UploaderEnrollmentIdentity.consumer, approved.isValid,
                          token != secret, token != secretHash
                    else { return recovery }
                    try store.replace(approved.encoded())
                    return EnrollmentResult(.approved, requestID: requestID)
                }
            } catch {
                return recovery
            }
        }
    }

    /// Connects, runs `body`, and closes the connection on every path.
    private func withConnection(
        _ body: (any EnrollmentConnection) async throws -> EnrollmentResult
    ) async throws -> EnrollmentResult {
        let connection = try await transport.connect()
        let result: EnrollmentResult
        do {
            result = try await body(connection)
        } catch {
            await connection.close()
            throw error
        }
        await connection.close()
        return result
    }
}
