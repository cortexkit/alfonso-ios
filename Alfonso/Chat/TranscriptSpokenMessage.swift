import CoreFoundation
import Foundation

/// The stored outward message, separate from assistant prose and tool activity.
struct TranscriptSpokenMessage: Codable, Equatable, Sendable {
    struct Reply: Codable, Equatable, Sendable {
        let messageID: String
        let quote: String?
        let verified: Bool
    }

    struct Media: Codable, Equatable, Sendable {
        let kind: String
        var artifact: String?
        var mime: String?
        var byteCount: Int?
        var width: Int?
        var height: Int?
        var title: String?
        var name: String?
        var url: String?
        var repository: String?
        var added: Int?
        var removed: Int?
        var diff: Diff?
        var video: TranscriptVideoFacts?
        var thumbnail: Data? = nil

        private enum CodingKeys: String, CodingKey {
            case kind, artifact, mime, byteCount, width, height, title, name, url, repository, added, removed, diff, video
        }

        init?(wire: [String: Any]) {
            guard let kind = wire["kind"] as? String else { return nil }
            self.kind = kind
            artifact = wire["artifact"] as? String
            mime = wire["mime"] as? String
            byteCount = TranscriptSpokenMessage.count(wire["byteCount"])
            width = TranscriptSpokenMessage.count(wire["width"])
            height = TranscriptSpokenMessage.count(wire["height"])
            title = wire["title"] as? String
            name = wire["name"] as? String
            url = wire["url"] as? String
            repository = (wire["repo"] as? [String: Any])?["name"] as? String
            added = TranscriptSpokenMessage.count(wire["added"])
            removed = TranscriptSpokenMessage.count(wire["removed"])
            diff = kind == "diff" ? Diff(wire: wire) : nil
            video = kind == "file" ? TranscriptVideoFacts.decode(wire["video"]) : nil
        }

        var videoArtifact: String? {
            guard kind == "file", video != nil, let artifact, !artifact.isEmpty else { return nil }
            return artifact
        }

        func thumbnailReference(messageID: String?) -> TranscriptAttachmentThumbnailReference? {
            guard let videoArtifact, let messageID, !messageID.isEmpty else { return nil }
            return .spokenArtifact(artifact: videoArtifact, messageID: messageID)
        }
    }

    struct Diff: Codable, Equatable, Sendable {
        struct Repository: Codable, Equatable, Sendable {
            let host: String?
            let owner: String?
            let name: String

            var displayName: String { owner.map { "\($0)/\(name)" } ?? name }
        }

        enum Changes: Codable, Equatable, Sendable {
            case pullRequest(number: Int, head: String?)
            case commit(String)
            case range(base: String, head: String)
        }

        struct File: Codable, Equatable, Sendable {
            let path: String
            let from: String?
            let binary: Bool
            let added: Int?
            let removed: Int?
        }

        let repository: Repository
        let changes: Changes
        let files: [File]
        let added: Int?
        let removed: Int?

        init?(wire: [String: Any]) {
            guard let repo = wire["repo"] as? [String: Any], let name = repo["name"] as? String else { return nil }
            repository = Repository(host: repo["host"] as? String, owner: repo["owner"] as? String, name: name)
            if let pr = wire["pr"] as? [String: Any], let number = TranscriptSpokenMessage.count(pr["number"]) {
                changes = .pullRequest(number: number, head: pr["head"] as? String)
            } else if let commit = wire["commit"] as? String {
                changes = .commit(commit)
            } else if let range = wire["range"] as? [String: Any],
                      let base = range["base"] as? String, let head = range["head"] as? String {
                changes = .range(base: base, head: head)
            } else {
                return nil
            }
            files = (wire["files"] as? [[String: Any]] ?? []).prefix(200).compactMap { file in
                guard let path = file["path"] as? String else { return nil }
                let binary = TranscriptSpokenMessage.boolean(file["binary"]) == true
                return File(path: path, from: file["from"] as? String, binary: binary,
                            added: binary ? nil : TranscriptSpokenMessage.count(file["added"]),
                            removed: binary ? nil : TranscriptSpokenMessage.count(file["removed"]))
            }
            added = TranscriptSpokenMessage.count(wire["added"])
            removed = TranscriptSpokenMessage.count(wire["removed"])
        }
    }

    var text: String
    let partKey: String
    let partIndex: Int?
    let callID: String?
    let callKey: String?
    private(set) var replyTo: Reply?
    var media: [Media]
    let level: String?
    let key: String?
    let done: Bool?
    let deliver: String?
    /// The ask in whose thread the Fonso wrote these words. Nil for a message in the chat.
    private(set) var askID: String?
    /// Number of tool parts served before this message, not its sparse part index.
    let precedingToolCount: Int

    func videoThumbnailDemands(messageID: String?) -> [TranscriptAttachmentThumbnailReference] {
        media.compactMap { item in
            item.thumbnail == nil ? item.thumbnailReference(messageID: messageID) : nil
        }
    }

    var verifiedQuote: Reply? {
        guard let replyTo, replyTo.verified, let quote = replyTo.quote, !quote.isEmpty else { return nil }
        return replyTo
    }

    /// Only the drawn copy omits the quotation. Its reply target and the
    /// original transcript part survive if another answer arrives later.
    var omittingQuote: Self {
        var copy = self
        if let replyTo {
            copy.replyTo = Reply(messageID: replyTo.messageID, quote: nil, verified: replyTo.verified)
        }
        return copy
    }

    init?(wire: [String: Any], position: Int, precedingToolCount: Int) {
        guard wire["type"] as? String == "message", let text = wire["text"] as? String else { return nil }
        self.text = text
        self.precedingToolCount = precedingToolCount
        partIndex = Self.count(wire["partIndex"])
        partKey = wire["partKey"] as? String ?? String(partIndex ?? position)
        callID = wire["callId"] as? String
        callKey = wire["callKey"] as? String
        level = wire["level"] as? String
        key = wire["key"] as? String
        done = Self.boolean(wire["done"])
        deliver = wire["deliver"] as? String
        media = (wire["media"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(Media.init(wire:)) }
        if let reply = wire["replyTo"] as? [String: Any], let id = reply["messageId"] as? String {
            replyTo = Reply(messageID: id, quote: reply["quote"] as? String, verified: Self.boolean(reply["verified"]) == true)
        } else {
            replyTo = nil
        }
    }

    /// Words that the Fonso wrote into the thread of an ask, for example its answer to a question there. They are a tool call, but
    /// they are for the person, so they are drawn like a message. Nil for any other call, and when the words didn't come whole.
    init?(onAsk call: [String: Any]) {
        guard call["tool"] as? String == "ask", let input = call["input"] as? [String: Any], input["action"] as? String == "append",
              let ask = input["id"] as? String, ask.hasPrefix("ask_"),
              let text = input["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (call["inputTruncatedFields"] as? [String])?.contains("text") != true
        else { return nil }
        self.init(wire: ["type": "message", "text": text, "callId": call["callId"], "callKey": call["callKey"]].compactMapValues { $0 },
                  position: 0, precedingToolCount: 0)
        askID = ask
    }

    static func decode(parts: [Any]) -> [Self] {
        var precedingToolCount = 0
        return parts.enumerated().compactMap { position, raw in
            guard let part = raw as? [String: Any] else { return nil }
            if part["type"] as? String == "tool" { precedingToolCount += 1 }
            return Self(wire: part, position: position, precedingToolCount: precedingToolCount)
        }
    }

    private static func count(_ value: Any?) -> Int? {
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() {
            return Int(value.stringValue).flatMap { $0 >= 0 ? $0 : nil }
        }
        return (value as? String).flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }
}
