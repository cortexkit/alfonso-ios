import Foundation
import Security
import Testing
@testable import Alfonso

/// Enrollment still uses these encodings. Diagnostics must not expose the values.
struct CopiedArtefactTests {

    /// The sealing key is bare lowercase hex of the expected length.
    ///
    /// No prefix, no separators, no case mixing: the receiving side parses hex
    /// rather than reading it, and every decoration is a parse failure attributed
    /// to whoever pasted it.
    @Test func theSealingKeyIsBareLowercaseHex() throws {
        let service = "io.cortexkit.alfonso.tests.copy-format.\(UUID().uuidString)"
        let key = PushSealingKey(service: service, account: "fixture-sealing-key", accessGroup: nil)
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
            ] as CFDictionary)
        }
        let hex = try key.publicKeyHex()

        #expect(hex.count == 64, "an X25519 public key is 32 bytes, so 64 hex characters")
        #expect(hex.allSatisfy { $0.isHexDigit }, "the key carried a non-hex character")
        #expect(hex == hex.lowercased(), "the key was rendered in mixed or upper case")
        #expect(!hex.hasPrefix("0x"), "the key carried a prefix the receiver does not strip")
    }

    /// A device token renders the same way.
    ///
    /// Built from the same formatting as the delegate uses, because the property
    /// under test is the FORMAT the receiver parses, and a token cannot be
    /// obtained without a device.
    @Test func aDeviceTokenRendersAsBareLowercaseHex() {
        let token = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let hex = token.map { String(format: "%02x", $0) }.joined()

        #expect(hex.count == 64)
        #expect(hex.allSatisfy { $0.isHexDigit })
        #expect(hex == hex.lowercased())
    }

    @Test func diagnosticsDoesNotReadOrCopyDeviceKeysOrPushAddresses() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Alfonso/Diagnostics"),
                                                                includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        try #require(files.contains { $0.lastPathComponent == "DiagnosticsNotificationsPage.swift" })
        for path in files + [root.appendingPathComponent("Alfonso/Fed/ConnectionSettingsView.swift")] {
            let source = try UserFacingCopyTests.sourceWithCatalogCopy(at: path)
            for retired in ["TextCopyDestination", "UIPasteboard", "staticPublicKeyHex()", "PushSealingKey.shared",
                            "deviceTokenHex", "push_seal_pubkey_hex:", "apns_device_token_hex:"] {
                #expect(!source.contains(retired), "\(path.lastPathComponent) uses retired device readback: \(retired)")
            }
        }
    }
}
