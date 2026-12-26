#if DEBUG
import SubcChatAskSupport
import UIKit

@MainActor
final class AskPageLaunchFixture: UIViewController {
    static let argument = "-ask-page-profile-fixture"
    static let question = "Review the release readiness checklist"
    nonisolated private static let linkPath = "/work/release-notes.md"
    nonisolated private static let linkBytes = Data("# Release notes\n\nThe beta build passed the smoke tests.\n\nThe rollout checklist is ready for review.\n".utf8)
    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let variant: AskPageProfileVariant
    private var sceneState: UIScene.ActivationState
    private var didStart = false

    init(environment: AppEnvironment, activity: UserActivityMonitor, sceneState: UIScene.ActivationState,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        variant = .selected(from: arguments, launchArgument: Self.argument)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart, let window = view.window else { return }
        didStart = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(in: window) }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        (presentedViewController as? AskRecordScreen)?.setSceneState(state)
    }

    static func record(evidence: AskPageProfileInput.Evidence? = nil) throws -> Data {
        let paragraph = "Review **release** notes and verify the project remains ready today."
        let markdown = Array(repeating: paragraph, count: 200).joined(separator: "\n\n")
        let photos: [[String: Any]] = (1...6).map {
            ["index": $0, "title": "Evidence \($0).jpg", "mime": "image/jpeg", "byteCount": 24_000]
        }
        let questions: [[String: Any]] = [
            ["id": "channel", "kind": "single", "title": "Choose a release channel",
             "options": [["id": "beta", "label": "Beta"], ["id": "public", "label": "Public"]], "recommended": "beta"],
            ["id": "checks", "kind": "multi", "title": "Pick the required checks",
             "options": [["id": "smoke", "label": "Smoke test"], ["id": "docs", "label": "Read the notes"]],
             "recommended": ["smoke", "docs"]],
            ["id": "name", "kind": "text", "title": "Name the release", "recommended": "Harbor"],
            ["id": "notes", "kind": "long_text", "title": "Write the tester notes", "recommended": ""],
            ["id": "wait", "kind": "number", "title": "Set the retry window", "integer": true,
             "recommended": 15, "min": 5, "max": 60, "step": 5, "unit": "minutes"],
            ["id": "share", "kind": "number", "title": "Set the first rollout share", "recommended": 0.5,
             "min": 0, "max": 1, "step": 0.25],
        ]
        var record: [String: Any] = [
            "requestID": AskPageProfileInput.requestID, "askerSessionID": "ses_ask_page_profile", "question": question,
            "askedAt": 4_102_444_800_000 as Int64, "context": markdown, "attachments": evidence?.attachments ?? photos,
            "answerKind": "form", "answerPhotos": true, "round": 1, "revision": 1,
            "rounds": [["round": 1, "questions": questions]],
        ]
        if let evidence { record["thread"] = evidence.thread }
        return try JSONSerialization.data(withJSONObject: record)
    }

    private func run(in window: UIWindow) async {
        if variant == .links {
            do { try showLinks(in: window) }
            catch { print("Ask link fixture failed: \(error)") }
            return
        }
        let result = URL.documentsDirectory.appendingPathComponent(variant.sampleFilename)
        do {
            let evidence = try variant == .heavy ? AskPageProfileInput.heavyEvidence() : nil
            if variant == .heavy { AskPageProfileInput.installMentionTargets() }
            let data = try Self.record(evidence: evidence)
            let ask = try JSONDecoder().decode(AskRequest.self, from: data)
            let model = AskListViewModel(client: Client(record: data, attachmentReplies: evidence?.replies ?? [:]))
            var lines: [String] = []
            for index in 1...5 {
                let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: Self.question) {
                    let page = AskRecordScreen(requestID: ask.requestID, engine: model, initial: ask,
                        environment: environment, activity: activity, sceneState: window.windowScene?.activationState ?? sceneState)
                    page.modalPresentationStyle = .fullScreen
                    present(page, animated: false)
                }
                let line = "Ask \(variant.rawValue) open \(index): content \(measurement.contentShows * 1000) ms; longest iteration \(measurement.longestIteration * 1000) ms"
                lines.append(line)
                print(line)
                if index < 5 {
                    await withCheckedContinuation { continuation in
                        dismiss(animated: false) { continuation.resume() }
                    }
                }
            }
            try lines.joined(separator: "\n").write(to: result, atomically: true, encoding: .utf8)
        } catch {
            let line = "Ask page profile failed: \(error)"
            print(line)
            try? line.write(to: result, atomically: true, encoding: .utf8)
        }
    }

    private func showLinks(in window: UIWindow) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "requestID": AskPageProfileInput.requestID, "askerSessionID": "ses_ask_link_fixture",
            "question": Self.question, "askedAt": 1_795_780_800_000 as Int64,
            "thread": [["who": "agent", "atMs": 1_795_780_860_000 as Int64,
                        "text": "[Read the release notes](\(Self.linkPath))"]],
        ])
        let ask = try JSONDecoder().decode(AskRequest.self, from: data)
        let model = AskListViewModel(client: Client(record: data, attachmentReplies: [:], servesLink: true))
        let page = AskRecordScreen(requestID: ask.requestID, engine: model, initial: ask,
            environment: environment, activity: activity, sceneState: window.windowScene?.activationState ?? sceneState)
        page.modalPresentationStyle = .fullScreen
        present(page, animated: false)
    }

    private struct Client: ManagementClient {
        let record: Data
        let attachmentReplies: [Int: Data]
        var servesLink = false
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.askGet.rawValue: record
            case FedOperation.askListPendingForUser.rawValue: Data("[]".utf8)
            case FedOperation.askAttachmentContent.rawValue:
                try attachment(params)
            case FedOperation.operatorFileStatus.rawValue where servesLink:
                try JSONSerialization.data(withJSONObject: ["entries": (params["paths"] as? [String] ?? []).map { path -> [String: Any] in
                    path == AskPageLaunchFixture.linkPath
                        ? ["status": "exists", "size": AskPageLaunchFixture.linkBytes.count, "mtimeMs": 0]
                        : ["status": "missing"]
                }])
            case FedOperation.operatorFileRead.rawValue where servesLink && params["path"] as? String == AskPageLaunchFixture.linkPath:
                try JSONSerialization.data(withJSONObject: [
                    "bytesB64": AskPageLaunchFixture.linkBytes.base64EncodedString(), "offset": 0,
                    "nextOffset": AskPageLaunchFixture.linkBytes.count, "eof": true, "size": AskPageLaunchFixture.linkBytes.count,
                    "sha256": AttachmentUploadPlan.digestHex(of: AskPageLaunchFixture.linkBytes),
                ])
            default: throw ManagementCallError(message: "Not served by the ask profile fixture")
            }
        }

        private func attachment(_ params: [String: any Sendable]) throws -> Data {
            guard params["requestID"] as? String == AskPageProfileInput.requestID,
                  let index = params["index"] as? Int, let response = attachmentReplies[index] else {
                throw ManagementCallError(message: "Not served by the ask profile fixture")
            }
            return response
        }
    }
}

/// Makes evidence rendering inspectable with the existing fixture client.
@MainActor final class AskEvidenceFixtureHost: UIViewController {
    static let argument = "-ask-evidence-fixture"
    private static let requestID = "ask_fixture_release"
    private let model: AskListViewModel
    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private var sceneState: UIScene.ActivationState
    private var detail: AskDetailView?
    private var load: Task<Void, Never>?
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(environment: AppEnvironment, activity: UserActivityMonitor, sceneState: UIScene.ActivationState) {
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        self.model = AskListViewModel(client: environment.managementClient)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        view.addSubview(spinner)
        spinner.sizeToFit()
        spinner.startAnimating()
        environment.liveHub.attach(store: model)
        load = Task { [weak self, model] in
            guard let ask = await model.loadDetail(requestID: Self.requestID), !Task.isCancelled else { return }
            self?.show(ask)
        }
    }

    private func show(_ ask: AskRequest) {
        let detail = AskDetailView(model: model, ask: ask, environment: environment, activity: activity, sceneState: sceneState)
        self.detail = detail
        spinner.removeFromSuperview()
        title = "Ask"
        addChild(detail)
        view.addSubview(detail.view)
        detail.didMove(toParent: self)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        detail?.view.frame = view.bounds
        detail?.updatePageInsets(top: view.safeAreaInsets.top, bottom: view.safeAreaInsets.bottom)
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        detail?.setSceneState(state)
    }
}
#endif
