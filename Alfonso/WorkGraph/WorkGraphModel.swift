import Foundation
import Observation

/// One run's graph for the details page: read when the chart comes into
/// view, again every `pollInterval` while the run is pending or running, and
/// never while the chart is off screen, the app is in the background, or the
/// run has ended.
///
/// The model owns no task. The screen runs the loop while `shouldPoll` is
/// true and cancels it when the screen leaves view.
///
/// A reply is applied only when its `version` differs from the graph held,
/// and never over a reply to a later request.
@MainActor
@Observable
final class WorkGraphModel {
    nonisolated static let pollInterval: Duration = .seconds(3)

    enum Phase: Equatable {
        /// Nothing read yet.
        case unread
        /// The computer answered at least once.
        case read
        /// The computer doesn't offer the read at all.
        case unavailable
    }

    /// The consult or campaign id the graph is read for.
    let workID: String
    private(set) var phase: Phase = .unread
    /// The graph last applied, kept through failed reads.
    private(set) var graph: WorkGraph?
    private(set) var drawing: WorkGraphDrawing?
    private(set) var receivedAt: [String: Date] = [:]
    /// Whether the latest settled read failed. The graph read before it is
    /// kept, and the page says it may be out of date.
    private(set) var lastPollFailed = false
    /// A refusal prefrontal will repeat, which stops the reads.
    private(set) var refusal: WorkGraphRefusal?
    /// Whether the chart shows on screen.
    private(set) var isVisible = false
    /// Whether the app is in the foreground.
    private(set) var isAppActive = true

    @ObservationIgnored private let client: any ManagementClient
    /// Numbers each read as it is sent.
    @ObservationIgnored private var issuedGeneration = 0
    /// The newest read whose answer (reply or failure) was taken. An answer
    /// to an older read arrives late and changes nothing.
    @ObservationIgnored private var settledGeneration = 0
    /// Waits between reads. Tests replace it to decide when a wait ends.
    @ObservationIgnored var sleep: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var clock: @MainActor () -> Date = { Date() }

    init(workID: String, client: any ManagementClient) {
        self.workID = workID
        self.client = client
    }

    /// Whether the screen's loop should run: the chart shows, the app is in
    /// the foreground, the computer serves the read without refusing it, and
    /// the run hasn't ended (or hasn't been read yet).
    var shouldPoll: Bool {
        isVisible && isAppActive && refusal == nil && phase != .unavailable
            && (graph?.state.isLive ?? true)
    }

    func setVisible(_ visible: Bool) { isVisible = visible }

    func setAppActive(_ active: Bool) { isAppActive = active }

    /// The screen's poll loop: reads at once, then every `pollInterval`,
    /// until `shouldPoll` turns false or the caller's task is cancelled.
    /// The loop holds the model only while a read or wait is under way.
    func makePollingLoop() -> @MainActor () async -> Void {
        let sleep = sleep
        return { [weak self] in
            while !Task.isCancelled {
                guard let model = self, model.shouldPoll else { return }
                await ManagementReadPriority.withBackground(if: model.issuedGeneration > 0) { await model.poll() }
                guard !Task.isCancelled, self?.shouldPoll == true else { return }
                await sleep(Self.pollInterval)
            }
        }
    }

    /// Reads the graph once and applies the answer, unless an answer to a
    /// later read has already been taken. Checks first that the computer
    /// offers the read, so a computer without it costs no failed call.
    func poll() async {
        issuedGeneration += 1
        let generation = issuedGeneration
        let client = client
        guard await client.isOperationAvailable(FedOperation.workGraph.rawValue) else {
            guard settle(generation) else { return }
            phase = .unavailable
            return
        }
        do {
            let reply = try await client.workGraph(id: workID)
            guard settle(generation) else { return }
            apply(reply)
        } catch {
            guard settle(generation), !error.isCancellation else { return }
            if let refusal = WorkGraphRefusal(code: error.managementCode) {
                self.refusal = refusal
            } else {
                lastPollFailed = true
            }
        }
    }

    /// Takes the answer to read `generation` if no later read's answer was
    /// taken first.
    private func settle(_ generation: Int) -> Bool {
        guard generation > settledGeneration else { return false }
        settledGeneration = generation
        return true
    }

    /// The reply stands for the whole graph: steps it no longer names are
    /// dropped, and each step it names replaces the held step with its id.
    /// Ids stay stable across polls, so the chart keeps each step's place.
    /// An unchanged version means nothing changed, so nothing is replaced.
    private func apply(_ reply: WorkGraph) {
        phase = .read
        lastPollFailed = false
        refusal = nil
        guard reply.version != graph?.version else { return }
        let receipt = clock()
        receivedAt = Dictionary(reply.nodes.map { ($0.id, receipt) }, uniquingKeysWith: { _, later in later })
        drawing = WorkGraphDrawing(layout: WorkGraphLayout(nodes: reply.nodes), steps: reply.nodes)
        graph = reply
    }
}
