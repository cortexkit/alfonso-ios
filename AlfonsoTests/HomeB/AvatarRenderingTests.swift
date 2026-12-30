import AvatarKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct AvatarRenderingTests {
    private let size = CGSize(width: 40, height: 40)

    private var validAvatar: ResolvedAgentAvatar {
        ResolvedAgentAvatar(
            agentId: "agent-avatar",
            fingerprint: "fingerprint-avatar",
            genome: String(
                repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
            type: classicAvatarType,
            version: 2)
    }

    private func genome() throws -> [UInt8] {
        try #require(AvatarRenderer.genomeBytes(fromHex: validAvatar.genome))
    }

    private func fleetAvatar(id: String = "agent-avatar", activity: String = "busy") throws -> AgentFleetAvatarRow {
        let data = try JSONSerialization.data(withJSONObject: ["agentId": id, "activity": activity])
        return AgentFleetAvatarRow(
            agent: try JSONDecoder().decode(AgentFleetRow.self, from: data),
            resolvedAvatar: ResolvedAgentAvatar(
                agentId: id, fingerprint: id, genome: validAvatar.genome,
                type: validAvatar.type, version: validAvatar.version))
    }

    @Test func homeConsumersRequestTheirOwnLayoutSizesWithTheAgentsMood() throws {
        let row = try fleetAvatar()
        let moods: [Mood] = [.working, .waiting, .sleepy, .blocked, .neutral]
        for mood in moods {
            let dock = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .dock, scale: 3, mood: mood))
            let board = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .board, scale: 3, mood: mood))
            let details = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .details, scale: 3, mood: mood))
            let composer = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .composer, scale: 3, mood: mood))
            #expect(dock.size == CGSize(width: AlfonsoDockView.restingDiameter, height: AlfonsoDockView.restingDiameter))
            #expect(board.size == CGSize(width: AgentBoardPageController.creaturePointSize, height: AgentBoardPageController.creaturePointSize))
            #expect(details.size == CGSize(width: AgentDetailsPageController.creaturePointSize, height: AgentDetailsPageController.creaturePointSize))
            #expect(board.size.width > dock.size.width)
            #expect(details.size.width > dock.size.width)
            #expect(composer.size == dock.size)
            #expect([dock, board, details, composer].allSatisfy { $0.mood == mood && $0.avatar == dock.avatar && $0.scale == 3 })
            #expect(!dock.withoutGroundShadow && !board.withoutGroundShadow && !details.withoutGroundShadow)
            #expect(composer.withoutGroundShadow)
        }
    }

    private func board(_ items: BoardLaneItem...) -> AgentCreatureMood.BoardFacts {
        .init(lanes: items.enumerated().map { index, item in
            .lane(BoardLaneBlock(id: "lane-\(index)", title: "Lane", status: "Working", updatedAtMs: 0, items: [item]))
        })
    }

    @Test func moodTakesTheFirstMatchingFleetAttentionClockOrBoardRule() {
        let externalWait = BoardLaneItem(id: "wait", text: "CI", state: "blocked", wait: .init(on: "ci", sinceMs: 0))
        let blocked = board(externalWait)
        let now = Date(timeIntervalSince1970: 90_000)
        func mood(_ activity: String?, _ at: Int64?, waiting: Bool = false,
                  board: AgentCreatureMood.BoardFacts? = nil, now time: Date? = nil) -> Mood {
            AgentCreatureMood.resolve(activity: activity, activityAtMs: at, needsYou: waiting, board: board, now: time ?? now)
        }
        #expect(mood("busy", 0, waiting: true, board: blocked) == .working)
        // A silent computer's last word isn't proof that the agent still works.
        #expect(AgentCreatureMood.resolve(activity: "busy", activityAtMs: nil, needsYou: false, board: nil, now: now,
                                          computerAnswers: false) == .neutral)
        #expect(AgentCreatureMood.resolve(activity: "busy", activityAtMs: nil, needsYou: true, board: nil, now: now,
                                          computerAnswers: false) == .waiting)
        // A paused turn rests, unless something waits for the person.
        #expect(mood("paused", nil, board: blocked) == .sleepy && mood("paused", nil, waiting: true) == .waiting)
        #expect(mood("idle", 0, waiting: true, board: blocked) == .waiting)
        #expect(mood("idle", 0, board: blocked) == .sleepy)
        #expect(mood("idle", nil, board: blocked) == .blocked)
        #expect(mood("idle", nil) == .neutral)
        #expect(mood("unknown", nil, waiting: true) == .waiting)
        #expect(mood(nil, nil, board: blocked) == .blocked)
        #expect(mood("future-activity", 0) == .sleepy)
        #expect(mood("future-activity", nil) == .neutral)
        #expect(mood(nil, nil) == .neutral)

        let boundary = Date(timeIntervalSince1970: 86_400.125)
        #expect(mood("idle", 125, now: boundary.addingTimeInterval(-0.001)) == .neutral)
        #expect(mood("idle", 125, board: blocked, now: boundary) == .blocked)
        #expect(mood("idle", 125, now: boundary.addingTimeInterval(0.001)) == .sleepy)
    }

    @Test func renderCreatureMoodContactSheet() async throws {
        guard let folder = try TestRenders.folder("") else { return }
        let row = try fleetAvatar()
        let moods: [Mood] = [.working, .waiting, .sleepy, .blocked, .neutral]
        let sizes: [(String, HomeShellLiveCoordinator.CreatureConsumer)] = [
            ("Dock", .dock), ("Board", .board), ("Details", .details),
        ]
        let requests = try sizes.map { _, consumer in
            try moods.map { mood in
                try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: consumer, scale: 3, mood: mood))
            }
        }
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        await renderer.prepare(requests.flatMap { $0 })
        let images = try requests.map { group in
            try group.map { try #require(renderer.cachedImage($0)) }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let labelGutter: CGFloat = 34
        let width: CGFloat = 630 + labelGutter
        let panelHeight: CGFloat = 382
        let png = UIGraphicsImageRenderer(size: CGSize(width: width, height: 2 * panelHeight), format: format).pngData { context in
            for (panel, style) in [UIUserInterfaceStyle.light, .dark].enumerated() {
                let top = CGFloat(panel) * panelHeight
                let traits = UITraitCollection(userInterfaceStyle: style)
                UIColor.systemBackground.resolvedColor(with: traits).setFill()
                context.fill(CGRect(x: 0, y: top, width: width, height: panelHeight))
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor.label.resolvedColor(with: traits),
                ]
                func title(_ text: String, _ x: CGFloat, _ y: CGFloat) {
                    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
                }
                title(style == .light ? "Light" : "Dark", 12, top + 16)
                for (column, mood) in moods.enumerated() {
                    title(mood.rawValue.capitalized, 105 + labelGutter + CGFloat(column) * 106, top + 16)
                }
                for (index, group) in images.enumerated() {
                    let centerY = top + 88 + CGFloat(index) * 108
                    title("\(sizes[index].0) · \(Int(group[0].size.width)) pt", 12, centerY - 7)
                    for (column, image) in group.enumerated() {
                        let centerX = 129 + labelGutter + CGFloat(column) * 106
                        image.draw(at: CGPoint(x: centerX - image.size.width / 2, y: centerY - image.size.height / 2))
                    }
                }
            }
        }
        try png.write(to: folder.appendingPathComponent("contact-sheet.png"))
    }

    @Test func blockedRequiresAReadBoardWithAnUnendedExternalWaitAndNoActiveLaneItem() {
        func item(_ state: String, wait: BoardLaneWait? = nil) -> BoardLaneItem {
            BoardLaneItem(id: "item", text: "Item", state: state, wait: wait)
        }
        let ci = BoardLaneWait(on: "ci", sinceMs: 0)
        var terminal = ci
        terminal.refState = "terminal"
        var rotten = ci
        rotten.rotten = true
        let futureState = item("future-state", wait: ci)
        let wait = item("blocked", wait: ci)
        func mood(_ board: AgentCreatureMood.BoardFacts?) -> Mood {
            AgentCreatureMood.resolve(activity: "idle", activityAtMs: nil, needsYou: false, board: board, now: Date())
        }
        #expect(mood(nil) == .neutral)
        #expect(mood(board()) == .neutral)
        #expect(mood(board(item("blocked"))) == .neutral)
        #expect(mood(board(item("blocked", wait: .init(on: "user", sinceMs: 0)))) == .neutral)
        #expect(mood(board(item("blocked", wait: terminal), item("blocked", wait: rotten))) == .neutral)
        #expect(mood(board(futureState)) == .neutral)
        #expect(mood(board(item("active"), wait)) == .neutral)
        #expect(mood(board(wait, item("active"))) == .neutral)
        #expect(mood(board(wait, item("done"), futureState)) == .blocked)
    }

    @Test func pollPagePreparationIsBoundedToFocusAndImmediateNeighbours() throws {
        let order = (0..<12).map { "agent-\($0)" }
        let rows = try order.map { try fleetAvatar(id: $0) }
        func requests(_ focus: String?) -> [AvatarRenderer.Request] {
            HomeShellLiveCoordinator.pageCreatureRequests(
                rows: rows, dockOrder: order, focusedID: focus, scale: 3, moods: [order[6]: .waiting])
        }
        let middle = requests(order[6])
        #expect(middle.count == 6)
        #expect(Set(middle.map(\.avatar.agentId)) == Set([order[5], order[6], order[7]]))
        #expect(middle.filter { $0.mood == .waiting }.map(\.avatar.agentId) == [order[6], order[6]])
        for id in [order[5], order[6], order[7]] {
            #expect(Set(middle.filter { $0.avatar.agentId == id }.map(\.size.width)) ==
                    Set([AgentBoardPageController.creaturePointSize, AgentDetailsPageController.creaturePointSize]))
        }
        #expect(Set(requests(order[0]).map(\.avatar.agentId)) == Set(order.prefix(2)))
        #expect(Set(requests(order[11]).map(\.avatar.agentId)) == Set(order.suffix(2)))
        #expect(requests(nil).isEmpty)
        #expect(requests("not-docked").isEmpty)
    }

    @Test func aMissingPageRasterIsOnlyLookedUpNeverDrawnSynchronously() async throws {
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        let row = try fleetAvatar()
        let request = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .board, scale: 3, mood: .working))
        #expect(renderer.cachedImage(request) == nil)
        #expect(tally.calls == 0)
        await renderer.prepare([request])
        #expect(renderer.cachedImage(request) != nil)
        #expect(tally.calls == 1)
    }

    @Test func boardCreatureSwapsDockFallbackForFrameSizedPixelsWithoutResizing() async throws {
        let row = try fleetAvatar()
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let source = AgentPageSource(row: row.agent, client: PageArtifactClient())
        let host = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let scale = window.screen.scale
        let dock = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .dock, scale: scale, mood: .neutral))
        let board = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .board, scale: scale, mood: .neutral))
        await renderer.prepare([dock])
        source.update(row: row.agent, needsYou: nil, creature: renderer.cachedImage(dock))
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try #require(await WatchTestSupport.eventually { CreatureAnchor.find(.board, in: host.view)?.image === source.boardCreature })
        let anchor = try #require(CreatureAnchor.find(.board, in: host.view))
        let frame = anchor.frame
        #expect(anchor.image?.cgImage?.width == Int(AlfonsoDockView.restingDiameter * scale))
        #expect(renderer.cachedImage(board) == nil)

        await renderer.prepare([board])
        source.setPageCreatures(board: renderer.cachedImage(board), details: nil)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        // Preparation publishes the observed image asynchronously.
        let deadline = ContinuousClock.now + .seconds(30)
        while anchor.image !== source.boardCreature, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(anchor.frame == frame)
        #expect(anchor.bounds.width == AgentBoardPageController.creaturePointSize)
        #expect(anchor.image?.cgImage?.width == Int(anchor.bounds.width * scale))
        #expect(anchor.image?.cgImage?.width != Int(AlfonsoDockView.restingDiameter * scale))
        let previous = anchor.image
        let waiting = try #require(HomeShellLiveCoordinator.creatureRequest(for: row, consumer: .board, scale: scale, mood: .waiting))
        source.setPageCreatures(board: renderer.cachedImage(waiting), details: nil, keepMissing: true)
        #expect(source.boardCreature === previous)
        await renderer.prepare([waiting])
        source.setPageCreatures(board: renderer.cachedImage(waiting), details: nil, keepMissing: true)
        try #require(await WatchTestSupport.eventually { anchor.image === source.boardCreature })
        #expect(anchor.image !== previous)
        #expect(anchor.frame == frame)
        source.setPageCreatures(board: nil, details: nil)
        #expect(source.boardCreature === source.creature, "off-screen sources must release large pixels")
    }

    @Test func largeRasterChurnCannotEvictDockPixelsOrExceedTheExistingBudget() {
        let cache = AvatarRasterCache()
        let dockSize = CGSize(width: AlfonsoDockView.restingDiameter, height: AlfonsoDockView.restingDiameter)
        let boardSize = CGSize(width: AgentBoardPageController.creaturePointSize, height: AgentBoardPageController.creaturePointSize)
        let dockKeys = (0..<20).map { key(fingerprint: "dock-\($0)", size: dockSize) }
        for request in dockKeys { _ = cache.image(for: request) { image(size: dockSize, scale: 3) } }
        let largeKeys = (0..<64).map { key(fingerprint: "board-\($0)", size: boardSize) }
        for request in largeKeys { _ = cache.image(for: request) { image(size: boardSize, scale: 3) } }
        #expect(dockKeys.allSatisfy { cache.cached($0) != nil })
        #expect(cache.cached(largeKeys[0]) == nil)
        #expect(cache.cached(largeKeys[63]) != nil)
        let largeBytes = largeKeys.compactMap { cache.cached($0) }.reduce(0) { $0 + AvatarRasterCache.cost(of: $1) }
        let dockBytes = dockKeys.compactMap { cache.cached($0) }.reduce(0) { $0 + AvatarRasterCache.cost(of: $1) }
        #expect(largeBytes <= 4 * 1_024 * 1_024)
        #expect(largeBytes + dockBytes <= 16 * 1_024 * 1_024)
    }

    @Test func aFullDockCacheStillHasRoomForSharpPagePixels() {
        let cache = AvatarRasterCache()
        let dockSize = CGSize(width: AlfonsoDockView.restingDiameter, height: AlfonsoDockView.restingDiameter)
        let dockImage = image(size: dockSize, scale: 3)
        let dockKeys = (0..<300).map { key(fingerprint: "dock-\($0)", size: dockSize) }
        for request in dockKeys { _ = cache.image(for: request) { dockImage } }
        let boardSize = CGSize(width: AgentBoardPageController.creaturePointSize, height: AgentBoardPageController.creaturePointSize)
        let boardKey = key(fingerprint: "board", size: boardSize)
        _ = cache.image(for: boardKey) { image(size: boardSize, scale: 3) }
        #expect(cache.cached(boardKey) != nil)
        let dockBytes = dockKeys.compactMap { cache.cached($0) }.reduce(0) { $0 + AvatarRasterCache.cost(of: $1) }
        #expect(dockBytes >= 12 * 1_024 * 1_024)
    }

    private func image(
        color: UIColor = .systemBlue,
        size: CGSize = CGSize(width: 4, height: 4),
        scale: CGFloat = 1
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func key(
        fingerprint: String = "fingerprint-0",
        type: String = "creature.classic",
        version: UInt32 = 2,
        mood: Mood = .neutral,
        size: CGSize = CGSize(width: 40, height: 40),
        scale: CGFloat = 3, withoutGroundShadow: Bool = false
    ) -> AvatarRasterKey {
        AvatarRasterKey(
            fingerprint: fingerprint,
            type: type,
            version: version,
            mood: mood,
            size: size,
            scale: scale,
            withoutGroundShadow: withoutGroundShadow)
    }

    @Test func absentAvatarDrawsNothingWithoutChangingReservedLayout() async throws {
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        let absent = AgentAvatarImageView()
        absent.configure(
            avatar: nil, size: size, scale: 3, mood: .neutral,
            renderer: renderer)
        let present = AgentAvatarImageView()
        present.configure(
            avatar: validAvatar, size: size, scale: 3, mood: .neutral,
            renderer: renderer)

        #expect(absent.image == nil)
        #expect(absent.intrinsicContentSize == size)
        #expect(present.intrinsicContentSize == absent.intrinsicContentSize)
        try #require(await WatchTestSupport.eventually { present.image != nil })
        #expect(tally.calls == 1, "absence synthesized or attempted to render a creature")
    }

    @Test func classicVersionTwoBuildsANonTrivialTreeThroughAvatarKit() throws {
        let tree = try renderTreeViaCore(
            genomeBytes: genome(), type: classicAvatarType, version: 2, mood: .neutral)

        #expect(tree.primitives.count > 10)
    }

    @Test func passesRoundedPixelDimensionsToTheCoreAndPreservesImageScale() async throws {
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let cases: [(CGFloat, CGFloat, Int)] = [(24.25, 2, 49), (44, 3, 132), (96, 1, 96)]
        for (points, scale, expectedPixels) in cases {
            let request = AvatarRenderer.Request(
                avatar: validAvatar, size: CGSize(width: points, height: points), scale: scale)
            await renderer.prepare([request])
            let image = try #require(renderer.cachedImage(request))
            let cgImage = try #require(image.cgImage)
            #expect(cgImage.width == expectedPixels)
            #expect(cgImage.height == expectedPixels)
            #expect(image.scale == scale)
            #expect(image.size.width == CGFloat(expectedPixels) / scale)
        }
    }

    @Test func invalidPixelSizeIsReportedWithoutPoisoningAValidSize() async throws {
        var diagnostics: [String] = []
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()),
            reportDiagnostic: { diagnostics.append($0) }, generate: tally.generator)
        let oversized = AvatarRenderer.Request(avatar: validAvatar, size: CGSize(width: 2049, height: 2049), scale: 1)
        let valid = AvatarRenderer.Request(avatar: validAvatar, size: size, scale: 3)
        await renderer.prepare([oversized])
        await renderer.prepare([oversized, valid])

        #expect(renderer.cachedImage(oversized) == nil)
        #expect(renderer.cachedImage(valid) != nil)
        #expect(tally.calls == 2)
        try #require(diagnostics.count == 1)
        #expect(diagnostics[0].contains("invalidArgument"))
    }

    @Test func dedicatedCallRenderReturnsPixelsWithoutPopulatingTheCache() async throws {
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        // At 2× the call image would fit the shared cache's large-image quota.
        let request = AvatarRenderer.Request(avatar: validAvatar, size: CGSize(width: 360, height: 360), scale: 2)
        let image = try #require(await renderer.render(request))
        #expect(image.cgImage?.width == 720)
        #expect(renderer.cachedImage(request) == nil)
        #expect(tally.calls == 1)
        #expect(tally.mainThreadCalls == 0)
    }

    @Test func versionOneAndUnknownTypesAreRefusedAsUnsupported() throws {
        let genome = try genome()
        #expect(throws: CoreRenderError.unsupportedVersion) {
            try renderTreeViaCore(
                genomeBytes: genome, type: classicAvatarType, version: 1, mood: .neutral)
        }
        #expect(throws: CoreRenderError.unsupportedType) {
            try renderTreeViaCore(
                genomeBytes: genome, type: "creature.future", version: 2, mood: .neutral)
        }
    }

    @Test func unsupportedRowsDrawBlankWithoutReportingAFault() async {
        var diagnostics: [String] = []
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()),
            reportDiagnostic: { diagnostics.append($0) }, generate: tally.generator)
        let versionOne = ResolvedAgentAvatar(
            agentId: validAvatar.agentId,
            fingerprint: validAvatar.fingerprint,
            genome: validAvatar.genome,
            type: classicAvatarType,
            version: 1)
        let unknown = ResolvedAgentAvatar(
            agentId: validAvatar.agentId,
            fingerprint: validAvatar.fingerprint,
            genome: validAvatar.genome,
            type: "creature.future",
            version: 2)

        let requests = [versionOne, unknown].map { AvatarRenderer.Request(avatar: $0, size: size, scale: 3) }
        await renderer.prepare(requests)
        #expect(requests.allSatisfy { renderer.image($0) == nil })
        #expect(diagnostics.isEmpty)
        #expect(tally.calls == 2, "blank results must come from asking the core about the unsupported rows")
    }

    /// The library draws a new type before it lists it for new Fonsos, so that no computer shows a picture that a phone can't draw.
    @Test(arguments: ["creature.folded-paper", "creature.abstract"]) func aTypeWithoutAModelIsDrawnFlat(_ type: String) async throws {
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        let seed = "9874ac90a64ce488cbf0ac1a21a3ce95"
        let flat = ResolvedAgentAvatar(agentId: "flat", fingerprint: "flat", genome: String(repeating: seed, count: 16_384 / (seed.count / 2)),
                                       type: type, version: 1)
        let calm = AvatarRenderer.Request(avatar: flat, size: CGSize(width: 96, height: 96), scale: 3)
        let working = AvatarRenderer.Request(avatar: flat, size: CGSize(width: 96, height: 96), scale: 3, mood: .working)
        await renderer.prepare([calm, working])
        let picture = try #require(renderer.image(calm))
        #expect(picture.size == calm.size)
        // A print has no face, so its outline has to show what the Fonso does.
        #expect(renderer.image(working)?.pngData() != picture.pngData())
        #expect(!AvatarStageView.supportsCreature(flat))
    }

    @Test func unsetAvatarVersionDrawsBlankWithoutChoosingARenderVersion() async {
        let tally = AvatarGenerationTally()
        var diagnostics: [String] = []
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()),
            reportDiagnostic: { diagnostics.append($0) }, generate: tally.generator)
        let unversioned = ResolvedAgentAvatar(
            agentId: validAvatar.agentId, fingerprint: validAvatar.fingerprint,
            genome: validAvatar.genome, type: validAvatar.type, version: nil)
        let request = AvatarRenderer.Request(avatar: unversioned, size: size, scale: 3)
        await renderer.prepare([request])
        #expect(renderer.image(request) == nil)
        #expect(tally.calls == 0)
        #expect(diagnostics.isEmpty)
    }

    @Test func malformedGenomeIsSurfacedAndStillDrawsBlank() async {
        var diagnostics: [String] = []
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()),
            reportDiagnostic: { diagnostics.append($0) }, generate: tally.generator)
        let malformed = ResolvedAgentAvatar(
            agentId: validAvatar.agentId,
            fingerprint: validAvatar.fingerprint,
            genome: "00",
            type: classicAvatarType,
            version: 2)

        let request = AvatarRenderer.Request(avatar: malformed, size: size, scale: 3)
        await renderer.prepare([request])
        #expect(renderer.image(request) == nil)
        #expect(diagnostics.count == 1)
        #expect(diagnostics.first?.contains("Malformed avatar genome") == true)
        #expect(tally.calls == 1)
    }

    @Test func rasterCacheHitsTheSameFullKeyWithoutRenderingAgain() throws {
        let cache = AvatarRasterCache()
        var renders = 0
        let request = key()

        let first = try #require(cache.image(for: request) {
            renders += 1
            return image(color: .systemBlue)
        })
        let second = try #require(cache.image(for: request) {
            renders += 1
            return image(color: .systemRed)
        })

        #expect(first === second)
        #expect(renders == 1)
    }

    @Test func rasterCacheKeyIncludesFingerprintAndEveryLibraryRenderTerm() throws {
        let cache = AvatarRasterCache()
        var renders = 0
        let base = key()
        let variants = [
            key(fingerprint: "fingerprint-1"),
            key(type: "creature.future"),
            key(version: 3),
            key(mood: .happy),
            key(withoutGroundShadow: true),
        ]
        let first = try #require(cache.image(for: base) {
            renders += 1
            return image()
        })

        for variant in variants {
            let changed = try #require(cache.image(for: variant) {
                renders += 1
                return image()
            })
            #expect(changed !== first)
        }
        #expect(renders == variants.count + 1)
    }

    @Test func sameFingerprintAcrossAgentIDsReusesRasterCache() async throws {
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        let otherAgent = ResolvedAgentAvatar(
            agentId: "agent-avatar-other",
            fingerprint: validAvatar.fingerprint,
            genome: validAvatar.genome,
            type: validAvatar.type,
            version: validAvatar.version)

        let request = AvatarRenderer.Request(avatar: validAvatar, size: size, scale: 3)
        let otherRequest = AvatarRenderer.Request(avatar: otherAgent, size: size, scale: 3)
        await renderer.prepare([request])
        await renderer.prepare([otherRequest])
        let first = try #require(renderer.image(request))
        let second = try #require(renderer.image(otherRequest))

        #expect(first === second)
        #expect(tally.calls == 1, "agent identity split a fingerprint-keyed raster")
    }

    @Test func sameAgentWithRerolledFingerprintMissesRasterCache() async throws {
        let tally = AvatarGenerationTally()
        let renderer = AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()), generate: tally.generator)
        let rerolled = ResolvedAgentAvatar(
            agentId: validAvatar.agentId,
            fingerprint: "fingerprint-rerolled",
            genome: validAvatar.genome,
            type: validAvatar.type,
            version: validAvatar.version)

        let original = AvatarRenderer.Request(avatar: validAvatar, size: size, scale: 3)
        let changed = AvatarRenderer.Request(avatar: rerolled, size: size, scale: 3)
        await renderer.prepare([original, changed])
        let before = try #require(renderer.image(original))
        let after = try #require(renderer.image(changed))

        #expect(before !== after)
        #expect(tally.calls == 2, "a re-roll reused the previous fingerprint's raster")
    }

    @Test func rasterCacheKeyIncludesSize() throws {
        let cache = AvatarRasterCache()
        var renders = 0
        let forty = try #require(cache.image(for: key()) {
            renders += 1
            return image(size: CGSize(width: 40, height: 40))
        })
        let renderedOneTwenty = cache.image(
            for: key(size: CGSize(width: 120, height: 120))
        ) {
            renders += 1
            return image(size: CGSize(width: 120, height: 120))
        }
        let oneTwenty = try #require(renderedOneTwenty)

        #expect(forty !== oneTwenty)
        #expect(renders == 2, "the 120pt request reused the 40pt raster")
    }

    @Test func rasterCacheKeyIncludesScreenScale() throws {
        let cache = AvatarRasterCache()
        var renders = 0
        let twoX = try #require(cache.image(for: key(scale: 2)) {
            renders += 1
            return image(size: size, scale: 2)
        })
        let threeX = try #require(cache.image(for: key(scale: 3)) {
            renders += 1
            return image(size: size, scale: 3)
        })

        #expect(twoX !== threeX)
        #expect(renders == 2)
    }

    @Test func rasterCacheEvictsTheLeastRecentlyUsedImage() throws {
        let sample = image()
        let cache = AvatarRasterCache(byteLimit: AvatarRasterCache.cost(of: sample) * 2)
        let a = key(fingerprint: "fingerprint-1")
        let b = key(fingerprint: "fingerprint-2")
        let c = key(fingerprint: "fingerprint-3")
        var renders: [AvatarRasterKey: Int] = [:]
        func render(_ request: AvatarRasterKey) -> UIImage {
            renders[request, default: 0] += 1
            return image()
        }

        _ = cache.image(for: a) { render(a) }
        _ = cache.image(for: b) { render(b) }
        _ = cache.image(for: a) { render(a) }
        _ = cache.image(for: c) { render(c) }
        _ = cache.image(for: a) { render(a) }
        _ = cache.image(for: b) { render(b) }

        #expect(renders[a] == 1)
        #expect(renders[b] == 2)
        #expect(renders[c] == 1)
    }

    @Test func memoryWarningPurgesTheRasterCache() {
        let center = NotificationCenter()
        let warning = Notification.Name("AvatarRenderingTests.memoryWarning")
        let rasterCache = AvatarRasterCache()
        let resources = AvatarRenderResources(
            rasterCache: rasterCache,
            notificationCenter: center,
            memoryWarningName: warning)
        _ = rasterCache.image(for: key()) { image() }
        #expect(rasterCache.count == 1)

        center.post(name: warning, object: nil)

        #expect(rasterCache.count == 0)
        _ = resources
    }

    @Test func malformedAvatarDiagnosticCanBeReadBack() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let log = AvatarRenderDiagnosticLog(directory: directory)
        await log.record(
            "Malformed avatar genome: expected 1024 bytes, received 7.",
            at: Date(timeIntervalSince1970: 1_777_000_000))

        let summary = await log.summary()

        #expect(summary.contains("1 malformed avatar(s)"))
        #expect(summary.contains("expected 1024 bytes, received 7"))
    }
}
