#if DEBUG
import UIKit

/// Selects a form profiling fixture or a clarification with a file link to tap.
enum AskPageProfileVariant: String {
    case light, heavy, links

    static func selected(from arguments: [String], launchArgument: String) -> Self {
        guard let index = arguments.firstIndex(of: launchArgument), index + 1 < arguments.count else { return .light }
        return Self(rawValue: arguments[index + 1]) ?? .light
    }

    var sampleFilename: String { self == .heavy ? "ask-page-profile-heavy.txt" : "ask-page-profile.txt" }
}

@MainActor enum AskPageProfileInput {
    nonisolated static let requestID = "ask_page_profile"

    struct Evidence {
        let attachments: [[String: Any]]
        let thread: [[String: Any]]
        let replies: [Int: Data]
    }

    static func heavyEvidence() throws -> Evidence {
        var replies: [Int: Data] = [:]
        var attachments: [[String: Any]] = []
        let photo = try image()
        let notes = Data("# Release checks\n\nReview the **release notes** with the team.".utf8)

        func file(index: Int, title: String, mime: String, data: Data) throws -> [String: Any] {
            var digest: [String: Any] = ["index": index, "title": title, "mime": mime, "byteCount": data.count]
            digest["requestID"] = Self.requestID
            digest["contentB64"] = data.base64EncodedString()
            replies[index] = try JSONSerialization.data(withJSONObject: digest)
            digest["requestID"] = nil
            digest["contentB64"] = nil
            return digest
        }
        for index in 1...6 {
            attachments.append(try file(index: index, title: "Evidence \(index).jpg", mime: "image/jpeg", data: photo))
        }
        for index in 7...9 {
            attachments.append(try file(index: index, title: "Release checks \(index - 6).md", mime: "text/markdown", data: notes))
        }
        attachments += [
            ["kind": "link", "title": "Release checklist", "mime": "text/html", "url": "https://example.org/release/checklist"],
            ["kind": "link", "title": "Tester notes", "mime": "text/html", "url": "https://example.org/release/notes"],
            ["title": "Missing identity", "mime": "application/octet-stream"],
        ]

        let photoEntries: Set<Int> = [2, 5, 8, 11, 14, 17, 20, 23, 26, 29]
        let thread = try (1...40).map { index -> [String: Any] in
            let agent = !index.isMultiple(of: 2)
            var message: [String: Any] = [
                "who": agent ? "agent" : "user", "atMs": 4_102_444_800_000 + Int64(index * 300_000),
            ]
            let link = [5, 15, 25, 35].contains(index)
                ? " See the [tester notes](https://example.org/release/notes/\(index))." : ""
            message["text"] = agent
                ? "@Ada, check **release item \(index)** with @Harbor before we publish.\(link)"
                : "@Harbor, I checked item \(index). Can @Ada confirm the remaining examples?"
            if index.isMultiple(of: 5) { message["attachmentIndexes"] = [(index / 5) % 6 + 1] }
            if photoEntries.contains(index) {
                let count = agent ? 2 : 1
                message["attachments"] = try (1...count).map { ordinal in
                    try file(index: 100 + index * 2 + ordinal, title: "Clarification \(index)-\(ordinal).jpg",
                             mime: "image/jpeg", data: photo)
                }
            }
            return message
        }
        return Evidence(attachments: attachments, thread: thread, replies: replies)
    }

    static func installMentionTargets() {
        AgentCreatureDirectory.shared.update([
            .init(agentID: "ask-profile-ada", name: "Ada", harness: "opencode", session: "ask_profile_ada", creature: nil),
            .init(agentID: "ask-profile-harbor", name: "Harbor", harness: "opencode", session: "ask_profile_harbor", creature: nil),
        ])
    }

    /// A real JPEG gives the thumbnail path bytes to decode without a network.
    private static func image() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let frame = CGRect(x: 0, y: 0, width: 960, height: 640)
        let rendered = UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(frame)
            for row in 0..<10 {
                for column in 0..<12 {
                    UIColor(hue: CGFloat(row * 12 + column) / 120, saturation: 0.65, brightness: 0.92, alpha: 1).setFill()
                    context.fill(CGRect(x: CGFloat(14 + column * 78), y: CGFloat(12 + row * 62), width: 67, height: 52))
                }
            }
        }
        guard let data = rendered.jpegData(compressionQuality: 0.85) else {
            throw ManagementCallError(message: "Could not encode the ask profile fixture's image")
        }
        return data
    }
}
#endif
