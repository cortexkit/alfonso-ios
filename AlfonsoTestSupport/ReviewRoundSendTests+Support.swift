import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ReviewRoundSendVectors {
    struct Fault: Decodable {
        let code: String
        let detail: FedJSONValue
        let message: String

        var reply: ReviewTestClient.Reply { .failure(.moduleError(code: code, message: message, detail: detail)) }
    }

    struct Sample: Decodable {
        struct Request: Decodable {
            let method: String
            let params: ReviewRoundRequest
        }

        let request: Request
        let reply: ReviewRoundReceipt?
        let error: Fault?

        var submission: ReviewSubmission {
            let params = request.params
            let edits = ReviewThreadEdits(replies: (params.replies ?? []).enumerated().map { index, reply in
                ReviewReplyDraft(id: "local-\(index)", note: reply.note, text: reply.text)
            }, states: params.states ?? [])
            return ReviewSubmission(target: .round(review: params.review, version: params.version), notes: params.notes ?? [],
                                    sendId: params.sendId, edits: edits)
        }
    }

    static func sample(_ name: String) throws -> Sample {
        try JSONDecoder().decode(Sample.self, from: data(name))
    }

    private static func data(_ name: String) throws -> Data {
        let folder = ReviewVectors.directory.deletingLastPathComponent().appendingPathComponent("reviews-round-send-v1")
        return try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }

    static func response(_ name: String) throws -> ReviewTestClient.Reply {
        let sample = try sample(name)
        if let error = sample.error { return error.reply }
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return .data(try JSONSerialization.data(withJSONObject: try #require(envelope["reply"])))
    }
}
