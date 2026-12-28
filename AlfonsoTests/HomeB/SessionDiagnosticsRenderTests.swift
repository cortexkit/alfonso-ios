import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The session details page over the real stores, fed by a client that
/// answers from Magic Context's published samples (edited to carry realistic
/// numbers) and a cache-steps history, drawn to PNG in light and dark for
/// review.
///
/// The PNGs are written only when `TEST_RUNNER_MOCK_RENDER_DIR` is set for the
/// run (the test process sees it as `MOCK_RENDER_DIR`), into that folder, as
/// `session-details-<case>-<light|dark>.png`. The page is hosted either way,
/// so a page that can't be built still fails.
@MainActor
@Suite(.serialized)
struct SessionDiagnosticsRenderTests {
    private static var renderDirectory: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static let route = DetailsRoute(
        computerKey: nil, harness: "opencode", session: "ses_0a1b2c3d4e5f6a7b8c9d", runner: "opencode",
        agentName: "Alfonso", tint: .neutral)

    // MARK: Data

    private static let now = Int64(Date().timeIntervalSince1970 * 1000)

    /// Seven steps, oldest first: two busts Magic Context explains, one it
    /// has no decision for, and steps that kept their cache.
    private static func history() throws -> MagicContextFakeClient.Answer {
        func step(_ ref: String, minutesAgo: Int64, verdict: String, read: Int64, write: Int64,
                  input: Int64, output: Int64, retention: Double?, dropped: Bool = false,
                  view: UInt64? = nil) -> [String: Any] {
            var row: [String: Any] = [
                "step_ref": ref, "occurred_at_ms": now - minutesAgo * 60_000, "verdict": verdict,
                "cache_read": read, "cache_write": write, "input": input, "output": output,
                "prompt": read + write + input, "prompt_dropped": dropped,
                "provider": "anthropic", "model": "claude-opus-4-1", "cursor": 100 - minutesAgo,
            ]
            if let retention { row["retention"] = retention }
            if let view { row["cause"] = "view_changed"; row["view_version"] = view }
            return row
        }
        let steps = [
            step("msg_01", minutesAgo: 52, verdict: "cold_start", read: 0, write: 98_300, input: 420, output: 1_210, retention: nil),
            step("msg_02", minutesAgo: 47, verdict: "stable", read: 98_300, write: 3_100, input: 380, output: 940, retention: 1.0),
            step("msg_03", minutesAgo: 31, verdict: "bust", read: 21_400, write: 84_200, input: 510, output: 2_030, retention: 0.21, view: 1),
            step("msg_04", minutesAgo: 28, verdict: "stable", read: 105_600, write: 4_800, input: 290, output: 610, retention: 0.998),
            step("msg_05", minutesAgo: 14, verdict: "full_bust", read: 0, write: 131_900, input: 640, output: 1_480, retention: 0.0,
                 dropped: true, view: 3),
            step("msg_06", minutesAgo: 9, verdict: "bust", read: 30_200, write: 108_000, input: 700, output: 820, retention: 0.22, view: 2),
            step("msg_07", minutesAgo: 2, verdict: "stable", read: 138_900, write: 8_700, input: 613, output: 1_090, retention: 0.999),
        ]
        let reply: [String: Any] = [
            "harness": "opencode", "session": route.session, "steps": steps,
            "earlier_steps": false, "undated_steps": 0,
        ]
        return .reply(try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": reply]),
            method: FedOperation.usageCacheSteps.rawValue))
    }

    private static func emptyFeed() throws -> MagicContextFakeClient.Answer {
        .reply(try FedManagementClient.decodeReply(
            body: Data(#"{"result":{"rows":[],"next":null,"through":"c0000110"}}"#.utf8),
            method: FedOperation.usageStepsRead.rawValue))
    }

    private static func answer(_ object: [String: Any], _ operation: FedOperation) throws -> MagicContextFakeClient.Answer {
        .reply(try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": object]), method: operation.rawValue))
    }

    /// The provider sample, with a measured context in place of its tiny one.
    private static func breakdown(totalSource: String, window: (Int64, String)?) throws -> MagicContextFakeClient.Answer {
        var response = try #require(
            MagicContextSamples.sample("session_data.read/token-breakdown-provider.json")["response"] as? [String: Any])
        var row = try #require(response["row"] as? [String: Any])
        let parts: [(String, Int64?, Bool, Int64?)] = [
            ("system_prompt", 9_120, false, nil), ("tool_definitions", 21_400, true, nil),
            ("memory", 6_300, true, 12), ("project_docs", 9_400, true, nil), ("user_profile", 800, true, nil),
            ("history_summaries", 18_500, true, nil), ("history_raw", 41_200, true, nil),
            ("tool_calls_results", 32_800, true, nil), ("last_user_message", nil, true, nil),
        ]
        row["parts"] = parts.map { name, tokens, estimate, count -> [String: Any] in
            var part: [String: Any] = ["part": name, "estimate": estimate, "tokens": tokens.map { $0 as Any } ?? NSNull()]
            if let count { part["count"] = count }
            return part
        }
        let total: Int64 = 148_213
        row["total"] = ["tokens": total, "source": totalSource]
        row["unattributed"] = total - parts.compactMap(\.1).reduce(0, +)
        row["context_window"] = window.map { ["tokens": $0.0, "source": $0.1] } ?? ["tokens": NSNull(), "source": NSNull()]
        row["as_of"] = ["step_ref": "msg_07", "at_ms": now - 2 * 60_000]
        response["row"] = row
        return try answer(response, .sessionDataRead)
    }

    /// Decisions for the first and third bust; none for the second.
    private static func reasons() throws -> MagicContextFakeClient.Answer {
        var response = try CacheWhyViewVectors.response()
        let template = try #require((response["decisions"] as? [[String: Any]])?.first)
        var idle = template
        idle["view_version"] = 1
        idle["cause"] = "cache_lost"
        idle["emergency"] = false
        idle["changes"] = ["model": NSNull(), "system_prompt": false, "tool_set": false]
        idle["dropped_count"] = 0
        var prompt = template
        prompt["view_version"] = 2
        prompt["cause"] = "execute"
        prompt["emergency"] = false
        prompt["changes"] = ["model": NSNull(), "system_prompt": true, "tool_set": true]
        prompt["dropped_count"] = 6
        prompt["dropped_tokens"] = 18_400
        response["decisions"] = [idle, prompt]
        response["missing"] = [3]
        return try answer(response, .contextCacheWhy)
    }

    private static func client(breakdown: MagicContextFakeClient.Answer,
                               why: MagicContextFakeClient.Answer) throws -> MagicContextFakeClient {
        let client = MagicContextFakeClient()
        client.script(.usageCacheSteps, [try history()])
        client.script(.usageStepsRead, [try emptyFeed()])
        client.script(.sessionDataRead, [breakdown])
        client.script(.contextCacheWhy, [why])
        return client
    }

    // MARK: Cases

    @Test func managedWithProviderTotalAndWindow() async throws {
        try await render("managed", client: Self.client(
            breakdown: Self.breakdown(totalSource: "provider", window: (200_000, "usage")), why: Self.reasons()))
    }

    @Test func estimatedTotalWithLearnedLimit() async throws {
        try await render("estimate", client: Self.client(
            breakdown: Self.breakdown(totalSource: "estimate", window: (180_000, "overflow")), why: Self.reasons()))
    }

    @Test func unmanagedSession() async throws {
        try await render("unmanaged", client: Self.client(
            breakdown: .reply(MagicContextSamples.reply(
                "session_data.read/token-breakdown-unmanaged.json", method: .sessionDataRead)),
            why: .reply(CacheWhyViewVectors.reply(versions: [], missing: [1, 2, 3]))))
    }

    @Test func modeThreeUnavailable() async throws {
        try await render("mode3-unavailable", client: Self.client(
            breakdown: .refusal(MagicContextSamples.refusal(
                MagicContextSamples.breakdownUnavailable, method: .sessionDataRead)),
            why: .reply(CacheWhyViewVectors.reply(versions: [], missing: [1, 2, 3]))))
    }

    // MARK: Drawing

    @Test func unavailableDetailsNameTheChatsComputer() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = DetailsScreen(route: Self.route, steps: nil, context: nil, computerName: "Studio")
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        #expect(Self.accessibleText(in: window).contains("Studio isn't paired with this phone any more."))
        #expect(DetailsScreen.unavailableText(.notPermitted, computer: "Studio") == "Studio doesn't share cache steps with this phone.")
    }

    @Test(arguments: [SessionRoute.occipital])
    func openDetailsKeepsStepsAndLoadingContextUntilRunnerConfirmation(routeKind: SessionRoute) async throws {
        let client = try Self.client(breakdown: Self.breakdown(totalSource: "provider", window: nil), why: Self.reasons())
        var route = Self.route
        route.runner = nil
        let confirmedRunner: String? = "thalamus-harness"
        let expectedRunner = "thalamus-harness"
        let registry = SessionRouteRegistry()
        let pending = SessionRouteBinding(computer: 0, harness: route.harness, session: route.session,
                                          route: routeKind, confirmedThisLaunch: false)
        registry.publish(pending, computerID: route.computerKey)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_900)
        window.rootViewController = DetailsScreen(route: route, client: client, routeRegistry: registry,
                                                             sceneState: .foregroundActive)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        try await settle { Self.accessibleText(in: window).contains("Reading what fills the context…") }
        let text = Self.accessibleText(in: window)
        #expect(text.contains("Read from cache"), "cache summary is still shown: \(text)")
        #expect(text.contains("Stable"), "the session's cache steps are still shown: \(text)")
        #expect(!text.contains("Unnamed computer isn't paired with this phone any more."))
        #expect(client.calls(.usageCacheSteps).count == 1)
        #expect(client.calls(.sessionDataRead).isEmpty)
        #expect(client.calls(.contextCacheWhy).isEmpty)

        registry.publish(pending.refreshed(with: .resolved(routeKind, runner: confirmedRunner)), computerID: route.computerKey)
        // The page reads two sections once the runner is known: what fills
        // the context, and the summarizer's progress. Each is read once,
        // naming the confirmed runner.
        func reads(_ section: String) -> [[String: Any]] {
            client.calls(.sessionDataRead).map(\.params).filter { $0["section"] as? String == section }
        }
        try await settle { reads("token_breakdown").count == 1 && reads("summarizer").count == 1 }
        #expect(client.calls(.sessionDataRead).count == 2)
        for section in ["token_breakdown", "summarizer"] {
            let read = try #require(reads(section).first)
            #expect(read["session"] as? [String: String] == [
                "runner": expectedRunner, "harness": route.harness, "session": route.session,
            ])
        }
    }

    private static func accessibleText(in view: UIView) -> String {
        view.layoutIfNeeded()
        var seen = Set<ObjectIdentifier>()
        func labels(_ element: NSObject) -> [String] {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return [] }
            if let view = element as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
            var result = element.accessibilityLabel.map { [$0] } ?? []
            if let view = element as? UIView { result += view.subviews.flatMap(labels) }
            let count = element.accessibilityElementCount()
            if count > 0 && count < 1_000 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject { result += labels(child) }
                }
            }
            return result
        }
        return labels(view).joined(separator: "\n")
    }

    /// Runs the page's two stores against `client` until both have answered,
    /// as the page's own task would while it is on screen, then draws the page
    /// over them. A window a test hosts reports no active scene phase, so the
    /// page's task doesn't start there by itself.
    private func render(_ name: String, client: MagicContextFakeClient) async throws {
        let steps = SessionCacheSteps(
            client: client, harness: Self.route.harness, session: Self.route.session,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        let context = SessionContextReads(
            client: client, runner: "opencode", harness: Self.route.harness, session: Self.route.session)
        let following = Task { await steps.run() }
        defer { following.cancel() }
        try await settle { steps.state == .ready }
        context.noteSteps(steps.steps)
        let reading = Task { await context.run() }
        defer { reading.cancel() }
        try await settle { context.breakdown != .loading && client.calls(.contextCacheWhy).count >= 1 }
        try await Task.sleep(for: .milliseconds(100))
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await draw(
                DetailsScreen(route: Self.route, steps: steps, context: context),
                name: "\(name)-\(style == .dark ? "dark" : "light")", style: style)
        }
    }

    private func settle(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("the page's stores never answered")
    }

    private func draw(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle,
                      width: CGFloat? = nil, height: CGFloat = 1_900) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        frame.size.width = width ?? frame.size.width
        frame.size.height = height
        window.frame = frame
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.5))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        guard let directory = Self.renderDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("session-details-\(name).png")
        try data.write(to: url, options: .atomic)
        print("session details render: \(url.path)")
    }
}

extension SessionDiagnosticsRenderTests {
    @Test func anOversizedViewDoesNotBlockOtherViewsOrDrawAReason() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [try SessionContextReadsTestsHelpers.breakdownReply()])
        client.script(.contextCacheWhy, [.reply(try MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))])
        let store = SessionContextReads(client: client, runner: "opencode", harness: "opencode", session: "ses")
        var oversized = SessionContextReadsTestsHelpers.changedStep(1)
        oversized.viewVersion = UInt64.max
        oversized.stepRef = "oversized-version"
        let rows = [SessionContextReadsTestsHelpers.changedStep(1), oversized, SessionContextReadsTestsHelpers.changedStep(2)]
        store.noteSteps(rows)
        let reading = Task { await store.run() }
        defer { reading.cancel() }
        try await settle { store.reasons.count == 2 }
        #expect(client.calls(.contextCacheWhy).count == 1)
        #expect(client.calls(.contextCacheWhy).first?.params["views"] as? [UInt64] == [1, 2])
        #expect(store.reasons[UInt64.max] == nil)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 900)
        window.rootViewController = ChatSideCardTestHost(SessionStepsCard(steps: rows, reasons: store.reasons))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        var text = Self.accessibleText(in: window)
        #expect(text.contains("Context and Memory Manager built the history because the context was full."))
        #expect(text.contains("Context and Memory Manager built the history because a flush was requested."))
        window.rootViewController = ChatSideCardTestHost(SessionStepsCard(steps: [oversized], reasons: store.reasons))
        try await Task.sleep(for: .milliseconds(100))
        text = Self.accessibleText(in: window)
        #expect(text.contains("Context and Memory Manager rebuilt the history."))
        #expect(!text.contains("Context and Memory Manager built the history"))
    }

    @Test(arguments: [false, true])
    func viewReasonsAndDeliveryStatusesRenderInLightAndDark(feed: Bool) async throws {
        let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply("cache-why-views.json", method: .contextCacheWhy))
        let template = try #require(CacheWhyViewVectors.rows(feed: feed).first { $0.cause == "view_changed" })
        var steps = reply.decisions.map { decision in
            var step = template
            step.viewVersion = decision.viewVersion
            step.stepRef = "view-\(decision.viewVersion)"
            step.occurredAtMs = decision.atMs
            step.verdict = ["warning", "bust", "full_bust"][Int(decision.viewVersion % 3)]
            return step
        }
        var missing = template
        missing.viewVersion = 8
        missing.stepRef = "missing-view"
        steps.append(missing)
        let reasons = Dictionary(uniqueKeysWithValues: reply.decisions.map { ($0.viewVersion, $0) })
        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_950)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = ChatSideCardTestHost(SessionStepsCard(steps: steps, reasons: reasons), inset: 16)
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .seconds(1.5))
            let text = Self.accessibleText(in: window)
            for (_, sentence) in CacheWhyViewVectors.words { #expect(text.contains(sentence)) }
            #expect(text.contains("The rebuilt history was refused."))
            #expect(text.contains("The rebuilt history wasn’t delivered."))
            #expect(!text.contains("some_future_cause"))
            try await draw(ChatSideCardTestHost(SessionStepsCard(steps: steps, reasons: reasons), inset: 16),
                           name: "views-\(feed ? "feed" : "history")-\(style == .dark ? "dark" : "light")",
                           style: style, width: 402, height: 1_950)
        }

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        window.rootViewController = ChatSideCardTestHost(SessionStepsCard(steps: [missing], reasons: reasons))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let text = Self.accessibleText(in: window)
        #expect(text.contains("Context and Memory Manager rebuilt the history."))
        #expect(!text.contains("Context and Memory Manager built the history"), "a missing version adds no reason")
    }

    @Test(arguments: [false, true])
    func rewriteCausesUsePlainWordsBeforeMagicContextReasons(feed: Bool) async throws {
        var steps = try UsageCacheCausesVectors.rows(feed: feed).filter { $0.cause != nil }
        let decision = try #require(MagicContextReads.cacheWhy(MagicContextV10Samples.reply(
            "cache-why-views.json", method: .contextCacheWhy)).decisions.first)
        let viewIndex = try #require(steps.firstIndex { $0.cause == "view_changed" })
        steps[viewIndex].viewVersion = decision.viewVersion
        let explanation = SessionDiagnosticsPresentation.reason(decision)
        var unknown = try #require(steps.first)
        unknown.stepRef = "future-cause"
        unknown.cause = "future_provider_internal_code"
        steps.append(unknown)
        var legacy = unknown
        legacy.stepRef = "legacy-bust"
        legacy.cause = nil
        steps.append(legacy)
        // Exercise all three rewritten verdicts without changing the held samples.
        steps[0].verdict = "warning"
        steps[1].verdict = "bust"

        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_450)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = ChatSideCardTestHost(SessionStepsCard(steps: steps, reasons: [decision.viewVersion: decision]), inset: 16)
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .seconds(1.5))
            let text = Self.accessibleText(in: window)
            for (_, label) in UsageCacheCausesVectors.labels {
                #expect(text.contains(label), "missing cause label: \(label)")
            }
            #expect(text.contains("Other reason."))
            #expect(!text.contains("future_provider_internal_code"))
            for (code, _) in UsageCacheCausesVectors.labels { #expect(!text.contains(code)) }
            let causeRange = try #require(text.range(of: "Context and Memory Manager rebuilt the history."))
            let reasonRange = try #require(text.range(of: explanation))
            #expect(causeRange.lowerBound < reasonRange.lowerBound)

            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(data.count > 10_000)
            if let directory = Self.renderDirectory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = "session-details-causes-\(feed ? "feed" : "history")-\(style == .dark ? "dark" : "light").png"
                let url = directory.appendingPathComponent(name)
                try data.write(to: url, options: .atomic)
                print("session details render: \(url.path)")
            }
        }

        // A step without a rewrite cause cannot inherit another view's explanation.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 300)
        window.rootViewController = ChatSideCardTestHost(SessionStepRow(step: legacy, reason: decision))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(100))
        let text = Self.accessibleText(in: window)
        #expect(!text.contains(explanation))
        #expect(!text.contains("Other reason."))
        for (_, label) in UsageCacheCausesVectors.labels { #expect(!text.contains(label)) }
    }

    @Test func usableWindowLabelAndOverWindowNoteKeepTheTruePercent() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let note = "Past the usable window, so the next reply may be cut short."
        let cases: [(Int64, Int64?, Bool, String?)] = [
            (100_000, 131_072, false, nil),
            (131_072, 131_072, false, "100%"),
            (159_908, 131_072, true, "122%"),
            (159_908, nil, false, nil),
        ]
        for (total, usableWindow, isOver, percent) in cases {
            var response = try #require(MagicContextSamples.sample("session_data.read/token-breakdown-provider.json")["response"] as? [String: Any])
            var object = try #require(response["row"] as? [String: Any])
            object["total"] = ["tokens": total, "source": "provider"]
            object["context_window"] = ["tokens": usableWindow.map { $0 as Any } ?? NSNull(), "source": "usage"]
            response["row"] = object
            let reply = try MagicContextReads.tokenBreakdown(JSONSerialization.data(withJSONObject: response))
            let row = try #require(reply.row)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = ChatSideCardTestHost(SessionContextCard(breakdown: .managed(row), providerTotal: nil))
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await settle { Self.accessibleText(in: window).contains(usableWindow == nil ? "tokens in context" : "usable tokens") }
            let text = Self.accessibleText(in: window)
            #expect(text.contains(note) == isOver)
            if usableWindow != nil {
                #expect(text.contains("of 131.1k usable tokens"))
            } else {
                #expect(!text.contains("usable tokens"))
            }
            if let percent { #expect(text.contains(percent)) }
        }
        #expect(SessionDiagnosticsPresentation.percent(1.22) == "122%")
    }

    @Test func pastTheUsableWindowRendersWithoutClampingTheTotal() async throws {
        try await render("over-usable-window", client: Self.client(
            breakdown: Self.breakdown(totalSource: "provider", window: (121_486, "usage")), why: Self.reasons()))
    }

    @Test func contextCardMeasuresEachLabelOnceForHeightAndPlacement() throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown-long.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        var measured: [String: [CGFloat]] = [:]
        let layout = SessionContextCard.Layout(breakdown: .managed(row), providerTotal: nil) { text, width in
            var size = text.size(width)
            // A distinctive height catches a hidden remeasure in the label drawing path.
            size.height += 3
            measured[text.text, default: []].append(size.height)
            return size
        }
        let card = SessionContextCard(layout: layout)
        let surface = try #require(card.subviews.first as? PaperSurface)

        for width: CGFloat in [393, 210] {
            measured.removeAll()
            let height = layout.height(width: width)
            try #require(!measured.isEmpty)
            let sizesAfterHeight = measured
            #expect(card.sizeThatFits(CGSize(width: width, height: 0)).height == height)
            card.frame = CGRect(x: 0, y: 0, width: width, height: height)
            card.setNeedsLayout()
            card.layoutIfNeeded()

            let labels = surface.content.subviews.compactMap { $0 as? UILabel }
            #expect(labels.count >= row.parts.count * 2)
            let placed = Dictionary(grouping: labels, by: { $0.text ?? "" }).mapValues { $0.map(\.frame.height) }
            #expect(measured == sizesAfterHeight, "placement must not measure any labels again")
            #expect(placed == sizesAfterHeight, "every drawn label uses its one measured height")
            let bottom = try #require(labels.map(\.frame.maxY).max())
            #expect(abs(height - bottom - 16) < 0.0001, "the last legend row ends at the card's bottom inset")
        }
    }

    @Test func v10RunnerNotesContextSplitAt393Points() async throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await draw(
                ChatSideCardTestHost(SessionContextCard(breakdown: .managed(row), providerTotal: nil), inset: 20, title: "CONTEXT"),
                name: "v10-context-393-\(style == .dark ? "dark" : "light")",
                style: style, width: 393, height: 760)
        }
    }

    @Test func v10ContextSplitShowsNullPartsAsNotCountedRatherThanZero() async throws {
        let reply = try MagicContextReads.tokenBreakdown(MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))
        let row = try #require(reply.row)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_900)
        window.rootViewController = ChatSideCardTestHost(SessionContextCard(breakdown: .managed(row), providerTotal: nil))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await settle { Self.accessibleText(in: window).contains("not counted") }
        let text = Self.accessibleText(in: window)
        func legend(between name: String, and next: String) throws -> String {
            let start = try #require(text.range(of: name)?.upperBound, "missing \(name): \(text)")
            let end = try #require(text.range(of: next, range: start..<text.endIndex)?.lowerBound, "missing \(next): \(text)")
            return String(text[start..<end])
        }
        for (name, next) in [("Tool definitions", "Memory")] {
            let value = try legend(between: name, and: next)
            #expect(value.contains("not counted"), "\(name) is unknown: \(text)")
            #expect(!value.contains("0"), "\(name) must not be presented as zero: \(text)")
        }
        #expect(try legend(between: "Memory", and: "Project docs").contains("0"), "a known zero stays distinct from an unknown count")
        #expect(try legend(between: "Recent messages", and: "Tool calls and results").contains("3"))
        #expect(try legend(between: "System prompt", and: "Tool definitions").contains("120"))
        #expect(try legend(between: "Reasoning", and: "Your last message").contains("1k"))
        #expect(!text.contains("≈"), "the counted parts in the published sample are exact")
        #expect(text.contains("Your last message"))
        #expect(text.contains("Notices"))
        #expect(text.contains("Runner notes"))
        #expect(!text.contains("Unattributed"), "all tokens are attributed in the published sample")
        let card = try #require((window.rootViewController as? ChatSideCardTestHost)?.card)
        try #require(card.bounds.width > 0 && card.bounds.height > 0)
        let image = UIGraphicsImageRenderer(bounds: card.bounds).image { context in
            card.layer.render(in: context.cgContext)
        }
        #expect((image.pngData()?.count ?? 0) > 1_000, "null token parts must still produce a context bar and legend")
    }
}
