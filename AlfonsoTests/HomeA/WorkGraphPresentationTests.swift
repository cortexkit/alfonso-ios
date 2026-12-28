import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct WorkGraphPresentationTests {
    /// Two minutes after the live consult's first step started.
    private static let liveNow = Date(timeIntervalSince1970: 1_800_000_121)

    private static func steps(_ sample: String, now: Date = liveNow) throws -> [WorkGraphPresentation.Step] {
        try WorkGraphSamples.graph(sample).nodes.map { WorkGraphPresentation.step($0, now: now) }
    }

    @Test func theLiveConsultsStepsRead() throws {
        let steps = try Self.steps("live-consult")
        #expect(steps.map(\.title) == [
            "Classify", "Gather", "Seat 1", "Seat 2",
            "Seat 3", "Seat 3 · attempt 2",
        ])
        #expect(steps.map(\.subtitle) == [
            "GPT-6 Luna", "Opus 5.5", "Opus 5.5 · xhigh", "GPT-6 Astra · high", "Grok 4.7", "Grok 4.7",
        ])
        // Finished steps from start to end; the running seat from its start
        // to now; the waiting retry has no start yet.
        #expect(steps.map(\.duration) == ["<1m", "<1m", "<1m", "2m", "<1m", nil])
        #expect(steps.map(\.state) == [.done, .done, .done, .running, .failed, .pending])
        #expect(steps.map(\.stateWord) == ["Done", "Done", "Done", "Running", "Failed", "Not started"])
        #expect(steps.map(\.detail) == [nil, nil, nil, nil, "failed: provider refused", nil])
        // Only steps that ran in a model session open a transcript.
        #expect(steps.map(\.isTappable) == [false, true, true, true, false, false])
    }

    @Test func aSubtitleShortensTheModelAndAddsTheEffort() {
        #expect(WorkGraphPresentation.subtitle(model: "anthropic/claude-opus-5-5", variant: "high") == "Opus 5.5 · high")
        #expect(WorkGraphPresentation.subtitle(model: "openai/gpt-6-astra", variant: nil) == "GPT-6 Astra")
        #expect(WorkGraphPresentation.subtitle(model: nil, variant: "high") == "high")
        #expect(WorkGraphPresentation.subtitle(model: nil, variant: nil) == nil)
        #expect(WorkGraphPresentation.subtitle(model: "", variant: "") == nil)
    }

    @Test func aDurationRunsFromStartToEndOrToNowWhileRunning() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(WorkGraphPresentation.duration(startedAtMs: 0, endedAtMs: 125_000, running: false, now: now) == "2m")
        #expect(WorkGraphPresentation.duration(startedAtMs: 9_820_000, endedAtMs: nil, running: true, now: now) == "3m")
        // An end prefrontal doesn't know, for a step that isn't running, is no duration.
        #expect(WorkGraphPresentation.duration(startedAtMs: 9_820_000, endedAtMs: nil, running: false, now: now) == nil)
        #expect(WorkGraphPresentation.duration(startedAtMs: nil, endedAtMs: 125_000, running: false, now: now) == nil)
    }

    @Test func invalidWorkTimesAreOmittedWithoutOverflowing() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        // Fail cleanly on a reversed interval before trying an overflowing pair.
        try #require(WorkGraphPresentation.duration(startedAtMs: 20_000, endedAtMs: 10_000,
                                                    running: false, now: now) == nil)
        let json = #"{"id":"g","kind":"consult","title":"Review","state":"done","version":"1","nodes":[{"id":"n","kind":"seat","label":"Seat","state":"done","parents":[],"startedAtMs":-9223372036854775808,"endedAtMs":9223372036854775807}]}"#
        let graph = try JSONDecoder().decode(WorkGraph.self, from: Data(json.utf8))
        let step = try #require(graph.nodes.first)
        #expect(WorkGraphPresentation.step(step, now: now).duration == nil)
        #expect(WorkGraphPresentation.summary(graph, now: now) == "1 of 1 done · finished")
        let paused = WorkGraphNode(id: "paused", kind: "execution", label: "Paused", state: .paused,
                                   startedAtMs: 1, pausedTotalMs: .max)
        #expect(WorkGraphPresentation.step(paused, now: now).duration == nil)
        #expect(WorkerRunState(state: "waiting", sinceMs: .min).waitingDuration(now: now) == nil)
    }

    @Test func everyStateHasItsStepStateAndWord() {
        let cases: [(WorkGraphState, WorkGraphPresentation.StepState, String)] = [
            (.pending, .pending, "Not started"),
            (.running, .running, "Running"),
            (.paused, .paused, "Paused"),
            (.delivered, .delivered, "Waiting for review"),
            (.done, .done, "Done"),
            (.failed, .failed, "Failed"),
            (.cancelled, .stopped, "Cancelled"),
            (.skipped, .stopped, "Skipped"),
            (.unknown("paused"), .unknown, "Unknown"),
        ]
        for (state, step, word) in cases {
            #expect(WorkGraphPresentation.StepState(state) == step, "\(state)")
            #expect(WorkGraphPresentation.stateWord(state) == word, "\(state)")
        }
    }

    @Test func theCampaignsRunningSliceShowsItsOpenDuration() throws {
        let graph = try WorkGraphSamples.graph("campaign-slices-masons")
        // Two minutes after slice 2 started.
        let now = Date(timeIntervalSince1970: 1_800_000_145)
        let slice = try #require(graph.nodes.first { $0.id == "item:wi:ct_wg_campaign:0:s2" })
        let step = WorkGraphPresentation.step(slice, now: now)
        #expect(step.duration == "2m")
        #expect(step.detail == "2 runs")
        #expect(!step.isTappable)
        let relaunch = try #require(graph.nodes.first { $0.id == "execution:x_wg_s2b" })
        #expect(WorkGraphPresentation.step(relaunch, now: now).subtitle == "Opus 5.5 · high")
    }

    @Test func pausedNodesSayPausedAndNeverGrowARunningClock() throws {
        let graph = try WorkGraphSamples.graph("paused-campaign")
        let execution = try #require(graph.nodes.first { $0.id == "execution:x_wg_s2b" })
        let slice = try #require(graph.nodes.first { $0.kind == "slice" && $0.state == .paused })
        let now = Date(timeIntervalSince1970: 1_800_000_300)
        let receivedAt = Date(timeIntervalSince1970: 1_800_000_100)
        let paused = WorkGraphPresentation.step(execution, now: now, receivedAt: receivedAt)
        #expect(paused.stateWord == "Paused")
        #expect(paused.statusLine == "Paused · <1m")
        #expect(paused.duration == "<1m")
        #expect(WorkGraphPresentation.step(execution, now: now.addingTimeInterval(86_400), receivedAt: receivedAt).duration == "<1m")
        #expect(paused.isTappable)
        #expect(paused.pausedReason == "Review the routing switch before continuing")
        let untimed = WorkGraphPresentation.step(slice, now: now)
        #expect(untimed.statusLine == "Paused")
        #expect(untimed.duration == nil)
        let longer = WorkGraphNode(id: "p", kind: "execution", label: "Paused", state: .paused,
                                   startedAtMs: 1_000, pausedAtMs: 11_401_000)
        #expect(WorkGraphPresentation.step(longer, now: now).statusLine == "Paused · 3h 10m")
        #expect(WorkGraphPresentation.summary(graph, now: now) == "11 of 15 done · 2 paused · running 4m")
    }

    @Test func theRootSummaryCountsDoneStepsAndTheRunsTime() throws {
        #expect(WorkGraphPresentation.summary(try WorkGraphSamples.graph("live-consult"), now: Self.liveNow)
                == "3 of 6 done · running 2m")
        #expect(WorkGraphPresentation.summary(try WorkGraphSamples.graph("partitioned-consult"), now: Self.liveNow)
                == "12 of 12 done · finished in <1m")

        let start: Int64 = 1_000_000
        let nodes = [
            WorkGraphNode(id: "a", kind: "gather", label: "Gather", state: .done, startedAtMs: start, endedAtMs: start + 1),
            WorkGraphNode(id: "b", kind: "seat", label: "Seat 1", state: .done, startedAtMs: start + 2, endedAtMs: start + 3),
            WorkGraphNode(id: "c", kind: "seat", label: "Seat 2", state: .done, startedAtMs: start + 2, endedAtMs: 4_000_000),
            WorkGraphNode(id: "d", kind: "synthesis", label: "Synthesis", state: .running, startedAtMs: start + 5),
        ]
        let now = Date(timeIntervalSince1970: Double(start + 150_000) / 1_000)
        func graph(_ state: WorkGraphState) -> WorkGraph {
            WorkGraph(id: "g", kind: "consult", title: "T", state: state, version: "v", nodes: nodes)
        }
        #expect(WorkGraphPresentation.summary(graph(.running), now: now) == "3 of 4 done · running 2m")
        #expect(WorkGraphPresentation.summary(graph(.pending), now: now) == "3 of 4 done · waiting to start")
        #expect(WorkGraphPresentation.summary(graph(.done), now: now) == "3 of 4 done · finished in 50m")
        #expect(WorkGraphPresentation.summary(graph(.failed), now: now) == "3 of 4 done · failed after 50m")
        #expect(WorkGraphPresentation.summary(graph(.cancelled), now: now) == "3 of 4 done · cancelled after 50m")
        #expect(WorkGraphPresentation.summary(graph(.unknown("paused")), now: now) == "3 of 4 done")
    }

    @Test func aTruncatedGraphSaysHowManyItShows() {
        let nodes = (0..<1_000).map { WorkGraphNode(id: "n\($0)", kind: "seat", label: "Seat", state: .done) }
        let truncated = WorkGraph(id: "g", kind: "campaign", title: "T", state: .running, version: "v",
                                  nodes: nodes, truncated: true, total: 1_240)
        #expect(WorkGraphPresentation.truncationNotice(truncated) == "Showing 1000 of 1240 steps")
        let whole = WorkGraph(id: "g", kind: "campaign", title: "T", state: .running, version: "v", nodes: nodes)
        #expect(WorkGraphPresentation.truncationNotice(whole) == nil)
        let noTotal = WorkGraph(id: "g", kind: "campaign", title: "T", state: .running, version: "v",
                                nodes: nodes, truncated: true)
        #expect(WorkGraphPresentation.truncationNotice(noTotal) == "Showing the first 1000 steps")
    }

    @Test func readNoticesSayWhatHappened() {
        #expect(WorkGraphPresentation.readNotice(hasGraph: true, lastPollFailed: false, refusal: nil) == nil)
        #expect(WorkGraphPresentation.readNotice(hasGraph: true, lastPollFailed: true, refusal: nil)
                == "Couldn't refresh. This shows how the run looked when last read.")
        #expect(WorkGraphPresentation.readNotice(hasGraph: false, lastPollFailed: true, refusal: nil)
                == "Couldn't read how this ran. Trying again.")
        #expect(WorkGraphPresentation.readNotice(hasGraph: true, lastPollFailed: false, refusal: .operatorCarrierRequired)
                == WorkGraphRefusal.operatorCarrierRequired.sentence)
    }

    /// A tap opens the step's `{runner, session}` on the details page's
    /// worker transcript route; a step with no session opens nothing.
    @Test func openingAStepGivesItsSessionAndTranscriptRoute() throws {
        let graph = try WorkGraphSamples.graph("live-consult")
        let seat = graph.nodes[3]
        #expect(WorkGraphPresentation.session(toOpen: seat) == WorkGraphSessionRef(
            runner: "broca", session: "alfonso:consult-ct_wg_live-fanout-0-slot1-openai-gpt-6-astra-1-0", harness: "broca"))
        #expect(WorkGraphPresentation.transcriptRoute(for: seat, computerKey: "computer-1") == WorkTranscriptRoute(
            computerKey: "computer-1", harness: "broca",
            session: "alfonso:consult-ct_wg_live-fanout-0-slot1-openai-gpt-6-astra-1-0",
            title: "Seat 2"))
        let classify = graph.nodes[0]
        #expect(WorkGraphPresentation.session(toOpen: classify) == nil)
        #expect(WorkGraphPresentation.transcriptRoute(for: classify, computerKey: "computer-1") == nil)
    }

    @Test func aStepUsesItsHarnessRatherThanItsRunner() throws {
        let json = #"{"runner":"agent-runner","harness":"opencode","session":"ses_step"}"#
        let ref = try JSONDecoder().decode(WorkGraphSessionRef.self, from: Data(json.utf8))
        let node = WorkGraphNode(id: "n", kind: "seat", label: "Seat", state: .done, session: ref)
        #expect(WorkTranscriptRoute.opens(runner: ref.runner, harness: ref.harness))
        #expect(WorkGraphPresentation.transcriptRoute(for: node, computerKey: "computer")?.harness == "opencode")
        let legacy = WorkGraphSessionRef(runner: "broca", session: "old")
        let oldNode = WorkGraphNode(id: "old", kind: "seat", label: "Seat", state: .done, session: legacy)
        #expect(WorkGraphPresentation.transcriptRoute(for: oldNode, computerKey: nil)?.harness == "broca")
    }
}
