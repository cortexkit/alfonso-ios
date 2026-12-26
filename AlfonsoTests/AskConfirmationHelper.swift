import Foundation
@testable import Alfonso
import SubcChatAskSupport

extension AskListViewModel {
    /// Answers as a user who taps twice: arm, then send.
    ///
    /// Exists so tests ABOUT OUTCOME HANDLING read as one action instead of
    /// repeating the confirmation in every case. The confirmation itself is not
    /// tested through this helper — AnswerConfirmationTests calls `submitAnswer`
    /// directly, so a broken gate still fails there rather than being hidden by
    /// a convenience that arms on the caller's behalf.
    @discardableResult
    func submitConfirmedAnswer(_ answer: String, requestID: String) async -> AskRequest? {
        let revision = liveRecord(for: requestID)?.revision ?? 1
        armAnswer(answer, requestID: requestID, expectedRevision: revision)
        return await submitAnswer(answer, requestID: requestID, expectedRevision: revision)
    }
}
