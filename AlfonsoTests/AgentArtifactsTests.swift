import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Fixtures for the Artifacts tab's rules, in the shapes prefrontal serves.
enum ArtifactRows {
    static let computer = "computer-a"

    static func review(
        _ id: String, kind: ReviewSubject.Kind = .file, path: String? = "/work/plan.md", artifact: String? = nil,
        subjectAsk: String? = nil, askId: String? = nil, title: String? = nil, notes: Int = 1, open: Int = 1,
        updated: Int64 = 1_000, lastReply: Int64? = nil
    ) -> ReviewSummary {
        var subject = ReviewSubject(kind: kind)
        switch kind {
        case .file: subject.path = path
        case .diff: subject.repository = "/work/repo"; subject.base = "a"; subject.head = "b"
        case .artifact: subject.artifact = artifact; subject.ask = subjectAsk
        }
        return ReviewSummary(
            id: id, agentId: "agent-a", askId: askId, subject: subject, createdAtMs: .milliseconds(updated),
            updatedAtMs: .milliseconds(updated), rounds: 1, notes: notes, openNotes: open, title: title,
            agentReplies: lastReply == nil ? 0 : 1, lastAgentReplyAtMs: lastReply.map { .milliseconds($0) })
    }

    static func item(
        _ id: String, kind: String = "file", mime: String = "image/png", title: String = "shot.png",
        bytes: Int? = 412_000, created: Int64 = 1_000, url: String? = nil
    ) -> AgentArtifactItem {
        AgentArtifactItem(artifactId: id, title: title, kind: kind, mime: mime, byteCount: bytes,
                          createdAt: created, url: url)
    }

    /// A `review.list` reply body.
    static func reviewPage(_ reviews: [ReviewSummary], next: String? = nil) throws -> Data {
        struct Page: Encodable {
            let reviews: [ReviewSummary]
            let nextCursor: String?
        }
        return try JSONEncoder().encode(Page(reviews: reviews, nextCursor: next))
    }

    /// An `artifact.list_for_user` reply body, with its keys camelized as the live
    /// client hands it over.
    static func artifactPage(_ items: [AgentArtifactItem], next: String? = nil) throws -> Data {
        var object: [String: Any] = ["items": items.map { item -> [String: Any] in
            var row: [String: Any] = ["artifactId": item.artifactId, "sealed": true]
            row["title"] = item.title
            row["kind"] = item.kind
            row["mime"] = item.mime
            row["byteCount"] = item.byteCount
            row["createdAt"] = item.createdAt
            row["url"] = item.url
            return row
        }]
        object["nextCursor"] = next
        return try JSONSerialization.data(withJSONObject: object)
    }

    static func defaults() -> UserDefaults {
        let suite = "artifact-rows-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}

/// How the tab's rows are built from the two lists.
@MainActor
struct AgentArtifactMergeTests {
    private func rows(
        _ reviews: [ReviewSummary], _ artifacts: [AgentArtifactItem] = [], pending: Set<String> = [],
        opened: [String: Int64] = [:]
    ) -> [AgentArtifact] {
        AgentArtifactMerge.rows(reviews: reviews, artifacts: artifacts, pendingAskIDs: pending,
                                lastOpenedAtMs: { opened[$0] })
    }

    /// An attachment under review shows as its reviews, not again as an
    /// artifact, each opening the attachment with the question it came
    /// from. The reviews are prefrontal's pinned `list-by-artifact` sample: one
    /// artifact reviewed from two different questions, each row naming its
    /// question in `subject.ask`.
    @Test func anArtifactUnderReviewShowsOnceAsItsReview() throws {
        let page = try ReviewVectors.decode(ReviewListPage.self, "list-by-artifact.json", ["list", "reply"])
        let built = rows(page.reviews, [
            ArtifactRows.item("<artifact-1>", mime: "text/markdown", title: "Design notes.md"),
            ArtifactRows.item("art_2", title: "other.png"),
        ])
        #expect(Set(built.map(\.id)) == ["review:<artifact-review-1>", "review:<artifact-review-2>", "artifact:art_2"])
        let first = try #require(built.first { $0.reviewID == "<artifact-review-1>" })
        let again = try #require(built.first { $0.reviewID == "<artifact-review-2>" })
        #expect(first.opening == .artifact(id: "<artifact-1>", askID: "ask_attachment_design"))
        #expect(again.opening == .artifact(id: "<artifact-1>", askID: "ask_attachment_design_again"))
        #expect(first.kind == .markdown, "an artifact review takes the listed artifact's type")
        #expect(first.title == "Design notes.md")
        #expect(first.detail == "2 open notes")
        #expect(again.detail == "No notes")
        #expect(AgentPageTab.target(of: first) == .attachment(id: "<artifact-1>", ask: "ask_attachment_design"))
    }

    /// An artifact subject that names no artifact opens nothing and hides
    /// no artifact.
    @Test func anArtifactSubjectWithoutItsIDOpensNothingAndMergesNothing() {
        let built = rows([ArtifactRows.review("rv_x", kind: .artifact, artifact: nil, title: "shot.png")],
                         [ArtifactRows.item("art_1")])
        #expect(Set(built.map(\.id)) == ["review:rv_x", "artifact:art_1"])
        #expect(built.first { $0.id == "review:rv_x" }?.opening == nil)
    }

    @Test func newRepliesComeFirstThenNewestActivity() {
        // Each reply here is later than its review's last open, and the
        // quiet reviews have none, so which rows are new doesn't depend on
        // the never-opened rule tested on its own below.
        let built = rows([
            ArtifactRows.review("old-reply", updated: 100, lastReply: 150),
            ArtifactRows.review("quiet-new", updated: 900),
            ArtifactRows.review("new-reply", updated: 300, lastReply: 400),
            ArtifactRows.review("quiet-old", updated: 100),
        ], [ArtifactRows.item("art_mid", created: 500)], opened: ["old-reply": 120, "new-reply": 50])
        #expect(built.map(\.id) == [
            "review:new-reply", "review:old-reply", "review:quiet-new", "artifact:art_mid", "review:quiet-old",
        ])
    }

    /// A review's activity is the later of its last change and the agent's
    /// last reply.
    @Test func activityIsTheLaterOfUpdateAndReply() {
        let replied = AgentArtifactMerge.row(for: ArtifactRows.review("r", updated: 100, lastReply: 700),
                                             artifact: nil, lastOpenedAtMs: 9_999)
        #expect(replied.activity == Date(timeIntervalSince1970: 0.7))
        let changed = AgentArtifactMerge.row(for: ArtifactRows.review("r", updated: 900, lastReply: 700),
                                             artifact: nil, lastOpenedAtMs: 9_999)
        #expect(changed.activity == Date(timeIntervalSince1970: 0.9))
    }

    @Test func aReplyIsNewWhenTheReviewWasNeverOpenedHere() {
        let replied = AgentArtifactMerge.row(for: ArtifactRows.review("r", lastReply: 500),
                                             artifact: nil, lastOpenedAtMs: nil)
        #expect(replied.hasNewReply)
        let silent = AgentArtifactMerge.row(for: ArtifactRows.review("r"), artifact: nil, lastOpenedAtMs: nil)
        #expect(!silent.hasNewReply, "a review the agent never replied in has no new reply")
    }

    @Test func aReplyIsNewOnlyWhenLaterThanTheLastOpen() {
        let before = AgentArtifactMerge.row(for: ArtifactRows.review("r", lastReply: 500),
                                            artifact: nil, lastOpenedAtMs: 400)
        #expect(before.hasNewReply)
        let after = AgentArtifactMerge.row(for: ArtifactRows.review("r", lastReply: 500),
                                           artifact: nil, lastOpenedAtMs: 600)
        #expect(!after.hasNewReply)
        let same = AgentArtifactMerge.row(for: ArtifactRows.review("r", lastReply: 500),
                                          artifact: nil, lastOpenedAtMs: 500)
        #expect(!same.hasNewReply)
    }

    @Test func reviewDetailLinesCountOpenNotes() {
        #expect(AgentArtifactMerge.notesLine(notes: 5, open: 3) == "3 open notes")
        #expect(AgentArtifactMerge.notesLine(notes: 4, open: 1) == "1 open note")
        #expect(AgentArtifactMerge.notesLine(notes: 0, open: 0) == "No notes")
    }

    /// A review with no open note is closed.
    @Test func aClosedReviewReadsDone() {
        let closed = AgentArtifactMerge.row(for: ArtifactRows.review("r", notes: 2, open: 0),
                                            artifact: nil, lastOpenedAtMs: nil)
        #expect(closed.detail == "Done · 2 notes")
        #expect(AgentArtifactMerge.notesLine(notes: 1, open: 0) == "Done · 1 note")
    }

    @Test func anArtifactDetailNamesItsTypeAndSize() {
        #expect(AgentArtifactMerge.row(for: ArtifactRows.item("a")).detail == "PNG · 412 KB")
        #expect(AgentArtifactMerge.row(for: ArtifactRows.item(
            "b", mime: "application/pdf", title: "spec.pdf", bytes: 3_400_000)).detail == "PDF · 3.4 MB")
        #expect(AgentArtifactMerge.row(for: ArtifactRows.item(
            "c", mime: "text/markdown", title: "notes.md", bytes: 512)).detail == "Markdown · 512 bytes")
        #expect(AgentArtifactMerge.row(for: ArtifactRows.item("d", bytes: nil)).detail == "PNG")
        #expect(AgentArtifactMerge.byteSize(999_600) == "1 MB")
    }

    @Test func aLinkArtifactShowsItsHost() {
        let link = AgentArtifactMerge.row(for: ArtifactRows.item(
            "l", kind: "link", mime: "text/html", title: "Docs", bytes: nil, url: "https://docs.example.org/a/b"))
        #expect(link.kind == .link)
        #expect(link.detail == "docs.example.org")
        #expect(link.opening == .artifact(id: "l", askID: nil))
    }

    @Test func fileKindsFollowTheExtension() {
        #expect(AgentArtifactKind.ofFile(named: "/a/Plan.MD") == .markdown)
        #expect(AgentArtifactKind.ofFile(named: "log.txt") == .text)
        #expect(AgentArtifactKind.ofFile(named: "shot.jpeg") == .image)
        #expect(AgentArtifactKind.ofFile(named: "spec.pdf") == .pdf)
        #expect(AgentArtifactKind.ofFile(named: "demo.mov") == .video)
        #expect(AgentArtifactKind.ofFile(named: "fix.patch") == .codeChange)
        #expect(AgentArtifactKind.ofFile(named: "archive.zip") == .other)
        #expect(AgentArtifactKind.ofFile(named: "Makefile") == .other)
    }

    @Test func artifactKindsFollowKindAndMime() {
        #expect(AgentArtifactKind.ofArtifact(kind: "link", mime: "image/png", title: nil) == .link)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "image/png", title: nil) == .image)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "application/pdf", title: nil) == .pdf)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "video/mp4", title: nil) == .video)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "text/markdown; charset=utf-8", title: nil) == .markdown)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "text/plain", title: "notes.md") == .markdown)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "text/plain", title: "notes.txt") == .text)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "application/octet-stream", title: "a.pdf") == .pdf)
        #expect(AgentArtifactKind.ofArtifact(kind: "file", mime: "application/zip", title: "a.zip") == .other)
    }

    /// A review request still waiting shows above the tabs, not as a row,
    /// until its ask is answered. An attachment's review is listed even while
    /// the ask the attachment came with waits: that ask isn't a review
    /// request.
    @Test func aPendingReviewRequestIsHiddenUntilAnswered() {
        let request = ArtifactRows.review("rv_req", askId: "ask_req")
        let attachment = ArtifactRows.review("rv_att", kind: .artifact, artifact: "art_1", subjectAsk: "ask_att")
        let waiting = rows([request, attachment], pending: ["ask_req", "ask_att"])
        #expect(waiting.map(\.id) == ["review:rv_att"])
        let answered = rows([request, attachment], pending: ["ask_att"])
        #expect(Set(answered.map(\.id)) == ["review:rv_req", "review:rv_att"])
    }
}

/// How the tab reads: both lists, page by page, only while asked to, never
/// mixing computers or letting a slow reply win.
@MainActor
struct AgentArtifactsModelTests: TwentyYieldTestScheduling {

    private func until(_ condition: () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func model(_ computer: ArtifactsComputer, viewed: ReviewViewedStore? = nil) -> AgentArtifactsModel {
        AgentArtifactsModel(agentID: "agent-a", client: computer,
                            viewed: viewed ?? ReviewViewedStore(defaults: ArtifactRows.defaults()))
    }

    @Test func aRefreshReadsTheFirstPageOfBothLists() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r1")], next: "rc1"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a1")]))
        let model = model(computer)
        await model.refresh()
        #expect(model.phase == .read)
        #expect(model.rows.map(\.id).sorted() == ["artifact:a1", "review:r1"])
        #expect(model.count == AgentArtifactsCount(rows: 2, hasMore: true))
        #expect(model.count.label == "2+")
        let calls = await computer.calls
        let reviewCall = try #require(calls.first { $0.method == FedOperation.reviewList.rawValue })
        #expect(NSDictionary(dictionary: reviewCall.params) == ["agent": "agent-a", "limit": 50] as NSDictionary,
                "the tab lists every review, open or closed, so it sends no open filter")
        let artifactCall = try #require(calls.first { $0.method == FedOperation.artifactListForUser.rawValue })
        #expect(NSDictionary(dictionary: artifactCall.params) == ["agentId": "agent-a", "limit": 50] as NSDictionary)
    }

    @Test func sectionsSplitNewRepliesFromRecent() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([
            ArtifactRows.review("quiet", updated: 900), ArtifactRows.review("replied", updated: 100, lastReply: 200),
        ]))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a1", created: 500)]))
        let model = model(computer)
        await model.refresh()
        #expect(model.newReplies.map(\.id) == ["review:replied"])
        #expect(model.recent.map(\.id) == ["review:quiet", "artifact:a1"])
    }

    /// Opening a review in the reader settles its new reply: the next read
    /// of the tab shows it as seen.
    @Test func openingAReviewSettlesItsNewReply() async throws {
        let computer = ArtifactsComputer()
        let page = try ArtifactRows.reviewPage([ArtifactRows.review("replied", lastReply: 2_000)])
        await computer.queue(review: page)
        await computer.queue(review: page)
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        let viewed = ReviewViewedStore(defaults: ArtifactRows.defaults())
        let model = model(computer, viewed: viewed)
        await model.refresh()
        #expect(model.newReplies.map(\.id) == ["review:replied"])
        viewed.markOpened(computer: ArtifactRows.computer, review: "replied", atMs: 3_000)
        viewed.markOpened(computer: "another-computer", review: "replied", atMs: 1_000)
        await model.refresh()
        #expect(model.newReplies.isEmpty)
    }

    @Test func loadOlderReadsTheNextPageOfListsWithMore() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r2", updated: 200)], next: "rc1"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a1")]))
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r1", updated: 100)]))
        let model = model(computer)
        await model.refresh()
        #expect(model.hasMore)
        await model.loadOlder()
        #expect(model.reviews.map(\.id) == ["r2", "r1"])
        #expect(model.reviewsCursor == nil)
        #expect(!model.hasMore, "the last page left a list with more")
        #expect(model.count.label == "3")
        let calls = await computer.calls
        #expect(calls.count == 3, "a list without more pages was read again")
        let continuation = try #require(calls.last)
        #expect(continuation.method == FedOperation.reviewList.rawValue)
        #expect(NSDictionary(dictionary: continuation.params) ==
                ["agent": "agent-a", "limit": 50, "cursor": "rc1"] as NSDictionary)

        // Nothing older: no call.
        await model.loadOlder()
        #expect(await computer.calls.count == 3)
    }

    /// A refresh after older pages were loaded keeps them below the newest
    /// page, and keeps the cursor that points past them.
    @Test func aRefreshKeepsTheOlderPagesLoaded() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r2")], next: "rc1"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r1")], next: "rc2"))
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r3"), ArtifactRows.review("r2")], next: "rc-new"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        let model = model(computer)
        await model.refresh()
        await model.loadOlder()
        await model.refresh()
        #expect(model.reviews.map(\.id) == ["r3", "r2", "r1"])
        #expect(model.reviewsCursor == "rc2")
    }

    /// A cursor the computer refuses starts that list over from its first
    /// page, in place of every page held.
    @Test func aRefusedCursorStartsOverFromTheFirstPage() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r2")], next: "rc1"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a2")], next: "ac1"))
        await computer.queue(reviewFailure: ManagementCallError(message: "review.list: invalid_cursor", code: "invalid_cursor"))
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r3"), ArtifactRows.review("r2")], next: "rc-fresh"))
        await computer.queue(artifactFailure: ManagementCallError(message: "artifact.list_for_user: bad cursor", code: "invalid_cursor"))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a3")], next: "ac-fresh"))
        let model = model(computer)
        await model.refresh()
        await model.loadOlder()
        #expect(model.reviews.map(\.id) == ["r3", "r2"])
        #expect(model.reviewsCursor == "rc-fresh")
        #expect(model.artifacts.map(\.id) == ["a3"])
        #expect(model.artifactsCursor == "ac-fresh")
        #expect(!model.lastReadFailed)
        let calls = await computer.calls
        let restarts = calls.suffix(4).filter { $0.params["cursor"] == nil }
        #expect(restarts.count == 2, "a refused cursor didn't start over from the first page")
    }

    /// A reply to an earlier request that arrives after a later one's is
    /// dropped.
    @Test func aLateReplyNeverReplacesANewerOne() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("stale")]))
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("fresh")]))
        await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        let model = model(computer)
        await computer.holdNextReview()
        let slow = Task { await model.refresh() }
        await until { await computer.heldCount == 1 }
        await model.refresh()
        #expect(model.reviews.map(\.id) == ["fresh"])
        await computer.release()
        await slow.value
        #expect(model.reviews.map(\.id) == ["fresh"], "a late reply replaced a newer one")
    }

    @Test func aFailedRefreshKeepsTheRows() async throws {
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r1")]))
        await computer.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("a1")]))
        await computer.queue(reviewFailure: URLError(.networkConnectionLost))
        await computer.queue(artifactFailure: ManagementCallError(message: "busy", code: "store_busy",
            moduleSource: FedManagementClient.moduleSource(for: FedOperation.artifactListForUser.rawValue)))
        let model = model(computer)
        await model.refresh()
        let held = model.rows
        await model.refresh()
        #expect(model.rows == held)
        #expect(model.phase == .read)
        #expect(model.lastReadFailed)
        #expect(model.lastReadErrorCode == "store_busy")
    }

    @Test func aComputerWithoutEitherListIsUnsupported() async throws {
        for missing in [FedOperation.reviewList.rawValue, FedOperation.artifactListForUser.rawValue] {
            let computer = ArtifactsComputer()
            await computer.withhold(missing)
            let model = model(computer)
            await model.refresh()
            #expect(model.phase == .unsupported, "\(missing) missing")
            #expect(await computer.calls.isEmpty, "a list the computer doesn't offer was called")
        }
    }

    @Test func aRefusalByCodeMakesTheTabUnsupported() async throws {
        let refusals: [any Error & Sendable] = [
            ManagementCallError(message: "x", code: "unknown_method"),
            ManagementCallError(message: "x", code: "not_exposed"),
            ManagementCallError(message: "x", code: "operator_route_required"),
            ManagementCallError(message: "x", code: "operator_required"),
            ManagementCallError(message: "x", code: "invalid_request"),
            FedFailure.catalogTargetUnavailable,
        ]
        for refusal in refusals {
            let computer = ArtifactsComputer()
            await computer.queue(review: try ArtifactRows.reviewPage([]))
            await computer.queue(artifactFailure: refusal)
            let model = model(computer)
            await model.refresh()
            #expect(model.phase == .unsupported, "\(refusal) didn't make the tab unsupported")
        }
        // A refusal's wording decides nothing.
        let computer = ArtifactsComputer()
        await computer.queue(review: try ArtifactRows.reviewPage([]))
        await computer.queue(artifactFailure: ManagementCallError(message: "unknown_method artifact.list_for_user"))
        let model = model(computer)
        await model.refresh()
        #expect(model.phase == .unread)
        #expect(model.lastReadFailed)
    }

    /// The agent moved: the old computer's rows go, and its replies still on
    /// their way are dropped.
    @Test func setClientDropsTheOldComputersRowsAndReplies() async throws {
        let old = ArtifactsComputer()
        await old.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("old")], next: "c"))
        await old.queue(artifact: try ArtifactRows.artifactPage([ArtifactRows.item("old-a")]))
        await old.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("late")]))
        await old.queue(artifact: try ArtifactRows.artifactPage([]))
        let new = ArtifactsComputer()
        await new.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("new")]))
        await new.queue(artifact: try ArtifactRows.artifactPage([]))
        let model = model(old)
        await model.refresh()
        await old.holdNextReview()
        let slow = Task { await model.refresh() }
        await until { await old.heldCount == 1 }

        model.setClient(new)
        #expect(model.rows.isEmpty && model.phase == .unread && !model.hasMore)
        await model.refresh()
        await old.release()
        await slow.value
        #expect(model.rows.map(\.id) == ["review:new"])
        #expect(model.phase == .read)
    }

    /// Reads start when the tab shows and the app is active, repeat while
    /// both hold, and stop as soon as either doesn't.
    @Test func readsRunOnlyWhileTheTabShowsAndTheAppIsActive() async throws {
        let computer = ArtifactsComputer()
        for _ in 0..<3 {
            await computer.queue(review: try ArtifactRows.reviewPage([ArtifactRows.review("r")]))
            await computer.queue(artifact: try ArtifactRows.artifactPage([]))
        }
        let model = model(computer)
        let waits = ArtifactWaits()
        model.sleep = { await waits.wait($0) }
        await drain()
        #expect(await computer.calls.isEmpty, "a tab off screen read")

        model.setInView(true)
        await until { await waits.durations.count == 1 }
        #expect(await computer.calls.count == 2)
        #expect(await waits.durations == [AgentArtifactsModel.refreshInterval])
        #expect(AgentArtifactsModel.refreshInterval == .seconds(30))

        await waits.release()
        await until { await waits.durations.count == 2 }
        #expect(await computer.calls.count == 4, "a tab that stayed on screen didn't refresh")

        model.setSceneActive(false)
        await waits.release()
        await drain()
        #expect(await computer.calls.count == 4, "a tab in the background kept reading")

        model.setSceneActive(true)
        model.setInView(false)
        await drain()
        #expect(await computer.calls.count == 4, "a tab off screen read")
    }
}

/// The reader records a review as open when it reads it.
@MainActor
struct ReviewViewedTests {
    @Test func theStoreKeepsTimesPerComputerAndNeverMovesBack() {
        let store = ReviewViewedStore(defaults: ArtifactRows.defaults())
        #expect(store.lastOpenedAtMs(computer: "a", review: "r") == nil)
        store.markOpened(computer: "a", review: "r", atMs: 500)
        store.markOpened(computer: "a", review: "r", atMs: 400)
        #expect(store.lastOpenedAtMs(computer: "a", review: "r") == 500)
        #expect(store.lastOpenedAtMs(computer: "b", review: "r") == nil)
    }

    /// The review screen reads the review while the reader shows it, and
    /// records it as open then, no earlier than its newest agent reply.
    @Test func theReaderMarksAReviewOpenedWhenItLoadsIt() async throws {
        let url = ReviewVectors.temporaryURL("reads.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try ReviewReadStore(url: url)
        var review = try ReviewVectors.decode(ReviewRoundReceipt.self, "open-with-three-notes.json", ["open", "reply"]).review
        review.notes[0].replies.append(ReviewReply(
            id: "p1", author: ReviewAuthor(kind: "agent", id: "<head-agent-id>"), text: "Done.",
            createdAtMs: .milliseconds(9_000_000_000_000)))
        let page = try JSONEncoder().encode(ReviewWatchPage(review: review.id, cursor: "c1", events: [], more: false))
        let client = ReviewTestClient([.data(page), .data(try JSONEncoder().encode(review))])
        let viewed = ReviewViewedStore(defaults: ArtifactRows.defaults())
        let model = ReviewScreenModel(location: ReviewVectors.location, client: client, store: store,
                                      viewed: viewed, now: { Date(timeIntervalSince1970: 1_000) },
                                      sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        #expect(viewed.lastOpenedAtMs(computer: ReviewVectors.computer, review: review.id) == nil,
                "a review counted as open before the reader read it")
        model.setPresentation(visible: true, active: true)
        defer { model.setPresentation(visible: false, active: false) }
        try await ReviewVectors.waitUntil { model.review != nil }
        #expect(viewed.lastOpenedAtMs(computer: ReviewVectors.computer, review: review.id) == 9_000_000_000_000)
    }
}

/// Serves `review.list` and `artifact.list_for_user` from queued replies, records
/// each call, can hold the next review read, and can leave a list out of its
/// catalog.
actor ArtifactsComputer: ManagementClient {
    struct Call: @unchecked Sendable {
        let method: String
        let params: [String: Any]
    }

    enum Reply: Sendable {
        case data(Data)
        case failure(any Error & Sendable)
    }

    nonisolated let computerID: String? = ArtifactRows.computer
    private var reviewReplies: [Reply] = []
    private var artifactReplies: [Reply] = []
    private var withheld: Set<String> = []
    private var holdReview = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var calls: [Call] = []

    var heldCount: Int { held.count }

    func queue(review data: Data) { reviewReplies.append(.data(data)) }
    func queue(artifact data: Data) { artifactReplies.append(.data(data)) }
    func queue(reviewFailure error: any Error & Sendable) { reviewReplies.append(.failure(error)) }
    func queue(artifactFailure error: any Error & Sendable) { artifactReplies.append(.failure(error)) }
    func withhold(_ method: String) { withheld.insert(method) }
    func holdNextReview() { holdReview = true }

    func release() {
        let waiting = held
        held.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    func isOperationAvailable(_ method: String) async -> Bool { !withheld.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        // The reply is fixed when the call arrives, so a held call answers
        // with what the computer served then.
        let reply: Reply
        switch method {
        case FedOperation.reviewList.rawValue:
            guard !reviewReplies.isEmpty else { throw ManagementCallError(message: "no review reply queued") }
            reply = reviewReplies.removeFirst()
            if holdReview {
                holdReview = false
                await withCheckedContinuation { held.append($0) }
            }
        case FedOperation.artifactListForUser.rawValue:
            guard !artifactReplies.isEmpty else { throw ManagementCallError(message: "no artifact reply queued") }
            reply = artifactReplies.removeFirst()
        default:
            throw ManagementCallError(message: "not served: \(method)")
        }
        switch reply {
        case let .data(data): return data
        case let .failure(error): throw error
        }
    }
}

private actor ArtifactWaits {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []

    func wait(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        let held = waiting
        waiting.removeAll()
        for continuation in held { continuation.resume() }
    }
}
