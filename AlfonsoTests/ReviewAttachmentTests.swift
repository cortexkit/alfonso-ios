import CryptoKit
import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

/// Prefrontal's attachment samples, with the markers they're written in, and a
/// stand-in attachment the phone reads.
enum AttachmentVectors {
    static let artifact = "<artifact-1>"
    /// The question the samples' first review is from.
    static let ask = "ask_attachment_design"
    /// Another question the same artifact is attached to.
    static let otherAsk = "ask_attachment_design_again"
    static let firstSha = "43a0a2e15bb1fe51df3cc8e8c7a395019bf012c4b3443bd5ff18dffcfcfa0536"
    static let laterSha = "38bab2f378dfba73c1f0c58c4700a6420bb569ccb3acfab20cc422c3777564c7"
    static let target = ReviewTarget(agentID: "<head-agent-id>", agentName: "Ada")
    static let location = ReviewLocation(computer: ReviewVectors.computer, review: "<artifact-review-1>")
    /// A markdown attachment holding the passage the samples' first note quotes.
    static let text = "# Design\nFirst phase.\n"
    static var bytes: Data { Data(text.utf8) }
    static var bytesSha: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static let noReviews = Data(#"{"reviews":[],"nextCursor":null}"#.utf8)

    /// The notes a sample's request sends, decoded as the drafts the phone
    /// would have saved.
    static func notes(_ file: String, _ step: String) throws -> [ReviewNoteDraft] {
        try ReviewVectors.decode([ReviewNoteDraft].self, file, [step, "request", "params", "notes"])
    }

    /// The `artifact.stat` reply for `text`, which the ranged read checks the
    /// bytes against.
    static func stat(sha256: String = bytesSha) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "size": bytes.count, "sealed": true, "sha256": sha256, "mime": "text/markdown", "title": "Design notes.md",
        ])
    }

    /// The `artifact.get` reply for the attachment.
    static func summaryReply(kind: String = "file") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "artifactId": artifact, "title": "Design notes.md", "kind": kind, "mime": "text/markdown",
            "byteCount": bytes.count,
        ])
    }

    static func summary(ask: String? = nil) -> ArtifactSummary {
        ArtifactSummary(id: artifact, title: "Design notes.md", kind: "file", mime: "text/markdown",
                        byteCount: bytes.count, url: nil, ask: ask)
    }

    /// A refusal sample's error, refused through the test client under a
    /// message that says nothing, so only its code can decide.
    static func refusal(_ file: String) throws -> ReviewTestClient.Reply {
        struct WireError: Decodable { let code: String; let detail: FedJSONValue? }
        let error = try ReviewVectors.decode(WireError.self, file, ["error"])
        return .failure(.moduleError(code: error.code, message: "Everything succeeded, regardless of code.", detail: error.detail))
    }

    /// The params of a call and of a sample's request, each without its send
    /// id, which the phone makes fresh.
    static func withoutSendIDs(_ call: ReviewTestClient.Call, file: String, step: String) throws
        -> (sent: JSONValue, recorded: JSONValue) {
        guard case var .object(sent) = try ReviewVectors.json(call.params),
              case var .object(recorded) = try ReviewVectors.decode(JSONValue.self, file, [step, "request", "params"])
        else { throw ReviewReadError.wrongReview }
        sent["sendId"] = nil
        recorded["sendId"] = nil
        return (.object(sent), .object(recorded))
    }
}

/// Notes on a question's attachment: the requests prefrontal's samples show, a
/// draft per question, the review each question follows, and the refusals.
@MainActor
struct ReviewAttachmentTests {
    private func services(_ client: ReviewTestClient) throws -> ReviewServices {
        let services = ReviewServices(
            drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
            reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        services.start { _ in client }
        return services
    }

    private func model(_ client: ReviewTestClient, ask: String = AttachmentVectors.ask,
                       sha: String = AttachmentVectors.firstSha, services: ReviewServices? = nil,
                       document: ReviewDocument? = nil) throws -> ReviewReaderModel {
        ReviewReaderModel(
            document: document ?? .attachment(artifact: AttachmentVectors.artifact, ask: ask),
            file: AttachmentVectors.text, sha256: sha, computerID: ReviewVectors.computer,
            target: AttachmentVectors.target, client: client, services: try services ?? self.services(client))
    }

    // MARK: Requests

    /// Create, a later round, a read and the list by artifact go out exactly
    /// as prefrontal's samples show: an attachment's create names its question and
    /// no agent.
    @Test func attachmentRequestsMatchCoresSamples() async throws {
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("artifact-create.json", ["create", "reply"])),
            .data(try ReviewVectors.data("artifact-second-round.json", ["round", "reply"])),
            .data(try ReviewVectors.data("artifact-get.json", ["reply"])),
            .data(try ReviewVectors.data("list-by-artifact.json", ["list", "reply"])),
            .data(try ReviewVectors.data("list-by-artifact.json", ["secondReview", "reply"])),
        ])
        let created = try await client.reviewCreate(
            computer: ReviewVectors.computer, agent: "<head-agent-id>",
            subject: .artifact(AttachmentVectors.artifact, sha256: AttachmentVectors.firstSha, ask: AttachmentVectors.ask),
            notes: try AttachmentVectors.notes("artifact-create.json", "create"), sendId: "send-artifact-1")
        #expect(created.clientNoteIds == ["a1": "n1"])
        #expect(created.review.subject.ask == AttachmentVectors.ask)
        let later = try await client.reviewRound(
            at: AttachmentVectors.location, version: AttachmentVectors.laterSha,
            notes: try AttachmentVectors.notes("artifact-second-round.json", "round"), sendId: "send-artifact-round-2")
        #expect(later.review.rounds.map(\.version) == [AttachmentVectors.firstSha, AttachmentVectors.laterSha])
        let read = try await client.reviewGet(at: AttachmentVectors.location)
        #expect(read == (try ReviewVectors.decode(DocumentReview.self, "artifact-get.json", ["reply"])))
        let page = try await client.reviewListPage(computer: ReviewVectors.computer, artifact: AttachmentVectors.artifact)
        #expect(page.reviews.map(\.subject.ask) == [AttachmentVectors.otherAsk, AttachmentVectors.ask])
        _ = try await client.reviewCreate(
            computer: ReviewVectors.computer, agent: "<head-agent-id>",
            subject: .artifact(AttachmentVectors.artifact, sha256: AttachmentVectors.laterSha, ask: AttachmentVectors.otherAsk),
            notes: [], sendId: "send-artifact-2")
        let calls = await client.calls
        try ReviewVectors.expectRequest(calls[0], file: "artifact-create.json", path: ["create"])
        try ReviewVectors.expectRequest(calls[1], file: "artifact-second-round.json", path: ["round"])
        try ReviewVectors.expectRequest(calls[2], file: "artifact-get.json", path: [])
        try ReviewVectors.expectRequest(calls[3], file: "list-by-artifact.json", path: ["list"])
        try ReviewVectors.expectRequest(calls[4], file: "list-by-artifact.json", path: ["secondReview"])
    }

    /// An attachment's create without its question is never built, so prefrontal
    /// is never left to choose among the questions the attachment is on.
    @Test func aRequestWithoutTheQuestionIsNeverBuilt() throws {
        for ask in [nil, ""] as [String?] {
            let subject = ReviewSubject(kind: .artifact, sha256: AttachmentVectors.laterSha,
                                        artifact: AttachmentVectors.artifact, ask: ask)
            #expect(throws: ReviewRequestError.attachmentWithoutAsk) {
                _ = try ReviewRequests.submission(ReviewSubmission(
                    target: .create(agent: "<head-agent-id>", subject: subject), notes: [], sendId: "send-artifact-ambiguous"))
            }
        }
        let store = try ReviewDraftStore(url: ReviewVectors.temporaryURL())
        let key = ReviewDraftKey(computer: ReviewVectors.computer, subject: .artifact(
            artifact: AttachmentVectors.artifact, sha256: AttachmentVectors.laterSha, ask: AttachmentVectors.ask))
        try store.save(ReviewNoteDraft(kind: .comment, text: "x"), for: key)
        let bare = ReviewSubject(kind: .artifact, sha256: AttachmentVectors.laterSha, artifact: AttachmentVectors.artifact)
        #expect(throws: ReviewStoreError.differentTarget) {
            _ = try store.prepare(key, target: .create(agent: "<head-agent-id>", subject: bare))
        }
        let elsewhere = ReviewSubject.artifact(AttachmentVectors.artifact, sha256: AttachmentVectors.laterSha,
                                               ask: AttachmentVectors.otherAsk)
        #expect(throws: ReviewStoreError.differentTarget) {
            _ = try store.prepare(key, target: .create(agent: "<head-agent-id>", subject: elsewhere))
        }
    }

    // MARK: Drafts and reviews per question

    /// One artifact opened from two questions keeps two sets of drafts, since
    /// each question's notes go into its own review.
    @Test func eachQuestionKeepsItsOwnDraftsOfOneAttachment() async throws {
        let client = ReviewTestClient([.data(AttachmentVectors.noReviews), .data(AttachmentVectors.noReviews)])
        let services = try services(client)
        let first = try model(client, ask: AttachmentVectors.ask, services: services)
        let again = try model(client, ask: AttachmentVectors.otherAsk, services: services)
        await first.open()
        await again.open()
        #expect(first.key.subject == .artifact(
            artifact: AttachmentVectors.artifact, sha256: AttachmentVectors.firstSha, ask: AttachmentVectors.ask))
        #expect(again.key.subject == .artifact(
            artifact: AttachmentVectors.artifact, sha256: AttachmentVectors.firstSha, ask: AttachmentVectors.otherAsk))
        try first.save(ReviewNoteDraft(clientNoteId: "a1", kind: .comment, text: "For the first question."))
        #expect(first.drafts.map(\.clientNoteId) == ["a1"])
        #expect(again.drafts.isEmpty)
        let store = try #require(services.drafts)
        #expect(store.entry(for: again.key).drafts.isEmpty)
        #expect(store.entry(for: first.key).drafts.count == 1)
    }

    /// Unsent notes follow an attachment to its next version, but only for the
    /// question they were written from.
    @Test func unsentNotesFollowAChangedAttachmentInTheirOwnQuestion() async throws {
        let client = ReviewTestClient(Array(repeating: .data(AttachmentVectors.noReviews), count: 4))
        let services = try services(client)
        let note = ReviewNoteDraft(clientNoteId: "a1", kind: .comment, text: "For the first question.")
        let otherNote = ReviewNoteDraft(clientNoteId: "a2", kind: .comment, text: "For the other question.")
        for (ask, draft) in [(AttachmentVectors.ask, note), (AttachmentVectors.otherAsk, otherNote)] {
            let before = try model(client, ask: ask, services: services)
            await before.open()
            try before.save(draft)
        }
        for (ask, draft) in [(AttachmentVectors.ask, note), (AttachmentVectors.otherAsk, otherNote)] {
            let after = try model(client, ask: ask, sha: AttachmentVectors.laterSha, services: services)
            await after.open()
            #expect(after.drafts == [draft])
        }
    }

    /// The first round on an attachment sends the body prefrontal's sample shows,
    /// after a check that asks for the artifact's reviews from its question
    /// exactly as prefrontal's list-by-artifact-ask sample does.
    @Test func theFirstRoundOnAnAttachmentSendsTheSamplesBody() async throws {
        let client = ReviewTestClient([
            .data(AttachmentVectors.noReviews),
            .data(try ReviewVectors.data("artifact-create.json", ["create", "reply"])),
        ])
        let model = try model(client)
        await model.open()
        for draft in try AttachmentVectors.notes("artifact-create.json", "create") { try model.save(draft) }
        await model.send()
        let calls = await client.calls
        try ReviewVectors.expectRequest(calls[0], file: "list-by-artifact-ask.json", path: [])
        let create = try #require(calls.last)
        #expect(create.method == FedOperation.reviewCreate.rawValue)
        let bodies = try AttachmentVectors.withoutSendIDs(create, file: "artifact-create.json", step: "create")
        #expect(bodies.sent == bodies.recorded)
        #expect(model.review?.id == "<artifact-review-1>")
        #expect(model.key.subject == .review("<artifact-review-1>"))
        #expect(model.drafts.isEmpty)
        #expect(model.sending == .idle)
    }

    /// Prefrontal's reply to the question's filtered list holds only that
    /// question's review, not the newer one from the other question the
    /// attachment is on; the reader follows it, and asked for it with the
    /// sample's own request.
    @Test func theQuestionsFilteredListFollowsCoresSampleReply() async throws {
        let client = ReviewTestClient([.data(try ReviewVectors.data("list-by-artifact-ask.json", ["reply"]))])
        let model = try model(client, sha: AttachmentVectors.laterSha)
        await model.open()
        let calls = await client.calls
        #expect(calls.count == 1)
        try ReviewVectors.expectRequest(calls[0], file: "list-by-artifact-ask.json", path: [])
        #expect(model.phase == .ready)
        #expect(model.reviewID == "<artifact-review-1>")
    }

    /// Opened again on a later version, the attachment's notes go into its
    /// question's review as a round, as prefrontal's sample shows.
    @Test func aLaterRoundOnAnAttachmentGoesOnItsQuestionsReview() async throws {
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("list-by-artifact.json", ["list", "reply"])),
            .data(try ReviewVectors.data("artifact-second-round.json", ["round", "reply"])),
        ])
        let model = try model(client, sha: AttachmentVectors.laterSha)
        await model.open()
        #expect(model.reviewID == "<artifact-review-1>")
        for draft in try AttachmentVectors.notes("artifact-second-round.json", "round") { try model.save(draft) }
        await model.send()
        let round = try #require(await client.calls.last)
        #expect(round.method == FedOperation.reviewRound.rawValue)
        let bodies = try AttachmentVectors.withoutSendIDs(round, file: "artifact-second-round.json", step: "round")
        #expect(bodies.sent == bodies.recorded)
        #expect(model.review?.notes.map(\.id) == ["n1", "n2"])
    }

    /// Prefrontal lists an artifact's reviews from every question it's on. The
    /// reader follows the one whose `subject.ask` is the question it was
    /// opened from, and a question with none starts its own.
    @Test(arguments: [
        (AttachmentVectors.ask, "<artifact-review-1>"),
        (AttachmentVectors.otherAsk, "<artifact-review-2>"),
        ("ask_never_reviewed", nil),
    ] as [(String, String?)])
    func openingFollowsTheReviewOfTheQuestionItOpenedFrom(_ ask: String, _ expected: String?) async throws {
        let client = ReviewTestClient([.data(try ReviewVectors.data("list-by-artifact.json", ["list", "reply"]))])
        let model = try model(client, ask: ask, sha: AttachmentVectors.laterSha)
        await model.open()
        #expect(model.phase == .ready)
        #expect(model.reviewID == expected)
        if expected == nil {
            #expect(model.key.subject == .artifact(
                artifact: AttachmentVectors.artifact, sha256: AttachmentVectors.laterSha, ask: ask))
        }
    }

    /// The question's review may be on a later page. The check reads on with
    /// the cursor exactly as prefrontal sent it, under the same filter.
    @Test func theCheckReadsOnThroughLaterPagesWithTheOpaqueCursor() async throws {
        let sample = try ReviewVectors.decode(ReviewListPage.self, "list-by-artifact.json", ["list", "reply"])
        let other = sample.reviews.filter { $0.subject.ask == AttachmentVectors.otherAsk }
        let own = sample.reviews.filter { $0.subject.ask == AttachmentVectors.ask }
        let client = ReviewTestClient([
            .data(try ArtifactRows.reviewPage(other, next: "opaque/next page=1")),
            .data(try ArtifactRows.reviewPage(own)),
        ])
        let model = try model(client, sha: AttachmentVectors.laterSha)
        await model.open()
        #expect(model.reviewID == "<artifact-review-1>")
        let calls = await client.calls
        #expect(calls.count == 2)
        #expect(try ReviewVectors.json(calls[1].params) == .object([
            "subject": .object([
                "kind": .string("artifact"), "artifact": .string(AttachmentVectors.artifact),
                "ask": .string(AttachmentVectors.ask),
            ]),
            "cursor": .string("opaque/next page=1"),
        ]))
    }

    // MARK: Refusals

    /// `ambiguous_attachment_ask` can't follow a request that names its
    /// question, but if it comes the reader says so plainly, by its code, and
    /// nothing sends the notes again.
    @Test func anAmbiguousQuestionRefusalSaysSoAndIsNotRetried() async throws {
        #expect(ReviewRefusal(code: "ambiguous_attachment_ask") == .ambiguousAttachmentAsk)
        let client = ReviewTestClient([
            .data(AttachmentVectors.noReviews),
            try AttachmentVectors.refusal("artifact-ambiguous-ask-refusal.json"),
        ])
        let services = try services(client)
        let model = try model(client, sha: AttachmentVectors.laterSha, services: services)
        await model.open()
        try model.save(ReviewNoteDraft(clientNoteId: "a1", kind: .comment, text: "Which one?"))
        await model.send()
        #expect(model.sending == .refused(
            "The computer couldn't tell which question these notes are about, so it saved nothing."))
        #expect(model.phase == .ready)
        let create = try #require(await client.calls.last)
        #expect(create.method == FedOperation.reviewCreate.rawValue)
        guard case let .object(params) = try ReviewVectors.json(create.params),
              case let .object(subject)? = params["subject"] else {
            Issue.record("the create named no subject"); return
        }
        #expect(subject["ask"] == .string(AttachmentVectors.ask))
        let outbox = try #require(services.outbox)
        await outbox.retryPending()
        #expect(await client.calls.count == 2, "a refused round was sent again")
    }

    /// An attachment prefrontal takes no notes on (`invalid_subject`, as for an
    /// image) gets none: notes go off at once and stay off when it opens
    /// again.
    @Test func aNonTextRefusalTurnsNotesOffForThatAttachment() async throws {
        let client = ReviewTestClient([
            .data(AttachmentVectors.noReviews),
            try AttachmentVectors.refusal("artifact-non-text-refusal.json"),
        ])
        let services = try services(client)
        let model = try model(client, services: services)
        await model.open()
        try model.save(ReviewNoteDraft(clientNoteId: "a1", kind: .comment, text: "On a picture."))
        await model.send()
        #expect(model.phase == .declined(ReviewReaderModel.declinedSentence))
        #expect(!model.canWrite)

        let again = ReviewTestClient([.data(AttachmentVectors.noReviews)])
        let reopened = try self.model(again, services: services)
        await reopened.open()
        #expect(reopened.phase == .declined(ReviewReaderModel.declinedSentence))
        #expect(!reopened.canWrite)
    }

    /// The same refusal to the check turns notes off before any is written.
    @Test func aNonTextRefusalToTheCheckTurnsNotesOff() async throws {
        let client = ReviewTestClient([try AttachmentVectors.refusal("artifact-non-text-refusal.json")])
        let model = try model(client)
        await model.open()
        #expect(model.phase == .declined(ReviewReaderModel.declinedSentence))
        #expect(!model.canWrite)
    }

    /// Only an attachment is turned off that way: a file's `invalid_subject`
    /// leaves its notes to edit.
    @Test func aFilesInvalidSubjectLeavesItsNotesOn() async throws {
        let client = ReviewTestClient([
            .data(AttachmentVectors.noReviews),
            try AttachmentVectors.refusal("artifact-non-text-refusal.json"),
        ])
        let model = try model(client, document: .file(path: ReviewVectors.path))
        await model.open()
        try model.save(ReviewNoteDraft(clientNoteId: "c1", kind: .comment, text: "x"))
        await model.send()
        #expect(model.phase == .ready)
        #expect(model.canWrite)
    }
}

/// Where an attachment's notes are offered: on the ask page, in the reader a
/// link or the Artifacts tab opens, and from a review-reply notification.
/// Each offers them only on a checksum a read confirmed.
@MainActor
struct ReviewAttachmentOpeningTests {
    private static func payload(sha256: String?, mime: String = "text/markdown",
                                title: String = "Design notes.md") -> AskAttachmentPayload {
        AskAttachmentPayload(
            requestID: AttachmentVectors.ask, index: nil, artifactID: AttachmentVectors.artifact, title: title,
            mime: mime, byteCount: AttachmentVectors.bytes.count,
            contentB64: AttachmentVectors.bytes.base64EncodedString(), nextOffset: AttachmentVectors.bytes.count,
            sha256: sha256)
    }

    private static func services() throws -> ReviewServices {
        ReviewServices(drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
                       reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
    }

    /// A stored markdown attachment with a confirmed checksum, from a page
    /// that knows who asked, takes notes under its question; anything less
    /// takes none.
    @Test func theAskPageOffersNotesOnlyWithAConfirmedChecksum() throws {
        let client = ReviewTestClient([])
        let services = try Self.services()
        func make(_ payload: AskAttachmentPayload, ref: AskAttachmentRef = .artifact(AttachmentVectors.artifact),
                  target: ReviewTarget? = AttachmentVectors.target) -> ReviewReaderModel? {
            ReviewReaderModel.forAttachment(payload, ref: ref, requestID: AttachmentVectors.ask, target: target,
                                            client: client, services: services)
        }
        let offered = try #require(make(Self.payload(sha256: AttachmentVectors.bytesSha)))
        #expect(offered.document == .attachment(artifact: AttachmentVectors.artifact, ask: AttachmentVectors.ask))
        #expect(offered.sha256 == AttachmentVectors.bytesSha)
        #expect(offered.file == AttachmentVectors.text)
        #expect(offered.target == AttachmentVectors.target)
        #expect(make(Self.payload(sha256: nil)) == nil, "notes were offered on a checksum no read confirmed")
        #expect(make(Self.payload(sha256: AttachmentVectors.bytesSha), ref: .inline(0)) == nil)
        #expect(make(Self.payload(sha256: AttachmentVectors.bytesSha), target: nil) == nil)
        #expect(make(Self.payload(sha256: AttachmentVectors.bytesSha, mime: "image/png", title: "shot.png")) == nil)
        #expect(make(Self.payload(sha256: AttachmentVectors.bytesSha, mime: "text/plain", title: "notes.txt")) == nil)
    }

    /// The ask page keeps the checksum its ranged read checked the bytes
    /// against, and none from the older paged read, which checks nothing.
    @Test func theAskPageKeepsOnlyTheChecksumItsReadConfirmed() async throws {
        let ranged = ReviewTestClient([.data(try AttachmentVectors.stat()), .data(AttachmentVectors.bytes)])
        let model = AskListViewModel(client: ranged)
        let ref = AskAttachmentRef.artifact(AttachmentVectors.artifact)
        await model.fetchAttachment(requestID: AttachmentVectors.ask, ref: ref)
        guard case let .loaded(payload) = model.attachmentFetchState(requestID: AttachmentVectors.ask, ref: ref) else {
            Issue.record("the ranged read did not load"); return
        }
        #expect(payload.sha256 == AttachmentVectors.bytesSha)

        let page = try JSONSerialization.data(withJSONObject: [
            "requestID": AttachmentVectors.ask, "artifactId": AttachmentVectors.artifact, "title": "Design notes.md",
            "mime": "text/markdown", "byteCount": AttachmentVectors.bytes.count,
            "contentB64": AttachmentVectors.bytes.base64EncodedString(), "nextOffset": AttachmentVectors.bytes.count,
        ])
        let paged = ReviewTestClient([.data(page)], rangesOffered: false)
        let older = AskListViewModel(client: paged)
        await older.fetchAttachment(requestID: AttachmentVectors.ask, ref: ref)
        guard case let .loaded(unchecked) = older.attachmentFetchState(requestID: AttachmentVectors.ask, ref: ref) else {
            Issue.record("the paged read did not load"); return
        }
        #expect(unchecked.data == AttachmentVectors.bytes)
        #expect(unchecked.sha256 == nil)
    }

    @Test func reopeningASealedAttachmentDoesNotFetchOrReparse() async throws {
        let client = ReviewTestClient([.data(try AttachmentVectors.stat()), .data(AttachmentVectors.bytes)])
        var parsed: [String] = []
        let cache = AskAttachmentCache { file in
            parsed.append(file)
            return MarkdownBlock.parseSourced(file, lineBreaks: .joined)
        }
        let model = AskListViewModel(clients: [client], attachmentCache: cache)
        let ask = AttachmentVectors.ask
        let ref = AskAttachmentRef.artifact(AttachmentVectors.artifact)
        let item = OpenAskAttachment(ref: ref, title: "Design notes.md", mime: "text/markdown", digest: "Markdown")

        func open() async throws -> ReviewReaderModel {
            let reader = AskAttachmentReaderState(model: model, requestID: ask, items: [item], opening: ref,
                                                  reviewTarget: AttachmentVectors.target)
            defer { reader.close() }
            await reader.fetch(0)
            let state = model.attachmentFetchState(requestID: ask, ref: ref)
            return try #require(reader.page(at: 0).review(for: state, target: reader.reviewTarget, cache: cache))
        }

        let first = try await open()
        let samePage = try await open()
        model.clearAttachmentFetches(requestID: ask)
        #expect(model.attachmentFetches[ask] == nil)
        let reopened = try await open()
        #expect(first !== samePage && samePage !== reopened, "the new reader needs its own review state")
        #expect(reopened.file == AttachmentVectors.text)
        #expect(reopened.sha256 == AttachmentVectors.bytesSha)
        #expect(parsed == [AttachmentVectors.text], "the same verified document was parsed again")
        #expect(await client.calls.map(\.method) == [FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue])
    }

    /// The reader a link or the Artifacts tab opens offers notes on an
    /// attachment opened from a question once its ranged read confirmed the
    /// checksum; read in unchecked pages, or opened from no question, it
    /// offers none.
    @Test func theReaderOffersNotesOnAQuestionsAttachmentWithAConfirmedChecksum() async throws {
        func reader(_ client: ReviewTestClient, ask: String?) async -> ChatDocumentReaderModel {
            let scope = ChatLinkScope(client: client, links: ChatLinks())
            scope.reviewTarget = AttachmentVectors.target
            let model = ChatDocumentReaderModel(document: .artifact(AttachmentVectors.summary(ask: ask)), scope: scope)
            await model.load()
            return model
        }
        let ranged = await reader(
            ReviewTestClient([.data(try AttachmentVectors.stat()), .data(AttachmentVectors.bytes)]),
            ask: AttachmentVectors.ask)
        #expect(ranged.reading == .markdown(AttachmentVectors.text))
        #expect(ranged.review?.document == .attachment(artifact: AttachmentVectors.artifact, ask: AttachmentVectors.ask))
        #expect(ranged.review?.sha256 == AttachmentVectors.bytesSha)

        let pageReply = try JSONSerialization.data(withJSONObject: [
            "contentB64": AttachmentVectors.bytes.base64EncodedString(), "offset": 0,
            "nextOffset": AttachmentVectors.bytes.count, "byteCount": AttachmentVectors.bytes.count,
        ])
        let paged = await reader(ReviewTestClient([.data(pageReply)], rangesOffered: false), ask: AttachmentVectors.ask)
        #expect(paged.reading == .markdown(AttachmentVectors.text))
        #expect(paged.review == nil, "notes were offered on a checksum no read confirmed")

        let unasked = await reader(
            ReviewTestClient([.data(try AttachmentVectors.stat()), .data(AttachmentVectors.bytes)]), ask: nil)
        #expect(unasked.reading == .markdown(AttachmentVectors.text))
        #expect(unasked.review == nil)
    }

    /// A review of a question's attachment on the Artifacts tab opens the
    /// attachment as that question's, once the computer describes it.
    @Test func aTappedAttachmentReviewOpensAsItsQuestionsAttachment() async throws {
        let client = ReviewTestClient([.data(try AttachmentVectors.summaryReply())])
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }
        #expect(await scope.confirmAndOpen(.attachment(id: AttachmentVectors.artifact, ask: AttachmentVectors.ask), from: nil))
        #expect(opened == [.artifact(AttachmentVectors.summary(ask: AttachmentVectors.ask))])
        #expect(await client.calls.map(\.method) == [FedOperation.artifactGet.rawValue])
    }

    /// A tapped review-reply notification for an attachment review opens the
    /// attachment as the question's it was reviewed from, with its agent, and
    /// the reader then takes notes on it.
    @Test func aReviewReplyNotificationOpensTheAttachmentWithItsNotes() async throws {
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("artifact-get.json", ["reply"])),
            .data(try AttachmentVectors.summaryReply()),
            .data(try AttachmentVectors.stat()),
            .data(AttachmentVectors.bytes),
        ])
        let opened = try await ReviewOpening.resolve(
            reviewID: "<artifact-review-1>", computerID: ReviewVectors.computer, client: client,
            agentName: { $0 == "<head-agent-id>" ? "Ada" : nil })
        #expect(opened.document == .artifact(AttachmentVectors.summary(ask: AttachmentVectors.ask)))
        #expect(opened.scope.reviewTarget == AttachmentVectors.target)
        let reader = ChatDocumentReaderModel(document: opened.document, scope: opened.scope)
        await reader.load()
        #expect(reader.review?.document == .attachment(artifact: AttachmentVectors.artifact, ask: AttachmentVectors.ask))
        #expect(reader.review?.target == AttachmentVectors.target)
        #expect(await client.calls.map(\.method) == [
            FedOperation.reviewGet.rawValue, FedOperation.artifactGet.rawValue,
            FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue,
        ])
    }

    /// An attachment the computer describes as something other than stored
    /// bytes doesn't open, and the reader is told so.
    @Test func aNotificationForAGoneAttachmentSaysSo() async throws {
        let client = ReviewTestClient([
            .data(try ReviewVectors.data("artifact-get.json", ["reply"])),
            .data(try AttachmentVectors.summaryReply(kind: "link")),
        ])
        await #expect(throws: ReviewOpening.Problem.attachmentGone) {
            _ = try await ReviewOpening.resolve(
                reviewID: "<artifact-review-1>", computerID: ReviewVectors.computer, client: client, agentName: { _ in nil })
        }
        #expect(ReviewOpening.sentence(for: ReviewOpening.Problem.attachmentGone)
                == "The attachment that review is on isn't there anymore.")
    }

    /// The ask page names the agent that asked, as prefrontal picks it: a worker's
    /// lead agent, or the agent whose session asked. It names none when it
    /// can't tell, and the attachment then takes no notes.
    @Test func theAskPageNamesTheAgentThatAsked() throws {
        func ask(_ fields: [String: Any]) throws -> AskRequest {
            var object: [String: Any] = ["requestID": AttachmentVectors.ask, "question": "Ready?", "askedAt": 0]
            object.merge(fields) { _, new in new }
            return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent-ada", name: "Ada", harness: "opencode", session: "ses_ada", creature: nil),
            .init(agentID: "agent-lead", name: "Lead", harness: "opencode", session: "ses_lead", creature: nil),
        ])
        #expect(ReviewTarget.asker(of: try ask(["askerSessionID": "ses_ada"]), in: directory)
                == ReviewTarget(agentID: "agent-ada", agentName: "Ada"))
        #expect(ReviewTarget.asker(of: try ask(["askerSessionID": "ses_worker", "headAgentId": "agent-lead"]), in: directory)
                == ReviewTarget(agentID: "agent-lead", agentName: "Lead"))
        #expect(ReviewTarget.asker(of: try ask(["askerSessionID": "ses_unknown"]), in: directory) == nil)
    }

    /// The ask page hands the reader the agent that asked, and the reader
    /// shows the notes it makes.
    @Test func theAskPageWiresNotesIntoItsReader() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        #expect(try source("Alfonso/Asks/AskDetailView.swift")
            .contains("reviewTarget: ReviewTarget.asker(of: record, in: .shared),"))
        let reader = try source("Alfonso/Asks/AttachmentPager.swift")
        #expect(reader.contains("let review = reader.reviewTarget.flatMap"))
        #expect(reader.contains("owned.review(for: state, target: target, cache: reader.model.attachmentCache)"))
        #expect(reader.contains("review = ReviewReaderModel.forAttachment("))
    }
}
