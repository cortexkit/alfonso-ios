import SignedKit
import UIKit

/// Presents one permission, or several that are answered together. The caller owns registration,
/// authentication, and answering the request.
final class GrantReviewView: UIView, UIScrollViewDelegate {
    enum DisplayState: Equatable {
        case pending
        case retry(String)
        case declineOnly(String)
        case busy
        case disabled(String)
        // The delivery deadline has passed, but the outer request may still be open to Decline.
        case deadlinePassed(String)
        case outcome(String)
        case error(String)
    }

    private enum Presentation {
        case readable(PermissionCard, approve: () -> Void, decline: () -> Void)
        case unreadable(decline: () -> Void)

        /// Nil for a request the phone can't read.
        var card: PermissionCard? {
            if case let .readable(card, _, _) = self { return card }
            return nil
        }
    }

    private enum Choice { case approve, decline }
    private enum Status: Equatable { case progress(String), note(String) }

    let headingView = AskPageColumn()
    let permissionExpiryView = AskPageColumn()
    let deliveryDeadlineView = AskPageColumn()
    let statusView = AskPageColumn()
    let choicesView = AskPageColumn()

    let bodyScrollView = UIScrollView()
    /// The list fades into the paper where it goes under the pinned question
    /// and the pinned buttons, instead of being cut off there.
    let topFade = PaperScrollFade(edge: .top, color: ApprovalUI.Palette.paper)
    let bottomFade = PaperScrollFade(edge: .bottom, color: ApprovalUI.Palette.paper)
    private var pinned = false
    private let body = AskPageColumn()
    private let footer = AskPageColumn()
    private var detailsExpanded = false
    private var resetReadingPosition = true
    private let clock: () -> Int64
    private let ownerCheck: DeviceOwnerCheck
    private var presentation: Presentation?
    private var pairedDisplayNames: ComputerDisplayNames?
    private var reviewExpiresAtMs: Int64?
    private var state: DisplayState = .pending

    private var renderedChoices: [Choice]?
    private var controlsID = UUID()
    private var renderedCountdown: String?
    private var renderedStatus: Status?
    private var resultAtTop = false
    static let timeElapsed = String(localized: .Elicitations.answerTimePassed)

    init(clock: @escaping () -> Int64, ownerCheck: DeviceOwnerCheck = .current()) {
        self.clock = clock
        self.ownerCheck = ownerCheck
        super.init(frame: .zero)
        backgroundColor = ApprovalUI.Palette.paper
        bodyScrollView.contentInsetAdjustmentBehavior = .never
        bodyScrollView.accessibilityIdentifier = "grantReview.body"
        bodyScrollView.addSubview(body)
        bodyScrollView.delegate = self
        addSubview(bodyScrollView)
        addSubview(topFade)
        addSubview(bottomFade)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.renderPresentation(reset: false)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    /// One answer covers every permission of the card, so they are read as one list.
    func show(_ card: PermissionCard, reviewExpiresAtMs: Int64?, state: DisplayState,
              onApprove: @escaping () -> Void, onDecline: @escaping () -> Void) {
        // A newly resolved computer name replaces the buttons and their
        // callbacks, not the permission the person is reading.
        let sameReview = presentation?.card?.asksTheSame(as: card) ?? false
        presentation = .readable(card, approve: onApprove, decline: onDecline)
        self.reviewExpiresAtMs = reviewExpiresAtMs
        self.state = state
        renderPresentation(reset: !sameReview)
    }

    /// Declining an unreadable card is tied to the outer request, not to a previously displayed grant.
    func showUnreadable(reviewExpiresAtMs: Int64?, state: DisplayState, onDecline: @escaping () -> Void) {
        presentation = .unreadable(decline: onDecline)
        self.reviewExpiresAtMs = reviewExpiresAtMs
        self.state = state
        renderPresentation()
    }

    func setDisplayState(_ state: DisplayState) {
        if self.state != state {
            self.state = state
            renderedChoices = nil
        }
        refreshTime()
    }

    func setComputerDisplayNames(_ names: ComputerDisplayNames?) {
        guard pairedDisplayNames != names else { return }
        pairedDisplayNames = names
        guard let card = presentation?.card else { return }
        renderBody(card)
        setNeedsLayout()
    }

    /// Call before removing the presentation, even when the next review will use a different view.
    func invalidate() {
        presentation = nil
        reviewExpiresAtMs = nil
        renderPresentation()
    }

    /// Updates the countdown and choices without replacing the review content.
    func refreshTime() {
        renderTime(nowMs: clock())
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        let inset = ApprovalCardBody.sideInset
        let width = max(0, safe.width - 2 * inset)
        guard width > 0, safe.height > 0 else { return }
        let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
        let headingHeight = headingView.sizeThatFits(proposal).height
        let footerHeight = footer.sizeThatFits(proposal).height
        let bodyHeight = body.sizeThatFits(proposal).height
        let topGap: CGFloat = headingHeight > 0 ? 6 : 0
        let headingSpace = headingHeight + topGap
        let footerSpace = footerHeight > 0 ? footerHeight + 20 : 0
        let viewport = safe.height - headingSpace - footerSpace
        pinned = viewport >= safe.height / 2
        let bottomGap: CGFloat = bodyHeight > 0 ? 16 : 0

        // Keep the body at the same screen position even if a clock-driven
        // change to the heading or choices changes which parts can be pinned.
        let oldBodyTop = bodyScrollView.frame.minY + body.frame.minY
        let previousOffset = bodyScrollView.contentOffset.y
        let x = safe.minX + inset
        if pinned {
            move(headingView, into: self, frame: CGRect(x: x, y: safe.minY + topGap, width: width, height: headingHeight))
            move(footer, into: self, frame: CGRect(x: x, y: safe.maxY - footerHeight - 8, width: width, height: footerHeight))
            bodyScrollView.setFrameKeepingBounce(CGRect(x: safe.minX, y: safe.minY + headingSpace,
                                                        width: safe.width, height: viewport))
            body.frame = CGRect(x: inset, y: 0, width: width, height: bodyHeight)
            let fade = PaperScrollFade.height
            topFade.frame = CGRect(x: safe.minX, y: safe.minY + headingSpace, width: safe.width, height: fade)
            bottomFade.frame = CGRect(x: safe.minX, y: safe.minY + headingSpace + viewport - fade, width: safe.width, height: fade)
            bodyScrollView.accessibilityElements = [body]
            accessibilityElements = [headingView, bodyScrollView, footer]
        } else {
            bodyScrollView.setFrameKeepingBounce(safe)
            move(headingView, into: bodyScrollView, frame: CGRect(x: inset, y: topGap, width: width, height: headingHeight))
            body.frame = CGRect(x: inset, y: headingSpace, width: width, height: bodyHeight)
            move(footer, into: bodyScrollView,
                 frame: CGRect(x: inset, y: body.frame.maxY + bottomGap, width: width, height: footerHeight))
            bodyScrollView.accessibilityElements = [headingView, body, footer]
            accessibilityElements = [bodyScrollView]
        }
        let contentHeight = body.frame.maxY + bottomGap + (pinned || footerHeight == 0 ? 0 : footerHeight + 8)
        let contentSize = CGSize(width: safe.width, height: contentHeight)
        if bodyScrollView.contentSize != contentSize { bodyScrollView.contentSize = contentSize }
        // A countdown tick that didn't move the body must not clamp an
        // offset past either end while UIKit is springing back.
        let newBodyTop = bodyScrollView.frame.minY + body.frame.minY
        if resetReadingPosition || (newBodyTop != oldBodyTop && !bodyScrollView.isTracking && !bodyScrollView.isDecelerating) {
            let offset = resetReadingPosition || previousOffset <= 0 ? 0 : previousOffset + newBodyTop - oldBodyTop
            let maximum = max(0, contentHeight - bodyScrollView.bounds.height)
            let position = CGPoint(x: 0, y: min(max(0, offset), maximum))
            if bodyScrollView.contentOffset != position { bodyScrollView.contentOffset = position }
        }
        resetReadingPosition = false
        updateFades()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFades() }

    private func updateFades() {
        let above = bodyScrollView.contentOffset.y
        let below = bodyScrollView.contentSize.height - bodyScrollView.bounds.height - above
        topFade.show(hidden: pinned ? above : 0)
        bottomFade.show(hidden: pinned ? below : 0)
    }

    private func move(_ view: UIView, into container: UIView, frame: CGRect) {
        if view.superview !== container { container.addSubview(view) }
        view.frame = frame
    }

    private func renderPresentation(reset: Bool = true) {
        if reset {
            detailsExpanded = false
            resetReadingPosition = true
        }
        if let card = presentation?.card, let deadline = card.permissions.map(\.record.deliverUntilMs).min() {
            // Permissions that end at different times each show their own end in the list.
            let expiry = GrantReviewBody.sharedExpiry(card.permissions).map { shared in
                timingLabel(shared.map { String(localized: .Elicitations.permissionExpires(date: Self.dateText($0))) } ?? String(localized: .Elicitations.secretUntilRevoked))
            }
            permissionExpiryView.setRows(expiry.map { [.init(view: $0)] } ?? [])
            let isOneComputer = Set(card.permissions.flatMap { $0.says.computers.map(\.machineID) }).count == 1, date = Self.dateText(deadline)
            let delivery: LocalizedStringResource = isOneComputer ? .Elicitations.deliveryDeadline(date: date) : .Elicitations.deliveryDeadlineEach(date: date)
            deliveryDeadlineView.setRows([.init(view: timingLabel(String(localized: delivery)))])
            renderBody(card)
        } else {
            permissionExpiryView.setRows([])
            deliveryDeadlineView.setRows([])
            body.setRows([])
        }

        renderedChoices = nil
        renderedCountdown = nil
        renderedStatus = nil
        headingView.setRows([])
        statusView.setRows([])
        renderTime(nowMs: clock(), forceHeading: true)
    }

    private func renderBody(_ card: PermissionCard) {
        let content = GrantReviewBody(traits: traitCollection, pairedDisplayNames: pairedDisplayNames)
        body.setRows(content.rows(for: card, expiry: permissionExpiryView, delivery: deliveryDeadlineView,
                                  detailsExpanded: detailsExpanded, didToggleDetails: { [weak self] in
                                      self?.detailsExpanded = $0
                                  }, relayoutDetails: { [weak self] in
                                      self?.body.invalidateMeasurements()
                                      self?.setNeedsLayout()
                                      self?.layoutIfNeeded()
                                  }))
    }

    private func renderTime(nowMs: Int64, forceHeading: Bool = false) {
        let countdown = countdownText(nowMs: nowMs)
        let status = statusText(nowMs: nowMs)
        let choices = availableChoices(nowMs: nowMs)
        // When the choices scroll with the list, a result at the bottom of
        // a long review is invisible on reopen. Put it above the question.
        let showResult: Bool = switch state {
        case .outcome, .error: presentation != nil
        default: false
        }
        let movedStatus = showResult != resultAtTop
        if showResult && movedStatus { resetReadingPosition = true }
        resultAtTop = showResult
        let statusChanged = renderedStatus != status
        let headingChanged = forceHeading || renderedCountdown != countdown || movedStatus || (showResult && statusChanged)
        let choicesChanged = renderedChoices != choices

        if statusChanged {
            renderedStatus = status
            let row: UIView? = switch status {
            case .progress(let text): ApprovalUI.progress(text)
            case .note(let text): timingLabel(text)
            case nil: nil
            }
            statusView.setRows(row.map { [.init(view: $0)] } ?? [])
        }
        if headingChanged {
            renderedCountdown = countdown
            if let presentation {
                let title: UIView
                let question = presentation.card?.title
                if let question, !traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                    title = ApprovalUI.text(question, ApprovalUI.scaledFont(.title3, traitCollection, rounded: true, weight: .semibold))
                } else {
                    title = ApprovalUI.title(question ?? String(localized: .Elicitations.requestUnreadable), traits: traitCollection)
                }
                title.accessibilityTraits.insert(.header)
                let timing = countdown.map {
                    [AskPageUI.caption($0, symbol: "clock", font: ApprovalUI.scaledFont(.footnote, traitCollection),
                                       color: ApprovalUI.Palette.amber)]
                } ?? []
                let result: [UIView] = showResult ? [statusView] : []
                headingView.setRows([.init(view: ApprovalUI.header(result + [title] + timing))])
            }
        }
        if choicesChanged { renderChoices(choices) }

        if statusChanged || choicesChanged || forceHeading || movedStatus {
            var rows: [AskPageColumn.Row] = []
            if status != nil && !showResult { rows.append(.init(view: statusView)) }
            if !choices.isEmpty { rows.append(.init(view: choicesView, before: rows.isEmpty ? 0 : 10)) }
            footer.setRows(rows)
        }
        if headingChanged || statusChanged || choicesChanged { setNeedsLayout() }
    }

    private func renderChoices(_ choices: [Choice]) {
        renderedChoices = choices
        // A control may outlive its view hierarchy. Bind it to this render, not just the grant ID.
        let id = UUID()
        controlsID = id
        let rows: [AskPageColumn.Row] = choices.compactMap { choice in
            let tap: () -> Void = { [weak self] in self?.choose(choice, controlsID: id) }
            switch choice {
            case .approve:
                guard let card = presentation?.card else { return nil }
                let keeps = card.keepsExisting
                let label = String(localized: keeps ? .Elicitations.keepAll(count: card.rows.count) : .Elicitations.actAllow)
                let button = ApprovalUI.capsule(label, ownerCheck: ownerCheck, traits: traitCollection,
                                                kind: .primary, longLabel: keeps, action: tap)
                return .init(view: button)
            case .decline:
                let button = ApprovalUI.capsule(String(localized: .Elicitations.actDecline), symbol: "xmark.circle", traits: traitCollection,
                                                longLabel: true, action: tap)
                return .init(view: button, before: choices.contains(.approve) ? 8 : 0)
            }
        }
        choicesView.setRows(rows)
    }

    private func choose(_ choice: Choice, controlsID: UUID) {
        guard self.controlsID == controlsID, let presentation else { return }
        let nowMs = clock()
        guard availableChoices(nowMs: nowMs).contains(choice) else {
            renderTime(nowMs: nowMs)
            return
        }
        switch (presentation, choice) {
        case let (.readable(_, approve, _), .approve): approve()
        case let (.readable(_, _, decline), .decline): decline()
        case let (.unreadable(decline), .decline): decline()
        case (.unreadable, .approve): break
        }
    }

    private func reviewIsOpen(nowMs: Int64) -> Bool {
        reviewExpiresAtMs.map { nowMs < $0 } ?? true
    }

    private func availableChoices(nowMs: Int64) -> [Choice] {
        guard let presentation, reviewIsOpen(nowMs: nowMs) else { return [] }
        switch state {
        case .pending, .retry:
            guard presentation.card?.timeState(nowMs: nowMs) == .open else { return [.decline] }
            return [.approve, .decline]
        case .declineOnly, .deadlinePassed:
            return [.decline]
        case .busy, .disabled, .outcome, .error:
            return []
        }
    }

    private func statusText(nowMs: Int64) -> Status? {
        guard presentation != nil else { return nil }
        switch state {
        case .pending:
            return reviewIsOpen(nowMs: nowMs) ? nil : .note(Self.timeElapsed)
        case let .declineOnly(text), let .deadlinePassed(text), let .retry(text):
            return .note(reviewIsOpen(nowMs: nowMs) ? text : Self.timeElapsed)
        case .busy: return .progress(String(localized: .Elicitations.answerChecking))
        case let .disabled(text), let .outcome(text), let .error(text): return .note(text)
        }
    }

    private func countdownText(nowMs: Int64) -> String? {
        if case .outcome = state { return nil }
        guard presentation != nil, let reviewExpiresAtMs, nowMs < reviewExpiresAtMs else { return nil }
        let (remaining, overflow) = reviewExpiresAtMs.subtractingReportingOverflow(nowMs)
        // This line is drawn again once a minute, so it never counts seconds.
        let shown = max(60_000, overflow ? Int64.max - 1_000 : remaining)
        return String(localized: .Elicitations.requestExpiresIn(time: ElicitationCardPresentation.countdown(remainingMs: shown)))
    }

    private func timingLabel(_ text: String) -> UILabel {
        ApprovalUI.text(text, ApprovalUI.scaledFont(.footnote, traitCollection), ApprovalUI.Palette.inkSoft)
    }

    private static func dateText(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1_000).formatted(date: .long, time: .shortened)
    }
}
