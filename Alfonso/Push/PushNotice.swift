import CryptoKit
import Foundation

/// Display fields opened from a notice seal. Enum-like values stay strings so
/// newer sender kinds and severities do not make an otherwise usable notice fail.
struct PushNotice: Decodable, Equatable {
    struct Sender: Decodable, Equatable {
        let id: String
        let kind: String
        let name: String
        let subject: String?

        var attributedAgentID: String? {
            switch kind {
            case "agent": id
            case "flow": subject
            default: nil
            }
        }
    }

    let kind: String
    let noticeId: UInt64
    let eventAtMs: Int64
    let machineId: String?
    let sender: Sender
    let severity: String
    let title: String
    let body: String?

    var notificationTitle: String? {
        PushPayloadReader.displayText(title, limit: Int.max)
    }

    /// Existing agent messages put their subject on the first body line, not
    /// in a subtitle. Prefrontal already budgets this text; the phone does not cut it.
    var notificationBody: String? {
        guard let title = notificationTitle else { return nil }
        guard let body, !body.isEmpty else { return title }
        return "\(title)\n\(body)"
    }
}

/// A say message addressed to the phone. The call key locates the transcript
/// part; the collapse id instead identifies the banner it can replace.
struct PushAgentMessage: Decodable, Equatable {
    let agentId: String
    let machineId: String
    let sender: PushNotice.Sender
    let callKey: String
    let sessionId: String
    let runner: String
    let harness: String
    let excerpt: String
    let level: String
    let key: String?
    let eventAtMs: Int64

    /// Messages about one condition share its key, and a newer one takes the
    /// older one's place. The Fonso is in the id too, so two Fonsos can use the
    /// same key.
    var collapseID: String {
        func id(_ prefix: String, _ bytes: Data) -> String {
            prefix + SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
        guard let key else { return id("m:", Data("\(runner)\n\(callKey)".utf8)) }
        let length = withUnsafeBytes(of: UInt64(agentId.utf8.count).bigEndian) { Data($0) }
        return id("m:k:", length + Data((agentId + key).utf8))
    }

    var notificationTitle: String? {
        PushPayloadReader.displayText(sender.name, limit: 64)
    }

    var notificationBody: String {
        // The sender already prepares a one-line excerpt. Strip any remaining
        // Markdown formatting without putting styled or linked text in the alert.
        let text = (try? AttributedString(markdown: excerpt)).map { String($0.characters) } ?? excerpt
        return PushPayloadReader.displayText(text, limit: Int.max) ?? ""
    }
}

struct PushNoticeSummary: Decodable, Equatable {
    let kind: String
    let count: UInt64
    let eventAtMs: Int64
    let machineId: String?
    let noticeIds: [UInt64]
    let senderNames: [String]

    var notificationBody: String {
        let names = senderNames.compactMap { PushPayloadReader.displayText($0, limit: 64) }
        let notices = count == 1 ? "1 notice" : "\(count) notices"
        switch names.count {
        case 0: return "\(notices)."
        case 1: return "\(notices) from \(names[0])."
        case 2: return "\(notices) from \(names[0]) and \(names[1])."
        // Sender names may have been cut to fit the seal; never imply a longer
        // list names every sender, even when only three names were retained.
        default: return "\(notices) from \(names[0]), \(names[1]) and others."
        }
    }
}
