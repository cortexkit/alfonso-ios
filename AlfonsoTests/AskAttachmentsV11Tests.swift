import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// Checks that every new or changed sample in `Fixtures/ask-attachments-v1/`
/// decodes through the production decoder the app uses for that reply shape.
///
/// Reads go through `ask.get` decoding into `AskRequest`, exactly like
/// `ManagementClient.ask(requestID:)`. Mutation replies go through
/// `AskReplies.answerOutcome`, exactly like `persistAnswer`, including
/// `review-verdict-photo.json`, a review verdict that carries a photo.
private enum V11Samples {
    static func object(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ask-attachments-v1/\(name).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    static func read(_ name: String) throws -> AskRequest {
        let sample = try object(name)
        let reply = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.askGet.rawValue)
        return try JSONDecoder().decode(AskRequest.self, from: body)
    }

    static func answerResult(_ name: String) throws -> Data {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        return try JSONSerialization.data(withJSONObject: #require(reply["result"]))
    }
}

@MainActor
struct AskAttachmentsV11Tests {
    @Test func reviewAskReadNowShowsPhotoButton() throws {
        let ask = try V11Samples.read("read-review-ask")
        #expect(ask.requestID == "<review-ask>")
        #expect(ask.review == "rv_photo_vector")
        #expect(ask.answerKind == "single")
        #expect(ask.options?.map(\.label) == ["approve", "revise"])
        // Review asks carry answerPhotos: true, so the phone offers the photo
        // offers the photo button on a review ask.
        #expect(ask.answerPhotos == true)
        #expect(AskPhotos.permitsPicking(ask))
        #expect(AskPhotos.permitsPicking(ask, clarification: true))
    }

    @Test func askReadBothStillDecodesBothPhotoSets() throws {
        let ask = try V11Samples.read("ask-read-both")
        #expect(ask.answerPhotos == true)
        #expect(ask.answerArtifactIds == ["<artifact-2>", "<artifact-3>"])
        let answer = AskPhotos.imageFiles(in: ask.answerAttachments)
        #expect(answer.map(\.ref) == [.artifact("<artifact-2>"), .artifact("<artifact-3>")])
        #expect(answer.map(\.title) == ["first.png", "second.jpg"])
        #expect(ask.answerAttachments?.map(\.mime) == ["image/png", "image/jpeg"])
        #expect(ask.answerAttachments?.map(\.byteCount) == [130, 666])
        #expect(ask.attachments?.count == 3)
        let thread = try #require(ask.thread?.first)
        #expect(thread.artifactIds == ["<artifact-1>"])
        #expect(AskPhotos.imageFiles(in: thread.attachments).map(\.title) == ["detail.png"])
    }

    @Test func answerTwoPhotosDecodesThroughAnswerOutcome() throws {
        let outcome = try AskReplies.answerOutcome(V11Samples.answerResult("answer-two-photos"))
        guard case let .answered(request, alreadyAnswered) = outcome else {
            Issue.record("answer-two-photos should decode as an answered outcome, not \(outcome)")
            return
        }
        #expect(!alreadyAnswered)
        #expect(request.answer == "Here are the photos.")
        #expect(request.answerPhotos == true)
        #expect(request.answerArtifactIds == ["<artifact-2>", "<artifact-3>"])
        #expect(request.answerAttachments?.map(\.title) == ["first.png", "second.jpg"])
    }

    @Test func verdictPhotoDecodesThroughAnswerOutcome() throws {
        let outcome = try AskReplies.answerOutcome(V11Samples.answerResult("review-verdict-photo"))
        guard case let .answered(request, alreadyAnswered) = outcome else {
            Issue.record("review-verdict-photo should decode as an answered outcome, not \(outcome)")
            return
        }
        #expect(!alreadyAnswered)
        #expect(request.answer == "revise")
        #expect(request.review == "rv_photo_vector")
        #expect(request.answerPhotos == true)
        #expect(request.answerArtifactIds == ["<review-artifact>"])
        let photos = AskPhotos.imageFiles(in: request.answerAttachments)
        #expect(photos.map(\.title) == ["margin.png"])
        #expect(photos.map(\.mime) == ["image/png"])
    }

    @Test func bytesAndLinkReadDecodesLinkWithoutBytes() throws {
        let ask = try V11Samples.read("ask-read-bytes-and-link")
        #expect(ask.answerPhotos == true)
        let attachments = try #require(ask.attachments)
        #expect(attachments.count == 2)
        #expect(attachments[0].title == "source.txt")
        #expect(attachments[0].mime == "text/plain")
        #expect(attachments[0].byteCount == 24)
        #expect(!attachments[0].isLink)
        #expect(attachments[1].isLink)
        #expect(attachments[1].url == "https://example.test/reference")
        // Links name a URL and have no bytes, so the reader skips them.
        #expect(AskPhotos.readerFiles(in: ask).count == 1)
        #expect(AskPhotos.imageFiles(in: ask.attachments).isEmpty)
    }

    @Test func sourceFileReadDecodesDespiteSourcePath() throws {
        let ask = try V11Samples.read("ask-read-source-file")
        let attachments = try #require(ask.attachments)
        #expect(attachments.count == 1)
        #expect(attachments[0].title == "source.txt")
        #expect(attachments[0].mime == "text/plain")
        #expect(attachments[0].byteCount == 24)
        #expect(AskPhotos.readerFiles(in: ask).count == 1)
    }

    /// The clarification decoder keeps the earlier agent file and its artifact ID.
    @Test func clarificationReplyRetainsTheEarlierAgentFile() throws {
        let sample = try V11Samples.object("clarification-after-agent-file")
        let reply = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.askRequestClarification.rawValue)
        let thread = try AskReplies.clarification(body)
        #expect(thread.count == 2)
        let agentEntry = try #require(thread.first)
        #expect(agentEntry.artifactIds == ["<source-artifact-0>"])
        #expect(agentEntry.attachments?.map(\.title) == ["source.txt"])
    }

    @Test func policyRefusalKeepsPhoneSentence() throws {
        let reply = try #require(V11Samples.object("refused-policy")["reply"] as? [String: Any])
        let code = try #require(reply["code"] as? String)
        #expect(code == "attachments_not_supported_for_ask")
        // The phone shows its own sentence for this refusal code, regardless
        // of the server's message.
        #expect(AskPhotos.failureText(code: code) == "Photos can't go with this kind of answer.")
        let body = try JSONSerialization.data(withJSONObject: reply)
        do {
            try AskPhotos.checkReply(body, hasPhotos: true)
            Issue.record("The policy refusal should throw for a photo answer.")
        } catch let refusal as AskPhotoSendError {
            #expect(refusal.sentence() == "Photos can't go with this kind of answer.")
        }
    }
}
