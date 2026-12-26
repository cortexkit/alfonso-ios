#if DEBUG
import AvatarKit
import Foundation
import os
import AvatarStage
import SubcChatAskSupport
import UIKit

/// An offline fleet large enough to exercise first mounts and dock scrubs.
enum AgentBoardFixture {
    static let profileArgument = "-agent-board-profile"
    static let renderArgument = "-agent-board-renders"
    static let robotProfileArgument = "-agent-page-robot-profile"
    static let robotRenderArgument = "-agent-page-robot-render"
    private static let chatRenderArgument = "-agent-board-chat-renders"
    static let mountSignposter: OSSignposter? = ProcessInfo.processInfo.arguments.contains(profileArgument)
        ? OSSignposter(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest) : nil
    @MainActor static var firstMountMs: [String: Double] = [:]

    @MainActor static func recordMount(_ name: String, since start: UInt64) {
        if firstMountMs[name] == nil {
            firstMountMs[name] = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
    }

    @MainActor static func makeController() -> UIViewController { Driver() }

    @MainActor
    private final class Driver: UIViewController {
        private var task: Task<Void, Never>?
        private var coordinator: HomeShellLiveCoordinator?
        private let signposts = OSSignposter(subsystem: "io.cortexkit.alfonso", category: .pointsOfInterest)
        private let work = MainRunLoopWork()
        private var robotProfiling = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard task == nil else { return }
            task = Task { [weak self] in await self?.run() }
        }

        private func run() async {
            let rendering = ProcessInfo.processInfo.arguments.contains(AgentBoardFixture.renderArgument)
            let arguments = ProcessInfo.processInfo.arguments
            let robotRendering = arguments.contains(AgentBoardFixture.robotRenderArgument)
            robotProfiling = arguments.contains(AgentBoardFixture.robotProfileArgument)
            let robotFixture = robotRendering || robotProfiling
            // Launch with -agent-page-robot-render -agent-page-creature creature.wild,
            // adding -agent-page-drawing to see the same page without the stage.
            let sampleType = UserDefaults.standard.string(forKey: "agent-page-creature")
            let sampleKind = robotRendering ? HomeFixtureAgent.stageSampleKinds.first { $0.type == sampleType } : nil
            let drawingOnly = robotRendering && arguments.contains("-agent-page-drawing")
            // A fixed date in render mode keeps day headings and elapsed times
            // identical between the before and after render captures.
            let clock = rendering ? Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))! : Date()
            let client = await Task.detached {
                BoardFixtureClient(clock: clock, robots: robotFixture, sampleKind: sampleKind ?? .robotV1)
            }.value
            guard let sample = client.boards[client.sample.agentId],
                  let state = try? BoardStateDecoding.presentation(from: sample),
                  BoardLanePresentation.ordered(state.laneBlocks).count == 30,
                  BoardLanePresentation.ordered(state.laneBlocks).reduce(0, { $0 + $1.items.count }) == 150 else {
                fixtureLog("BOARD_PROFILE_ERROR: the fixture did not decode 30 lanes")
                return
            }
            let store = BoardSnapshotStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("board-fixture-\(UUID().uuidString)", isDirectory: true))
            for agentID in client.boards.keys.sorted() {
                if let data = client.boards[agentID] { store.save(data, agentID: agentID) }
            }
            await store.settle()
            defer { try? FileManager.default.removeItem(at: store.directory) }
            if rendering {
                await render(client: client, store: store, now: clock)
                return
            }
            AgentHistoryPreferences.shared.tab = .work
            AgentHistoryPreferences.shared.workFilter = AgentHistoryPreferences.allKinds
            let host = HomeShellLiveCoordinator(client: client, boardSnapshots: store, fleetCache: nil)
            coordinator = host
            let home = HomeViewController(pageProvider: host)
            if robotFixture { home.robotFixtureOptIn = !drawingOnly }
            addChild(home)
            if robotFixture { home.beginAppearanceTransition(true, animated: false) }
            view.addSubview(home.view)
            home.view.frame = view.bounds
            home.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            home.didMove(toParent: self)
            if robotFixture { home.endAppearanceTransition() }
            host.attach(to: home)
            work.start()
            defer { work.stop() }
            if robotFixture {
                await driveRobots(home: home, host: host, rendering: robotRendering, drawingOnly: drawingOnly)
                return
            }
            await step("Cold board mount") { _ = await host.pollOnce() }
            guard let focused = home.focusedAgentID else {
                fixtureLog("BOARD_PROFILE_ERROR: the full fixture fleet did not mount")
                return
            }
            await step("At-rest companion mount") {
                try? await Task.sleep(for: HomeViewController.sidePageRestDelay + .milliseconds(120))
            }
            for (name, elapsed) in AgentBoardFixture.firstMountMs.sorted(by: { $0.key < $1.key }) {
                fixtureLog("BOARD_PROFILE_ATTACHMENT \(name) synchronousMs=\(elapsed)")
            }
            home.dock.focus(index: 1, animated: false, notify: true)
            if let next = home.focusedAgentID, next != focused {
                await step("Cold details mount") { home.openDetails(next) }
                // The companion phase already measures the delayed chat build.
                // Don't let another one run inside a tab-switch interval.
                home.dockWillBeginDragging(home.dock)
                await tryDetailsTabs()
            }
            home.openBoard(focused)
            await step("Swipe board to chat") {
                home.scrollViewWillBeginDragging(home.pager)
                home.revealChat(animated: true)
                try? await Task.sleep(for: .milliseconds(500))
                home.openBoard(focused)
            }
            await step("Scrub all boards") {
                var visited = Set<String>()
                for i in 0..<BoardFixtureClient.agentCount {
                    home.dock.focus(index: i, animated: false, notify: true)
                    if let agent = home.focusedAgentID { visited.insert(agent) }
                    try? await Task.sleep(for: .milliseconds(34))
                }
                home.dockDidSettle(home.dock)
                if visited.count != BoardFixtureClient.agentCount {
                    fixtureLog("BOARD_PROFILE_ERROR: visited \(visited.count) boards")
                }
            }
            if let focused = home.focusedAgentID { home.openDetails(focused) }
            var visitedDetails: [String: BoardFixtureWeakPage] = [:]
            await step("Visit ten details pages") {
                for i in 0..<10 {
                    home.dock.focus(index: i, animated: false, notify: true)
                    if let agent = home.focusedAgentID {
                        visitedDetails[agent] = BoardFixtureWeakPage(host.detailsController(for: agent))
                    }
                    try? await Task.sleep(for: .milliseconds(90))
                }
                home.dockDidSettle(home.dock)
            }
            fixtureLog("BOARD_PROFILE_DETAILS mounted=\(visitedDetails.count) retained=\(visitedDetails.values.filter { $0.controller != nil }.count)")
            AgentHistoryPreferences.shared.tab = .work
            try? await Task.sleep(for: HomeViewController.sidePageRestDelay + .milliseconds(180))
            await step("Unchanged poll") { _ = await host.pollOnce() }
            let untilMinute = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
            if untilMinute > 0.2 { try? await Task.sleep(for: .seconds(untilMinute - 0.2)) }
            await step("Minute tick") { try? await Task.sleep(for: .milliseconds(700)) }
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { info in
                info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            if status == KERN_SUCCESS { fixtureLog("BOARD_PROFILE_MEMORY bytes=\(info.phys_footprint)") }
        }

        private func driveRobots(home: HomeViewController, host: HomeShellLiveCoordinator, rendering: Bool, drawingOnly: Bool) async {
            await step("Open robot board") { _ = await host.pollOnce() }
            guard let first = home.focusedAgentID else { return }
            if !drawingOnly, !(await waitForRobot(in: home)) {
                fixtureLog("ROBOT_ERROR: first robot did not draw")
                return
            }
            if rendering {
                if ProcessInfo.processInfo.arguments.contains("-agent-page-robot-details") { home.openDetails(first) }
                try? await Task.sleep(for: .milliseconds(500))
                fixtureLog("ROBOT_RENDER ready=\(home.robotFixtureHasFrame)")
                return
            }

            let other = first == "board-agent-0" ? "board-agent-1" : "board-agent-0"
            await step("Swipe between robot Fonsos") {
                home.robotFixtureFocus(other)
                home.dockDidSettle(home.dock)
                if await waitForRobot(in: home), home.focusedAgentID == other {
                    signposts.emitEvent("Other robot visible", "\(other, privacy: .public)")
                }
            }
            try? await Task.sleep(for: HomeViewController.sidePageRestDelay)
            await step("Morph robot board to details") {
                home.scrollViewWillBeginDragging(home.pager)
                let width = home.pager.bounds.width
                for frame in 1...30 {
                    home.pager.contentOffset.x = -width * CGFloat(frame) / 30
                    if frame == 15, home.robotFixtureIsTravelling { signposts.emitEvent("Robot travelling in pager") }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            await step("Poke robot") { home.robotFixturePoke() }
            try? await Task.sleep(for: .seconds(4))
            measureRest("animated", home: home)
            try? await Task.sleep(for: .seconds(3))
            await step("Recreate robot after background release") {
                // Exercise the same notifications as a background/foreground
                // trip, without suspending the profiling driver mid-recording.
                NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                try? await Task.sleep(for: .milliseconds(400))
                NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
                _ = await waitForRobot(in: home)
            }
            await step("Reduce Motion robot settles") {
                home.robotFixtureReduceMotion = true
                _ = await waitForRobot(in: home)
            }
            measureRest("reduce-motion", home: home)
            try? await Task.sleep(for: .seconds(3))
        }

        private func measureRest(_ mode: String, home: HomeViewController) {
            home.robotFixtureFrames { [signposts] start, settled in
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    home.robotFixtureFrames { end, _ in
                        let afterSettle = settled.map { String(end - $0) } ?? "no Settled event"
                        fixtureLog("ROBOT_REST \(mode) frames=\(end - start) seconds=2 framesAfterSettled=\(afterSettle)")
                        signposts.emitEvent("Robot rest frame count",
                                            "\(mode, privacy: .public): \(end - start) in 2 s; \(afterSettle, privacy: .public) since Settled")
                    }
                }
            }
        }

        private func waitForRobot(in home: HomeViewController) async -> Bool {
            for _ in 0..<120 {
                if home.robotFixtureHasFrame { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        private func tryDetailsTabs() async {
            for tab: AgentHistoryTab in [.asks, .timeline, .shells, .work] {
                await step(tab.profileName) { AgentHistoryPreferences.shared.tab = tab }
            }
            AgentHistoryPreferences.shared.tab = .work
        }

        private func step(_ name: StaticString, action: () async -> Void) async {
            work.reset()
            let interval = signposts.beginInterval(name)
            await action()
            // Include work enqueued by the action, such as the cell layout for a newly visible board.
            try? await Task.sleep(for: .milliseconds(180))
            signposts.endInterval(name, interval)
            if robotProfiling {
                let longestMs = work.longest * 1_000
                signposts.emitEvent("Fixture main-run-loop work",
                                    "\(String(describing: name), privacy: .public): \(longestMs) ms maximum")
            }
            fixtureLog("BOARD_PROFILE \(name) maxMainRunLoopMs=\(work.longest * 1_000) activeMainRunLoopMs=\(work.total * 1_000)")
        }

        private func render(client: BoardFixtureClient, store: BoardSnapshotStore, now: Date) async {
            guard let scene = view.window?.windowScene else { return }
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            if ProcessInfo.processInfo.arguments.contains(AgentBoardFixture.chatRenderArgument) {
                await renderChat(client: client, store: store, scene: scene, folder: folder)
                return
            }
            let source = AgentPageSource(row: client.sample, client: client, snapshots: store, computerName: "Release computer")
            let face = UIImage(systemName: "tortoise.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 76))?
                .withTintColor(.systemTeal, renderingMode: .alwaysOriginal)
            let notes: [AgentPagePresentation.NeedsYouItem] = [
                .init(source: .ask(requestID: "fixture"), question: "Should I carry the small follow-up into the next release?",
                      options: [], isBlocking: true, isHardToUndo: false,
                      raisedAtMs: Int64(now.addingTimeInterval(-7_500).timeIntervalSince1970 * 1_000))
            ]
            source.update(row: client.sample, needsYou: notes, creature: face)
            await source.details.refresh()
            await source.shells.refresh()
            guard source.details.work.count == 200, source.details.timeline.count == 100,
                  source.shells.rows.count == 30 else {
                fixtureLog("DETAILS_RENDER_ERROR: work=\(source.details.work.count) timeline=\(source.details.timeline.count) shells=\(source.shells.rows.count)")
                return
            }
            for width: CGFloat in [402, 1024] {
                for style: UIUserInterfaceStyle in [.light, .dark] {
                    let window = UIWindow(windowScene: scene)
                    window.overrideUserInterfaceStyle = style
                    window.traitOverrides.preferredContentSizeCategory = .large
                    window.frame = CGRect(x: 0, y: 0, width: width, height: width == 402 ? 874 : 1_366)
                    let page = AgentBoardPageController(source: source, openAsk: { _ in }, openConsent: { _ in }, now: { now })
                    window.rootViewController = page
                    window.makeKeyAndVisible()
                    page.view.frame = window.bounds
                    window.layoutIfNeeded()
                    try? await Task.sleep(for: .milliseconds(500))
                    window.layoutIfNeeded()
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 2
                    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    let name = "board-\(Int(width))-\(style == .light ? "light" : "dark").png"
                    try? image.pngData()?.write(to: folder.appendingPathComponent(name))
                    window.isHidden = true
                    fixtureLog("BOARD_RENDER \(name) \(image.size)")
                    if width == 402 || style == .light {
                        let details = AgentDetailsPageController(source: source, now: { now })
                        window.rootViewController = details
                        window.makeKeyAndVisible()
                        details.view.frame = window.bounds
                        for tab in AgentHistoryTab.allCases {
                            AgentHistoryPreferences.shared.tab = tab
                            window.layoutIfNeeded()
                            try? await Task.sleep(for: .milliseconds(500))
                            window.layoutIfNeeded()
                            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                            }
                            let name = "details-\(tab.rawValue)-\(Int(width))-\(style == .light ? "light" : "dark").png"
                            try? image.pngData()?.write(to: folder.appendingPathComponent(name))
                            logRowFrames(details, in: window, name: name)
                            fixtureLog("DETAILS_RENDER \(name) \(image.size)")
                        }
                        window.isHidden = true
                    }
                }
            }
        }

        private func logRowFrames(_ page: AgentDetailsPageController, in window: UIWindow, name: String) {
            let collection = page.collectionView
            let ids = page.rowIDs
            for path in collection.indexPathsForVisibleItems.sorted() {
                guard ids.indices.contains(path.item), let row = page.preparedRow(ids[path.item]),
                      let layout = collection.layoutAttributesForItem(at: path) else { continue }
                let key = switch row.id {
                case .work(let key, _): "work-\(key.id)"
                case .ask(let id): "ask-\(id)"
                case .timeline(let id): "timeline-\(id)"
                case .shell(let id): "shell-\(id)"
                default: ""
                }
                guard !key.isEmpty else { continue }
                let frame = collection.convert(layout.frame, to: window)
                fixtureLog("DETAILS_FRAME \(name) \(key) \(frame.minX) \(frame.minY + row.before) \(frame.width) \(row.bodyHeight)")
            }
        }

        private func renderChat(client: BoardFixtureClient, store: BoardSnapshotStore, scene: UIWindowScene, folder: URL) async {
            for style: UIUserInterfaceStyle in [.light, .dark] {
                let host = HomeShellLiveCoordinator(client: client, boardSnapshots: store, fleetCache: nil)
                let home = HomeViewController(pageProvider: host)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
                window.overrideUserInterfaceStyle = style
                window.traitOverrides.preferredContentSizeCategory = .large
                window.rootViewController = home
                window.makeKeyAndVisible()
                host.attach(to: home)
                _ = await host.pollOnce()
                try? await Task.sleep(for: HomeViewController.sidePageRestDelay + .milliseconds(120))
                guard let focused = home.focusedAgentID,
                      let chat = home.openChat(focused), chat.composerIdentityAvatar != nil else {
                    fixtureLog("CHAT_RENDER_ERROR: no focused chat with a creature")
                    window.isHidden = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
                window.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let name = "chat-402-\(style == .light ? "light" : "dark").png"
                try? image.pngData()?.write(to: folder.appendingPathComponent(name))
                fixtureLog("CHAT_RENDER \(name) \(image.size)")
                window.isHidden = true
            }
        }
    }
}

private final class BoardFixtureWeakPage {
    weak var controller: UIViewController?
    init(_ controller: UIViewController) { self.controller = controller }
}

private func fixtureLog(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

private extension AgentHistoryTab {
    var profileName: StaticString {
        switch self {
        case .work: "Details Work tab"
        case .asks: "Details Asks tab"
        case .timeline: "Details Timeline tab"
        case .shells: "Details Shells tab"
        }
    }
}

private final class BoardFixtureClient: ManagementClient {
    static let agentCount = 40
    static let version = "fixture-board-v1"
    // Every fixture agent shares one classic creature, so the first time a
    // hidden chat page is attached it draws the message bar's creature the way
    // a live chat does, without forty different creature rasters.
    private static let avatarFingerprint = "agent-board-fixture-classic-v2"
    private static let avatarGenome = String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64)
    let boards: [String: Data]
    private let sessions: [String: String]
    let sample: AgentFleetRow
    private let identities: Data
    private let statuses: Data
    private let details: Data
    private let shells: Data
    private let robotAvatars: [String: [String: any Sendable]]

    init(clock: Date, robots: Bool = false, sampleKind: AvatarStageCast.Kind = .robotV1) {
        let now = Int64(clock.timeIntervalSince1970 * 1_000)
        let project = ["id": "board-fixture", "name": "Release board",
                       "repository": ["host": "github.com", "owner": "example", "name": "release"]] as [String: Any]
        var identities: [[String: Any]] = []
        var statuses: [[String: Any]] = []
        var boards: [String: Data] = [:]
        var sessions: [String: String] = [:]
        var robotAvatars: [String: [String: any Sendable]] = [:]
        for i in 0..<(robots ? 3 : Self.agentCount) {
            let session = "board-profile-\(i)"
            let agent = "board-agent-\(i)"
            let avatar: [String: any Sendable]
            if robots, i < 2 {
                let spec = AvatarStageCast.Seed(id: agent, kind: sampleKind).creature()
                let fingerprint = "agent-page-fixture-\(spec.type)-\(spec.version)-\(i)"
                avatar = ["fingerprint": fingerprint, "type": spec.type, "version": Int(spec.version)]
                robotAvatars[agent] = avatar.merging([
                    "agentId": agent, "genome": spec.genome.map { String(format: "%02x", $0) }.joined(),
                ]) { first, _ in first }
            } else {
                avatar = ["fingerprint": Self.avatarFingerprint, "type": classicAvatarType, "version": 2]
            }
            identities.append(["agentId": agent, "displayName": "finch-\(i)", "tag": "finch-\(i)",
                                "role": "assistant", "labels": [], "project": project,
                                "avatar": avatar])
            statuses.append(["agentId": agent, "residence": ["harness": "opencode", "state": "active", "session": session],
                             "activity": robots ? "idle" : "working", "activityAtMs": now - 30_000, "pendingAskCount": 0])
            let lanes: [[String: Any]] = (0..<30).map { lane in
                let items: [[String: Any]] = (0..<5).map { item in
                    let issue = i * 150 + lane * 5 + item + 1
                    let text = "Review issue #\(issue) and PR \(issue + 2) with @finch-1 before cutting the release."
                    var value: [String: Any] = ["id": "fixture-item-\(item)",
                                                "state": ["active", "pending", "done", "pending", "active"][item], "text": text]
                    if lane < 10 && item == 0 {
                        value["state"] = "blocked"
                        value["wait"] = ["on": "user", "sinceMs": now - 120_000, "refState": "pending"] as [String: Any]
                    }
                    return value
                }
                return ["id": "fixture-lane-\(lane)", "title": "Release thread \(lane + 1)",
                        "status": "Checking the last few changes before review.", "updatedAtMs": now - Int64(lane) * 60_000,
                        "items": items]
            }
            sessions[agent] = session
            boards[agent] = Self.json([
                "agentId": agent, "sessionId": session, "roomId": "room-\(session)", "vocabulary": "board-wire-v1",
                "servedSeq": 1, "version": Self.version, "lanes": ["status"], "laneBlocks": lanes,
                "blocks": [["blockId": "status.main", "lane": "status", "kind": "status", "rev": 1,
                            "props": ["text": "The release is nearly ready. I’m checking the threads and the last review.", "state": "working"],
                            "digest": ["title": "Release", "badge": "working"]]],
            ])
        }
        self.boards = boards
        self.sessions = sessions
        self.robotAvatars = robotAvatars
        self.identities = Self.json(["incarnation": "board-profile", "generation": 1, "token": "identity-1",
                                     "unchanged": false, "agents": identities])
        self.statuses = Self.json(["token": "core-1", "unchanged": false, "agents": statuses])
        sample = try! JSONDecoder().decode(AgentFleetRow.self, from: Self.json(
            identities[0].merging(statuses[0]) { _, newest in newest }))
        details = Self.makeDetails(now: now)
        shells = Self.json(["rows": (0..<30).map { i in
            ["taskId": "shell-\(i)", "revision": 1, "holder": ["kind": "agent", "agentId": "board-agent-0"],
             "title": "Check build \(i + 1)", "command": "swift test --filter ReleaseTests", "cwd": "/work/release",
             "kind": "background", "state": "running", "startedAtMs": now - Int64(i + 1) * 2_000,
             "outputBytes": ["stdout": 120, "stderr": 0]] as [String: Any]
        }])
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.agentDetails.rawValue,
         FedOperation.shellsList.rawValue, FedOperation.agentAvatarRead.rawValue].contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.agentFleetIdentity.rawValue: return identities
        case FedOperation.fleetStatus.rawValue: return statuses
        case FedOperation.agentAvatarRead.rawValue:
            return Self.json(["avatars": (params["agentIds"] as? [String] ?? []).map {
                robotAvatars[$0] ?? ["agentId": $0, "fingerprint": Self.avatarFingerprint, "type": classicAvatarType,
                                     "genome": Self.avatarGenome, "version": 2]
            }])
        case FedOperation.agentDetails.rawValue: return details
        case FedOperation.shellsList.rawValue: return shells
        case FedOperation.boardVersions.rawValue:
            return Self.json(["boards": (params["agentIds"] as? [String] ?? []).compactMap { id in
                self.sessions[id].map { ["agentId": id, "session": $0, "version": Self.version] }
            }])
        case FedOperation.boardState.rawValue:
            guard let id = params["agentId"] as? String, let board = boards[id] else {
                throw ManagementCallError(message: "No fixture board for this Fonso")
            }
            if params["ifVersion"] as? String == Self.version {
                return Self.json(["agentId": id, "unchanged": true, "version": Self.version])
            }
            return board
        default: throw ManagementCallError(message: "No fixture reply for \(method)")
        }
    }

    private static func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private static func makeDetails(now: Int64) -> Data {
        let work: [[String: Any]] = (0..<200).map { i in
            var entry: [String: Any] = ["id": "work-\(i)", "kind": i % 4 == 1 ? "sidekick" : "mason",
                                        "title": "Review the paired release changes (\(i + 1))", "model": "openai/gpt-5",
                                        "status": "completed", "startedAtMs": now - Int64(i + 4) * 600_000,
                                        "endedAtMs": now - Int64(i + 3) * 600_000, "score": 4.5]
            if i == 1 || i == 2 {
                entry["parent"] = ["id": i == 1 ? "work-0" : "earlier-work", "kind": "mason", "title": "Release planning"]
            }
            return entry
        }
        let active: [String: Any] = ["id": "running", "kind": "mason", "status": "running", "startedAtMs": now - 120_000,
                                     "title": "Check the final release notes", "model": "openai/gpt-5"]
        let paused: [String: Any] = ["id": "paused", "kind": "mason", "status": "paused", "startedAtMs": now - 220_000,
                                     "pausedAtMs": now - 180_000, "title": "Wait for the next build"]
        let asks: [[String: Any]] = (0..<12).map { i in
            ["askId": "closed-\(i)", "question": "Should I include the documentation change in the release?",
             "outcome": "answered", "answer": "Yes, include it.", "closedAtMs": now - Int64(i + 1) * 130_000]
        }
        let events: [[String: Any]] = (0..<100).map { i in
            var event: [String: Any] = ["id": "timeline-\(i)", "atMs": now - Int64(i + 1) * 1_500_000]
            switch i % 3 {
            case 0: event.merge(["kind": "status", "text": "Checking the release notes and waiting for the last review.", "state": "working"]) { _, new in new }
            case 1: event.merge(["kind": "lane", "change": "added", "laneId": "release", "laneTitle": "Release planning", "itemCount": 4]) { _, new in new }
            default: event.merge(["kind": "item", "change": "state", "laneId": "release", "laneTitle": "Release planning",
                                  "itemId": "review", "itemText": "Get the last changes reviewed.", "from": "active", "to": "done"]) { _, new in new }
            }
            return event
        }
        return json(["work": work, "closedAsks": asks, "timeline": ["events": events], "running": [active], "paused": [paused],
                     "workCounts": ["mason": 150, "sidekick": 50], "runningCounts": ["mason": 1], "pausedCounts": ["mason": 1]])
    }
}
#endif
