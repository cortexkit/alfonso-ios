import Observation
import SubcChatAskSupport
import UIKit

/// Opens an ask by id. When a board already has its record, the page draws
/// that initial ask at once and then reads it again for any changes.
class AskRecordScreen: UIViewController {
    let requestID: String
    let engine: AskListViewModel
    let computerNames: [String]
    var retryInterval: Duration = .seconds(5)

    static let loadingTitle = String(localized: .Asks.askOpening)
    static let unavailableTitle = String(localized: .Asks.askUnavailable)
    static let unreachableTitle = String(localized: .Asks.askComputerNotAnswering)

    private let environment: AppEnvironment
    private let activity: UserActivityMonitor
    private let navigator: ScreenNavigator?
    private let underSheetHandle: Bool
    private let openHire: OpenHiringForm?
    private let locale: Locale
    private let now: () -> Date
    private let copyDraft: (String) -> Void
    private var sceneState: UIScene.ActivationState
    private var ask: AskRequest?
    private var problem: RecordOpenProblem.Problem?
    private var problemDraftKey: AskDraftStore.Key?
    private var content: UIView?
    private var detail: AskDetailView?
    private var hireOfferComputerID: String?
    private var hireOfferRead: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var startedRead = false
    private var appeared = false
    private var appActive = UIApplication.shared.applicationState == .active
    private let paper = AskPagePaper()
    private lazy var header = AskPageHeader(underSheetHandle: underSheetHandle) { [weak self] in self?.close() }

    init(requestID: String, engine: AskListViewModel, initial: AskRequest? = nil, computerNames: [String] = [],
         environment: AppEnvironment, activity: UserActivityMonitor, sceneState: UIScene.ActivationState,
         navigator: ScreenNavigator? = nil, underSheetHandle: Bool = false,
         problem: RecordOpenProblem.Problem? = nil, locale: Locale = .autoupdatingCurrent,
         now: @escaping () -> Date = { .now }, openHire: OpenHiringForm? = nil,
         draftComputerID: String? = nil, copyDraft: @escaping (String) -> Void = { UIPasteboard.general.string = $0 }) {
        self.requestID = requestID
        self.engine = engine
        self.computerNames = computerNames
        self.environment = environment
        self.activity = activity
        self.sceneState = sceneState
        self.navigator = navigator
        self.underSheetHandle = underSheetHandle
        self.openHire = openHire
        self.locale = locale
        self.now = now
        self.copyDraft = copyDraft
        self.ask = initial
        self.problem = problem
        self.problemDraftKey = draftComputerID.map { .init(computerID: $0, requestID: requestID) }
        self.isMissingVerifiedComputer = problem != nil
        super.init(nibName: nil, bundle: nil)
        title = initial == nil ? (problem != nil ? Self.unavailableTitle : Self.loadingTitle) : String(localized: .Asks.askBack)
    }

    private let isMissingVerifiedComputer: Bool

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(paper)
        view.addSubview(header)
        header.isHidden = isMissingVerifiedComputer
        paper.isHidden = isMissingVerifiedComputer
        renderRecord()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (screen: Self, _) in
            if screen.content is AskDraftFallback { screen.renderRecord() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(resumeReads), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pauseReads), name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appeared = true
        refreshHeader()
        restartRead()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        cancelRead()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let top = safe.top + (isMissingVerifiedComputer ? 0 : header.contentHeight)
        paper.frame = view.bounds
        header.safeTop = safe.top
        header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        header.setNeedsLayout()
        if let detail {
            detail.view.frame = view.bounds
            detail.updatePageInsets(top: top, bottom: safe.bottom)
        } else if let indicator = content as? UIActivityIndicatorView {
            indicator.center = CGPoint(x: view.bounds.midX, y: (top + view.bounds.height - safe.bottom) / 2)
        } else {
            content?.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: max(0, view.bounds.height - top - safe.bottom))
        }
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        detail?.setSceneState(state)
    }

    @objc private func resumeReads() {
        appActive = true
        restartRead()
    }

    @objc private func pauseReads() {
        appActive = false
        cancelRead()
    }

    private func cancelRead() {
        readTask?.cancel()
        readTask = nil
    }

    private func restartRead() {
        cancelRead()
        guard appeared, appActive, ask == nil, !isMissingVerifiedComputer else { return }
        readTask = Task { [weak self, engine, requestID, retryInterval] in
            while !Task.isCancelled {
                let isReread = self?.startedRead == true
                self?.startedRead = true
                let outcome = await ManagementReadPriority.withBackground(if: isReread) {
                    await engine.openRecord(requestID: requestID)
                }
                guard !Task.isCancelled, let self else { return }
                switch outcome {
                case let .found(record):
                    ask = record
                    problem = nil
                    renderRecord()
                    return
                case let .gone(computer):
                    showProblem(.gone(computerName: RecordOpenProblem.name(computer, in: computerNames)), computer: computer)
                    return
                case let .unreachable(computer):
                    showProblem(.unreachable(computerName: RecordOpenProblem.name(computer, in: computerNames)), computer: computer)
                case let .unconfirmed(computer):
                    showProblem(.unconfirmed(computerName: RecordOpenProblem.name(computer, in: computerNames)), computer: computer)
                }
                do { try await Task.sleep(for: retryInterval) } catch { return }
            }
        }
    }

    private func showProblem(_ problem: RecordOpenProblem.Problem, computer: Int?) {
        let key = engine.draftKey(requestID: requestID, computer: computer)
        guard self.problem != problem || problemDraftKey != key else { return }
        self.problem = problem
        problemDraftKey = key
        renderRecord()
    }

    private func renderRecord() {
        content?.removeFromSuperview()
        if let ask {
            title = String(localized: .Asks.askBack)
            let detail = AskDetailView(model: engine, ask: ask, environment: environment, activity: activity,
                sceneState: sceneState, computerNames: computerNames, now: now, locale: locale, copyDraft: copyDraft,
                close: { [weak self] in self?.close() })
            self.detail = detail
            addChild(detail)
            content = detail.view
            view.insertSubview(detail.view, belowSubview: header)
            detail.didMove(toParent: self)
            watchHireOffer(for: detail)
        } else if let problem {
            title = problem.isUnreachable ? Self.unreachableTitle : Self.unavailableTitle
            if let key = problemDraftKey, let draft = engine.askDrafts.draft(for: key) {
                content = AskDraftFallback(draft: draft, traits: traitCollection, copy: { [copyDraft] in copyDraft(draft.text) }) { [weak self] in
                    guard let self, engine.askDrafts.discard(key) else { return }
                    renderRecord()
                }
            } else {
                content = AskRecordProblem(problem: problem) { [weak self] in
                    self?.startedRead = false
                    self?.restartRead()
                }
            }
        } else {
            title = Self.loadingTitle
            let spinner = AskRecordLoadingIndicator(style: .medium)
            spinner.sizeToFit()
            spinner.startAnimating()
            spinner.isAccessibilityElement = true
            spinner.accessibilityTraits = .updatesFrequently
            content = spinner
        }
        if let content, content.superview !== view { view.insertSubview(content, belowSubview: header) }
        view.accessibilityElements = [header, content].compactMap { $0 }
        refreshHeader()
        view.setNeedsLayout()
    }

    private func watchHireOffer(for detail: AskDetailView) {
        guard let openHire, detail.isHireDecision else { return }
        let source = withObservationTracking { () -> (id: String, connection: HiringConnection)? in
            let record = detail.current
            guard engine.isOpen(record), let proposal = engine.hireDecision(for: record),
                  proposal.action == "hire", proposal.canApprove else { return nil }
            return engine.hireProposalSource(for: requestID)
        } onChange: { [weak self, weak detail] in
            Task { @MainActor in
                guard let self, let detail, self.detail === detail else { return }
                self.watchHireOffer(for: detail)
            }
        }
        guard hireOfferComputerID != source?.id else { return }
        hireOfferComputerID = source?.id
        hireOfferRead?.cancel()
        detail.changeHireProposal = nil
        guard let source else { return }
        hireOfferRead = Task { [weak self, weak detail] in
            guard await source.connection.offers(), !Task.isCancelled, let detail,
                  self?.engine.hireProposalSource(for: detail.ask.requestID)?.id == source.id else { return }
            detail.changeHireProposal = { [weak self] ask, proposal in
                guard let self else { return }
                guard engine.hireProposalSource(for: ask.requestID)?.id == source.id else {
                    environment.toasts.show(HiringWords.formUnavailable, placement: underSheetHandle ? .bottom : .top)
                    return
                }
                openHire(.proposal(.init(askID: ask.requestID, decision: proposal), computerID: source.id), self)
            }
        }
    }

    private func refreshHeader() {
        let asker = withObservationTracking {
            ask.map { ask in
                guard ask.purpose == HireDecision.purpose else { return AskAsker.resolve(ask, in: .shared) }
                let directory = AgentCreatureDirectory.shared
                let head = directory.entry(agentID: ask.askerAgentID) ?? directory.entry(session: ask.askerSessionID)
                return AskAsker(title: head?.name ?? String(localized: .Asks.aFonsoFirst), creature: head?.creature, tint: .neutral)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshHeader() }
        }
        header.show(asker)
        if paper.tint != (asker?.tint ?? .neutral) { paper.tint = asker?.tint ?? .neutral }
    }

    private func close() {
        ScreenNavigator.performClose(navigator) { [weak self] in
            guard let self else { return }
            if let navigationController, navigationController.topViewController === self,
               navigationController.viewControllers.count > 1 {
                navigationController.popViewController(animated: true)
            } else {
                dismiss(animated: true)
            }
        }
    }
}

private final class AskRecordLoadingIndicator: UIActivityIndicatorView {
    override var accessibilityLabel: String? {
        get { nil }
        set { super.accessibilityLabel = newValue }
    }
}

/// The state shown while the original record cannot be opened.
final class AskRecordProblem: UIView {
    private let picture: UIImageView
    private let icon: String
    private let titleLabel: UILabel
    private let explanation: UILabel
    private let retry: AskPageButton?
    private let retryLabel: UILabel?
    private let titleGroup: UIView
    private let record: RecordOpenProblem.Record

    init(problem: RecordOpenProblem.Problem, record: RecordOpenProblem.Record = .ask, tryNow: @escaping () -> Void) {
        self.record = record
        let title: String, message: String, icon: String
        switch problem {
        case let .gone(name):
            title = RecordOpenProblem.goneTitle(record)
            message = RecordOpenProblem.goneDetail(name, record)
            icon = "questionmark.circle"
        case let .notShown(name):
            title = RecordOpenProblem.notShownTitle(record)
            message = RecordOpenProblem.notShownDetail(name)
            icon = "exclamationmark.triangle"
        case let .unreachable(name):
            title = RecordOpenProblem.unreachableTitle(name)
            message = RecordOpenProblem.unreachableDetail(name, record)
            icon = "wifi.exclamationmark"
        case let .unconfirmed(name):
            title = UnconfirmedAppWords.title(name)
            message = RecordOpenProblem.unconfirmedDetail(record)
            icon = "exclamationmark.triangle"
        }
        self.icon = icon
        picture = AskPageUI.symbol(icon, font: .systemFont(ofSize: 54), color: .secondaryLabel)
        titleLabel = AskPageUI.text(title, .systemFont(ofSize: 22, weight: .bold), .label)
        titleLabel.textAlignment = .center
        explanation = AskPageUI.text(message, .preferredFont(forTextStyle: .subheadline), .secondaryLabel)
        explanation.textAlignment = .center
        titleGroup = UIView()
        titleGroup.isAccessibilityElement = true
        titleGroup.accessibilityLabel = title
        titleGroup.accessibilityTraits = .staticText
        if !problem.isUnreachable {
            retry = nil
            retryLabel = nil
        } else {
            let label = AskPageUI.text(String(localized: .Asks.tryNow), .preferredFont(forTextStyle: .subheadline), .tintColor)
            label.textAlignment = .center
            retryLabel = label
            retry = AskPageButton(String(localized: .Asks.tryNow), content: AskPageCard(label, radius: 8, fill: .secondarySystemFill,
                stroke: .clear, inset: 0, castsShadow: false, isCapsule: true), action: tryNow)
        }
        super.init(frame: .zero)
        titleGroup.addSubview(picture)
        titleGroup.addSubview(titleLabel)
        addSubview(titleGroup)
        addSubview(explanation)
        if let retry { addSubview(retry) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let titleMetrics = UIFontMetrics(forTextStyle: .title2)
        let bodyMetrics = UIFontMetrics(forTextStyle: .subheadline)
        let iconMetrics = UIFontMetrics(forTextStyle: .title1)
        let font = bodyMetrics.scaledFont(for: .systemFont(ofSize: 15), compatibleWith: traitCollection)
        let title = titleMetrics.scaledFont(for: .systemFont(ofSize: 22, weight: .bold), compatibleWith: traitCollection)
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        // The unavailable-record layout uses a larger title and explanation
        // than its action once accessibility text sizes are selected.
        titleLabel.font = isAccessibilitySize ? title.withSize(title.pointSize + (title.pointSize - 22) * 0.16) : title
        let explanationFont = isAccessibilitySize ? font.withSize(font.pointSize + (font.pointSize - 15) * 0.235) : font
        if (retry == nil || (record == .approval && !isAccessibilitySize)), let text = explanation.text {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineSpacing = 2
            paragraph.lineBreakStrategy = explanation.lineBreakStrategy
            explanation.attributedText = NSAttributedString(string: text, attributes: [
                .font: explanationFont, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: paragraph,
            ])
        } else { explanation.font = explanationFont }
        retryLabel?.font = font
        picture.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize:
            iconMetrics.scaledValue(for: 54, compatibleWith: traitCollection)))
        let width = max(0, bounds.width - (isAccessibilitySize ? 32 : 48))
        let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
        let titleSize = titleLabel.sizeThatFits(proposal)
        var explanationSize = explanation.sizeThatFits(proposal)
        if record == .approval, retry == nil, !isAccessibilitySize, explanationSize.height > explanationFont.lineHeight * 1.5 {
            // Keep the wrapped explanation centred beneath the unavailable title.
            let titleWidth = CGSize(width: titleSize.width, height: proposal.height)
            let narrower = explanation.sizeThatFits(titleWidth)
            if narrower.height == explanationSize.height { explanationSize = narrower }
        }
        let iconHeight = iconMetrics.scaledValue(for: 67, compatibleWith: traitCollection) - (isAccessibilitySize ? 1.5 : 0)
        let titleHeight = iconHeight + titleSize.height
        let labelSize = retryLabel?.sizeThatFits(proposal) ?? .zero
        retryLabel?.font = explanationFont
        let buttonWidth = labelSize.width + bodyMetrics.scaledValue(for: 20, compatibleWith: traitCollection)
            + max(0, font.pointSize - 15) * 0.1
        let buttonHeight = labelSize.height + 10 + max(0, font.pointSize - 15) * 0.25
        let retryHeight: CGFloat = retry == nil ? 0 : buttonHeight + 20
        let height = titleHeight + 3 + explanationSize.height + retryHeight
        let centerOffset: CGFloat = retry == nil ? -8 : (isAccessibilitySize ? 3 : 1.5)
        titleGroup.frame = CGRect(x: (bounds.width - titleSize.width) / 2, y: (bounds.height - height) / 2 + centerOffset,
                                  width: titleSize.width, height: titleHeight)
        picture.frame = CGRect(x: 0, y: 0, width: titleSize.width, height: iconHeight - 11)
        titleLabel.frame = CGRect(x: 0, y: iconHeight, width: titleSize.width, height: titleSize.height)
        explanation.frame = CGRect(x: (bounds.width - explanationSize.width) / 2, y: titleGroup.frame.maxY + 3,
                                   width: explanationSize.width, height: explanationSize.height)
        retry?.frame = CGRect(x: (bounds.width - buttonWidth) / 2, y: explanation.frame.maxY + 20, width: buttonWidth, height: buttonHeight)
    }
}
