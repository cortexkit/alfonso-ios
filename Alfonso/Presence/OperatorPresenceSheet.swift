import SignedKit
import UIKit

@MainActor
final class OperatorPresenceSheet: MenuScrollPage, UIScrollViewDelegate {
    let prompt: OperatorPresencePrompt
    private let perform: (OperatorPresenceService.Action) -> Void
    private var detent: Detent?
    private var ticker: Task<Void, Never>?
    private weak var countdown: UILabel?
    private var showedZero = false
    private var reviewCard: (width: CGFloat, category: UIContentSizeCategory, layout: OperatorPresenceReviewCard)?
    private var lastEntryBottom: CGFloat?
    private var footer: UIView?
    private var footerHeight: CGFloat = 0
    private var formTransition: PaperConfirmationFormTransition?

    private enum Detent: Equatable { case medium, large, failure }

    init(prompt: OperatorPresencePrompt, category: UIContentSizeCategory, window: UIWindow? = nil,
         perform: @escaping (OperatorPresenceService.Action) -> Void) {
        self.prompt = prompt
        self.perform = perform
        super.init()
        isModalInPresentation = true
        if !configureReviewForm(in: window) { updateDetent(category) }
    }

    required init?(coder: NSCoder) { nil }

    override var sides: CGFloat { traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 18 : 24 }
    override var topPadding: CGFloat {
        traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 20 : 31
    }
    override var bottomPadding: CGFloat { 12 }

    private var pinsReviewFooter: Bool {
        prompt.isReview && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    override var scrollsUnderBottomSafeArea: Bool { !pinsReviewFooter }

    override func viewDidLoad() {
        super.viewDidLoad()
        if prompt.isReview { scroll.delegate = self }
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        guard pinsReviewFooter else { return content }
        let height = max(0, content.height - footerHeight)
        footer?.frame = CGRect(x: content.minX + sides, y: content.minY + height,
                               width: max(1, content.width - 2 * sides), height: footerHeight)
        return CGRect(x: content.minX, y: content.minY, width: content.width, height: height)
    }

    override func viewDidLayoutSubviews() {
        if pinsReviewFooter, scroll.contentInset.bottom != 0 { scroll.contentInset.bottom = 0 }
        super.viewDidLayoutSubviews()
        checkReviewEnd()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { checkReviewEnd() }

    private func checkReviewEnd() {
        guard !prompt.reviewEndSeen, let lastEntryBottom, scroll.bounds.height > 0 else { return }
        let top = scroll.bounds.minY
        // A new footer may have been measured before the scroll frame is laid
        // out again. Never count rows that will be covered by that footer.
        let height = pinsReviewFooter
            ? min(scroll.bounds.height, view.safeAreaLayoutGuide.layoutFrame.maxY - scroll.frame.minY - footerHeight)
            : scroll.bounds.height - view.safeAreaInsets.bottom
        guard lastEntryBottom >= top, lastEntryBottom <= top + height else { return }
        prompt.reviewEndSeen = true
        if pinsReviewFooter {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !view.isHidden else { return }
        tick()
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.tick()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopCountdown()
    }

    func stopCountdown() {
        ticker?.cancel()
        ticker = nil
    }

    private func tick() {
        let seconds = secondsLeft
        if showedZero != (seconds == 0) {
            // The buttons change at zero; other ticks leave the controls and
            // VoiceOver's focus in place.
            refresh()
        } else {
            countdown?.text = countdownText(seconds)
        }
    }

    private var secondsLeft: Int {
        guard !prompt.pastDeadline else { return 0 }
        let remaining = prompt.lifetime.deadline.remaining(at: prompt.now()).components
        return Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0)
    }

    private func countdownText(_ seconds: Int) -> String {
        let part = seconds % 60
        let time = "\(seconds / 60):\(part < 10 ? "0" : "")\(part)"
        return String(localized: .Presence.verifyExpires(time: time))
    }

    private func configureReviewForm(in window: UIWindow?) -> Bool {
        let width: CGFloat = 620
        guard prompt.isReview, let window, window.traitCollection.userInterfaceIdiom == .pad,
              window.bounds.width >= width + 2 * sides else { return false }
        // Keep the large review centered on iPad instead of stretching the
        // card and answer buttons across the entire window.
        let margin: CGFloat = 56
        let size = CGSize(width: width, height: max(1, window.bounds.height - 2 * margin))
        let form = PaperConfirmationController.RegularForm(width: size.width,
            bottomBelowWindowCenter: max(0, window.bounds.height / 2 - margin))
        let transition = PaperConfirmationFormTransition(form: form, scroll: scroll)
        formTransition = transition
        preferredContentSize = size
        modalPresentationStyle = .custom
        transitioningDelegate = transition
        return true
    }

    private func updateDetent(_ category: UIContentSizeCategory) {
        guard formTransition == nil else { return }
        let next: Detent = if prompt.isReview || category.isAccessibilityCategory { .large }
        else if prompt.keyStanding?.note != nil || prompt.refusal != nil || prompt.setup == .missing || prompt.stage == .awaitingEnd || prompt.request.isShared { .failure }
        else { .medium }
        guard detent != next else { return }
        let height: UISheetPresentationController.Detent = switch next {
        case .medium: .medium()
        case .large: .large()
        case .failure: PaperSheetStyle.fittedDetent { 540 }
        }
        if detent == nil { PaperSheetStyle.apply(to: self, detents: [height]) }
        else { sheetPresentationController?.animateChanges { sheetPresentationController?.detents = [height] } }
        detent = next
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        updateDetent(category)
        guard let request = prompt.request.legacy else { return renderReview(width: width, category: category) }
        // Only the shown text changes; the request's fields stay as received for
        // its summary hash and signed statement.
        let computer = VisibleCodes.display(prompt.computerName)
        let roomy = !category.isAccessibilityCategory
        let titleFont = PaperSheetStyle.titleFont(category)
        let body = PaperText.font(.body, category: category)
        let supporting = PaperText.font(.subheadline, category: category)
        let foot = PaperText.font(.footnote, category: category)
        let primary = PaperButton.Style(kind: .primary)
        let seconds = secondsLeft
        showedZero = seconds == 0
        let enabled = prompt.canAnswer

        let biometry = DeviceOwnerCheck.current()
        let approvalTitle = VerificationWords.approve
        let inset: CGFloat = roomy ? 14 : 12
        let heading = label(VerificationWords.title, titleFont, width: width, header: true)
        let requester = label(String(localized: .Presence.verifyAsks(service: VisibleCodes.display(request.askedBy), computer: computer)), body, width: width)
        let question = request.question(on: prompt.computerName)
        let summaryBox = label(VisibleCodes.display(question.text), supporting, width: max(1, width - 2 * inset)).speaking(question.language)
            .inset(x: inset, top: roomy ? 14 : 9, bottom: roomy ? 14 : 9, width: width).card(.paper)
        let time = countdownText(seconds)
        let expires = label(time, foot, width: width, color: PaperPalette.inkSoft) { [weak self] in
            self?.countdown = $0
        }
        var rows = [heading, requester.inset(top: roomy ? 12 : 7), summaryBox.inset(top: roomy ? 14 : 9),
                    expires.inset(top: roomy ? 11 : 7)]
        if let note = prompt.keyStanding, !note.maySayYes {
            return rows + standingRows(note.words, width: width, category: category)
        }
        if prompt.stage == .awaitingEnd {
            rows.append(label(String(localized: .Presence.verifyMaybeArrived), supporting, width: width)
                .inset(top: 12))
        } else if let refusal = prompt.refusal {
            rows.append(failure(refusal, width: width, category: category).inset(top: 12))
        } else if prompt.setup == .missing {
            rows.append(label(String(localized: .Presence.verifySetupUnconfirmed(computer: computer)), supporting, width: width)
                .inset(top: roomy ? 12 : 7))
        }
        let approve = if prompt.stage == .authenticating || prompt.stage == .approving {
            approvingButton(width: width, category: category, style: primary, restingTitle: approvalTitle,
                            title: prompt.stage == .authenticating ? VerificationWords.waiting : String(localized: .Presence.verifyApproving),
                            symbol: biometry.symbol)
        } else if prompt.setup == .missing {
            button(String(localized: .Presence.approvalsSetUp), style: primary, width: width, category: category, enabled: enabled, action: .setUp)
        } else {
            button(approvalTitle, style: primary, symbol: biometry.symbol, width: width, category: category,
                   enabled: enabled && prompt.canSign, action: .approve)
        }
        rows.append(approve.inset(top: roomy ? 19 : 10))
        rows.append(button(String(localized: .Presence.actDecline), width: width, category: category, enabled: enabled, action: .decline)
            .inset(top: roomy ? 9 : 6))
        if prompt.canClose {
            let title = prompt.stage == .awaitingEnd
                ? String(localized: .Presence.verifyClose) : String(localized: .Presence.verifyCloseWithout)
            rows.append(button(title, width: width, category: category, enabled: true, action: .close)
                .inset(top: roomy ? 9 : 6))
        }
        if prompt.stage != .awaitingEnd {
            let scope = prompt.request.isShared
                ? String(localized: .Presence.verifyAllDevices)
                : String(localized: .Presence.verifyOnlyHere)
            rows.append(label(scope, foot, width: width,
                              color: PaperPalette.inkSoft, alignment: .center).inset(top: roomy ? 12 : 8))
        }
        return rows
    }

    private func renderReview(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let roomy = !category.isAccessibilityCategory
        let pinned = roomy
        let computer = VisibleCodes.display(prompt.computerName)
        let body = PaperText.font(.body, category: category)
        let supporting = PaperText.font(.subheadline, category: category)
        let foot = PaperText.font(.footnote, category: category)
        let seconds = secondsLeft
        showedZero = seconds == 0
        let enabled = prompt.canAnswer
        var rows = [label(VerificationWords.title, PaperSheetStyle.titleFont(category), width: width, header: true)]
        if let askedBy = prompt.request.reviewAsker {
            rows.append(label(String(localized: .Presence.verifyAsks(service: askedBy, computer: computer)), body, width: width).inset(top: roomy ? 12 : 7))
        }
        let cardTop: CGFloat = roomy ? 14 : 9
        if let request = prompt.request.review {
            if reviewCard?.width != width || reviewCard?.category != category {
                reviewCard = (width, category, OperatorPresenceReviewCard(request.review, width: width,
                                                                         category: category, top: cardTop))
            }
            if let layout = reviewCard?.layout {
                lastEntryBottom = rows.reduce(topPadding) { $0 + $1.size.height } + layout.lastEntryBottom
                rows.append(layout.box)
            }
            let code = request.checkCode
            let line = String(localized: .Presence.verifyCode(code: code))
            rows.append(label(line, foot, width: width, color: PaperPalette.inkSoft) { label in
                let spoken = NSMutableAttributedString(string: line)
                let place = (line as NSString).range(of: code, options: .backwards)
                if place.location != NSNotFound { spoken.addAttribute(.accessibilitySpeechSpellOut, value: true, range: place) }
                label.accessibilityAttributedLabel = spoken
            }.inset(top: roomy ? 11 : 7))
        } else {
            let inset: CGFloat = roomy ? 14 : 12
            let text = String(localized: .Presence.verifyCannotShow(computer: computer))
            rows.append(label(text, supporting, width: max(1, width - 2 * inset))
                .inset(x: inset, top: roomy ? 14 : 9, bottom: roomy ? 14 : 9, width: width)
                .card(.paper).inset(top: cardTop))
        }
        rows.append(label(countdownText(seconds), foot, width: width, color: PaperPalette.inkSoft) { [weak self] in
            self?.countdown = $0
        }.inset(top: roomy ? 11 : 7))
        if let note = prompt.keyStanding, !note.maySayYes {
            setReviewFooter(nil)
            return rows + standingRows(note.words, width: width, category: category)
        }
        if prompt.stage == .awaitingEnd {
            rows.append(label(String(localized: .Presence.verifyMaybeArrived), supporting, width: width)
                .inset(top: 12))
        } else if let refusal = prompt.refusal {
            rows.append(failure(refusal, width: width, category: category).inset(top: 12))
        }

        var answers: [MenuBox] = []
        if prompt.request.review != nil {
            let primary = PaperButton.Style(kind: .primary)
            let symbol = DeviceOwnerCheck.current().symbol
            let title = VerificationWords.approve
            if pinned && !prompt.reviewEndSeen && seconds > 0 {
                answers.append(label(String(localized: .Presence.verifyScrollToApprove), foot, width: width, color: PaperPalette.inkSoft))
            }
            let approve = if prompt.stage == .authenticating || prompt.stage == .approving {
                approvingButton(width: width, category: category, style: primary, restingTitle: title,
                                title: prompt.stage == .authenticating ? VerificationWords.waiting : String(localized: .Presence.verifyApproving),
                                symbol: symbol)
            } else {
                button(title, style: primary, symbol: symbol, width: width, category: category,
                       enabled: enabled && prompt.canSign && (!pinned || prompt.reviewEndSeen), action: .approve)
            }
            answers.append(approve)
        }
        if prompt.reviewDeclineAvailable {
            answers.append(button(String(localized: .Presence.actDecline), width: width, category: category, enabled: enabled, action: .decline))
        }
        if pinned {
            setReviewFooter(answers.isEmpty ? nil : MenuBox.column(answers, gap: 9, width: width)
                .inset(top: 10, bottom: 12))
        } else {
            setReviewFooter(nil)
            for (index, answer) in answers.enumerated() {
                rows.append(answer.inset(top: index == 0 ? 10 : 6))
            }
        }
        if prompt.canClose {
            let title = prompt.stage == .awaitingEnd
                ? String(localized: .Presence.verifyClose) : String(localized: .Presence.verifyCloseWithout)
            rows.append(button(title, width: width, category: category, enabled: true, action: .close)
                .inset(top: roomy ? 19 : 6))
        }
        if let scope = prompt.request.reviewScope, prompt.stage != .awaitingEnd {
            let text = scope == .any
                ? String(localized: .Presence.verifyAllDevices)
                : String(localized: .Presence.verifyOnlyHere)
            rows.append(label(text, foot, width: width, color: PaperPalette.inkSoft, alignment: .center)
                .inset(top: roomy ? 12 : 8))
        }
        return rows
    }

    private func standingRows(_ note: ApprovalWords.Heading?, width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let note {
            let palette = AgentPagePalette.UIColors.self
            let inner = max(1, width - 24)
            let title = PaperText.font(.subheadline, category: category, weight: .semibold)
            let sentence = CauseText(now: .now)
            var words = [label(sentence.string(note.title), title, width: inner, color: palette.amber, header: true).speaking(note.title.language)]
            if let line = note.line {
                words.append(label(sentence.string(line), PaperText.font(.subheadline, category: category), width: inner).speaking(line.language))
            }
            rows.append(MenuBox.column(words, gap: 5, width: inner)
                .inset(x: 12, top: 12, bottom: 12, width: width)
                .card(.init(radius: 18, fill: palette.amberWash, border: .init(width: 1, color: palette.amberLine), shadow: nil))
                .inset(top: 12))
        }
        rows.append(button(String(localized: .Presence.verifyClose), width: width, category: category, enabled: true, action: .close)
            .inset(top: 12))
        return rows
    }

    private func setReviewFooter(_ box: MenuBox?) {
        footer?.removeFromSuperview()
        footer = nil
        footerHeight = box?.size.height ?? 0
        if let box {
            let footer = box.make()
            footer.accessibilityIdentifier = "presence.review.footer"
            self.footer = footer
            view.addSubview(footer)
            view.accessibilityElements = [scroll, footer]
        } else {
            view.accessibilityElements = nil
        }
        view.setNeedsLayout()
    }

    private func label(_ text: String, _ font: UIFont, width: CGFloat, color: UIColor = PaperPalette.ink,
                       header: Bool = false, alignment: NSTextAlignment = .natural,
                       didMake: ((UILabel) -> Void)? = nil) -> MenuBox {
        func makeLabel() -> UILabel {
            let label = PaperText.label(text, color: color, header: header)
            label.font = font
            label.lineBreakMode = .byWordWrapping
            label.lineBreakStrategy = .standard
            label.textAlignment = alignment
            return label
        }
        let height = makeLabel().sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height))) {
            let label = makeLabel()
            didMake?(label)
            return label
        }
    }

    private func button(_ title: String, style: PaperButton.Style = .init(), symbol: String? = nil,
                         width: CGFloat, category: UIContentSizeCategory, enabled: Bool,
                         action: OperatorPresenceService.Action) -> MenuBox {
        let height = max(44, PaperButton.height(for: title, width: width, category: category, style: style, symbol: symbol))
        return MenuBox(size: CGSize(width: width, height: height)) { [weak self] in
            let button = PaperButton(title, symbol: symbol, style: style) { [weak self] in
                guard let self else { return }
                if case .approve = action, prompt.isReview {
                    // At accessibility sizes the button follows the last row in
                    // the scrolling and VoiceOver order, rather than overlaying it.
                    if !pinsReviewFooter { prompt.reviewEndSeen = true }
                    guard prompt.reviewEndSeen else { return }
                }
                perform(action)
            }
            button.isEnabled = enabled
            return button
        }
    }

    private func approvingButton(width: CGFloat, category: UIContentSizeCategory, style: PaperButton.Style,
                                 restingTitle: String, title: String, symbol: String) -> MenuBox {
        let height = max(44, PaperButton.height(for: restingTitle, width: width, category: category, style: style, symbol: symbol),
                         PaperButton.height(for: title, width: width, category: category, style: style, symbol: symbol))
        let font = PaperButton.font(category, style: style)
        let caption = AskPageUI.caption(title, symbol: symbol, font: font, color: style.ink, sending: true)
        caption.accessibilityTraits = [.button, .notEnabled]
        let center = UIView()
        center.addSubview(caption)
        caption.translatesAutoresizingMaskIntoConstraints = false
        let captionSize = caption.sizeThatFits(CGSize(width: width - 2 * style.horizontal, height: height))
        NSLayoutConstraint.activate([
            caption.centerXAnchor.constraint(equalTo: center.centerXAnchor),
            caption.centerYAnchor.constraint(equalTo: center.centerYAnchor),
            caption.widthAnchor.constraint(equalToConstant: ceil(captionSize.width)),
            caption.heightAnchor.constraint(equalToConstant: ceil(captionSize.height)),
        ])
        let card = AskPageCard(center, radius: height / 2, fill: PaperPalette.ink, stroke: .clear,
                              inset: 0, castsShadow: false, isCapsule: true)
        return MenuBox(size: CGSize(width: width, height: height)) { card }
    }

    private func failure(_ refusal: OperatorPresenceRefusal, width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let computer = VisibleCodes.display(prompt.computerName)
        // A refusal from the computer gets the warning mark; one this phone made itself is plain text.
        guard refusal.code != nil else {
            return label(refusal.sentence(computer: computer), PaperText.font(.body, category: category),
                         width: width, color: AskPageUI.Palette.brick)
        }
        let status = AskPageUI.caption(refusal.sentence(computer: computer), symbol: "exclamationmark.triangle",
                                       font: AskPageFonts.body, color: AskPageUI.Palette.brick)
        let content = AskPageColumn(AskPageUI.rows([status], gap: 6, inset: 4))
        let height = content.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: height)) { content }
    }
}
