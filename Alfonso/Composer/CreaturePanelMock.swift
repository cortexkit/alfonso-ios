#if DEBUG
import AvatarKit
import UIKit

/// A mock of the creature panel for approval, launched with
/// `-creature-panel-mock`: the real message bar and the real panel and
/// picker views, fed with recorded samples and making no calls.
///
/// Further launch arguments pick what it shows:
/// - `-creature-panel-head runner|pending|plugin|nologo` (default `runner`):
///   the head whose model the panel shows (`CreaturePanelMock.Head`).
/// - `-creature-panel-state rest|panel|picker|checking|refused` (default
///   `rest`): the bar at rest, the panel open, the picker open, or the panel
///   checking a lost model change or showing a refusal.
/// - `-creature-panel-search <text>`: with `picker`, the search typed into
/// the picker's field, which then takes the keyboard.
@MainActor
enum CreaturePanelMock {
    static let launchArgument = "-creature-panel-mock"

    /// The heads the mock can show.
    enum Head: String, CaseIterable {
        /// Prefrontal's recorded runner head, running GPT-6.1 Sol at xhigh and fast
        /// speed, which Broca's recorded list offers, with its pending change
        /// left out.
        case runner
        /// The same head, with the pending change prefrontal's sample records.
        case pending
        /// A head on prefrontal's OpenCode plugin, which can't switch: prefrontal's
        /// recorded plugin head. Its model is the one the model-name sample
        /// names, standing for the model the chat last ran.
        case plugin
        /// A runner head on a provider with no bundled logo: `sakana`, which
        /// models.dev lists without one.
        case nologo
        /// The head on OpenCode's GPT-6.1 Sol, billed by the token, which
        /// Broca's list also offers from OpenAI under the same name.
        case pertoken
    }

    /// What the mock shows: the bar at rest, the panel open, the picker
    /// open, or the panel's line while a lost reply to a model change is
    /// checked, or after the computer refused one.
    enum State: String { case rest, panel, picker, checking, refused }

    static func argument(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static var requestedHead: Head { argument("-creature-panel-head").flatMap(Head.init) ?? .runner }
    static var requestedState: State { argument("-creature-panel-state").flatMap(State.init) ?? .rest }
    static var requestedSearch: String? { argument("-creature-panel-search") }

    /// The recorded samples the mock draws. Each is a byte-for-byte copy,
    /// in `Alfonso/Composer/MockSamples` (left out of Release builds), of
    /// the pinned file under `AlfonsoTests/Fixtures` that `fixturePath`
    /// names; CreaturePanelTests compares every byte.
    enum Sample: String, CaseIterable {
        /// striatum's `route-head-choices-vectors-v1.4`: Broca's real picker reply.
        case headChoicesBroca = "head-choices-broca"
        /// prefrontal's `runner-head-set-model-vectors-v1.4`.
        case detailsRunnerHead = "details-runner-head"
        case detailsPluginHead = "details-plugin-head"
        /// magic-context's `mc-app-read-samples-v16`: a real long session.
        case tokenBreakdownLong = "token-breakdown-long"
        /// occipital's `phone-reader-model-names-v1`.
        case modelNames = "model-names"

        var fixturePath: String {
            switch self {
            case .headChoicesBroca: "route-head-choices-v1/broca-live-catalog.json"
            case .detailsRunnerHead: "runner-head-set-model-v1/details-runner-head.json"
            case .detailsPluginHead: "runner-head-set-model-v1/details-plugin-head.json"
            case .tokenBreakdownLong: "mc-app-read-samples-v16/token-breakdown-long.json"
            case .modelNames: "phone-reader-model-names-v1/01-names.json"
            }
        }

        func data() throws -> Data {
            guard let url = Bundle.main.url(forResource: "creature-panel-mock-\(rawValue)", withExtension: "json") else {
                throw ManagementCallError(message: "the mock sample \(rawValue) isn't in this build")
            }
            return try Data(contentsOf: url)
        }
    }

    /// A recorded sample's member, re-serialised for its decoder.
    private static func member(_ key: String, of sample: Sample) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: sample.data()) as? [String: Any]
        guard let value = object?[key] else { throw ManagementCallError(message: "sample has no \(key)") }
        return try JSONSerialization.data(withJSONObject: value)
    }

    /// Routing's recorded picker reply for Broca's runner, from the live
    /// catalog, through the reply's own decoder.
    static func choices() throws -> HeadChoicesReply {
        let reply = try JSONSerialization.jsonObject(with: member("reply", of: .headChoicesBroca))
        guard let result = (reply as? [String: Any])?["result"] else {
            throw ManagementCallError(message: "sample has no result")
        }
        return try HeadChoicesReply.decode(JSONSerialization.data(withJSONObject: result))
    }

    static func details(_ sample: Sample) throws -> RunnerHeadDetails {
        try RunnerHeadDetails.decode(member("reply", of: sample))
    }

    /// Magic Context's recorded breakdown of a real long session, through the
    /// transport's reply decoding and the read's own decoder.
    static func breakdown() throws -> SessionContextReads.Breakdown {
        let body = try member("response", of: .tokenBreakdownLong)
        let data = try FedManagementClient.decodeReply(body: body, method: FedOperation.sessionDataRead.rawValue)
        guard let row = try MagicContextReads.tokenBreakdown(data).row else { return .failed }
        return row.isManaged ? .managed(row) : .unmanaged
    }

    /// Occipital's recorded model names, through `display.model_names`'s
    /// own decoder.
    static func names() throws -> [String: ModelNameAnswer] {
        let data = try FedManagementClient.decodeReply(
            body: Sample.modelNames.data(), method: FedOperation.displayModelNames.rawValue)
        return try ModelNames.decode(data).models
    }

    /// What the panel shows for `head`, and the picker's choices: recorded
    /// samples throughout, through the production decoders.
    static func content(for head: Head) throws -> (CreaturePanelContent, [HeadModelChoice]) {
        let runner = try details(.detailsRunnerHead)
        let names = try names()
        let context = try breakdown()
        let choices = try Self.choices().models
        // Prefrontal's recorded head runs Claude Opus 5.5 at fast speed, which
        // Broca's recorded list doesn't offer for Anthropic models. The mock
        // runs the head on a model and speed that list does offer, so the
        // top row and the picker's selected row agree.
        let offered = RunnerHeadModel(provider: "openai", model: "gpt-6.1-sol", variant: "xhigh", serviceTier: "fast")
        let details: RunnerHeadDetails
        switch head {
        case .pending:
            // Still running the model prefrontal's `details-pending-model` sample
            // reports as applied, Claude Sonnet 4.6 at standard speed.
            details = RunnerHeadDetails(
                runnerHeadModel: offered, runnerModule: runner.runnerModule,
                runnerHarness: runner.runnerHarness, pendingPlanChanges: runner.pendingPlanChanges,
                pendingPlanChangesSince: runner.pendingPlanChangesSince,
                appliedRunnerHeadModel: RunnerHeadModel(
                    provider: "anthropic", model: "claude-sonnet-4-6", variant: nil, serviceTier: "standard"))
        case .runner:
            details = RunnerHeadDetails(
                runnerHeadModel: offered, runnerModule: runner.runnerModule,
                runnerHarness: runner.runnerHarness, pendingPlanChanges: nil, pendingPlanChangesSince: nil)
        case .plugin:
            details = try Self.details(.detailsPluginHead)
        case .nologo:
            details = RunnerHeadDetails(
                runnerHeadModel: RunnerHeadModel(
                    provider: "sakana", model: "fugu", variant: "xhigh", serviceTier: "standard"),
                runnerModule: runner.runnerModule, runnerHarness: runner.runnerHarness,
                pendingPlanChanges: nil, pendingPlanChangesSince: nil)
        case .pertoken:
            details = RunnerHeadDetails(
                runnerHeadModel: RunnerHeadModel(
                    provider: "opencode", model: "gpt-6.1-sol", variant: "high", serviceTier: "standard"),
                runnerModule: runner.runnerModule, runnerHarness: runner.runnerHarness,
                pendingPlanChanges: nil, pendingPlanChangesSince: nil)
        }
        let lastRun = HeadModelPick(provider: "anthropic", model: "claude-sonnet-4-5")
        let topRow = HeadModelPresentation.topRow(details, fallback: lastRun)
        var caption = HeadModelPresentation.TopCaption.none
        if case let .switchable(pick) = topRow {
            caption = HeadModelPresentation.topCaption(for: pick, choices: choices, answers: names)
        }
        let content = CreaturePanelContent(
            topRow: topRow,
            pendingChange: details.modelChangeWaits,
            context: context,
            names: names,
            modelCaption: caption)
        return (content, choices)
    }

    /// A classic creature drawn by the app's own renderer, at the panel's
    /// size and without its ground shadow, as the message bar shows it.
    static func creature() async -> UIImage? {
        let avatar = ResolvedAgentAvatar(
            agentId: "creature-panel-mock", fingerprint: "creature-panel-mock",
            genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64),
            type: classicAvatarType, version: 2)
        let side = CreaturePanelView.creatureSide
        let request = AvatarRenderer.Request(
            avatar: avatar, size: CGSize(width: side, height: side), scale: 3, withoutGroundShadow: true)
        let renderer = AvatarRenderer()
        await renderer.prepare([request])
        return renderer.image(request)
    }
}

/// The mock's page: a chat-like page with the real message bar on the
/// keyboard guide and the panel over it.
final class CreaturePanelMockViewController: UIViewController {
    let field = ComposerTextField()
    private(set) lazy var composer = ScreenComposerContainer(field: field)
    private(set) var presenter: CreaturePanelPresenter?
    private var barHeight: NSLayoutConstraint?
    private let head: CreaturePanelMock.Head
    private let initialState: CreaturePanelMock.State
    private let search: String?
    /// Set once the creature is drawn and the requested state is shown.
    private(set) var isReady = false
    var onReady: (() -> Void)?

    init(head: CreaturePanelMock.Head = CreaturePanelMock.requestedHead,
         state: CreaturePanelMock.State = CreaturePanelMock.requestedState,
         search: String? = CreaturePanelMock.requestedSearch) {
        self.head = head
        initialState = state
        self.search = search
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        addTranscript()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        field.backgroundColor = .clear
        field.placeholder = "Message Fonso"
        barHeight = ComposerPagePlacement.install(composer, in: view, height: composer.requiredHeight)
        composer.onHeightChange = { [weak self] height in
            guard let self, let barHeight else { return }
            ComposerPagePlacement.setHeight(height, of: barHeight, in: view)
        }
        composer.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photosAndFiles,
            hasSendControl: true, isSending: false, attachments: [])
        composer.setLayout(editing: false, stacked: false, hasSendControl: true, hasAttachments: false)
        if let barHeight { ComposerPagePlacement.setHeight(composer.requiredHeight, of: barHeight, in: view) }
        Task { @MainActor [weak self] in
            let image = await CreaturePanelMock.creature()
            self?.prepare(creature: image)
        }
    }

    private func prepare(creature: UIImage?) {
        composer.setLeadingAvatar(creature)
        guard let (content, choices) = try? CreaturePanelMock.content(for: head) else { return }
        let presenter = CreaturePanelPresenter(page: view, composer: composer, content: content, choices: choices)
        self.presenter = presenter
        composer.onCreatureTap = { [weak presenter] in presenter?.toggle(animated: true) }
        view.layoutIfNeeded()
        switch initialState {
        case .rest:
            break
        case .panel:
            presenter.open(animated: false)
        case .checking, .refused:
            var content = content
            content.note = initialState == .checking
                ? HeadModelFailure.checking
                : HeadModelFailure.refusalSentence(code: "operator_required")
            presenter.update(content: content, choices: choices)
            presenter.open(animated: false)
        case .picker:
            presenter.open(animated: false)
            presenter.openPicker(animated: false)
            if let search {
                presenter.picker.searchField.text = search
                presenter.picker.applyFilter()
                presenter.picker.searchField.becomeFirstResponder()
            }
        }
        isReady = true
        onReady?()
    }

    /// A few lines standing for the conversation above the bar.
    private func addTranscript() {
        let lines: [(String, Bool)] = [
            ("Can you check why the nightly build failed?", true),
            ("The build stopped at the signing step: the certificate expired yesterday. "
                + "I renewed it and started the build again; it passed.", false),
            ("Thanks. Which model are you on right now?", true),
        ]
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (text, mine) in lines {
            let label = UILabel()
            label.text = text
            label.numberOfLines = 0
            label.font = .systemFont(ofSize: 17)
            label.textColor = mine ? AgentPagePalette.UIColors.inkSoft : AgentPagePalette.UIColors.ink
            label.textAlignment = mine ? .right : .natural
            stack.addArrangedSubview(label)
        }
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }
}

#endif
