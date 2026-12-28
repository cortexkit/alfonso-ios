import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum MentionInputTestsHelpers {
    /// A review reader on a file with no review yet, open and ready to take
    /// notes.
    static func reviewModel() async throws -> ReviewReaderModel {
        let services = ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
                                      reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        let model = ReviewReaderModel(path: ReviewVectors.path, file: "We ship in two phases.\n",
                                      sha256: ReviewVectors.sha, computerID: ReviewVectors.computer,
                                      target: ReviewTarget(agentID: "agent_ada", agentName: "Ada"),
                                      client: NoReviewsClient(), computerName: "Studio", services: services)
        await model.open()
        return model
    }

    /// A computer that holds no reviews.
    struct NoReviewsClient: ManagementClient {
        let computerID: String? = ReviewVectors.computer
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            method == FedOperation.reviewList.rawValue ? Data(#"{"reviews":[]}"#.utf8) : Data("{}".utf8)
        }
    }
}
