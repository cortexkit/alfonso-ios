import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

extension EngineTests {
    @Suite("Occipital scheduling")
    struct EngineSchedulingTests {
        private final class MetricsObservations: @unchecked Sendable {
            private let lock = NSLock()
            private let ready = DispatchSemaphore(value: 0)
            private var creations = 0
            private var callbacks = 0
            private var onMain = false

            func make() -> any OccipitalMetricsProvider {
                lock.lock()
                creations += 1
                onMain = onMain || Thread.isMainThread
                if creations == 2 {
                    ready.signal()
                    ready.signal()
                }
                lock.unlock()
                return Metrics(owner: self)
            }

            func called() {
                lock.lock()
                callbacks += 1
                onMain = onMain || Thread.isMainThread
                lock.unlock()
            }

            func snapshot() -> (creations: Int, callbacks: Int, onMain: Bool) {
                lock.lock()
                defer { lock.unlock() }
                return (creations, callbacks, onMain)
            }

            private final class Metrics: OccipitalMetricsProvider {
                let owner: MetricsObservations
                private var waited = false

                init(owner: MetricsObservations) { self.owner = owner }

                private func observe() {
                    if !waited {
                        waited = true
                        _ = owner.ready.wait(timeout: .now() + 1)
                    }
                    owner.called()
                }

                func lineHeight(style: OccipitalTextStyle) -> Double { observe(); return 20 }
                func height(text: String, style: OccipitalTextStyle, width: Double, maxLines: Int?) -> Double { observe(); return 20 }
                func width(text: String, style: OccipitalTextStyle) -> Double { observe(); return Double(text.utf8.count) }
            }
        }

        @Test func metricsAreCreatedAndCalledOnEachWorker() async {
            let engine = OccipitalEngine.shared
            let observations = MetricsObservations()
            await engine.setMetricsProvider { observations.make() }
            let request = OccipitalRequest.measureTree(
                tree: "{\"m\":\"root\",\"k\":[{\"c\":\"Badge\",\"p\":{},\"k\":[{\"t\":\"é\"}]}]}",
                layout: "{\"width\":\"320\",\"content_size_category\":\"large\",\"network\":\"unknown\",\"placement\":\"row\"}"
            )
            // This is about where metrics are made and called. On a busy
            // machine two workers can take longer to start than a preparation
            // may last, and the second one's result would be a timeout.
            let results = await OccipitalEngine.$deadlinesOffForTesting.withValue(true) {
                async let first = engine.prepare(request)
                async let second = engine.prepare(request)
                return await [first, second]
            }
            await engine.setMetricsProvider { OccipitalFixedMetrics() }
            #expect(results.allSatisfy { $0.legacyReason == nil })
            #expect(results[0].calls == results[1].calls)
            #expect(observations.snapshot().creations == 2)
            #expect(observations.snapshot().callbacks > 0)
            #expect(!observations.snapshot().onMain)
        }

        private final class Occupancy: @unchecked Sendable {
            private let lock = NSLock()
            private var starts = 0
            private var finishes = 0
            private var mainThread = false
            let release = DispatchSemaphore(value: 0)

            func block() {
                lock.lock()
                starts += 1
                mainThread = mainThread || Thread.isMainThread
                lock.unlock()
                release.wait()
                lock.lock()
                finishes += 1
                lock.unlock()
            }

            func snapshot() -> (starts: Int, finishes: Int, mainThread: Bool) {
                lock.lock()
                defer { lock.unlock() }
                return (starts, finishes, mainThread)
            }
        }

        @Test func timeoutDoesNotFreeEitherWorker() async throws {
            let engine = OccipitalEngine.shared
            let occupancy = Occupancy()
            defer {
                occupancy.release.signal()
                occupancy.release.signal()
            }
            let began = ContinuousClock.now
            let first = Task { await engine.exerciseWorker { occupancy.block() } }
            let second = Task { await engine.exerciseWorker { occupancy.block() } }
            let startLimit = began.advanced(by: .seconds(15))
            while occupancy.snapshot().starts < 2 && ContinuousClock.now < startLimit {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(occupancy.snapshot().starts == 2)
            let firstResult = await first.value
            let secondResult = await second.value
            #expect(firstResult.legacyReason == .timeout)
            #expect(secondResult.legacyReason == .timeout)
            #expect(began.duration(to: .now) < OccipitalEngine.preparationBudget + .milliseconds(1_750))
            #expect(!occupancy.snapshot().mainThread)

            // The main actor can still run while both synchronous calls occupy
            // their workers. A third preparation expires without starting.
            let heartbeat = await MainActor.run { Thread.isMainThread }
            #expect(heartbeat)
            let third = await engine.exerciseWorker { occupancy.block() }
            #expect(third.legacyReason == .timeout)
            #expect(occupancy.snapshot().starts == 2)
            occupancy.release.signal()
            occupancy.release.signal()
            let finishLimit = ContinuousClock.now.advanced(by: .seconds(15))
            while occupancy.snapshot().finishes < 2 && ContinuousClock.now < finishLimit {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(occupancy.snapshot().finishes == 2)

            // An unbudgeted scope opening waits for an actual completion. It
            // verifies that the pool accepts work after the slow calls return.
            guard case .ready(let scope) = await engine.openChat() else {
                Issue.record("Workers did not recover after their calls returned")
                return
            }
            await engine.closeChat(scope)
        }

        @Test func chatScopesAreIndependentAndClosePermanently() async throws {
            let engine = OccipitalEngine.shared
            guard case .ready(let first) = await engine.openChat(),
                  case .ready(let second) = await engine.openChat() else {
                Issue.record("Could not open chat scopes")
                return
            }
            #expect(first != second)
            await engine.closeChat(first)
            let vector = try EngineFixtures.vector("reply-16.08-reply-test-run-one-shot.json")
            let request = try vector.operation()
            let closed = await engine.prepare(request, in: first)
            #expect(closed.legacyReason == .closedChat)
            let live = await engine.prepare(request, in: second)
            #expect(live.legacyReason == nil)
            #expect(live.calls.count == 5)
            await engine.closeChat(second)
        }

        @Test func libraryFailuresChooseLegacyWithoutCrashing() async {
            let layout = "{\"width\":\"320\",\"content_size_category\":\"large\",\"network\":\"unknown\",\"placement\":\"row\"}"
            let invalid = await OccipitalEngine.shared.prepare(.measureTree(tree: "{}", layout: layout))
            #expect(invalid.legacyReason == .library(.invalidArgument))
            let unmeasurable = await OccipitalEngine.shared.prepare(.measureTree(
                tree: "{\"m\":\"root\",\"k\":[{\"c\":\"NotACatalogComponent\",\"p\":{},\"k\":[]}]}", layout: layout
            ))
            #expect(unmeasurable.legacyReason == .library(.measureError))
            for status in [OccipitalStatus.panic, .internalError, .measureError] {
                let outcome = OccipitalExecution(calls: [OccipitalCall(status: status, response: nil)])
                #expect(outcome.legacyReason == .library(status))
            }
        }
    }
}
