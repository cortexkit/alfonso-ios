import Foundation

struct SessionNotice: Equatable, Sendable {
    let sender: String
    let text: String
    let deliveredAs: String
    var speaksFor: TranscriptSpeaksFor? = nil
    var wake: SessionWakeRecord? = nil
    var noticeRecord: NoticeRecord? = nil
    var cardSource: NoticeCardSource? = nil

    var senderName: String {
        ModuleNames.name(for: sender)
    }

    static func countLabel(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 notice" : "\(count) notices"
    }
}

extension SessionNotice {
    init?(_ value: [String: Any]) {
        guard let sender = value["sender"] as? String, let text = value["text"] as? String,
              let deliveredAs = value["deliveredAs"] as? String else { return nil }
        self.init(sender: sender, text: text, deliveredAs: deliveredAs,
                  speaksFor: TranscriptSpeaksFor.decode(value["speaksFor"]),
                  wake: SessionWakeRecord.read(value["wake"]), noticeRecord: NoticeRecord.read(value["noticeRecord"]))
    }
}

extension Decodable {
    /// The value from a part of a larger JSON object, or nil when it isn't one.
    static func read(_ object: Any?) -> Self? {
        guard let object, let bytes = try? JSONSerialization.data(withJSONObject: object, options: .fragmentsAllowed)
        else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }
}
