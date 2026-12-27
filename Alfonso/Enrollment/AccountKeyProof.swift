import CryptoKit
import Foundation
import SubcFed

/// Shows that an account's signing key comes from CortexKit. A phone that joins an account gets that key in the reply, and believes
/// everything the key signs from then on: above all the list of the account's computers.
///
/// The account service adds a certificate for the key to the reply, signed with one of CortexKit's own keys. Those stand in a list that only
/// CortexKit's root key can sign, and the app has the root's public half. The app also carries the list, so a phone can check without asking
/// anybody else.
struct AccountKeyProof: Sendable {
    /// CortexKit's root key. A key for tests must never stand here: anybody can sign with it.
    static let root = FleetKeyList.Trust(
        keyID: "fleet-root-1",
        publicKey: Data([0xb5, 0x5b, 0xb5, 0x10, 0xe0, 0xe1, 0xb5, 0x1d, 0xd5, 0xd2, 0x8d, 0x1e, 0x0d, 0x9b, 0x27, 0x70,
                         0xd5, 0x9b, 0x35, 0xda, 0xea, 0x64, 0x1f, 0xb5, 0x2e, 0x3c, 0xd9, 0x0c, 0xb3, 0x97, 0x42, 0xdb]))
    static let savedListKey = "account.cortexkit-key-list"

    let trust: FleetKeyList.Trust
    /// The list as the app carries it.
    let carried: Data
    let preferences: SharedPreferences
    /// Reads the newest list.
    let newest: @Sendable () async throws -> Data

    static func live(_ session: URLSession, preferences: SharedPreferences) -> Self {
        let carried = Bundle.main.url(forResource: "cortexkit-keys", withExtension: "json").flatMap { try? Data(contentsOf: $0) } ?? Data()
        return Self(trust: root, carried: carried, preferences: preferences) {
            var request = URLRequest(url: RendezvousService.baseURL.appendingPathComponent(".well-known/cortexkit-keys.json"))
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await CortexKitServiceCall.data(for: request, over: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    /// Runs `judge` with a check for this account, the one that the person signed in to. If the key that signed the certificate isn't in the
    /// list that the phone has, or doesn't sign any more there, the newest list is read once.
    func judged<Reply: Sendable>(for account: String, _ judge: @Sendable (FedAccountKeyCheck) throws -> Reply) async throws -> Reply {
        let held = list()
        do {
            return try judge(check(account, by: held))
        } catch let error as DeviceApprovalError where error.code == .accountKeyIssuerUnknown {
            guard let newer = await newerList(than: held) else { throw error }
            return try judge(check(account, by: newer))
        }
    }

    private func check(_ account: String, by list: FleetKeyList?) -> FedAccountKeyCheck {
        FedAccountKeyCheck(accountID: account) { keyID in
            guard let list else { return nil }
            return try? list.eligibleKey(purpose: .accountKey, keyID: keyID, for: .new)
        }
    }

    /// The highest list that the phone has seen. One that was seen once stays, so that nobody can bring back a key that a newer list has
    /// taken away.
    func list() -> FleetKeyList? {
        if let saved = preferences.store(forKey: Self.savedListKey).data(forKey: Self.savedListKey),
           let list = try? FleetKeyList.selectOffline(bundle: carried, stored: .known(saved), trust: trust) {
            return list
        }
        return try? FleetKeyList.verify(carried, trust: trust)
    }

    private func newerList(than held: FleetKeyList?) async -> FleetKeyList? {
        guard let data = try? await newest(), let list = try? FleetKeyList.verify(data, trust: trust) else { return nil }
        if let held {
            guard (try? list.transition(from: held)) == .advance else { return nil }
        }
        preferences.store(forKey: Self.savedListKey).set(data, forKey: Self.savedListKey)
        return list
    }
}

/// Whose word counts for an account's signing key in the reply that hands over an approved enrollment.
enum AccountKeyTrust: Sendable {
    /// The key that this phone recorded when it joined before.
    case recorded(RdvAccountSigningKeyPin)
    /// No key is recorded yet, so CortexKit has to vouch for the one in the reply.
    case proof(AccountKeyProof)
}

extension URLRequest {
    /// Asks the account service for CortexKit's certificate of the account's signing key. Without this there is none in the reply.
    mutating func asksForAccountKeyCertificate() {
        setValue(FedAccountKeyCheck.requestHeaderValue, forHTTPHeaderField: FedAccountKeyCheck.requestHeaderField)
    }
}

extension DeviceRecordVerifier.SigningKeyPin {
    init(_ key: RdvAccountSigningKeyPin) { self.init(keyID: key.keyId, ed25519PublicKey: key.ed25519PublicKey.rawRepresentation) }
}
