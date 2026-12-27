import Foundation

/// The words and states the run's chart shows, worked out from the graph
/// alone so the chart only draws.
enum WorkGraphPresentation {
    /// How a step's state is drawn. `done`, `running` and `pending` take the
    /// board's beads (`AgentPagePresentation.Bead`): done is the filled bead
    /// in the agent's colour, running the coloured ring with a centre, and
    /// pending the empty ring. A delivered step waits for its owner's review,
    /// so it takes the board's bead for an item waiting on someone else. The
    /// board has no bead for a paused, failed or stopped step, so the chart
    /// supplies those marks. Paused takes a neutral pause mark. `unknown` is a state
    /// this build can't name, drawn like the board's unknown bead and never
    /// as done.
    enum StepState: Equatable, Sendable {
        case done
        case running
        case waiting
        case waitingForAnswer
        case paused
        /// Finished and waiting for its owner's review.
        case delivered
        case pending
        case failed
        /// Cancelled, or skipped because its run ended first. The state word
        /// tells the two apart.
        case stopped
        case unknown

        init(_ state: WorkGraphState) {
            switch state {
            case .done: self = .done
            case .running: self = .running
            case .paused: self = .paused
            case .delivered: self = .delivered
            case .pending: self = .pending
            case .failed: self = .failed
            case .cancelled, .skipped: self = .stopped
            case .unknown: self = .unknown
            }
        }
    }

    /// One step's box on the chart.
    struct Step: Equatable, Sendable, Identifiable {
        let id: String
        /// The step's label as prefrontal wrote it.
        let title: String
        /// The model and effort, shortened: "Opus 5.5 · high".
        let subtitle: String?
        /// How long it ran, or has run so far while running: "<1m", "2m".
        let duration: String?
        let state: StepState
        /// The state in words: "Done", "Running", "Failed", "Cancelled", …
        let stateWord: String
        /// The card's short detail, such as "2 of 2 seats" or "Replaced".
        let detail: String?
        /// The full replacement reason, spoken because cards open transcripts,
        /// not a step-detail page, and their visible status has only one line.
        let replacementExplanation: String?
        /// Only a step that ran in a model session opens a transcript.
        let isTappable: Bool
        var pausedReason: String? = nil
        /// The Fonso `stateWord` names, as in "Waiting for Cedar".
        var stateNames: [AgentNameLine.Name] = []

        var statusLine: String {
            [stateWord, duration, detail].compactMap(\.self).joined(separator: " · ")
        }

        /// The status line starts with the state word, so a name has the same place in both.
        var namedStatusLine: AgentNameLine { AgentNameLine(statusLine, names: stateNames) }

        var accessibilityLabel: String {
            [title, stateWord, replacementExplanation].compactMap(\.self).joined(separator: ", ")
        }
    }

    static func step(_ node: WorkGraphNode, now: Date, ownerName: String? = nil, ownerID: String? = nil,
                     receivedAt: Date? = nil) -> Step {
        let activity: WorkerActivity? = node.state == .paused ? .paused
            : node.state == .running ? node.runState?.activity : nil
        let drawnState: StepState = switch activity {
        case .answer: .waitingForAnswer
        case .waiting, .research: .waiting
        case .paused: .paused
        case .running: .running
        case nil: StepState(node.state)
        }
        let state = AgentNameLine.write { names in
            activity?.word(ownerName: ownerName.map { names.mark($0, as: ownerID) }) ?? stateWord(node.state)
        }
        return Step(
            id: node.id,
            title: node.label,
            subtitle: subtitle(model: node.model, variant: node.variant),
            duration: activity?.isWaiting == true ? node.runState?.waitingDuration(now: now)
                : activeDuration(node, now: now, receivedAt: receivedAt),
            state: drawnState,
            stateWord: state.text,
            detail: drawnState == .paused ? nil
                : node.replaced != nil ? String(localized: .WorkGraph.runStepReplaced) : node.detail.flatMap { $0.isEmpty ? nil : $0 },
            replacementExplanation: node.replaced.map(replacementExplanation),
            isTappable: session(toOpen: node) != nil,
            pausedReason: drawnState == .paused ? node.pausedReason : nil,
            stateNames: state.names)
    }

    private static func activeDuration(_ node: WorkGraphNode, now: Date, receivedAt: Date?) -> String? {
        if let pausedTotal = node.pausedTotalMs, let start = node.startedAtMs {
            let paused = node.state == .paused || node.runState?.activity == .paused
            let end = node.endedAtMs ?? (node.state == .running || paused
                ? nowMs(WorkerRunState.activeClock(paused: paused, now: now, receivedAt: receivedAt)) : nil)
            return end.flatMap {
                WorkerRunState.elapsed(from: start, to: $0, excluding: pausedTotal,
                                       endIsEstimated: paused && node.endedAtMs == nil)
            }
                .map(AgentHistoryPresentation.duration(milliseconds:))
        }
        return duration(startedAtMs: node.startedAtMs,
                        endedAtMs: node.state == .paused ? node.pausedAtMs : node.endedAtMs,
                        running: node.state == .running, now: now)
    }

    /// Translate only structured reasons, never prefrontal's display text or log message.
    static func replacementExplanation(_ replacement: WorkGraphReplacement) -> String {
        switch replacement.code {
        case "cancel_grace_interrupted_run_superseded":
            return String(localized: .WorkGraph.runWhyRestarted)
        case "cancel_grace_terminal_without_result_superseded":
            if replacement.cause == "cancelled_at_deadline_while_generating" {
                return String(localized: .WorkGraph.runWhyLimit)
            }
            return String(localized: .WorkGraph.runWhyNoResult)
        case "cancel_grace_active_run_superseded":
            return String(localized: .WorkGraph.runWhyTime)
        case "cancel_grace_missing_run_superseded":
            return String(localized: .WorkGraph.runWhyNoRecord)
        case "cancel_grace_unqueryable_run_superseded":
            return String(localized: .WorkGraph.runWhyNotReached)
        default:
            return String(localized: .WorkGraph.runWhyUnknown)
        }
    }

    /// "anthropic/claude-opus-5-5" with "high" reads "Opus 5.5 · high", the
    /// same short form the details page's work chips use. Nil when prefrontal
    /// stored neither.
    static func subtitle(model: String?, variant: String?) -> String? {
        let variant = variant.flatMap { $0.isEmpty ? nil : $0 }
        guard let model, !model.isEmpty else { return variant }
        return AgentHistoryPresentation.modelName(id: model, variant: variant).chip
    }

    /// From start to end; with no end yet, from start to `now` while the
    /// step runs. Nil when the start is unknown, or the end is unknown for a
    /// step that isn't running.
    static func duration(startedAtMs: Int64?, endedAtMs: Int64?, running: Bool, now: Date) -> String? {
        guard let start = startedAtMs, let end = endedAtMs ?? (running ? nowMs(now) : nil) else { return nil }
        return WorkerRunState.elapsed(from: start, to: end).map(AgentHistoryPresentation.duration(milliseconds:))
    }

    static func stateWord(_ state: WorkGraphState) -> String {
        switch state {
        case .pending: String(localized: .WorkGraph.runStateNotStarted)
        case .running: String(localized: .WorkGraph.detailsRunning)
        case .paused: String(localized: .WorkGraph.detailsPaused)
        case .delivered: String(localized: .WorkGraph.runStateDelivered)
        case .done: String(localized: .WorkGraph.runStateDone)
        case .failed: String(localized: .WorkGraph.howFailed)
        case .cancelled: String(localized: .WorkGraph.runStateCancelled)
        case .skipped: String(localized: .WorkGraph.runStateSkipped)
        case .unknown: String(localized: .WorkGraph.runStateUnknown)
        }
    }

    /// The root's line: done and paused step counts, then the run's own state
    /// and time. Child states never replace the run's own state.
    static func summary(_ graph: WorkGraph, now: Date) -> String {
        let done = graph.nodes.filter { $0.state == .done }.count
        var parts = [String(localized: .WorkGraph.runDone(done: String(done), steps: String(graph.nodes.count)))]
        let paused = graph.nodes.filter { $0.state == .paused }.count
        if paused > 0 { parts.append(String(localized: .WorkGraph.runPausedSteps(paused: String(paused)))) }
        if let state = rootState(graph, now: now) { parts.append(state) }
        return parts.joined(separator: " · ")
    }

    /// The run's state and time: "running 2m", "finished in 5m", "failed
    /// after 5m". The time runs from its earliest step's start to its
    /// latest step's end, or to `now` while it runs; without it the state
    /// stands alone.
    private static func rootState(_ graph: WorkGraph, now: Date) -> String? {
        let start = graph.nodes.compactMap(\.startedAtMs).min()
        let end: Int64? = graph.state.isExecuting
            ? nowMs(now)
            : graph.nodes.compactMap(\.endedAtMs).max()
        let time = start.flatMap { start in end.flatMap { WorkerRunState.elapsed(from: start, to: $0) } }
            .map(AgentHistoryPresentation.duration(milliseconds:))
        switch graph.state {
        case .running: return time.map { String(localized: .WorkGraph.runRunning(time: $0)) } ?? String(localized: .WorkGraph.shellsRunning)
        case .paused: return String(localized: .WorkGraph.runIsPaused)
        case .delivered: return String(localized: .WorkGraph.runIsDelivered)
        case .pending: return String(localized: .WorkGraph.runIsPending)
        case .done: return time.map { String(localized: .WorkGraph.runFinished(time: $0)) } ?? String(localized: .WorkGraph.runIsFinished)
        case .failed: return time.map { String(localized: .WorkGraph.runFailed(time: $0)) } ?? String(localized: .WorkGraph.runIsFailed)
        case .cancelled: return time.map { String(localized: .WorkGraph.runCancelled(time: $0)) } ?? String(localized: .WorkGraph.runIsCancelled)
        case .skipped: return String(localized: .WorkGraph.runIsSkipped)
        case .unknown: return nil
        }
    }

    /// "Showing 1000 of 1240 steps" when prefrontal left steps out; nil otherwise.
    static func truncationNotice(_ graph: WorkGraph) -> String? {
        guard graph.truncated else { return nil }
        guard let total = graph.total, total > graph.nodes.count else {
            return String(localized: .WorkGraph.runShowingFirst(here: String(graph.nodes.count)))
        }
        return String(localized: .WorkGraph.runShowing(here: String(graph.nodes.count), total: String(total)))
    }

    /// What the page says above the chart when the latest read didn't land,
    /// or nil when it did. A refusal stops the reads, so it says why; any
    /// other failure keeps the chart last read and says it may be behind.
    static func readNotice(hasGraph: Bool, lastPollFailed: Bool, refusal: WorkGraphRefusal?, computerName: String? = nil) -> String? {
        if let refusal { return refusal.sentence(computerName: computerName) }
        guard lastPollFailed else { return nil }
        return hasGraph
            ? String(localized: .WorkGraph.runOld)
            : String(localized: .WorkGraph.runNotRead)
    }

    /// Only a registered chat the phone can read offers a tap.
    static func session(toOpen node: WorkGraphNode) -> WorkGraphSessionRef? {
        WorkTranscriptRoute.opens(session: node.session) ? node.session : nil
    }

    /// The details page's worker transcript route for a tap on `node`, read
    /// from the computer whose key is `computerKey` (the key the agent's
    /// client reports), with the step's label as its title.
    static func transcriptRoute(for node: WorkGraphNode, computerKey: String?) -> WorkTranscriptRoute? {
        guard let session = session(toOpen: node) else { return nil }
        return WorkTranscriptRoute.workerSession(session, computerKey: computerKey, title: node.label)
    }

    private static func nowMs(_ now: Date) -> Int64? {
        WorkerRunState.milliseconds(sinceEpoch: now)
    }
}
