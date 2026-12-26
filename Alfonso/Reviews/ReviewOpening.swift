import UIKit

/// Opens the file or attachment a review is on, with its notes, from a tapped
/// review-reply notification.
///
/// The notification names only the review. The review's computer reads it
/// (`review.get`) for what it is on and the agent it is with. For a file it
/// confirms the file is still there (`operator.file_status`), and the reader
/// opens on that file as a chat link to it would. For a question's
/// attachment it describes the artifact (`artifact.get`), and the reader
/// opens it as that question's attachment.
///
/// A Fonso takes its reviews along when it moves to another computer. So when
/// the notification's computer doesn't have the review, the computer that holds
/// the review's Fonso now is asked, if the phone knows both.
@MainActor
enum ReviewOpening {
    enum Problem: Error, Equatable {
        /// The computer doesn't have the review.
        case reviewGone
        /// The review is on something other than a file, such as a diff.
        case notAFile
        /// The file isn't at its path anymore, or can't be read.
        case fileGone
        /// The computer no longer has the attachment, or won't share it.
        case attachmentGone
    }

    /// A read failed on the computer the review moved to, so what the reader is
    /// told names that computer and not the notification's.
    struct FailedElsewhere: Error {
        let computerName: String?
        let error: any Error
    }

    struct Opened {
        let document: ChatDocument
        let scope: ChatLinkScope
    }

    /// The document and link scope for `reviewID` on `computerID`.
    static func resolve(
        reviewID: String, computerID: String, client: any ManagementClient,
        computerName: String? = nil, services: ReviewServices = .shared, agentName: (String) async -> String?
    ) async throws -> Opened {
        do {
            return try await read(ReviewLocation(computer: computerID, review: reviewID), client: client,
                                  computerName: computerName, agentName: agentName)
        } catch Problem.reviewGone {
            guard let holder = await services.newHolder(ofReview: reviewID, refusedBy: computerID) else {
                throw Problem.reviewGone
            }
            let name = services.name(of: holder.id)
            do {
                return try await read(ReviewLocation(computer: holder.id, review: reviewID), client: holder.client,
                                      computerName: name, agentName: agentName)
            } catch let problem as Problem {
                throw problem
            } catch {
                throw FailedElsewhere(computerName: name, error: error)
            }
        }
    }

    /// Reads the review and what it is on from the one computer in `location`.
    private static func read(
        _ location: ReviewLocation, client: any ManagementClient, computerName: String?,
        agentName: (String) async -> String?
    ) async throws -> Opened {
        let review: DocumentReview
        do {
            review = try await client.reviewGet(at: location)
        } catch let refused as ReviewCallRefused where refused.refusal == .reviewNotFound {
            throw Problem.reviewGone
        }
        let document: ChatDocument
        switch review.subject.kind {
        case .file:
            guard let path = review.subject.path else { throw Problem.notAFile }
            guard case let .exists(size, _)? = try await client.fileStatuses(paths: [path]).first else {
                throw Problem.fileGone
            }
            document = .file(path: path, line: nil, size: size)
        case .artifact:
            document = .artifact(try await attachment(of: review.subject, client: client))
        case .diff:
            throw Problem.notAFile
        }
        let scope = ChatLinkScope(client: client)
        scope.computerName = computerName
        let name = await agentName(review.agentId)
        scope.reviewTarget = ReviewTarget(agentID: review.agentId, agentName: name ?? "the Fonso")
        return Opened(document: document, scope: scope)
    }

    /// The attachment an attachment review is on, as the computer describes
    /// it (`artifact.get`), marked with the question the review is from so
    /// it opens with that review's notes. Prefrontal keeps the question on every
    /// attachment review; one without it opens without notes rather than
    /// with another question's.
    private static func attachment(of subject: ReviewSubject, client: any ManagementClient) async throws -> ArtifactSummary {
        guard let id = subject.artifact else { throw Problem.notAFile }
        var summary: ArtifactSummary
        do {
            summary = try await client.artifactSummary(id: id)
        } catch let error as ManagementCallError where error.code != nil {
            throw Problem.attachmentGone
        }
        guard summary.kind == "file" else { throw Problem.attachmentGone }
        summary.ask = subject.ask
        return summary
    }

    /// What the reader is told when the review can't be opened.
    /// `appNotConfirmed` says that the computer offers no reviews because it
    /// hasn't confirmed this app (`ManagementClient.hasNotConfirmedApp(after:)`).
    static func sentence(for error: any Error, computerName: String? = nil, appNotConfirmed: Bool = false) -> String {
        if let elsewhere = error as? FailedElsewhere {
            return sentence(for: elsewhere.error, computerName: elsewhere.computerName)
        }
        if appNotConfirmed { return "Couldn't open that review. \(UnconfirmedAppWords.sentence(computerName))" }
        return switch error as? Problem {
        case .reviewGone?: "That review isn't on \(computerName ?? "the computer") anymore."
        case .notAFile?: "That review can't be opened on the phone yet."
        case .fileGone?: "The file that review is on isn't there anymore."
        case .attachmentGone?: "The attachment that review is on isn't there anymore."
        case nil: "Couldn't open that review. \(computerName ?? "The computer") didn't answer."
        }
    }

    /// The screen on top of the app's active window, which the reader is
    /// presented over.
    static func topController() -> UIViewController? {
        var top = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
