import Observation
import UIKit

/// A separate navigation stack keeps Source, Compare and Details inside the review sheet.
final class CatalogReviewSheet: UINavigationController, UINavigationControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private let model: CatalogReviewDecisionModel
    private let reviewPage: CatalogReviewPage
    private let reviewDetents: [UISheetPresentationController.Detent]
    private var detached = false

    init(model: CatalogReviewDecisionModel, names: @escaping () -> CatalogUseNames,
         logoHashes: [CatalogPackageID: CatalogLogoHash] = [:], creature: @escaping (String) -> UIImage? = { _ in nil },
         directory: AgentCreatureDirectory = .shared,
         ownerCheck: @escaping () -> DeviceOwnerCheck = DeviceOwnerCheck.current,
         keySaveDependencies: CatalogKeySave.Dependencies = .init()) {
        self.model = model
        let page = CatalogReviewPage(model: model, names: names, logoHashes: logoHashes, creature: creature,
                                     directory: directory, ownerCheck: ownerCheck, keySaveDependencies: keySaveDependencies)
        reviewPage = page
        reviewDetents = page.sheetPresentationController?.detents ?? [.large()]
        super.init(nibName: nil, bundle: nil)
        delegate = self
        setNavigationBarHidden(true, animated: false)
        setViewControllers([page], animated: false)
        PaperSheetStyle.apply(to: self, detents: reviewDetents)
        sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed with a review model") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        presentationController?.delegate = self
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { detach() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { detach() }

    func closeReview() {
        detach()
        dismiss(animated: true)
    }

    private func detach() {
        guard !detached else { return }
        detached = true
        model.close()
    }

    func show(_ child: CatalogReviewChildPage) {
        guard topViewController === reviewPage, transitionCoordinator == nil else { return }
        sheetPresentationController?.detents = [.large()]
        pushViewController(child, animated: true)
        child.load()
    }

    func showKey(_ makePage: () -> CatalogKeyPage?) {
        guard topViewController === reviewPage, transitionCoordinator == nil, let child = makePage() else { return }
        reviewPage.beginKeyVisit()
        sheetPresentationController?.detents = [.large()]
        pushViewController(child, animated: true)
    }

    func back(from child: UIViewController, animated: Bool) {
        guard topViewController === child else { return }
        (child as? CatalogReviewChildPage)?.hide()
        (child as? CatalogKeyPage)?.hide()
        if let transitionCoordinator, transitionCoordinator.animate(alongsideTransition: nil, completion: { [weak self, weak child] _ in
            Task { @MainActor in
                if let child { self?.back(from: child, animated: false) }
            }
        }) {
            return
        }
        popToViewController(reviewPage, animated: animated)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if viewController === reviewPage { sheetPresentationController?.detents = reviewDetents }
        if viewController === reviewPage { reviewPage.endKeyVisit() }
        if animated { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    func refreshReviewDetent() { sheetPresentationController?.invalidateDetents() }
}

final class CatalogReviewPage: HiringSheet, UIScrollViewDelegate {
    private let model: CatalogReviewDecisionModel
    private let names: () -> CatalogUseNames
    private let logoHashes: [CatalogPackageID: CatalogLogoHash]
    private let creature: (String) -> UIImage?
    /// The Fonsos that this phone knows. Any other name in what the ticks allow has its id beside it.
    private let directory: AgentCreatureDirectory
    private let ownerCheck: () -> DeviceOwnerCheck
    private let keySaveDependencies: CatalogKeySave.Dependencies
    private var observing = false
    /// Whether the page is on the screen. Before that, no press on it counts.
    private(set) var appeared = false
    private var expiry: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var checkingDisplay: UUID?
    private var signIns: CatalogSignIns?
    private var renderedReviewID: String?
    private var tabs: (kind: CatalogReviewContent.FirstTab, view: PaperTabs)?
    private var tabOffsets: [CGFloat] = [0, 0]
    private var tabReturnOffset: CGFloat?
    private var revealUsage = false
    private var layingOut = false
    override var showsAlternateContent: Bool { showsDetails }
    private var showsDetails = false
    /// The review whose long list of Fonsos the person asked to see whole.
    private var allUsersOf: String?
    private var revealStart = false
    private var keyVisit: (displayed: UUID, offset: CGFloat?, signIns: CatalogSignIns?)?
    private var keyReturnOffset: CGFloat?
    private var installControlGeneration = UUID()
    /// What the drawn page would sign, with all of its sentences on it.
    private var drawnToSign: ReviewToSign?
    /// Whether the end of those sentences has been in sight. They end the page and the button is pinned below it, so on a long page
    /// a person could press without having seen them. Nil until a layout has shown how much of the page fits.
    private var sightOfEnd: (shown: ReviewToSign, seen: Bool)?

    init(model: CatalogReviewDecisionModel, names: @escaping () -> CatalogUseNames,
         logoHashes: [CatalogPackageID: CatalogLogoHash], creature: @escaping (String) -> UIImage?, directory: AgentCreatureDirectory,
         ownerCheck: @escaping () -> DeviceOwnerCheck, keySaveDependencies: CatalogKeySave.Dependencies) {
        self.model = model
        self.names = names
        self.logoHashes = logoHashes
        self.creature = creature
        self.directory = directory
        self.ownerCheck = ownerCheck
        self.keySaveDependencies = keySaveDependencies
        super.init(title: Self.heading(for: model.displayedChange))
    }

    private static func heading(for change: CatalogReviewRequest.Change?) -> String {
        switch change {
        case .add: String(localized: .Catalog.pkgTitleInstall)
        case .update: String(localized: .Catalog.pkgTitleUpdate)
        case .approveHere: String(localized: .Catalog.pkgTitleApproval)
        case nil: String(localized: .Catalog.pkgTitleUnknown)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed with a review model") }

    isolated deinit {
        expiry?.cancel()
        signInTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        (bodyView.superview as? UIScrollView)?.delegate = self
        for notification in [UIScene.didActivateNotification, UIApplication.significantTimeChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: notification, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)),
                                               name: UIScene.willDeactivateNotification, object: nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: CatalogReviewPage, _) in
            page.sheet?.refreshReviewDetent()
        }
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        appeared = false
        stopSignInChecks()
    }

    @objc private func deactivate(_ notification: Notification) {
        if notification.object as? UIScene === viewIfLoaded?.window?.windowScene { stopSignInChecks() }
    }

    private func stopSignInChecks() {
        signInTask?.cancel()
        signInTask = nil
        checkingDisplay = nil
        signIns = nil
    }

    private func checkSignIns(_ state: CatalogReviewDecisionModel.State) {
        guard appeared, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              case .ready(let ready) = state, !ready.review.connections.isEmpty else {
            stopSignInChecks()
            return
        }
        let displayed = model.displayID
        guard checkingDisplay != displayed else { return }
        stopSignInChecks()
        checkingDisplay = displayed
        // A browser sign-in may finish on the computer while the sheet stays open.
        signInTask = Task { [weak self, model] in
            while !Task.isCancelled {
                guard let answer = await model.signIns(displayed: displayed), !Task.isCancelled,
                      self?.checkingDisplay == displayed else { return }
                self?.keyVisit?.signIns = nil
                if self?.signIns != answer {
                    self?.signIns = answer
                    self?.redraw()
                    self?.sheet?.refreshReviewDetent()
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    override func viewDidLayoutSubviews() {
        layingOut = true
        super.viewDidLayoutSubviews()
        if revealStart, let scroll = bodyView.superview as? UIScrollView {
            revealStart = false
            keyReturnOffset = nil
            tabReturnOffset = nil
            scroll.setContentOffset(.zero, animated: false)
        } else if let y = tabReturnOffset ?? keyReturnOffset, let scroll = bodyView.superview as? UIScrollView {
            keyReturnOffset = nil
            tabReturnOffset = nil
            scroll.setContentOffset(CGPoint(x: 0, y: min(y, max(0, scroll.contentSize.height - scroll.bounds.height))), animated: false)
        }
        if revealUsage, let scroll = bodyView.superview as? UIScrollView,
           let usage = bodyView.viewWithTag(CatalogReviewContent.usageCardTag) {
            revealUsage = false
            let top = usage.convert(usage.bounds, to: scroll).minY
            scroll.setContentOffset(CGPoint(x: 0, y: min(top, max(0, scroll.contentSize.height - scroll.bounds.height))), animated: false)
        }
        layingOut = false
        lookForEnd()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { lookForEnd() }

    private func hasSeenEnd(of shown: ReviewToSign?) -> Bool {
        guard let shown, let sightOfEnd else { return false }
        return sightOfEnd.seen && sightOfEnd.shown == shown
    }

    /// Notes when the end of what the ticks allow comes in sight. Once seen it stays seen, until the page would sign something else.
    private func lookForEnd() {
        guard !showsDetails, !layingOut, !revealStart, tabReturnOffset == nil,
              let drawnToSign, drawnToSign == model.toSign, let scroll = bodyView.superview as? UIScrollView, scroll.bounds.height > 0,
              !hasSeenEnd(of: drawnToSign) else { return }
        let end = bodyView.frame.maxY
        let seen = end >= scroll.bounds.minY && end <= scroll.bounds.maxY + 1
        guard seen || sightOfEnd?.shown != drawnToSign else { return }
        sightOfEnd = (drawnToSign, seen)
        redraw()
    }

    func beginKeyVisit() {
        keyVisit = (model.displayID, (bodyView.superview as? UIScrollView)?.contentOffset.y, signIns)
        stopSignInChecks()
        installControlGeneration = UUID()
    }

    func endKeyVisit() {
        guard let visit = keyVisit else { return }
        if visit.displayed == model.displayID { keyReturnOffset = visit.offset }
        keyVisit?.offset = nil
        viewIfLoaded?.setNeedsLayout()
    }

    private var sheet: CatalogReviewSheet? { navigationController as? CatalogReviewSheet }

    private func selectTab(_ index: Int) {
        guard let tabs, index != (showsDetails ? 1 : 0), let scroll = bodyView.superview as? UIScrollView else { return }
        tabOffsets[showsDetails ? 1 : 0] = tabReturnOffset ?? scroll.contentOffset.y
        showsDetails = index == 1
        tabReturnOffset = tabOffsets[index]
        _ = tabs.view.configure(selected: index, font: PaperText.font(.subheadline, category: traitCollection.preferredContentSizeCategory),
                                width: tabs.view.bounds.width)
        // The tab itself stays mounted, so VoiceOver keeps its focus there.
        view.setNeedsLayout()
    }

    @objc private func refresh() {
        if !observing {
            observing = true
            withObservationTracking {
                _ = model.state
                _ = model.canApprove
                _ = model.signingBlocker
                _ = (model.signing.review, model.signing.isVerifying, model.signing.problem)
                let displayed = model.displayID
                _ = names()
                _ = model.keyOutcomeBindings(displayed: displayed)
                if let signIns = currentSignIns(displayed: displayed) {
                    _ = model.keyBindings(displayed: displayed, signIns: signIns)
                }
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.observing = false
                    self?.refresh()
                }
            }
        }

        let state = model.state
        checkSignIns(state)
        // The review clock continues while a key result covers the page.
        // Retire its controls too, without discarding the store's receipt.
        if case .failed(.invalid(.expired), _) = state, model.keyOutcome != nil || model.keySave != nil {
            model.closeKeySave()
        }
        // Building or beginning to present a sheet does not mean the person saw it.
        if case .outcome = state, appeared, viewIfLoaded?.window?.isKeyWindow == true,
           let sheet, sheet.visibleViewController === self, sheet.presentedViewController == nil,
           sheet.presentingViewController != nil, !sheet.isBeingDismissed {
            model.showNotice()
        }
        switch state {
        case .ready(let ready) where renderedReviewID != ready.review.identity.id:
            revealStart = true
            renderedReviewID = ready.review.identity.id
            showsDetails = false
            tabOffsets = [0, 0]
            revealUsage = false
        case .failed, .outcome:
            revealStart = true
        default: break
        }
        if let sheet, let child = sheet.topViewController as? CatalogReviewChildPage,
           child.displayID != model.displayID || !isReady(state) {
            sheet.back(from: child, animated: false)
        }
        if case .closed = state, let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed {
            sheet.closeReview()
            return
        }
        expiry?.cancel()
        expiry = nil
        let tooLateToSign = model.millisecondsUntilTooLateToSign
        if let milliseconds = model.millisecondsUntilExpiry {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(max(1, min(milliseconds, tooLateToSign ?? .max, 60_000))))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
        // Another window can start an update while this one shows installation.
        redraw(heading: Self.heading(for: model.displayedChange))
        sheet?.refreshReviewDetent()
    }

    private func isReady(_ state: CatalogReviewDecisionModel.State) -> Bool {
        if case .ready = state { return true }
        return false
    }

    private func currentSignIns(displayed: UUID) -> CatalogSignIns? {
        if checkingDisplay == displayed, let signIns { return signIns }
        return keyVisit?.displayed == displayed ? keyVisit?.signIns : nil
    }

    private func keyActions(displayed: UUID, signIns: CatalogSignIns?) -> [String: CatalogReviewContent.KeyAction] {
        var actions: [String: CatalogReviewContent.KeyAction] = [:]
        for binding in model.keyOutcomeBindings(displayed: displayed) { actions[binding.group.provider] = .outcome(binding) }
        if let signIns {
            for binding in model.keyBindings(displayed: displayed, signIns: signIns) {
                actions[binding.group.provider] = .add(binding)
            }
        }
        return actions
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let boxes = boxesWithPinnedParts(layout)
        return (showsDetails ? boxes.pinned?.alternate ?? boxes.content : boxes.content, boxes.footer)
    }

    override func boxesWithPinnedParts(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox, pinned: PinnedParts?) {
        let displayed = model.displayID
        let state = model.state
        let content = CatalogReviewContent(layout: layout, names: names(), logoHashes: logoHashes, creature: creature)
        let close: () -> Void = { [weak self] in
            self?.perform(displayed: displayed, state: state) { self?.sheet?.closeReview() }
        }
        let checkAgain: () -> Void = { [weak self] in
            self?.perform(displayed: displayed, state: state) { self?.model.checkAgain() }
        }
        var rows: [MenuBox] = []
        var details: [MenuBox] = []
        var firstTab: CatalogReviewContent.FirstTab?
        var actions: [MenuBox] = []
        var computer = model.displayedComputerKey
        var recoveryComputer: String?
        drawnToSign = nil
        switch state {
        case .closed: break
        case .checking:
            let spinner = MenuBox.spinner(category: layout.category)
            let status = String(localized: .Catalog.pkgStateChecking)
            rows = [unresolvedSubject(content), .line([spinner, layout.words(status, width: layout.width - spinner.size.width - 10)],
                                                      gap: 10).combined(status, traits: [.staticText, .updatesFrequently])]
            actions = [content.capsule(String(localized: .Catalog.pkgCancel), perform: close)]
        case .ready(let ready):
            computer = ready.offer.binding.computerKey
            if ready.review.origin == .direct { firstTab = .init(ready.review.change) }
            let targetName = content.names.computerName(ready.offer.binding.computerKey)
            let signIns = currentSignIns(displayed: displayed)
            let sharedNames = CatalogReviewContent.providersSharingNames(in: ready.review, signIns: signIns)
            let pages = content.pages(ready.review, firstTab: firstTab, previous: ready.previous, selections: model.selections, flowAccess: model.flowAccess,
                                allowFlowAccess: ready.review.flowsGainingAccess == nil ? nil : { [weak self] flow, allowed in
                                    self?.perform(displayed: displayed, state: state) {
                                        self?.model.setFlowAccess(allowed, of: flow, displayed: displayed)
                                        self?.refresh()
                                    }
                                }, approvalComputer: targetName,
                                signIns: signIns, canReadSource: ready.offer.canReadSource, canCompare: ready.offer.canCompare,
                                keyActions: keyActions(displayed: displayed, signIns: signIns), openKey: { [weak self] action in
                self?.openKey(action, displayed: displayed, state: state, sharedProviderNames: sharedNames)
            }, showAllUsers: allUsersOf == ready.review.identity.id ? nil : { [weak self] in
                self?.allUsersOf = ready.review.identity.id
                self?.refresh()
            }, showUsage: { [weak self] in
                guard let self else { return }
                perform(displayed: displayed, state: state) {
                    allUsersOf = ready.review.identity.id
                    selectTab(1)
                    revealUsage = true
                    refresh()
                }
            }) { [weak self] route in
                self?.open(route, ready: ready, displayed: displayed, state: state)
            } choose: { [weak self, votes = model.selections] key, option in
                self?.perform(displayed: displayed, state: state) {
                    var selections = votes
                    var chosen = selections[key] ?? []
                    if let index = chosen.firstIndex(of: option) { chosen.remove(at: index) }
                    else { chosen.append(option) }
                    selections[key] = chosen.isEmpty ? nil : chosen
                    self?.model.setSelections(selections, displayed: displayed)
                    self?.refresh()
                }
            }
            rows = firstTab == nil ? pages.single : pages.first
            details = pages.details
            let check = ownerCheck()
            let verb: CatalogReviewTicksWords.Verb = switch ready.offer.target.change {
            case .add: .install
            case .update: .update
            case .approveHere: .approve(computer: targetName)
            }
            let generation = installControlGeneration
            var below: [MenuBox] = []
            if model.permissionsToSign == 0 {
                actions = [content.capsule(VerificationWords.after(verb.title), symbol: check.symbol, primary: true, enabled: model.canApprove) { [weak self] in
                    guard let self, installControlGeneration == generation else { return }
                    perform(displayed: displayed, state: state) {
                        model.approve(displayed: displayed)
                        refresh()
                    }
                }]
            } else {
                // What is drawn with this button is what the person says yes to.
                let shown = model.toSign
                if let shown, model.signing.review.showsAll(of: shown.picked) { drawnToSign = shown }
                let seen = hasSeenEnd(of: shown)
                if !seen, let sightOfEnd, sightOfEnd.shown == drawnToSign {
                    actions.append(layout.note(CatalogReviewTicksWords.scrollToEnd))
                }
                let isVerifying = model.signing.isVerifying
                actions.append(content.capsule(isVerifying ? VerificationWords.waiting : CatalogReviewTicksWords.button(verb, check: check),
                                               symbol: isVerifying ? nil : check.symbol, primary: true, enabled: model.canApprove && seen) { [weak self] in
                    guard let self, let shown, hasSeenEnd(of: shown), installControlGeneration == generation else { return }
                    model.approve(signing: shown, reason: verb.title) { [weak self] in
                        self?.isInFront == true && self?.installControlGeneration == generation
                    }
                })
                below = content.belowSigning(problem: model.signing.problem, blocker: model.signingBlocker, computer: targetName,
                                             asksOnceMore: ready.review.asksOnceMore) { [weak self] in
                    Task { await self?.model.registerKey() }
                }
            }
            // The button is pale until then, and the ticks can be far up the page.
            if ready.review.flowsGainingAccess != nil, !ready.review.allowsFlowAccess(ticked: model.flowAccess) {
                actions.insert(layout.note(CatalogReviewTicksWords.accessFirst), at: 0)
            }
            if let allowed = whatYouAllow(content) { rows.append(allowed) }
            // These explanations would leave no room for the review at the largest sizes if pinned with the actions.
            if layout.category.isAccessibilityCategory { rows += below } else { actions += below }
            rows += pages.firstEnd
            actions.append(content.capsule(String(localized: .Catalog.pkgCancel), perform: close))
        case .failed(let failure, let recovery):
            let name = content.names.reviewRecoveryComputerName(computer)
            recoveryComputer = name ?? HiringWords.unnamedComputer
            rows = [unresolvedSubject(content), content.warning(failure.explanation(on: name),
                                                               details: model.incompleteDetails(for: failure, computer: name))]
            if case .refused(let refusal) = failure, !refusal.oversizedPackages.isEmpty {
                rows.append(content.section(String(localized: .Catalog.pkgPackagesTooLarge), refusal.oversizedPackages.map { layout.words($0, width: layout.inside) }))
            }
            if failure.needsAppUpdate {
                actions = [content.capsule(AppTooOldBar.updateTitle, primary: true) { [weak self] in
                    self?.perform(displayed: displayed, state: state) { Task { await AppUpdateLink.open() } }
                }, content.capsule(String(localized: .Catalog.pkgClose), perform: close)]
            } else {
                actions = content.recovery(recovery, checkAgain: checkAgain, close: close)
            }
            if case .incomplete(let review) = failure {
                let verb: String? = switch review.change {
                case .add: String(localized: .Catalog.pkgYesBaseInstall)
                case .update, .updateGitHub: String(localized: .Catalog.pkgYesBaseUpdate)
                case .approveHere: nil
                }
                if let verb { actions.insert(content.capsule(verb, primary: true, enabled: false) {}, at: 0) }
            }
        case .pending(.applying(let key)):
            computer = key
            rows = [layout.words(model.displayedChange?.savingTitle ?? String(localized: .Catalog.pkgSavingSelection), width: layout.width)]
            if let ready = model.applyingReview {
                rows += content.rows(ready.review, previous: ready.previous, selections: model.selections,
                                     approvalComputer: content.names.computerName(key))
                if let allowed = whatYouAllow(content) { rows.append(allowed) }
            } else { rows.append(unresolvedSubject(content)) }
            actions = [content.capsule(String(localized: .Catalog.pkgClose), perform: close)]
        case .pending(.ambiguous(let key, _, let canCheck, let checking, let readFailed)):
            computer = key
            let message = if checking { String(localized: .Catalog.pkgCheckingStatus) } else if readFailed { String(localized: .Catalog.pkgStatusUnchecked) }
                else if canCheck { String(localized: .Catalog.pkgReplyMissing) }
                else { CatalogReviewTicksWords.unknownWhileAway(content.names.computerName(key)) }
            rows = [unresolvedSubject(content), content.warning(message)]
            actions = [content.capsule(String(localized: .Catalog.pkgCheckStatus), primary: true, enabled: canCheck && !checking) { [weak self] in
                self?.perform(displayed: displayed, state: state) { self?.model.checkStatus() }
            }, content.capsule(String(localized: .Catalog.pkgClose), perform: close)]
        case .outcome(let notice):
            computer = notice.computerKey
            rows = [unresolvedSubject(content)]
            switch notice.outcome {
            case .applied:
                let message = switch (notice.origin, model.displayedChange) {
                case (.reviewOnly, _), (_, nil): String(localized: .Catalog.pkgDoneApplied)
                case (.ownKey, .add): String(localized: .Catalog.pkgDoneInstall)
                case (.ownKey, .update): String(localized: .Catalog.pkgDoneUpdate)
                case (.ownKey, .approveHere): String(localized: .Catalog.pkgDoneApproval)
                }
                rows.append(layout.words(message, width: layout.width))
                actions = [content.capsule(String(localized: .Catalog.pkgClose), perform: close)]
            case .refused:
                rows.append(content.warning(notice.origin == .reviewOnly ? String(localized: .Catalog.pkgRefusedReview) : String(localized: .Catalog.pkgRefusedRequest)))
                actions = [content.capsule(String(localized: .Catalog.pkgCheckAgain), primary: true, perform: checkAgain), content.capsule(String(localized: .Catalog.pkgClose), perform: close)]
            }
        }
        if let computer { rows.insert(layout.note(recoveryComputer ?? content.names.computerName(computer)), at: 0) }
        let body = MenuBox.column(rows, gap: 12, width: layout.width)
        let footer = MenuBox.column(actions, gap: 8, width: layout.width)
        guard let firstTab else {
            tabs = nil
            showsDetails = false
            return (body, footer, nil)
        }
        let tabBar: PaperTabs
        if let tabs, tabs.kind == firstTab {
            tabBar = tabs.view
        } else {
            tabBar = PaperTabs([firstTab.title, String(localized: .Catalog.pkgDetails)]) { [weak self] in self?.selectTab($0) }
            tabs = (firstTab, tabBar)
        }
        let font = PaperText.font(.subheadline, category: layout.category)
        let height = tabBar.configure(selected: showsDetails ? 1 : 0, font: font, width: layout.width)
        let header = layout.box(tabBar, width: layout.width, height: height)
        return (body, footer, PinnedParts(header: header, alternate: .column(details, gap: 12, width: layout.width)))
    }

    private func whatYouAllow(_ content: CatalogReviewContent) -> MenuBox? {
        content.whatYouAllow(model.signing.review, directory: directory) { [weak self] in
            self?.model.readTicks()
        } open: { [weak self] grants in
            self?.model.signing.open(grants)
        }
    }

    /// Whether the person sees this page and nothing over it.
    private var isInFront: Bool {
        guard appeared, let sheet, sheet.topViewController === self, sheet.transitionCoordinator == nil, sheet.presentedViewController == nil,
              !sheet.isBeingDismissed else { return false }
        return viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
    }

    private func unresolvedSubject(_ content: CatalogReviewContent) -> MenuBox {
        let link = model.displayedLink
        let layout = content.layout
        return content.leading(link.package.symbol, width: layout.width, logoHash: logoHashes[link.package]) { width in
            var rows = [layout.words(link.title, width: width, style: .headline)]
            if let version = model.displayedChange?.binding.version { rows.append(layout.note(String(localized: .Catalog.catVersionLabel(version: version)), width: width)) }
            if link.package.name != link.title { rows.append(content.code(link.package.name, width: width)) }
            return .column(rows, gap: 4, width: width)
        }
    }

    private func perform(displayed: UUID, state: CatalogReviewDecisionModel.State, action: () -> Void) {
        guard sheet?.topViewController === self, displayed == model.displayID, state == model.state else { return }
        action()
    }

    private func open(_ route: CatalogReviewContent.Child, ready: CatalogReviewDecisionModel.Ready,
                      displayed: UUID, state: CatalogReviewDecisionModel.State) {
        perform(displayed: displayed, state: state) {
            let binding: CatalogReviewChildBinding?
            switch route {
            case .details, .skill: binding = nil
            case .source:
                guard let source = model.childBinding(displayed: displayed, pageID: UUID(), forSource: true) else { return }
                binding = source
            case .compare:
                guard let compare = model.childBinding(displayed: displayed, pageID: UUID(), forSource: false) else { return }
                binding = compare
            }
            let page = CatalogReviewChildPage(route: route, review: ready.review, binding: binding, displayed: displayed,
                                              names: names, creature: creature, canUse: { [weak self] in
                guard let self else { return false }
                return displayed == model.displayID && isReady(model.state)
            })
            sheet?.show(page)
        }
    }

    private func openKey(_ action: CatalogReviewContent.KeyAction, displayed: UUID,
                         state: CatalogReviewDecisionModel.State, sharedProviderNames: Set<String>) {
        perform(displayed: displayed, state: state) {
            sheet?.showKey { [self] in
                let close: () -> Void = { [weak model] in model?.closeKeySave() }
                let background: () -> Void = { [weak model] in model?.backgroundKeySave() }
                switch action {
                case .add(let binding):
                    // A changed form makes the description kept for this visit
                    // out of date, so Back must not draw Add key from it.
                    guard let save = model.openKeySave(binding, dependencies: keySaveDependencies, formChanged: { [weak self] in
                        self?.keyVisit?.signIns = nil
                    }) else { return nil }
                    return CatalogKeyPage(save: save, ownerCheck: ownerCheck, close: close, background: background,
                                          showsProviderID: sharedProviderNames.contains(binding.group.provider))
                case .outcome(let binding):
                    guard let outcome = model.openKeyOutcome(binding) else { return nil }
                    return CatalogKeyPage(outcome: outcome, close: close, background: background,
                                          showsProviderID: sharedProviderNames.contains(binding.group.provider))
                }
            }
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        guard let sheet else { return false }
        sheet.closeReview()
        return true
    }
}
