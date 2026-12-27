import CryptoKit
import Foundation
import SubcFed

/// All rendezvous HTTP calls and the possession transcript use this origin.
enum RendezvousService {
    static let baseURL = URL(string: "https://rdv.cortexkit.io")!

    static var controlURL: URL {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/ws"), resolvingAgainstBaseURL: false)!
        components.scheme = "wss"
        return components.url!
    }

    static func observeRefusal(
        data: Data, response: URLResponse,
        renew: @Sendable () async -> Void = { await DeviceTokenRenewal.shared.trigger(force: true) }
    ) async {
        guard (response as? HTTPURLResponse)?.statusCode == 401,
              let refusal = try? JSONDecoder().decode(DeviceTokenRenewalRefusal.self, from: data),
              refusal.error == "device_token_expired" else { return }
        await renew()
    }

    static func observeWebSocketClose(
        code: Int, reason: Data?,
        renew: @Sendable () async -> Void = { await DeviceTokenRenewal.shared.trigger(force: true) }
    ) async {
        guard code == 4003, reason == Data("device_token_expired".utf8) else { return }
        await renew()
    }
}

/// These unverified claims only select renewal timing and bind the proof to the
/// held bearer. The server, not this decoder, authenticates the token's MAC.
struct RenewalTokenClaims: Equatable, Sendable {
    let accountID: String
    let tokenID: String
    let tokenVersion: String
    let x25519PublicKeyHex: String
    let expiryText: String
    let expiryMilliseconds: UInt64
    let macByteCount: Int

    static func decode(_ token: String) throws -> Self {
        guard case .expiry = DeviceTokenExpiry.decode(token),
              token.split(separator: ".", omittingEmptySubsequences: false).count == 2,
              let segment = token.split(separator: ".").first,
              let macSegment = token.split(separator: ".", omittingEmptySubsequences: false).last,
              let mac = WanMaterial.dataFromBase64URL(String(macSegment)), !mac.isEmpty,
              let data = WanMaterial.dataFromBase64URL(String(segment)),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["account_id"] as? String,
              let id = object["token_id"] as? String,
              let version = object["token_version"] as? String,
              let key = object["x25519_pubkey_hex"] as? String,
              let expiry = object["expires_at_ms"] as? String,
              let milliseconds = UInt64(expiry),
              [account, id, version, key].allSatisfy({ !$0.isEmpty && !$0.contains("|") })
        else { throw RenewalFailure.invalidReply }
        return Self(accountID: account, tokenID: id, tokenVersion: version, x25519PublicKeyHex: key,
                    expiryText: expiry, expiryMilliseconds: milliseconds, macByteCount: mac.count)
    }

    var expiry: Date { Date(timeIntervalSince1970: Double(expiryMilliseconds) / 1_000) }
}

struct RenewalChallenge: Decodable, Sendable {
    let challenge_id: String
    let nonce: String
    let expires_at_ms: String
}

struct RenewalReply: Decodable, Sendable {
    let device_token: String
    let token_expires_at_ms: String
}

struct DeviceTokenRenewalRefusal: Decodable, Error, Sendable {
    let error: String
    let retry_after_s: Int?
}

enum RenewalFailure: Error { case invalidReply }

struct DeviceTokenRenewalClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    var baseURL: URL = RendezvousService.baseURL
    var deletionGate = AccountDeletionGate.live
    var transport: Transport = { request in
        let (data, response) = try await CortexKitServiceCall.data(for: request, over: .shared)
        guard let response = response as? HTTPURLResponse else { throw RenewalFailure.invalidReply }
        return (data, response)
    }

    func transcript(claims: RenewalTokenClaims, challenge: RenewalChallenge) throws -> Data {
        guard let host = baseURL.host,
              [challenge.challenge_id, challenge.nonce].allSatisfy({ !$0.isEmpty && !$0.contains("|") })
        else { throw RenewalFailure.invalidReply }
        return Data(["cortexkit-device-renew", "v1", host, claims.accountID,
                     claims.x25519PublicKeyHex, claims.tokenID, challenge.challenge_id,
                     challenge.nonce].joined(separator: "|").utf8)
    }

    func challenge(token: String, generation: UUID? = nil) async throws -> RenewalChallenge {
        try await send(path: "v1/device/token/renew/challenge", token: token, body: Data(), generation: generation)
    }

    func renew(token: String, challengeID: String, signatureHex: String, generation: UUID? = nil) async throws -> RenewalReply {
        let body = try JSONSerialization.data(withJSONObject: [
            "challenge_id": challengeID, "ed25519_sig_hex": signatureHex,
        ], options: [.sortedKeys, .withoutEscapingSlashes])
        return try await send(path: "v1/device/token/renew", token: token, body: body, generation: generation)
    }

    private func send<Reply: Decodable>(path: String, token: String, body: Data, generation suppliedGeneration: UUID?) async throws -> Reply {
        let generation = try suppliedGeneration ?? deletionGate.activeGeneration()
        try deletionGate.check(generation)
        guard deletionGate.allowsCredential(accountID: AccountClient.accountULID(fromDeviceToken: token)) else {
            throw FedFailure.accountDeleted
        }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if !body.isEmpty { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        let (data, response) = try await transport(request)
        if FedPushServiceRefusal.classify(statusCode: response.statusCode, body: data) == .accountDeleted {
            deletionGate.reportDeleted(accountID: AccountClient.accountULID(fromDeviceToken: token), generation: generation)
            throw FedPushServiceRefusal.accountDeleted
        }
        try deletionGate.check(generation)
        guard response.statusCode == 200 else {
            throw try JSONDecoder().decode(DeviceTokenRenewalRefusal.self, from: data)
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
}

enum RenewalStopReason: String, Codable, Sendable, CaseIterable {
    case deviceRemoved = "device_removed"
    case revoked
    case authFailed = "auth_failed"
    case accountNotActive = "account_not_active"
    case signatureInvalid = "signature_invalid"
}

enum RenewalOutcome: Codable, Equatable, Sendable {
    case renewed(Date)
    case paused(Date)
    case stopped(RenewalStopReason)
    case failed
    case storeFailed
    case invalidReply
}

struct RenewalState: Codable, Sendable {
    static let defaultsKey = "rdv.token-renewal.state"
    let tokenID: String
    var outcome: RenewalOutcome?
    var notBefore: Date?
    var stop: RenewalStopReason?
}

/// UserDefaults supports concurrent reads and writes. Keep its non-Sendable
/// reference private and expose only the renewal state's encoded value.
final class RenewalStateStore: @unchecked Sendable {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = AppStores.current.settings) { self.defaults = defaults }
    func load() -> RenewalState? {
        defaults.data(forKey: RenewalState.defaultsKey)
            .flatMap { try? JSONDecoder().decode(RenewalState.self, from: $0) }
    }
    func save(_ state: RenewalState) {
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: RenewalState.defaultsKey)
        }
    }

    /// Whether this phone was removed from the account that `token` is for. It
    /// ends with a new sign-in, which brings a token of its own.
    func isRemoved(token: () -> String?) -> Bool {
        guard let state = load(), state.stop == .deviceRemoved else { return false }
        guard let token = token(), let claims = try? RenewalTokenClaims.decode(token) else { return true }
        return state.tokenID == claims.tokenID
    }

    /// The same for deleting everything of the account, which needs certainty. A
    /// token that can't be read, as before the phone's first unlock, may be that
    /// of a newer sign-in.
    func recordsRemoval(of token: String?) -> Bool {
        guard let state = load(), state.stop == .deviceRemoved, let token,
              let claims = try? RenewalTokenClaims.decode(token) else { return false }
        return state.tokenID == claims.tokenID
    }
}

/// One flight covers both HTTP steps, including the single fresh-challenge
/// retry. Overlapping lifecycle and auth-refusal triggers join that flight.
actor DeviceTokenRenewal {
    static var shared: DeviceTokenRenewal { AppStores.current.tokenRenewal }
    private let client: DeviceTokenRenewalClient
    private let load: @Sendable () -> String?
    private let replace: @Sendable (String, String) throws -> Bool
    private let sign: @Sendable (Data) async throws -> Data
    private let now: @Sendable () -> Date
    private let stateStore: RenewalStateStore
    private let withinRenewalWindow: @Sendable (Date, Date) async -> Bool
    /// Has the app leave the account, as the account has said that this phone
    /// isn't in it any more. The generation is that of the token it said it about.
    private let leaveAccount: @Sendable (AccountDeletionGate.Reason, UUID?) async -> Void
    /// The token of a phone that asked for its own removal and didn't hear the
    /// end of it. A renewal that then says it is removed answers that request.
    private var askedRemovalOf: String?
    /// The token whose phone was removed. A renewal still under way must not
    /// save an older state over that.
    private var removedTokenID: String?
    private var flight: Task<Void, Never>?
    private var flightIsForced = false
    private var pendingForce = false
    /// How many renewals the account has granted. Each of them says that this
    /// phone is in the account.
    private var grants = 0
    /// Set once a service said that this version of the app is too old. A
    /// renewal takes two requests, and one whose second is refused would
    /// otherwise ask for a new challenge at every trigger.
    private var appIsTooOld = false

    init(client: DeviceTokenRenewalClient = DeviceTokenRenewalClient(),
         load: @escaping @Sendable () -> String? = { [tokens = DeviceTokenStore()] in tokens.load() },
         replace: @escaping @Sendable (String, String) throws -> Bool = { [tokens = DeviceTokenStore()] in
             try tokens.replace(expected: $0, with: $1)
         },
         sign: @escaping @Sendable (Data) async throws -> Data = { [keychain = AppStores.current.keychain] in
             try await DeviceKeys.ed25519PrivateKey(in: keychain).signature(for: $0)
         },
         now: @escaping @Sendable () -> Date = { Date() },
         stateStore: RenewalStateStore = RenewalStateStore(),
         withinRenewalWindow: @escaping @Sendable (Date, Date) async -> Bool = {
             $0.timeIntervalSince($1) <= DeviceTokenRenewalWindow.duration
         },
         leaveAccount: @escaping @Sendable (AccountDeletionGate.Reason, UUID?) async -> Void = { _, _ in }) {
        self.client = client
        self.load = load
        self.replace = replace
        self.sign = sign
        self.now = now
        self.stateStore = stateStore
        self.withinRenewalWindow = withinRenewalWindow
        self.leaveAccount = leaveAccount
    }

    func trigger(force: Bool = false) async {
        if let flight {
            if force && !flightIsForced { pendingForce = true }
            await flight.value
            return
        }
        flightIsForced = force
        let task = Task { await self.runFlight(force: force) }
        flight = task
        await task.value
    }

    /// Renews the held token and says whether the account answered that this
    /// phone is no longer in it. `revoked` doesn't say that: a newer sign-in on
    /// this phone replaces the token, too.
    ///
    /// `askedHere` says that this phone had asked for the removal itself.
    func confirmsRemoval(askedHere: Bool = false) async -> Bool {
        // Read first: a phone that leaves its account can't read its token any more.
        let tokenID = load().flatMap { try? RenewalTokenClaims.decode($0) }?.tokenID
        if askedHere { askedRemovalOf = tokenID }
        await trigger(force: true)
        return tokenID != nil && removedTokenID == tokenID
    }

    /// Asks the account whether this phone is still in it, and is true only if
    /// the account says so now. False means that it said no, or that nobody
    /// knows: the account couldn't be reached, or can't be asked again yet.
    ///
    /// A renewal that is under way may have been answered before the reason to
    /// ask came up, so its answer doesn't count.
    func isStillInAccount() async -> Bool {
        while let flight { await flight.value }
        let before = grants
        await trigger(force: true)
        return grants > before
    }

    /// Has the app leave the account, which has removed this phone as the phone
    /// asked it to.
    func phoneWasRemoved() async {
        if let token = load(), let claims = try? RenewalTokenClaims.decode(token) {
            removedTokenID = claims.tokenID
            stateStore.save(RenewalState(
                tokenID: claims.tokenID, outcome: .stopped(.deviceRemoved), stop: .deviceRemoved))
        }
        await leaveAccount(.removedHere, nil)
    }

    private func runFlight(force: Bool) async {
        let renewed = await run(force: force)
        // A threshold no-op must not consume a concurrent auth-refusal trigger.
        // The forced pass still reads the persisted stop and retry floor.
        if pendingForce && !renewed {
            pendingForce = false
            flightIsForced = true
            _ = await run(force: true)
        }
        pendingForce = false
        flight = nil
    }

    private func run(force: Bool) async -> Bool {
        guard !appIsTooOld, let generation = try? client.deletionGate.activeGeneration(), let token = load() else { return false }
        let claims: RenewalTokenClaims
        do { claims = try RenewalTokenClaims.decode(token) }
        catch { return false }
        var state = stateStore.load()
            .flatMap { $0.tokenID == claims.tokenID ? $0 : nil }
            ?? RenewalState(tokenID: claims.tokenID)
        // A replacement enrollment has a new token ID and must not inherit the
        // previous device's refusal or pause.
        persist(state)
        guard state.stop == nil else {
            // The app can have ended before it began to leave the account.
            if state.stop == .deviceRemoved, removedTokenID != claims.tokenID { await leave(claims, generation) }
            return false
        }
        if let notBefore = state.notBefore, now() < notBefore { return false }
        if !force {
            guard await withinRenewalWindow(claims.expiry, now()) else { return false }
        }
        for attempt in 0..<2 {
            do {
                let challenge = try await client.challenge(token: token, generation: generation)
                let signature = try await sign(client.transcript(claims: claims, challenge: challenge))
                let hex = signature.map { String(format: "%02x", $0) }.joined()
                let reply = try await client.renew(token: token, challengeID: challenge.challenge_id,
                                                    signatureHex: hex, generation: generation)
                let renewed = try RenewalTokenClaims.decode(reply.device_token)
                // TLS to the rendezvous host authenticates this reply; only the
                // server can verify its HMAC. Length detects damage, not forgery.
                guard reply.token_expires_at_ms == renewed.expiryText,
                      renewed.accountID == claims.accountID,
                      renewed.tokenID == claims.tokenID,
                      renewed.tokenVersion == claims.tokenVersion,
                      renewed.x25519PublicKeyHex == claims.x25519PublicKeyHex,
                      renewed.macByteCount == claims.macByteCount,
                      renewed.expiryMilliseconds >= claims.expiryMilliseconds
                else { throw RenewalFailure.invalidReply }
                grants += 1
                // Enrollment can replace the bearer while the network is in
                // flight. Never overwrite that newly enrolled identity.
                do {
                    guard try replace(token, reply.device_token) else { return false }
                }
                catch {
                    state.outcome = .storeFailed
                    persist(state)
                    return false
                }
                state.outcome = .renewed(now())
                state.notBefore = nil
                persist(state)
                return true
            } catch FedPushServiceRefusal.accountDeleted {
                return false
            } catch FedFailure.accountDeleted {
                return false
            } catch is AppTooOldError {
                // Says nothing about this token: no stop, no pause, and what
                // was saved about it stays.
                appIsTooOld = true
                return false
            } catch let refusal as DeviceTokenRenewalRefusal {
                if ["challenge_expired", "challenge_spent"].contains(refusal.error), attempt == 0 {
                    continue
                }
                if let stop = RenewalStopReason(rawValue: refusal.error) {
                    state.stop = stop
                    state.outcome = .stopped(stop)
                } else if ["rate_limited", "challenge_limit", "account_check_unavailable"].contains(refusal.error),
                          let seconds = refusal.retry_after_s, seconds > 0 {
                    let date = now().addingTimeInterval(TimeInterval(min(seconds, 24 * 60 * 60)))
                    state.notBefore = date
                    state.outcome = .paused(date)
                } else {
                    state.outcome = .failed
                }
            } catch is RenewalFailure {
                state.outcome = .invalidReply
            } catch {
                state.outcome = .failed
            }
            // All triggers, including forced auth refusals, share this floor so
            // repeated callbacks cannot turn an unknown failure into a loop.
            if state.outcome == .failed || state.outcome == .invalidReply {
                state.notBefore = now().addingTimeInterval(120)
            }
            guard load() == token else { return false }
            persist(state)
            if state.stop == .deviceRemoved { await leave(claims, generation) }
            return false
        }
        return false
    }

    private func leave(_ claims: RenewalTokenClaims, _ generation: UUID) async {
        removedTokenID = claims.tokenID
        await leaveAccount(askedRemovalOf == claims.tokenID ? .removedHere : .removedElsewhere, generation)
    }

    private func persist(_ state: RenewalState) {
        guard state.tokenID != removedTokenID || state.stop == .deviceRemoved else { return }
        stateStore.save(state)
    }
}
