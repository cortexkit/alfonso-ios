import AvatarKit
import Testing
import UIKit
@testable import Alfonso

/// Every page that names a Fonso in a line of text, a value or a row title draws its creature directly before the
/// name, and draws only the text when the phone has no creature for it.
@MainActor @Suite(.serialized)
struct AgentNameCreatureTests {
    @Test func aLineKnowsWhereEachNameStands() {
        let names = ["cedar": "Cedar", "birch": "Birch"]
        let line = AgentNameLine.write(agentName: { names[$0] }) { agent in
            "🌲 Cedar report by \(agent.name("cedar") ?? "?"), \(agent.name("agent_x") ?? "agent_x") and \(agent.name("birch") ?? "?")"
        }
        #expect(line.text == "🌲 Cedar report by Cedar, agent_x and Birch")
        #expect(line.names.map(\.agentID) == ["cedar", "birch"])
        let text = line.text as NSString
        #expect(line.names.map { text.substring(from: $0.location) } == ["Cedar, agent_x and Birch", "Birch"],
                "the flow's own title was taken for the Fonso's name")
        #expect(AgentNameLine.writeIfAny(agentName: { names[$0] }) { _ in nil } == nil)
        #expect(AgentNameLine(name: "Cedar", agentID: nil).names.isEmpty)
    }

    @Test(arguments: Place.allCases, [UIContentSizeCategory.large, .accessibilityExtraLarge])
    func theCreatureStandsDirectlyBeforeTheName(_ place: Place, category: UIContentSizeCategory) async throws {
        let creature = Self.drawnCreature
        try await Self.show(place, creature: creature, category: category) { window in
            for (words, names) in place.lines {
                let label = try Self.label(words, in: window)
                let text = try #require(label.attributedText)
                var pictured: [String] = []
                text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                    guard let picture = value as? NSTextAttachment else { return }
                    pictured.append(Self.words((text.string as NSString).substring(from: NSMaxRange(range))))
                    #expect(picture.image != nil)
                    let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
                    #expect(abs(picture.bounds.midY - (font?.xHeight ?? 0) / 2) < 0.01, "\(words): not centred on the letters")
                    if category == .large { #expect(picture.bounds.height == 16) }
                    else if place.textGrows { #expect(picture.bounds.height > 16) }
                }
                #expect(pictured.count == names.count && zip(pictured, names).allSatisfy { $0.hasPrefix($1) },
                        "\(words): creatures before \(pictured)")
                #expect(Self.words(text.string) == (label.accessibilityLabel ?? label.text), "\(words): the words changed")
                let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                #expect(needed.height <= label.bounds.height + 0.5, "\(words) is cut off: needs \(needed.height), has \(label.bounds.height)")
            }
            for (name, side) in place.titles {
                let label = try Self.label(name, in: window, exactly: true)
                let frame = label.convert(label.bounds, to: window)
                let pictures = Self.creatureViews(in: window).map { $0.convert($0.bounds, to: window) }
                // Several names can stand on one line, each with its own creature.
                let onItsLine = pictures.filter { $0.maxX <= frame.minX && $0.minY < frame.maxY && $0.maxY > frame.minY }
                let picture = try #require(onItsLine.max { $0.maxX < $1.maxX }, "no creature to the left of \(name)")
                #expect(abs(picture.midY - (frame.minY + label.font.lineHeight / 2)) < 1, "\(name): not centred on the first line")
                if category == .large {
                    #expect(abs(picture.width - side) < 0.01 && abs(frame.minX - picture.maxX - 6) < 0.01)
                } else {
                    #expect(picture.width > side)
                }
            }
        }
    }

    @Test(arguments: Place.allCases)
    func withoutACreatureOnlyTheTextIsDrawnAndVoiceOverReadsTheSame(_ place: Place) async throws {
        let shown = place.lines.map(\.0) + place.titles.map(\.0)
        func spoken(in window: UIWindow) -> [String] {
            UIKitComparison.accessibility(in: window).map { [$0.label, $0.value].compactMap { $0 }.joined(separator: " | ") }
                .filter { words in ["Cedar", "Birch", "CMO", "Ada", "CKIOS"].contains { words.contains($0) } }
        }
        var plain: [String] = []
        try await Self.show(place, creature: nil) { window in
            for words in shown {
                let label = try Self.label(words, in: window)
                #expect(label.text?.hasPrefix(words) == true, "\(words): the drawn text has something else in it")
                #expect(label.attributedText?.containsAttachments(in: NSRange(location: 0, length: label.attributedText?.length ?? 0)) != true)
            }
            #expect(Self.creatureViews(in: window).isEmpty)
            plain = spoken(in: window)
            #expect(!plain.isEmpty)
        }
        try await Self.show(place, creature: Self.drawnCreature) { window in
            #expect(spoken(in: window) == plain, "VoiceOver reads something else with a creature")
        }
    }

    /// Writes pictures of the nine places into .cortexkit/internal-docs/avatar-names-review, in light and dark, for a
    /// person to look at. An ordinary run writes nothing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_AVATAR_NAMES_REVIEW"] == "1"))
    func writePicturesForReview() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../.cortexkit/internal-docs/avatar-names-review").standardizedFileURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let avatar = ResolvedAgentAvatar(agentId: "cedar", fingerprint: "cedar",
            genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64), type: classicAvatarType, version: 2)
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let creature = try #require(await renderer.render(.init(avatar: avatar, size: CGSize(width: 48, height: 48), scale: 3, mood: .neutral)))
        for place in Place.allCases {
            for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                try await Self.show(place, creature: creature, style: style) { window in
                    try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent("\(place.rawValue)-\(name).png"))
                }
            }
        }
    }

    // MARK: The places

    enum Place: String, CaseIterable, Sendable {
        case flowDetails, flowCards, configurationFlows, catalogReview, connectionHistory, budgetCheck, quietSheet
        case workGraph, reviewNotes, reviewReply

        /// The start of each line, and the names in it that have a creature before them.
        var lines: [(String, [String])] {
            switch self {
            case .flowDetails: [("Paused by Birch", ["Birch"]), ("Installed by Birch", ["Birch"]), ("Asked by Cedar", ["Cedar"])]
            case .flowCards: [("Installed by Birch", ["Birch"]), ("Paused by Birch · Version 1 · Reaches Cedar", ["Birch", "Cedar"]),
                              ("Paused by Birch · Version 2 · Reaches Cedar", ["Birch"]),
                              ("Paused by Cedar · Version 3 · Reaches Cedar", [])]
            case .configurationFlows: [("Paused by Birch", ["Birch"]), ("Custom flow by Birch", ["Birch"]), ("Custom flow by CKIOS", [])]
            case .catalogReview: []
            case .connectionHistory: [("Cedar · ", ["Cedar"])]
            case .budgetCheck: [("CMO · Video", ["CMO"]), ("spring-launch · All generated media", [])]
            case .quietSheet: [("Cedar", ["Cedar"])]
            case .workGraph: [("Waiting for Cedar · ", ["Cedar"])]
            case .reviewNotes: [("Sent to Ada", ["Ada"])]
            case .reviewReply: [("Ada", ["Ada"]), ("You", [])]
            }
        }

        /// The names with the creature to the left of the text, and its side.
        var titles: [(String, CGFloat)] {
            switch self {
            case .flowDetails: [("Cedar", 20)]
            case .catalogReview: [("Cedar", 20), ("Birch", 20)]
            default: []
            }
        }

        /// The graph's cards and a review's names keep their size at every text size.
        var textGrows: Bool { self != .workGraph && self != .reviewReply && self != .flowDetails }
    }

    private struct Page {
        let controller: UIViewController
        var begin: () async -> Void = {}
        var ready: () -> Bool = { true }
        var close: () -> Void = {}
    }

    private static let names = ["cedar": "Cedar", "birch": "Birch"]
    private static let drawnCreature = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
        UIColor.systemOrange.setFill()
        context.cgContext.fillEllipse(in: CGRect(x: 8, y: 8, width: 80, height: 80))
    }

    private static func page(_ place: Place, creature: UIImage?) async throws -> Page {
        let lookup: (String) -> UIImage? = { _ in creature }
        let reaches = FlowAudience(kind: FlowAudience.agent, id: "cedar")
        func paused(_ version: Int, owner: String) -> FlowSummary {
            FlowSummary(flowId: "report-\(version)", title: "Weekly report \(version)", version: version, owner: owner, audience: reaches,
                        state: FlowState.disabled, disabled: FlowDisable(by: "owner"))
        }
        switch place {
        case .flowDetails:
            let flow = paused(1, owner: "birch")
            let install = FlowInstall(version: 1, codeHash: nil, requestedBy: "cedar", requestedAtMs: 1_777_593_600_000,
                                      approval: FlowApproval(kind: "card", rule: nil), state: "approved", decidedAtMs: 1_777_593_600_000)
            let sheet = FlowSheet(flow: flow, audience: "Cedar", ownerName: "Birch", agentName: { names[$0] }, creature: lookup,
                                  loadDetails: { FlowDetails(flow: flow, installs: [install]) }, uninstall: nil)
            return Page(controller: sheet, ready: { find("Asked by", in: sheet.view) != nil })
        case .flowCards:
            let now = Date(timeIntervalSince1970: 1_777_593_600)
            let flows = FlowLookup(catalog: FlowCatalogIndex(), dates: FlowDateText(now: now, zoneID: "UTC"), agentName: { names[$0] })
            return Page(controller: BoxesPage { width, category in
                let layout = FlowBrowserLayout(width: width, category: category)
                let cards: [(FlowSummary, FlowBrowserLayout.CopyStyle)] = [
                    (paused(1, owner: "birch"), .standalone), (paused(2, owner: "birch"), .group), (paused(3, owner: "cedar"), .group),
                ]
                return cards.map { flow, style in
                    layout.copy(LocatedFlow(flow: flow, computerID: "studio", computerName: "Studio"), lookup: flows, personaName: { $0 },
                                style: style, now: now, showComputer: false, avatar: { $0.flatMap(lookup) }, open: {})
                }
            })
        case .configurationFlows:
            share(creature)
            var other = ConfigurationFlowsTests.copy("other", title: "Other flow", state: FlowState.disabled, owner: "birch")
            other["disabled"] = ["by": "owner"]
            other["made_by"] = ["kind": "agent", "agent_id": "birch"]
            var own = ConfigurationFlowsTests.copy("own", title: "Own flow")
            own["made_by"] = ["kind": "agent", "agent_id": "cedar"]
            let model = ConfigurationFlowsTests.live(try MadeOfComputer(overview: ConfigurationFlowsTests.overview([other, own])))
            await model.refresh()
            let page = ConfigurationPage(model: model, startRead: false, initialTab: .flows)
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            return Page(controller: navigation, begin: { await page.flows?.refresh() },
                        ready: { find("Custom flow by CKIOS", in: page.view) != nil }, close: { AgentCreatureDirectory.shared.update([]) })
        case .catalogReview:
            let package = "@example/flow-board-tidy"
            let uses = names.keys.sorted().reversed().map {
                ["package": package, "owner": "basal", "detach": "auto", "user": ["kind": "agent", "id": $0]] as [String: Any]
            }
            let fields = try CatalogReviewFields(["used_by": uses, "used_by_total": 2], at: "compare", allowing: ["used_by", "used_by_total"])
            let usage = try #require(try CatalogReview.Usage.decode(fields, truncated: false, owners: [package: "basal"]))
            return Page(controller: BoxesPage { width, category in
                let content = CatalogReviewContent(layout: .init(width: width, category: category, scale: 3), names: .init(agents: names),
                                                   creature: lookup)
                return content.comparison(.init(files: [], usage: usage, completeness: .verified))
            })
        case .connectionHistory:
            share(creature)
            let client = ConnectionsFixtureClient()
            await client.agents([("cedar", "Cedar")])
            let entry: [String: Any] = ["journal_id": 1, "ts": 1_800_000_000_000, "title": "Send report", "outcome_code": "completed",
                                        "verdict_code": "allowed", "holder": ["kind": "agent", "agent_id": "cedar"], "targets": []]
            await client.respond(.auditList, .body(ConnectionsFixture.data(["entries": [entry], "next_cursor": NSNull()])))
            let model = try await ConnectionsFixture.open(client)
            let page = ConnectionPage(model: model, key: ConnectionsFixture.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
            let navigation = RootNavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            return Page(controller: navigation, ready: {
                page.refresh()
                return find("Cedar · ", in: page.view) != nil
            }, close: {
                model.close()
                AgentCreatureDirectory.shared.update([])
            })
        case .budgetCheck:
            let page = try BudgetMediaTests.checkPage(creature: creature)
            return Page(controller: page, ready: { find("CMO · Video", in: page.view) != nil })
        case .quietSheet:
            return Page(controller: QuietSheetHost(creature: creature))
        case .workGraph:
            let route = WorkGraphRoute(computerKey: nil, workID: "g", title: "Run", tint: .neutral, ownerName: "Cedar", ownerID: "cedar")
            let graph = WorkGraphViewController(route: route, client: WaitingGraphComputer(), computerName: nil, sceneState: .foregroundActive,
                clock: { Date(timeIntervalSince1970: 60.4) }, sleep: { _ in try await Task.sleep(for: .seconds(600)) },
                creature: { $0 == "cedar" ? creature : nil }, openStep: { _ in nil })
            return Page(controller: graph, ready: { find("Waiting for", in: graph.view) != nil })
        case .reviewNotes:
            let model = try await SheetRestyleTests().reviewModel(sent: true)
            let list = ReviewNotesList(model: model, openMark: { _ in }, close: {}, creature: lookup)
            return Page(controller: list, ready: { find("Sent to", in: list.view) != nil })
        case .reviewReply:
            let model = try await SheetRestyleTests().reviewModel(sent: true)
            let thread = ReviewNoteThread(model: model, noteID: "n2", close: {}, creature: lookup)
            return Page(controller: thread, ready: { find("Ada", in: thread.view) != nil })
        }
    }

    private static func share(_ creature: UIImage?) {
        AgentCreatureDirectory.shared.update(names.map {
            .init(agentID: $0.key, name: $0.value, harness: "opencode", session: $0.key, creature: creature)
        })
    }

    // MARK: Helpers

    private static func show(_ place: Place, creature: UIImage?, style: UIUserInterfaceStyle = .light,
                             category: UIContentSizeCategory = .large, _ check: @MainActor (UIWindow) async throws -> Void) async throws {
        let page = try await page(place, creature: creature)
        defer { page.close() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { page.controller }) { window, _ in
            await page.begin()
            try await readTestProgress("\(place) did not show its lines") {
                window.layoutIfNeeded()
                return page.ready()
            }
            window.layoutIfNeeded()
            try await check(window)
        }
    }

    /// The words of a drawn line, without its pictures and the invisible character that keeps each at its name.
    private static func words(_ drawn: String) -> String {
        drawn.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{2060}", with: "")
    }

    private static func label(_ start: String, in view: UIView, exactly: Bool = false) throws -> UILabel {
        try #require(find(start, in: view, exactly: exactly), "Missing \(start)")
    }

    /// The same without a recorded failure, for a page that is still loading.
    private static func find(_ start: String, in view: UIView, exactly: Bool = false) -> UILabel? {
        AgentDetailsTestPage.labels(in: view).first {
            let text = words($0.text ?? "")
            return exactly ? text == start : text.hasPrefix(start)
        }
    }

    private static func creatureViews(in view: UIView) -> [CreatureImageView] {
        ((view as? CreatureImageView).map { [$0] } ?? []) + view.subviews.flatMap(creatureViews)
    }
}

/// Shows one layout's rows the way its page does.
private final class BoxesPage: MenuScrollPage {
    private let boxes: (CGFloat, UIContentSizeCategory) -> [MenuBox]

    init(_ boxes: @escaping (CGFloat, UIContentSizeCategory) -> [MenuBox]) {
        self.boxes = boxes
        super.init()
        scroll.rowGap = 10
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 70 }
    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] { boxes(width, category) }
}

/// The sheet takes its text size when it is made, so it is made once the window's text size is known.
private final class QuietSheetHost: UIViewController {
    private let creature: UIImage?

    init(creature: UIImage?) {
        self.creature = creature
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard children.isEmpty else { return }
        let sheet = AgentQuietSheet(kind: .sleep, name: "Cedar", creature: creature, state: nil,
                                    category: traitCollection.preferredContentSizeCategory) { _ in }
        addChild(sheet)
        sheet.view.frame = view.bounds
        view.addSubview(sheet.view)
        sheet.didMove(toParent: self)
    }
}

/// Serves a run with one step that waits for its owner's answer.
private struct WaitingGraphComputer: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.workGraph.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.workGraph.rawValue else { throw URLError(.unsupportedURL) }
        return try FedManagementClient.decodeReply(body: Data("""
            {"result":{"id":"g","kind":"campaign","title":"Run","state":"running","version":"1",
            "nodes":[{"id":"w","kind":"execution","label":"Worker","state":"running","startedAtMs":300,
            "parents":[],"runState":{"state":"waiting","sinceMs":600,"waitingOn":"answer"}}]}}
            """.utf8), method: method)
    }
}
