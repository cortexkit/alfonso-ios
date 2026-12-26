import Foundation
import Observation
import SubcFed

/// How many rows an agent's Artifacts tab holds, for its tab bar.
struct AgentArtifactsCount: Equatable, Sendable {
    let rows: Int
    /// Older pages exist that haven't been read, so there are more than
    /// `rows`.
    let hasMore: Bool

    /// "12", or "50+" while older pages exist.
    var label: String { hasMore ? "\(rows)+" : "\(rows)" }
}

/// The Artifacts tab of an agent's page: the files, code changes and
/// artifacts under review with the agent (`review.list`), and the artifacts
/// it made (`artifact.list_for_user`), read from the computer running it.
///
/// Read while the tab shows and the app is active: the first page of both
/// lists at once, again every `refreshInterval`, and older pages when the
/// reader asks (`loadOlder`). A refresh keeps the older pages the reader
/// loaded, as `AgentDetailsModel` does. When the agent moves to another
/// computer, what the old one served is dropped, and so is any reply from
/// it still on its way.
///
/// Rows come from `AgentArtifactMerge.rows`; which agent replies are new
/// comes from `ReviewViewedStore`.
@MainActor
@Observable
final class AgentArtifactsModel {
    nonisolated static let pageSize = 50
    nonisolated static let refreshInterval: Duration = .seconds(30)

    /// Refusal codes meaning this computer's prefrontal doesn't serve one of the
    /// two lists to this phone: it doesn't know the method, doesn't expose
    /// it, or refuses this device or request shape for it
    /// (`operator_route_required` from `review.list`; `operator_required`
    /// from `artifact.list_for_user`, which serves only the person's own
    /// apps; `invalid_request` from a computer whose list doesn't take this
    /// request).
    nonisolated static let unsupportedCodes: Set<String> = [
        "unknown_method", "not_exposed", "operator_route_required", "operator_required",
        "invalid_request",
    ]
    /// The refusal code for a cursor a list no longer accepts: malformed, from
    /// the other list, or minted with other filters or another `include`. Both
    /// lists share it, and the list then starts over from its first page.
    nonisolated static let staleCursorCodes: Set<String> = ["invalid_cursor"]

    enum Phase: Equatable {
        /// Both lists haven't answered yet.
        case unread
        /// Both lists answered at least once.
        case read
        /// The computer doesn't offer one of the lists, or refuses it with
        /// one of `unsupportedCodes`; the page hides the tab.
        case unsupported
    }

    let agentID: String
    private(set) var phase: Phase = .unread
    /// Every row, in the order the tab draws them (`AgentArtifactMerge`).
    private(set) var rows: [AgentArtifact] = []
    private(set) var reviews: [ReviewSummary] = []
    private(set) var artifacts: [AgentArtifactItem] = []
    private(set) var reviewsCursor: String?
    private(set) var artifactsCursor: String?
    /// The latest read of either list failed; the tab keeps its rows.
    private(set) var lastReadFailed = false
    private(set) var lastReadErrorCode: String?
    /// The refusal code that made the tab unsupported; nil when the
    /// computer's catalog simply doesn't offer a list.
    private(set) var unsupportedCode: String?
    private(set) var loadingOlder = false
    /// The ids of the agent's asks still waiting for an answer, which the
    /// page shows above its tabs (`setPendingAskIDs`).
    private(set) var pendingAskIDs: Set<String> = []

    /// The "New replies" section: rows the agent replied in since the
    /// reader last had them open.
    var newReplies: [AgentArtifact] { rows.filter(\.hasNewReply) }
    /// The "Recent" section: every other row.
    var recent: [AgentArtifact] { rows.filter { !$0.hasNewReply } }
    var hasMore: Bool { reviewsCursor != nil || artifactsCursor != nil }
    var count: AgentArtifactsCount { AgentArtifactsCount(rows: rows.count, hasMore: hasMore) }

    @ObservationIgnored private var client: any ManagementClient
    @ObservationIgnored private let viewed: ReviewViewedStore
    /// Bumped when the agent's computer changes, so a reply from the computer
    /// it left is dropped.
    @ObservationIgnored private var generation = 0
    /// Numbers each first-page request of a list. A reply applies only when
    /// it answers a later request than the last reply applied, so a slow
    /// reply never replaces a newer one.
    @ObservationIgnored private var reviewRequests = 0
    @ObservationIgnored private var artifactRequests = 0
    @ObservationIgnored private var reviewsAnswered = 0
    @ObservationIgnored private var artifactsAnswered = 0
    @ObservationIgnored private var reviewsRead = false
    @ObservationIgnored private var artifactsRead = false
    @ObservationIgnored private var reviewsFailure: (any Error)?
    @ObservationIgnored private var artifactsFailure: (any Error)?
    @ObservationIgnored private var reviewsUnsupported = false
    @ObservationIgnored private var artifactsUnsupported = false
    /// Whether the reader loaded pages past the first, per list. A refresh
    /// then keeps that list's cursor, which still points past the oldest
    /// entry held.
    @ObservationIgnored private var olderReviewsLoaded = false
    @ObservationIgnored private var olderArtifactsLoaded = false
    @ObservationIgnored private var inView = false
    @ObservationIgnored private var sceneActive = true
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Waits between refreshes. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    init(agentID: String, client: any ManagementClient, viewed: ReviewViewedStore = .standard) {
        self.agentID = agentID
        self.client = client
        self.viewed = viewed
    }

    /// Whether the Artifacts tab shows on screen. Reads run only while it
    /// does and the app is active.
    func setInView(_ inView: Bool) {
        guard self.inView != inView else { return }
        self.inView = inView
        updateLoop()
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        updateLoop()
    }

    /// The agent's asks still waiting for an answer. A review filed with one
    /// of them (its `askId`) is a review request the page shows above the
    /// tabs, so it isn't a row until the ask is answered.
    func setPendingAskIDs(_ ids: Set<String>) {
        guard ids != pendingAskIDs else { return }
        pendingAskIDs = ids
        rebuild()
    }

    /// Reads from `client` from now on: the agent moved to another computer,
    /// whose reviews and artifacts are different ones.
    func setClient(_ client: any ManagementClient) {
        guard (client as AnyObject) !== (self.client as AnyObject) else { return }
        self.client = client
        generation += 1
        phase = .unread
        reviews = []
        artifacts = []
        reviewsCursor = nil
        artifactsCursor = nil
        reviewsAnswered = reviewRequests
        artifactsAnswered = artifactRequests
        reviewsRead = false
        artifactsRead = false
        reviewsFailure = nil
        artifactsFailure = nil
        reviewsUnsupported = false
        artifactsUnsupported = false
        olderReviewsLoaded = false
        olderArtifactsLoaded = false
        loadingOlder = false
        unsupportedCode = nil
        settle()
        loop?.cancel()
        loop = nil
        updateLoop()
    }

    private func updateLoop() {
        if inView && sceneActive {
            guard loop == nil else { return }
            // Coming back to the tab, as from a review just read, shows its
            // replies as seen before the computer answers.
            rebuild()
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await ManagementReadPriority.withBackground { await self.refresh() }
                    await self.sleep(Self.refreshInterval)
                }
            }
        } else {
            loop?.cancel()
            loop = nil
        }
    }

    /// Reads the first page of both lists. Checks first that the computer
    /// offers both, so a computer without them costs no failed call.
    func refresh() async {
        let generation = generation
        let client = client
        let agent = agentID
        async let reviewsOffered = client.isOperationAvailable(FedOperation.reviewList.rawValue)
        async let artifactsOffered = client.isOperationAvailable(FedOperation.artifactListForUser.rawValue)
        let offered = await (reviews: reviewsOffered, artifacts: artifactsOffered)
        guard generation == self.generation else { return }
        guard offered.reviews && offered.artifacts else {
            reviewsUnsupported = !offered.reviews
            artifactsUnsupported = !offered.artifacts
            unsupportedCode = nil
            settle()
            return
        }
        reviewRequests += 1
        artifactRequests += 1
        let reviewRequest = reviewRequests
        let artifactRequest = artifactRequests
        async let reviewPage = Self.outcome {
            try await client.reviewListPage(agent: agent, limit: Self.pageSize)
        }
        async let artifactPage = Self.outcome {
            try await client.artifactListPage(agentID: agent, limit: Self.pageSize)
        }
        applyReviews(await reviewPage, request: reviewRequest, generation: generation)
        applyArtifacts(await artifactPage, request: artifactRequest, generation: generation)
    }

    /// Reads the next older page of whichever lists have more. A list whose
    /// cursor the computer no longer accepts starts over from its first page.
    func loadOlder() async {
        guard !loadingOlder, hasMore else { return }
        let generation = generation
        let client = client
        let agent = agentID
        let reviewCursor = reviewsCursor
        let artifactCursor = artifactsCursor
        loadingOlder = true
        defer { if generation == self.generation { loadingOlder = false } }
        async let reviewPage = Self.outcome(after: reviewCursor) {
            try await client.reviewListPage(agent: agent, limit: Self.pageSize, cursor: $0)
        }
        async let artifactPage = Self.outcome(after: artifactCursor) {
            try await client.artifactListPage(agentID: agent, limit: Self.pageSize, cursor: $0)
        }
        let reviewOutcome = await reviewPage
        if let reviewOutcome, generation == self.generation, reviewsCursor == reviewCursor {
            switch reviewOutcome {
            case let .success(page):
                reviews = AgentDetailsModel.appended(page.reviews, to: reviews)
                reviewsCursor = page.nextCursor
                olderReviewsLoaded = true
                reviewsFailure = nil
                reviewsUnsupported = false
                settle()
            case let .failure(error) where Self.isStaleCursor(error):
                await restartReviews(generation: generation)
            case let .failure(error):
                fail(reviews: error)
            }
        }
        let artifactOutcome = await artifactPage
        if let artifactOutcome, generation == self.generation, artifactsCursor == artifactCursor {
            switch artifactOutcome {
            case let .success(page):
                artifacts = AgentDetailsModel.appended(page.items, to: artifacts)
                artifactsCursor = page.nextCursor
                olderArtifactsLoaded = true
                artifactsFailure = nil
                artifactsUnsupported = false
                settle()
            case let .failure(error) where Self.isStaleCursor(error):
                await restartArtifacts(generation: generation)
            case let .failure(error):
                fail(artifacts: error)
            }
        }
    }

    /// Reads the reviews' first page again in place of every page held.
    private func restartReviews(generation: Int) async {
        guard generation == self.generation else { return }
        olderReviewsLoaded = false
        reviewRequests += 1
        let request = reviewRequests
        let client = client
        let agent = agentID
        let outcome = await Self.outcome { try await client.reviewListPage(agent: agent, limit: Self.pageSize) }
        applyReviews(outcome, request: request, generation: generation)
    }

    /// Reads the artifacts' first page again in place of every page held.
    private func restartArtifacts(generation: Int) async {
        guard generation == self.generation else { return }
        olderArtifactsLoaded = false
        artifactRequests += 1
        let request = artifactRequests
        let client = client
        let agent = agentID
        let outcome = await Self.outcome { try await client.artifactListPage(agentID: agent, limit: Self.pageSize) }
        applyArtifacts(outcome, request: request, generation: generation)
    }

    private func applyReviews(_ outcome: Result<ReviewListPage, any Error>, request: Int, generation: Int) {
        guard generation == self.generation, request > reviewsAnswered else { return }
        reviewsAnswered = request
        switch outcome {
        case let .success(page):
            // With older pages loaded, the held rows the first page doesn't
            // carry stay below it; without, the first page is the whole list.
            reviews = AgentDetailsModel.merged(newest: page.reviews, into: reviews, keepOlder: olderReviewsLoaded)
            if !olderReviewsLoaded { reviewsCursor = page.nextCursor }
            reviewsRead = true
            reviewsFailure = nil
            reviewsUnsupported = false
            settle()
        case let .failure(error):
            fail(reviews: error)
        }
    }

    private func applyArtifacts(_ outcome: Result<AgentArtifactPage, any Error>, request: Int, generation: Int) {
        guard generation == self.generation, request > artifactsAnswered else { return }
        artifactsAnswered = request
        switch outcome {
        case let .success(page):
            artifacts = AgentDetailsModel.merged(newest: page.items, into: artifacts, keepOlder: olderArtifactsLoaded)
            if !olderArtifactsLoaded { artifactsCursor = page.nextCursor }
            artifactsRead = true
            artifactsFailure = nil
            artifactsUnsupported = false
            settle()
        case let .failure(error):
            fail(artifacts: error)
        }
    }

    private func fail(reviews error: any Error) {
        if Self.isUnsupported(error) {
            reviewsUnsupported = true
            unsupportedCode = error.managementCode
        } else {
            reviewsFailure = error
        }
        settle()
    }

    private func fail(artifacts error: any Error) {
        if Self.isUnsupported(error) {
            artifactsUnsupported = true
            unsupportedCode = error.managementCode
        } else {
            artifactsFailure = error
        }
        settle()
    }

    /// Brings the phase, the failure and the rows in line with both lists.
    private func settle() {
        lastReadFailed = reviewsFailure != nil || artifactsFailure != nil
        lastReadErrorCode = reviewsFailure?.managementCode ?? artifactsFailure?.managementCode
        if reviewsUnsupported || artifactsUnsupported {
            phase = .unsupported
        } else {
            unsupportedCode = nil
            phase = reviewsRead && artifactsRead ? .read : .unread
        }
        rebuild()
    }

    /// Builds the rows again from the lists held and when each review was
    /// last open here. Assigned only when they changed, so an unchanged
    /// refresh doesn't redraw the tab.
    private func rebuild() {
        let computer = client.computerID ?? ""
        let viewed = viewed
        let next = AgentArtifactMerge.rows(
            reviews: reviews, artifacts: artifacts, pendingAskIDs: pendingAskIDs,
            lastOpenedAtMs: { viewed.lastOpenedAtMs(computer: computer, review: $0) })
        if next != rows { rows = next }
    }

    nonisolated static func isUnsupported(_ error: any Error) -> Bool {
        if case .catalogTargetUnavailable? = error.unwrappingUndispatched as? FedFailure { return true }
        guard let code = error.managementCode else { return false }
        return unsupportedCodes.contains(code)
    }

    nonisolated static func isStaleCursor(_ error: any Error) -> Bool {
        guard let code = error.managementCode else { return false }
        return staleCursorCodes.contains(code)
    }

    private nonisolated static func outcome<Page: Sendable>(
        _ read: @Sendable () async throws -> Page
    ) async -> Result<Page, any Error> {
        do { return .success(try await read()) } catch { return .failure(error) }
    }

    /// Nil when the list has no older page.
    private nonisolated static func outcome<Page: Sendable>(
        after cursor: String?, _ read: @Sendable (String) async throws -> Page
    ) async -> Result<Page, any Error>? {
        guard let cursor else { return nil }
        do { return .success(try await read(cursor)) } catch { return .failure(error) }
    }
}
