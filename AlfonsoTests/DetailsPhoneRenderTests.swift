import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct DetailsPhoneRenderTests {
    /// The approved pictures stand in a folder that isn't public, so a checkout from GitHub doesn't have them.
    private nonisolated static let approved = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".cortexkit/internal-docs/designs/2026-12-05-hiring-phone")

    @Test(.enabled(if: TestRenders.isEnabled && FileManager.default.fileExists(atPath: approved.path)))
    func renderApprovedDetailsAndAlfonsoPage() async throws {
        let output = try #require(try TestRenders.folder("details"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = try #require(scene.keyWindow)
        let bounds = scene.effectiveGeometry.coordinateSpace.bounds
        try #require(bounds.size == CGSize(width: 402, height: 874), "Use the 402 × 874 point pool iPhone.")
        let window = UIWindow(windowScene: scene)
        window.frame = bounds
        defer { window.isHidden = true; window.rootViewController = nil; previous.makeKey() }

        let story = try await DetailsPhoneStory.make()
        for plate in Plate.allCases {
            for variant in plate.variants {
                window.overrideUserInterfaceStyle = variant == .dark ? .dark : .light
                window.traitOverrides.preferredContentSizeCategory = variant == .largest ? .accessibilityExtraExtraExtraLarge : .large
                let ready: () -> Bool
                let root: UIViewController
                var provider: DetailsPhoneStory.AlfonsoPages? = nil
                if plate == .alfonsoPage {
                    let pages = try await story.alfonsoPages()
                    provider = pages
                    root = story.home(pages: pages)
                    ready = { pages.page.preparationSettled && pages.page.rowIDs.contains(.tabs) }
                } else {
                    let details = try await story.details(plate)
                    root = details
                    ready = {
                        if plate == .setup {
                            return Self.buttons(in: details.view).contains { $0.accessibilityLabel == HarnessMoveWords.open }
                        }
                        return AgentDetailsTestPage.labels(in: details.view).contains { $0.text == plate.expected }
                    }
                }
                window.rootViewController = root
                window.makeKeyAndVisible()
                (root as? HomeViewController)?.openDetails("MC")
                try #require(await WatchTestSupport.eventually {
                    window.layoutIfNeeded()
                    return ready()
                }, "The \(plate.rawValue) page didn't reach its rendered state.")
                if plate == .alfonsoPage {
                    #expect(!Self.buttons(in: root.view).contains { $0.accessibilityLabel == HarnessMoveWords.open })
                }
                if [.team, .hire, .workspace].contains(plate), variant != .largest {
                    #expect(AgentDetailsTestPage.labels(in: root.view).contains { $0.text == "Change it on Studio." })
                }
                try await Task.sleep(for: .milliseconds(260))
                try withExtendedLifetime(provider) {
                    try write(window, beside: Self.approved, named: plate.rawValue + variant.suffix,
                              folder: output.appendingPathComponent(plate.rawValue, isDirectory: true))
                }
                (root as? DetailsScreen)?.setSceneState(.background)
            }
        }
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        (view as? UIButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }

    private func write(_ window: UIWindow, beside approved: URL, named name: String, folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let reference = approved.appendingPathComponent(name + ".png")
        try Data(contentsOf: reference).write(to: folder.appendingPathComponent(name + "-approved.png"))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent(name + "-actual.png"), options: .atomic)
    }

    fileprivate enum Plate: String, CaseIterable {
        case team = "01-details-team", hire = "12-hire-details", workspace = "13-workspace-head-details"
        case setup = "17-details-setup", context = "18-details-context", alfonsoPage = "19-alfonso-page"

        var variants: [Variant] {
            switch self {
            case .hire, .workspace: [.light, .dark, .largest]
            case .setup, .alfonsoPage: [.light, .dark]
            default: [.light]
            }
        }

        var expected: String? {
            switch self {
            case .team: "FONSOS IN THIS PROJECT"
            case .hire, .workspace: "Purpose"
            case .context: "STEPS"
            default: nil
            }
        }
    }

    fileprivate enum Variant {
        case light, dark, largest

        var suffix: String {
            switch self { case .light: ""; case .dark: "-dark"; case .largest: "-largest" }
        }
    }
}

@MainActor
private struct DetailsPhoneStory {
    private static let project = ["id": "magic-context", "name": "magic-context"]
    private static let workspace = ["id": "cortexkit", "name": "CortexKit"]
    private static let issues = "GitHub issues: reads each new one, answers the reporter, and brings fixes to MC."
    private static let cache = "Cache busts: finds why a prompt cache was rebuilt"
    private static let purpose = "Leads the engineering projects in the CortexKit workspace."
    private static let now = Date(timeIntervalSince1970: 1_796_428_800)
    private let fleet: [AgentFleetRow]
    private let pictures: [String: UIImage]
    private let computer: Computer

    static func make() async throws -> Self {
        let names = ["MC", "MC-ISSUES", "MC-CACHE", "CTO", "CEO", "ALF"]
        let roles: [[String: Any]] = [
            ["project": project, "reports_to": link("CTO")],
            ["project": project, "supervisorAgentId": "MC"],
            ["project": project, "supervisorAgentId": "MC"],
            ["seat": "workspace_head", "workspace": workspace, "reports_to": link("CEO")],
            ["seat": "workspace_head", "workspace": workspace],
            ["project": ["id": "prefrontal", "name": "prefrontal"], "reports_to": link("CTO")],
        ]
        let fleet = try zip(names, roles).map { name, fields in
            var row = fields
            row["agentId"] = name
            row["displayName"] = name
            row["activity"] = "idle"
            row["residence"] = ["harness": HarnessMoveWords.Harness.openCode.rawValue, "state": "active", "session": "story"]
            let data = try Computer.reply(.fleetStatus, row)
            return try JSONDecoder().decode(AgentFleetRow.self, from: data)
        }
        let replies: [[String: Any]] = [
            ["project": project, "reports_to": link("CTO")],
            ["project": project, "supervisorAgentId": "MC", "purpose": issues],
            ["project": project, "supervisorAgentId": "MC", "purpose": cache],
            ["seat": "workspace_head", "workspace": workspace, "reports_to": link("CEO"), "purpose": purpose,
             "reports": [link("MC"), link("ALF")]],
        ]
        let data = try zip(names, replies).map { name, fields in
            var reply = fields
            reply["timeline"] = ["events": []]
            reply["runnerHarness"] = HarnessMoveWords.Harness.openCode.rawValue
            reply["runnerModule"] = HarnessMoveWords.Harness.openCode.runner
            reply["runnerHeadModel"] = ["provider": "anthropic", "model": "claude-opus-5-5"]
            return (name, try Computer.reply(.agentDetails, reply))
        }
        var pictures: [String: UIImage] = [:]
        for name in names {
            let spec = AvatarStageCast.Seed(id: name, kind: .wildV4).creature()
            let avatar = ResolvedAgentAvatar(agentId: name, fingerprint: name,
                genome: Data(spec.genome).map { String(format: "%02x", $0) }.joined(), type: "creature.wild", version: 4)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await AvatarRenderer.shared.prepare([request])
            pictures[name] = try #require(AvatarRenderer.shared.cachedImage(request))
        }
        return Self(fleet: fleet, pictures: pictures, computer: Computer(details: Dictionary(uniqueKeysWithValues: data)))
    }

    private static func link(_ name: String) -> [String: String] { ["agent_id": name, "name": name] }

    private func source(_ name: String) throws -> AgentPageSource {
        let row = try #require(fleet.first { $0.id == name })
        let source = AgentPageSource(row: row, client: computer, computerName: "Studio")
        let picture = try #require(pictures[name])
        source.update(row: row, needsYou: [], creature: picture, tint: CreatureTint(picture: picture))
        return source
    }

    func details(_ plate: DetailsPhoneRenderTests.Plate) async throws -> DetailsScreen {
        let id = plate == .hire ? "MC-ISSUES" : plate == .workspace ? "CTO" : "MC"
        let source = try source(id)
        let tab: DetailsTab = plate == .setup ? .setup : plate == .context ? .context : .team
        let route = DetailsRoute(computerKey: nil, harness: HarnessMoveWords.Harness.openCode.rawValue, session: "story",
                                 runner: HarnessMoveWords.Harness.openCode.runner,
                                 agentName: id, tint: source.tint, agentID: id, requestedTab: tab)
        let context = plate == .context ? try await contextFixture() : nil
        return DetailsScreen(route: route, steps: context?.0, context: context?.1, sceneState: .foregroundActive,
                             now: { Self.now }, agents: DetailsAgents(source: source, fleet: fleet, face: { pictures[$0] },
                               read: { try await computer.agentDetails(agentId: $0, limit: 1) }), openAlfonso: { _ in })
    }

    func alfonsoPages() async throws -> AlfonsoPages {
        let source = try source("MC")
        await source.details.refresh()
        return AlfonsoPages(page: AgentDetailsPageController(source: source, preferences: AgentDetailsTestPage.preferences().0,
                                                            now: { Self.now }))
    }

    func home(pages: AlfonsoPages) -> HomeViewController {
        let home = HomeViewController(pageProvider: pages)
        home.loadViewIfNeeded()
        home.setFleet(fleet.prefix(3).map { row in
            DockItem(agentID: row.id, displayName: row.displayName ?? row.id, avatar: pictures[row.id], waitingCount: 0, isBlocking: false)
        }, focusedID: "MC", mainAgentID: "MC")
        home.setAttention(count: 0, showsBell: true)
        return home
    }

    private func contextFixture() async throws -> (SessionCacheSteps, SessionContextReads) {
        let client = MagicContextFakeClient()
        let harness = HarnessMoveWords.Harness.openCode.rawValue
        let chat = "story"
        let nowMs = Int64(Self.now.timeIntervalSince1970 * 1000)
        func step(_ ref: String, _ minutes: Int64, _ verdict: String, _ read: Int, _ write: Int, _ input: Int) -> [String: Any] {
            ["step_ref": ref, "occurred_at_ms": nowMs - minutes * 60_000, "verdict": verdict,
             "cache_read": read, "cache_write": write, "input": input, "output": 920,
             "prompt": read + write + input, "prompt_dropped": false,
             "provider": "anthropic", "model": "claude-opus-5-5", "cursor": 100 - minutes]
        }
        func script(_ operation: FedOperation, _ value: [String: Any]) throws {
            client.script(operation, [.reply(try Computer.reply(operation, value))])
        }
        try script(.usageCacheSteps, ["harness": harness, "session": chat, "earlier_steps": false, "undated_steps": 0, "steps": [
            step("step-1", 23, "cold_start", 0, 61_200, 400),
            step("step-2", 8, "bust", 18_000, 45_300, 600),
            step("step-3", 2, "stable", 63_900, 3_720, 380),
        ]])
        try script(.usageStepsRead, ["rows": [], "next": NSNull(), "through": "c0000110"])
        let parts = [("system_prompt", 8_100), ("tool_definitions", 14_400), ("memory", 4_300),
                     ("history_summaries", 11_800), ("history_raw", 16_200), ("tool_calls_results", 12_820),
                     ("last_user_message", 380)]
        try script(.sessionDataRead, ["state": "ready", "version": "1", "row": [
            "as_of": ["step_ref": "step-3", "at_ms": nowMs - 120_000], "managed": ["value": true],
            "total": ["tokens": 68_000, "source": "provider"], "context_window": ["tokens": 200_000, "source": "usage"],
            "parts": parts.map { ["part": $0.0, "tokens": $0.1, "estimate": false] }, "unattributed": 0,
        ]])
        let steps = SessionCacheSteps(client: client, harness: harness, session: chat)
        let context = SessionContextReads(client: client, runner: HarnessMoveWords.Harness.openCode.runner, harness: harness, session: chat)
        let following = Task { await steps.run() }
        defer { following.cancel() }
        for _ in 0..<200 where steps.state != .ready { try await Task.sleep(for: .milliseconds(5)) }
        try #require(steps.state == .ready)
        context.noteSteps(steps.steps)
        let reading = Task { await context.run() }
        defer { reading.cancel() }
        for _ in 0..<200 where context.breakdown == .loading { try await Task.sleep(for: .milliseconds(5)) }
        guard case .managed = context.breakdown else {
            Issue.record("Expected the fixture's managed context breakdown, got \(context.breakdown)")
            throw CocoaError(.fileReadCorruptFile)
        }
        return (steps, context)
    }

    final class AlfonsoPages: HomePageProviding {
        let page: AgentDetailsPageController
        init(page: AgentDetailsPageController) { self.page = page }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { UIViewController() }
        func detailsController(for agentID: String) -> UIViewController { page }
    }

    private struct Computer: ManagementClient {
        let details: [String: Data]

        func isOperationAvailable(_ method: String) async -> Bool {
            method == FedOperation.agentDetails.rawValue || method == FedOperation.agentSwitchHarness.rawValue
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == FedOperation.agentDetails.rawValue, let id = params["agentId"] as? String, let data = details[id] { return data }
            throw URLError(.unsupportedURL)
        }

        static func reply(_ operation: FedOperation, _ value: [String: Any]) throws -> Data {
            try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": value]),
                                                method: operation.rawValue)
        }
    }
}
