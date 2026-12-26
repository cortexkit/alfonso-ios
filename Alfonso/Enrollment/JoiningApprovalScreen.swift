import SubcFed
import Observation
import UIKit

/// What the waiting screen shows, worked out from the wait's state alone.
///
/// The phone's name is the one piece of text the account sent; it is shown
/// quoted, as the request names this phone. The code is computed from this
/// phone's own keys, the way the approving device computes it from the
/// request, so the two match only for this phone's request.
struct JoiningApprovalPresentation: Equatable {
    enum Button: Equatable {
        case withdraw
        case forgetAccountKey
        case signInAgain
        /// Stops retrying while the account changes its settings.
        case stop
    }

    struct Action: Equatable {
        let button: Button
        let title: String
        var isDestructive: Bool { button == .forgetAccountKey }
    }

    let title: String
    /// Whether the request still waits on someone: the card's outline is
    /// amber, as on the approving device.
    let waiting: Bool
    let symbol: String
    let lead: String
    /// The phone's name as the request shows it.
    let deviceName: String?
    let code: String?
    let codeNote: String?
    let deadline: String?
    /// Shown with a spinner while the phone finishes joining.
    let progress: String?
    let notice: String?
    let actions: [Action]

    static let withdrawTitle = "Withdraw request"
    static let codeNote = "Type this code on the device that approves this phone."
    private static let withdrawFailure = "Couldn't withdraw the request. Check your connection and try again."

    static func gated(locked: Bool, previous: Self?, withdrawFailed: Bool) -> Self {
        let reason = locked ? "Unlock this phone to continue waiting for approval."
            : EnrollmentFailureNotice.Step.enroll.fallback
        return Self(
            title: previous?.title ?? "Waiting for approval", waiting: true, symbol: previous?.symbol ?? "checkmark.shield",
            lead: previous?.lead ?? "", deviceName: previous?.deviceName, code: nil, codeNote: nil,
            deadline: previous?.deadline, progress: nil, notice: withdrawFailed ? "\(withdrawFailure) \(reason)" : reason,
            actions: [])
    }

    /// The account is changing its approval settings, so the enrollment
    /// itself is retried; there is no request yet.
    static func preparing(retryAt: Date?, clock: DeviceApprovalClock) -> Self {
        let when = retryAt.map { "Alfonso will try again \(clock.moment($0))." }
            ?? "Alfonso will try again shortly."
        return Self(
            title: "Your account is changing its settings", waiting: true, symbol: "gearshape.2",
            lead: "Your account is changing how it approves new devices, so it can't add this phone "
                + "right now. \(when)",
            deviceName: nil, code: nil, codeNote: nil, deadline: nil, progress: nil, notice: nil,
            actions: [Action(button: .stop, title: "Stop and sign in later")])
    }

    static func make(
        phase: JoiningApprovalModel.Phase, notice: JoiningApprovalModel.Notice?,
        view: DeviceApprovalEnrollmentView, code: String, nextPollAt: Date, clock: DeviceApprovalClock,
        accountRecovery: EnrollmentFailureNotice.AccountRecovery = .gear
    ) -> Self {
        let noticeLine = notice.map { noticeText($0, nextPollAt: nextPollAt, clock: clock, accountRecovery: accountRecovery) }
        let withdraw = Action(button: .withdraw, title: withdrawTitle)
        switch phase {
        case .waiting:
            return Self(
                title: "Waiting for approval", waiting: true, symbol: "checkmark.shield",
                lead: "Your account needs another of its devices to approve this phone before it can join. "
                    + "Approve the request on that device.",
                deviceName: view.deviceName, code: code, codeNote: codeNote,
                deadline: deadlineLine(view, clock: clock), progress: nil, notice: noticeLine,
                actions: [withdraw])
        case .approved:
            return Self(
                title: "Approved", waiting: true, symbol: "checkmark.shield",
                lead: "Your account approved this phone.",
                deviceName: view.deviceName, code: code, codeNote: nil, deadline: nil,
                progress: "Finishing adding this phone\u{2026}", notice: noticeLine,
                actions: [withdraw])
        case .keyMismatch:
            return Self(
                title: "Can't finish adding this phone", waiting: true, symbol: "exclamationmark.shield",
                lead: "This phone was approved, but your account's signing key isn't the one this phone "
                    + "recorded when it last joined. If you know the account's key was changed, forget the "
                    + "recorded key to finish. Otherwise withdraw the request.",
                deviceName: view.deviceName, code: code, codeNote: nil, deadline: nil, progress: nil,
                notice: noticeLine,
                actions: [Action(button: .forgetAccountKey, title: "Forget the recorded account key"), withdraw])
        case .missingPushKey:
            return Self(
                title: "Can't finish adding this phone", waiting: true, symbol: "exclamationmark.shield",
                lead: "Your account approved this phone.", deviceName: view.deviceName,
                code: code, codeNote: nil, deadline: nil, progress: nil, notice: noticeLine, actions: [withdraw])
        case let .ended(ending):
            let (title, lead): (String, String)
            switch ending {
            case .withdrawn:
                (title, lead) = ("Request withdrawn",
                                 "This phone won't join your account. Sign in again to send a new request.")
            case .cancelled:
                (title, lead) = ("Request cancelled",
                                 "The request to add this phone was cancelled. Sign in again to send a new one.")
            case .unavailable:
                (title, lead) = ("Request no longer available",
                                 "Your account no longer has this phone's request. Sign in again to send a new one.")
            }
            return Self(
                title: title, waiting: false, symbol: "xmark.circle", lead: lead, deviceName: nil,
                code: nil, codeNote: nil, deadline: nil, progress: nil, notice: nil,
                actions: [Action(button: .signInAgain, title: "Sign in again")])
        case .completed:
            return added
        }
    }

    static let added = Self(
        title: "Added to your account", waiting: false, symbol: "checkmark.circle",
        lead: "This phone is now one of your account's devices.", deviceName: nil, code: nil,
        codeNote: nil, deadline: nil, progress: nil, notice: nil, actions: [])

    /// When the account adds the phone by itself if nobody decides first.
    /// While the account holds the request, the time is only the earliest.
    static func deadlineLine(_ view: DeviceApprovalEnrollmentView, clock: DeviceApprovalClock) -> String {
        let deadline = deviceApprovalDate(view.activateAfterMS)
        if view.automaticHold != nil {
            return "If nobody approves or cancels it, this phone joins by itself "
                + "\(clock.moment(deadline)) at the earliest."
        }
        if deadline <= clock.now {
            return "This phone joins by itself soon unless someone cancels the request."
        }
        return "If nobody approves or cancels it, this phone joins by itself \(clock.moment(deadline))."
    }

    private static func noticeText(
        _ notice: JoiningApprovalModel.Notice, nextPollAt: Date, clock: DeviceApprovalClock,
        accountRecovery: EnrollmentFailureNotice.AccountRecovery
    ) -> String {
        let again = nextPollAt > clock.now ? "Trying again \(clock.moment(nextPollAt))." : "Trying again now."
        switch notice {
        case .checkFailed: return "Couldn't check with your account. \(again)"
        case .appTooOld: return AppTooOld.sentence
        case .accountChanging: return "Your account is changing its settings. \(again)"
        case .withdrawFailed: return withdrawFailure
        case .missingPushKey:
            return "This phone no longer has the notification key for this request. Withdraw the request to sign in again."
        case let .couldNotFinish(failure): return failure.sentence(accountRecovery: accountRecovery)
        }
    }
}

/// Polls only while the waiting screen is visible and its scene is active.
final class JoiningApprovalScreen: UIViewController {
    private struct Content: Equatable {
        let presentation: JoiningApprovalPresentation
        let working: Bool
        let width: CGFloat
        let category: UIContentSizeCategory
    }

    private let login: LoginModel?
    private let accountRecovery: EnrollmentFailureNotice.AccountRecovery
    private let clock: AttentionClock
    private let sample: (() -> JoiningApprovalPresentation)?
    private let scroll = UIScrollView()
    private var sceneActive = false
    private var visible = false
    private var polling = false
    private var pollTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var now: Date
    private var content: Content?
    private(set) var viewsReconfigured = 0

    init(login: LoginModel, accountRecovery: EnrollmentFailureNotice.AccountRecovery, clock: AttentionClock = .live) {
        self.login = login
        self.accountRecovery = accountRecovery
        self.clock = clock
        now = clock.now()
        sample = nil
        super.init(nibName: nil, bundle: nil)
    }

    #if DEBUG
    convenience init(presentation: JoiningApprovalPresentation) {
        self.init(presentation: { presentation })
    }

    init(presentation: @escaping () -> JoiningApprovalPresentation) {
        login = nil
        accountRecovery = .gear
        clock = .live
        now = clock.now()
        sample = presentation
        super.init(nibName: nil, bundle: nil)
    }
    #endif

    required init?(coder: NSCoder) { nil }

    deinit {
        pollTask?.cancel()
        ticker?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        view.addSubview(scroll)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.view.setNeedsLayout()
        }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        now = clock.now()
        refresh()
        updatePolling()
        guard ticker == nil else { return }
        let sleep = clock.sleep
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(30)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                updateClock()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        ticker?.cancel()
        ticker = nil
        updatePolling()
    }

    func setSceneActive(_ active: Bool) {
        sceneActive = active
        updatePolling()
    }

    private func observe() {
        withObservationTracking {
            refresh()
            updatePolling()
        } onChange: { [weak self] in Task { @MainActor in self?.observe() } }
    }

    private func updatePolling() {
        guard let login else { return }
        let shouldPoll: Bool = switch login.step {
        case .accountPreparing: true
        case .waitingForApproval: login.joining?.polls == true
        default: false
        }
        let requested = shouldPoll && visible && sceneActive
        guard requested != polling else { return }
        polling = requested
        pollTask?.cancel()
        pollTask = requested ? Task { await login.runApprovalWait() } : nil
    }

    func updateClock() {
        now = clock.now()
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        scroll.setFrameKeepingBounce(CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: max(0, view.bounds.maxY - safe.minY)))
        scroll.contentInset.bottom = view.safeAreaInsets.bottom
        refresh()
    }

    func refresh() {
        let presentation = presentation(now: now)
        let working = login?.joining?.isWithdrawing == true
        guard isViewLoaded, scroll.bounds.width > 40 else { return }
        let state = Content(presentation: presentation, working: working, width: scroll.bounds.width,
                            category: traitCollection.preferredContentSizeCategory)
        guard state != content else { return }
        content = state
        viewsReconfigured += 1
        let drawing = JoiningApprovalContent(presentation: presentation, isWorking: working,
            tap: { [weak self] in self?.tap($0) })
        let box = drawing.box(width: state.width, category: state.category)
        scroll.subviews.forEach { $0.removeFromSuperview() }
        let page = box.make()
        scroll.addSubview(page)
        page.frame = CGRect(origin: .zero, size: box.size)
        scroll.contentSize = box.size
        scroll.accessibilityElements = [page]
    }

    static let forgetKeyPrompt = PaperConfirmationContent.Prompt(
        title: "Forget the recorded account key?",
        message: "Do this only if you know your account's signing key was changed. "
            + "This phone then trusts the key the account sends next.",
        confirmTitle: "Forget the key", cancelTitle: "Keep it", multilineTextSpacing: 2)

    static func forgetKeyConfirmation(confirm: @escaping () -> Void) -> PaperConfirmationController {
        PaperConfirmationController(forgetKeyPrompt, onConfirm: confirm)
    }

    private func presentation(now: Date) -> JoiningApprovalPresentation {
        if let sample { return sample() }
        let clock = DeviceApprovalClock(now: now)
        if let login {
            switch login.step {
            case .waitingForApproval:
                let waiting = login.joining.map { joining in
                    JoiningApprovalPresentation.make(
                        phase: joining.phase, notice: joining.notice, view: joining.view,
                        code: joining.comparisonCode, nextPollAt: joining.nextPollAt, clock: clock,
                        accountRecovery: accountRecovery)
                }
                if login.approvalWaitIsGated {
                    return .gated(locked: login.approvalWaitIsLocked, previous: waiting,
                                  withdrawFailed: login.joining?.notice == .withdrawFailed)
                }
                if let waiting { return waiting }
            case .done:
                return .added
            default:
                break
            }
        }
        return .preparing(retryAt: login?.preparingRetryAt, clock: clock)
    }

    private func tap(_ button: JoiningApprovalPresentation.Button) {
        guard let login else { return }
        switch button {
        case .withdraw:
            guard let joining = login.joining else { return }
            Task { await joining.withdraw() }
        case .forgetAccountKey:
            guard presentedViewController == nil else { return }
            guard let joining = login.joining else { return }
            Self.forgetKeyConfirmation {
                if login.joining === joining { joining.forgetRecordedAccountKey() }
            }.present(from: self)
        case .signInAgain, .stop: login.leaveApprovalWait()
        }
    }
}

@MainActor
struct JoiningApprovalContent {
    let presentation: JoiningApprovalPresentation
    var isWorking = false
    var tap: (JoiningApprovalPresentation.Button) -> Void = { _ in }

    func box(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        typealias Draw = DeviceApprovalDrawing
        let inner = max(1, width - 40)
        let w = max(1, inner - 36)
        var rows: [MenuBox] = []
        if !presentation.lead.isEmpty { rows.append(Draw.text(presentation.lead, width: w)) }
        if let name = presentation.deviceName {
            rows.append(Draw.named("\u{201C}\(name)\u{201D}", prefix: "This phone is listed as ", width: w))
        }
        if let code = presentation.code {
            var items = [MenuBox.section("CODE", width: w), Draw.highlightedCode(code, width: w, inset: 16, vertical: 14, radius: 16)]
            if let note = presentation.codeNote { items.append(Draw.text(note, Draw.meta, PaperPalette.inkSoft, width: w)) }
            rows.append(.column(items, gap: 6, width: w))
        }
        if let deadline = presentation.deadline { rows.append(Draw.marked(deadline, symbol: "clock", color: PaperPalette.amber, width: w)) }
        if let progress = presentation.progress { rows.append(Draw.progress(progress, width: w, gap: 10, category: category)) }
        if let notice = presentation.notice {
            rows.append(Draw.marked(notice, symbol: "exclamationmark.triangle", color: PaperPalette.brick, width: w))
        }
        var outer = [Draw.text(presentation.title, Draw.title, width: inner, header: true),
                     Draw.frame(rows, waiting: presentation.waiting, symbol: presentation.symbol, width: inner)]
        if !presentation.actions.isEmpty {
            let actions = presentation.actions.map { action in
                Draw.button(action.title, width: inner, destructive: action.isDestructive, fullWidth: true, enabled: !isWorking) {
                    tap(action.button)
                }
            }
            outer.append(Draw.working(.column(actions, gap: 10, width: inner), isWorking))
        }
        return MenuBox.column(outer, gap: 18, width: inner).inset(x: 20, top: 24, bottom: 16, width: width)
    }
}
