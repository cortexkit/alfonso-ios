import Foundation
import Testing

/// Wiring not exercised by the injected notification-service harness.
struct NotificationServiceWiringTests {
    static func extensionSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("AlfonsoNotificationService/NotificationService.swift")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func expiryHasADeliveryHook() throws {
        let source = try Self.extensionSource()
        #expect(source.contains("serviceExtensionTimeWillExpire"),
                "without the expiry hook a slow decrypt loses the notification at the deadline")
    }

    @Test func theDefaultReaderUsesBothRotationSlots() throws {
        let source = try Self.extensionSource()
        #expect(source.contains("sealingKeys = { try PushSealingKey.shared.privateKeys() }"),
                "the per-notification reader is not wired to both rotation slots")
    }
}
