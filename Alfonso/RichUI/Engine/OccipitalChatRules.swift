import Foundation
import OccipitalKit

/// The shared library's rules for a chat's rows. JSON crosses its boundary here.
enum OccipitalChatRules {
    static func levels() throws -> String {
        try Occipital.chatLevels()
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
