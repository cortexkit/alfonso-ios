import Foundation
import OccipitalKit

/// JSON crosses the library boundary here. The fold owns a native handle;
/// unlike the stateless calls it belongs to a single chat's fold worker.
enum OccipitalChatRules {
    final class Fold {
        private var handle: OccipitalKit.ChatFold?
        private(set) var projection = ChatFoldProjection()

        init(settings: String) throws {
            handle = try OccipitalKit.ChatFold(settings: settings)
        }

        @discardableResult
        func update(_ change: String, choices: inout [String: Bool]) throws -> String {
            guard let handle else { throw ChatFoldProjection.Failure.invalidPrefix }
            do {
                let result = try handle.update(change)
                let update = try JSONDecoder().decode(ChatFoldProjection.Update.self, from: Data(result.utf8))
                try projection.apply(update, choices: &choices)
                return result
            } catch {
                // The native fold may already have advanced. Its next suffix
                // would address a prefix the phone never accepted.
                self.handle = nil
                throw error
            }
        }
    }

    static func levels() throws -> String {
        try Occipital.chatLevels()
    }

    static func items(row: String, facts: String) throws -> String {
        try Occipital.chatItems(row: row, facts: facts)
    }

    static func words(_ request: String) throws -> String {
        try Occipital.chatCallWords(request)
    }

    static func hiddenQuotes(_ messages: String) throws -> String {
        try Occipital.chatHiddenQuotes(messages)
    }

    static func movingLine(_ words: String) throws -> String {
        try Occipital.chatMovingLine(words)
    }

    static func movingTitle(for running: ChatCallSummary?) throws -> String {
        let current = try running.map { try words($0.request()) }
        let line = try movingLine(current ?? "null")
        return try JSONDecoder().decode(ChatMovingLine.self, from: Data(line.utf8)).title
    }
}
