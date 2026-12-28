import CryptoKit
import Foundation

/// Display fields opened from a notice seal. Enum-like values stay strings so
/// newer sender kinds and severities do not make an otherwise usable notice fail.
package struct PushNotice: Decodable, Equatable {
    package struct Sender: Decodable, Equatable {
        package let id: String
        package let kind: String
        package let name: String
        package let subject: String?

        package var attributedAgentID: String? {
            switch kind {
            case "agent": id
            case "flow": subject
            default: nil
            }
        }

        package init(id: String, kind: String, name: String, subject: String?) {
            self.id = id
            self.kind = kind
            self.name = name
            self.subject = subject
        }
    }

    package let kind: String
    package let noticeId: UInt64
    package let eventAtMs: Int64
    package let machineId: String?
    package let sender: Sender
    package let severity: String
    package var title: String
    package var body: String?

    package var notificationTitle: String? {
        PushPayloadReader.displayText(title, limit: Int.max)
    }

    /// Existing agent messages put their subject on the first body line, not
    /// in a subtitle. Prefrontal already budgets this text; the phone does not cut it.
    package var notificationBody: String? {
        guard let title = notificationTitle else { return nil }
        guard let body, !body.isEmpty else { return title }
        return "\(title)\n\(body)"
    }

    package init(kind: String, noticeId: UInt64, eventAtMs: Int64, machineId: String?, sender: Sender, severity: String, title: String, body: String?) {
        self.kind = kind
        self.noticeId = noticeId
        self.eventAtMs = eventAtMs
        self.machineId = machineId
        self.sender = sender
        self.severity = severity
        self.title = title
        self.body = body
    }
}

/// A say message addressed to the phone. The call key locates the transcript
/// part; the collapse id instead identifies the banner it can replace.
package struct PushAgentMessage: Decodable, Equatable {
    package let agentId: String
    package let machineId: String
    package let sender: PushNotice.Sender
    package let callKey: String
    package let sessionId: String
    package let runner: String
    package let harness: String
    package let excerpt: String
    package let level: String
    package let key: String?
    package let eventAtMs: Int64

    /// Messages about one condition share its key, and a newer one takes the
    /// older one's place. The Fonso is in the id too, so two Fonsos can use the
    /// same key.
    package var collapseID: String {
        func id(_ prefix: String, _ bytes: Data) -> String {
            prefix + SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
        guard let key else { return id("m:", Data("\(runner)\n\(callKey)".utf8)) }
        let length = withUnsafeBytes(of: UInt64(agentId.utf8.count).bigEndian) { Data($0) }
        return id("m:k:", length + Data((agentId + key).utf8))
    }

    package var notificationTitle: String? {
        PushPayloadReader.displayText(sender.name, limit: 64)
    }

    package var notificationBody: String {
        // The sender already prepares a one-line excerpt. Strip any remaining
        // Markdown formatting without putting styled or linked text in the alert.
        let text = (try? AttributedString(markdown: excerpt)).map { String($0.characters) } ?? excerpt
        return PushPayloadReader.displayText(text, limit: Int.max) ?? ""
    }

    package init(agentId: String, machineId: String, sender: PushNotice.Sender, callKey: String, sessionId: String, runner: String, harness: String, excerpt: String, level: String, key: String?, eventAtMs: Int64) {
        self.agentId = agentId
        self.machineId = machineId
        self.sender = sender
        self.callKey = callKey
        self.sessionId = sessionId
        self.runner = runner
        self.harness = harness
        self.excerpt = excerpt
        self.level = level
        self.key = key
        self.eventAtMs = eventAtMs
    }
}

package struct PushNoticeSummary: Decodable, Equatable {
    package let kind: String
    package let count: UInt64
    package let eventAtMs: Int64
    package let machineId: String?
    package let noticeIds: [UInt64]
    package let senderNames: [String]

    package init(kind: String, count: UInt64, eventAtMs: Int64, machineId: String?, noticeIds: [UInt64], senderNames: [String]) {
        self.kind = kind
        self.count = count
        self.eventAtMs = eventAtMs
        self.machineId = machineId
        self.noticeIds = noticeIds
        self.senderNames = senderNames
    }
}
