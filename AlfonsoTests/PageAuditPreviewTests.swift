import AvatarKit
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct PageAuditPreviewTests {
    @Test(.enabled(if: PageAuditPreview.output != nil))
    func exportLightPages() async throws {
        let output = try #require(PageAuditPreview.output)
        let preview = try PageAuditPreview(output: output)
        try await preview.exportAgents()
        try await preview.exportRooms()
        try await preview.exportSettingsPages()
        try preview.exportContactSheets()
    }
}

@MainActor @Suite(.serialized)
struct ReleasedHerePreviewTests {
    nonisolated private static var output: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["RELEASED_HERE_OUT"] ?? env["TEST_RUNNER_RELEASED_HERE_OUT"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    @Test(.enabled(if: ReleasedHerePreviewTests.output != nil))
    func exportReleasedAgentPages() async throws {
        let output = try #require(Self.output)
        let preview = try PageAuditPreview(output: output)
        try await preview.exportReleasedAgentPages()
    }
}

@MainActor
private final class PageAuditPreview {
    nonisolated static var output: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PAGE_AUDIT_OUT"] ?? env["TEST_RUNNER_PAGE_AUDIT_OUT"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static let width: CGFloat = 402
    static let phoneHeight: CGFloat = 874
    let scene: UIWindowScene
    let output: URL
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures", isDirectory: true)
    private var tiles: [String: [(String, URL)]] = [:]
    private var exported = Set<String>()

    init(output: URL) throws {
        self.output = output
        scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func bytes(_ path: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(path)) }

    func object(_ path: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: bytes(path)) as? [String: Any])
    }

    func reply(_ path: String, nestedResult: Bool = false) throws -> Data {
        let value = try #require(try object(path)["reply"])
        if let text = value as? String {
            if !nestedResult { return Data(text.utf8) }
            let envelope = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            return try json(try #require(envelope["result"]))
        }
        if nestedResult, let envelope = value as? [String: Any] { return try json(try #require(envelope["result"])) }
        return try json(value)
    }

    func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    func screen(_ name: String, sheet: String, height: CGFloat = phoneHeight,
                style: UIUserInterfaceStyle = .light, controller: UIViewController,
                prepare: () throws -> Void = {}) async throws {
        let window = UIWindow(windowScene: scene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = .large
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: height)
        window.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        controller.view.frame = window.bounds
        window.layoutIfNeeded()
        try prepare()
        try await Task.sleep(for: .milliseconds(520))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.preferredRange = .standard
        var drawn = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drawn, "Could not draw \(name)")
        try #require(image.cgImage?.width == 1206, "\(name) must be 402 points at 3×")
        try #require(try save(image, name: name) > 10_000, "\(name) rendered too little content")
        tiles[sheet, default: []].append((name, output.appendingPathComponent("\(name).png")))
    }

    @discardableResult
    func save(_ image: UIImage, name: String) throws -> Int {
        try #require(exported.insert(name).inserted, "Duplicate PNG name: \(name)")
        let data = try #require(image.pngData())
        let destination = output.appendingPathComponent("\(name).png")
        try data.write(to: destination, options: .atomic)
        print("PAGE_AUDIT_PNG \(destination.path)")
        return data.count
    }

    func exportContactSheets() throws {
        for (screen, sources) in tiles.sorted(by: { $0.key < $1.key }) {
            let items = try sources.map { name, url in
                (name, try #require(UIImage(contentsOfFile: url.path)))
            }
            let tileWidth: CGFloat = 268
            let labelHeight: CGFloat = 28
            let columns = min(items.count, 3)
            let rows = stride(from: 0, to: items.count, by: columns).map {
                items[$0..<min($0 + columns, items.count)]
            }
            let heights = rows.map { row in
                row.map { labelHeight + ceil($0.1.size.height / $0.1.size.width * tileWidth) }.max() ?? 0
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let size = CGSize(width: tileWidth * CGFloat(columns), height: heights.reduce(0, +))
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                AgentPagePalette.UIColors.paper.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                var y: CGFloat = 0
                for (row, height) in zip(rows, heights) {
                    for (column, item) in row.enumerated() {
                        let x = CGFloat(column) * tileWidth
                        item.0.draw(at: CGPoint(x: x + 8, y: y + 6), withAttributes: [
                            .font: UIFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: UIColor.label,
                        ])
                        item.1.draw(in: CGRect(x: x, y: y + labelHeight, width: tileWidth,
                            height: item.1.size.height / item.1.size.width * tileWidth))
                    }
                    y += height
                }
            }
            try save(image, name: "sheet-\(screen)")
        }
    }
}

private final class PageAuditClient: ManagementClient {
    let replies: [String: Data]

    init(replies: [String: Data]) { self.replies = replies }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard let reply = replies[method] else { throw ManagementCallError(message: "No preview fixture for \(method)") }
        return reply
    }
}

@MainActor
private final class PageAuditHomeProvider: HomePageProviding {
    var board: () -> UIViewController
    var details: () -> UIViewController

    init(board: @escaping () -> UIViewController, details: @escaping () -> UIViewController) {
        self.board = board
        self.details = details
    }

    func boardController(for agentID: String) -> UIViewController { board() }
    func detailsController(for agentID: String) -> UIViewController { details() }
    func chatController(for agentID: String) -> UIViewController { UIViewController() }
}

@MainActor
private extension PageAuditPreview {
    func exportReleasedAgentPages() async throws {
        let renderer = AvatarRenderer()
        let genome = try String(decoding: bytes("avatarkit-wild-v1/wild-port-0005.hex"), as: UTF8.self)
        let released = try ReleasedHereSamples.row(ReleasedHereSamples.held)
        let agentID = try #require(released["agentId"] as? String)
        let avatar = ResolvedAgentAvatar(agentId: agentID, fingerprint: "wild-port-0005.hex",
            genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
        let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 112, height: 112), scale: 3)
        await renderer.prepare([request])
        let face = try #require(renderer.image(request))

        for (name, reason, style) in [
            ("moved-light", "held_elsewhere", UIUserInterfaceStyle.light),
            ("ended-dark", "registration_lost", .dark),
        ] {
            var wire = released
            var release = try ReleasedHereSamples.release(in: wire)
            // The page uses the simulator clock. Leave room for its minute tick.
            release["atMs"] = Int64(Date().addingTimeInterval(-7_500).timeIntervalSince1970 * 1_000)
            release["reason"] = reason
            wire["releasedHere"] = release
            let row = try ReleasedHereSamples.joined(wire)
            let source = AgentPageSource(row: row, client: PageAuditClient(replies: [:]))
            source.update(row: row, needsYou: nil, creature: face)
            let provider = PageAuditHomeProvider(board: {
                AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in })
            }, details: { UIViewController() })
            let home = HomeViewController(pageProvider: provider)
            home.loadViewIfNeeded()
            let displayName = try #require(row.displayName)
            let dock = DockItem(agentID: row.agentId, displayName: displayName, avatar: face,
                                waitingCount: 0, isBlocking: false)
            home.setFleet([dock], focusedID: row.agentId, mainAgentID: row.agentId)
            try await screen(name, sheet: "released-here", style: style, controller: home)
        }
    }

    func exportAgents() async throws {
        let suite = "page-audit-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AgentHistoryPreferences(defaults: defaults)
        let overview = try #require(try object("agent-fleet-overview-vectors-v1.1.json")["expectedReply"] as? [String: Any])
        let fleet = try JSONDecoder().decode([AgentFleetRow].self, from: json(try #require(overview["agents"])))
        let row = try #require(fleet.last)
        let renderer = AvatarRenderer()
        var faces: [String: UIImage] = [:]
        for (agent, file) in zip(fleet, ["wild-port-0005.hex", "wild-port-0007.hex", "wild-port-0005.hex", "wild-port-0007.hex"]) {
            let genome = try String(decoding: bytes("avatarkit-wild-v1/\(file)"), as: UTF8.self)
            let avatar = ResolvedAgentAvatar(agentId: agent.agentId, fingerprint: file,
                genome: genome.trimmingCharacters(in: .whitespacesAndNewlines), type: wildAvatarType, version: 1)
            let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 112, height: 112), scale: 3)
            await renderer.prepare([request])
            faces[agent.agentId] = try #require(renderer.image(request))
        }
        var board = try object("board-versions-v2/state.json")
        board["laneBlocks"] = try #require(try object("board-wire-v3.json")["laneBlocks"])
        let artifactReply = try reply("artifacts-list-v1/list-default.json")
        let artifactBody = try FedManagementClient.decodeReply(body: artifactReply, method: "artifact.list_for_user")
        func detailFixture(_ name: String) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: reply("agent-details-v1/\(name).json",
                nestedResult: true)) as? [String: Any])
        }
        var details = try detailFixture("running-first-page")
        details["closedAsks"] = try #require(try detailFixture("closed-asks-first")["closedAsks"])
        details["timeline"] = try #require(try detailFixture("timeline-first")["timeline"])
        let client = PageAuditClient(replies: [
            "board.state": try json(board),
            "agent.details": try json(details),
            "shells.list": try reply("shells-v1/list.json"),
            "artifact.list_for_user": artifactBody,
            "review.list": try reply("review-list-v1/first-page.json"),
        ])
        let cache = output.appendingPathComponent(".board-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let source = AgentPageSource(row: row, client: client, snapshots: BoardSnapshotStore(directory: cache), computerName: "Studio")
        source.update(row: row, needsYou: nil, creature: faces[row.agentId])
        await source.board?.refresh()
        await source.details.refresh()
        await source.shells.checkOffered()
        await source.shells.refresh()
        await source.artifacts.refresh()
        try #require(source.board?.board?.laneBlocks.isEmpty == false, "No fixture lanes loaded")
        try #require(!source.details.work.isEmpty, "No fixture work loaded")
        try #require(!source.shells.rows.isEmpty, "No fixture shells loaded")
        try #require(!source.artifacts.rows.isEmpty, "No fixture artifacts loaded")
        let dock = fleet.reversed().map { agent in
            DockItem(agentID: agent.agentId, displayName: agent.displayName ?? agent.agentId,
                     avatar: faces[agent.agentId], waitingCount: agent.pendingAskCount ?? 0, isBlocking: agent.agentId == row.agentId)
        }
        let provider = PageAuditHomeProvider(
            board: {
                AgentBoardPageController(source: source, defaults: defaults, openAsk: { _ in }, openConsent: { _ in })
            },
            details: { AgentDetailsPageController(source: source, preferences: preferences) })
        func home() -> HomeViewController {
            let controller = HomeViewController(pageProvider: provider)
            controller.loadViewIfNeeded()
            controller.setFleet(dock, focusedID: row.agentId, mainAgentID: row.agentId)
            controller.setAttention(count: 2, showsBell: true)
            return controller
        }
        let lanes = source.board?.board?.laneBlocks ?? []
        let laneIDs = AgentPagePresentation.orderedLanes(lanes, now: Date()).map(\.id)
        func folding(_ expanded: Bool) {
            source.laneOverrides = Dictionary(uniqueKeysWithValues: laneIDs.map { ($0, expanded) })
        }
        folding(false)
        try await screen("home-board-folded", sheet: "home-board", controller: home())
        folding(true)
        try await screen("home-board-open", sheet: "home-board", height: 1550, controller: home())
        defaults.set(AgentPageTab.artifacts.rawValue, forKey: AgentPageTab.storageKey)
        try await screen("home-artifacts", sheet: "artifacts", controller: home())
        defaults.set(AgentPageTab.board.rawValue, forKey: AgentPageTab.storageKey)
        for tab in AgentHistoryTab.allCases {
            preferences.tab = tab
            let controller = home()
            try await screen("details-\(tab.rawValue)", sheet: "agent-details", controller: controller) {
                controller.restoreSelection(HomeShellSelection(agentID: row.agentId, section: .alfonsos, pane: .details))
            }
        }
        let entry = try #require(source.details.work.first)
        let work = try WorkSessionDetails.decode(bytes("phone-session-facts-v4/details-usage.json"))
        try await screen("details-model-and-time", sheet: "work-card", height: 1100, controller:
            AgentWorkCard(entryID: entry.id, entryKind: entry.kind, model: source.details, tint: source.tint,
                loadSessionDetails: { _ in { work } }, openTranscript: { _ in {} }))
    }
}

@MainActor
private extension PageAuditPreview {
    func exportRooms() async throws {
        var list = [try object("rooms-operator-read-v1/rooms-list-unread.json")]
        for file in ["meeting-read.json", "adjourned-channel-read.json"] {
            let snapshot = try #require(try object("rooms-operator-v1/\(file)")["snapshot"] as? [String: Any])
            list.append(["room": try #require(snapshot["room"]), "memberCount": 1])
        }
        let posts = try reply("room-verified-words-v1/rooms-read-for-user.json", nestedResult: true)
        let closedPosts = try bytes("rooms-operator-v1/adjourned-channel-read.json")
        let client = PageAuditClient(replies: ["rooms.list_for_user": try json(["rooms": list]), "rooms.read_for_user": posts])
        let directory = AgentCreatureDirectory()
        let cacheDir = output.appendingPathComponent(".room-preview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let cache = RoomCacheStore(directory: cacheDir)
        let rooms = RoomsViewModel(clients: [client], computerKeys: ["studio-preview"], cache: cache, creatures: directory)
        await rooms.refreshRooms()
        try #require(!rooms.rooms.isEmpty, "No room list fixtures loaded")
        let placeholder = PageAuditHomeProvider(board: { UIViewController() }, details: { UIViewController() })
        let home = HomeViewController(pageProvider: placeholder)
        home.loadViewIfNeeded()
        home.makeSectionPage = { _ in RoomsListController(model: rooms, isTabVisible: false) }
        home.show(.rooms)
        home.setSectionAddAction({})
        try await screen("rooms-list-unread", sheet: "rooms-list", controller: home)
        let id = "rm_verified_words"
        await rooms.openRoom(id)
        try #require(!rooms.events.isEmpty, "No fixture posts loaded")
        try await screen("room-posts-and-composer", sheet: "room", controller: UINavigationController(
            rootViewController: RoomScreenController(model: rooms, roomId: id)))
        let closed = RoomsViewModel(clients: [PageAuditClient(replies: ["rooms.read_for_user": closedPosts])],
            computerKeys: ["studio-preview-closed"], cache: cache, creatures: directory)
        let closedID = "rm_operator_vector_adjourned"
        await closed.openRoom(closedID)
        try #require(closed.snapshot != nil, "No ended room fixture loaded")
        try await screen("room-ended", sheet: "room", controller: UINavigationController(
            rootViewController: RoomScreenController(model: closed, roomId: closedID)))
    }

    func exportSettingsPages() async throws {
        let suite = "page-audit-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let computers = ComputersModel()
        let attention = AttentionModel(defaults: defaults)
        let now = Date()
        computers.update([
            .init(key: "studio", name: "Studio", state: .answering, agentCount: 4),
            .init(key: "workshop", name: "Workshop", state: .checking, agentCount: 0),
            .init(key: "travel", name: "Travel", state: .notAnswering(lastAnswered: now.addingTimeInterval(-1_800)), agentCount: 2),
        ])
        attention.setMuted(true, computerKey: "travel")
        let placeholder = PageAuditHomeProvider(board: { UIViewController() }, details: { UIViewController() })
        func section(_ section: HomeSection, controller: UIViewController) -> HomeViewController {
            let home = HomeViewController(pageProvider: placeholder)
            home.loadViewIfNeeded()
            home.makeSectionPage = { _ in controller }
            home.show(section)
            return home
        }
        try await screen("computers-list", sheet: "computers", controller: section(.computers,
            controller: ComputersController(model: computers, attention: attention)))
        let studio = try #require(computers.computers.first)
        let connected = ComputerConnectionSnapshot(isReady: true, connectedVia: .relay, lanPathUnavailable: true)
        try await screen("computer-connection", sheet: "computer", controller: ComputerScreen(
            computerKey: studio.key, model: computers, attention: attention, snapshot: connected, canRemove: { true }))
        let device = DeviceApprovalHarness.center(
            service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        device.model.actionKey = .ready(phoneKeyID: DeviceApprovalVectors.approverKeyID)
        let removal = DeviceApprovalScreenModel(center: device)
        for (name, permission) in [("settings-standard", AppPermissionStatus.notAsked), ("settings-diagnostics", .notAllowed)] {
            let content = SettingsPage.Content(
                email: "reader@example.com", phoneName: "Reader’s phone", build: "Alfonso 1.1 (47)")
            try await screen(name, sheet: "settings", controller: SettingsPage(
                content: content, phoneRemoval: RemoveThisPhoneRow(screen: removal, style: .settingsCard),
                statuses: [.notifications: permission]))
        }
        let rawPermissions = try #require(try object("permissions-v1/list-all-holder-labels.json")["reply"])
        let permissionReply = try FedManagementClient.decodeReply(
            body: json(["result": rawPermissions]), method: "permissions.list_all")
        let permissions = PermissionsFleetViewModel(
            computers: [.init(id: "studio", name: "Studio", client: PageAuditClient(replies: ["permissions.list_all": permissionReply]))],
            resolveAgentNames: { _ in ["agent-alf": "Alf"] })
        await permissions.reload()
        try #require(!permissions.sections.isEmpty, "No permission grants loaded")
        try await screen("permissions-grants", sheet: "permissions", height: 1570,
            controller: PermissionsScreen(model: permissions, sceneState: .foregroundInactive))
        let revoke = try #require(permissions.sections.first?.grants.first)
        try await screen("permissions-revoke", sheet: "permissions",
            controller: PermissionsScreen(model: permissions, pendingRevoke: revoke, sceneState: .foregroundInactive))
        let emptyInventory = try json(["version": "audit-empty", "modules": [
            ["module": "claustrum", "status": "ok", "grants": [] as [String]],
        ]])
        let noPermissions = PermissionsFleetViewModel(
            computers: [.init(id: "studio", name: "Studio", client: PageAuditClient(replies: ["permissions.list_all": emptyInventory]))],
            resolveAgentNames: { _ in [:] })
        await noPermissions.reload()
        try await screen("permissions-empty", sheet: "permissions",
            controller: PermissionsScreen(model: noPermissions, sceneState: .foregroundInactive))
        let quota = QuotasModel(computers: [.init(id: "studio", name: "Studio", client: PageAuditClient(replies: [
            "usage.get": try bytes("quota-phone-v1/usage-get.json"),
        ]))], defaults: defaults)
        await quota.refresh()
        let reading = try #require(quota.readings.first?.reading)
        try await screen("quotas-providers", sheet: "quotas", height: 1660, controller: section(.quotas,
            controller: QuotasPage(model: quota, sceneState: .foregroundInactive)))
        let account = try #require(reading.entries.first)
        try await screen("quotas-account", sheet: "quota-account", controller:
            QuotaAccountSheet(entry: account, computer: "Studio"))
        try await screen("quotas-loading", sheet: "quotas", controller: section(.quotas,
            controller: QuotasPage(model: QuotasModel(computers: [], defaults: defaults), sceneState: .foregroundInactive)))
        for name in ["secrets-list", "secrets-empty"] {
            let fixture = SecretSessionFixture()
            if name == "secrets-list" {
                let body = try SecretListFlowVectors.body("api_key_agent_and_flow")
                await fixture.vault.always(.secretList, .body(String(decoding: body, as: UTF8.self)))
            }
            let model = SecretsViewModel(home: .fixed(
                session: fixture.session(), memberID: fixture.vault.vaultMemberID ?? "", computerName: "Studio"))
            await model.reload()
            try #require(model.entries.isEmpty == (name == "secrets-empty"), "Unexpected secret fixture state")
            let directory = SecretUseSamples.directory(creature: UIImage(systemName: "hare.fill"))
            let list = UnifiedSignInsPage(model: UnifiedSignInsModel {
                .init(account: "fixture-account", accountVisit: ObjectIdentifier(PageAuditPreviewTests.self), sources: [])
            }, navigator: ScreenNavigator(open: { _ in }, close: {}))
            try await screen(name, sheet: "secrets", controller: SignInsHome(signIns: list, tab: .secrets, makeSecrets: { onAdd in
                SecretsScreen(model: model, onAddActionChanged: onAdd, directory: directory, sceneState: .foregroundInactive)
            }, close: {}))
        }
    }
}
