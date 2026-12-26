import Observation
import UIKit

/// Full-screen transcript navigation. The chat owns keyboard and home-indicator
/// clearance; the parent reserves only the space above the transcript.
@MainActor
final class ConversationScreenController: UIViewController {
    let chat: AlfonChatViewController
    private let referenceDirectory: AgentCreatureDirectory
    private let titleLabel = UILabel()
    private let titleStack = UIStackView()
    private let freshness = UIStackView()
    private let freshnessLabel = UILabel()
    private let detailButton = DetailButton(type: .system)
    private lazy var detailItem = UIBarButtonItem(customView: detailButton)
    private lazy var chatDetail = ChatDetailGear(button: detailButton, host: self, barItem: detailItem)
    private var detailButtonWidth: NSLayoutConstraint?
    private var chatColumn: ChatDetailColumn?

    init(label: String, session: String, sender: any AlfonChatSender, client: any ManagementClient,
         harness: String = ConversationHarness.chat, store: SentMessageStore = .shared,
         copies: ChatListCopies = AppStores.current.chatCopies, readOnly: Bool = false,
         levelWiring: ChatLevelWiring,
         referenceDirectory: AgentCreatureDirectory = .shared, pushPeerThread: ((PeerThreadRoute) -> Void)? = nil) {
        self.referenceDirectory = referenceDirectory
        chat = AlfonChatViewController(agentLabel: label, session: session, sender: sender, client: client,
            harness: harness, levelWiring: levelWiring,
            store: store, copies: copies,
            readOnly: readOnly, opensSessionDetailsWhenReadOnly: true)
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
        titleLabel.text = label
        chat.pushPeerThread = pushPeerThread
        observeDirectory()
    }

    required init?(coder: NSCoder) { nil }

    var referenceProject: ProjectInformation? {
        referenceDirectory.entry(harness: chat.harness, session: chat.session)?.projectInformation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        addChild(chat)
        let body = chat.view!
        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            body.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        chatColumn = ChatDetailColumn(chat: chat, in: self, available: view.safeAreaLayoutGuide)
        chat.didMove(toParent: self)
        installNavigation()
        observeFreshness()
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: Self, _) in
            ChatDetailGear.dismiss(from: controller)
            controller.chatColumn?.updateLimit()
        }
    }

    private func installNavigation() {
        let spinner = UIActivityIndicatorView(style: .medium)
        let spinnerBox = UIView()
        spinnerBox.translatesAutoresizingMaskIntoConstraints = false
        spinner.center = CGPoint(x: 6, y: 6)
        spinner.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        spinner.startAnimating()
        spinnerBox.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinnerBox.widthAnchor.constraint(equalToConstant: 12),
            spinnerBox.heightAnchor.constraint(equalToConstant: 12),
        ])
        freshnessLabel.text = AlfonChatViewController.freshnessIndicatorText
        freshnessLabel.textColor = .secondaryLabel
        freshness.addArrangedSubview(spinnerBox)
        freshness.addArrangedSubview(freshnessLabel)
        freshness.alignment = .center
        freshness.spacing = 4
        freshness.isAccessibilityElement = true
        freshness.accessibilityLabel = freshnessLabel.text
        freshness.accessibilityIdentifier = AlfonChatViewController.freshnessIndicatorAccessibilityID
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityTraits = .staticText
        titleStack.addArrangedSubview(titleLabel)
        titleStack.addArrangedSubview(freshness)
        titleStack.axis = .vertical
        titleStack.alignment = .center
        navigationItem.titleView = titleStack
        detailButton.tintColor = .label
        detailButton.translatesAutoresizingMaskIntoConstraints = false
        let width = detailButton.widthAnchor.constraint(equalToConstant: 36)
        detailButtonWidth = width
        NSLayoutConstraint.activate([width, detailButton.heightAnchor.constraint(equalToConstant: 36)])
        navigationItem.rightBarButtonItem = detailItem
        chatDetail.follow(chat)
        updateTitleFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateTitleFonts()
        }
    }

    private func updateTitleFonts() {
        // The navigation bar scales its inline title more conservatively than
        // document text, leaving room for both toolbar controls.
        titleLabel.font = ConversationTitleTypography.nameFont(compatibleWith: traitCollection)
        freshnessLabel.font = .preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
        let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        detailButton.scalesForAccessibility = accessibility
        detailButtonWidth?.constant = accessibility ? 37.33 : 36
        detailButton.setImage(UIImage(systemName: ChatDetailGear.symbol, withConfiguration: UIImage.SymbolConfiguration(
            pointSize: accessibility ? 21 : 17, weight: .medium)), for: .normal)
        titleStack.invalidateIntrinsicContentSize()
    }

    private func observeFreshness() {
        withObservationTracking {
            let hidden = !chat.freshness.isCheckingConversationFreshness
            if freshness.isHidden != hidden { freshness.isHidden = hidden; titleStack.invalidateIntrinsicContentSize() }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeFreshness() }
        }
    }

    private func observeDirectory() {
        let entry = withObservationTracking {
            referenceDirectory.entry(harness: chat.harness, session: chat.session)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeDirectory() }
        }
        // The directory drops an agent's previous session when it moves. The
        // level still belongs to the same agent for the lifetime of this chat.
        chat.levelWiring.resolveAgentID(entry?.agentID)
        chat.setReferenceProject(entry?.projectInformation)
    }
}

private final class DetailButton: UIButton {
    var scalesForAccessibility = false

    override var accessibilityFrame: CGRect {
        get {
            let frame = super.accessibilityFrame
            guard !scalesForAccessibility else { return frame }
            // The glass hit area is wider than the focused inline gear glyph.
            return frame.insetBy(dx: max(0, (frame.width - 31.33) / 2), dy: 0)
        }
        set { super.accessibilityFrame = newValue }
    }
}
