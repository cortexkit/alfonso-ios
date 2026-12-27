import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// Replays native screens against the recorded shell references.
@MainActor @Suite(.serialized)
struct ShellReferenceTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/shell", isDirectory: true)
    private static let appearances: [UIUserInterfaceStyle] = [.light, .dark]
    @Test func shellReferenceMatrix() async throws {
        for device in Geometry.allCases {
            for style in Self.appearances {
                // Keep the original Diagnostics captures available for comparison with the new overview.
                for surface in Page.allCases.map(\.rawValue) + ["diagnostics"] {
                    let name = name(surface, device, style)
                    let accessibility = try UIKitComparison.readAccessibility(from: Self.folder, named: name)
                    #expect(!accessibility.isEmpty, "Empty accessibility tree: \(name)")
                    #expect(accessibility.map(\.readingOrder) == Array(accessibility.indices))
                }
            }
        }
    }

    @Test func nativeHomeAskAndRoomMatchShellReferences() async throws {
        try await compareNativePages([.home, .ask, .room])
    }

    @Test func nativeBellMatchesShellReferences() async throws {
        try await compareNativePages([.bell])
    }

    @Test func nativeHostedPagesMatchShellReferences() async throws {
        try await compareNativePages([.computer, .pageTopBar, .workGraph,
                                      .workTranscript, .chatDetails, .peerThread, .approval])
    }

    private func compareNativePages(_ pages: [Page]) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await wait("foreground key window") { scene.keyWindow != nil }
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let device = try #require(Geometry.allCases.first { $0.size == size }, "Unsupported comparison geometry: \(size)")
        for style in Self.appearances {
            for page in pages {
                do { try await compare(page, device: device, style: style, scene: scene) }
                catch is ExpectationFailedError { continue }
            }
        }
    }

    private func compare(_ page: Page, device: Geometry, style: UIUserInterfaceStyle, scene: UIWindowScene) async throws {
        let models = try await ShellReferenceModels()
        let previousWindow = scene.keyWindow
        // On iPad, record in the scene's existing regular-width key window.
        let usesSceneWindow = device != .phone
        let window = try usesSceneWindow ? #require(previousWindow) : UIWindow(windowScene: scene)
        let previousController = window.rootViewController
        let previousFrame = window.frame
        let previousStyle = window.overrideUserInterfaceStyle
        let previousSize = window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            ? window.traitOverrides.preferredContentSizeCategory : nil
        window.frame = CGRect(origin: .zero, size: device.size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = .large
        let native = NativeShellReference(models: models, heldChatRead: device == .phone && page == .home)
        let host = native.router.navigation
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            native.router.stop()
            if usesSceneWindow {
                window.rootViewController = previousController
                window.frame = previousFrame
                window.overrideUserInterfaceStyle = previousStyle
                if let previousSize {
                    window.traitOverrides.preferredContentSizeCategory = previousSize
                } else {
                    window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
                }
            } else {
                window.isHidden = true
                window.rootViewController = nil
                previousWindow?.makeKey()
            }
        }
        try await wait("home before opening \(page)") { host.viewIfLoaded?.window === window }
        // Give the home board's first layout and fixture read a chance to settle.
        try await Task.sleep(for: .milliseconds(250))
        native.open(page)
        let checkLabel = page == .ask ? models.ask.question : page.checkLabel
        if page == .room {
            try await wait("room transcript") { models.rooms.events.count == 3 }
        }
        if page == .home, device == .phone {
            // The phone reference includes both neighbouring pages. They
            // mount only after the dock rests, then lay out asynchronously.
            // The fixture holds their reads open, not the board's.
            try await wait("Home board, chat and details") {
                window.layoutIfNeeded()
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                return labels.contains("Reading details…") && labels.contains("Fonso")
                    && labels.contains("Prepare the review notes, 1 open")
            }
        } else {
            // A slow machine needs longer until the page has read what it shows. Without it the check below names the labels.
            let deadline = ContinuousClock.now + .seconds(15)
            while ContinuousClock.now < deadline, !UIKitComparison.accessibility(in: window)
                .contains(where: { $0.label?.localizedCaseInsensitiveContains(checkLabel) == true }) {
                try await Task.sleep(for: .milliseconds(50))
            }
            try await Task.sleep(for: .milliseconds(650))
        }
        try #require(window.bounds.size == device.size, "Wrong window size for \(device): \(window.bounds.size)")
        let snapshot = try UIKitComparison.capture(window)
        let stem = name(page.rawValue, device, style)
        let labels = snapshot.accessibility.compactMap(\.label)
        try #require(labels.contains(where: { $0.localizedCaseInsensitiveContains(checkLabel) }),
                     "Wrong or unready \(stem) screen: \(labels.prefix(14)); key=\(window.isKeyWindow), AX hidden=\(window.accessibilityElementsHidden)")
        let artifacts = UIKitComparison.ReviewArtifacts(area: "s02e-furniture-client")
        let review = UIKitComparison.ReviewArtifacts(folder: artifacts.folder.appendingPathComponent("diff"),
            referencePNGFolder: artifacts.folder.appendingPathComponent("before"))
        // The room bar's placeholder names the room, and a long name runs out
        // of room beside the microphone. A placeholder may end in an ellipsis.
        let placeholder: Set<String> = page == .room ? ["Message Verified words sample"] : []
        var differences = try UIKitComparison.compare(window, referenceIn: Self.folder, named: stem, review: review,
                                                      capture: snapshot, allowTruncationOf: placeholder)
        if page == .room {
            let reference = try UIKitComparison.readAccessibility(from: Self.folder, named: stem)
            let index = try #require(reference.firstIndex { $0.label == "Members" })
            let members = try #require(snapshot.accessibility.first { $0.label == "Members" })
            #expect(members.accessibilityIdentifier == "room-members")
            // The SwiftUI toolbar did not expose its identifier to the
            // reference capture; the native button must expose it.
            if reference[index].accessibilityIdentifier == nil {
                differences.removeAll { $0 == "Element \(index) (Members): accessibilityIdentifier" }
            }
        }
        if ProcessInfo.processInfo.environment["ALFONSO_WRITE_SHELL_REPLAY"] == "1" {
            let after = UIKitComparison.ReviewArtifacts(folder: artifacts.folder.appendingPathComponent("after"))
            try after.writeReferencePNG(snapshot.png, named: stem)
            try snapshot.writeAccessibility(to: after.folder, named: stem)
        }
        #expect(differences.isEmpty, "\(stem): \(differences.joined(separator: "; "))")
        print("Shell replay \(stem): \(differences.isEmpty ? "matches" : differences.joined(separator: "; "))")
    }

    private func wait(_ description: String, until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !(await ready()) {
            try #require(ContinuousClock.now < deadline, "Not ready: \(description)")
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func name(_ page: String, _ device: Geometry, _ style: UIUserInterfaceStyle) -> String {
        "\(page)-\(Int(device.size.width))x\(Int(device.size.height))-\(style == .light ? "light" : "dark")"
    }

    private enum Geometry: CaseIterable {
        case phone, padPortrait, padLandscape
        var size: CGSize {
            switch self {
            case .phone: CGSize(width: 402, height: 874)
            case .padPortrait: CGSize(width: 820, height: 1180)
            case .padLandscape: CGSize(width: 1180, height: 820)
            }
        }

    }

    fileprivate enum Page: String, CaseIterable {
        case home, ask, room, bell, computer
        case pageTopBar = "page-top-bar"
        case workGraph = "work-graph"
        case workTranscript = "work-transcript"
        case chatDetails = "chat-details"
        case peerThread = "peer-thread"
        case approval

        var checkLabel: String {
            switch self {
            case .home: "Alfonso 0"
            case .ask: "Ship"
            case .room: "Members"
            case .bell: "Needs you"
            case .computer: "Studio"
            case .pageTopBar: "Reference page"
            case .workGraph: "Release run"
            case .workTranscript: "This transcript can't be opened"
            case .chatDetails: "Details"
            case .peerThread: "Finch"
            case .approval: "Release checklist"
            }
        }
    }
}

@MainActor
private final class NativeShellReference {
    let router: RootRouter
    private let models: ShellReferenceModels
    private let provider: HomeFixturePages
    private let activity = UserActivityMonitor()

    init(models: ShellReferenceModels, heldChatRead: Bool) {
        self.models = models
        provider = HomeFixturePages(heldChatRead: heldChatRead)
        router = RootRouter(environment: models.environment, activity: activity, sceneState: .foregroundActive,
            pushReport: PushRegistrationReport(), pendingAgentCall: PendingLink<String>(), homeCover: HomeCover(),
            projectsPollSleep: nil, onAddComputer: {}, onUncoverHome: {}, onRevealCallHome: {},
            onPresentSecurityNotice: {}, isSecurityNoticePresented: { false }, onCoverageChanged: { _ in })
        let home = HomeShellFixtureHost().makeContainer(provider: provider)
        home.navigationItem.title = "Home"
        router.navigation.setNavigationBarHidden(true, animated: false)
        router.navigation.setViewControllers([home], animated: false)
    }

    func open(_ page: ShellReferenceTests.Page) {
        let controller: UIViewController
        let navigation = router.navigation
        let environment = models.environment
        let state = UIScene.ActivationState.foregroundActive
        let navigator = ScreenNavigator(open: { _ in }, close: { [weak navigation] in
            navigation?.popViewController(animated: true)
        })
        switch page {
        case .home:
            return
        case .bell:
            router.navigation.present(AttentionSheetController(model: models.attention,
                environment: models.environment, activity: activity, sceneState: .foregroundActive), animated: false)
            return
        case .ask:
            controller = AskRecordScreen(requestID: models.ask.requestID,
                engine: models.environment.projects.askEngine, initial: models.ask, computerNames: ["Studio"],
                environment: models.environment, activity: activity, sceneState: state, navigator: navigator)
        case .room:
            controller = RoomScreenController(model: models.rooms, roomId: "rm_verified_words",
                openAsk: OpenAskAction(perform: { _ in }))
        case .computer:
            controller = ComputerScreen(computerKey: "studio", model: models.computers,
                attention: models.attention, environment: environment, navigator: navigator, pairAgain: {})
        case .pageTopBar:
            controller = ShellReferencePageBar(close: navigator.close)
        case .workGraph:
            controller = WorkGraphViewController(
                route: .init(computerKey: "studio", workID: "run", title: "Release run", tint: .neutral),
                client: ShellReferenceLoadingClient(), computerName: nil, sceneState: state, openStep: { _ in nil })
        case .workTranscript:
            controller = WorkTranscriptViewController.make(
                route: .init(computerKey: nil, harness: "opencode", session: "session", title: "Release transcript"),
                client: nil, levelWiring: .fixture(), pushPeerThread: { _ in })
        case .chatDetails:
            controller = DetailsScreen(
                route: .init(computerKey: nil, harness: "opencode", session: "session", agentName: "Finch", tint: .neutral),
                client: nil, sceneState: state, navigator: navigator)
        case .peerThread:
            controller = PeerThreadPage(
                route: .init(computerKey: nil, agentID: "finch", otherAgentID: "kite", agentName: "Kite", otherName: "Finch"),
                client: nil, navigator: navigator, openAgent: {})
        case .approval:
            controller = ElicitationScreen(elicitationID: ShellReferenceModels.approvalID,
                store: models.approvals, computerNames: ["Studio"], directory: ChoicePhone.directory(["agt_plex": "PLEX"]), clock: { ShellReferenceModels.approvalClock },
                sceneState: state, navigator: navigator)
        }
        // Capture the destination, not an in-flight push with two accessibility trees.
        router.navigation.pushViewController(controller, animated: false)
    }
}

/// The Permissions and Work Graph references show their first read still in
/// progress. This client doesn't answer within the capture, so the read each
/// hosted page starts when it appears is still running when the capture is taken.
private struct ShellReferenceLoadingClient: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await Task.sleep(for: .seconds(30))
        throw CancellationError()
    }
}

@MainActor
private struct ShellReferenceModels {
    static let approvalID = "eli_shell_reference"
    static let approvalClock = Date(timeIntervalSince1970: 1_700_000_000)
    let ask: AskRequest
    let environment: AppEnvironment
    let rooms: RoomsViewModel
    let approvals: ElicitationStore
    let computers = ComputersModel()
    let attention = AttentionModel(defaults: UserDefaults(suiteName: "ShellReferenceTests")!)

    init() async throws {
        let openAsk = try OwnAnswerVectors.open("single")
        var rawAsk = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(openAsk)) as? [String: Any])
        // BoardTime clamps future timestamps to “now”, pinning the ask age in
        // both the bell's timeline and the pushed page without changing a view.
        rawAsk["askedAt"] = 4_102_444_800_000 as Int64 // 2100-01-01
        let ask = try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: rawAsk))
        let askClient = FormTestClient(record: try JSONEncoder().encode(ask), replies: [])
        self.ask = ask
        environment = AppEnvironment(managementClient: askClient, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let roomClient = VerifiedWordsClient(reply: try VerifiedWordsSamples.reply("rooms-read-for-user.json"))
        rooms = RoomsViewModel(clients: [roomClient], computerKeys: ["words-computer"], creatures: AgentCreatureDirectory())
        let approvalsClient = ScriptedConsentClient()
        var approval = ConsentFixture.record(id: Self.approvalID)
        approval[ElicitationWireKeys.title] = "Release checklist"
        approval[ElicitationWireKeys.prompt] = "Read the release checklist?"
        approval[ElicitationWireKeys.servedAtMs] = Int64(Self.approvalClock.timeIntervalSince1970 * 1000)
        await approvalsClient.setList(ConsentFixture.list([approval]))
        await approvalsClient.setGet(ConsentFixture.data(approval))
        approvals = ElicitationStore(client: approvalsClient)
        await approvals.refresh()
        try #require(approvals.record(id: Self.approvalID) != nil)
        computers.update([.init(key: "studio", name: "Studio", state: .answering, agentCount: 4)])
        attention.otherAsks = AgentPagePresentation.otherAsks(asks: [ask], unreadable: [])
    }
}

@MainActor
private final class ShellReferencePageBar: UIViewController {
    private let topBar: PaperPageTopBar
    private let body = PaperText.label("Reference body")

    init(close: @escaping () -> Void) {
        topBar = PaperPageTopBar(title: "Reference page", trailing: .init(title: "Done", perform: {}), onBack: close)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        body.font = .systemFont(ofSize: 17)
        view.addSubview(topBar)
        view.addSubview(body)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let area = view.safeAreaLayoutGuide.layoutFrame
        let height = PaperPageTopBar.height(category: traitCollection.preferredContentSizeCategory)
        topBar.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: height)
        topBar.paperExtensionAbove = area.minY
        body.bounds.size = PaperText.size("Reference body", font: body.font, width: area.width, wraps: false)
        body.center = CGPoint(x: area.midX, y: (topBar.frame.maxY + area.maxY) / 2)
    }
}
