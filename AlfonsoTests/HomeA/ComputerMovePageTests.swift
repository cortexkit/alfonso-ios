import AvatarStage
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Moving a Fonso to another computer on the real Setup tab: the row, the sheet and the card.
@MainActor @Suite(.serialized)
struct ComputerMovePageTests {
    @Test func aComputerThatOffersNoMoveLeavesThePageAsItWas() async throws {
        let host = try await Host(offers: ComputerMoveWire.operations.subtracting([FedOperation.agentMoveStatus.rawValue]))
        defer { host.close() }
        try #require(await WatchTestSupport.eventually { host.control(HarnessMoveWords.open) != nil })
        await WatchTestSupport.settle()
        #expect(!host.words.contains("Computer") && host.control(ComputerMoveWords.open) == nil)
    }

    @Test func aMoveGoesFromTheRowThroughTheSheetToTheCard() async throws {
        let host = try await Host()
        defer { host.close() }
        try #require(await WatchTestSupport.eventually { host.control(ComputerMoveWords.open) != nil })
        #expect(host.words.contains("Computer") && host.words.contains("Studio"))
        await host.rig.studio.answer(.agentArchiveTargets, try host.rig.targets([MoveSamples.d: ["can_take": true, "reasons": []]]))
        try await host.openSheet()

        #expect(host.words.contains("Move Cedar to another computer") || host.spoken.contains("Move Cedar to another computer"))
        #expect(host.target(MoveSamples.a) == nil)
        #expect(host.target(MoveSamples.b)?.accessibilityTraits.contains(.selected) == true)
        #expect(host.target(MoveSamples.c)?.isEnabled == false)
        #expect(host.words.contains("Cedar stops on Studio and carries on on Home. Its chats, memory, notes and settings move with it. "
            + "It moves only while it’s idle."))
        // Picking sends nothing and changes the button.
        try host.tap(host.target(MoveSamples.d))
        #expect(host.control("Move to Laptop, then verify it’s you") != nil && host.control("Move to Home, then verify it’s you") == nil)
        try host.tap(host.target(MoveSamples.b))
        #expect(await host.rig.studio.count(.agentMove) == 0)
        #expect(host.symbol(on: "Move to Home, then verify it’s you") == DeviceOwnerCheck.current().symbol)

        await host.rig.studio.hold(.agentMove)
        await host.rig.studio.answer(.agentMoveStatus, try MoveSamples.result(MoveSamples.move(["peer_name": "Home"])))
        try host.tap(host.control("Move to Home, then verify it’s you"))
        try #require(await WatchTestSupport.eventually { host.control("Move to Home, then verify it’s you")?.isEnabled == false })
        #expect(host.control("Cancel")?.isEnabled == false && host.page.presentedViewController?.isModalInPresentation == true)
        await host.rig.studio.release()
        try #require(await WatchTestSupport.eventually { host.page.presentedViewController == nil })
        try #require(await WatchTestSupport.eventually { host.control(ComputerMoveWords.stop) != nil })
        #expect(host.words.contains("Moving to Home"))
        // Nothing else can be begun meanwhile.
        #expect(host.control(ComputerMoveWords.open) == nil && host.control(HarnessMoveWords.open) == nil)
        #expect(try await host.rig.studio.keys(.agentMove) == ["key-1"])

        await host.rig.studio.answer(.agentMoveAbort, try MoveSamples.result(MoveSamples.move([
            "peer_name": "Home", "abort_requested": ["reason": "operator"]])))
        try host.tap(host.control(ComputerMoveWords.stop))
        try #require(await WatchTestSupport.eventually { host.words.contains("Stopping the move…") })
        #expect(host.control(ComputerMoveWords.stop) == nil)
    }

    @Test func aRefusalStandsInTheSheetAndTheNextPickClearsIt() async throws {
        let host = try await Host()
        defer { host.close() }
        await host.rig.studio.answer(.agentArchiveTargets, try host.rig.targets([MoveSamples.d: ["can_take": true, "reasons": []]]))
        await host.rig.studio.answer(.agentMove, try MoveSamples.named("project-folder-missing", in: "folder-missing").answer)
        try await host.openSheet()
        try host.tap(host.control("Move to Home, then verify it’s you"))
        let words = "Computer B has no folder for the project “Field notes” yet. Choose one there first: open Alfonso on Computer B, then Projects & Workspaces."
        try #require(await WatchTestSupport.eventually { host.words.contains(words) })
        #expect(host.control("Move to Home, then verify it’s you")?.isEnabled == true && host.control("Cancel")?.isEnabled == true)
        try host.tap(host.target(MoveSamples.d))
        #expect(!host.words.contains(words))
        try host.tap(host.control("Cancel"))
        try #require(await WatchTestSupport.eventually { host.page.presentedViewController == nil })
        #expect(!host.rig.model.isMoving)
    }

    @Test func thePickedComputerSaysWhatThePersonMustKnow() async throws {
        let host = try await Host(homeIsOff: true)
        defer { host.close() }
        await host.rig.studio.answer(.agentArchiveTargets, try host.rig.targets([MoveSamples.d: ["can_take": true, "reasons": []]]))
        try await host.openSheet()
        let away = "Home isn’t connected. Until it is, Cedar can’t answer, and you can still stop the move."
        let unpaired = "This phone isn’t paired with Laptop. After the move you can’t reach Cedar from here until you add it."
        #expect(host.words.contains("Not connected · Last heard from 3 h ago") && host.words.contains(away))
        #expect(host.words.contains("Not paired with this phone · can take it") && !host.words.contains(unpaired))
        try host.tap(host.target(MoveSamples.d))
        #expect(!host.words.contains(away) && host.words.contains(unpaired))
        #expect(host.control("Move to Laptop, then verify it’s you")?.isEnabled == true)
    }

    @Test func aListThatCannotBeReadHasATryAgain() async throws {
        let host = try await Host()
        defer { host.close() }
        await host.rig.studio.answer(.agentArchiveTargets, .lost)
        try await host.openSheet(ready: ComputerMoveWords.unread)
        await host.rig.studio.answer(.agentArchiveTargets, try host.rig.targets())
        try host.tap(host.control(ComputerMoveWords.tryAgain))
        try #require(await WatchTestSupport.eventually { host.control("Move to Home, then verify it’s you") != nil })
    }

    @Test func thePageStopsReadingInTheBackgroundAndFindsTheMoveAgain() async throws {
        let host = try await Host(move: [:])
        defer { host.close() }
        try #require(await WatchTestSupport.eventually { host.rig.pauses.isWaiting })
        host.page.setSceneState(.background)
        await WatchTestSupport.settle()
        #expect(!host.rig.pauses.isWaiting)
        host.page.setSceneState(.foregroundActive)
        try #require(await WatchTestSupport.eventually { host.rig.pauses.isWaiting })
        try #require(await WatchTestSupport.eventually { host.control(ComputerMoveWords.stop) != nil })
        host.page.selectTab(.team)
        await WatchTestSupport.settle()
        #expect(!host.rig.pauses.isWaiting)
    }

    /// Every sentence has its whole height, also at the largest text size, on the sheet and in every state of the card.
    @Test(arguments: ["light", "dark", "largest"])
    func theSheetAndEveryStateOfTheCardHaveRoomForTheirWords(_ appearance: String) async throws {
        let sheet = try await Host(appearance: appearance, homeIsOff: true)
        await sheet.rig.studio.answer(.agentArchiveTargets, try sheet.rig.targets([
            MoveSamples.b: ["reasons": [["kind": "waits_for_module", "module": "colliculus"]]],
            MoveSamples.c: ["reasons": [["kind": "version_pair_untested", "module": "magic-context"]]],
            MoveSamples.d: ["can_take": true, "reasons": []],
        ]))
        try sheet.capture("row")
        try await sheet.openSheet()
        sheet.expectRoom("sheet")
        try sheet.capture("sheet-not-connected")
        try sheet.tap(sheet.target(MoveSamples.d))
        sheet.expectRoom("sheet unpaired")
        try sheet.capture("sheet-not-paired")
        await sheet.rig.studio.answer(.agentMove, try MoveSamples.named("session-active", in: "admission").answer)
        try sheet.tap(sheet.control("Move to Laptop, then verify it’s you"))
        try #require(await WatchTestSupport.eventually { sheet.rig.model.startNotice != nil && !sheet.rig.model.isStarting })
        await WatchTestSupport.settle()
        sheet.expectRoom("sheet refused")
        try sheet.capture("sheet-refused")
        sheet.close()

        let states: [(String, [String: Any], (MoveRig) -> Void)] = [
            ("moving", ["step": "sealed", "status": NSNull()], { _ in }),
            ("waiting", [:], { $0.fleet.computers[1].isConnected = false }),
            ("too-late", [:], { $0.fleet.confirmedMember = MoveSamples.b }),
            ("stopping", ["abort_requested": ["reason": "operator"]], { _ in }),
            ("held", ["step": "exported", "status": "contract_violation", "hold": ["code": "x", "module_id": "colliculus"]], { _ in }),
            ("stop-stuck", ["step": "exported", "status": "abort_stuck", "abort_requested": ["reason": "operator"],
                            "hold": ["code": "x", "module_id": "colliculus"]], { _ in }),
            ("moved", ["step": "released"], { _ in }),
            ("moved-with-losses", ["step": "released", "losses": [
                ["participant": "colliculus", "reason": "optional_participant_absent", "count": 1]]], { _ in }),
            ("stopped", ["step": "aborted", "reason": "operator"], { _ in }),
            ("refused", ["step": "aborted", "reason": "diverged", "detail": ["module_id": "basal", "state": "advanced"]], { _ in }),
        ]
        for (name, changes, place) in states {
            let host = try await Host(appearance: appearance, move: changes.merging(["peer_name": "Home"]) { $1 }, place: place)
            try #require(await WatchTestSupport.eventually { host.rig.model.card != nil && host.cardIsDrawn })
            host.expectRoom(name)
            #expect(host.words.allSatisfy { !$0.contains(ComputerMoveWords.nameMark) && !$0.contains("_") }, "\(name)")
            #expect(host.spoken.allSatisfy { !$0.contains(ComputerMoveWords.nameMark) }, "\(name)")
            try host.capture("card-\(name)")
            host.close()
        }
    }
}

/// The real Details page over fake computers, with the Setup tab in front.
@MainActor private final class Host {
    let rig = MoveRig()
    let page: DetailsScreen
    private let source: AgentPageSource
    private let window: UIWindow
    private let previous: UIWindow?
    private let appearance: String
    private let restoreAnimations = UIView.areAnimationsEnabled

    /// `move` is a move under way when the page opens, as changes to the recorded one.
    init(appearance: String = "light", offers: Set<String> = ComputerMoveWire.operations, homeIsOff: Bool = false,
         move: [String: Any]? = nil, place: (MoveRig) -> Void = { _ in }) async throws {
        self.appearance = appearance
        let harness = HarnessMoveWords.Harness.openCode
        await rig.studio.offer(offers.union([FedOperation.agentDetails.rawValue, FedOperation.agentSwitchHarness.rawValue]))
        await rig.studio.answer(.agentDetails, try MoveSamples.result([
            "timeline": ["events": []], "runnerHarness": harness.rawValue, "runnerModule": harness.runner,
            "runnerHeadModel": ["provider": "anthropic", "model": "claude-opus-5-5"],
        ] as [String: Any]))
        if homeIsOff {
            rig.fleet.computers[1].isConnected = false
            rig.fleet.computers[1].lastHeard = MoveRig.now - 3 * 3_600
        }
        place(rig)
        try await rig.ready()
        if let move {
            // An end is found only for a start that this phone still knows.
            rig.starts[MoveSamples.agentID] = .init(computer: rig.studio.computerID, target: MoveSamples.b, key: "own", sentAt: MoveRig.now)
            let record = try MoveSamples.move(move.merging(["request_key": "own"]) { $1 })
            await rig.studio.answer(.agentMoves, try MoveSamples.moves([record]))
            await rig.studio.answer(.agentMoveStatus, try MoveSamples.result(record))
        }

        let row = try JSONDecoder().decode(AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: [
            "agentId": MoveSamples.agentID, "displayName": "Cedar", "activity": "idle",
            "residence": ["harness": harness.rawValue, "state": "active", "session": "story"],
        ] as [String: Any]))
        source = AgentPageSource(row: row, client: rig.studio, computerMove: rig.model)
        source.setHolderName("Studio")
        source.update(row: row, needsYou: [], creature: try await Self.creature())
        let studio = rig.studio
        let route = DetailsRoute(computerKey: studio.computerID, harness: harness.rawValue, session: "story", agentName: "Cedar",
                                 tint: source.tint, agentID: source.agentID, requestedTab: .setup)
        page = DetailsScreen(route: route, steps: nil, context: nil, sceneState: .foregroundActive, now: { MoveRig.now },
                             agents: DetailsAgents(source: source, fleet: [row], face: { _ in nil },
                                                   read: { try await studio.agentDetails(agentId: $0, limit: 1) }))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = appearance == "dark" ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = appearance == "largest" ? .accessibilityExtraExtraExtraLarge : .large
        UIView.setAnimationsEnabled(false)
        let navigation = RootNavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        _ = await WatchTestSupport.eventually(seconds: 5) { self.words.contains("Model") && (self.rig.model.offered || offers.count < 5) }
    }

    /// The creature of one fixed seed, drawn once.
    private static var drawn: UIImage?
    private static func creature() async throws -> UIImage {
        if let drawn { return drawn }
        let spec = AvatarStageCast.Seed(id: "Cedar", kind: .wildV4).creature()
        let avatar = ResolvedAgentAvatar(agentId: "Cedar", fingerprint: "Cedar", genome: Data(spec.genome).map { String(format: "%02x", $0) }.joined(),
                                         type: "creature.wild", version: 4)
        let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 96, height: 96), scale: 3)
        await AvatarRenderer.shared.prepare([request])
        let image = try #require(AvatarRenderer.shared.cachedImage(request))
        drawn = image
        return image
    }

    func close() {
        page.setSceneState(.background)
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
        UIView.setAnimationsEnabled(restoreAnimations)
    }

    private var front: UIView {
        window.layoutIfNeeded()
        let view: UIView = page.presentedViewController?.view ?? page.view
        view.layoutIfNeeded()
        return view
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.isHidden ? [] : [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    var words: [String] { descendants(of: front).compactMap { ($0 as? UILabel)?.text } }
    var spoken: [String] { descendants(of: front).compactMap(\.accessibilityLabel) }
    var cardIsDrawn: Bool {
        let title: String? = switch rig.model.card {
        case .moving(let title, _, _, _, _), .stuck(let title, _, _), .done(let title, _, _), .stopped(let title, _, _): title
        case nil: nil
        }
        return title.map(words.contains) ?? false
    }

    func control(_ label: String) -> UIControl? {
        descendants(of: front).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == label }
    }

    func target(_ member: String) -> UIControl? {
        descendants(of: front).compactMap { $0 as? UIControl }.first { $0.accessibilityIdentifier == "computer-move-target-\(member)" }
    }

    func symbol(on label: String) -> String? { (control(label) as? PaperButton)?.symbol }

    func tap(_ control: UIControl?) throws {
        let control = try #require(control)
        try #require(control.isEnabled)
        var ancestor = control.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                scroll.scrollRectToVisible(control.convert(control.bounds.insetBy(dx: 0, dy: -6), to: scroll), animated: false)
            }
            ancestor = view.superview
        }
        window.layoutIfNeeded()
        let hit = window.hitTest(control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window), with: nil)
        try #require(hit === control || hit?.isDescendant(of: control) == true, "covered by \(String(describing: hit))")
        control.sendActions(for: .touchUpInside)
    }

    func openSheet(ready: String? = nil) async throws {
        try #require(await WatchTestSupport.eventually { self.control(ComputerMoveWords.open) != nil })
        try tap(control(ComputerMoveWords.open))
        try #require(await WatchTestSupport.eventually {
            guard self.page.presentedViewController?.viewIfLoaded?.window != nil else { return false }
            return ready.map(self.words.contains) ?? (self.target(MoveSamples.b) != nil)
        })
    }

    /// Every label is as tall as its words at its width, and inside the page's width.
    func expectRoom(_ state: String) {
        let width = front.bounds.width
        for label in descendants(of: front).compactMap({ $0 as? UILabel }) where label.text?.isEmpty == false && label.numberOfLines == 0 {
            let needed = label.sizeThatFits(CGSize(width: label.bounds.width + 1, height: .greatestFiniteMagnitude)).height
            #expect(needed <= label.bounds.height + 1.5, "\(appearance) \(state): \(label.text ?? "")")
            let frame = label.convert(label.bounds, to: front)
            #expect(frame.minX >= -0.5 && frame.maxX <= width + 0.5, "\(appearance) \(state): \(label.text ?? "")")
        }
    }

    func capture(_ state: String) throws {
        guard let folder = try TestRenders.folder("computer-move/\(appearance)") else { return }
        func write(_ name: String) throws {
            window.layoutIfNeeded()
            let image = try UIKitComparison.capture(window)
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(image.png, named: name)
            try image.writeAccessibility(to: folder, named: name)
        }
        try write(state)
        // At the largest size the rest can be below the first screen.
        guard appearance == "largest" else { return }
        let scroller: UIScrollView? = page.presentedViewController == nil ? page.list
            : descendants(of: front).compactMap { $0 as? UIScrollView }.first
        guard let scroller else { return }
        let end = scroller.contentSize.height + scroller.adjustedContentInset.bottom - scroller.bounds.height
        guard end > 0 else { return }
        let start = scroller.contentOffset
        defer { scroller.setContentOffset(start, animated: false) }
        scroller.setContentOffset(CGPoint(x: start.x, y: end), animated: false)
        try write("\(state)-scrolled")
    }
}
