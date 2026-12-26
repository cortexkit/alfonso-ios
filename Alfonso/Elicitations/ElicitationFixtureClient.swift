#if DEBUG
import Foundation
import UIKit

/// Canned consent-card replies for building and inspecting the card on a
/// simulator without a live provider.
///
/// Serves the records as wire JSON, spelled with `ElicitationWireKeys`, so what
/// the screen shows has passed through the production decoder. Answering
/// settles the record; the first read after that reports the agent's result,
/// standing in for the execution report that follows an approval.
actor ElicitationFixtureClient: ManagementClient {
    private var records: [String: [String: Any]]
    private var order: [String]
    private var executionPending = Set<String>()
    private var revision = 0

    static let githubLoginID = "eli_fixture_github_login"
    static let flowInstallID = "eli_fixture_flow_install"
    static let appControlID = "eli_fixture_app_control"

    init() {
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        typealias K = ElicitationWireKeys
        let login: [String: Any] = [
            K.elicitationID: Self.githubLoginID,
            K.createdAtMs: now - 20_000,
            K.expiresAtMs: now + 4 * 60_000,
            K.blockUntilMs: now + 40_000,
            K.kind: "consent",
            K.title: "Copy a login",
            K.prompt: "PLEX wants to copy your github.com login from a browser on this computer",
            K.subject: [
                K.subjectAgentID: "agt_plex",
                K.subjectHeadAgentID: "agt_plex",
                K.subjectLabel: "PLEX",
            ],
            K.target: [K.targetKind: "site", K.targetLabel: "github.com, api.github.com"],
            K.facts: [
                [K.factLabel: "Origins", K.factValue: "https://github.com, https://api.github.com"],
                [K.factLabel: "Browser", K.factValue: "Chrome, profile Work"],
                [K.factLabel: "Account", K.factValue: "robin@example.com"],
                [K.factLabel: "Kept", K.factValue: "For this session only"],
            ],
            K.preview: [
                K.previewLabel: "What PLEX will do",
                K.previewText: "Copy the github.com session cookie from Chrome into the Fonso's own browser, then open the pull request it was asked to review.",
            ],
            K.options: [
                [
                    K.optionID: "transfer:chrome", K.optionLabel: "Allow",
                    K.optionEffect: K.effectGrant,
                    K.optionDetail: "Copy the login from Chrome once",
                ],
                [
                    K.optionID: "hand_off", K.optionLabel: "I'll sign in myself",
                    K.optionEffect: "hand_off",
                ],
                [K.optionID: "deny", K.optionLabel: "Don't allow", K.optionEffect: K.effectDecline],
            ],
            K.defaultChoice: "deny",
            K.urgency: "normal",
            K.materialDamage: false,
            K.onExpiry: "decline",
            K.lateExecution: "refuse",
            K.state: K.statePending,
        ]
        // A flow install card in the shape the consent module serves for flows:
        // plain-sentence facts, the flow's code, and the trial run in words.
        let flow: [String: Any] = [
            K.elicitationID: Self.flowInstallID,
            K.createdAtMs: now - 60_000,
            K.expiresAtMs: now + 23 * 3_600_000,
            K.kind: "flow_install",
            K.title: "Install flow harbor-log-summary v1",
            K.prompt: "Every 4 hours, wake Maple to read the harbor log and write a short summary of it.",
            K.subject: [
                K.subjectAgentID: "agt_maple", K.subjectHeadAgentID: "agt_maple", K.subjectLabel: "Maple",
            ],
            K.target: [K.targetKind: "flow", K.targetLabel: "harbor-log-summary v1"],
            K.facts: [
                [K.factLabel: "Runs", K.factValue: "Every 4 hours"],
                [K.factLabel: "Can wake", K.factValue: "Maple, with a digest item"],
                [K.factLabel: "Author", K.factValue: "Maple (verified)"],
            ],
            K.dryRunText: [
                K.dryRunSummary: "In the last 24 h it would have run 6 times, every 4 hours. Each run would wake Maple once.",
                K.dryRunWould: ["Wake Maple: 'Harbor log due'"],
                K.dryRunProblems: [String](),
            ],
            K.sourceCode: [
                K.sourceLanguage: "typescript",
                K.sourceText: """
                    export default flow({
                      schedule: { every: "4h" },
                      async run(ctx) {
                        await ctx.sink.digest('Maple', {
                          title: 'Harbor log due',
                          body: 'Read what is new in the harbor log and write a short summary.',
                        }, 'wake');
                      },
                    });
                    """,
            ],
            K.options: [
                [K.optionID: "allow", K.optionLabel: "Approve", K.optionEffect: K.effectGrant],
                [K.optionID: "deny", K.optionLabel: "Decline", K.optionEffect: K.effectDecline],
            ],
            K.defaultChoice: "deny",
            K.materialDamage: true,
            K.state: K.statePending,
        ]
        // An app permission card like the ones the computer-control module
        // (Cerebellum) sends: the agent asks to use one app, TextEdit, and the
        // card also offers two danger options that grant the whole computer,
        // far more than the request.
        let wholeComputer = "Covers every app, including taking over your mouse and keyboard."
        let app: [String: Any] = [
            K.elicitationID: Self.appControlID,
            K.createdAtMs: now - 30_000,
            K.expiresAtMs: now + 5 * 60_000,
            K.kind: "consent",
            K.title: "Allow TextEdit",
            K.prompt: "ALF wants to use TextEdit.",
            K.subject: [K.subjectAgentID: "agt_alf", K.subjectHeadAgentID: "agt_alf", K.subjectLabel: "ALF"],
            K.requesterName: "Cerebellum",
            K.target: [K.targetKind: "app", K.targetLabel: "TextEdit"],
            K.options: [
                [K.optionID: "app_30m", K.optionLabel: "Use TextEdit for 30 minutes", K.optionEffect: K.effectGrant],
                [K.optionID: "app_always", K.optionLabel: "Always allow TextEdit", K.optionEffect: K.effectGrant],
                [K.optionID: "deny", K.optionLabel: "Don't allow", K.optionEffect: K.effectDecline],
                [
                    K.optionID: "computer_30m", K.optionLabel: "Use the whole computer for 30 minutes",
                    K.optionEffect: K.effectGrant, K.optionGroup: K.groupDanger, K.optionDetail: wholeComputer,
                ],
                [
                    K.optionID: "computer_always", K.optionLabel: "Always allow the whole computer",
                    K.optionEffect: K.effectGrant, K.optionGroup: K.groupDanger, K.optionDetail: wholeComputer,
                ],
            ],
            K.defaultChoice: "deny",
            K.materialDamage: true,
            K.state: K.statePending,
        ]
        records = [Self.githubLoginID: login, Self.flowInstallID: flow, Self.appControlID: app]
        order = [Self.githubLoginID, Self.flowInstallID, Self.appControlID]
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method.hasPrefix("consent.")
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        typealias K = ElicitationWireKeys
        try await Task.sleep(for: .milliseconds(150))
        switch method {
        case FedOperation.consentListPending.rawValue:
            let token = "fixture-\(revision)"
            if params["if_revision"] as? String == token {
                return try JSONSerialization.data(withJSONObject: ["revision": token, "unchanged": true])
            }
            let pending = order.compactMap { records[$0] }
                .filter { ($0[K.state] as? String) == K.statePending }
            return try JSONSerialization.data(withJSONObject: [K.listRows: pending, "revision": token])

        case FedOperation.consentGet.rawValue:
            guard let id = params[K.paramElicitationID] as? String, var record = records[id] else {
                throw ManagementCallError(message: "No such card", code: "elicitation_not_found",
                    moduleSource: FedManagementClient.moduleSource(for: method))
            }
            if executionPending.remove(id) != nil {
                record[K.execution] = K.executionExecuted
                records[id] = record
            }
            return try JSONSerialization.data(withJSONObject: record)

        case FedOperation.consentAnswer.rawValue:
            guard let id = params[K.paramElicitationID] as? String,
                  let choice = params[K.paramChoiceID] as? String,
                  var record = records[id]
            else {
                return try JSONSerialization.data(withJSONObject: [K.replyOK: false, K.replyCode: K.codeNotFound])
            }
            if (record[K.state] as? String) != K.statePending {
                let same = (record[K.answeredChoiceID] as? String) == choice
                return try JSONSerialization.data(withJSONObject: same
                    ? [K.replyOK: true, K.replyAlreadyAnswered: true, K.replyRecord: record]
                    : [K.replyOK: false, K.replyCode: K.codeConflict, K.replyRecord: record])
            }
            record[K.state] = K.stateAnswered
            record[K.answeredChoiceID] = choice
            record[K.answeredAtMs] = Int64(Date().timeIntervalSince1970 * 1_000)
            record.removeValue(forKey: K.blockUntilMs)
            records[id] = record
            revision += 1
            executionPending.insert(id)
            return try JSONSerialization.data(withJSONObject: [
                K.replyOK: true, K.replyAlreadyAnswered: false, K.replyRecord: record,
            ])

        default:
            throw ManagementCallError(message: "\(method): not supported by the consent fixture")
        }
    }
}

/// Launch-only host for the consent card: `-consent-card-fixture` with
/// `-consent-card-state pending|armed|answered` draws the card in that state,
/// driven through the same store and taps a reader would use. Adding
/// `-consent-card-kind flow` draws the flow install card instead of the login
/// card, and `-consent-card-kind danger` the app card with its danger zone,
/// where `-consent-card-state armed-danger` arms its first danger option.
@MainActor
final class ElicitationFixtureHost: UIViewController {
    static let argument = "-consent-card-fixture"
    private let store = ElicitationStore(client: ElicitationFixtureClient())
    private let requestedState: String
    private let cardID: String
    private var sceneState: UIScene.ActivationState
    private var started = false
    private var page: ElicitationScreen?
    private let spinner = UIActivityIndicatorView(style: .medium)

    init(arguments: [String], sceneState: UIScene.ActivationState) {
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        requestedState = value("-consent-card-state") ?? "pending"
        cardID = switch value("-consent-card-kind") {
        case "flow": ElicitationFixtureClient.flowInstallID
        case "danger": ElicitationFixtureClient.appControlID
        default: ElicitationFixtureClient.githubLoginID
        }
        self.sceneState = sceneState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(spinner)
        spinner.startAnimating()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        page?.view.frame = view.bounds
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        page?.setSceneState(state)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task {
            await store.refresh()
            if let record = store.record(id: cardID),
               let grant = record.options.first(where: { $0.effect.isGrant }) {
                switch requestedState {
                case "armed":
                    await store.tap(grant, on: record)
                case "answered":
                    await store.tap(grant, on: record)
                    await store.tap(grant, on: record)
                case "armed-danger":
                    if let danger = record.options.first(where: \.isDanger) {
                        await store.tap(danger, on: record)
                    }
                default:
                    break
                }
            }
            let page = ElicitationScreen(elicitationID: cardID, store: store, sceneState: sceneState)
            self.page = page
            addChild(page)
            page.beginAppearanceTransition(true, animated: false)
            page.view.frame = view.bounds
            view.addSubview(page.view)
            page.didMove(toParent: self)
            page.endAppearanceTransition()
            spinner.stopAnimating()
        }
    }
}
#endif
