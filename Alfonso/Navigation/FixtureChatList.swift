#if DEBUG
import Foundation

/// A few messages served as the list of a chat that rests, for the offline
/// fixtures whose screens hold a chat.
struct FixtureChatList: Sendable {
    enum Message: Sendable {
        case person(String), reply(String)
    }

    let messages: [Message]

    /// What the chat's watch says when it opens, at the view it was asked for.
    func opening(view: String?) throws -> Data {
        var entries = messages.enumerated().map { index, message -> [String: Any] in
            let number = index + 1, name = "m\(number)"
            var entry: [String: Any] = ["place": String(format: "%010d.%05d", number, 0), "message": name, "ordinal": number,
                                        "turn": "fixture", "rev": 1, "simple": true]
            switch message {
            case .person(let text):
                entry["id"] = name
                entry["kind"] = "person"
                entry["content"] = ["text": text, "parts": [["type": "text", "text": text, "partKey": "0"]]] as [String: Any]
            case .reply(let text):
                entry["id"] = "\(name)#0"
                entry["kind"] = "passage"
                entry["part"] = "0"
                entry["content"] = ["text": text, "final": true] as [String: Any]
            }
            return entry
        }
        entries.append(["id": "chat", "kind": "chat", "place": "~~", "rev": 1, "simple": true, "content": [
            "activity": ["state": "idle"], "lastRun": ["runId": "fixture", "state": "completed"],
        ] as [String: Any]])
        return try JSONSerialization.data(withJSONObject: [
            "log": "fixture", "asOf": 1, "stretches": [[String: Any]()], "view": view ?? "full", "entries": entries,
        ] as [String: Any])
    }

    /// A watch that opens and then has nothing new to say.
    func watch(params: [String: any Sendable]) throws -> any ManagementWatch {
        Watch(opening: try opening(view: params["view"] as? String))
    }

    private struct Watch: ManagementWatch {
        let events: AsyncStream<ManagementWatchEvent>
        private let continuation: AsyncStream<ManagementWatchEvent>.Continuation

        init(opening: Data) {
            (events, continuation) = AsyncStream.makeStream()
            continuation.yield(.notice(opening))
        }

        func cancel() async {
            continuation.yield(.ended(ManagementWatchEnd(reason: ManagementWatchEnd.unsubscribed)))
            continuation.finish()
        }
    }
}
#endif
