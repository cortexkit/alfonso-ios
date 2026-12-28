import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An update can replace an ask's inline attachments, putting a different file
/// at an index that held another one. Bytes cached by index must not survive
/// the revision that replaced them; artifact bytes, named by id, may.
@Suite @MainActor struct AskRevisionAttachmentTests {
    private func record(revision: Int, withThread: Bool = false) -> AskRequest {
        var fields: [String: Any] = [
            "requestID": "ask_files", "question": "Ship?", "askedAt": 1_000, "revision": revision,
        ]
        if withThread {
            fields["thread"] = [["atMs": 2_000, "who": "agent", "text": "more context"]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: fields)) ?? Data()
        return LiveUpdateTestRecords.decode(String(decoding: data, as: UTF8.self))
    }

    @Test func aNewRevisionDropsInlineBytesButKeepsArtifacts() async {
        let client = RevisingAttachmentClient()
        let model = AskListViewModel(client: client)
        model.applyLiveRecord(record(revision: 1))
        await model.fetchAttachment(requestID: "ask_files", ref: .inline(0))
        await model.fetchAttachment(requestID: "ask_files", ref: .artifact("art_same"))

        await client.revise()
        model.applyLiveRecord(record(revision: 2))

        let inlineAfterUpdate = model.attachmentFetchState(requestID: "ask_files", ref: .inline(0))
        #expect(inlineAfterUpdate == nil,
            "the old revision's inline bytes would be shown under the new revision")
        let artifactAfterUpdate = model.attachmentFetchState(
            requestID: "ask_files", ref: .artifact("art_same"))
        guard case .loaded = artifactAfterUpdate else {
            Issue.record("an artifact id names the same content, so its bytes should be kept")
            return
        }
        await model.fetchAttachment(requestID: "ask_files", ref: .inline(0))
        let reloaded = model.attachmentFetchState(requestID: "ask_files", ref: .inline(0))
        guard case let .loaded(payload) = reloaded else {
            Issue.record("the inline attachment did not reload")
            return
        }
        #expect(payload.data == Data("second file".utf8))
    }

    @Test func aNewerRecordOfTheSameRevisionKeepsInlineBytes() async {
        let model = AskListViewModel(client: RevisingAttachmentClient())
        model.applyLiveRecord(record(revision: 1))
        await model.fetchAttachment(requestID: "ask_files", ref: .inline(0))
        model.applyLiveRecord(record(revision: 1, withThread: true))
        let state = model.attachmentFetchState(requestID: "ask_files", ref: .inline(0))
        guard case .loaded = state else {
            Issue.record("a newer record of the same revision must not drop fetched bytes")
            return
        }
    }
}

/// Serves inline index 0 as one file before `revise()` and another after,
/// the way an ask update replaces its inline set, and one artifact throughout.
private actor RevisingAttachmentClient: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.artifactReadRange.rawValue
    }
    private var revised = false

    func revise() { revised = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "ask.attachment_content" else {
            throw ManagementCallError(message: "unexpected method \(method)")
        }
        let bytes = Data((revised ? "second file" : "first file").utf8)
        var reply: [String: Any] = [
            "requestID": params["requestID"] as? String ?? "",
            "title": "file.txt",
            "mime": "text/plain",
            "byteCount": bytes.count,
            "contentB64": bytes.base64EncodedString(),
        ]
        if let index = params["index"] as? Int {
            reply["index"] = index
        } else {
            reply["artifactId"] = params["artifactID"] as? String ?? ""
            reply["offset"] = 0
            reply["nextOffset"] = bytes.count
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }
}
