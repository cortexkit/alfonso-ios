import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Where a worker's transcript is read from, and which work opens one.
struct WorkTranscriptRoutingTests {
    /// Records the module each call names, nil for a call routed as usual.
    private actor RecordingRoutingClient: ModuleRoutingClient {
        private(set) var modules: [String: String?] = [:]
        private(set) var detailsHarness: String?
        private(set) var detailsSession: String?
        private(set) var chatHarness: String?
        private(set) var chatSession: String?

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            modules[method] = .some(nil)
            return Data("{}".utf8)
        }

        func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
            modules[method] = module
            if method == FedOperation.sessionDetails.rawValue {
                detailsHarness = params["harness"] as? String
                detailsSession = params["session"] as? String
            }
            return Data("{}".utf8)
        }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            modules[method] = .some(nil)
            throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
        }

        func watch(
            method: String, params: [String: any Sendable], module: String
        ) async throws -> any ManagementWatch {
            modules[method] = module
            if method == FedOperation.sessionChatWatch.rawValue {
                chatHarness = params["harness"] as? String
                chatSession = params["session"] as? String
            }
            throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported)
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            modules["available " + method] = .some(nil)
            return true
        }

        func isOperationAvailable(_ method: String, module: String) async -> Bool {
            modules["available " + method] = module
            return true
        }
    }

    private struct PlainClient: ManagementClient {
        func call(method: String, params: [String: any Sendable]) async throws -> Data { Data("{}".utf8) }
    }

    /// The chat, one whole message of it, details and media go to Occipital. A worker's
    /// reader cannot enqueue anywhere; non-chat reads keep their usual module.
    @Test func aSessionReaderSendsOnlyTheSessionReadsToOccipital() async throws {
        let base = RecordingRoutingClient()
        let reader = try #require(ModuleRoutedClient.sessionReader(over: base))
        _ = try await reader.call(method: FedOperation.sessionTranscriptPage.rawValue, params: [:])
        _ = try await reader.call(method: FedOperation.sessionChatRead.rawValue, params: [:])
        _ = try await reader.call(method: FedOperation.sessionDetails.rawValue, params: [:])
        _ = try? await reader.watch(method: FedOperation.sessionChatWatch.rawValue, params: [:])
        do {
            _ = try await reader.call(method: FedOperation.sessionEnqueueUserMessage.rawValue, params: [:])
            Issue.record("A worker reader forwarded an enqueue")
        } catch { #expect(SendFailureDisposition(error) == .notEnqueued) }
        _ = try await reader.call(method: FedOperation.sessionMedia.rawValue, params: [:])
        _ = try? await reader.watch(method: FedOperation.askWatchPendingForUser.rawValue, params: [:])
        _ = await reader.isOperationAvailable(FedOperation.sessionTranscriptPage.rawValue)
        #expect(await reader.isOperationAvailable(FedOperation.sessionEnqueueUserMessage.rawValue) == false)

        let occipital: String? = "occipital"
        let usual: String? = nil
        #expect(await base.modules == [
            FedOperation.sessionTranscriptPage.rawValue: occipital,
            FedOperation.sessionChatRead.rawValue: occipital,
            FedOperation.sessionDetails.rawValue: occipital,
            FedOperation.sessionChatWatch.rawValue: occipital,
            FedOperation.sessionMedia.rawValue: occipital,
            FedOperation.askWatchPendingForUser.rawValue: usual,
            "available " + FedOperation.sessionTranscriptPage.rawValue: occipital,
        ])
    }

    /// A client that can't name a module, such as a fixture, opens no
    /// transcript, so the work card shows no button rather than one that
    /// would read the session from the wrong module.
    @Test func aClientThatCannotRouteOpensNoTranscript() {
        #expect(ModuleRoutedClient.sessionReader(over: PlainClient()) == nil)
        #expect(ModuleRoutedClient.sessionReader(over: RecordingRoutingClient()) != nil)
    }

    @Test func onlyBrocaCanOmitTheHarness() {
        func entry(_ session: AgentWorkEntry.Session?) -> AgentWorkEntry {
            AgentWorkEntry(kind: "mason", id: "wi_1", title: "Build it", status: "running", model: nil,
                           startedAtMs: nil, endedAtMs: nil, score: nil, session: session)
        }
        #expect(WorkTranscriptRoute.opens(entry(.init(runner: "broca", session: "alfonso:bg_1"))))
        #expect(!WorkTranscriptRoute.opens(entry(.init(runner: "opencode", session: "ses_1"))))
        #expect(!WorkTranscriptRoute.opens(entry(nil)))
    }

    @Test(arguments: ["opencode2", "pi", "claude-code", "antigravity"])
    func workAndChartReadTheSameRegisteredChat(_ harness: String) async throws {
        let json = Data(#"{"runner":"thalamus-harness","harness":"\#(harness)","session":"worker-1"}"#.utf8)
        let session = try JSONDecoder().decode(AgentWorkEntry.Session.self, from: json)
        let entry = AgentWorkEntry(kind: "mason", id: "wi_1", title: "Job", status: "running", model: nil,
                                   startedAtMs: nil, endedAtMs: nil, score: nil, session: session)
        try #require(WorkTranscriptRoute.opens(entry))
        let work = WorkTranscriptRoute.workerSession(session, computerKey: "computer-A", title: entry.title)
        let chart = WorkGraphNode(id: "step", kind: "execution", label: "Job", state: .running,
                                  session: try JSONDecoder().decode(WorkGraphSessionRef.self, from: json))
        #expect(WorkGraphPresentation.step(chart, now: Date()).isTappable)
        let step = try #require(WorkGraphPresentation.transcriptRoute(for: chart, computerKey: "computer-A"))
        #expect(step == work)
        #expect(step.computerKey == "computer-A")
        let base = RecordingRoutingClient()
        let reader = try #require(ModuleRoutedClient.sessionReader(over: base))
        let chat = try ChatListFeed(client: reader, session: step.session, harness: step.harness)
        await chat.shows(.full)
        await chat.watch(true)
        #expect(await WatchTestSupport.eventually { await base.chatSession != nil })
        await chat.close()
        _ = try await session.details(using: reader)
        #expect(await base.chatHarness == harness)
        #expect(await base.chatSession == "worker-1")
        #expect(await base.detailsHarness == harness)
        #expect(await base.detailsSession == "worker-1")
        #expect(await base.modules[FedOperation.sessionChatWatch.rawValue] == "occipital")
        #expect(await base.modules[FedOperation.sessionDetails.rawValue] == "occipital")
    }

    @Test func aMissingOrUnsupportedWorkerReferenceOffersNeitherTap() {
        for ref in [AgentWorkEntry.Session(runner: "thalamus-harness", session: "worker-1"),
                    .init(runner: "thalamus-harness", session: "worker-1", harness: "unknown"),
                    .init(runner: "thalamus-harness", session: "worker-1", harness: "broca"),
                    .init(runner: "broca", session: "worker-1", harness: "pi"),
                    .init(runner: "thalamus-pi", session: "worker-1", harness: "claude-code"),
                    .init(runner: "thalamus-harness", session: "", harness: "pi"),
                    .init(runner: "unknown", session: "worker-1", harness: "antigravity")] {
            let entry = AgentWorkEntry(kind: "mason", id: "wi_1", title: "Job", status: "running", model: nil,
                                       startedAtMs: nil, endedAtMs: nil, score: nil, session: ref)
            #expect(!WorkTranscriptRoute.opens(entry))
            let node = WorkGraphNode(id: "n", kind: "seat", label: "Seat", state: .done,
                                     session: .init(runner: ref.runner, session: ref.session, harness: ref.harness))
            #expect(!WorkGraphPresentation.step(node, now: Date()).isTappable)
            #expect(WorkGraphPresentation.transcriptRoute(for: node, computerKey: "computer-A") == nil)
        }
    }

    @Test func anExecutionIDAloneIsNotARegisteredChat() throws {
        let json = #"{"kind":"mason","id":"wi_1","title":"Job","status":"running","executions":[{"runner":"thalamus-harness","harness":"pi","rawSession":"local","session":"worker-1","runIds":[]}]}"#
        let entry = try JSONDecoder().decode(AgentWorkEntry.self, from: Data(json.utf8))
        #expect(entry.executions?.first?.session == "worker-1")
        #expect(!WorkTranscriptRoute.opens(entry))
        #expect(WorkTranscriptRoute.opens(runner: "thalamus-pi", harness: "pi"))
        #expect(WorkTranscriptRoute.opens(runner: "opencode", harness: "opencode"))
    }

    @Test func distinctHarnessOpensWorkerTranscriptAndDetails() async throws {
        let json = #"{"runner":"agent-runner","harness":"opencode","session":"ses_worker"}"#
        let session = try JSONDecoder().decode(AgentWorkEntry.Session.self, from: Data(json.utf8))
        let entry = AgentWorkEntry(kind: "mason", id: "wi_1", title: "Build it", status: "running", model: nil,
                                   startedAtMs: nil, endedAtMs: nil, score: nil, session: session)
        #expect(WorkTranscriptRoute.opens(entry))
        let route = WorkTranscriptRoute.workerSession(session, computerKey: "computer", title: entry.title)
        #expect(route.harness == "opencode")
        #expect(route.session == "ses_worker")
        let base = RecordingRoutingClient()
        let reader = try #require(ModuleRoutedClient.sessionReader(over: base))
        _ = try await session.details(using: reader)
        #expect(await base.detailsHarness == "opencode")
        #expect(await base.detailsSession == "ses_worker")
        #expect(await base.modules[FedOperation.sessionDetails.rawValue] == "occipital")

        let legacy = try JSONDecoder().decode(AgentWorkEntry.Session.self, from: Data(#"{"runner":"broca","session":"old"}"#.utf8))
        #expect(WorkTranscriptRoute.workerSession(legacy, computerKey: nil, title: "Old").harness == "broca")
        #expect(WorkTranscriptRoute.opens(runner: "agent-runner", harness: "broca"))
        #expect(!WorkTranscriptRoute.opens(runner: "agent-runner", harness: "unknown"))
        #expect(!WorkTranscriptRoute.opens(runner: "agent-runner"))
    }

    /// The details page offers the transcript through the route, and home's
    /// stack opens that route; neither can be reached from a unit test, so
    /// this reads the sources.
    @Test func theDetailsPageAndHomeStackWireTheRoute() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let host = try String(contentsOf: root.appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        let rootView = try String(contentsOf: root.appendingPathComponent("Alfonso/Navigation/RootRouter.swift"), encoding: .utf8)
        #expect(host.contains("guard let route = self.transcriptRoute(for: entry, agentID: agentID) else { return nil }"))
        #expect(host.contains("return { pushTranscript(route) }"))
        #expect(rootView.contains("pushTranscript: { [weak self] in self?.open(.workTranscript($0)) },"))
        #expect(host.contains("guard WorkTranscriptRoute.opens(entry), let session = entry.session,"))
        #expect(host.contains("return WorkTranscriptRoute.workerSession("))
        #expect(host.contains("return { try await session.details(using: reader) }"))
        #expect(rootView.contains("case let .workTranscript(route)"))
        // Only the computer the route names reads the session; no other
        // computer's client stands in when that one is gone.
        #expect(rootView.contains("client: environment.computerClients.first { $0.computer.id == route.computerKey }?.client"))
    }
}

/// A worker's transcript is the chat screen with no message bar.
@MainActor
@Suite(.serialized)
struct WorkTranscriptScreenTests {
    /// The bar is hidden, the conversation runs down to the home indicator
    /// instead of stopping above a bar, and the jump-to-newest control stands
    /// where the bar would have started. The same screen with a bar is drawn
    /// beside it, so the test can't pass on a screen whose clearance is small
    /// for another reason.
    @Test func aReadOnlyTranscriptHasNoBarAndRunsToTheHomeIndicator() async throws {
        let readOnly = try makeScreen(readOnly: true)
        defer { readOnly.window.isHidden = true }
        let writable = try makeScreen(readOnly: false)
        defer { writable.window.isHidden = true }

        let hiddenField = try #require(descendant(of: ComposerTextField.self, in: readOnly.controller.view))
        let shownField = try #require(descendant(of: ComposerTextField.self, in: writable.controller.view))
        #expect(isHidden(hiddenField), "a read-only transcript showed its message bar")
        #expect(!isHidden(shownField), "setup: the writable screen's bar is hidden")

        let homeIndicator = readOnly.window.safeAreaInsets.bottom
        let expected = homeIndicator + TranscriptCollectionMetrics.edgePadding
        let readOnlyCollection = try #require(transcript(in: readOnly.controller.view))
        let writableCollection = try #require(transcript(in: writable.controller.view))
        let settled = await eventually {
            readOnly.window.layoutIfNeeded()
            writable.window.layoutIfNeeded()
            return abs(readOnlyCollection.contentInset.bottom - expected) < 0.5
                && writableCollection.contentInset.bottom > expected + 20
        }
        #expect(settled, """
            read-only clearance \(readOnlyCollection.contentInset.bottom), expected \(expected); \
            with a bar \(writableCollection.contentInset.bottom)
            """)

        // The control stack stands on the home indicator's inset.
        let stack = try #require(readOnly.controller.view.subviews.first { $0 is PassthroughStackView })
        let stackBottom = stack.convert(stack.bounds, to: nil).maxY
        let floor = readOnly.window.bounds.height - homeIndicator - ComposerMetrics.jumpControlSpacing
        #expect(abs(stackBottom - floor) < 0.5, "jump control stack ends at \(stackBottom), expected \(floor)")
    }

    // MARK: Fixture

    private struct Screen {
        let window: UIWindow
        let controller: AlfonChatViewController
    }

    /// Work long enough to scroll, so the conversation is on screen and its
    /// clearance is applied.
    private static var work: ChatListComputer {
        ChatListComputer((1...30).map { number in
            number.isMultiple(of: 3) ? .call("bash", message: number, input: ["command": "make step-\(number)"])
                : .passage("Worker step \(number), long enough to wrap onto a second line on a phone.", message: number)
        } + [.chat(isWorking: false)])
    }

    private func makeScreen(readOnly: Bool) throws -> Screen {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AlfonChatViewController(
            agentLabel: "Build it", session: "alfonso:bg_\(UUID().uuidString)", sender: ReadOnlyChatSender(),
            client: Self.work, harness: "broca", levelWiring: .fixture(),
            store: SentMessageStore(directory: directory.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: directory.appendingPathComponent("cache")),
            readOnly: readOnly)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to attach the fixture to")
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)
        window.layoutIfNeeded()
        return Screen(window: window, controller: controller)
    }

    private func isHidden(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current {
            if candidate.isHidden { return true }
            current = candidate.superview
        }
        return false
    }

    /// The conversation: the largest collection view on the screen.
    private func transcript(in root: UIView) -> UICollectionView? {
        all(UICollectionView.self, in: root).max { $0.bounds.height < $1.bounds.height }
    }

    private func all<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { all(type, in: $0) }
    }

    private func descendant<T: UIView>(of type: T.Type, in root: UIView) -> T? {
        all(type, in: root).first
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
