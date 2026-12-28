import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The artifact arm of `ask.attachment_content` serves at most one page per
/// call and names where the next begins. The detail must read every page and
/// show the whole document, or show nothing and stay retryable; a page shown
/// as the document is an audit whose second half the reader never sees.
@Suite @MainActor struct AskAttachmentPagingTests {

    @Test func everyPageIsReadAndTheWholeDocumentIsHeld() async throws {
        let document = Data((0..<70_000).map { UInt8($0 % 251) })
        let client = PagedArtifactClient(document: document, pageSize: 32_768)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_pages", ref: .artifact("art_pages"))

        guard case let .loaded(payload) = model.attachmentFetchState(
            requestID: "ask_pages", ref: .artifact("art_pages"))
        else {
            Issue.record("the paged fetch did not load")
            return
        }
        #expect(payload.data == document, "the assembled bytes are not the document")
        #expect(payload.isPartial == false)
        #expect(client.offsets.sorted() == [0, 32_768, 65_536], "a page was skipped or read twice")
        #expect(client.offsets.first == 0, "the first page, which gives the size, wasn't read first")
    }

    /// A picture of a few megabytes, about 90 pages, loads whole. The phone
    /// used to stop after 64 pages, so a 2.8 MB screenshot never opened.
    @Test func aLargeAttachmentIsReadWholeSeveralPagesAtOnce() async throws {
        let document = Data((0..<2_900_000).map { UInt8($0 % 241) })
        let client = PagedArtifactClient(document: document, pageSize: 32_768, delay: .milliseconds(2))
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_big", ref: .artifact("art_big"))

        guard case let .loaded(payload) = model.attachmentFetchState(
            requestID: "ask_big", ref: .artifact("art_big"))
        else {
            Issue.record("the large attachment did not load")
            return
        }
        #expect(payload.data == document)
        #expect(client.offsets.count == (document.count + 32_767) / 32_768, "a page was read more than once")
        #expect(client.mostInFlight > 1, "the pages were read one after another")
        #expect(client.mostInFlight <= AskListViewModel.concurrentAttachmentPages,
                "more reads were out at once than allowed")
    }

    /// A page shorter than the first leaves a gap before the next page read;
    /// the phone reads on from the gap instead of joining the pages wrongly.
    @Test func aShortPageLeavesAGapThatIsReadOn() async throws {
        let document = Data((0..<200_000).map { UInt8($0 % 239) })
        let client = PagedArtifactClient(document: document, pageSize: 32_768, shortPageAt: 65_536)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_gap", ref: .artifact("art_gap"))

        guard case let .loaded(payload) = model.attachmentFetchState(
            requestID: "ask_gap", ref: .artifact("art_gap"))
        else {
            Issue.record("a document with a short page did not load")
            return
        }
        #expect(payload.data == document, "the pages around the gap were joined wrongly")
    }

    /// An attachment over the phone's ceiling is refused after its first page,
    /// with no retry offered, rather than read into memory.
    @Test func anAttachmentTooLargeForThePhoneIsRefused() async throws {
        let document = Data(count: 40_000)
        let client = PagedArtifactClient(
            document: document, pageSize: 32_768, declaredSize: AskListViewModel.maximumAttachmentBytes + 1)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_huge", ref: .artifact("art_huge"))

        let state = try #require(model.attachmentFetchState(requestID: "ask_huge", ref: .artifact("art_huge")))
        guard case .refused = state else {
            Issue.record("an attachment over the ceiling wasn't refused: \(state)")
            return
        }
        #expect(client.offsets == [0], "pages past the first were read for a refused attachment")
    }

    /// A multi-page attachment that declares no size can't be known whole, so
    /// it fails and stays retryable rather than showing what arrived.
    @Test func aPagedAttachmentWithoutASizeFailsClosed() async throws {
        let document = Data((0..<70_000).map { UInt8($0 % 5) })
        // `.some(nil)`: the replies leave the size out. A bare nil would mean
        // "declare the document's own size", the client's default.
        let client = PagedArtifactClient(document: document, pageSize: 32_768, declaredSize: .some(nil))
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_nosize", ref: .artifact("art_nosize"))

        let state = try #require(model.attachmentFetchState(requestID: "ask_nosize", ref: .artifact("art_nosize")))
        #expect(state.isRetryable)
    }

    @Test func aSinglePageDocumentIsOneCall() async throws {
        let document = Data("short".utf8)
        let client = PagedArtifactClient(document: document, pageSize: 32_768)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_short", ref: .artifact("art_short"))

        guard case let .loaded(payload) = model.attachmentFetchState(
            requestID: "ask_short", ref: .artifact("art_short"))
        else {
            Issue.record("the single-page fetch did not load")
            return
        }
        #expect(payload.data == document)
        #expect(client.offsets == [0])
    }

    /// A page that does not advance the cursor would loop forever if trusted,
    /// and a page that fails leaves the document incomplete. Both end as a
    /// retryable failure, never as a loaded partial.
    @Test func aPageThatMakesNoProgressFailsClosed() async throws {
        let document = Data((0..<40_000).map { UInt8($0 % 13) })
        let client = PagedArtifactClient(document: document, pageSize: 32_768, stallAfterFirstPage: true)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_stall", ref: .artifact("art_stall"))

        let state = try #require(model.attachmentFetchState(
            requestID: "ask_stall", ref: .artifact("art_stall")))
        #expect(state.isRetryable, "a stalled page read must stay retryable")
        if case .loaded = state {
            Issue.record("a partial document was presented as loaded")
        }
    }

    @Test func aFailingLaterPageFailsTheWholeFetch() async throws {
        let document = Data((0..<40_000).map { UInt8($0 % 7) })
        let client = PagedArtifactClient(document: document, pageSize: 32_768, failPage: 2)
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_fail", ref: .artifact("art_fail"))

        let state = try #require(model.attachmentFetchState(
            requestID: "ask_fail", ref: .artifact("art_fail")))
        if case .loaded = state {
            Issue.record("the first page was presented as the document after the second failed")
        }
        #expect(state.isRetryable)
    }

    /// A read the daemon refuses for good (here a link artifact, which has no
    /// bytes) ends refused: no retry is offered, and another tap does not ask
    /// the computer again.
    @Test func aPermanentlyRefusedReadOffersNoRetry() async throws {
        let client = PagedArtifactClient(
            document: Data(), pageSize: 32_768, refusalCode: "artifact_not_byte_backed")
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_link", ref: .artifact("art_link"))
        let state = try #require(model.attachmentFetchState(
            requestID: "ask_link", ref: .artifact("art_link")))
        guard case .refused = state else {
            Issue.record("a link artifact's refusal was offered as retryable: \(state)")
            return
        }
        #expect(!state.isRetryable)

        await model.fetchAttachment(requestID: "ask_link", ref: .artifact("art_link"))
        #expect(client.offsets.count == 1, "a refused read was asked again")
    }

    /// An artifact still being written is readable once sealed, so its refusal
    /// stays retryable.
    @Test func anIncompleteArtifactStaysRetryable() async throws {
        let client = PagedArtifactClient(
            document: Data(), pageSize: 32_768, refusalCode: "artifact_incomplete")
        let model = AskListViewModel(client: client)

        await model.fetchAttachment(requestID: "ask_open", ref: .artifact("art_open"))
        let state = try #require(model.attachmentFetchState(
            requestID: "ask_open", ref: .artifact("art_open")))
        #expect(state.isRetryable)
    }

    /// Which drawing an attachment gets is decided by type first and filename
    /// second, since producers fall back to `text/plain` for anything textual.
    @Test func evidenceKindsAreClassifiedForTheirReaders() {
        #expect(AskDetailView.isMarkdown(mime: "text/markdown", title: "audit"))
        #expect(AskDetailView.isMarkdown(mime: "text/plain", title: "audit-0.8.0.md"))
        #expect(AskDetailView.isMarkdown(mime: "text/plain", title: "notes.txt") == false)
        #expect(AskDetailView.isMarkdown(mime: "application/json", title: "x.md") == false,
            "a non-text type is not markdown whatever it is called")
        #expect(AskDetailView.isColumnar(mime: "text/x-diff", title: "change"))
        #expect(AskDetailView.isColumnar(mime: "application/json", title: "reply"))
        #expect(AskDetailView.isColumnar(mime: "text/plain", title: "gate.log"))
        #expect(AskDetailView.isColumnar(mime: "text/plain", title: "notes.txt") == false,
            "plain prose wraps; it is not columnar")
        #expect(AskDetailView.isColumnar(mime: "text/markdown", title: "audit.md") == false)
    }

    @Test func partialityIsJudgedAgainstTheDeclaredSize() {
        let complete = AskAttachmentPayload(
            requestID: "a", index: nil, artifactID: "art", title: "t", mime: "text/plain",
            byteCount: 10, contentB64: "", nextOffset: 10)
        let partial = AskAttachmentPayload(
            requestID: "a", index: nil, artifactID: "art", title: "t", mime: "text/plain",
            byteCount: 10, contentB64: "", nextOffset: 4)
        let inline = AskAttachmentPayload(
            requestID: "a", index: 0, artifactID: nil, title: "t", mime: "text/plain",
            byteCount: 10, contentB64: "", nextOffset: nil)
        #expect(complete.isPartial == false, "a cursor at the declared size is the whole document")
        #expect(partial.isPartial, "a cursor short of the declared size is not")
        #expect(inline.isPartial == false, "the inline arm has no pages")
    }
}

/// Serves one artifact in fixed-size pages by offset, the way the daemon's
/// ranged read does, and records the offsets it was asked for and how many
/// reads were out at once. Reads can arrive concurrently, so its records are
/// kept under a lock.
private final class PagedArtifactClient: ManagementClient, @unchecked Sendable {
    private let document: Data
    private let pageSize: Int
    private let stallAfterFirstPage: Bool
    private let failPage: Int?
    private let refusalCode: String?
    /// The size each reply declares; nil leaves `byteCount` out.
    private let declaredSize: Int?
    /// A page start whose reply carries fewer bytes than a full page.
    private let shortPageAt: Int?
    private let delay: Duration?
    private let lock = NSLock()
    private var recorded: [Int] = []
    private var inFlight = 0
    private var peak = 0

    var offsets: [Int] { lock.withLock { recorded } }
    var mostInFlight: Int { lock.withLock { peak } }

    init(
        document: Data, pageSize: Int, stallAfterFirstPage: Bool = false, failPage: Int? = nil,
        refusalCode: String? = nil, declaredSize: Int?? = .none, shortPageAt: Int? = nil,
        delay: Duration? = nil
    ) {
        self.document = document
        self.pageSize = pageSize
        self.stallAfterFirstPage = stallAfterFirstPage
        self.failPage = failPage
        self.refusalCode = refusalCode
        self.declaredSize = declaredSize ?? document.count
        self.shortPageAt = shortPageAt
        self.delay = delay
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case "ask.attachment_content":
            let offset = (params["offset"] as? Int) ?? 0
            let count = lock.withLock {
                recorded.append(offset)
                inFlight += 1
                peak = max(peak, inFlight)
                return recorded.count
            }
            defer { lock.withLock { inFlight -= 1 } }
            if let delay { try? await Task.sleep(for: delay) }
            if let failPage, count == failPage {
                throw ManagementCallError(message: "page \(failPage) failed")
            }
            // Refused the way the daemon refuses, by code and without a
            // terminal flag, so only the code can say whether to retry.
            if let refusalCode {
                throw ManagementCallError(
                    message: "ask.attachment_content: \(refusalCode): refused", code: refusalCode)
            }
            let length = offset == shortPageAt ? pageSize / 2 : pageSize
            // A read past the end serves no bytes, as the daemon does, rather
            // than crashing the test host.
            let start = min(offset, document.count)
            let end = min(document.count, start + length)
            let page = document[start..<end]
            // A stalled daemon serves bytes but never moves its cursor.
            let nextOffset = stallAfterFirstPage && count > 1 ? offset : end
            var reply: [String: Any] = [
                "requestID": params["requestID"] as? String ?? "",
                "artifactId": params["artifactID"] as? String ?? "",
                "title": "audit.md",
                "mime": "text/markdown",
                "offset": offset,
                "nextOffset": nextOffset,
                "contentB64": page.base64EncodedString(),
            ]
            if let declaredSize { reply["byteCount"] = declaredSize }
            return try JSONSerialization.data(withJSONObject: reply)
        case "ask.list_pending_for_user":
            return try JSONSerialization.data(withJSONObject: ["asks": []])
        default:
            throw ManagementCallError(message: "unexpected method \(method)")
        }
    }

    // These cases exercise the paged protocol on a computer without range reads.
    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.artifactReadRange.rawValue
    }
}
