import CryptoKit
import Foundation
import Security

/// Authenticates the notification service extension's routing metadata across
/// the tap boundary. An alert delivered without the extension can carry the
/// same property names, so names alone cannot establish a verified computer.
package enum PushTapAuthentication {
    private static let tag = "alfonso-nse-route/v1"
    private static let confirmationSection = "confirmation-waiting/v1"
    private static let textFields = [
        PushPayloadKeys.extensionStage, PushPayloadKeys.verifiedComputer,
        PushPayloadKeys.machineID, PushPayloadKeys.askID, PushPayloadKeys.elicitationID,
        PushPayloadKeys.reviewID, PushPayloadKeys.roomID, PushPayloadKeys.agentMessageID,
        PushPayloadKeys.agentMessageAgentID, PushPayloadKeys.agentMessageCallKey,
        PushPayloadKeys.agentMessageSessionID,
        PushPayloadKeys.senderPictureName, PushPayloadKeys.senderPictureAgentID,
    ]
    private static let numberFields = [
        PushPayloadKeys.round, PushPayloadKeys.postSeq, PushPayloadKeys.noticeID,
        PushPayloadKeys.agentMessageEventAtMs,
    ]

    package static func signature(identifier: String, info: [AnyHashable: Any], key: SymmetricKey) -> String? {
        guard let bytes = encoded(identifier: identifier, info: info) else { return nil }
        return Data(HMAC<SHA256>.authenticationCode(for: bytes, using: key)).base64EncodedString()
    }

    package static func verifies(identifier: String, info: [AnyHashable: Any], key: () throws -> SymmetricKey) -> Bool {
        guard let tag = info[PushPayloadKeys.routeMAC] as? String, tag.utf8.count == 44,
              let mac = Data(base64Encoded: tag), mac.count == 32,
              let bytes = encoded(identifier: identifier, info: info), let key = try? key()
        else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: bytes, using: key)
    }

    private static func encoded(identifier: String, info: [AnyHashable: Any]) -> Data? {
        var bytes = Data()
        func append(_ value: UInt64) {
            withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        }
        func field(_ data: Data?) {
            guard let data else { bytes.append(0); return }
            bytes.append(1)
            append(UInt64(data.count))
            bytes.append(data)
        }
        func integer(_ raw: Any) -> UInt64? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
                  number == NSNumber(value: number.uint64Value) else { return nil }
            return number.uint64Value
        }
        field(Data(tag.utf8))
        field(Data(identifier.utf8))
        for name in textFields {
            guard let raw = info[name] else { field(nil); continue }
            guard let value = raw as? String else { return nil }
            field(Data(value.utf8))
        }
        for name in numberFields {
            guard let raw = info[name] else { field(nil); continue }
            guard let value = integer(raw) else { return nil }
            field(Data(String(value).utf8))
        }
        if let raw = info[PushPayloadKeys.noticeIDs] {
            guard let numbers = raw as? [Any] else { return nil }
            let ids = numbers.compactMap(integer)
            guard ids.count == numbers.count else { return nil }
            field(Data(ids.map(String.init).joined(separator: ",").utf8))
        } else {
            field(nil)
        }
        // A waiting-confirmation tap also binds its reference, computer and
        // original expiry. The section is added only when one of them is
        // present, so every other tap is authenticated over exactly the bytes
        // it was before, and removing or adding any of them breaks the proof.
        let confirmation = [PushPayloadKeys.openedConfirmationRef, PushPayloadKeys.openedConfirmationComputer,
                            PushPayloadKeys.openedConfirmationExpiresAtMs]
        if confirmation.contains(where: { info[$0] != nil }) {
            field(Data(confirmationSection.utf8))
            for name in confirmation.dropLast() {
                guard let value = info[name] as? String else { return nil }
                field(Data(value.utf8))
            }
            guard let raw = info[PushPayloadKeys.openedConfirmationExpiresAtMs], let expiry = integer(raw)
            else { return nil }
            field(Data(String(expiry).utf8))
        }
        return bytes
    }
}

/// A single installation key, independent of the rotating push sealing keys.
/// The app and notification extension can each create it, but neither replaces it.
package struct PushTapKeyStore: Sendable {
    package static var shared: Self { StoresInUse.otherPushKeys?.pushTapKey ?? installed }
    package static let installed = Self(service: "io.cortexkit.alfonso.push-tap", accessGroup: PushSealingKey.accessGroup)
    package let service: String
    package let accessGroup: String?
    package var calls: any KeychainCalls = SystemKeychainCalls()
    private static let account = "hmac-sha256-v1"

    package func key() throws -> SymmetricKey {
        if let stored = try read() { return stored }
        let candidate = SymmetricKey(size: .bits256)
        var query = itemQuery()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = candidate.withUnsafeBytes { Data($0) }
        let status = calls.add(query)
        if status == errSecSuccess { return candidate }
        if status == errSecDuplicateItem, let stored = try read() { return stored }
        throw PushSealingKey.Failure.keychain(status)
    }

    private func read() throws -> SymmetricKey? {
        let (status, bytes) = calls.copyDataPreservingStatus(itemQuery())
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PushSealingKey.Failure.keychain(status) }
        guard let bytes, bytes.count == 32 else { throw PushSealingKey.Failure.corruptStoredKey }
        return SymmetricKey(data: bytes)
    }

    private func itemQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    package init(service: String, accessGroup: String?, calls: any KeychainCalls = SystemKeychainCalls()) {
        self.service = service
        self.accessGroup = accessGroup
        self.calls = calls
    }
}
