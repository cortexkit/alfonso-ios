#if DEBUG
import UIKit

/// Opens the Needs you sheet over an idle window, with the same input on each open.
@MainActor
final class AttentionLaunchFixture: UIViewController {
    static let argument = "-bell-profile-fixture"
    static let contentLabel = "Ada · Releases, Review release permission 1, now"
    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let sceneState: UIScene.ActivationState
    private var didStart = false

    init(environment: AppEnvironment, activity: UserActivityMonitor, sceneState: UIScene.ActivationState) {
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart, let window = view.window else { return }
        didStart = true
        view.backgroundColor = AgentPagePalette.UIColors.paper
        Task { await run(window: window) }
    }

    private func run(window: UIWindow) async {
        let defaults = UserDefaults(suiteName: "bell.profile") ?? .standard
        let model = AttentionModel(defaults: defaults)
        model.tab = .all
        model.order = .oldestFirst
        model.approvals = (1...10).map { i in
            .init(source: .consent(cardKey: "permission-\(i)"), question: "Review release permission \(i)",
                  options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: 4_102_444_800_000 + Int64(i), byline: "Ada · Releases")
        }
        model.askGroups = (1...5).map { group in
            .init(agentID: "agent-\(group)", name: "Agent \(group)", items: (1...6).map { i in
                .init(source: .ask(requestID: "ask-\(group)-\(i)"), question: "Review the draft for release \(i)?",
                      options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: Int64(i))
            })
        }
        let notices = (1...200).map { i in
            UserNotice(id: Int64(i), senderKind: "agent", senderId: "ada", senderName: "Ada", subjectAgentId: nil,
                       key: nil, prefixLabel: nil, title: "Release update \(i)", body: "The release has been checked.",
                       attachments: nil, requestedSeverity: "normal", severity: "normal", rateLimited: "none",
                       state: "unread", resolution: nil, muted: false, createdAt: Int64(i), updatedAt: Int64(i),
                       readAt: nil, resolvedAt: nil)
        }
        do {
            let page = try JSONEncoder().encode(NoticePage(notices: notices, mutes: [], nextCursor: nil))
            let store = NoticeStore(computers: [.init(id: "bell-profile", client: Client(page: page))])
            await store.refresh()
            model.notices = store
            model.unreadNoticeCount = store.unread.count
            precondition(model.askCount == 30 && model.approvals.count == 10 && store.notices.count == 200)
            var lines: [String] = []
            for index in 1...5 {
                let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: Self.contentLabel) {
                    let sheet = AttentionSheetController(model: model, environment: environment,
                                                                  activity: activity, sceneState: sceneState)
                    present(sheet, animated: true)
                }
                let line = "Bell open \(index): content \(measurement.contentShows * 1000) ms; longest iteration \(measurement.longestIteration * 1000) ms"
                lines.append(line)
                print(line)
                if index < 5 {
                    await withCheckedContinuation { continuation in
                        dismiss(animated: false) { continuation.resume() }
                    }
                }
            }
            let result = URL.documentsDirectory.appendingPathComponent("bell-profile.txt")
            try lines.joined(separator: "\n").write(to: result, atomically: true, encoding: .utf8)
        } catch {
            print("Bell profile failed: \(error)")
            try? "Bell profile failed: \(error)".write(to: URL.documentsDirectory.appendingPathComponent("bell-profile.txt"),
                                                        atomically: true, encoding: .utf8)
        }
    }

    private struct Client: ManagementClient {
        let page: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { page }
    }
}
#endif
