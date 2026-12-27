import Foundation
import SubcChatAskSupport

/// Committed photos, in the same order as the pictures in the composer.
struct AskPhotoReference: Equatable, Sendable {
    let attachmentID: String
    let filename: String

    var params: [String: any Sendable] {
        ["attachment_id": attachmentID, "filename": filename]
    }
}

enum AskPhotos {
    static let maximumCount = 4

    static func remainingCapacity(for count: Int) -> Int { max(0, maximumCount - count) }

    static func permitsPicking(_ ask: AskRequest, clarification: Bool = false) -> Bool {
        clarification || ask.answerPhotos == true
    }

    @MainActor
    static func imageFiles(in attachments: [AskAttachment]?) -> [OpenAskAttachment] {
        OpenAskAttachment.files(in: attachments ?? []).filter { AskDetailView.isImage(mime: $0.mime) }
    }

    @MainActor
    static func readerFiles(in ask: AskRequest) -> [OpenAskAttachment] {
        let attachments = (ask.attachments ?? []) + (ask.answerAttachments ?? [])
            + (ask.thread ?? []).flatMap { $0.attachments ?? [] }
        var seen = Set<AskAttachmentRef>()
        return OpenAskAttachment.files(in: attachments).filter { seen.insert($0.ref).inserted }
    }

    static func failureText(code: String?, clarification: Bool = false) -> String {
        switch code {
        case "attachment_unknown", "attachment_incomplete", "attachment_expired":
            unfinishedText(clarification: clarification)
        case "attachment_not_image":
            "Only photos can go with an answer."
        case "attachments_not_supported_for_ask":
            "Photos can't go with this kind of answer."
        default:
            "Couldn't send the photos with this answer."
        }
    }

    static func unfinishedText(clarification: Bool = false) -> String {
        clarification
            ? "The photos didn't finish sending. Nothing was asked. Try again."
            : "The photos didn't finish sending. Nothing was answered. Try again."
    }

    /// Whether a recorded answer has exactly the photos that were sent with an
    /// answer, in their order. The computer gives each photo an id of its own
    /// when it saves the answer, and the record doesn't name the upload. It
    /// keeps the sent name, type and bytes as they were, so those are compared.
    static func recorded(_ attachments: [AskAttachment]?, match sent: [MessageAttachment]) -> Bool {
        (attachments ?? []).elementsEqual(sent) { recorded, photo in
            recorded.title == photo.filename && recorded.mime == photo.mime && recorded.byteCount == photo.data.count
        }
    }

    static func leftBehindText(_ count: Int, answers: Bool = false) -> String {
        "Your \(count == 1 ? "photo" : "photos") didn't go with \(answers ? "them" : "it")."
    }

    /// A fresh attempt starts fresh uploads. No refused or expired reference is
    /// kept in the draft, and a lost mutation reply never calls this again.
    static func upload(_ photos: [MessageAttachment], client: any ManagementClient) async throws -> [AskPhotoReference] {
        guard photos.count <= maximumCount else { throw AskPhotoSendError.tooMany }
        let uploader = AttachmentUploader(staging: AttachmentStagingClient(client: client))
        var references: [AskPhotoReference] = []
        for photo in photos {
            guard ["image/png", "image/jpeg", "image/webp", "image/gif"].contains(photo.mime) else {
                throw AskPhotoSendError.refused("attachment_not_image")
            }
            do {
                let id = try await uploader.upload(photo.data, mime: photo.mime)
                references.append(AskPhotoReference(attachmentID: id, filename: photo.filename))
            } catch {
                throw AskPhotoSendError.unfinished
            }
        }
        return references
    }

    static func checkReply(_ body: Data, hasPhotos: Bool) throws {
        guard hasPhotos,
              let raw = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let code = raw["code"] as? String,
              // Revision and answer conflicts are not photo-upload refusals.
              // The answer parser reads the current ask carried by these replies.
              code != "ask_revised", code != "conflict",
              raw["ok"] as? Bool == false || raw["message"] is String else { return }
        throw AskPhotoSendError.refused(code)
    }
}

enum AskPhotoSendError: Error {
    case tooMany
    case unfinished
    case refused(String)

    func sentence(clarification: Bool = false) -> String {
        switch self {
        case .tooMany: "Only four photos can go with one answer."
        case .unfinished: AskPhotos.unfinishedText(clarification: clarification)
        case let .refused(code): AskPhotos.failureText(code: code, clarification: clarification)
        }
    }
}
