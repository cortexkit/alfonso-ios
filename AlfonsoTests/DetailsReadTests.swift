import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct DetailsReadTests {
    @Test func aTemporaryModelDoesNotReplaceThePlanOrOutliveTheRound() async throws {
        let plan = try JSONDecoder().decode(AgentDetailsPage.self, from: Data(#"""
            {"timeline":{"events":[]},"runnerHarness":"opencode",
             "runnerHeadModel":{"model":"claude-opus-5-5","provider":"anthropic"}}
            """#.utf8))
        let state = ChatReadPresentation()
        let (screen, _) = try Self.planHeaderFixture(.setup, readPresentation: state) { _ in plan }
        try await Self.withWindow(screen) { window in
            defer { screen.setSceneState(.background) }
            let normal = ["Alfonso", "Claude Opus 5.5 · Anthropic"]
            let active = normal + ["Claude Opus 4.8 is answering for now"]
            try #require(await WatchTestSupport.eventually { Self.headerWords(screen, in: window) == normal })
            let round = ModelFallbackRound(requested: "anthropic/claude-opus-5-5", answered: "anthropic/claude-opus-4-8", refusal: .bio)
            state.acceptHead(round)
            try #require(await WatchTestSupport.eventually { Self.headerWords(screen, in: window) == active })
            screen.selectTab(.context)
            let message = "Claude Opus 4.8 is answering for now. Claude Opus 5.5 refused a request. The plan hasn't changed."
            try await Self.waitFor(message, in: window)
            #expect(Self.headerWords(screen, in: window) == active)
            let slowRead = state.headRevision
            state.acceptHead(nil)
            state.acceptHead(round, ifUnchangedSince: slowRead)
            try #require(await WatchTestSupport.eventually { Self.headerWords(screen, in: window) == normal })
            #expect(!Self.labels(in: window).contains(message))
        }
    }

    @Test func headerKeepsThePlanModelAfterContextLoadsSteps() async throws {
        let plan = try JSONDecoder().decode(AgentDetailsPage.self, from: Data(#"""
            {"timeline":{"events":[]},"runnerHarness":"opencode",
             "runnerHeadModel":{"model":"claude-opus-5-5","provider":"anthropic"}}
            """#.utf8))
        var reads: [String] = []
        let (screen, steps) = try Self.planHeaderFixture(.setup) { id in
            reads.append(id)
            return plan
        }
        try await Self.withWindow(screen) { window in
            defer { screen.setSceneState(.background) }
            let expected = ["Alfonso", "Claude Opus 5.5 · Anthropic"]
            try #require(await WatchTestSupport.eventually { Self.headerWords(screen, in: window) == expected })
            #expect(steps.steps.isEmpty)

            screen.selectTab(.context)
            try await Self.requireUsageStep(steps, on: screen, in: window)
            #expect(Self.headerWords(screen, in: window) == expected, "The Context header should still name the plan's model")
            #expect(reads == ["fixture"], "A warm switch to Context should reuse the plan")

            screen.selectTab(.team)
            #expect(Self.headerWords(screen, in: window) == expected, "Loaded steps should not change the Team header either")
        }
    }

    @Test func coldContextReadsTheAppliedPlanWhileUsageStepsLoad() async throws {
        let plan = try JSONDecoder().decode(AgentDetailsPage.self, from: Data(#"""
            {"timeline":{"events":[]},"runnerHarness":"opencode","pendingPlanChanges":1,
             "runnerHeadModel":{"model":"gpt-6.1-sol","provider":"openai"},
             "appliedRunnerHeadModel":{"model":"claude-opus-5-5","provider":"anthropic"}}
            """#.utf8))
        let (release, continuation) = AsyncStream<Void>.makeStream()
        var reads: [String] = []
        let (screen, steps) = try Self.planHeaderFixture(.context) { id in
            reads.append(id)
            for await _ in release {}
            return plan
        }
        defer { continuation.finish() }
        try await Self.withWindow(screen) { window in
            defer { screen.setSceneState(.background) }
            try await Self.requireUsageStep(steps, on: screen, in: window)
            #expect(Self.headerWords(screen, in: window) == ["Alfonso"])

            continuation.finish()
            try #require(await WatchTestSupport.eventually {
                Self.headerWords(screen, in: window) == ["Alfonso", "Claude Opus 5.5 · Anthropic"]
            }, "A cold Context header should show the applied plan after its read completes")
            #expect(reads == ["fixture"])
        }
    }

    @Test func coldContextDoesNotUseTheStepModelWhenThePlanHasNoModel() async throws {
        let plan = try JSONDecoder().decode(AgentDetailsPage.self, from: Data(#"""
            {"timeline":{"events":[]},"runnerHarness":"opencode"}
            """#.utf8))
        var reads: [String] = []
        let (screen, steps) = try Self.planHeaderFixture(.context) { id in
            reads.append(id)
            return plan
        }
        try await Self.withWindow(screen) { window in
            defer { screen.setSceneState(.background) }
            try await Self.requireUsageStep(steps, on: screen, in: window)
            try #require(await WatchTestSupport.eventually { reads == ["fixture"] })
            #expect(Self.headerWords(screen, in: window) == ["Alfonso"])

            screen.setSceneState(.foregroundInactive)
            screen.setSceneState(.foregroundActive)
            await WatchTestSupport.settle()
            #expect(reads == ["fixture"], "A reply without a model should not trigger another plan read")
        }
    }

    @Test func deniedContextDoesNotReadThePlan() async throws {
        let refusal = ChatReadPresentation()
        refusal.isDenied = true
        var reads: [String] = []
        let (screen, _) = try Self.planHeaderFixture(.context, readPresentation: refusal) { id in
            reads.append(id)
            return nil
        }
        try await Self.withWindow(screen) { window in
            defer { screen.setSceneState(.background) }
            try #require(await WatchTestSupport.eventually { Self.headerWords(screen, in: window) == ["Alfonso"] })
            await WatchTestSupport.settle()
            #expect(reads.isEmpty)
            #expect(!screen.isReadingForTesting)
        }
    }

    private static func planHeaderFixture(
        _ tab: DetailsTab, readPresentation: ChatReadPresentation? = nil,
        read: @escaping @MainActor (String) async throws -> AgentDetailsPage?
    ) throws -> (DetailsScreen, SessionCacheSteps) {
        let current = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId":"fixture","displayName":"Alfonso"}
            """#.utf8))
        let source = AgentPageSource(row: current, client: DetailsUITestComputer())
        let usage = MagicContextFakeClient()
        usage.script(.usageCacheSteps, [.reply(Data(#"""
            {"harness":"opencode","session":"sample","steps":[
                {"step_ref":"reply","occurred_at_ms":1800000000000,"cursor":1,"prompt":1000,
                 "verdict":"stable","prompt_dropped":false,"model":"claude-opus-4-8","provider":"anthropic"}]}
            """#.utf8))])
        usage.script(.usageStepsRead, [.reply(Data(#"{"rows":[],"next":null,"through":"c0000001"}"#.utf8))])
        let steps = SessionCacheSteps(client: usage, harness: "opencode", session: "sample")
        let context = SessionContextReads(client: usage, runnerProvider: { nil }, harness: "opencode", session: "sample")
        let route = DetailsRoute(computerKey: nil, harness: "opencode", session: "sample",
                                 agentName: "Alfonso", tint: .neutral, agentID: current.id, requestedTab: tab)
        let screen = DetailsScreen(route: route, steps: steps, context: context, sceneState: .foregroundActive,
                                   readPresentation: readPresentation,
                                   agents: DetailsAgents(source: source, fleet: [current], face: { _ in nil }, read: read))
        return (screen, steps)
    }

    private static func headerWords(_ screen: DetailsScreen, in window: UIWindow) -> [String] {
        window.layoutIfNeeded()
        guard let cell = screen.list.cellForItem(at: IndexPath(item: 0, section: 0)) else { return [] }
        return Self.labels(in: cell.contentView)
    }

    private static func requireUsageStep(_ steps: SessionCacheSteps, on screen: DetailsScreen, in window: UIWindow) async throws {
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return AgentDetailsTestPage.labels(in: screen.view).contains { $0.text == "STEPS" }
        })
        try #require(steps.steps.map(\.model) == ["claude-opus-4-8"])
    }

    @Test(arguments: ["operator_carrier_required", "agent_not_found", "invalid_request"])
    func refusalKeepsFleetFactsAndUsesOnlyTheAppsWords(_ code: String) async throws {
        let client = DetailsUITestComputer()
        let current = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId":"cto","displayName":"CTO","seat":"workspace_head","workspace":{"id":"ocean","name":"Ocean Lab"}}
            """#.utf8))
        let source = AgentPageSource(row: current, client: client)
        let route = DetailsRoute(computerKey: nil, harness: "opencode", session: "sample",
                                 agentName: "CTO", tint: .neutral, agentID: current.id)
        let reply = try Self.refusal(code)
        var didRead = false
        let screen = DetailsScreen(route: route, steps: nil, context: nil, sceneState: .foregroundActive,
                                   agents: DetailsAgents(source: source, fleet: [current], face: { _ in nil }, read: { _ in
            defer { didRead = true }
            let data = try FedManagementClient.decodeReply(body: reply, method: FedOperation.agentDetails.rawValue)
            return try JSONDecoder().decode(AgentDetailsPage.self, from: data)
        }))
        try await Self.withWindow(screen, style: .unspecified, category: nil) { window in
            try #require(await WatchTestSupport.eventually { didRead })
            await WatchTestSupport.settle()
            window.layoutIfNeeded()
            let labels = AgentDetailsTestPage.labels(in: screen.view).compactMap(\.text)
            #expect(labels.contains("Workspace memory"))
            #expect(labels.filter { $0 == "The details could not be read yet." }.count == (code == "invalid_request" ? 1 : 0))
            #expect(!labels.contains { $0.contains(code) || $0.contains("From the server") })
        }
    }

    @Test func refusedConfigurationKeepsMadeOfWithoutShowingTheCode() async throws {
        let client = DetailsConfigurationTestComputer(.refused)
        let screen = try Self.setup(client)
        try await Self.withWindow(screen) { window in
            try await Self.waitFor("Studio refused this read.", in: window)
            let labels = Self.labels(in: window)
            #expect(labels.contains("Made of"))
            #expect(labels.contains("Persona"))
            #expect(labels.contains("Magic Context"))
            #expect(!labels.contains { $0.contains("operator_carrier_required") })
            #expect(!labels.contains("Network timeout from the server"))
            #expect(Self.button("Made of", in: window) == nil)
            #expect(Self.button("Details", in: window) == nil)
            #expect(Self.button("Try again", in: window) != nil)
        }
    }

    @Test func unreachableConfigurationKeepsMadeOf() async throws {
        let screen = try Self.setup(DetailsConfigurationTestComputer(.unreachable))
        try await Self.withWindow(screen) { window in
            try await Self.waitFor("Studio isn't answering.", in: window)
            #expect(Self.labels(in: window).contains("Made of"))
            #expect(Self.button("Details", in: window) == nil)
        }
    }

    @Test func unreadableConfigurationKeepsMadeOf() async throws {
        let screen = try Self.setup(DetailsConfigurationTestComputer(.unreadable))
        try await Self.withWindow(screen) { window in
            try await Self.waitFor("The computer's reply couldn't be read.", in: window)
            #expect(Self.labels(in: window).contains("Made of"))
            #expect(Self.button("Details", in: window) == nil)
        }
    }

    @Test func catalogChangeReadsConfigurationWhenItBecomesOffered() async throws {
        let client = DetailsConfigurationTestComputer(.ready, offered: false)
        let screen = try Self.setup(client)
        try await Self.withWindow(screen) { window in
            try #require(await WatchTestSupport.eventually { await client.availabilityChecks > 0 })
            #expect(await client.reads == 0)
            #expect(!Self.labels(in: window).contains("Made of"))
            await client.setOffered(true)
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return Self.button("Made of", in: window) != nil
            }, "A catalog change should turn the hidden row into the normal Made of button.")
            #expect(await client.reads == 1)

            await client.setOffered(false)
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return !Self.labels(in: window).contains("Made of")
            })
            #expect(await client.reads == 1)
        }
    }

    @Test func tryAgainReadsConfigurationAndRestoresTheNormalRow() async throws {
        let client = DetailsConfigurationTestComputer(.refused)
        let screen = try Self.setup(client)
        try await Self.withWindow(screen) { window in
            try await Self.waitFor("Studio refused this read.", in: window)
            #expect(await client.reads == 1)
            await client.setReply(.ready)
            try #require(Self.button("Try again", in: window)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually {
                window.layoutIfNeeded()
                return Self.button("Made of", in: window) != nil
            })
            #expect(await client.reads == 2)
            #expect(Self.button("Try again", in: window) == nil)
            #expect(Self.button("Details", in: window) == nil)
            #expect(!Self.labels(in: window).contains("Studio refused this read."))
        }
    }

    @Test func configurationOpenedFromDetailsDiscardsAReadFromTheOldComputer() async throws {
        let client = DetailsConfigurationTestComputer(.ready)
        let screen = try Self.setup(client)
        let originalTarget = try #require(screen.configurationTarget?())
        var target: (ConfigurationClient, ConfigurationModel.Agent)? = originalTarget
        screen.configurationTarget = { target }
        let gate = ConfigurationReplyGate()
        defer { gate.release() }

        try await Self.withWindow(screen) { window in
            try #require(await WatchTestSupport.eventually { Self.button("Made of", in: window) != nil })
            let late = Data(#"{"revision":99,"persona":{"id":"mc"},"capabilities":[],"flows":[]}"#.utf8)
            await client.holdConfigurationRead(gate, body: late)
            try #require(Self.button("Made of", in: window)).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { await client.reads == 2 })
            let navigation = try #require(screen.presentedViewController as? UINavigationController)
            let page = try #require(navigation.topViewController as? ConfigurationPage)
            defer { page.model.stop() }
            #expect(page.model.snapshot?.revision == 1)

            let replacement = DetailsConfigurationTestComputer(.ready, computerID: "another-computer")
            target = (.init(management: replacement), originalTarget.1)
            gate.release()
            try #require(await WatchTestSupport.eventually { page.model.moving })
            #expect(page.model.snapshot?.revision == 1)
            #expect(!page.model.canSave)
            #expect(await replacement.reads == 0)
            await withCheckedContinuation { done in navigation.dismiss(animated: false) { done.resume() } }
        }
    }

    @Test(.enabled(if: TestRenders.isEnabled))
    func renderConfigurationRefusalOnPhone() async throws {
        let output = try #require(try TestRenders.folder("made-of-failure"))
        let variants: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", .light, .large), ("dark", .dark, .large),
            ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
        ]
        for (name, style, category) in variants {
            let screen = try Self.setup(DetailsConfigurationTestComputer(.refused))
            try await Self.withWindow(screen, style: style, category: category) { window in
                try #require(window.traitCollection.userInterfaceIdiom == .phone)
                try await Self.waitFor("Studio refused this read.", in: window)
                let retry = try #require(Self.button("Try again", in: window))
                #expect(window.bounds.contains(retry.convert(retry.bounds, to: window)))
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true
                format.scale = window.traitCollection.displayScale
                let picture = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                try #require(picture.pngData()).write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
            }
        }
    }

    private static func setup(_ client: DetailsConfigurationTestComputer) throws -> DetailsScreen {
        let current = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
            {"agentId":"mc","displayName":"MC","seat":"workspace_head","workspace":{"id":"ocean","name":"Ocean Lab"}}
            """#.utf8))
        let source = AgentPageSource(row: current, client: DetailsUITestComputer(), computerName: "Studio")
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: Data(#"""
            {"persona":{"title":"Magic Context","source":{"kind":"builtin"}},"timeline":{"events":[]}}
            """#.utf8))
        let screen = DetailsScreen(route: .init(computerKey: client.computerID, harness: "opencode", session: "sample",
                                                agentName: "MC", tint: .neutral, agentID: current.id, requestedTab: .setup),
                                   steps: nil, context: nil, sceneState: .foregroundActive,
                                   agents: DetailsAgents(source: source, fleet: [current], face: { _ in nil }, read: { _ in page }))
        screen.configurationTarget = { (ConfigurationClient(management: client),
                                        .init(id: current.id, name: "MC", computer: "Studio", elsewhere: false)) }
        return screen
    }

    private static func withWindow(_ screen: DetailsScreen, style: UIUserInterfaceStyle = .light,
                                   category: UIContentSizeCategory? = .large,
                                   body: @MainActor (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { screen }) { window, _ in
            try await body(window)
        }
    }

    private static func labels(in view: UIView) -> [String] {
        AgentDetailsTestPage.labels(in: view).compactMap(\.text)
    }

    private static func button(_ title: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityLabel == title { return button }
        return view.subviews.lazy.compactMap { button(title, in: $0) }.first
    }

    private static func waitFor(_ text: String, in window: UIWindow) async throws {
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return labels(in: window).contains(text)
        }, "Expected a visible label: \(text)")
    }

    private static func refusal(_ code: String) throws -> Data {
        if code == "operator_carrier_required" {
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/agent-details-v1/refused-non-operator.json")
            let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
            return try JSONSerialization.data(withJSONObject: try #require(object["reply"]))
        }
        return try JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": "From the server"]])
    }
}

private actor DetailsConfigurationTestComputer: ManagementCatalogSource {
    enum Reply { case refused, unreachable, unreadable, ready }

    nonisolated let computerID: String?
    private var reply: Reply
    private var offered: Bool
    private let events: AsyncStream<Void>
    private let changes: AsyncStream<Void>.Continuation
    private(set) var availabilityChecks = 0
    private(set) var reads = 0
    private var heldRead: (ConfigurationReplyGate, Data)?

    init(_ reply: Reply, offered: Bool = true, computerID: String = "studio") {
        self.reply = reply
        self.offered = offered
        self.computerID = computerID
        (events, changes) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func setReply(_ reply: Reply) { self.reply = reply }
    func holdConfigurationRead(_ gate: ConfigurationReplyGate, body: Data) { heldRead = (gate, body) }

    func setOffered(_ offered: Bool) {
        self.offered = offered
        changes.yield()
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) -> AsyncStream<Void> {
        guard includeCatalogChanges else { return AsyncStream { $0.yield(); $0.finish() } }
        changes.yield()
        return events
    }

    func isOperationAvailable(_ method: String) -> Bool {
        guard method == FedOperation.agentConfiguration.rawValue else { return false }
        availabilityChecks += 1
        return offered
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.agentConfiguration.rawValue)
        #expect(params["agentId"] as? String == "mc")
        reads += 1
        if let (gate, body) = heldRead {
            heldRead = nil
            await gate.wait()
            return body
        }
        switch reply {
        case .refused: throw FedFailure.moduleError(code: "operator_carrier_required", message: "Network timeout from the server")
        case .unreachable: throw FedFailure.disconnected
        case .unreadable: return Data(#"{"persona":null}"#.utf8)
        case .ready: return Data(#"{"revision":1,"persona":{"id":"mc"},"capabilities":[],"skills":[],"flows":[]}"#.utf8)
        }
    }
}
