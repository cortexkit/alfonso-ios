import Foundation

/// Numbered rows without message ids are scoped to their transcript frame.
enum ReaderTranscriptIdentity {
    static func key(for message: AgentTranscriptMessage) -> String? {
        guard message.messageID?.isEmpty != false, !message.isUnnumbered,
              let frame = message.transcriptFrame else { return nil }
        // The existing identity prefix is independent of the module serving the row.
        return "thalamus:\(frame.utf8.count):\(frame):\(message.ordinal)"
    }
}

/// A served durable id wins; numbered rows without one use their frame and ordinal.
struct MessageIdentity: Hashable, Codable, Sendable {
    private let messageID: String?
    private let readerKey: String?
    /// Borrowed: an initializer otherwise takes its argument as its own, so
    /// every row identity copied the whole message (dozens of fields) to read
    /// two of them, about 1 ms per thousand rows on each chat update.
    init(_ message: borrowing AgentTranscriptMessage) {
        messageID = message.messageID.flatMap { $0.isEmpty ? nil : $0 }
        readerKey = messageID == nil ? ReaderTranscriptIdentity.key(for: message) ?? "ordinal:\(message.ordinal)" : nil
    }
    func matches(_ message: AgentTranscriptMessage) -> Bool { self == MessageIdentity(message) }
    var stableKey: String {
        if let messageID { return "m:\(messageID.utf8.count):\(messageID)" }
        return readerKey ?? ""
    }
    private enum CodingKeys: String, CodingKey { case messageID, readerKey }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try values.decodeIfPresent(String.self, forKey: .messageID)
        readerKey = try values.decodeIfPresent(String.self, forKey: .readerKey)
        guard messageID?.isEmpty == false || readerKey?.isEmpty == false else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "A saved boundary needs a readable turn identity"))
        }
    }
}
