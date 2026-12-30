import Foundation

extension AttachmentUploadProgress {
    var accessibilityValue: String { String(localized: .Chat.uploadPercent(percent: Int((fraction * 100).rounded()))) }
    var byteLabel: String {
        String(localized: .Chat.uploadBytes(
            sent: String(format: "%.1f", fraction * Double(bytes) / 1_000_000),
            total: String(format: "%.1f", Double(bytes) / 1_000_000)))
    }
}
