import AvatarStage
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AgentQuietUITests {
    @Test func thePaperDiscKeepsTheOriginalPictureAndDimsOnlySleep() throws {
        let mark = QuietMarkView()
        mark.place(over: CGRect(x: 0, y: 0, width: 44, height: 44))
        let face = UIImageView(image: UIImage(systemName: "person.fill"))
        let original = face.image
        mark.onFaceAlpha = { face.alpha = $0 }
        mark.update(.sleep)
        mark.layoutIfNeeded()
        #expect(mark.frame == CGRect(x: 29, y: 29, width: 15, height: 15))
        #expect(mark.layer.cornerRadius == 7.5)
        #expect(mark.backgroundColor?.resolvedColor(with: mark.traitCollection) == PaperPalette.paper.resolvedColor(with: mark.traitCollection))
        #expect(!mark.isUserInteractionEnabled && mark.accessibilityElementsHidden)
        #expect(mark.symbol == "moon")
        #expect(face.alpha == 0.5)
        mark.update(.doNotDisturb)
        #expect(mark.symbol == "bell.slash")
        #expect(face.alpha == 1)
        mark.update(.restartSleep)
        #expect(mark.symbol == "timer")
        #expect(face.alpha == 0.5)
        mark.update(nil)
        #expect(mark.isHidden && mark.symbol == nil)
        #expect(face.alpha == 1)
        #expect(face.image === original)
    }

    @Test func eachPageKeepsTheSmallerDiscInTheCornerOfItsAvatar() throws {
        for (role, diameter) in [(CreatureAnchor.Role.board, CGFloat(22)), (.details, 17)] {
            let avatar = CreatureAnchor(role: role)
            avatar.frame = CGRect(x: 0, y: 0, width: 96, height: 96)
            avatar.setQuietMark(.doNotDisturb)
            avatar.layoutIfNeeded()
            let mark = try #require(marks(in: avatar).first)
            #expect(mark.frame == CGRect(x: 91 - diameter, y: 91 - diameter, width: diameter, height: diameter))
        }
    }

    @Test func setupSheetsAndLargestTextUseTheLiveUIKitControls() async throws {
        let host = try RenderHost()
        defer { host.close() }
        let story = try await Story.make()
        let source = try story.source("ALE", layers: [])
        let details = story.details(source, tab: .setup)
        host.show(details)
        _ = try await visibleButton(HarnessMoveWords.open, in: details.view, host: host)
        let disturb = try await visibleButton("Do not disturb", in: details.view, host: host)
        let sleep = try await visibleButton("Sleep", in: details.view, host: host)
        #expect(disturb.accessibilityValue == nil)
        #expect(sleep.accessibilityValue == nil)
        try host.write("01-setup-off")

        disturb.sendActions(for: .touchUpInside)
        let off = try await sheet(on: details, host: host)
        #expect(labels(in: off.view).contains("Do not disturb for…"))
        #expect(labels(in: off.view).contains("ALE"))
        #expect(button("For 1 hour", in: off.view) != nil)
        #expect(button("Until 08:00", in: off.view) != nil)
        #expect(button("Turn off Do not disturb", in: off.view) == nil)
        try host.write("03-dnd-sheet-off")

        let reply = try FedManagementClient.decodeReply(body: AgentQuietTestsHelpers.vector("set-agent-indefinite"),
                                                         method: FedOperation.dndSet.rawValue)
        let client = QuietTestClient(tracked: .success(reply))
        let agentID = source.agentID
        var changes: [AgentQuietChange] = []
        let gate = QuietSheetGate()
        source.writeQuiet = { change in
            changes.append(change)
            await gate.wait()
            let confirmation = try await client.changeAgentQuiet(change, agentID: agentID)
            return confirmation.layers(updating: [])
        }
        defer { gate.release() }
        try #require(button("Until I turn it off", in: off.view)).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually { changes.count == 1 && gate.waiting })
        #expect(changes == [.set(.doNotDisturb, untilMs: nil)])
        #expect(source.row.quiet.doNotDisturb == nil)
        gate.release()
        try #require(await WatchTestSupport.eventually {
            details.presentedViewController == nil && button("Do not disturb", in: details.view)?.accessibilityValue == "On until you turn it off"
        })
        #expect(await client.operations == [.dndSet])

        let onSource = try story.source("ALE", layers: [story.disturb, story.sleep])
        let on = story.details(onSource, tab: .setup)
        host.show(on)
        _ = try await visibleButton(HarnessMoveWords.open, in: on.view, host: host)
        let onDisturb = try await visibleButton("Do not disturb", in: on.view, host: host)
        #expect(onDisturb.accessibilityValue == "On until 19:56")
        #expect(button("Sleep", in: on.view)?.accessibilityValue == "Asleep until you wake it")
        try host.write("02-setup-on")
        onDisturb.sendActions(for: .touchUpInside)
        let onSheet = try await sheet(on: on, host: host)
        #expect(button("Turn off Do not disturb", in: onSheet.view) != nil)
        try host.write("03-dnd-sheet-on")
        onSource.writeQuiet = { _ in
            throw ManagementCallError(message: "private server detail", code: "operator_required")
        }
        try #require(button("Turn off Do not disturb", in: onSheet.view)).sendActions(for: .touchUpInside)
        try #require(await WatchTestSupport.eventually {
            on.presentedViewController == nil && button("Do not disturb", in: on.view)?.accessibilityValue
                == "On until 19:56, This phone doesn't have permission to change this."
        })

        try #require(button("Sleep", in: on.view)).sendActions(for: .touchUpInside)
        let sleepOn = try await sheet(on: on, host: host)
        #expect(button("Until I wake it", in: sleepOn.view) != nil)
        #expect(button("Wake ALE", in: sleepOn.view) != nil)
        try host.write("04-sleep-sheet-on")
        try await closeSheet(sleepOn, parent: on)

        host.show(details)
        try #require(button("Sleep", in: details.view)).sendActions(for: .touchUpInside)
        let sleepOff = try await sheet(on: details, host: host)
        #expect(labels(in: sleepOff.view).contains("Sleep for…"))
        #expect(button("Wake ALE", in: sleepOff.view) == nil)
        try host.write("04-sleep-sheet-off")
        try await closeSheet(sleepOff, parent: details)

        let selfQuiet = try story.source("ALE", layers: [story.selfQuiet, story.timedSleep])
        let selfDetails = story.details(selfQuiet, tab: .setup)
        host.show(selfDetails)
        _ = try await visibleButton(HarnessMoveWords.open, in: selfDetails.view, host: host)
        let selfRow = try await visibleButton("Do not disturb", in: selfDetails.view, host: host)
        #expect(selfRow.accessibilityValue == "ALE quieted itself until 21:40.")
        try host.write("02b-setup-self")

        host.largest = true
        let largest = story.details(try story.source("ALE", layers: [story.indefiniteDisturb, story.timedSleep]), tab: .setup)
        host.show(largest)
        try #require(await WatchTestSupport.eventually { labels(in: largest.view).contains("Claude Opus 5.5 · Anthropic") })
        try #require(await WatchTestSupport.eventually {
            host.window.layoutIfNeeded()
            largest.list.layoutIfNeeded()
            let bottom = max(-largest.list.adjustedContentInset.top,
                largest.list.contentSize.height - largest.list.bounds.height + largest.list.adjustedContentInset.bottom)
            largest.list.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            return button("Do not disturb", in: largest.view) != nil && button("Sleep", in: largest.view) != nil
        })
        let largestRow = try await visibleButton("Do not disturb", in: largest.view, host: host)
        #expect(largestRow.accessibilityValue == "On until you turn it off")
        #expect(button("Sleep", in: largest.view)?.accessibilityValue == "Asleep until 08:00")
        try host.write("09-largest-setup")
        largestRow.sendActions(for: .touchUpInside)
        let largestSheet = try await sheet(on: largest, host: host)
        let choice = try #require(button("Turn off Do not disturb", in: largestSheet.view))
        #expect(choice.bounds.height > 44)
        try host.write("09-largest-sheet")
    }

    @Test func pageDockAndTeamUseTheSameQuietState() async throws {
        let host = try RenderHost()
        defer { host.close() }
        let story = try await Story.make()
        let team = story.details(try story.source("ALE", layers: []), tab: .team)
        host.show(team)
        try #require(await WatchTestSupport.eventually { marks(in: team.view).map(\.mark).contains(.sleep) })
        #expect(marks(in: team.view).map(\.mark).contains(.doNotDisturb))
        #expect(marks(in: team.view).filter { $0.mark != nil }.allSatisfy { $0.bounds.width == 15 })
        try host.write("07-team-rows")

        let cases: [([AgentQuietLayer], String, String?, QuietMark)] = [
            ([story.disturb], "Do not disturb until 19:56", "Turn off", .doNotDisturb),
            ([story.disturb, story.timedSleep], "Asleep until 08:00", "Wake", .sleep),
            ([story.selfQuiet], "ALE quieted itself until 21:40.", nil, .doNotDisturb),
            ([story.fleetQuiet], "All Fonsos are quiet until 21:40.", nil, .doNotDisturb),
            ([story.indefiniteDisturb], "Do not disturb until you turn it off", "Turn off", .doNotDisturb),
            ([story.indefiniteFleetQuiet], "All Fonsos are quiet until Do not disturb is turned off.", nil, .doNotDisturb),
        ]
        for (index, item) in cases.enumerated() {
            let (layers, text, action, mark) = item
            let source = try story.source("ALE", layers: layers)
            await source.board?.refresh()
            let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
            let provider = QuietPageProvider(board: page)
            let home = story.home(provider: provider, current: source.row)
            host.show(home)
            try #require(await WatchTestSupport.eventually {
                host.window.layoutIfNeeded()
                return labels(in: page.view).contains(text) && page.preparationSettled
            })
            if let action { #expect(button(action, in: page.view) != nil) }
            else { #expect(button("Wake", in: page.view) == nil && button("Turn off", in: page.view) == nil) }
            #expect(marks(in: page.view).filter { $0.mark == mark }.count >= 2)
            #expect(marks(in: home.view).filter { $0.mark == mark }.count >= 3)
            try host.write("05-page-line-\(index + 1)")
            let matching = marks(in: home.view).filter { $0.mark == mark }
            #expect(matching.contains { $0.bounds.width == 15 && !$0.isDescendant(of: page.view) })
            #expect(matching.allSatisfy { $0.symbol == (mark == .sleep ? "moon" : "bell.slash") })
            #expect(matching.allSatisfy { $0.faceAlpha == (mark == .sleep ? 0.5 : 1) })
            withExtendedLifetime(provider) {}
        }
    }

    /// The page and the dock of a Fonso whose last reply ended in an error, beside one that finished.
    @Test func aFonsoThatAnErrorStoppedSaysSoInRed() async throws {
        let host = try RenderHost()
        defer { host.close() }
        let story = try await Story.make()
        var row = try story.source("ALE", layers: []).row
        row.lastTurnFailure = try JSONDecoder().decode(AgentTurnFailure.self, from: Data(#"{"at_ms":1}"#.utf8))
        let source = try story.source("ALE", layers: [])
        source.update(row: row, needsYou: nil, creature: source.creature, tint: source.tint)
        await source.board?.refresh()
        let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
        let provider = QuietPageProvider(board: page)
        for style in [UIUserInterfaceStyle.light, .dark] {
            host.window.overrideUserInterfaceStyle = style
            host.show(story.home(provider: provider, current: row))
            try #require(await WatchTestSupport.eventually {
                host.window.layoutIfNeeded()
                return labels(in: page.view).contains("Stopped by an error") && page.preparationSettled
            })
            try host.write("08-stopped-by-an-error-\(style == .dark ? "dark" : "light")")
        }
        withExtendedLifetime(provider) {}
    }

    private func visibleButton(_ name: String, in view: UIView, host: RenderHost) async throws -> UIButton {
        try #require(await WatchTestSupport.eventually {
            host.window.layoutIfNeeded()
            return button(name, in: view) != nil
        }, "Expected a visible \(name) button")
        return try #require(button(name, in: view))
    }

    private func sheet(on parent: UIViewController, host: RenderHost) async throws -> AgentQuietSheet {
        try #require(await WatchTestSupport.eventually {
            parent.presentedViewController is AgentQuietSheet && parent.presentedViewController?.isBeingPresented == false
        })
        host.window.layoutIfNeeded()
        return try #require(parent.presentedViewController as? AgentQuietSheet)
    }

    private func closeSheet(_ sheet: AgentQuietSheet, parent: UIViewController) async throws {
        sheet.dismiss(animated: false)
        try #require(await WatchTestSupport.eventually { parent.presentedViewController == nil })
    }

    private func button(_ name: String, in view: UIView) -> UIButton? {
        descendants(view, of: UIButton.self).first { $0.accessibilityLabel == name || $0.configuration?.title == name }
    }

    /// The words of each label, drawn and spoken: a label with a Fonso's creature in it has only its words spoken.
    private func labels(in view: UIView) -> [String] { descendants(view, of: UILabel.self).flatMap { [$0.text, $0.accessibilityLabel].compactMap { $0 } } }
    private func marks(in view: UIView) -> [QuietMarkView] { descendants(view, of: QuietMarkView.self) }

    private func descendants<T: UIView>(_ view: UIView, of type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants($0, of: type) }
    }
}

@MainActor private final class RenderHost {
    let window: UIWindow
    private let previous: UIWindow?
    private let output: URL?

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = .light
        output = try TestRenders.folder("")
        largest = false
    }

    var largest: Bool {
        get { window.traitOverrides.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge }
        set { window.traitOverrides.preferredContentSizeCategory = newValue ? .accessibilityExtraExtraExtraLarge : .large }
    }

    func show(_ root: UIViewController) {
        window.rootViewController = root
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }

    func write(_ name: String) throws {
        guard let output else { return }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
    }
}

@MainActor private final class QuietPageProvider: HomePageProviding {
    let board: UIViewController
    init(board: UIViewController) { self.board = board }
    func boardController(for agentID: String) -> UIViewController { agentID == "ALE" ? board : UIViewController() }
    func chatController(for agentID: String) -> UIViewController { UIViewController() }
    func detailsController(for agentID: String) -> UIViewController { UIViewController() }
}

@MainActor private final class QuietSheetGate {
    private var resume: CheckedContinuation<Void, Never>?
    var waiting: Bool { resume != nil }
    func wait() async { await withCheckedContinuation { resume = $0 } }
    func release() { resume?.resume(); resume = nil }
}

@MainActor private struct Story {
    private let agents: [AgentFleetRow]
    private let pictures: [String: UIImage]
    private let computer = QuietRenderComputer()
    private static let harness = HarnessMoveWords.Harness.openCode

    let disturb = AgentQuietLayer(layer: "user_agent", untilMs: Self.time(19, 56), heldBy: nil)
    let indefiniteDisturb = AgentQuietLayer(layer: "user_agent", untilMs: nil, heldBy: nil)
    let sleep = AgentQuietLayer(layer: "move_hold", untilMs: nil, heldBy: [.init(claim: "person", untilMs: nil)])
    let timedSleep = AgentQuietLayer(layer: "move_hold", untilMs: Self.time(8, 0),
                                    heldBy: [.init(claim: "person", untilMs: Self.time(8, 0))])
    let selfQuiet = AgentQuietLayer(layer: "agent_self", untilMs: Self.time(21, 40), heldBy: nil)
    let fleetQuiet = AgentQuietLayer(layer: "user_fleet", untilMs: Self.time(21, 40), heldBy: nil)
    let indefiniteFleetQuiet = AgentQuietLayer(layer: "user_fleet", untilMs: nil, heldBy: nil)

    static func make() async throws -> Self {
        let names = ["ALE", "MO", "CORAL"]
        let agents = try names.map { name in
            var row: [String: Any] = ["agentId": name, "displayName": name, "activity": "idle",
                "project": ["id": "project", "name": "Alfonso"],
                "residence": ["harness": harness.rawValue, "session": "chat", "state": "active"]]
            if name != "ALE" { row["supervisorAgentId"] = "ALE" }
            return try JSONDecoder().decode(AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: row))
        }
        var pictures: [String: UIImage] = [:]
        for name in names {
            let creature = AvatarStageCast.Seed(id: name, kind: .wildV4).creature()
            let avatar = ResolvedAgentAvatar(agentId: name, fingerprint: "quiet-\(name)",
                genome: Data(creature.genome).map { String(format: "%02x", $0) }.joined(), type: "creature.wild", version: 4)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
            await AvatarRenderer.shared.prepare([request])
            pictures[name] = try #require(AvatarRenderer.shared.cachedImage(request))
        }
        return Self(agents: agents, pictures: pictures)
    }

    func source(_ name: String, layers: [AgentQuietLayer]) throws -> AgentPageSource {
        var row = try #require(agents.first { $0.id == name })
        row.quietLayers = layers
        let source = AgentPageSource(row: row, client: computer, computerName: "Studio")
        let picture = try #require(pictures[name])
        source.update(row: row, needsYou: nil, creature: picture, tint: CreatureTint(picture: picture))
        return source
    }

    func details(_ source: AgentPageSource, tab: DetailsTab) -> DetailsScreen {
        let route = DetailsRoute(computerKey: nil, harness: Self.harness.rawValue, session: "chat", runner: Self.harness.runner,
                                 agentName: source.agentID, tint: source.tint, agentID: source.agentID, requestedTab: tab)
        return DetailsScreen(route: route, steps: nil, context: nil, sceneState: .foregroundActive,
            agents: DetailsAgents(source: source, fleet: rows(keeping: source.row), face: { pictures[$0] },
                                  read: { try await computer.agentDetails(agentId: $0, limit: 1) }), openAlfonso: { _ in })
    }

    func home(provider: QuietPageProvider, current: AgentFleetRow) -> HomeViewController {
        let home = HomeViewController(pageProvider: provider)
        home.loadViewIfNeeded()
        home.setFleet(rows(keeping: current).map { row in
            DockItem(agentID: row.id, displayName: row.displayName ?? row.id, avatar: pictures[row.id],
                     waitingCount: row.id == "CORAL" ? 2 : 0, isBlocking: false,
                     quietMark: QuietMark(row.quiet), chatStartLine: row.saysStoppedByError ? "Stopped by an error" : nil)
        }, focusedID: current.id, mainAgentID: "ALE")
        home.setAttention(count: 0, showsBell: false)
        return home
    }

    private func rows(keeping current: AgentFleetRow) -> [AgentFleetRow] {
        agents.map { row in
            if row.id == current.id { return current }
            var row = row
            row.quietLayers = row.id == "MO" ? [disturb] : [disturb, timedSleep]
            return row
        }
    }

    private static func time(_ hour: Int, _ minute: Int) -> Int64 {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: hour, minute: minute))!
        return Int64(date.timeIntervalSince1970 * 1000)
    }
}

private struct QuietRenderComputer: ManagementClient {
    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.agentDetails.rawValue || method == FedOperation.agentSwitchHarness.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.boardState.rawValue {
            return FleetTestReplies.data(["sessionId": "chat", "roomId": "quiet-board", "vocabulary": "board-wire-v1",
                                          "servedSeq": 1, "blocks": [], "lanes": ["status"], "laneBlocks": []])
        }
        if method == FedOperation.agentDetails.rawValue {
            let harness = HarnessMoveWords.Harness.openCode
            let result: [String: Any] = ["timeline": ["events": []], "project": ["id": "project", "name": "Alfonso"],
                "runnerHarness": harness.rawValue, "runnerModule": harness.runner,
                "runnerHeadModel": ["provider": "anthropic", "model": "claude-opus-5-5"]]
            return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": result]), method: method)
        }
        throw URLError(.unsupportedURL)
    }
}
