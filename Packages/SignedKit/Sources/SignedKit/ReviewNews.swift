import Foundation
import SignedCore

/// What the asking Fonso did with a question's documents that the person hasn't seen yet: it answered their notes on one, or replaced one.
/// All Alfonso apps share the rule and its words (the crate `review-news` of github.com/cortexkit/alfonso-rules).
public enum ReviewNews {
    public struct Question: Encodable, Equatable, Sendable {
        let languages: [String]
        /// Empty when the Fonso isn't known.
        let fonso: String
        let files: [File]
        let reviews: [Review]

        public init(languages: [String], fonso: String, files: [File], reviews: [Review]) {
            (self.languages, self.fonso, self.files, self.reviews) = (languages, fonso, files, reviews)
        }
    }

    public struct File: Encodable, Equatable, Sendable {
        let artifact: String
        let earlier: [String]
        let lastOpened: String?

        /// `lastOpened` is the version of the document that this device opened last.
        public init(artifact: String, earlier: [String], lastOpened: String?) {
            (self.artifact, self.earlier, self.lastOpened) = (artifact, earlier, lastOpened)
        }
    }

    public struct Review: Encodable, Equatable, Sendable {
        let id: String
        let file: String?
        let answeredAt: Int64?
        let seen: Int64?

        /// `seen` is the time of the last answer in the review that this device has shown.
        public init(id: String, file: String?, answeredAt: Int64?, seen: Int64?) {
            (self.id, self.file, self.answeredAt, self.seen) = (id, file, answeredAt, seen)
        }
    }

    public struct Lines: Decodable, Sendable {
        public struct OnFile: Decodable, Sendable {
            public let artifact: String
            public let line: SharedSentence
        }
        /// Answered notes on a document that the question doesn't have any more.
        public struct Gone: Decodable, Sendable {
            public let review: String
            /// Whether the review names the document that it is on, so that both can be opened.
            public let opens: Bool
            public let line: SharedSentence
        }
        /// For the question's row in a list.
        public let card: SharedSentence?
        public let files: [OnFile]
        public let gone: Gone?
    }

    public static func lines(_ question: Question) -> Lines? {
        guard let request = try? Bridge.encode(question) else { return nil }
        let (_, answer): (Void, Result<Lines, Refusal>) = Bridge.call { reply in
            Bridge.withBytes(request) { rules_review_news($0, $1, reply) }
        }
        return try? answer.get()
    }
}
