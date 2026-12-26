import CryptoKit
import Foundation

enum RecoveryPasskeySealCode: String, Sendable {
    case notFound = "not_found"
    case phoneNotAttested = "phone_not_attested"
    case invalidParams = "invalid_params"
    case pairingUnavailable = "pairing_unavailable"
    case phoneNotRegistered = "phone_not_registered"
    case secretHomeElsewhere = "secret_home_elsewhere"
    case remoteSetupIncomplete = "remote_setup_incomplete"
    case approvalInvalid = "approval_invalid"
    case requestUnknown = "request_unknown"
    case requestInProgress = "request_in_progress"
    case transportInvalid = "transport_invalid"
    case recoveryChangeUnfinished = "recovery_change_unfinished"
    case noRecoveryKey = "no_recovery_key"
    case recoveryKeyChanged = "recovery_key_changed"
    case recoveryKeyUnreadable = "recovery_key_unreadable"
    case storeError = "store_error"

    var beforeClaim: Bool {
        switch self {
        case .notFound, .invalidParams, .phoneNotAttested, .pairingUnavailable, .phoneNotRegistered,
             .secretHomeElsewhere, .remoteSetupIncomplete, .approvalInvalid: true
        default: false
        }
    }
}

struct RecoveryPasskeySealRefusal: Equatable, Sendable {
    let known: RecoveryPasskeySealCode?

    init(code: String) {
        known = RecoveryPasskeySealCode(rawValue: code)
    }
}

struct RecoveryPasskeyExport: Equatable, Sendable {
    let bytes: Data
    let name: String

    init?(reply: [String: Any], statement: RecoveryPasskeyPhoneStatement, credentialID: Data) {
        guard Set(reply.keys) == ["file_b64url", "file_name", "recovery_key_id"],
              let encoded = reply["file_b64url"] as? String,
              encoded.utf8.count <= (RecoveryPasskeyFile.maxFileLength * 4 + 2) / 3,
              let bytes = Base64URL.decode(encoded), let file = try? RecoveryPasskeyFile(bytes),
              file.credentialID == credentialID, file.prfInput == statement.passkeySalt,
              let keyID = reply["recovery_key_id"] as? String,
              keyID.utf8.elementsEqual(statement.recoveryKeyID.utf8), keyID == Hex.lowercase(file.recoveryKeyID),
              let name = reply["file_name"] as? String
        else { return nil }
        self.bytes = bytes
        self.name = Self.safeName(name, keyID: keyID, requestID: statement.requestID)
    }

    static func safeName(_ name: String, keyID: String, requestID: String) -> String {
        if name.range(of: "\\Acortexkit-recovery-[0-9a-f]{8}-[0-9a-f]{8}\\.ckrec\\z",
                      options: .regularExpression) != nil { return name }
        func prefix(_ value: String) -> String { Hex.lowercase(Data(SHA256.hash(data: Data(value.utf8)).prefix(4))) }
        return "cortexkit-recovery-\(prefix(keyID))-\(prefix(requestID)).ckrec"
    }

    func verify(prfOutput: SymmetricKey) throws {
        let file = try RecoveryPasskeyFile(bytes)
        var key = try file.open(prfOutput: prfOutput)
        key.resetBytes(in: key.startIndex..<key.endIndex)
    }
}

enum RecoveryPasskeySealReply: Equatable, Sendable {
    struct MalformedBody: Error {}

    case file(RecoveryPasskeyExport)
    case refused(RecoveryPasskeySealRefusal)
    case notSent
    case ambiguous
    case malformedReply

    init(body: Data, statement: RecoveryPasskeyPhoneStatement, credentialID: Data) {
        if let refusal = SecretRefusal(reply: body) { self = .refused(.init(code: refusal.code)); return }
        guard let reply = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let export = RecoveryPasskeyExport(reply: reply, statement: statement, credentialID: credentialID)
        else { self = .malformedReply; return }
        self = .file(export)
    }

    init(error: any Error) {
        if let code = error.managementCode { self = .refused(.init(code: code)) }
        else if error is MalformedBody { self = .malformedReply }
        else { self = error.provedNotSent ? .notSent : .ambiguous }
    }

    private var needsResend: Bool {
        switch self {
        case .ambiguous: true
        case .refused(let code): code.known == .requestInProgress
        default: false
        }
    }

    static func send(_ request: RecoveryPasskeyPhoneSeal.Request, statement: RecoveryPasskeyPhoneStatement,
                     to client: any ManagementClient, initialDispatchAllowed: (@Sendable () -> Bool)? = nil,
                     replayDispatchAllowed: (@Sendable (Bool) -> Bool)? = nil, retrying: Bool = false,
                     claimAlreadySeen: Bool = false, onClaim: @Sendable () async -> Void = {},
                     sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws -> Self {
        // The vault claims the request once. An identical resend either finds
        // the claim still sealing or returns the original file, so a lost reply
        // that the transport couldn't settle doesn't require another signature.
        let params = request.params
        let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4), .seconds(8)]
        var claimSeen = claimAlreadySeen
        for delay in delays {
            let first = !retrying && delay == .zero
            if delay != .zero {
                do { try await sleep(delay) } catch is CancellationError { return .ambiguous }
            }
            if Task.isCancelled { return first ? .notSent : .ambiguous }
            let observedClaim = claimSeen
            let check = first ? initialDispatchAllowed : replayDispatchAllowed.map { allowed in { @Sendable in allowed(observedClaim) } }
            let attempt = await client.sealRecoveryPasskeyPhone(params: params, statement: statement,
                credentialID: request.payload.credentialID, dispatchAllowed: check)
            if case .file = attempt { return attempt }
            if case .refused(let code) = attempt {
                if code.known == .requestInProgress {
                    claimSeen = true
                    await onClaim()
                } else if !first, code.known?.beforeClaim == true {
                    // This call's admission refusal doesn't settle an earlier send.
                    return .ambiguous
                }
            }
            if !first, attempt == .notSent { continue }
            if !attempt.needsResend { return attempt }
        }
        return .ambiguous
    }
}

extension ManagementClient {
    fileprivate func sealRecoveryPasskeyPhone(params: [String: String], statement: RecoveryPasskeyPhoneStatement,
                                             credentialID: Data, dispatchAllowed: (@Sendable () -> Bool)?) async -> RecoveryPasskeySealReply {
        let method = FedOperation.recoveryPasskeySealPhone.rawValue
        do {
            let reply = try await callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
            return .init(body: reply.body, statement: statement, credentialID: credentialID)
        } catch {
            let tracked = error as? ManagementTrackedCallError
            let failure = tracked?.underlying ?? error
            let reply = RecoveryPasskeySealReply(error: failure)
            // Once the body has arrived, a resend can only return the same
            // file. Unreadable replies aren't lost replies.
            guard reply == .ambiguous, let effect = tracked?.lostReplyEffect else { return reply }
            switch await settledMutation(effect: effect, method: method) {
            case .reply(let body): return .init(body: body, statement: statement, credentialID: credentialID)
            case .refused(let error): return .init(error: error)
            case .notSent: return .notSent
            case .indeterminate: return .ambiguous
            case .unknown(let error): return .init(error: error)
            }
        }
    }
}
