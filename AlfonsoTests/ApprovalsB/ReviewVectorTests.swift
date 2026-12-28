import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct ReviewVectorTests {
    /// Check the held review samples, which use synthetic names and IDs.
    @Test func reviewsArePinnedToTheirManifest() throws {
        let digests = [
            "README.md": "cd1292af259b8e513a248f8a3b7ec0b4ec7646a0d048fad53d5bfebf7a88fb5a",
            "SHA256SUMS": "310cb89f9748b86c70c9f43de499902dc0a9d62fb54fd2090f07c6376c3e8475",
            "agent-reply.json": "6616aa97f819ab0a790c37a6d087e50006b534b8597852fd02bcf8116f3f68dd",
            "artifact-ambiguous-ask-refusal.json": "6df91f97baa22401ba9657d8c1738531ce4b0d9d987a518d6dcba703d1167ffd",
            "artifact-create.json": "6bb8b267680e547f85c0055a1ce4657c33b5ab07e900ffaad2c54c61a037a44f",
            "artifact-get.json": "8a04fd78dbef28691e9c3e3b28ca85fb7cf0854193a14392e9d87cf0944775a7",
            "artifact-non-text-refusal.json": "9b366c18dce59345d06d127270b357952795c9cf5c2bb9cfb54e589d4d54e5a1",
            "artifact-second-round.json": "5b17ccfc44eef68ceb08e2549a9346c4187d1a742cd07da88f9b1a0c47b86ae6",
            "diff-review.json": "6dd551704c90d657b567c9768ba1218dad6726e7851d0adf80d7fc73b01e593c",
            "list-by-artifact-ask.json": "5bfe8976ae4a59f47a72f5b448f64c870d0a45c6bc86e4a5ca153d719d87db69",
            "list-by-artifact.json": "151cdbed28018ccbd52361ff732f2130c05238d65a090bad8b3ab97092a6af7f",
            "list-by-path.json": "21a2d2f9dba99da580950e65d32daed1c608ba7e278ccc6e5c9cdab797696a43",
            "open-with-three-notes.json": "71c2dc3c5a57f7407653f5c4cca5a81d0889fc4dfc19038c288273b7cbcadbe1",
            "refusals.json": "1fb0d782d2910fc21baed82cce510f4f1c16d8e4a3c0339caef90f765f3a952d",
            "review-request-answered.json": "b83f7bd37d6a26e78e9effdc4c7cd1206a6acb7b519f4a92a702177c555f621d",
            "second-round.json": "39629f88aa78f9e8bb74756407827312773ee863e9aa0439f44f9211ec23956b",
            "state-set-and-cleared.json": "ac6d61f53993ac1d827df06b5732889583167a967df7e58261f3dc912b2066e4",
            "watch-cursor-refusals.json": "b68ea083378a4a31adb9dfba8e78cbb78d8f1d41093238a0948aefbc9197d734",
        ]
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: ReviewVectors.directory.path)) == Set(digests.keys))
        for (name, expected) in digests {
            let data = try Data(contentsOf: ReviewVectors.directory.appendingPathComponent(name))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == expected, "\(name) changed")
        }
        let manifest = try String(contentsOf: ReviewVectors.directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        for line in manifest.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            #expect(fields.count == 2)
            #expect(digests[String(fields[1])] == String(fields[0]))
        }
        #expect(manifest.split(separator: "\n").count == 16)
    }

    @Test func createReplayRoundAndGetDecodeThroughProductionCalls() async throws {
        let open = try ReviewVectors.data("open-with-three-notes.json", ["open", "reply"])
        let replay = try ReviewVectors.data("open-with-three-notes.json", ["repeat", "reply"])
        let round = try ReviewVectors.data("second-round.json", ["round", "reply"])
        let first = try JSONDecoder().decode(ReviewRoundReceipt.self, from: open)
        let get = try JSONEncoder().encode(first.review)
        let client = ReviewTestClient([.data(open), .data(replay), .data(round), .data(get)])
        let notes = try ReviewVectors.openNotes()
        let created = try await client.reviewCreate(computer: ReviewVectors.computer, agent: "<head-agent-id>",
                                                    subject: .file(path: ReviewVectors.path, sha256: ReviewVectors.sha), notes: notes, sendId: "send-open-1")
        #expect(created.clientNoteIds == ["c1": "n1", "c2": "n2", "c3": "n3"])
        #expect(created.review.notes.map(\.kind) == [.comment, .question, .change])
        #expect(created.review.rounds[0].delivery?.state == "pending")
        #expect(created.review.notes[1].anchor?.file?.start == 10)
        let repeated = try await client.reviewCreate(computer: ReviewVectors.computer, agent: "<head-agent-id>",
                                                     subject: .file(path: ReviewVectors.path, sha256: ReviewVectors.sha), notes: notes, sendId: "send-open-1")
        #expect(repeated.replayed)
        let later = try await client.reviewRound(at: ReviewVectors.location, version: String(repeating: "b", count: 64),
                                                 notes: [ReviewNoteDraft(clientNoteId: "c4", kind: .comment, text: "Clearer now.")], sendId: "send-round-2")
        #expect(later.review.rounds.map(\.number) == [1, 2])
        #expect(later.review.notes[1].replies[0].author.id == "<head-agent-id>")
        #expect(try await client.reviewGet(at: ReviewVectors.location) == first.review)
        let calls = await client.calls
        try ReviewVectors.expectRequest(calls[0], file: "open-with-three-notes.json", path: ["open"])
        try ReviewVectors.expectRequest(calls[1], file: "open-with-three-notes.json", path: ["repeat"])
        try ReviewVectors.expectRequest(calls[2], file: "second-round.json", path: ["round"])
        #expect(try ReviewVectors.json(calls[3].params) == .object(["review": .string("<review-1>")]))
    }

    @Test func listDiffAndUnaryCursorRequestsMatchSamples() async throws {
        let diffSubject = ReviewSubject.diff(repository: "<scratch>/repo", base: "ed8aa699c029a0891bc531ef7a2018bf554fc268",
                                             head: "1a202a39a90c0ca38ecef5fce54355bd42ca2159", files: [
                                                ReviewFileConfidence(path: "<scratch>/repo/c.md", confidence: .high, reason: "New page, no code."),
                                                ReviewFileConfidence(path: "<scratch>/repo/a.rs", confidence: .low, reason: "Adds a call on the hot path."),
                                             ])
        let diffNote = ReviewNoteDraft(clientNoteId: "c1", kind: .question,
                                      anchor: try ReviewAnchor(diff: ReviewDiffAnchor(path: "a.rs", side: .new, startLine: 2, endLine: 2, exact: "    b();")),
                                      text: "Why call b here?")
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("list-by-path.json", ["list", "reply"])),
            .data(try ReviewVectors.data("list-by-path.json", ["secondReview", "reply"])),
            .data(try ReviewVectors.data("diff-review.json", ["create", "reply"])),
            .data(try ReviewVectors.data("diff-review.json", ["firstPage", "reply"])),
            .data(try ReviewVectors.data("agent-reply.json", ["watch", "reply"])),
        ])
        let list = try await client.reviewList(computer: ReviewVectors.computer, path: ReviewVectors.path)
        #expect(list.map(\.id) == ["<review-2>", "<review-1>"])
        _ = try await client.reviewCreate(computer: ReviewVectors.computer, agent: "<head-agent-id>",
                                         subject: .file(path: ReviewVectors.path, sha256: String(repeating: "b", count: 64)),
                                         notes: [ReviewNoteDraft(clientNoteId: "c1", kind: .question, text: "Is this the final version?")], sendId: "send-open-2")
        let diff = try await client.reviewCreate(computer: ReviewVectors.computer, agent: "<head-agent-id>", subject: diffSubject,
                                                 notes: [diffNote], sendId: "send-diff-1")
        #expect(diff.review.notes[0].anchor?.diff?.side == .new)
        let page = try await client.reviewDiff(at: ReviewLocation(computer: ReviewVectors.computer, review: "<review-3>"), round: 1)
        #expect(page.files.map(\.path) == ["a.rs", "c.md", "new.txt"])
        #expect(page.files[0].confidence == .low)
        #expect(page.files[2].oldPath == "old.txt")
        #expect(page.nextFileCursor == nil)
        let watch = try await client.reviewWatch(at: ReviewVectors.location, cursor: "<review-1>:1")
        #expect(watch.cursor == "<review-1>:2")
        #expect(watch.events.map(\.kind) == ["reply"])
        #expect(await client.subscriptions == 0)
        let calls = await client.calls
        for (index, file, path) in [(0, "list-by-path.json", "list"), (1, "list-by-path.json", "secondReview"),
                                    (2, "diff-review.json", "create"), (3, "diff-review.json", "firstPage"), (4, "agent-reply.json", "watch")] {
            try ReviewVectors.expectRequest(calls[index], file: file, path: [path])
        }
        #expect(ReviewRequests.diff(review: "rv", round: 2, fileCursor: "opaque_next")["fileCursor"] as? String == "opaque_next")
        #expect(ReviewRequests.list(path: "p", open: false)["open"] as? Bool == false)
    }

    @Test func savedNotesRetainStateReasonsAndRepliesFromEarlierReviews() throws {
        let marked = try ReviewVectors.decode(ReviewNote.self, "state-set-and-cleared.json", ["set", "reply", "note"])
        #expect(marked.state == .wontFix && marked.reason == "The spelling is a quoted name.")
        let cleared = try ReviewVectors.decode(ReviewNote.self, "state-set-and-cleared.json", ["cleared", "reply", "note"])
        #expect(cleared.state == .open && cleared.reason == nil)
        let reply = try ReviewVectors.decode(ReviewNote.self, "agent-reply.json", ["reply", "result", "note"])
        #expect(reply.replies[0].id == "r1")
        let ask = try ReviewVectors.askRecord()
        #expect(ask.requestID == "ask_<review-4>")
        #expect(ask.question == "Is the design ready to build?")
    }

    @Test
    func reviewAskRetainsItsReviewIDThroughTheSDKDecoder() throws {
        let ask = try ReviewVectors.askRecord()
        #expect(ReviewAsk.reviewID(in: ask) == "<review-4>")
    }

    @Test func fileAnchorMappingIsLosslessAndOpaqueKeysRemainVerbatim() async throws {
        let text = "🙂 before\r\n**café** after"
        let start = text.utf8.count - "**café** after".utf8.count
        let anchor = try MarkdownAnchor.make(file: text, byteRange: start..<(start + "**café**".utf8.count))
        let wire = try ReviewAnchor(file: anchor)
        #expect(wire.file == anchor)
        let fields = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(wire))
        #expect(fields == .object([
            "exact": .string("**café**"), "prefix": .string("🙂 before\r\n"), "suffix": .string(" after"),
            "start": .number(13), "end": .number(22), "startLine": .number(2), "endLine": .number(2),
        ]))
        let operations: [FedOperation] = [.reviewCreate, .reviewRound, .reviewGet, .reviewList, .reviewWatch, .reviewDiff, .reviewSetState, .reviewRespond]
        let opaque = Data(#"{"clientNoteIds":{"client_note_1":"n1"},"anchor":{"source_bytes":5}}"#.utf8)
        for operation in operations {
            let params = try FedManagementClient.wireParams(["review": "rv"], harness: "h", sessionID: "s", callerDirectory: "d", method: operation.rawValue)
            #expect(params == (try FedJSONObject.snapshot(["review": "rv"])))
            let envelope = try JSONSerialization.data(withJSONObject: ["result": JSONSerialization.jsonObject(with: opaque)])
            let decoded = try FedManagementClient.decodeReply(body: envelope, method: operation.rawValue)
            #expect(try JSONDecoder().decode(JSONValue.self, from: decoded) == JSONDecoder().decode(JSONValue.self, from: opaque))
        }
    }
}
